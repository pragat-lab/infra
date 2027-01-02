# Git and my workstation

Small setup things on my Mac that keep the lab safe: the right identity on commits, the right cluster for kubectl, and the right Python for the editor.

## Two identities: `gh` account vs commit email

- **`gh auth switch`** picks which account the GitHub CLI uses (PRs, API calls).
- **`git config user.email`** is stamped on every commit **on my laptop, before anything reaches GitHub**. It becomes public forever in a public repo.
- They are separate tools. Switching `gh` does **not** change the commit email.
- Terraform can't set it either: Terraform manages GitHub's side (repos, rulesets), the email is a laptop-side git setting.

**Fix once for every lab repo: `includeIf`**

```
# ~/.gitconfig-lab
[user]
    name = <my-github-user>
    email = <id>+<my-github-user>@users.noreply.github.com   # GitHub's private noreply address
```
```
git config --global includeIf."gitdir:~/pragat-lab/".path ~/.gitconfig-lab
```

- Any repo under `~/pragat-lab/` gets the lab identity; everywhere else keeps the global one.
- The trailing `/` matters: it means "everything below".
- So **lab repos must live under `~/pragat-lab/`**. A project elsewhere needs a local `git config user.email`.
- Check before the first commit: `git config user.email`, and after it: `git log --format="%an <%ae>" -1`.
- Also check tool-generated files: `uv init` copied my global email into `pyproject.toml` `authors`.

> **One-liner:** `gh` picks the CLI account, git's `user.email` signs commits; `includeIf` gives every repo under one folder the right identity automatically.

## Remotes: each repo folder has its own address book

- A **remote** is a nickname + URL in that repo's `.git/config`. **`origin`** is just the usual nickname for the main copy.
- `git clone` / `gh repo clone` add `origin` for me. A repo started locally (`git init`, `uv init`) needs `git remote add origin <url>`.
- Adding a remote is offline; GitHub is only contacted on push/pull.
- `git push -u origin main`: `-u` remembers the pairing, so later a plain `git push` / `git pull` knows where to go.
- My lab repos push over **HTTPS with `gh`** as the credential helper (no SSH key registered with GitHub on this Mac).

```
git remote -v                         # show this folder's remotes
git remote set-url origin <new-url>   # change it
```

## Moving a project safely

I moved an ML project into `~/pragat-lab/` with a copy, not a move, and checked before deleting anything:

```
rsync -a --exclude='.venv' ~/old/ ~/pragat-lab/new/
diff -r --exclude=.venv ~/old ~/pragat-lab/new     # no output = identical
cd ~/pragat-lab/new && uv sync                     # rebuild .venv from uv.lock
```

- A virtualenv stores **absolute paths**, so it breaks after a move. `uv.lock` rebuilds the exact same versions in seconds.
- Before the first push to a **public** repo, check every file that will be committed (`git status --short -uall`), that data and weights are gitignored, and scan for tokens and personal emails. **Every past commit** gets published, not just the last one.

## A rebase merge makes `main` look diverged

What happened: I committed on local `main` by mistake, then made a branch from there, opened a PR, and GitHub **rebase-merged** it.

- A rebase merge **re-creates** the commit on top of `main`, with a **new ID**.
- My local `main` still had the original ID → "ahead 1, behind 1", and `git pull` refused to guess.
- The ruleset didn't block the local commit: it only blocks **pushing** to `main`.

Fix, after proving the content is identical:

```
git diff main origin/main        # empty = same content
git reset --hard origin/main     # make local main exactly GitHub's
```

`--hard` throws away local changes, so only after checking. To stop surprise merge commits from `git pull`:

```
git config --global pull.ff only
```

**Habit:** branch first, then edit and commit. `git branch --show-current` (or the prompt) before committing. `git switch -c` creates the branch in whichever repo the terminal is in.

## "My files disappeared" after switching to `main`

What happened: I pushed a branch and opened a PR, then ran `git switch main && git pull` **before merging**. The new files vanished from VS Code.

- A branch is like a separate copy of the folder. `git switch main` swaps the files on disk to main's copy, which didn't have them yet.
- Nothing was lost: the commit was on the branch, locally and on GitHub (`git log --oneline origin/<branch>`).
- Argo CD only reads `main`, so the cluster hadn't seen them either.

Fix: merge the PR, then `git pull` on `main`.

**Order:** branch → edit → commit → push → PR → **merge** → `git switch main` → `git pull`.

## The right cluster for kubectl: `KUBECONFIG` + direnv

- kubectl reads `~/.kube/config` unless the `KUBECONFIG` environment variable points elsewhere. My lab file is `~/.kube/pragat-lab.yaml` (one file per cluster, so nothing gets overwritten).
- `export KUBECONFIG=...` only lasts for that terminal tab.
- **direnv** sets it only inside the lab folder:

```
brew install direnv
echo 'eval "$(direnv hook zsh)"' >> ~/.zshrc
echo 'export KUBECONFIG=$HOME/.kube/pragat-lab.yaml' > ~/pragat-lab/.envrc
direnv allow ~/pragat-lab
```

- `cd ~/pragat-lab` → loaded; `cd ~` → unloaded. A lab command can't hit another cluster by accident, and the reverse.
- `direnv allow` is a safety check: a new or changed `.envrc` is blocked until approved, so a cloned repo can't run commands silently.
- `$HOME` instead of `~` inside the value, because `~` doesn't always expand there.
- `~/pragat-lab` itself is not a git repo, so `.envrc` is never committed.
- Before installing anything: `kubectl config current-context` / `get-contexts` / the server address. My `~/.kube/config` only held an old minikube entry with no current context.

> **One-liner:** direnv sets `KUBECONFIG` only inside the lab folder, so kubectl and Helm can only reach the lab cluster from there.

## Editor and Python

- VS Code's interpreter choice is **per workspace** (the folder opened). It only auto-finds a `.venv` at the workspace root: open the project folder on its own (`code ~/pragat-lab/slm-text2sql`), or use "Enter interpreter path".
- `uv sync` makes `.venv` match `uv.lock` (run after pulls or branch switches). `uv add` updates `pyproject.toml` + `uv.lock` and installs. `uv run` uses `.venv` without activating.
- A `(project-name)` prefix in the prompt = a venv is active in that tab; `deactivate` to leave.
- **Docker on a Mac runs in a Linux VM that can't use the Mac GPU**, so training in Docker is CPU-only. Use `.venv` for editing and local training, Docker for serving and deploying.
- Extensions: YAML (Red Hat) and Kubernetes (Microsoft) for manifests; Ansible (Red Hat) picks the right schema for role files and runs ansible-lint while typing.
- `.ansible/` in a repo is ansible-lint's cache folder; gitignored.
