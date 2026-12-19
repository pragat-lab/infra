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

## Configuration

- `ansible.cfg` = project settings in git, so nobody types flags and everyone (me, CI) runs the same way.
- **Which config file is used:** the first found of `ANSIBLE_CONFIG` env → `./ansible.cfg` → `~/.ansible.cfg` → `/etc/ansible/ansible.cfg`. Run Ansible from `infra/ansible/`.
- **Override order:** command-line flag > env var > `ansible.cfg` > default.
- **Rule:** the same for everyone → `ansible.cfg`. Machine-specific or secret → env var.
  - cfg: `inventory`, `remote_user = ubuntu`, `ssh_args = -o StrictHostKeyChecking=accept-new`
  - env: `ANSIBLE_PRIVATE_KEY_FILE` (path differs on my Mac vs CI), via `.env` + `load-env.sh`
- **`accept-new`:** trust a VM the first time, refuse if its key changes later. Never `host_key_checking = False`.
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
ansible-playbook site.yml --check --diff   # dry run, like terraform plan
ansible-playbook site.yml --limit k3s-worker-1   # one host only
ansible-playbook site.yml -v               # more detail (-vvv shows SSH)
```
