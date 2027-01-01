# Kubernetes reading list

The official pages to read, in order. Each is one page (~10-15 min): read the top and the examples, skip the deep reference parts for now.

**How to study:** read one page → try it on the lab cluster → check fields with `kubectl explain` → say it in one line out loud.

```
kubectl explain statefulset.spec
kubectl explain deployment.spec.strategy
```

## 1. The big picture

- [ ] [Cluster components](https://kubernetes.io/docs/concepts/overview/components/): control plane (api-server, etcd, scheduler, controller-manager) and node parts (kubelet, kube-proxy, container runtime)

## 2. Workloads: what runs pods

- [ ] [Deployment](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/): identical, replaceable pods; rolling updates (uses a ReplicaSet underneath)
- [ ] [StatefulSet](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/): fixed numbered names (`app-0`, `app-1`), own disk per pod, ordered start
- [ ] [DaemonSet](https://kubernetes.io/docs/concepts/workloads/controllers/daemonset/): exactly one pod on every node (log collectors, network agents)
- [ ] [Job](https://kubernetes.io/docs/concepts/workloads/controllers/job/): runs to completion, then stops
- [ ] Hands-on: [StatefulSet basics tutorial](https://kubernetes.io/docs/tutorials/stateful-application/basic-stateful-set/): do it on the lab cluster, delete `web-1`, watch it return as `web-1`

| | Deployment | StatefulSet |
|---|---|---|
| Pod names | random (`app-7d9f-x2k4p`) | fixed, numbered (`app-0`) |
| Replaced pod | new name | same name |
| Disk | shared or none | one per pod, follows it |
| Start order | all at once | 0, then 1, then 2 |

> **One-liner:** A Deployment runs identical, replaceable pods (taxis); a StatefulSet gives each pod a fixed name and its own disk (numbered lockers), so databases and Argo CD's controller use it.

## 3. Networking and config

- [ ] [Service](https://kubernetes.io/docs/concepts/services-networking/service/): a stable address in front of changing pods
- [ ] [ConfigMap](https://kubernetes.io/docs/concepts/configuration/configmap/): non-secret settings
- [ ] [Secret](https://kubernetes.io/docs/concepts/configuration/secret/): sensitive values (base64 is encoding, not encryption)
- [ ] [NetworkPolicy](https://kubernetes.io/docs/concepts/services-networking/network-policies/): firewall rules between pods

## 4. Security and extending Kubernetes

- [ ] [RBAC](https://kubernetes.io/docs/reference/access-authn-authz/rbac/): ServiceAccount (ID card), Role/ClusterRole (what's allowed, one namespace vs whole cluster), Binding (who gets it)
- [ ] [Custom resources / CRDs](https://kubernetes.io/docs/concepts/extend-kubernetes/api-extension/custom-resources/): teach Kubernetes new kinds, like Argo CD's `Application`

## 5. The tools in this lab

- [ ] [Helm basics](https://helm.sh/docs/intro/using_helm/): charts, values, releases, `helm template`
- [ ] [Argo CD core concepts](https://argo-cd.readthedocs.io/en/stable/core_concepts/): Application, sync, health, self-heal

## Later: the deep end

- [ ] [Kubernetes the Hard Way](https://github.com/kelseyhightower/kubernetes-the-hard-way): build a cluster by hand, no installer

## Reading what the cluster tells me

**`kubectl top nodes`** (numbers come from metrics-server, bundled with k3s):

```
NAME           CPU(cores)   CPU(%)   MEMORY(bytes)   MEMORY(%)
k3s-server     132m         6%       734Mi           37%
k3s-worker-1   2m           0%       185Mi           19%
```

- `m` = millicores: `1000m` = 1 CPU core. 132m on a 2-core server is ~6%.
- `Mi` = mebibytes (about MB). `MEMORY(%)` is of what the node can give to pods (a bit less than the VM's RAM).
- `top` shows what pods **use now**. The scheduler places pods by what they **request**: `kubectl describe node <name> | grep -A 8 "Allocated resources"`.

**Two checks before applying anything:**

```
kubectl apply --dry-run=server -f file.yaml   # the api-server validates it (CRD schemas too), creates nothing
kubectl explain deployment.spec.strategy      # field docs from my cluster, including CRDs
```

## Interview practice

- Deployment vs StatefulSet: when each? (API → Deployment, Postgres → StatefulSet)
- What does a DaemonSet guarantee?
- Role vs ClusterRole?
- What is a CRD, and give an example you used?
- Why is a Secret not secure by default?
- `kubectl top` says a node uses 40% memory, but a new pod stays Pending. Why? (requests vs usage)
