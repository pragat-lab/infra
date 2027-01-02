# 0005: Two Argo CD AppProjects, platform and apps, in one gitops repo

Status: Accepted
Date: 2027-01-02

## Context

Argo CD runs and manages itself (0004). Every Application used the built-in `default`
project, which allows any source repo, any namespace and any cluster-wide object.
Before my own apps arrive (Phase 6), an app should not be able to deploy into
`kube-system`, create ClusterRoles, or pull charts from anywhere.

## Decision

Two AppProjects in `gitops/clusters/lab/`, synced by `root` with `sync-wave: "-1"`
so they exist before the apps that use them:

- `platform`: cluster infrastructure (Argo CD now, MetalLB, cert-manager... later).
  Source repos: gitops + the chart repos it needs (argo-helm). Any namespace.
  All cluster-wide kinds allowed.
- `apps`: my applications. Source repo: gitops only. Only namespaces `apps-*`.
  No cluster-wide kinds (so no ClusterRoles and no Namespaces).

`argocd` moved from `default` to `platform`. `root` stays in `default` for now.

Who may change the rules is a git question: one `gitops` repo with branch protection now,
CODEOWNERS (platform owns `clusters/` and `argocd/`, each team owns its app folder) in Phase 6.
The platform side owns the Application cards and the projects; teams own only their config.

## Why

- Least privilege: a mistake in an app card is refused by Argo CD before anything is rendered
  (tested: an app in `apps` aimed at `kube-system` got `InvalidSpecError`).
- Two projects match the two kinds of things I run: the platform, which needs cluster-wide
  power, and apps, which don't.
- Apps not creating namespaces keeps namespaces (and later quotas) a platform decision.
- Deleting a project fails safe: its apps stop syncing, running pods keep running.

## Alternatives

- Keep `default`: no limits at all. Rejected.
- A project per app or per team now: one person, one app; add when there are teams.
- A separate repo per team (the team repo is the only source its project allows):
  the strongest separation, common in bigger companies. Overkill for one person.
- `namespaceResourceWhitelist` listing exact kinds for apps: tighter; add when I know
  what the Go app needs (Deployment, Service, ConfigMap, SealedSecret, HTTPRoute).

## Cost

- Every new chart repo for the platform must be added to `platform.sourceRepos` first.
- Each app needs its `apps-<name>` namespace created on the platform side.
- `root` in a wide-open `default` is still a gap until `default` is locked down.

## Later

- Empty `default` and move `root` into `platform`.
- CODEOWNERS + "require review from code owners" in the `gitops` ruleset (Phase 6).
- Project `roles` for CI tokens or SSO groups once SSO exists.
