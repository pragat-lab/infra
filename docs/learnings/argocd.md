# Argo CD and Helm

How Argo CD got into my cluster, how it keeps the cluster matching git, and how the `gitops` repo is laid out.
Decision: [../decisions/0004-argocd-bootstrap-and-layout.md](../decisions/0004-argocd-bootstrap-and-layout.md).

## Helm: a form with blanks

- A **chart** is a folder of Kubernetes YAML templates with blanks: `replicas: {{ .Values.replicas }}`.
- **Values** fill the blanks. The chart has defaults for everything; my `values.yaml` holds **only what I change**.
- Helm is a **client on my Mac**, like `kubectl`. It talks to the api-server with the same kubeconfig. Nothing is installed on the VMs (Helm 2 had a server part, Tiller; Helm 3+ removed it).

What `helm install` does:

1. Downloads the chart from its repo.
2. Fills in the templates with defaults + my values → plain Kubernetes YAML (same idea as Jinja2 in Ansible).
3. Sends that YAML to the api-server.
4. Saves a **release record** (name, version, values) as a Secret in the namespace, so `upgrade`, `rollback`, `uninstall` know what's installed.

```
values.yaml + chart templates → helm (Mac) → plain YAML → api-server → pods on the VMs
```

- **Chart version vs app version:** chart `10.20.14` packages Argo CD `v3.6.7`. I pin the chart version.
- **`helm template`** does steps 1-2 and prints the YAML without installing: Helm's `terraform plan`.
- **We don't copy the chart into git.** We store which chart, which version, and our values (a recipe card, not a photocopy of the cookbook).

> **One-liner:** Helm fills a chart's templates with my values to make plain Kubernetes YAML and sends it through the api-server; it runs only on my Mac.

## What the Argo CD chart creates

`helm template ... | grep "^kind:" | sort | uniq -c` showed 13 kinds, 46 objects. All are Kubernetes resource kinds:

| Group | Kinds | In Argo CD |
|---|---|---|
| Workloads | 4 Deployment, 1 StatefulSet, 1 Job | server (UI/API), repo-server (reads git), redis (cache), applicationset-controller; **application-controller** (StatefulSet → pod `-0`); redis-secret-init (runs once) |
| Networking | 5 Service, 4 NetworkPolicy | stable names; firewall rules between the pods |
| Config | 7 ConfigMap, 1 Secret | settings (`argocd-cm`); `argocd-secret` signs logins |
| Permissions (RBAC) | 5 ServiceAccount, 5 Role + 5 RoleBinding, 2 ClusterRole + 2 ClusterRoleBinding | an ID card per component; the controller gets a ClusterRole because it deploys into any namespace |
| Extending Kubernetes | 3 CustomResourceDefinition | teaches the cluster new kinds: `Application`, `ApplicationSet`, `AppProject` |

- No ReplicaSet or Pod in the list: **Kubernetes makes them**. Deployment → ReplicaSet → Pods; StatefulSet → Pods; Job → a Pod that runs once.
- **Why the controller is a StatefulSet:** it needs a **fixed name**. With many clusters and several controllers, work is split by number (`controller-0` takes some clusters, `controller-1` the rest: sharding). A random name after a restart would lose track.
- `argocd-initial-admin-secret` is **not** in the chart: the Argo CD server creates it on first start.

## My values (`gitops/argocd/values.yaml`)

```yaml
dex:
  enabled: false          # no SSO yet; log in as admin
notifications:
  enabled: false          # no Slack/email alerts yet
```

- Turning off what I don't use saves memory on 1 GB workers and leaves less to attack.
- **No resource limits yet: measure first.** After install, `kubectl top pods -n argocd` showed about 5-55Mi per pod, ~175Mi in total. Limits come from real numbers, not guesses (guessing low → OOMKilled, high → wasted memory).

## Bootstrap: install once by hand

Argo CD installs things from git, but it can't install itself before it exists. So one manual install:

```
helm repo add argo https://argoproj.github.io/argo-helm
helm install argocd argo/argo-cd --version 10.20.14 \
  --namespace argocd --create-namespace \
  -f argocd/values.yaml --wait --timeout 10m
```

- `--version`: pinned, same install every time.
- `--namespace ... --create-namespace`: Argo CD in its own namespace.
- `--wait`: return only when pods are **Ready** (without it, Helm says "done" once the API accepts the YAML, even if pods crash).
- Result: `STATUS: deployed`, `REVISION: 1`.

**Who bootstraps Argo CD** is whichever tool just created the cluster and holds its credentials:

```
Cloud: Terraform creates EKS → Terraform (Helm provider) installs Argo CD → Argo CD does the rest
Lab:   Terraform creates VMs → Ansible installs k3s → (me, later an Ansible play) installs Argo CD → Argo CD does the rest
```

