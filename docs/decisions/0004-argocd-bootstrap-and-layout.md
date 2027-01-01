# 0004: Argo CD from a pinned Helm chart, app of apps, one folder per environment

Status: Accepted
Date: 2027-01-01

## Context

k3s is running (0003). Everything inside the cluster from now on (MetalLB, Envoy Gateway,
cert-manager, monitoring, my apps) should be installed and kept in shape from git,
not by hand. Something must run inside the cluster and do that, and that thing
has to be installed first, before git can drive anything.

The `gitops` repo (made by Terraform, protected by a ruleset) holds what runs in the cluster.

## Decision

Argo CD, installed once from my Mac with Helm:
chart `argo/argo-cd` pinned to `10.20.14` (Argo CD v3.6.7), namespace `argocd`,
values from `gitops/argocd/values.yaml` (only overrides: dex and notifications off).

Then Argo CD takes over:

- `gitops/bootstrap/root.yaml`: the only Application applied by hand (`kubectl apply`).
  It reads `clusters/lab/` with automated sync, prune and self-heal.
- `gitops/clusters/lab/argocd.yaml`: Argo CD manages itself with the same chart, version,
  release name and values file (two sources: the chart repo + this repo as `$values`),
  with server-side apply.

Layout: **environments are folders on `main`, not branches.**
`clusters/<env>/` holds only Application cards (what runs in that cluster);
each app's config lives in its own folder (`argocd/values.yaml`).
One root app per cluster, each reading only its own folder.

## Why

- Pinned chart + values in git: the same install every time; upgrades are reviewed PRs.
- Argo CD first: every later tool, the gateway included, comes from git.
  Only Argo CD itself is a manual install.
- Self-managed after the bootstrap: no second way to change Argo CD (`helm upgrade` is retired).
- App of apps: a new app is one file in a PR; removing the file removes the app.
- Folders, not branches: no drift between environment branches, promotion is a PR,
  `diff` between folders shows what differs, approvals can guard a folder.
- Helm and Argo CD are the common pairing for this; the chart is maintained by the Argo project.

## Alternatives

- Plain `install.yaml` manifests from the Argo CD release: no values, harder to override. Rejected.
- Argo CD installed by Terraform (Helm provider): natural when Terraform creates the cluster (EKS).
  Here Ansible creates the cluster, so Ansible is the natural bootstrapper later.
- Drop the manifest into k3s's auto-deploy folder: k3s-specific. Rejected.
- Flux instead of Argo CD: also good; Argo CD's UI helps while learning. Rejected for now.
- ApplicationSet instead of app of apps: better for many clusters or generated apps; overkill for one.
- Branch per environment: drifts and conflicts. Rejected.

## Cost

- One manual `helm install` and one `kubectl apply` per new cluster, until automated.
- A broken `values.yaml` can break Argo CD itself; recovery is a manual `helm upgrade`
  from a good commit, then Argo CD takes over again.
- The `default` project allows anything; it needs an AppProject to be least-privilege.

## Later

- Bootstrap with an Ansible play after k3s, so a rebuild is `terraform apply` + `ansible-playbook`.
- AppProject `platform`; resource requests from measured usage; change the admin password
  and delete `argocd-initial-admin-secret`.
- SSO (GitHub OIDC via dex), admin disabled, Argo CD RBAC; UI behind Envoy Gateway with a real certificate.
- GitHub webhook instead of polling; Renovate for the chart version; CI on `gitops`.
