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

## Changing the admin password (done)

The generated password sat in `argocd-initial-admin-secret` as **base64** (readable by anyone allowed to read Secrets in `argocd`). Argo CD's docs say: change it, then delete that Secret.

1. Generate a strong password in a password manager and **save it there first**.
2. UI → **User Info** → **Update Password** (current, then new twice).
3. Log out, log in with the new one. **Only then:**
4. `kubectl -n argocd delete secret argocd-initial-admin-secret`
5. `kubectl get applications -n argocd` → still `Synced Healthy`.

- **Where the new password lives:** a **bcrypt hash** in `argocd-secret` (`admin.password`, plus `admin.passwordMtime` = when it changed). A hash is one-way: it can check a password but can't be turned back into it. base64 can.
- Check without revealing anything: list the keys of `argocd-secret` and read only `admin.passwordMtime`.
- **Self-heal doesn't bring the deleted Secret back:** the Argo CD server made it at first start; it isn't in the chart, so it isn't in git and Argo CD doesn't manage it.
- **Why the `argocd` app stays Synced** though `argocd-secret` is in the chart: with server-side apply, Argo CD only owns the fields the chart sets. The password keys were written by the Argo CD server (another field manager), so they aren't drift.
- **Lost password:** write a new bcrypt hash into `argocd-secret` (`admin.password`) with kubectl and restart `argocd-server`. Recoverable, which is why the password manager comes first.
- **Production:** SSO login, the local admin account disabled (`admin.enabled: "false"`), and a break-glass account kept in a vault.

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

### How it actually works, step by step

**Key idea:** an Application is just a Kubernetes object, like a Deployment. The application-controller is a program that watches those objects and acts on them, like the Deployment controller watches Deployments and makes pods.

1. `kubectl apply -f bootstrap/root.yaml` (once) → the api-server stores the object `Application/root`.
2. The controller (`argocd-application-controller-0`) watches Applications, sees `root`, reads its spec: gitops, `main`, `clusters/lab`.
3. It asks the **repo-server** to `git clone` gitops and return `clusters/lab/`: plain YAML files (`argocd.yaml`, the project files).
4. Compare: no `Application/argocd` in the cluster → automated sync **creates it through the api-server**, like `kubectl apply` would. The git file is now a cluster object.
5. The controller sees the new `argocd` object and reads its spec: chart `argo-cd` 10.20.14 + gitops as `$values`.
6. The repo-server downloads the chart, clones gitops for `argocd/values.yaml`, runs the equivalent of `helm template` → the full YAML of every object (44 tracked).
7. The controller keeps a live copy of the cluster in memory (watches) and compares each rendered object field by field. The result goes into `status.resources` (Synced/OutOfSync per object).
8. Different + automated → it applies the difference through the api-server (server-side apply). Scaling to 2 → rendered says 1 → it applies 1.
9. Kubernetes' own controllers do the rest (Deployment → ReplicaSet → Pods). **Argo CD never touches pods.**
10. Loop forever: re-read git every 120s + jitter (or on refresh/webhook); re-compare instantly when a watched object changes.

See it: `kubectl get application argocd -n argocd -o yaml` → `spec` is my file from git, `status` is what Argo CD found (resources, revisions, last operation). Logs: `kubectl logs -n argocd deploy/argocd-repo-server` (fetch and render), `kubectl logs -n argocd argocd-application-controller-0` (compare and sync).

> **One-liner:** The card in git becomes an Application object; the controller reads it, the repo-server clones git and renders it into plain YAML, the controller compares that with the live cluster and applies the difference through the api-server, forever. It's `kubectl apply` in a loop, run by a program, reading from git.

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
  - GitHub side: repo Settings → Webhooks (or `github_repository_webhook` in Terraform), payload URL `https://<argocd-address>/api/webhook` (built into Argo CD), JSON, push events, a shared secret.
  - Argo CD side: the same secret in `argocd-secret` as `webhook.github.secret` (never plain in git: Sealed Secrets).
  - Not in my lab yet: Argo CD is on a private Multipass network, GitHub can't reach it. A tunnel would work but exposes Argo CD publicly.
- **"Check now" without waiting:** the UI **Refresh** button, or
  `kubectl annotate application root -n argocd argocd.argoproj.io/refresh=normal --overwrite`.
  The controller watches Applications, sees the annotation instantly, fetches git, then removes it.
  Seen live: a merge at 17:53 wasn't picked up yet because root last polled at 17:47; the annotation made it immediate.
