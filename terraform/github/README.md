
# terraform/github

Manages the pragat-lab GitHub org as code: repos and their settings.

## Files

- versions.tf: the Terraform version and providers this folder needs, and how the provider logs in.
- main.tf: what should exist (resources). Coming next.

## Files Terraform creates

- .terraform/: downloaded providers. Not committed; `terraform init` makes it again.
- .terraform.lock.hcl: the exact provider versions. Committed, so everyone uses the same ones.
- terraform.tfstate: what Terraform created and owns. Never committed: it can hold secrets.

## State

State is local for now (terraform.tfstate in this folder, gitignored); see
docs/decisions/0002. Next it moves to HCP Terraform: org pragat-lab, project
pragat-lab-infra, workspace github, execution mode Local (Terraform runs on
this laptop; HCP only stores and locks the state). The workspace shares its
state with no other workspace.

## Logging in

Terraform logs in to GitHub as the GitHub App pragat-lab-terraform, and to
HCP Terraform with a user API token.

- The App ID and Installation ID are in infra/.env (gitignored).
- The GitHub App private key is in macOS Keychain, under pragat-lab-tf-key.
- The HCP Terraform token is in macOS Keychain, under hcp-terraform-token.
  It expires after 30 days; make a new one in HCP Terraform under
  Account settings > Tokens, and replace it in Keychain.

Each new terminal:
    cd ~/pragat-lab/infra
    source load-env.sh

load-env.sh holds only commands, no secrets: it reads the IDs from .env and
the two keys from Keychain, into this terminal only.

## Commands

- terraform init: download the providers. Once per folder, and after changing versions.
- terraform fmt: tidy the formatting.
- terraform plan: show what would change. Changes nothing.
- terraform apply: make the changes and update state.
- terraform destroy: delete everything this folder manages.

## Gotchas

- source is "integrations/github" (the publisher); owner is "pragat-lab" (our org).
- app_auth {} is a block: no "=".
- The env var is GITHUB_APP_INSTALLATION_ID, not GITHUB_INSTALLATION_ID.
- Run Terraform from the folder that holds the `.tf` files; it doesn't look in subfolders.
- Load credentials with `source load-env.sh`, not `./load-env.sh`: a script run with ./ sets the variables in a child shell, and they vanish when it ends.
