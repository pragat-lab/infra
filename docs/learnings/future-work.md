# Future work

Things I decided to do later. Each has the reason, so I remember why it matters.

## Time sync (chrony)

- **Why:** when my Mac sleeps, the VMs are paused and their clocks freeze. They wake up hours behind (worker-2 was about 9 hours behind and still said `synced=yes`). Certificates check dates, so a node with a wrong clock can't trust the server: "certificate is not yet valid".
- **Do:** a `common` role that runs on **all** nodes before the k3s roles. It installs **chrony** with `makestep` (jump straight to the right time when the gap is big) and replaces `systemd-timesyncd`.
- **Check:** `chronyc tracking` shows the current offset.
- **Quick fix until then:** `sudo systemctl restart systemd-timesyncd` on the VM (asks for the time right away). Check all clocks after the Mac wakes up.
- **Learn more:** how NTP works (ask a time server, subtract the network delay, jump or glide the clock).

### Failure demo (to see it for real)

Safe on a worker that hasn't joined yet:

```
# give worker-2 the server's CA (public part)
ssh ubuntu@192.168.252.5 sudo cat /var/lib/rancher/k3s/server/tls/server-ca.crt | ssh ubuntu@192.168.252.7 'cat > /tmp/k3s-ca.crt'

# clock right → works (prints a certificate)
ssh ubuntu@192.168.252.7 curl -sS --cacert /tmp/k3s-ca.crt https://192.168.252.5:6443/cacerts

# break the clock on purpose (before the server cert's "valid from" date;
# check it with: sudo openssl x509 -in /var/lib/rancher/k3s/server/tls/serving-kube-apiserver.crt -noout -startdate)
ssh ubuntu@192.168.252.7 'sudo timedatectl set-ntp false && sudo date -s "2026-12-19 10:00:00 UTC"'

# same command → "SSL certificate problem: certificate is not yet valid"
ssh ubuntu@192.168.252.7 curl -sS --cacert /tmp/k3s-ca.crt https://192.168.252.5:6443/cacerts

# fix it back, clean up
ssh ubuntu@192.168.252.7 'sudo timedatectl set-ntp true && sudo systemctl restart systemd-timesyncd && date -u'
ssh ubuntu@192.168.252.7 rm /tmp/k3s-ca.crt
```

Screenshot the working and the failing call side by side for the Phase 3 post.

## Supply chain: pin downloads by content, not by name

**The problem:** a git tag like `v1.37.4+k3s1` is a *name*, and names can be moved. If someone moves the tag (or swaps a release file), the same URL serves different code, and it runs as root.

**Words:**
- **SHA-256** is the *algorithm*: it turns any file into a 64-character fingerprint. Change one byte → a totally different fingerprint.
- **A checksum** is the *fingerprint you saved*. "Installer checksum" = the SHA-256 fingerprint of `install.sh`, written in our defaults. Ansible re-computes it after each download and fails the task if it doesn't match.

**Two files to pin (both run as root):**

| File | Where it comes from | Today | Fix |
|---|---|---|---|
| `install.sh` (the installer) | git tag URL | name only | `k3s_install_sha256` in defaults + `checksum: "sha256:{{ k3s_install_sha256 }}"` on the `get_url` task |
| `k3s` (the program) | GitHub release file, downloaded *by* the installer | checked against a checksum file from the **same** release (swap both → passes) | download it ourselves with `get_url` + our own `k3s_sha256`, then run the installer with `INSTALL_K3S_SKIP_DOWNLOAD=true` |

