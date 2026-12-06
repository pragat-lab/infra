
# 0001: Terraform logs in to GitHub as a GitHub App

Status: Accepted
Date: 2026-12-06

## Context

Terraform needs a credential to manage the pragat-lab GitHub org.
The options were a personal access token (PAT), an OAuth App, or a GitHub App.

## Decision

Use a GitHub App (pragat-lab-terraform), installed on the pragat-lab org,
with one permission: repository Administration, read and write.
The private key is kept in macOS Keychain and loaded into the environment
only when Terraform runs. The App ID and Installation ID are in .env (gitignored).

## Why

- It is not tied to a person, so it keeps working if an account changes.
- It has only the permissions it needs.
- The work is done with one-hour tokens, so a leaked token expires quickly.
- A leaked key can be deleted in the app's settings in one click.
- GitHub's logs show the app, not a person.

## Alternatives

- Classic PAT: acts as me, broad access, often never expires. Rejected.
- Fine-grained PAT: limited, but still acts as me and lives for weeks. Rejected.
- OAuth App: built for websites acting on behalf of a signed-in user. Wrong tool.

## Cost

More setup: create the app, install it, store the key, load three env vars.
Paid once, worth it.

GitHub's log shows the app, not the person who ran Terraform.
While Terraform runs from a laptop, that link is missing.
Fixed when apply runs only in CI after a reviewed PR:
the commit, the PR and the CI run then record who and why.

## Later

In CI, the key moves to GitHub Actions secrets.
