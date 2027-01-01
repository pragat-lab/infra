# CI and CD

## CI vs CD

- **CI (Continuous Integration):** every change is checked automatically **before** it can merge: lint, tests, scans, and building the image.
- **Branch protection (a ruleset)** is what makes CI **required**: the PR can't merge until the checks are green. CI is the exam; the ruleset is "no entry without passing".
- **CD (Continuous Deployment/Delivery):** take what CI built and put it on the servers.
- **You deploy an artifact, not a branch:** CI builds the image once (tagged with the commit SHA), and CD moves **that same image** dev → stage → prod. What was tested is exactly what runs.
- **Continuous Delivery** = always ready, a human approves prod. **Continuous Deployment** = fully automatic to prod.

```
push → CI: check + build image ──(merge only if ✅)──▶ main
                                                        │
                 CD: deploy that image → dev → stage → (approve) → prod
```

> **One-liner:** CI checks and builds every change before it can merge (the ruleset makes passing required); CD deploys the built image, not a branch, the same image through every environment.

## Why companies often have Jenkins *and* GitHub Actions

- Common split: **Actions for CI, Jenkins for CD**. Not a rule; it comes from:
  - **network reach:** GitHub-hosted runners are on the internet and can't reach private servers; Jenkins usually runs **inside** the company network/VPC, so it can SSH to them directly
  - **history:** Jenkins was there first; new repos got Actions
  - **secrets stay inside:** prod credentials only on the internal Jenkins
- Actions can do CD too: **self-hosted runners** inside the network, or **OIDC** to get temporary cloud access.
- **With GitOps, CD moves into the cluster:** Argo CD pulls from git, so no pipeline needs a door into production. Push vs pull, the history and the CI breaches behind it: [argocd.md](argocd.md#push-vs-pull-cd-why-ci-builds-and-argo-cd-deploys).

**My lab:** GitHub Actions for CI → Argo CD for CD. No Jenkins.

## What my CI does (`.github/workflows/ci.yml`)

| Job | Steps |
|---|---|
| `terraform` (matrix: `terraform/github`, `terraform/vms`) | `fmt -check -recursive` → `init -backend=false` → `validate` |
| `ansible` | install `ansible-lint` (same version as my Mac) → `ansible-lint` |

- Runs on every **PR** and on every **push to `main`**.
- **Check-only, no secrets.** `validate` never logs in to GitHub or Multipass; `init -backend=false` never touches state (which is on my Mac anyway).
- **No apply / playbook runs:** GitHub's runners can't reach VMs on my Mac. Infra changes are still run from my laptop.
- Also running: **CodeQL**, GitHub's free code security scanner (default setup on public repos).

**Details worth knowing:**

- **`permissions: contents: read`**: the job's `GITHUB_TOKEN` can only read the repo. Least privilege.
- **Actions pinned to a commit SHA**, e.g. `actions/checkout@3d3c42e... # v7.0.1`. A tag like `@v7` is a movable name (the tj-actions attack moved tags); a SHA is the exact content. The comment is for humans.
- **`persist-credentials: false`**: checkout doesn't leave the git token on the runner.
- **`matrix`**: one job definition, run once per folder, in parallel.
- **`fail-fast: false`**: by default, one failing matrix job **cancels** the others, hiding their results. Off, every job reports.
- **Same tool versions as my Mac** (Terraform 1.17.3, ansible-lint 26.11.1), so CI and laptop agree.

## What it caught on the first runs

1. **"Works on my machine":** `terraform validate` failed in CI on `app_auth {}`. The GitHub provider reads the App ID, installation ID and key path from env vars, which `load-env.sh` sets on my Mac but a clean runner doesn't have. Fix: **placeholder** values in the job's `env:` (with a comment), because validate never logs in.
2. **Unformatted code:** `terraform fmt -check` failed on `terraform/vms/main.tf`. Fix: `terraform fmt` (only spaces change, never meaning).
3. **A hidden result:** the second matrix job showed "cancelled", not its real result, because of `fail-fast`.

> **One-liner:** My CI only reads and checks (fmt, validate, lint), with a read-only token, SHA-pinned actions and no secrets; on day one it caught a hidden dependency on my laptop's env vars and an unformatted file.

## "Can a stranger's PR print my secrets?"

- **The PR's code runs on GitHub's fresh, empty machine**, not my Mac. My SSH key, App key, kubeconfig and `.env` aren't there, so a print statement finds nothing.
- **Stored GitHub secrets** only reach the runner if the workflow asks for them **and** GitHub agrees. For a PR from a **fork**, GitHub gives **no secrets** and a **read-only** token, even if the PR edits the workflow.
- **"Require approval for all external contributors"** (org → Settings → Actions): an outsider's PR doesn't run at all until I've read it and clicked "Approve and run". Mainly stops abuse (crypto mining, spam). Already set for `pragat-lab`.
- **Real dangers:**
  - `on: pull_request_target` + checking out the PR's code: runs **with** secrets and write access
  - a **self-hosted runner** on a public repo: a stranger's code runs on my machine
  - secrets in PR workflows: a teammate with push access could print them
- **Rule:** secrets only in jobs that run **after merge** (or manually), in a GitHub **environment** with required approval, preferably via **OIDC** instead of stored keys.

> **One-liner:** A fork PR runs on GitHub's empty machine with no secrets and a read-only token, and outsiders need my approval to run at all; the real dangers are `pull_request_target` and self-hosted runners on public repos.

## Commands

```
gh pr create --fill               # PR from this branch; title/body from my commits
gh pr checks --watch              # watch the checks live (wait ~10 s after a push)
gh run view <id> --log-failed     # logs of the failed steps only
gh pr merge --rebase --delete-branch   # merge, keep history linear, delete the branch
terraform fmt -check -recursive   # what CI runs; `terraform fmt` fixes it
```
