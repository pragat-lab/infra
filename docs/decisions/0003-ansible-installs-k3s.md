# 0003: Ansible installs k3s, with a live inventory from Multipass

Status: Accepted
Date: 2026-12-19

## Context

Terraform creates the VMs (0001, 0002, Phase 2). Something must install k3s on them,
start the server first, then join the workers with the server's token,
and later upgrade them one node at a time.
That tool also needs to know which VMs exist and how to log in to them.

## Decision

Ansible installs k3s. Two roles: k3s_server and k3s_agent, run by site.yml,
server play first, then workers. The k3s version is pinned in the role defaults,
and the installer is fetched from that exact k3s release.

The inventory is a script (inventory/multipass.py) that asks Multipass
which VMs are running on every run, keeps names starting with k3s-,
and groups them by name into server and workers. No IP is written down anywhere.
Terraform outputs are for people to read, not for Ansible.

Login: user ubuntu (made by cloud-init), my ed25519 key with a passphrase,
held unlocked by ssh-agent. The key path comes from ANSIBLE_PRIVATE_KEY_FILE (.env),
not from ansible.cfg. Host keys are checked (StrictHostKeyChecking=accept-new).

## Why

- Ansible can rerun safely, upgrade, and run steps in order across hosts.
- cloud-init runs only once, at first boot, so it can't upgrade or wait for the server's token.
- A live inventory can't go out of date. Terraform output is only what Terraform last saw.
- VM names act like cloud tags: Terraform names the machines, Ansible finds them by name.
  On AWS the same pattern is the aws_ec2 inventory plugin with tags.
- Shared settings are in git (ansible.cfg); the key path is per machine, so it's an env var.
- A pinned version gives the same cluster every time; an upgrade is a reviewed change.

## Alternatives

- cloud-init installs k3s: runs once, no upgrades, no ordering. Rejected.
- Packer golden image: one more tool, still needs a join step. Not now.
- k3sup: quick, but commands by hand, not config in git. Rejected.
- Terraform writes inventory.ini: simple, but a snapshot. Rejected for the live script.
- Hosts passed in by CI (-e hostname=...): the list lives outside git. Rejected.

## Cost

A small Python script to keep up (it follows Ansible's --list / --host contract).
Multipass has no inventory plugin, so the script calls the multipass CLI.

Ansible runs from my laptop for now. In CI it needs a runner that can reach the VMs
and its own key (see Later).

## Later

- CI: a separate CI key in a GitHub environment secret, on a runner that can reach the VMs.
- AWS: swap the inventory for aws_ec2.yml that builds the same group names from tags.
- Renovate opens a PR when a new k3s version is out.
