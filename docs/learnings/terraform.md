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
- **Status (done):** `infra` is imported with `prevent_destroy`, and `main` has an **active ruleset**: PR required (0 approvals, since I can't approve my own PR), the 3 CI checks required (from GitHub Actions, `integration_id = 15368`, so nobody can post a fake ✅), branch up to date, linear history, no force-push, no deletion. Both now live in the `protected-repo` module (below).
- **Proved:** a direct `git push` to `main` was rejected: `GH013: Repository rule violations found ... Changes must be made through a pull request ... 3 of 3 required status checks are expected.`
- **Still by hand forever:** the org and the GitHub App (Terraform needs the App to log in). Every company has a few bootstrap things; document them (ADR 0001).

> **One-liner:** Import makes Terraform adopt an existing resource without changing it (generate the config, clean it, plan must show 0 changes); a repo can manage itself safely because Terraform runs from a checkout and the API, with `prevent_destroy` as the guardrail.

## Modules: write a pattern once, use it many times

**The problem:** `infra` needed ~65 lines (repo + ruleset + `prevent_destroy`), and `gitops` needs the same. Copy-paste means every repo is a separate copy, and one day a fix lands in one copy and not the others.

**A module is a cookie cutter:** the shape is written once; each use only sets what differs. It's Terraform's version of an Ansible role.

| Ansible | Terraform |
|---|---|
| role (`roles/k3s_agent/`) | module (`modules/protected-repo/`) |
| `defaults/main.yml` | `variables.tf` (inputs, optional defaults) |
| `tasks/main.yml` | `main.tf` (what it creates) |
| `roles: - k3s_agent` | `module "gitops" { source = ... }` |
| Jinja2 `{% for %}` | `dynamic` block + `for_each` |

**Root vs module:** a **root** (`terraform/github/`, `terraform/vms/`) is a project I run `plan`/`apply` in: its own state, lock file and provider versions, so a mistake in one can't touch the other (separate blast radius). A **module** has no state; a root uses it.

### My module: `terraform/github/modules/protected-repo/`

```
versions.tf    which provider: source = "integrations/github", version = ">= 6.0"
variables.tf   the knobs: name, description, visibility (public), auto_init (false), required_checks ([])
main.tf        the shape: github_repository "this" + github_repository_ruleset "main"
```

- **`versions.tf` in every module:** without `source = "integrations/github"`, Terraform guesses `hashicorp/github` (doesn't exist) and `init` fails. A module sets only a **minimum** (`>=`); the root (`~> 6.0`) and the lock file pick the exact version.
- **Variables:** `type` is checked before anything runs; **no `default` = required**; read as `var.name`.
- **The repo (`"this"`, the habit for a module's one main thing):** the knobs plugged in, plus fixed settings for every repo: issues/projects/wiki on, secret scanning + push protection, `prevent_destroy` (must be a literal `true`, never a variable, so nobody can switch it off by passing a value).
- **The ruleset:** `repository = github_repository.this.name` (also tells Terraform: repo first, then ruleset).
- **`auto_init`** only matters when creating: a first commit so `main` exists for the ruleset and for Argo CD.
- **`required_checks`:** a repo without CI must not require checks, or nothing could ever merge.

### `dynamic` blocks: loops that write blocks

```hcl
dynamic "required_status_checks" {
  for_each = length(var.required_checks) > 0 ? [1] : []   # the "if": write it 1 time or 0 times
  content {
    strict_required_status_checks_policy = true

    dynamic "required_check" {
      for_each = var.required_checks                     # one block per check name
      content {
        context        = required_check.value            # the current item
        integration_id = 15368
      }
    }
  }
}
```

- `dynamic "X"` writes block `X` once per item in `for_each`; `content` is what goes inside.
- `cond ? A : B` is Terraform's if/else. `[1]` = a list with one item → write once; `[]` → don't write it.
- `X.value` is the current item, like `item` in a Jinja2 loop.

### Using it

```hcl
module "infra" {
  source      = "./modules/protected-repo"
  name        = "infra"
  description = "Infrastructure and GitOps for my home lab: Terraform, Ansible, k3s, Argo CD"

  required_checks = [
    "ansible",
    "terraform (terraform/github)",
    "terraform (terraform/vms)",
  ]
}
```

Everything inside a module copy gets a prefix in its address: `module.infra.github_repository.this` = copy `infra`, type, name.

### Refactoring without recreating: `moved`

Terraform matches code to state **by address**. Moving `infra` into the module changed its address, so without help Terraform would plan **destroy the old + create the new** (and `prevent_destroy` would make the plan fail).

```hcl
moved {
  from = github_repository.infra
  to   = module.infra.github_repository.this
}
```

`moved` = same object, new address: Terraform only **renames the entry in its state**; GitHub isn't touched. The finished `import` block had to go too (it pointed at the old address).

**How I did it:**

1. Built the module; `terraform init` (registers modules), `terraform validate` (note: validate only checks a module once something **uses** it).
2. Replaced the repo, ruleset and import blocks with `module "infra"` + 2 `moved` blocks.
3. `terraform plan` → `has moved to` ×2, **`0 to add, 0 to change, 0 to destroy`**, `40 unchanged attributes`, ruleset ID unchanged (`30545898`).
4. PR → green CI (required by the ruleset) → merge.
5. From `main`: `plan -out=moved.tfplan` → `apply moved.tfplan`. Apply was needed even with 0 changes: it **writes the new addresses into the state**. `terraform state list` now shows `module.infra.…`.
6. `moved` blocks stay for now (harmless after apply, a record of the rename).

**Levels, roughly:** resources/variables (beginner) → state, import, modules, `for_each`, `lifecycle` (intermediate, everyday) → `dynamic`, `moved`, refactoring without recreating, `terraform test` (advanced). Public modules exist too: `terraform-aws-modules/vpc/aws` builds a whole AWS network in ~15 lines.

> **One-liner:** A module is a cookie cutter (variables are the knobs, `dynamic` blocks are loops that write blocks); I moved `infra` into a `protected-repo` module with `moved` blocks, so Terraform only renamed its state and the plan showed 0 changes.

## Second repo from the module: `gitops`

The payoff of the module: a new protected repo is ~6 lines.

```hcl
module "gitops" {
  source      = "./modules/protected-repo"
  name        = "gitops"
  description = "What runs in my k3s cluster: Argo CD apps, manifests and Helm values"
  auto_init   = true
}
```

- `auto_init = true`: GitHub makes a first commit (a README), so `main` exists for the ruleset to protect.
- No `required_checks` yet (`gitops` has no CI), so the `dynamic` block wrote **no** `required_status_checks` block. Add the checks when its CI exists.
- `plan` → **2 to add**. Apply created the repo first, then the ruleset. I never wrote that order: the ruleset says `repository = github_repository.this.name`, so Terraform knew it depends on the repo (its **dependency graph**).
- State now tracks 5 things: the playground, `infra` + ruleset, `gitops` + ruleset.

**The ruleset blocked my own PR.** The PR failed `terraform fmt -check` (alignment), and GitHub refused to merge until a `terraform fmt` commit made CI green. Proof that the protection works on me too. Fix for next time: format-on-save in VS Code.

**Changing the module changes every repo that uses it.** One edit (e.g. turn on Dependabot alerts) → the next plan shows a change for `infra` **and** `gitops`. That's the power and the risk (a bad edit hits everything). Read the plan; in bigger setups, modules live in their own repo and each user pins a version with a git ref (`source = "git::https://...//protected-repo?ref=v1.2.0"`), so a change reaches repos one at a time.

**Why I run `apply` from my Mac, not CI:** state lives on my Mac, and GitHub's runners can't see it. A self-hosted runner could, but on a **public** repo a stranger's PR code could run on my machine. So CI only checks (fmt/validate/lint), and I apply from `main` with a saved plan. Production: remote state (S3/MinIO) + apply in CI after merge, or **Atlantis** (a bot that runs `plan` as a PR comment and `apply` on approval).

**Dependabot, two different things:**

| | Alerts | Version updates |
|---|---|---|
| What | Warns when something I use has a known vulnerability | Opens PRs to bump versions, even without a vulnerability |
| Turned on by | Repo setting (`vulnerability_alerts = true` in Terraform) | A `.github/dependabot.yml` file in the repo |

**`.tfplan` won't open in VS Code:** it's a binary file (a zip), made for Terraform, not humans. Read it with `terraform show x.tfplan` (or `-json` for tools). It can hold sensitive values: gitignored, and deleted after apply.

> **One-liner:** With the module, `gitops` was ~6 lines and 2 resources, made in the right order from the dependency graph; the ruleset even blocked my own unformatted PR.

## Third repo: `slm-text2sql` (an existing local project)

```hcl
module "slm_text2sql" {
  source      = "./modules/protected-repo"
  name        = "slm-text2sql"
  description = "Fine-tuning a small language model for text-to-SQL"
}
```

- **Public, on purpose.** On GitHub's free plan, rulesets don't work on private repos (they need a paid plan). `plan` can't catch that (it doesn't ask GitHub), so a private repo would be created and the ruleset would then fail on `apply`. Options were: public with protection, private without a ruleset (an `enable_ruleset` variable + `count`), or private and unprotected. Public won.
- **No `auto_init`**, because the code already existed locally. An empty repo means a plain first push; with a README commit from GitHub the two histories wouldn't match.
- The first push into an empty repo **creates** `main`, which the ruleset allows. After that, PRs only.
- Same flow: branch → `terraform init` (new module block) → `plan` (2 to add) → PR → green CI → merge → `plan -out` → `apply` → `rm` the plan.
- Before publishing the local project: files checked with `git status --short -uall`, data gitignored, no tokens, commit email fixed (see [git-and-workstation.md](git-and-workstation.md)).

## Managing a whole GitHub org as code

- Terraform **can't create** an org on Free/Team plans (no API); on **Enterprise Cloud** it can (`github_enterprise_organization`). The org + the App stay my hand-made bootstrap.
- It **can manage everything inside**: `github_organization_settings`, `github_organization_ruleset`, teams and memberships, repos, rulesets, Actions secrets.
- Same move as the repo: import → `-generate-config-out` → clean → plan 0 → apply. Check each resource's **Import** section for its ID format.
- Org settings need the App's **organization** Administration permission: a much bigger key (some companies use a separate App for it).
- Big companies keep one heavily protected central repo with a folder (and separate state) per org. Many split GitHub into orgs for security, audience and ownership (`aws` / `awslabs` / `aws-samples`; `kubernetes` / `kubernetes-sigs`). Kubernetes manages its orgs as YAML in the public `kubernetes/org` repo, applied by peribolos: joining = a PR. Same principle as Terraform: desired state in git, reconciled automatically.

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
terraform show x.tfplan                  # read a saved plan (it is binary)
terraform init -backend=false && terraform validate        # CI: check code without state or login
terraform init                           # again after adding a module or provider
terraform fmt -recursive                 # format, including modules/
terraform providers schema -json         # every field the editor's autocomplete knows
git check-ignore -v terraform.tfstate    # prove state is gitignored
```
