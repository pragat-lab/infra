# VMs and SSH

## Multipass

- **Why Multipass, not Docker:** k3s nodes in production are real machines with their own kernel, systemd, cloud-init and SSH. Multipass VMs behave like EC2; containers don't.
  - Docker (k3d, kind) is great for quick throwaway clusters to test apps, a different job.
- **How it works:** `multipass` CLI → Unix socket `/var/run/multipass_socket` → `multipassd` daemon → VMs. The same shape as `docker` → `docker.sock` → `dockerd`.
- **Its API is private** (gRPC, undocumented). The CLI with `--format json` is the supported way for scripts. EC2's API, by contrast, is public HTTPS. Docker's socket API is public and documented.

> **One-liner:** Multipass gives me EC2-like VMs on a laptop, so I practise the real node setup that containers would skip.

## SSH keys

- **Key pair**, made once by me with `ssh-keygen`, not by Terraform:
  - private key `~/.ssh/id_ed25519`: the key, never shared or committed, protected by a passphrase
  - public key `.pub`: the lock, safe to commit
- **One key opens all VMs**, because every VM gets the same lock. Nothing is mapped per host: the key is set once, and IPs are looked up live.

## cloud-init

- Built into Ubuntu cloud images (AWS, Azure, Multipass). On the **first boot only**, it reads a to-do list.
- Mine (`terraform/vms/cloud-init.yml`):
  1. user `ubuntu`, which is who I and Ansible log in as
  2. passwordless sudo, because Ansible `become` can't type passwords
  3. my public key → `/home/ubuntu/.ssh/authorized_keys`
  4. `python3`, because Ansible runs Python modules
- **Terraform** gives the **same** `cloud-init.yml` to every VM, so the same lock is on all of them.
- **A recreated VM** runs cloud-init again with the same file: same key, maybe a new IP.
- **Keep it minimal:** editing `cloud-init.yml` can make Terraform recreate VMs, because it only runs on first boot. Everything else goes to Ansible.

> **One-liner:** cloud-init puts the same public key on every VM at first boot, so one private key opens them all.

## Host keys

There are two kinds of key:

- **My key (user key):** proves *I* am me to the VM. It never changes.
- **The VM's host key:** proves *the VM* is the VM to me. It's generated fresh on first boot. That's the `yes` on the first connection, saved in `~/.ssh/known_hosts`.

A new VM means a new host key, so SSH warns "host key changed" (it could be an impostor). Clear the old one with `ssh-keygen -R <ip>`.

> **One-liner:** My key never changes; the VM's host key does on every rebuild, and that warning is a safety alarm.

## ssh-agent

- A background program holding **unlocked** keys in memory.
- Type the passphrase once (`ssh-add`); SSH asks the agent to sign, and the key never leaves the agent.
- **Env var vs agent are different jobs:**
  - `ANSIBLE_PRIVATE_KEY_FILE` says **which** key to use.
  - The agent keeps it **unlocked**.
  - A key with a passphrase needs both, because Ansible opens many connections and can't type passphrases.
  - A key without a passphrase (typical in CI) needs only the path.
- **macOS:** `ssh-add --apple-use-keychain ~/.ssh/id_ed25519` saves the passphrase in Keychain. After a reboot, rerun it (no prompt).

**How a login uses the agent:**

```
1. Server: "prove you own the key: sign this random challenge"
2. ssh:    asks the agent "please sign this"
3. Agent:  signs with the unlocked key, returns ONLY the signature
4. Server: checks the signature against the public key (authorized_keys) → in
```

- The key never leaves the agent; not even `ssh` sees it.
- Only programs running as my user can reach the agent (socket file permissions).
- **Ansible never talks to the agent.** It runs the normal `ssh` program, and `ssh` finds the agent through the env var **`SSH_AUTH_SOCK`** (the agent's socket path, which macOS sets at login).
- If the key from `ANSIBLE_PRIVATE_KEY_FILE` is loaded in the agent, `ssh` uses the agent and doesn't prompt. If the agent is empty, `ssh` asks for the passphrase and Ansible gets stuck.

> **One-liner:** The env var says which key, the agent keeps it unlocked and signs login challenges without handing the key out; Ansible runs `ssh`, and `ssh` finds the agent through `SSH_AUTH_SOCK`.

## Time on VMs

1. A VM **counts time itself**.
2. Mac sleeps → VMs **paused** → their clocks stop → they wake up behind (worker-2: ~9 hours).
3. A time service (`systemd-timesyncd`) asks an internet time server (NTP) for the real time and fixes the clock, but **only on its schedule** (up to ~30 minutes apart). So each VM gets fixed at a different moment, and `synced=yes` only means the *last* check worked.
4. Until it's fixed, anything that checks dates fails. **Certificates have a "valid from" date**: a worker whose clock is behind thinks the server's certificate is "not yet valid" and refuses to connect, so it can't join.
5. Fix: **chrony** with `makestep` (corrects big gaps immediately). Cloud images ship it by default. AWS rejects API calls if the clock is more than ~5 minutes off.

How I noticed: on the server, the node was 116 seconds old but its pods were 9 hours old. The clock jumped during the install, and the server's certificate was dated ~10 hours before I installed k3s.

> **One-liner:** Cluster nodes must agree on the time because certificates and tokens check dates; paused VMs freeze their clocks, so I use chrony, which fixes big gaps right away.

## Pods are not VMs

Pods are containers that Kubernetes creates and replaces all the time. They get no cloud-init and no SSH keys, nobody SSHes into them, and Ansible never touches them. Ansible works on **nodes** (VMs); Kubernetes and Argo CD work on **pods**.

## Commands

```
multipass list --format json                 # live truth
ssh -i ~/.ssh/id_ed25519 ubuntu@<ip> hostname     # prove the key works
ssh ubuntu@<ip> cat ~/.ssh/authorized_keys        # the lock on a VM
ssh ubuntu@<ip> cloud-init status                 # did first boot finish?
ssh-add -l                                   # keys in the agent
echo $SSH_AUTH_SOCK                          # where ssh finds the agent
ssh-add --apple-use-keychain ~/.ssh/id_ed25519
ssh-keygen -R <ip>                           # forget an old host key
```
