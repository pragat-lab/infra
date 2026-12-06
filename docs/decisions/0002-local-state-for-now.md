
# 0002: Terraform state stays local for now

Status: Accepted (temporary)
Date: 2026-12-06

## Context

Terraform keeps a state file that maps the code to the real resources it created.
State can be local (a file in the folder) or remote (a shared backend).

## Decision

Keep state local (terraform.tfstate, gitignored) during the learning phase.

## Why

- One person, one laptop, and nothing important managed yet.
- No extra setup.
- The state file can be opened and read, to learn what it holds.

## Cost

- No backup: if the file is lost, every resource must be brought back with terraform import.
- No locking: two runs at once could corrupt it.
- Plain text on disk, and it can hold secrets.
- CI cannot use it.

## Alternatives

- MinIO: S3-compatible, self-hosted. The next step.
- AWS S3: the common production choice. Later.
- HCP Terraform: managed and free. Considered; MinIO chosen for hands-on learning.

## Later

Move to MinIO with terraform init -migrate-state, then to S3.
This record will be marked Superseded when that happens.
