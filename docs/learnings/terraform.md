# Terraform

## State and outputs

- **State file** (`terraform.tfstate`): Terraform's memory of what it created. It holds the names, sizes and IPs the provider returned. This is the *system of record*.
- **Output**: the few values from state you choose to show, with stable names. It's the public interface.
  - `multipass_instance.server.ipv4[0]` → a string (first IP of the server)
  - `multipass_instance.worker[*].ipv4[0]` → a list (`[*]` = "for each worker")
- **Outputs read the state file, not live machines.** Stop a VM and `terraform output` still prints its IP.
- **Inside the same config, resources reference each other directly.** Outputs are for humans and other tools.
- **Terraform only tracks the outside of a VM** (name, CPU, memory, disk, image, cloud-init file). Installing packages inside it doesn't change `terraform plan`.

> **One-liner:** A Terraform output is what Terraform last saw, not what exists now.

## State locking

- **Why a lock:** two `apply` runs at once both read state version 5 and both write version 6. One overwrites the other, and Terraform "forgets" a real resource. This is the *lost update* problem. The lock means one writer at a time.
- **Flow:** acquire lock → read state → plan → apply → write state → release lock.
- **Local backend:** locks only on my Mac (`.terraform.tfstate.lock.info` appears during a run). No *shared* lock, so CI and teammates can't see it.
- **Stuck lock after a crash:** `terraform force-unlock <ID>`, only when sure nothing is running.

> **One-liner:** The state is a shared record, so it needs a lock: one writer at a time, or updates get lost.

## Remote state (S3)

