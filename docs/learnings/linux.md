# Linux internals

## File permissions

```
-rwxr-xr-x
│└┬┘└┬┘└┬┘
│ │  │  └── others: r-x
│ │  └───── group:  r-x
│ └──────── owner:  rwx
└────────── type: - file, d folder, s socket, l link
```

- `r` read (open and look), `w` write (change), `x` execute (the kernel may run it as a program).
- Numbers: r=4, w=2, x=1. `chmod 755` = `rwxr-xr-x`, `chmod 644` = `rw-r--r--`.
- `chmod +x file` only flips a flag in the file's metadata; the content doesn't change.

## What happens when a program starts (`execve`)

Every program start goes through one kernel call: `execve(path, args, env)`. For `./multipass.py`, the kernel:

1. **Checks the `x` bit.** Missing → `Permission denied`.
2. **Reads the first bytes** to see what kind of program it is:
   - `\x7fELF` (Linux) or Mach-O (macOS) → a compiled binary: load it, run it
   - `#!` → a script with a **shebang** → step 3
   - anything else → `Exec format error`
3. **Shebang** `#!/usr/bin/env python3` → the kernel runs `/usr/bin/env python3 ./multipass.py`.

## `python3 file.py` vs `./file.py`

- **`python3 file.py`:** the program is `python3` (which has `x`); it only *reads* the file, so the file needs just `r`. **I** chose the interpreter.
- **`./file.py`:** the file itself is the program, so it needs `x` + a shebang. **The file** chooses the interpreter.
- Both end up as `python3 file.py`.

## Small details

- **`/usr/bin/env python3`, not `/usr/bin/python3`:** `env` searches `PATH`, so it finds Homebrew's python on my Mac and `/usr/bin/python3` on Ubuntu. Portable.
- **Why `./`:** a bare name only searches `PATH`, and the current folder isn't in `PATH`, on purpose. Otherwise a malicious `ls` in a downloaded folder would run instead of the real one.
- **macOS vs Linux:** the same Unix design; only the binary format differs (Mach-O vs ELF).

## Why Ansible needs the `x` on an inventory script

Ansible doesn't pick a language from the file extension, because inventory scripts can be Python, Bash, Go or anything else. Its rule:

- **executable** → run it with `--list` and read the JSON it prints
- **not executable** → parse it as an INI/YAML text inventory

The shebang decides the language; Ansible only wants JSON back.

> **One-liner:** The `x` bit lets the kernel run a file; for a script, the kernel reads the `#!` line and starts that interpreter with the file. Ansible uses "is it executable?" to decide "run it" vs "read it".

## Where files go (Filesystem Hierarchy Standard)

| Folder | For |
|---|---|
| `/usr/bin` | programs from the OS package manager (`apt` owns it; don't put my files here) |
| `/usr/local/bin` | programs the admin installs by hand (k3s, its installer) |
| `/opt` | big self-contained app bundles |
| `/etc` | config files (`/etc/rancher/k3s/config.yaml`) |
| `/tmp` | temporary, **wiped on reboot** |

- **`0755` vs `0777`:** a script root will run must be writable only by root; `0777` lets any user slip commands in.
- **In YAML, quote modes** (`"0755"`), or `0755` may be read as a number and changed.

## Root and sudo

- **root** = the admin user, allowed everything. Normal users can't write to system folders or manage services.
- **`sudo`** = run one command as root. Ansible's `become: true` does exactly this.
- **Passwordless sudo** (from cloud-init) is what lets automation use it.

## "No such file or directory" for the current folder

If a terminal is sitting in a folder that was deleted or replaced, programs that ask "where am I?" (`getcwd`) fail, even though the prompt still shows the folder name. Fix: `cd` into the folder again.

## Environment variables

- They live only in **one shell process** and its children. A new terminal starts without them, so rerun `source load-env.sh`.
- `source` runs a script **in the current shell** (so its variables stay); running it as `./load-env.sh` would set them in a child shell that exits immediately.
- `set -a` = export every variable defined after it, so programs started from the shell (Ansible, Terraform) can see them.

## Exit codes

- Every program ends with a number: **0 = success**, anything else = failure. `echo $?` shows the last one.
- **2** is the usual "wrong usage" code (Python's `argparse` uses it).
- Scripts, CI and Ansible decide "did it work?" from this number, not from the text printed. So a script should exit non-zero on failure, never print an error and exit 0.

## Commands

```
ls -l file                 # permissions
chmod +x file              # add execute
head -c 2 file | xxd       # 2321 = "#!" → a script with a shebang
file /bin/ls               # binary type (Mach-O / ELF)
file script.py             # "Python script text executable"
which env python3          # what the shebang will find
echo $?                    # exit code of the last command
```
