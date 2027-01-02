# Learnings

What I learned building pragat-lab, in plain words. Each topic ends with a one-liner I can say in an interview.
Decisions (what I chose) live in [../decisions](../decisions); these files explain how things work.

| File | Covers |
|---|---|
| [terraform.md](terraform.md) | state, outputs, locking, remote state, importing the `infra` repo, modules, `moved`, org as code |
| [ansible.md](ansible.md) | how a run works, module → role, inventory, config, the 3 plays, linting |
| [ci.md](ci.md) | CI vs CD, what my CI checks, what it caught, why a fork PR can't steal secrets |
| [vms-and-ssh.md](vms-and-ssh.md) | Multipass, cloud-init, SSH keys, host keys, ssh-agent |
| [linux.md](linux.md) | permissions, how programs start (`execve`, shebang), why scripts need `x` |
| [argocd.md](argocd.md) | Helm, the Argo CD bootstrap, app of apps, how it works step by step, how it watches git and the cluster, gitops repo layout, AppProjects |
| [git-and-workstation.md](git-and-workstation.md) | commit identity with `includeIf`, remotes, rebase-merge divergence, switching branches before a merge, direnv + `KUBECONFIG`, editor and Python |
| [kubernetes-reading.md](kubernetes-reading.md) | official Kubernetes pages to read in order, with checkboxes and interview questions |
| [future-work.md](future-work.md) | things decided for later, each with its reason |
| [lab-vs-production.md](lab-vs-production.md) | every choice: lab vs cloud; bastion/SSM, kubeconfig in production, k3s vs kubeadm, API gateway |

**How to revise:** read the one-liner, explain it out loud without looking, then reread only where I got stuck.

---

## The big picture: who builds which layer

```
Layer 4  apps, monitoring, cert-manager   ← Argo CD    (needs a running cluster)
Layer 3  Argo CD itself                   ← Helm from my Mac, once (later an Ansible play)
Layer 2  k3s on each node, workers joined ← Ansible    (needs SSH + Python on machines)
Layer 1  the machines                     ← Terraform  (needs only an API: Multipass / AWS)
```

Each tool works on what the layer below already gave it. A tool cannot install the platform it runs on.

- Argo CD runs as pods inside Kubernetes, so it cannot install k3s. No cluster means nowhere to run.
- Every layer needs something outside it to start it once. After that it can be managed from git.
- Terraform doesn't look inside machines; Ansible doesn't create machines; Argo CD doesn't touch nodes.

> **One-liner:** Terraform builds the machines, Ansible sets up what runs on them, Argo CD manages what runs inside the cluster. Every layer needs a bootstrapper.