- Get a hash: `curl -sL "<url>" | shasum -a 256`. Check the VM architecture first (`uname -m`, likely arm64) for the program.
- Do it in **both** roles (server and agent), so put the download in a shared place (a `common`/`k3s_download` role).
- Update the hashes in the same commit as every version bump (Renovate can't compute them).
- **Test the failure:** change one character of the hash → the run must fail with a checksum mismatch. Then restore.
- **Bonus:** `--check` then shows the download as `ok` (without a checksum, `get_url` always says `changed` in check mode).
- **Same idea elsewhere:** GitHub Actions pinned to a commit SHA instead of `@v4`; container images pinned by `@sha256:` digest.

## Protect the repos

- ✅ `infra` imported into Terraform with `prevent_destroy` (see [terraform.md](terraform.md)).
- ✅ Ruleset on `main`: PR + 3 CI checks + linear history, no force-push/deletion. **No bypass actor** (Terraform never pushes code). Moved into the `protected-repo` module.
- Org settings as code (`github_organization_settings`: secret scanning for new repos, who can create public repos). Needs the App's organization Administration permission, so decide if it's worth the bigger key.
- Delete the `moved` blocks in `terraform/github/main.tf` once they're no longer useful as a record.
- Turn on **Dependabot alerts** (`vulnerability_alerts = true` in the module; the import showed `false`): one change, both repos.
- Manage the org's "Require approval for all external contributors" setting in Terraform if the provider supports it (set by hand today).
- ✅ `gitops` created from the module, ruleset from day one. Add its `required_checks` once it has CI.
- ✅ `slm-text2sql` created from the module (public: rulesets on private repos need a paid plan). CI (ruff + pytest) and `required_checks` later.

## Argo CD (see [argocd.md](argocd.md), ADR 0004)

- ✅ Installed from a pinned chart, app of apps, Argo CD manages itself.
- ✅ Admin password changed (saved in a password manager), `argocd-initial-admin-secret` deleted.
- Resource requests (and memory limits) from measured usage (~5-55Mi per pod at idle).
- ✅ AppProjects `platform` and `apps` (ADR 0005); `argocd` moved to `platform`; a bad app in `apps` was refused.
- Lock down `default`: empty its `sourceRepos`/`destinations` and move `root` into `platform`, so no card can land in a wide-open project.
- Phase 6: the platform side creates `apps-<name>` namespaces (apps can't create namespaces); add `.github/CODEOWNERS` (`/clusters/`, `/argocd/` → platform; `/apps/<team>/` → team) and "require review from code owners" in the `gitops` ruleset.
- ✅ Self-heal demo: a scaled Deployment and a deleted Deployment both restored from git within seconds.
- Bootstrap from an Ansible play after k3s, so a rebuild is `terraform apply` + `ansible-playbook`.
- SSO with GitHub OIDC (dex), admin disabled, Argo CD RBAC; UI behind Envoy Gateway with a cert-manager certificate (Phase 5).
- GitHub webhook to Argo CD instead of 2-3 minute polling: `github_repository_webhook` in Terraform to `/api/webhook`, secret in `argocd-secret` (`webhook.github.secret`) via Sealed Secrets. Needs Argo CD reachable from GitHub (tunnel or a public address); until then polling + the refresh annotation.
- CI on `gitops`: yamllint, kubeconform, `helm template`; then add `required_checks` to `module "gitops"`.

## Terraform state to MinIO

- A MinIO outside the k3s VMs; the state bucket made by a tiny config with local state; `use_lockfile = true`; `terraform init -migrate-state`. Then ADR 0002 is superseded.

## CI

- ✅ Check-only CI (no secrets): `terraform fmt -check`, `terraform validate`, `ansible-lint` (see [ci.md](ci.md)).
- Later: a self-hosted runner in a dedicated, ephemeral VM; only push-to-main / manual triggers (the repo is public).
- A separate CI SSH key in a GitHub environment secret.
- Terraform `apply` from CI only after state moves off my Mac.

## Cluster access

- OIDC login for k3s (Dex or Keycloak + `kubelogin`) instead of the shared admin cert; RBAC per person.
- Optional: label workers `node-role.kubernetes.io/worker` (cosmetic; `ROLES` shows `<none>` today).

## Learning exercises

- A kubeadm cluster (or *Kubernetes the Hard Way*) to see each control-plane component run on its own.
- A same-day EKS sprint with Terraform at the end, pointing the same gitops repo at it (budget alert, destroy the same day).

## Capacity

- Workers have **1 GB RAM**. Argo CD, Envoy Gateway and especially monitoring may not fit: check `kubectl top nodes` before each install, resize the VMs in Terraform (2 GB+) around Phase 5.

## Version updates

- Renovate for `k3s_version` (with a `# renovate:` comment) and, later, Helm charts.
- Dependabot for GitHub Actions and Terraform providers.

## Smaller

- Split `load-env.sh` per tool, so Ansible doesn't get Terraform's secrets (or use direnv, which already sets `KUBECONFIG` for the lab).
- k3s now bundles the Gateway API CRDs (`helm-install-gateway-api-crd`). If an ingress chart also installs them, pick one owner.