- With a remote backend, state is read from and written to S3 directly. There's no local copy that gets "synced".
- **Terraform 1.10+:** `use_lockfile = true` creates a `.tflock` object with a conditional write ("only if it doesn't exist"). Only one run can win.
- **Older setups** use a DynamoDB table for the lock (now deprecated).
- **Production bucket:**
  - versioning (roll back a bad state)
  - encryption (state can hold secrets)
  - block public access
  - created separately (the bucket can't hold the state of the code that creates it)
- **MinIO / other S3-compatible stores:** the same `s3` backend, plus `endpoints.s3`, `use_path_style = true` and the `skip_*` validation flags.
- **Moving state:** add a `backend "s3"` block, then `terraform init -migrate-state`.

> **One-liner:** Remote state gives a shared lock and a backup through versioning, which is what lets CI and teammates run Terraform safely.

## The folder vs the repo

- The state file sits **in my folder** (`terraform/github/terraform.tfstate`) but is **gitignored** (`*.tfstate`), so it's **not in the git repo and not on GitHub**.
- Folder on my Mac = git-tracked files + ignored files (state, `.env`, `.terraform/`). GitHub repo = only the tracked files.
- Repo deleted → state still safe on my Mac. Mac lost → code safe on GitHub, **state gone** (ADR 0002's "no backup" cost; the reason for MinIO/S3).
- Never commit state: it can hold secrets, and two people committing different copies corrupts it.

## Import: bringing hand-made things under Terraform

- Terraform only manages what's in its state. Something made by hand (like my `infra` repo) is invisible to it until **imported**.
- **Import = adopt an existing thing, without changing it.** Terraform 1.5+ import block:

  ```hcl
  import {
    to = github_repository.infra   # name in my code
    id = "infra"                   # real repo name
  }
  ```

- **The import block and the resource block do different jobs:** the resource is the blueprint (permanent); the import is a one-time "it already exists, adopt it". Without the import, Terraform would try to **create** a second `infra` repo. After the first apply the import block can be deleted.
- **Don't hand-write the resource:** every setting left out gets the provider's **default**, which may differ from reality (my repo has issues/wiki/projects **on**; the provider's default is **off**), so plan would want to change the repo.
- Almost every company has hand-made resources from before Terraform; import is how they're brought under code.

### How I imported `infra` (done)

1. `source ./load-env.sh` (import really logs in to GitHub as the App to read the repo).
2. Wrote **only** the import block in `main.tf`.
3. `terraform plan -generate-config-out=generated.tf`: Terraform **read the real repo and wrote its settings as code** (a "photo" turned into a blueprint). Nothing changed on GitHub.
4. Cleaned it up, moving it into `main.tf`:

   | Removed | Kept |
   |---|---|
   | computed: `etag`, `fork` | identity: `name`, `description`, `visibility` |
   | `null` values | **non-default**: `has_issues`, `has_projects`, `has_wiki` = `true` |
   | values equal to the provider's default (merge options, commit titles, `topics = []`...) | security: `security_and_analysis` (secret scanning + **push protection**: blocks a push containing a secret) |

5. Added `lifecycle { prevent_destroy = true }`: any plan that would delete the repo stops with an error.
6. `rm generated.tf` (otherwise the resource is defined twice).
7. `terraform plan` → **`1 to import, 0 to add, 0 to change, 0 to destroy`**. Plan is the judge: if it shows `~ update`, add back that one setting.
8. `terraform plan -out=import.tfplan` then `terraform apply import.tfplan`: applies **exactly** the reviewed plan (a plain `apply` re-plans). Plan files are gitignored (`*.tfplan`) because they can hold values.
9. `terraform plan` → **No changes**. `terraform state list` shows `github_repository.infra`.

**Bootstrap, another way:** I could have written the repo as code first and created it with one manual `terraform apply`, then pushed into it. Import reaches the same end. Either way the **first run is by hand**: CI can't create the repo it lives in. For CI to run `apply` later, state must move off my Mac (MinIO/S3).

## A repo that manages itself

- Common pattern: an admin repo whose Terraform manages **all** repos, **including itself**.
- **Not chicken and egg:**
  - the repo already exists
  - Terraform runs from a checkout (my Mac or CI), not from GitHub
  - state lives outside git
  - access comes from the GitHub App

  GitHub is just the API being changed.
- **Guardrails:**
  - `lifecycle { prevent_destroy = true }` (it can't delete its own repo)
  - test rules on a playground repo first
  - **No bypass for the App** (I first planned one): a ruleset controls **pushes/merges to `main`**; Terraform never pushes code, it only calls the **settings API** (Administration permission). A bypass would let the App push straight to `main` and skip CI: extra power for nothing. Emergency exit: as org owner I can switch a ruleset off in GitHub's settings.
- Some teams exclude the admin repo and set it up by hand once. Both patterns are real.
- **My App:** `pragat-lab-terraform`, installed on **All repositories** with **Administration: write**. Repo access is an **org** setting (Third-party Access → GitHub Apps); permissions are set in the **App's** settings, and the org must accept changes. Stricter: "Only select repositories" (least privilege).
- **Status:** `infra` is imported with `prevent_destroy` (done). The **ruleset** for `main` is written (branch `phase-4-ruleset`), not applied yet: PR required (0 approvals, since I can't approve my own PR), the 3 CI checks required (from GitHub Actions, `integration_id = 15368`, so nobody can post a fake ✅), branch up to date, linear history, no force-push, no deletion.
- **Still by hand forever:** the org and the GitHub App (Terraform needs the App to log in). Every company has a few bootstrap things; document them (ADR 0001).

> **One-liner:** Import makes Terraform adopt an existing resource without changing it (generate the config, clean it, plan must show 0 changes); a repo can manage itself safely because Terraform runs from a checkout and the API, with `prevent_destroy` as the guardrail.

## Commands

```
terraform output                         # all outputs
terraform output -raw server_ip          # one string
terraform output -json worker_ips        # a list
terraform state list                     # everything Terraform tracks
terraform state show multipass_instance.server   # full record of one resource
terraform init -migrate-state            # move state to a new backend
terraform force-unlock <LOCK_ID>         # clear a stuck lock
terraform plan -generate-config-out=generated.tf   # write code for import blocks
terraform plan -out=x.tfplan && terraform apply x.tfplan   # apply exactly what I reviewed
terraform init -backend=false && terraform validate        # CI: check code without state or login
git check-ignore -v terraform.tfstate    # prove state is gitignored
```
