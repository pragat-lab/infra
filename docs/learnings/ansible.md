# Ansible

## What happens on a run

1. read `ansible.cfg`
2. run the inventory → groups + IPs
3. gather facts (SSH in, collect OS and IP info)
4. for each task, on all hosts in parallel:
   1. copy the module (a Python script) over SSH
   2. run it with python3
   3. read the JSON answer: `ok` / `changed` / `failed`
   4. delete the script
5. print the recap

- Agentless and push-based: nothing is installed on the servers except Python.
- Task by task, not host by host: task 1 runs on all hosts, then task 2.

## The pieces

| Piece | What it is | Example |
|---|---|---|
| **Module** | a Python script (PowerShell on Windows) that does one job and **checks before acting** | `apt`, `copy`, `template`, `systemd`, `get_url`, `slurp`, `fetch`, `command` |
| **Task** | one module call, written down with a name | `- name: Install tree` / `apt: name=tree state=present` |
| **Play** | which hosts + which tasks/roles | `hosts: server` + `roles: [k3s_server]` |
| **Playbook** | a file of plays, run top to bottom | `site.yml` |
| **Role** | a folder of tasks (+ defaults, templates, handlers) for one job | `roles/k3s_server/tasks/main.yml` |

- **Idempotent:** a module describes the *end state* ("tree present"), not an action ("install tree"). Run it 10 times, same result. Second run shows `ok`, not `changed`.
- **`command` / `shell` don't check first.** Make them safe with `creates: /path`. Don't use `command: mkdir` with `ignore_errors`; use the `file` module with `state: directory`.
- **Modules are Ansible's**, not Linux commands. They wrap Linux tools (apt, systemctl) and add check-first + ok/changed reporting.
- **Ansible `ping` ≠ Linux `ping`.** It logs in and runs Python.
- **`ansible` vs `ansible-playbook`:** one module typed by hand, vs a whole file from git.
- **Plays run in order**, which is how "server first, then workers join with its token" works.
- **Roles are not plays.** Roles hold tasks; a play in the playbook uses roles. Ansible finds roles by folder name, so the names must be exact.
- **Build order:** inventory + config first (prove `ping`), then one role + one play at a time, testing each step.

> **One-liner:** A module is a check-then-act script, a task is a named module call, a play maps hosts to tasks, a playbook runs plays in order, and a role packages tasks for one job.

## Inventory: where the hosts come from

| Way | How | Verdict |
|---|---|---|
| Copy IPs by hand | type them in a file | goes out of date without anyone noticing |
| Pass hosts from CI | `hosts: "{{ hostname }}"` + `-e hostname=...` (seen at work, Jenkins) | list lives outside git; easy to mistype |
| Terraform writes the file | `local_file` + `templatefile` | fine for small fixed setups, but a snapshot |
| **Dynamic inventory** | a script or plugin asks the live source every run | **production way** |

- **Why not Terraform output in production:**
  1. Autoscaling creates machines Terraform never sees; its state has no IPs for them.
  2. Things change outside Terraform (console fixes, replaced instances).
  3. Reading state needs access to state, which can hold secrets.
- **Tags/names are the contract**, not IPs. Terraform names or tags machines; Ansible finds them by name or tag, live.
- **Plays target group names** (`hosts: server`), and the inventory fills the groups. Nobody passes hosts by hand; narrow a run with `--limit`.
- **AWS:** `amazon.aws.aws_ec2` plugin, filtered by tags, grouped by role tag. Plugin filenames must end in `aws_ec2.yml`.
- **My lab:** `inventory/multipass.py` runs `multipass list --format json`, keeps Running VMs named `k3s-*`, and groups them into `server` / `workers`.
- **Script contract:**
  - It must be executable (`chmod +x`), with a `#!/usr/bin/env python3` first line.
  - `--list` prints JSON: groups plus `_meta.hostvars` (`ansible_host` = live IP).
  - `--host <name>` prints `{}`.
  - The filename is free; name it after its source.

> **One-liner:** In production Ansible asks the cloud API who exists right now, using tags; IPs are never written down.

### Groups, hosts, hostvars (like a contacts app)

```json
{
  "server":  { "hosts": ["k3s-server"] },                  ← label: who has it
  "workers": { "hosts": ["k3s-worker-1", "k3s-worker-2"] },
  "_meta": {                                                ← the cards folder (not a group)
    "hostvars": {
      "k3s-server":   { "ansible_host": "192.168.252.5" },  ← card: how to reach it
      "k3s-worker-1": { "ansible_host": "192.168.252.6" },
      "k3s-worker-2": { "ansible_host": "192.168.252.7" }
    }
  }
}
```

