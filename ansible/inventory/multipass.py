#!/usr/bin/env python3
import argparse
import json
import subprocess

parser = argparse.ArgumentParser(description="Ansible inventory from Multipass")
group = parser.add_mutually_exclusive_group(required=True)
group.add_argument("--list", action="store_true", help="all groups and hosts")
group.add_argument("--host", help="variables for one host")
args = parser.parse_args()

if args.host:
    print(json.dumps({}))
    raise SystemExit(0)

result = subprocess.run(
    ["multipass", "list", "--format", "json"],
    capture_output=True, text=True, check=True,
)
data = json.loads(result.stdout)

inventory = {
    "server": {"hosts": []},
    "workers": {"hosts": []},
    "_meta": {"hostvars": {}},
}

for vm in data["list"]:
    name = vm["name"]
    if vm["state"] != "Running":
        continue
    if not vm["ipv4"]:
        continue
    if not name.startswith("k3s-"):
        continue
    ip = vm["ipv4"][0]
    if name == "k3s-server":
        inventory["server"]["hosts"].append(name)
    elif name.startswith("k3s-worker-"):
        inventory["workers"]["hosts"].append(name)
    else:
        continue
    inventory["_meta"]["hostvars"][name] = {"ansible_host": ip}

print(json.dumps(inventory, indent=2))