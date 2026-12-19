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

## What EKS would do for me

EKS runs the control plane, and managed node groups provide the workers. No SSH, no Ansible k3s install: **Phase 3 disappears.** I build it by hand to understand what's underneath, for when EKS breaks, or on bare metal and VPS.

## To write up

- ADR 0003: Ansible installs k3s, with a dynamic inventory.
- ADR (later): move state to MinIO, which supersedes 0002.
