#!/usr/bin/env python3
import json
import subprocess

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