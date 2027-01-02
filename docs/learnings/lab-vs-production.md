# Lab vs production

What my lab does, what a real cloud setup does, and why the lab choice is fine for now.
Formal decisions live in [../decisions](../decisions).

## Every choice

| Topic | Lab (now) | Production / cloud | Why the lab choice |
|---|---|---|---|
| Machines | Multipass VMs | EC2 (or EKS, which removes Phase 3 entirely) | free, EC2-like |
| Node setup | cloud-init minimal + Ansible | same, or golden images (Packer) | reruns, upgrades, ordering |
| Install k3s | Ansible, 2 roles: `k3s_server`, `k3s_agent` | Ansible, or EKS does it | learn what EKS hides |
| Inventory | dynamic script over `multipass list` | `aws_ec2` plugin + tags | same pattern, live source |
| Who picks hosts | group names in git (`hosts: server`) | same | nothing typed at run time |
| Terraform state | local file (ADR 0002) | S3 + `use_lockfile`, versioned bucket | one person; MinIO next |
| Ansible key path | `ANSIBLE_PRIVATE_KEY_FILE` in `.env` | CI secret → temp file → env var, or agent | same file works everywhere |
| SSH access | one static key + passphrase + agent | SSM Session Manager or short-lived certs | simple, correct for a laptop |
| Host key check | `accept-new` (trust once, then strict) | `yes` with known hosts set up in advance, or SSM | VMs get rebuilt often |
| Load balancer | **MetalLB** (in cluster, IP pool on the VM network); k3s ServiceLB disabled | cloud NLB/ALB, usually created by the AWS LB Controller (in cluster) | same `Service type: LoadBalancer` YAML |
| Ingress | **Gateway API + Envoy Gateway**; k3s Traefik disabled | the same Gateway API (Envoy, Cilium, AWS controller...) | Ingress is frozen; Gateway API is the standard |
| In-cluster add-ons | **Argo CD** installs them (GitOps) | GitOps; Terraform installs only Argo CD ("GitOps Bridge") | self-healing, everything in git |
| DNS | nip.io now → later a cheap domain on Cloudflare + ExternalDNS + Cloudflare Tunnel | Route53 + ExternalDNS | the same ExternalDNS tool, no open ports at home |
| CI | GitHub Actions, check-only (fmt, validate, ansible-lint) — see [ci.md](ci.md) | the same + build/scan/push images | hosted runners, no secrets |
| Cluster access | admin kubeconfig on my Mac (`~/.kube/pragat-lab.yaml`, `0600`) | SSO/OIDC `exec` plugin → short-lived token; admin kubeconfig in a vault | one person |
| Kubernetes distro | k3s (one binary) | EKS/GKE/AKS; self-managed: kubeadm, RKE2, k3s at the edge | small VMs (1 GB workers) |
| CI → cloud | n/a yet | OIDC → temporary AWS credentials, no stored keys | later |
| k3s upgrades | Ansible rerun with a new pinned version | same, or `system-upgrade-controller` synced by Argo CD | decide in day-2 |
| Argo CD install | `helm install` from my Mac once, then self-managed (app of apps) — see [argocd.md](argocd.md) | automated bootstrap (Terraform Helm provider, pipeline, or cloud add-on), then self-managed | chicken and egg; learn each step |
| Argo CD UI | `kubectl port-forward`, admin + generated password | internal HTTPS URL via Ingress/Gateway, trusted cert, SSO, admin disabled | no gateway yet (Phase 5) |
| Environments | one cluster, `clusters/lab/` in gitops | a folder per environment on `main`, one root app per cluster | same layout, ready for a second cluster |
| Argo CD projects | `platform` + `apps` AppProjects in one gitops repo; `root` still in `default` | a project per team, `default` emptied, CODEOWNERS or a separate repo per team | one person; CODEOWNERS when the Go app arrives |
| Git change detection | polling every 2-3 min + refresh annotation | GitHub webhook → seconds | Argo CD isn't reachable from GitHub |
| kubectl target | direnv sets `KUBECONFIG` only inside `~/pragat-lab` | SSO login per cluster, contexts per environment | can't hit the wrong cluster by accident |

