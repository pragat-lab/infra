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

## Commands

```
terraform output                         # all outputs
terraform output -raw server_ip          # one string
terraform output -json worker_ips        # a list
terraform state list                     # everything Terraform tracks
terraform state show multipass_instance.server   # full record of one resource
terraform init -migrate-state            # move state to a new backend
terraform force-unlock <LOCK_ID>         # clear a stuck lock
```
