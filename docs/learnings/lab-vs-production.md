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
| CI | GitHub Actions only | the same | hosted runners for most jobs |
| CI → cloud | n/a yet | OIDC → temporary AWS credentials, no stored keys | later |
| k3s upgrades | Ansible rerun with a new pinned version | same, or `system-upgrade-controller` synced by Argo CD | decide in day-2 |
| Argo CD install | bootstrap once (Helm/Ansible/k3s manifests folder) | same, then self-managed | chicken and egg |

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

## To write up

- ADR 0003: Ansible installs k3s, with a dynamic inventory.
- ADR: MetalLB + Gateway API/Envoy Gateway (disable ServiceLB and Traefik in k3s).
- ADR (later): move state to MinIO, which supersedes 0002.
- Task before Phase 4: import `infra` into Terraform + ruleset.