- **Watches:** `kubectl delete` of a managed object → the controller hears it immediately → self-heal recreates it.
- Same idea as a Deployment keeping N pods, one level up: the **reconciliation loop**.
- **It only heals what it manages.** Something created by hand and never in git is ignored. `prune` only deletes what used to be in git.
- **Emergencies:** fix through git, or pause auto-sync on that app, fix by hand, put the fix in git, re-enable.

> **One-liner:** Argo CD polls git (or gets a webhook), watches the cluster through the api-server, compares the two and applies the difference, so git is the source of truth and manual drift gets healed.

## Where does "replicas: 1" come from? (No Deployment file in my repo)

My repo has no Deployment YAML for Argo CD, yet self-heal put `replicas` back to **1**. The value comes from the **chart**:

```
chart default (values.yaml inside the chart, line 2212):   server.replicas: 1
chart template (templates/argocd-server/deployment.yaml):  replicas: {{ .Values.server.replicas }}
my values.yaml:                                            (doesn't set it → default wins)
```

1. The repo-server downloads chart `10.20.14` and runs the same fill-in as `helm template`: chart defaults, then my values on top.
2. The result is a full Deployment with `replicas: 1`. That rendered YAML is the **desired state**, kept in Argo CD's cache, not in my repo.
3. The controller compares that with the live Deployment.

- **Git holds the inputs** (chart name + version + my overrides); **the desired state is computed** from them. Same inputs → same YAML every time, which is why the chart version is pinned.
- To see it: the app's **Desired manifest** in the UI, or `helm template ... -s templates/argocd-server/deployment.yaml | grep replicas`, or `helm show values argo/argo-cd --version 10.20.14 | less` for every default.
- To really run 2: `server: { replicas: 2 }` in `values.yaml` → PR → merge. That's the only lasting way.

## Self-heal demo (done)

**Test 1, change something:** `kubectl scale deployment argocd-server -n argocd --replicas=2`

```
argocd-server-...-6xkfw   Pending → ContainerCreating → Running (1s) → Terminating (1s) → Completed
argocd   OutOfSync Progressing → Synced Progressing → Synced Healthy
```

The extra pod lived about one second. The watch saw replicas 2 ≠ git's 1, self-heal applied git.

**Test 2, delete something:** `kubectl delete deployment argocd-applicationset-controller -n argocd`

```
...-55c685987f-27gvl  Terminating → Completed        (the 5-day-old pod)
...-55c685987f-bwjmp  Pending → Running (0s)         (recreated from git)
argocd   OutOfSync Healthy → Synced Progressing → Synced Healthy
```

- The middle of the pod name (`55c685987f`) stayed the same: it's a hash of the **pod template**, rebuilt from identical YAML. Only the random suffix is new.

> **Interview line:** I tested self-heal by scaling one Deployment and deleting another by hand; Argo CD saw both through its cluster watch and restored them from git within seconds.

## Push vs pull CD: why CI builds and Argo CD deploys

**Push** (Jenkins / GitHub Actions doing CD):

```
git push → pipeline → logs in to the cluster → helm upgrade / kubectl apply
```

The pipeline needs cluster credentials (a kubeconfig secret, or better OIDC for a short-lived token) and a network path to the api-server (Jenkins or a self-hosted runner inside the network).

**Pull** (Argo CD, GitOps): nothing calls the cluster. Argo CD inside it notices the git change and applies it.

| | Push (Jenkins / Actions) | Pull (Argo CD) |
|---|---|---|
| Cluster credentials | in CI, **outside** the cluster | a ServiceAccount **inside** |
| Network | CI must reach the api-server | the cluster only reaches out to git |
| `kubectl edit` in prod | stays until the next deploy (drift) | reverted in seconds |
| What's running? | whatever the last pipeline did | what's in git |
| Rollback | rerun an old pipeline | `git revert` |
| Many clusters | a loop, credentials for each | each cluster pulls its own folder |

**Why pull-based CD appeared:** drift from hand edits, prod keys in every pipeline, credentials and network paths for many clusters, slow recovery (rerun dozens of pipelines in order), audit scattered across pipeline logs.