## SSH access in production, from basic to best

1. **One static key** (my lab; an EC2 key pair on AWS)
   - AWS stores the public key and cloud-init installs it, but **I still protect the private key**.
   - Problems at scale: a shared key, rotating it on every server when someone leaves, no record of who logged in.
2. **AWS SSM Session Manager** (managed)
   - No SSH keys, port 22 closed.
   - The SSM Agent on the instance connects out to AWS; **IAM decides who gets in**; sessions are logged in CloudTrail.
   - Ansible uses the `amazon.aws.aws_ssm` connection plugin (needs an S3 bucket for file transfer).
3. **Temporary keys**
   - EC2 Instance Connect pushes a key valid for 60 seconds.
   - SSH certificates (Vault, Teleport, Smallstep) expire on their own.
4. **For CI:** OIDC → temporary AWS credentials. With OIDC + SSM, CI stores no secrets at all.

> **One-liner:** My lab uses one static key; production on AWS moves to IAM-controlled access (SSM) or short-lived keys, so there's nothing long-lived to leak.

## Reaching private servers: bastion, ProxyJump, SSM

- In a VPC, servers sit in a **private subnet**: private IP only, no door to the internet. My laptop or a hosted CI runner is **outside**.
- **Bastion (jump host):** one small server with a public IP and port 22 open only to known IPs. The single guarded entrance: easy to lock down, watch and log.
- **ProxyJump** (`ssh -J ubuntu@bastion ubuntu@10.0.1.10`): SSH tunnels **through** the bastion in one step. **My key stays on my laptop**; the bastion only forwards the connection. (Copying keys onto the bastion is the bad old way.)
- **Ansible** just runs `ssh`, so: `ssh_args = -o ProxyJump=ubuntu@bastion` in `ansible.cfg`, or `ProxyJump` in `~/.ssh/config` for `Host 10.0.*`.
- **SSM Session Manager** (modern AWS): an agent on each EC2 dials **out** to AWS; I connect with IAM. **No open ports, no bastion, no SSH keys**, sessions logged. Ansible: the `amazon.aws.aws_ssm` connection.
- Or run the control node (Jenkins / a self-hosted runner) **inside** the VPC.
- **My lab needs none of this:** my Mac is already on the VMs' private network (`192.168.252.x`).

> **One-liner:** Private servers have no internet door; a bastion is the one guarded entrance, ProxyJump tunnels through it without leaving my key there, and SSM removes even the bastion (no open ports, IAM login).

## Cluster access: kubeconfig instead of SSH