- **Host** = a machine, known by its **name** (that's what output shows: `ok: [k3s-server]`).
- **Group** = a label. `hosts` lists only the **names** that have it. `hosts: workers` in a play = everyone with that label.
- **`_meta.hostvars`** = one card per host. The underscore means "special, not a group".
- **`ansible_host`** = the IP Ansible actually SSHes to. The name stays; the IP can change, so it lives on the card, not in the group.
- **Why `_meta`:** without it, Ansible calls the script again for every host (`--host <name>`). With it, everything comes in one run.
- **Built-in groups:** `all` (every host, always) and `ungrouped` (hosts with no label). An empty `ungrouped` means every host got a label.

### My script, as built (`inventory/multipass.py`)

0. **Read the arguments (`argparse`)**. Ansible's contract:

   | Ansible runs | Expects |
   |---|---|
   | `--list` | all groups + `_meta` |
   | `--host <name>` | that host's variables only |

   - A mutually exclusive group with `required=True`: exactly one of the two. No argument, a typo or both → a usage error and **exit code 2**. Not 0 = failure, so Ansible and CI notice.
   - `--host` prints `{}` and stops (`raise SystemExit(0)`) before calling Multipass. Every host's variables are already in `_meta`, so there's nothing extra; Ansible never actually calls `--host` when `_meta` is present.
   - Why bother: follow the contract exactly, and **fail loudly on wrong input** rather than quietly returning something. `--help` comes for free.
1. `subprocess.run(["multipass", "list", "--format", "json"], capture_output=True, text=True, check=True)`
   - a list, not a string: no shell, so nothing gets misread
   - `capture_output`: catch the output instead of printing it
   - `text`: a string, not bytes
   - `check`: if multipass fails, stop with an error instead of returning an empty inventory, which would look like "no servers"
2. `json.loads(...)` → Python dict. `data["list"]` = the VMs; each has `name`, `state`, `ipv4` (a list, so the IP is `ipv4[0]`).
3. Start with empty groups + an empty `_meta.hostvars`.
4. Loop, with `continue` to skip a VM:
   - not `Running` (like AWS `instance-state-name: running`)
   - no IP yet
   - name not starting with `k3s-` (the "cluster tag")
5. Sort by name:
   - `k3s-server` → `server`
   - `k3s-worker-*` → `workers`
   - anything else → skipped
6. Write the card: `hostvars[name] = {"ansible_host": ip}`.
7. `print(json.dumps(inventory, indent=2))`: Ansible reads JSON, not Python.

**Proved live:** `multipass stop k3s-worker-2` → the script showed 2 hosts. `start` → back, same IP. `terraform plan` → "No changes" (stop/start doesn't disturb Terraform; cloud-init doesn't rerun; same host key).

**Moving to AWS later:** add `inventory/aws_ec2.yml` that builds the **same group names** from tags. Playbook and roles don't change. Group names are the contract.

**Why there's no `hosts.yml`:** `multipass.py` *is* my hosts file, built live. Both give Ansible the same groups and IPs.

| Static `hosts.yml` | Dynamic (`multipass.py`, `aws_ec2` plugin) |
|---|---|
| hosts and IPs typed by hand | asked from the source every run |
| goes stale when an IP changes or a VM is deleted | always current |
| fine for fixed servers that never change | VMs and the cloud |

Common production layout: **one inventory folder per environment** (`inventories/{dev,stage,prod}/` with their own `group_vars`), so prod must be named on purpose: `ansible-playbook -i inventories/prod site.yml`. On AWS each folder holds an `aws_ec2.yml` filtering by an `Environment` tag.

## Configuration

- `ansible.cfg` = project settings in git, so nobody types flags and everyone (me, CI) runs the same way.
- **Which config file is used:** the first found of `ANSIBLE_CONFIG` env → `./ansible.cfg` → `~/.ansible.cfg` → `/etc/ansible/ansible.cfg`. Run Ansible from `infra/ansible/`.
- **Override order:** command-line flag > env var > `ansible.cfg` > default.
- **Rule:** the same for everyone → `ansible.cfg`. Machine-specific or secret → env var.
  - cfg: `inventory`, `remote_user = ubuntu`, `ssh_args = -o StrictHostKeyChecking=accept-new`
  - env: `ANSIBLE_PRIVATE_KEY_FILE` (path differs on my Mac vs CI), via `.env` + `load-env.sh`
- **`accept-new`:** trust a VM the first time, refuse if its key changes later. Never `host_key_checking = False`.
- **`ansible.cfg` is optional:** every setting can also come from flags or env vars. A Jenkins job can pass `-i <inventory>`, `-e hostname=dev` and load the key with `sshagent`, with no cfg in the repo. Keeping it in a versioned cfg makes every run (by hand or CI) behave the same.
- **`ansible.cfg` does not pick roles.** It says where the hosts come from and how to log in. The playbook says what to run where.
- **Docs:** `ansible-config list` (all settings), `ansible-config dump --only-changed` (mine, and where each came from), `ansible-doc -t connection ssh`.
- **Reading `ansible-config dump --only-changed`:** each line is `SETTING(source) = value`. Mine:
  - `DEFAULT_HOST_LIST(ansible.cfg)`
  - `DEFAULT_REMOTE_USER(ansible.cfg)`
  - `ssh_args(ansible.cfg)`
  - `DEFAULT_PRIVATE_KEY_FILE(env: ANSIBLE_PRIVATE_KEY_FILE)`

  That's proof each setting comes from where I intended.
- **Deprecation warnings** (e.g. `oneline` / `tree` callbacks) come from Ansible's own built-in plugins being listed, not from my config. Don't turn them off with `deprecation_warnings=False`; they warn before something I *do* use breaks.

**Who decides what:**

```
ansible.cfg   → which inventory, which user, how to SSH
env var       → which key
ssh-agent     → keeps that key unlocked
multipass.py  → which VMs exist right now, in groups
site.yml      → which group gets which role
```

> **One-liner:** Shared settings live in `ansible.cfg` in git; machine-specific values and secrets come from env vars, so the same file works locally and in CI.

## Milestone: first ping (3 pongs)

`ansible all -m ping` → `SUCCESS` + `"ping": "pong"` on all 3. The whole chain works:

```
ansible.cfg → multipass.py (live groups + IPs) → SSH as ubuntu, key via the agent → python3 on the VM → JSON back
```

**Parallel, but printed one by one:**

- Ansible works on up to 5 hosts at once (`forks`, change with `-f`).
- Each result prints when that host finishes, so the order is "who finished first", not inventory order (worker-2 came first, server last).
- Compare `time ansible all -m ping` with `-f 1`.
- Remember: parallel across hosts, in order across tasks.

**Python interpreter warning:**

- Ansible *guessed* `/usr/bin/python3.12` on each VM, and warned that a future Python install could change the guess without anyone noticing.
- Production fix: **say it, don't let it guess.** `ansible_python_interpreter: /usr/bin/python3` (on Ubuntu this always points to the system Python).
- Don't hide it with `interpreter_python = auto_silent`; that keeps the guessing.

**`group_vars`: settings for a group of hosts**

```
inventory/
  multipass.py
  group_vars/
    all.yml     ← every host (group "all"); later also k3s_version
```

- Ansible loads `group_vars/` that sits next to the inventory automatically. The file name = the group name (`all.yml`, `server.yml`, `workers.yml`).
- The interpreter describes the **VMs**, so it goes with the inventory (`group_vars`), not in `ansible.cfg` (which is about how *my side* runs).

> **One-liner:** Three pongs means inventory, SSH, key and Python all work; Ansible ran them in parallel, and I pinned the Python interpreter in `group_vars` instead of letting it guess.

## First role: `k3s_server`

### Layout

```
ansible/
  ansible.cfg
  site.yml                  ← the playbook: next to ansible.cfg, NOT inside roles/
  roles/
    k3s_server/
      defaults/main.yml     ← values the steps use (k3s_version)
      tasks/main.yml        ← the steps, top to bottom
      templates/            ← (next) config files with blanks, Jinja2 .j2
    k3s_agent/              ← (later) workers
```

- `roles/` must hold **only role folders**. Ansible looks for `roles/` next to the playbook; `site.yml` inside `roles/` → "role not found".
- **`tasks/`** = the steps (module calls). The only folder a role really needs.
- **`defaults/`** = the role's knobs with safe default values. **Weakest** variable level: `group_vars` overrides them without editing the role, which is how one role serves many clusters.
- Variable names start with the role's topic (`k3s_...`), so they never clash with another role's.
- `{{ var }}` = "put the value here" (Jinja2).

### The play (`site.yml`)

```yaml
- name: Install k3s server
  hosts: server        # inventory group
  become: true         # root for every task (via sudo)
  roles:
    - k3s_server       # runs roles/k3s_server/tasks/main.yml in order
```

- A play lists **roles**, not tasks. The order of steps lives inside the role.
- **`become`** = run as another user, root by default, through `sudo`. It works without a password because cloud-init gave `ubuntu` passwordless sudo. Set once on the play, because every k3s step is system work. (Least privilege: if a play mixed root and non-root work, set it per task.)

### Pinning the k3s version

- `k3s_version: v1.37.4+k3s1`. `v1.37.4` = the Kubernetes version inside; `+k3s1` = k3s's 1st packaging of it.
- Found with `curl -s https://update.k3s.io/v1-release/channels/stable -o /dev/null -w '%{redirect_url}\n'`. This is k3s's channel server, which redirects to the release. Channels: `stable` (pick this), `latest`, `v1.xx`.
- **Why pin:** unpinned, the installer asks the channel and installs "whatever is newest today", so two runs a month apart give different clusters. Pinned = repeatable, and an upgrade becomes a reviewed one-line change.
- **Updating it:** Dependabot can't (it only knows package formats: Actions, Terraform providers, Docker, pip...). **Renovate** can, with a comment above the line: `# renovate: datasource=github-releases depName=k3s-io/k3s`. It opens a PR on new releases. Never auto-merge k3s upgrades: read the release notes, upgrade node by node.

### Task 1: download the installer

```yaml
- name: Download the k3s install script
  ansible.builtin.get_url:
    url: "https://raw.githubusercontent.com/k3s-io/k3s/{{ k3s_version }}/install.sh"
    dest: /usr/local/bin/k3s-install.sh
    mode: "0755"
```

- **`ansible.builtin.get_url`** = the module's full name (FQCN: collection + module). Plain `get_url` works, but the full name is the modern standard, `ansible-lint` asks for it, and it's unambiguous.
- **URL from the pinned release**, not `https://get.k3s.io` (which always serves the *newest* installer). Installer and version always match.
- **`dest: /usr/local/bin`**: the standard place for admin-installed programs (k3s itself lands at `/usr/local/bin/k3s`; the official k3s Ansible project uses this same path). Not `/tmp`: wiped on reboot, so it would re-download and report `changed` every time.
- **`mode: "0755"`**: executable (the next task runs it); only root can modify it, so no one can slip commands into a script root will run. Quoted, so YAML keeps it as text.
- Downloading and running are **two tasks**: one job each, so a failure points at the right cause.

### Running it: check, apply, apply again

```
ansible-playbook site.yml --check --diff   # dry run (like terraform plan): changed=1, nothing done
ansible-playbook site.yml                  # real: changed=1 (downloaded)
ansible-playbook site.yml                  # again: changed=0, ok (already there) = idempotent
ssh ubuntu@192.168.252.5 ls -l /usr/local/bin/k3s-install.sh
# -rwxr-xr-x 1 root root 38620 ...  → mode 0755 ✓, owned by root because of become ✓
```

**Reading the output:**

- `TASK [Gathering Facts]` runs first in every play.
- `TASK [k3s_server : Download...]` = `role : task name`.
- The **recap**: `ok` = tasks that ran fine; `changed` = tasks that changed the server; `unreachable` = SSH failed; `failed` = errors; `skipped` / `rescued` / `ignored` are for conditions and error handling.

> **One-liner:** A role keeps steps in `tasks/` and their values in `defaults/`; the play maps a group to roles with `become`; I pin the k3s version and fetch the installer from that exact release, and a second run showing `changed=0` proves it's idempotent.

## Workers join, and the kubeconfig comes home

`site.yml` now has 3 plays, run in order (hosts inside a play run in parallel):

| Play | Hosts | Does |
|---|---|---|
| 1 | server | `k3s_server` role: config, install, service, then **`slurp` the join token** into `k3s_server_token` (`no_log`) |
| 2 | workers | `k3s_agent` role: config with server URL + token (`0600`, `diff: false`), install with `INSTALL_K3S_EXEC=agent`, service `k3s-agent` |
| 3 | server | read `/etc/rancher/k3s/k3s.yaml`, write it **on my Mac** at `~/.kube/pragat-lab.yaml` (`0600`) with `127.0.0.1` → server IP |

**New pieces:**

- **`hostvars`**: one host reads another host's variables. The agent template uses `hostvars[groups['server'][0]]['k3s_server_token']` and `['ansible_host']`: no IP or token typed by hand. Works because play 1 ran first in the same run.
- **The secret never lands in git or on my Mac**: token goes server → Ansible memory → worker config file.
- **`no_log` vs `diff: false`**: `no_log` hides the whole task result (also errors) — right when the *result* is the secret (`slurp`). `diff: false` hides only the file diff — right when the secret is in a *templated file*, and errors stay readable.
- **`delegate_to: localhost`** + **`become: false`**: run this task on my Mac, as me (not root).
- **Why `slurp` + `copy`, not `fetch`**: I change the file after reading it. `fetch` + edit would differ from the server copy every run → `changed` forever. Building the final content and writing it once → `ok` on the next run.
- **`ROLES <none>`** on workers: the column reads `node-role.kubernetes.io/*` labels, and a node may not give itself a role label (NodeRestriction). Cosmetic.

**Why a kubeconfig instead of SSH:** the api-server (`:6443`) is the cluster's only door; the kubeconfig holds its address, the CA to check it, and my identity (here: admin cert). SSH + sudo gives the whole machine; the kubeconfig gives only the API, which is checked (RBAC) and can be logged. Production: no secret in the file, an `exec` plugin gets a short-lived token via SSO/OIDC; CI uses OIDC; Argo CD uses its in-cluster ServiceAccount. Without credentials the API answers `401 Unauthorized`.

```
export KUBECONFIG=~/.kube/pragat-lab.yaml
kubectl get nodes            # 3 Ready, from my Mac
kubectl get nodes -v=6       # see the HTTPS calls
```

> **One-liner:** play 1 installs the server and reads the token, play 2 lets the workers borrow it through `hostvars` and join, play 3 brings the admin kubeconfig to my Mac (`0600`, real IP); a second run with `changed=0` on all hosts proves the whole flow is idempotent.

## Linting: `ansible-lint`

| Tool | Checks |
|---|---|
| `ansible-playbook site.yml --syntax-check` | structure only |
| `ansible-lint` | best practices (uses yamllint for YAML style); profiles from `min` to `production` |
| `ansible-lint --fix` | the formatter: auto-fixes what is safe (newlines, `---`, FQCN). Always `git diff` after. |

What it caught in my first role (went from `min` to `production`):

- **`yaml[new-line-at-end-of-file]`**: Unix tools expect every line, including the last, to end with a newline. Fix once: VS Code "Files: Insert Final Newline".
- **`var-naming[no-role-prefix]`**: all roles share **one variable bag per host**, so two roles using `token` would silently overwrite each other. Role variables get the role's name as a prefix (`k3s_server_token`). A value **shared** by several roles (`k3s_version`) goes in `inventory/group_vars/all.yml` instead.
- It also caught a real bug: I had renamed a variable in the template but not in `defaults`, so the next run would have failed with "undefined variable".

**Ignore** the warnings at the top of the output (`CryptographyDeprecationWarning`, deprecated callbacks): they come from the tool's own install, not my code.

**Where it runs in production:** the editor (Red Hat's Ansible extension), a pre-commit hook, and CI on every PR.

> **One-liner:** `ansible-lint` is the code reviewer and `--fix` the formatter; prefix role variables to avoid clashes in the shared variable bag, put shared values in group_vars, and a refactor is safe when the next run shows `changed=0`.

## Commands

```
ansible --version                          # which ansible.cfg is used
ansible-config dump --only-changed         # what I changed, and from where
ansible-inventory --graph                  # who Ansible sees
ansible all -m ping                        # login + Python works
ansible all -m ping -f 1                   # one host at a time (compare speed)
./inventory/multipass.py --list            # what my inventory script returns
./inventory/multipass.py --host k3s-server # {} (vars already in _meta)
./inventory/multipass.py --help            # usage
ansible-doc <module>                       # manual + examples
ansible-doc -l                             # all installed modules
ansible-playbook site.yml --check --diff   # dry run, like terraform plan (--diff shows file content changes)
ansible-playbook site.yml                  # run; run twice → changed=0 proves idempotency
ansible-playbook site.yml --limit k3s-worker-1   # one host only
ansible-playbook site.yml -v               # more detail (-vvv shows SSH)
ansible-lint                               # best-practice check; aim for profile 'production'
ansible-lint --fix                         # auto-format, then git diff
```