- **2017:** Weaveworks named **GitOps** ("Operations by Pull Request") and built **Flux**, a pull agent in the cluster.
- **2018:** **Argo CD** open-sourced, from Applatix (acquired by Intuit), run at scale at Intuit. Now a graduated CNCF project.
- **CI breaches showed the credentials risk:** Codecov (2021), where a modified upload script running inside customers' pipelines sent their environment variables (secrets) to attackers; CircleCI (2023), which told all customers to rotate every stored secret. Anything whose prod credentials lived in CI was exposed.

**The split most teams use:**

```
CI (GitHub Actions): test → build image → push to registry → PR: bump the tag in gitops
CD (Argo CD):        sees the merged change → deploys
```

CI never touches the cluster. That's the Phase 6 plan.

> **One-liner:** Jenkins and Actions can do CD by pushing with cluster credentials; Argo CD pulls from git inside the cluster, so CI holds no prod keys and drift self-heals. CI builds, Argo CD deploys.

## The gitops repo layout: environments are folders, not branches

```
gitops/ (main only)
├── bootstrap/root.yaml        → the card applied by hand: "read clusters/lab/"
├── clusters/
│   └── lab/                   → cards + project rules: WHAT runs in the lab
│       ├── project-platform.yaml
│       ├── project-apps.yaml
│       └── argocd.yaml
└── argocd/
    └── values.yaml            → HOW Argo CD is configured
```

- **Branch per environment** drifts (a fix lands in `dev`, not `prod`), merges conflict, "what differs?" is hard. Generally advised against.
- **Folder per environment on `main`:** each cluster has its own root app reading its own folder. Promotion = a PR that changes a version in `clusters/prod/`. `diff clusters/staging clusters/prod` shows the difference. CODEOWNERS / approvals can guard `prod/`.
- Same app, different settings: shared `values.yaml` + `values-prod.yaml` (later file wins), or Kustomize overlays for plain YAML. I'll split values only when a second environment exists.
- **Charts** (Argo CD, MetalLB): only values in git. **My own apps** (Phase 6): I write `deployment.yaml`, `service.yaml`, a ConfigMap for normal env vars, and a **SealedSecret** (encrypted) for secret ones. Never plain secrets in git.

## AppProjects: rules for what an app may do (done)

**The problem:** in the `default` project an Application can pull from **any repo**, deploy into **any namespace** (`kube-system`, `argocd`) and create **cluster-wide objects** (ClusterRoles, CRDs). One wrong or careless card can break or take over the whole cluster.

**What an AppProject is:** a list of rules (a Kubernetes object, kind `AppProject`, in the `argocd` namespace). Every Application names one with `spec.project`. It is **not** a namespace and not a set of credentials.

**How it's enforced:** before rendering or syncing, the application-controller reads the project named in `spec.project` and checks the app against it:

```
Application (spec.project: apps)
   │  controller reads AppProject "apps"
   ▼
repo in sourceRepos?  destination in destinations?  (later) kinds allowed?
   │ no → InvalidSpecError, nothing rendered, nothing synced
   │ yes → render, compare, sync as usual
```

Kubernetes itself knows nothing about this: it's Argo CD's own check.

### My two projects (`gitops/clusters/lab/`)

| | `platform` | `apps` |
|---|---|---|
| For | cluster infrastructure: Argo CD, later MetalLB, cert-manager... | team applications: the Go app (Phase 6) |
| `sourceRepos` | gitops + argo-helm (more chart repos as added) | gitops only |
| `destinations` | any namespace in this cluster | only namespaces `apps-*` |
| Cluster-wide objects | all allowed (`clusterResourceWhitelist: */*`) | none (field left out = deny all) |

```yaml
# project-apps.yaml (the interesting one)
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: apps
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "-1"
spec:
  description: Team applications
  sourceRepos:
    - https://github.com/pragat-lab/gitops.git
  destinations:
    - server: https://kubernetes.default.svc
      namespace: "apps-*"
```

- **What's missing matters:** no `clusterResourceWhitelist` means no ClusterRoles (no giving itself admin) and no Namespaces.
- So **apps can't create their own namespace**: the platform side creates `apps-<name>` (Phase 6). Same in production: the platform team makes the namespace, often with quotas.
- `argocd` moved from `default` to `platform` and stayed Synced/Healthy: proof the rules allow everything it needs (both repos, because the multi-source `$values` ref must be allowed too, and its CRDs/ClusterRoles).
- `root` still uses `default` (next hardening step below).