- The **api-server** (`https://<server>:6443`) is the cluster's **only door**. `kubectl`, `helm` and Argo CD's installer all talk to it over HTTPS.
- The **kubeconfig** holds: where the door is (`server`), the CA to check it's real, and **who I am** (here an admin client cert + key). Without it, the API answers `401 Unauthorized`.
- **SSH + sudo** = the whole machine (files, k3s config, the database). **kubeconfig** = only the cluster API, checked by RBAC and loggable. Nodes stay "cattle"; SSH only for emergencies.
- **Never in git** (it's the admin key): only on my Mac, `0600`. The `infra` repo holds the Ansible play that fetches it; the `gitops` repo never has one.
- **Production:**
  - people: `aws sso login` + `aws eks update-kubeconfig` → the file has **no key**, only an `exec` command that gets a **15-minute token** (GKE: `gke-gcloud-auth-plugin`, AKS/self-hosted: `kubelogin` + OIDC). Leaving the company = SSO disabled = access gone.
  - CI: **OIDC** → temporary role → token. Nothing stored.
  - Argo CD: an in-cluster **ServiceAccount**, auto-rotated.
  - one **break-glass** admin kubeconfig in a vault, audited.
- **Argo CD needs my kubeconfig only once:** to install it (`helm install`). After that it uses its own ServiceAccount, and I mostly change git, not the cluster.

> **One-liner:** The kubeconfig is the pass to the cluster's only door (the API); production uses short-lived SSO/OIDC tokens instead of stored keys, and Argo CD uses its own ServiceAccount after I bootstrap it.

## The SSH key in CI

- **The private key never goes in git.** In CI it's a GitHub Actions secret. The job loads it into an ssh-agent for that run only, then it's gone.
- **Use a separate CI key, not my personal one:**
  - put its public key as a second entry in `cloud-init.yml`
  - if it leaks, revoke only that key, and logs show who logged in (me or CI)
  - no passphrase; the secret store protects it
- **Use a GitHub *environment* secret** (e.g. `lab`), not a plain repo secret. Environments can require approval, so a random branch or pull request can't use the key.
- The environment can be Terraform-managed; set the secret *value* by hand, so the private key never ends up in Terraform state.
- **Not needed yet:** GitHub's runners can't reach VMs on my Mac. It matters once there's a self-hosted runner or Tailscale.

## A Jenkins setup I've seen, compared

- **How it works:**
  - The job passes a group name (`-e hostname=dev`) and the play uses `hosts: "{{ hostname }}"`.
  - There's no `-i`, so Ansible uses the default inventory **on the Jenkins server** (`/etc/ansible/hosts`), with IPs and `.pem` key paths written in it.
  - One job uses Jenkins Credentials + the `sshagent` step: the CI version of ssh-agent.
- **Weaker than my lab:** the inventory isn't in git and isn't live. IPs are edited by hand, and changes aren't reviewed.
- **Worth copying:** keys in a CI credential store, loaded into an agent per job; `StrictHostKeyChecking=yes` with known hosts set up in advance.

## Which repo holds what

| Repo | Holds | Created by |
|---|---|---|
| `infra` | Terraform (machines) + Ansible (k3s install and its config) | Phase 0 |
| `gitops` | what runs inside the cluster: Argo CD apps, manifests, Helm values | Terraform GitHub provider, Phase 4 |

Rule: node and k3s setup → `infra`; anything deployed into Kubernetes → `gitops`.

## Load balancer and ingress

- **On AWS**, the LB itself (NLB/ALB) runs **outside** the cluster, but it's usually **created by a controller inside** it (AWS Load Balancer Controller watches `Service type: LoadBalancer` / Gateway and calls the AWS API). Terraform creates only fixed, shared LBs.
- **On a laptop** there's no cloud LB, so **MetalLB plays both roles from inside the cluster:**
  - it watches the Service
  - it gives it an IP from my pool
  - a node announces "that IP is me" on the network
- **The pool** must be in `192.168.252.x` but **outside the range Multipass hands out** (check before picking, e.g. `.200–.220`).
- **Gateway API** splits ingress by role:
  - GatewayClass (which implementation)
  - Gateway (the entry point, owned by the platform team)
  - HTTPRoute (each app's routes)
- **Envoy Gateway** implements it. It's heavier than Traefik: watch worker RAM (1 GB now; may need 2 GB).
- **Both disables go into k3s at install** (`disable: [servicelb, traefik]`, in `infra`/Ansible). MetalLB and Envoy Gateway are installed **later by Argo CD** (in `gitops`).
- **Not Terraform for MetalLB:** it's software inside the cluster. Terraform would mean:
  - no self-healing
  - CRD ordering problems (can't plan objects before their definitions exist)
  - a Terraform → Ansible → Terraform loop
  - big state

> **One-liner:** On AWS the LB runs outside but a controller inside creates it; on a laptop MetalLB is the LB, inside the cluster; both are driven by the same YAML and installed by GitOps.

## Gateway vs API gateway

- A **gateway / ingress** routes: `/orders → orders-service`.
- An **API gateway** also guards the APIs at the door, once for all services:
  - **auth** (JWT, OIDC, API keys)
  - **rate limiting** (per user/client)
  - retries, timeouts, circuit breaking; CORS, headers
  - (big platforms) developer portal, analytics, billing
- **Envoy Gateway covers the core:** `SecurityPolicy` (JWT, OIDC, API key, basic auth, CORS, external auth) and `BackendTrafficPolicy` (rate limits, retries, timeouts, circuit breaking). So: **Envoy Gateway, not Envoy + Kong.**
- **Kong / Apigee / Tyk:** many APIs sold to outside customers (portals, API products, plugins). **AWS API Gateway:** mostly in front of Lambda; on EKS, teams more often use an ALB + an in-cluster gateway.
- **Plan:** Phase 6, secure the Go app with JWT/API-key auth + rate limiting as Envoy Gateway policies in `gitops`.

> **One-liner:** An API gateway is a gateway that also enforces auth and rate limits at the door; Envoy Gateway does that with its policy resources, so I don't need Kong.

## Platform order after k3s

```
k3s (Ansible) → Argo CD (bootstrap once) → via Argo CD, in order:
  MetalLB → Envoy Gateway + Gateway → cert-manager → Sealed Secrets → monitoring (+ Loki) → apps
```

- MetalLB first (the Gateway needs an IP).
- Sealed Secrets before any app with a password.
- Monitoring before apps, so they're watched from their first deploy.
- **Also needed for a real foundation:**
  - storage beyond `local-path` (Longhorn later)
  - backups (k3s snapshots, buckets)
  - logs
  - repo protection
  - remote state

## The gitops repo

- **Node and k3s setup → `infra`. Anything inside Kubernetes → `gitops`.** k3s config can't live in gitops: Argo CD runs inside k3s, so k3s must exist first.
- Named `gitops` (says what it is: what Argo CD watches), created by Terraform in Phase 4 **with a ruleset from day one**.

```
gitops/
  bootstrap/root-app.yaml          ← the one app applied by hand
  platform/<addon>/                ← once per cluster: metallb, envoy-gateway, cert-manager, ...
  apps/<app>/base/                 ← the same everywhere
  apps/<app>/envs/{dev,stage,prod} ← only differences: image tag, replicas, hostname, resources, secrets
```

- **Kustomize** = base + the env overrides.
- **Promotion** = a PR copying the **same image SHA** dev → stage → prod.
- **Environments are folders, not branches.**
- Lab: one cluster, one namespace per environment. Production: prod usually gets its own cluster; same layout.

## MinIO: two jobs

| For | Runs | Buckets made by |
|---|---|---|
| Terraform state | **outside** the k3s VMs (separate VM or container), or losing the VMs loses the state needed to fix them | a tiny separate Terraform config with **local** state (it can't store state in a bucket that doesn't exist yet) |
| App data / models | inside the cluster (Argo CD) | Terraform MinIO provider |

## DNS and a public URL

- **Avoid `.local`** (reserved for mDNS/Bonjour on macOS). `.internal` is reserved for private use.
- **Stages:**
  1. **nip.io** (`app.192.168.252.200.nip.io`, zero setup) + cert-manager with my own lab CA. Let's Encrypt can't reach private IPs.
  2. Optional: local DNS + ExternalDNS for `.internal` names.
  3. **A cheap domain on Cloudflare:**
     - ExternalDNS (the Cloudflare provider; the same tool used with Route53) creates the records from HTTPRoutes
     - a **Cloudflare Tunnel** (outgoing connection, so no open ports and no exposed home IP) carries traffic in
     - Let's Encrypt via DNS-01
     - Cloudflare Access in front of admin UIs

## CI: GitHub Actions only

- **GitHub-hosted runners** (free) for:
  - checks (fmt, validate, lint)
  - building, scanning and pushing images
  - bumping the image tag in gitops
- **No CI deploy step:** Argo CD **pulls** from gitops, so CI never needs cluster access. That's the GitOps win.
- **A self-hosted runner** only for infra jobs that must reach the VMs (Terraform apply, Ansible), and it's optional (running from the laptop is fine).
  - It's just an agent that **connects out** to GitHub (no inbound ports). Much lighter than hosting Jenkins, which is a whole server.
  - ⚠️ **`infra` is public:** a fork's PR could run code on a self-hosted runner. Guardrails:
    - a dedicated, **ephemeral** VM (not my Mac)
    - only `push` to `main` / manual triggers
    - approval required for fork PRs
    - runner groups
  - Later: **ARC** (Actions Runner Controller): runners as pods in k3s.
- **Secrets:** each CI job gets only its own secrets as env vars, discarded after the job. Laptops: direnv or a vault CLI (`op run --`), or my Keychain + `load-env.sh`. (`load-env.sh` loads Terraform's secrets too; split it per tool later.)

## One GitHub App per job (least privilege)

| Job | Permissions | Repos |
|---|---|---|
| Terraform manages the org (`pragat-lab-terraform`) | Administration: write | all |
| CI bumps the image tag | Contents + Pull requests: write | `gitops` only |
| Argo CD reads gitops | Contents: read (nothing if public) | `gitops` only |

- Split when permissions, repos or where it runs differ.
- The test: **"if this key leaked, what could someone do?"**

## What EKS would do for me

EKS runs the control plane, and managed node groups provide the workers. No SSH, no Ansible k3s install: **Phase 3 disappears.** I build it by hand to understand what's underneath, for when EKS breaks, or on bare metal and VPS.

## k3s vs "full" Kubernetes (kubeadm)

- **k3s is certified Kubernetes**: same API, same `kubectl`, same YAML. Only the packaging differs.
- **Control plane:** api-server (the door), etcd (the state database), scheduler (which node runs a pod), controller-manager (fixes "wanted vs actual"). **Worker:** kubelet (runs pods on its node), kube-proxy (Service networking), containerd (runs containers).
- **k3s packs them into one program:** `k3s server` = control plane **+** worker parts (so the server also runs pods); `k3s agent` = worker parts only. One server uses **SQLite** instead of etcd (embedded etcd for 3+ servers).
- **kubeadm** needs ≥2 CPU / ~2 GB per control-plane node and a lot more setup: swap off, kernel modules, containerd, apt repo, `kubeadm init`, a CNI (Calico/Cilium), `kubeadm join` with token + CA hash. **Kubespray** = production kubeadm, written in Ansible.
- **Swapping later** = only the Ansible roles change (`common` + `control_plane` + `worker`) and the VMs get bigger; inventory, `site.yml` shape, Argo CD and apps stay the same.
- **Gap:** k3s hides the components (CKA/interviews use kubeadm) → a separate kubeadm exercise later.

> **One-liner:** k3s is real Kubernetes in one binary (`server` = brain + hands, `agent` = hands); I chose it for small VMs and speed, and I'll do kubeadm separately to see each component.

## Cloud credits vs a local lab

- ~$100 of AWS credit: **EKS** ≈ control plane ~$73/month + nodes + NAT gateway + LB ≈ $150+/month → gone in weeks, and forgotten NAT gateways/LBs quietly eat credit. Credits also expire.
- EKS would also **hide** what I learned in Phase 3 (joining, tokens, certificates, kubeconfig).
- **Plan:** finish the free local lab, then a **same-day EKS sprint** with Terraform, pointing the **same gitops repo** at it; budget alert at $10; `terraform destroy` the same day.

## Laptops are not servers

- Company laptops are set up by **MDM** (Jamf, Kandji, Intune, Fleet) with Apple Business Manager "zero-touch": the laptop **pulls** its settings whenever it's online; remote lock/wipe. Usually the **IT/endpoint** team's job, not DevOps.
- Ansible **pushes** over SSH to machines it can reach, so it fits servers, not roaming laptops. Developer tools: a Brewfile, a setup script, `ansible-playbook -c local`, or dev containers.

## Later

See [future-work.md](future-work.md).