- The bootstrapper **stops at Argo CD**. If Terraform also managed in-cluster apps, Terraform and Argo CD would fight over the same objects.
- **Argo CD goes before the gateway.** Installing Envoy Gateway first would be one more manual install. With Argo CD first, everything after it (gateway included) comes from git. Port-forward is the normal temporary way in.
- Production automates the bootstrap (Terraform, a pipeline, or a cloud add-on), so a new cluster is ready in minutes.

## Logging in

```
kubectl port-forward service/argocd-server -n argocd 8080:443     # tab 1, keep running
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo
```

- Port-forward: a tunnel from my Mac's port 8080 to the Service's port 443, through the api-server. Only my Mac can reach it.
- Open `https://localhost:8080`, accept the self-signed certificate, user `admin`.
- Secrets are **base64-encoded, not encrypted**; access to them is what RBAC protects.
- The empty dashboard is expected: Argo CD hasn't been given any work. We don't add the repo by clicking `+` (clicks aren't in git). A public repo needs no credentials.

**Production:** an internal HTTPS URL through an Ingress/Gateway with a trusted certificate, SSO login, admin disabled, Argo CD RBAC per team. Most developers never have a kubeconfig: they deploy by merging to the gitops repo. Port-forward is for debugging and break-glass only.

## Application: an instruction card

An `Application` (a kind added by the CRD) says: **from** this git folder **to** this cluster and namespace, **keep it matching**.

## App of apps

One card whose job is to read a folder of more cards.

```
bootstrap/root.yaml (applied by hand once)
 └── reads clusters/lab/
      ├── argocd.yaml        → Argo CD manages itself
      ├── metallb.yaml       → (Phase 5)
      └── cert-manager.yaml  → (Phase 5)
```

- Deploy something new = add a card to `clusters/lab/` in a PR. Remove a card = the app is removed.
- `kubectl apply -f bootstrap/root.yaml` is the **only** manual apply. After that, git is the only way in.

### `bootstrap/root.yaml`

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: root
  namespace: argocd            # Argo CD reads Application cards from its own namespace
spec:
  project: default             # built-in "allowed anywhere"; an AppProject later
  source:
    repoURL: https://github.com/pragat-lab/gitops.git
    targetRevision: main       # merged = deployed
    path: clusters/lab         # the folder of cards
  destination:
    server: https://kubernetes.default.svc   # this cluster (in-cluster api-server address)
    namespace: argocd
  syncPolicy:
    automated:                 # sync on its own when git changes
      prune: true              # removed from git → removed from the cluster
      selfHeal: true           # changed by hand → put back
```

### `clusters/lab/argocd.yaml`: Argo CD manages itself

```yaml
spec:
  sources:
    - repoURL: https://argoproj.github.io/argo-helm
      chart: argo-cd
      targetRevision: 10.20.14           # upgrade Argo CD = change this in a PR
      helm:
        releaseName: argocd              # must match `helm install argocd`
        valueFiles:
          - $values/argocd/values.yaml   # $values = the source labelled "values"
    - repoURL: https://github.com/pragat-lab/gitops.git
      targetRevision: main
      ref: values                        # deploys nothing; gives this repo a label
  syncPolicy:
    automated: { prune: true, selfHeal: true }
    syncOptions:
      - ServerSideApply=true
```

- **Two sources:** the chart lives in Argo's Helm repo; the values live in my repo.
- **`releaseName: argocd`:** a different name would give every object a different name, so Argo CD would create a second copy instead of adopting the first.
- **`ServerSideApply=true`:** Argo CD's CRDs are too big for the normal (client-side) apply, which stores a full copy in an annotation. Server-side apply lets the api-server track field ownership. Argo CD's docs recommend it for this chart.
- **Check before committing:** `kubectl apply --dry-run=server -f file.yaml` asks the cluster "would you accept this?" against the CRD schema, without creating anything.

### What happened when I applied `root`

```
root     Synced     Healthy
argocd   Unknown    Healthy     ← chart still being downloaded and rendered
argocd   OutOfSync  Healthy     ← compared: small differences
argocd   Synced     Healthy     ← auto-sync applied them
```

- OutOfSync at first because Helm, not Argo CD, had created the objects: they lacked Argo CD's **tracking label**, and server-side apply had to record Argo CD as **field owner**. Metadata only.
- The pods kept their names and age (5 days): Argo CD **adopted** the install, no restarts.
- `status.sync.revisions` shows both sources: `10.20.14` and the gitops commit.
- **From now on no `helm upgrade` on Argo CD.** `helm list` will show revision 1 forever; that's expected.

**Sync status** = does the cluster match git (Synced / OutOfSync). **Health status** = is it working (Healthy / Progressing / Degraded). They are independent.

## How Argo CD watches: polling git, events from the cluster

```
GIT (desired)                              CLUSTER (live)
polled every 120s + up to 60s jitter       watched: api-server notifies instantly
(or instantly via a GitHub webhook)
        │                                          │
  repo-server: clone + render            application-controller: live copy in memory
  "what should be"                       "what is"
        └──────────────► compare ◄─────────────────┘
          same → Synced      different → OutOfSync → automated sync / prune / selfHeal
```

- My live config: `timeout.reconciliation: 120s`, `timeout.reconciliation.jitter: 60s`. A merge deploys within ~2-3 minutes.
- **Jitter** spreads hundreds of apps so they don't all hit GitHub at the same second.
- **Webhook** (production): GitHub calls Argo CD on push → seconds. Needs Argo CD reachable from GitHub.
- **Watches:** `kubectl delete` of a managed object → the controller hears it immediately → self-heal recreates it.
- Same idea as a Deployment keeping N pods, one level up: the **reconciliation loop**.
- **It only heals what it manages.** Something created by hand and never in git is ignored. `prune` only deletes what used to be in git.
- **Emergencies:** fix through git, or pause auto-sync on that app, fix by hand, put the fix in git, re-enable.

> **One-liner:** Argo CD polls git (or gets a webhook), watches the cluster through the api-server, compares the two and applies the difference, so git is the source of truth and manual drift gets healed.

## The gitops repo layout: environments are folders, not branches

```
gitops/ (main only)
├── bootstrap/root.yaml        → the card applied by hand: "read clusters/lab/"
├── clusters/
│   └── lab/                   → cards only: WHAT runs in the lab
│       └── argocd.yaml
└── argocd/
    └── values.yaml            → HOW Argo CD is configured
```

- **Branch per environment** drifts (a fix lands in `dev`, not `prod`), merges conflict, "what differs?" is hard. Generally advised against.
- **Folder per environment on `main`:** each cluster has its own root app reading its own folder. Promotion = a PR that changes a version in `clusters/prod/`. `diff clusters/staging clusters/prod` shows the difference. CODEOWNERS / approvals can guard `prod/`.
- Same app, different settings: shared `values.yaml` + `values-prod.yaml` (later file wins), or Kustomize overlays for plain YAML. I'll split values only when a second environment exists.
- **Charts** (Argo CD, MetalLB): only values in git. **My own apps** (Phase 6): I write `deployment.yaml`, `service.yaml`, a ConfigMap for normal env vars, and a **SealedSecret** (encrypted) for secret ones. Never plain secrets in git.

## Lab vs production

| | Lab now | Production | When in the lab |
|---|---|---|---|
| Chart pinned, values in git, PRs | ✅ | same | done |
| Bootstrap once, then self-managed | ✅ by hand | automated (Terraform / pipeline / add-on) | Ansible play later |
| Resource requests/limits | none | from measured usage | soon |
| Projects | `default` (anywhere) | an AppProject per team, limited repos/namespaces | next |
| Login | admin + generated password | SSO (OIDC), admin disabled, RBAC | after the gateway |
| Initial admin secret | still there | deleted after changing the password | soon |
| UI access | port-forward | internal HTTPS via Gateway + trusted cert | Phase 5 |
| Git change detection | polling (2-3 min) | webhook (seconds) | when reachable |
| Metrics | none | Prometheus + alerts | Phase 5 |
| High availability | 1 of each | several replicas, redis-ha across 3 nodes | skip (1 GB workers) |
| Version bumps | by hand | Renovate PRs | later |
| CI on gitops | none | lint, kubeconform, `helm template` + required checks | later |

> **Interview line:** Argo CD is installed from a pinned Helm chart with values in git, bootstrapped once and then self-managed through an app of apps. Environments are folders on main, one root app per cluster. In production I'd add HA, SSO with RBAC, AppProjects per team, a webhook, and resource limits from measured usage.

## Commands

```
helm search repo argo/argo-cd                       # chart version + app version
helm show values argo/argo-cd > /tmp/defaults.yaml  # every default (5000+ lines)
helm template argocd argo/argo-cd --version 10.20.14 -n argocd -f argocd/values.yaml   # render, don't install
helm list -n argocd                                 # the release record
kubectl get applications -n argocd -w               # watch sync/health live
kubectl apply --dry-run=server -f file.yaml         # would the cluster accept this?
kubectl explain application.spec.syncPolicy         # field docs from my cluster's CRD
kubectl top pods -n argocd                          # real usage, before setting limits
```

**Editor help for Application YAML:** first line
`# yaml-language-server: $schema=https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/argoproj.io/application_v1alpha1.json`
gives autocomplete and hover docs (community schema, may be a bit newer than my version). Full field reference: https://argo-cd.readthedocs.io/en/stable/user-guide/application-specification/