**Sync waves:** `argocd.argoproj.io/sync-wave: "-1"` on the projects. root applies lower waves first (default is 0), so a project exists before any app that uses it.

### Proof: a bad app gets refused

A throwaway Application in `apps` aimed at `kube-system`, applied by hand, no sync policy:

```
$ kubectl get application bad-test -n argocd -o jsonpath='{range .status.conditions[*]}{.type}: {.message}{"\n"}{end}'
InvalidSpecError: application destination server 'https://kubernetes.default.svc' and namespace 'kube-system' do not match any of the allowed destinations in project 'apps'
```

Then deleted with `kubectl delete application bad-test -n argocd`.

### But the rules are a file: who can change them?

The project **enforces** the rules; **git permissions** decide who can change them. Both layers are needed.

- **Branch protection:** every change is a PR (already on).
- **CODEOWNERS** + "require review from code owners": `/clusters/` and `/argocd/` owned by the platform team, `/apps/<team>/` by each team. A PR touching `project-apps.yaml` can't merge without platform approval.
- **The sneaky hole:** if a team can write its own card, it can write `project: platform` and escape. So **platform owns the cards and the projects**; teams own only their manifests/values/image tags. New app = a PR platform approves, or an ApplicationSet that stamps cards with `project: apps` fixed.
- **Bigger companies: separate repos.** `platform-gitops` (projects, cards; platform only) and `payments-deploy` (team manifests). The `apps` project's `sourceRepos` lists only the team repo, so the team physically can't touch the rules.

| If someone... | What happens |
|---|---|
| `kubectl edit`s the project | self-heal puts it back from git (and developers shouldn't have write access to the `argocd` namespace at all) |
| changes it in a PR | blocked until CODEOWNERS approve; recorded in git history |
| deletes the file (approved PR) | root prunes the project; apps using it get `InvalidSpecError` and **stop syncing**; running pods keep running. Fails safe. |

**Templates:** nobody memorises this YAML. Start from the official full example
https://argo-cd.readthedocs.io/en/stable/operator-manual/project-specification/ (why each field exists: https://argo-cd.readthedocs.io/en/stable/user-guide/projects/), or `kubectl explain appproject.spec` in my cluster.

| Field | Controls |
|---|---|
| `sourceRepos` | where the apps may pull from |
| `destinations` | which cluster and namespaces they may deploy into |
| `clusterResourceWhitelist` | whether they may create cluster-wide objects (left out = none) |
| `namespaceResourceBlacklist` | namespaced kinds they're banned from (e.g. ResourceQuota) |
| `roles` | tokens / SSO groups allowed to act on this project (CI, teams) |

> **One-liner:** An AppProject limits where an app can come from, where it can go and what kinds it can create; the controller checks it before every sync. Git permissions (branch protection, CODEOWNERS, or separate repos) decide who can change the rules, and the platform team owns both the cards and the projects.

## Lab vs production

| | Lab now | Production | When in the lab |
|---|---|---|---|
| Chart pinned, values in git, PRs | ✅ | same | done |
| Bootstrap once, then self-managed | ✅ by hand | automated (Terraform / pipeline / add-on) | Ansible play later |
| Resource requests/limits | none | from measured usage | soon |
| Projects | ✅ `platform` + `apps`; `root` still in `default` | an AppProject per team, `default` emptied, CODEOWNERS or separate repos | `default` lockdown next; CODEOWNERS Phase 6 |
| Login | admin + generated password | SSO (OIDC), admin disabled, RBAC | after the gateway |
| Initial admin secret | ✅ password changed, secret deleted | same, then admin disabled with SSO | done |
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
kubectl explain appproject.spec                     # project fields
kubectl get appprojects -n argocd                   # default, platform, apps
kubectl get applications -n argocd -o custom-columns=NAME:.metadata.name,PROJECT:.spec.project,SYNC:.status.sync.status,HEALTH:.status.health.status
kubectl annotate application root -n argocd argocd.argoproj.io/refresh=normal --overwrite   # fetch git now
kubectl top pods -n argocd                          # real usage, before setting limits
```

**Editor help for Application YAML:** first line
`# yaml-language-server: $schema=https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/argoproj.io/application_v1alpha1.json`
gives autocomplete and hover docs (community schema, may be a bit newer than my version). Full field reference: https://argo-cd.readthedocs.io/en/stable/user-guide/application-specification/
