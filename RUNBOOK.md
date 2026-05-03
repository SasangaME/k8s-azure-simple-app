# Operations runbook

Day-2 procedures for the `k8s-azure-simple-app` AKS deployment. For
first-time setup (Terraform apply, initial image push, manifest apply), see
[README.md](README.md). This document assumes the cluster already exists and
`kubectl` is pointed at it.

> **Context assumed in every command below:**
> - Namespace: `simple-app`
> - Deployment: `simple-app`
> - Container port: `3000` (Service port `80`)
> - Ingress: `simple-app` (AGIC class `azure-application-gateway`)
> - AGIC add-on runs in `kube-system`

## Table of contents

- [Preflight — confirm you're on the right cluster](#preflight--confirm-youre-on-the-right-cluster)
- [Health checks](#health-checks)
- [View logs](#view-logs)
- [Deploy a new version](#deploy-a-new-version)
- [Roll back a deployment](#roll-back-a-deployment)
- [Restart pods without a code change](#restart-pods-without-a-code-change)
- [Scale the application](#scale-the-application)
- [Scale the node pool](#scale-the-node-pool)
- [Update a ConfigMap value](#update-a-configmap-value)
- [Upgrade the AKS cluster version](#upgrade-the-aks-cluster-version)
- [Upgrade or troubleshoot AGIC](#upgrade-or-troubleshoot-agic)
- [kubectl debugging cheatsheet](#kubectl-debugging-cheatsheet)
- [Incident playbooks](#incident-playbooks)
- [Teardown](#teardown)

---

## Preflight — confirm you're on the right cluster

Before running anything destructive, always verify context:

```bash
kubectl config current-context
kubectl cluster-info
az account show --query "{name:name, id:id}"
```

If the context is wrong, re-run:

```bash
az aks get-credentials --resource-group k8s-azure-simple-app-rg \
  --name k8s-azure-simple-app-aks --overwrite-existing
# or: $(cd terraform && terraform output -raw kubeconfig_command)
```

## Health checks

One-liner smoke test after any change:

```bash
APPGW_IP=$(kubectl -n simple-app get ingress simple-app -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
curl -fsS "http://$APPGW_IP/healthz" && echo OK
curl -fsS "http://$APPGW_IP/" | jq .
curl -fsS "http://$APPGW_IP/api/items" | jq .
```

Cluster-side:

```bash
kubectl -n simple-app get pods,svc,ingress,deploy
kubectl -n simple-app get pods -o wide                     # pod IPs + node
kubectl -n simple-app rollout status deploy/simple-app
kubectl -n simple-app top pods                             # needs metrics-server (default in AKS)
```

Application Gateway backend health (from Azure):

```bash
RG=$(cd terraform && terraform output -raw resource_group)
APPGW=k8s-azure-simple-app-appgw
az network application-gateway show-backend-health \
  --resource-group "$RG" --name "$APPGW" -o table
```

## View logs

```bash
# Stream all pods of the deployment
kubectl -n simple-app logs -l app=simple-app -f --tail=100

# Logs from a previous crashed container
kubectl -n simple-app logs -l app=simple-app --previous

# AGIC controller logs (for Ingress issues)
kubectl -n kube-system logs -l app=ingress-appgw -f

# AKS control plane logs (if Diagnostic Settings + Log Analytics are enabled)
# Use the Log Analytics workspace via Azure portal or `az monitor log-analytics query`.
```

## Deploy a new version

**Preferred — tag by Git SHA, never mutate `:latest`:**

```bash
SHA=$(git rev-parse --short HEAD)
ACR_NAME=$(cd terraform && terraform output -raw acr_name)
ACR_LOGIN_SERVER=$(cd terraform && terraform output -raw acr_login_server)

az acr login --name "$ACR_NAME"

docker build --platform linux/amd64 -t "$ACR_LOGIN_SERVER/k8s-azure-simple-app:$SHA" app/
docker push "$ACR_LOGIN_SERVER/k8s-azure-simple-app:$SHA"

kubectl -n simple-app set image deploy/simple-app api="$ACR_LOGIN_SERVER/k8s-azure-simple-app:$SHA"
kubectl -n simple-app rollout status deploy/simple-app --timeout=5m
```

The rolling update config in [k8s/deployment.yaml](k8s/deployment.yaml)
(`maxSurge=1, maxUnavailable=0`) keeps both replicas serving throughout.

**If the rollout stalls,** the readiness probe is failing on the new pods.
Inspect:

```bash
kubectl -n simple-app describe pod -l app=simple-app | tail -40
kubectl -n simple-app logs -l app=simple-app --tail=200
```

Then roll back (next section) while you fix the image.

## Roll back a deployment

```bash
kubectl -n simple-app rollout history deploy/simple-app
kubectl -n simple-app rollout undo deploy/simple-app
kubectl -n simple-app rollout undo deploy/simple-app --to-revision=3
kubectl -n simple-app rollout status deploy/simple-app
```

`revisionHistoryLimit: 5` in [k8s/deployment.yaml](k8s/deployment.yaml) means
only the last 5 revisions are retained — if you need older, restore from Git.

## Restart pods without a code change

Useful after updating a ConfigMap, or to clear process-local state. `envFrom`
does **not** auto-reload — a restart is required.

```bash
kubectl -n simple-app rollout restart deploy/simple-app
kubectl -n simple-app rollout status deploy/simple-app
```

## Scale the application

```bash
# Temporary / manual
kubectl -n simple-app scale deploy/simple-app --replicas=4

# Permanent — edit replicas in k8s/deployment.yaml, then:
kubectl apply -f k8s/deployment.yaml
```

> Declarative edits win: if you `kubectl scale` but leave `replicas: 2` in
> the YAML, the next `kubectl apply` will scale back down. For anything
> lasting, commit the change.

For autoscaling, add an HPA (not included in this repo):

```bash
kubectl -n simple-app autoscale deploy/simple-app --min=2 --max=6 --cpu-percent=70
kubectl -n simple-app get hpa
```

## Scale the node pool

Managed by Terraform. Do **not** change desired count in the Azure portal —
it drifts.

```bash
# Edit terraform/variables.tf: node_count / node_min_count / node_max_count
cd terraform
terraform plan
terraform apply
```

The cluster autoscaler is already enabled on the default pool, so during
spikes new nodes are added between `min_count` and `max_count` automatically.

Watch nodes join:

```bash
kubectl get nodes -w
```

## Update a ConfigMap value

Changes to env vars require a pod restart — `envFrom` does not hot-reload.

```bash
# Edit k8s/configmap.yaml, then:
kubectl apply -f k8s/configmap.yaml
kubectl -n simple-app rollout restart deploy/simple-app
```

## Upgrade the AKS cluster version

AKS supports in-place minor upgrades (e.g. 1.30 → 1.31), one minor at a time.

1. **Check available versions** —
   ```bash
   az aks get-versions --location eastus -o table
   ```
   Local `kubectl` should be within one minor of the target.
2. **Bump `kubernetes_version`** in [terraform/variables.tf](terraform/variables.tf).
3. **Apply:**
   ```bash
   cd terraform
   terraform plan          # expect control-plane + node pool changes
   terraform apply
   ```
   Control plane upgrade takes ~10 minutes. Node pool upgrade rolls nodes one
   at a time, respecting PodDisruptionBudgets (none are defined for this app —
   add one if availability during upgrades matters).
4. **Verify:**
   ```bash
   kubectl get nodes                                  # all Ready, new version
   kubectl -n simple-app rollout status deploy/simple-app
   curl -fsS "http://$APPGW_IP/healthz"
   ```

## Upgrade or troubleshoot AGIC

AGIC is an AKS add-on managed by Microsoft — its version tracks the AKS
control plane. There is no chart to bump; instead:

```bash
# Confirm the add-on is healthy
az aks addon show --resource-group $(cd terraform && terraform output -raw resource_group) \
  --name $(cd terraform && terraform output -raw cluster_name) \
  --addon ingress-appgw

# Inspect its identity (used when granting Contributor on the AppGw)
kubectl -n kube-system get pods -l app=ingress-appgw
kubectl -n kube-system logs -l app=ingress-appgw --tail=100
```

If AGIC is not reconciling, the most common causes are missing role
assignments — see [terraform/aks.tf](terraform/aks.tf) for the three required
ones (Contributor on AppGw, Reader on RG, Network Contributor on VNet).

## kubectl debugging cheatsheet

```bash
# Everything in the namespace
kubectl -n simple-app get all

# Why is this pod unhealthy? (events are at the bottom of the output)
kubectl -n simple-app describe pod -l app=simple-app

# Stream logs from every replica
kubectl -n simple-app logs -l app=simple-app -f --tail=100

# Shell into a running pod (read-only FS — writes must go to /tmp)
kubectl -n simple-app exec -it deploy/simple-app -- sh

# Reach the Service from your laptop without the Ingress
kubectl -n simple-app port-forward svc/simple-app 8080:80
curl http://localhost:8080/healthz

# Watch rollouts and recent events
kubectl -n simple-app rollout status deploy/simple-app
kubectl -n simple-app get events --sort-by=.lastTimestamp

# AGIC logs (if the Ingress has no IP)
kubectl -n kube-system logs -l app=ingress-appgw -f

# Copy a file out of a pod (e.g. a heap dump from /tmp)
kubectl -n simple-app cp simple-app-abc123:/tmp/heap.out ./heap.out
```

## Incident playbooks

### Pods in `ImagePullBackOff`

**Diagnose:**
```bash
kubectl -n simple-app describe pod -l app=simple-app | grep -A3 -i events
```

**Common causes:**
- Image placeholder never replaced — the tag still reads
  `ACR_LOGIN_SERVER/...`. Rerun the `sed` step from the
  [README](README.md) or use `kubectl set image`.
- Tag doesn't exist in ACR — `az acr repository show-tags --name <acr> --repository k8s-azure-simple-app`.
- AKS kubelet identity missing `AcrPull` — should already be granted by
  [terraform/acr.tf](terraform/acr.tf). Verify:
  ```bash
  az role assignment list --assignee $(az aks show -g <rg> -n <aks> \
    --query identityProfile.kubeletidentity.objectId -o tsv) -o table
  ```

### Pods `CrashLoopBackOff` immediately on start

**Diagnose:**
```bash
kubectl -n simple-app logs -l app=simple-app --previous
```

**Common causes:**
- **Architecture mismatch** (Apple Silicon dev machines) — verify:
  ```bash
  docker image inspect $ACR_LOGIN_SERVER/k8s-azure-simple-app:$TAG --format '{{.Architecture}}'
  ```
  If `arm64`, rebuild with `--platform linux/amd64` (or use `az acr build`).
- Missing required env var — check ConfigMap keys match what the app
  reads in [app/src/server.js](app/src/server.js).
- Port collision — app listens on `PORT` env var; Deployment exposes 3000.
  Ensure ConfigMap's `PORT` matches `containerPort`.

### Ingress has no IP after 5 minutes

**Diagnose:**
```bash
kubectl -n simple-app describe ingress simple-app
kubectl -n kube-system logs -l app=ingress-appgw --tail=100
```

**Common causes:**
- **AGIC role assignments missing** — AGIC's identity needs Contributor on
  the AppGw, Reader on the RG, and Network Contributor on the VNet. See
  [terraform/aks.tf](terraform/aks.tf).
- **AppGw subnet too small** — Application Gateway v2 needs ≥ /27. The
  default `10.20.10.0/24` is plenty.
- **AppGw and AKS in different VNets** — they must share a VNet (or be
  peered). This repo puts both in the same VNet.
- **Subscription quota** — Standard_v2 instances or Public IPs hitting region
  caps. Check `az vm list-usage -l <location>`.

### Application Gateway returns 502 / 503 even though pods are healthy

**Diagnose:**
```bash
az network application-gateway show-backend-health \
  --resource-group "$RG" --name "$APPGW" -o table
kubectl -n simple-app get endpoints simple-app
```

**Common causes:**
- Readiness probe failing — pods are `Running` but not in Service endpoints.
  Check `/readyz` (returns 503 for the first 3s after boot by design).
- AGIC backend pool out of sync — restart the AGIC pod:
  ```bash
  kubectl -n kube-system rollout restart deploy/ingress-appgw-deployment
  ```
- NSG on the AppGw subnet blocking ports 65200-65535 (used by AppGw v2 health
  infra). Don't attach a custom NSG that blocks these.

### `terraform destroy` hangs on subnet / public IP

The Application Gateway holds an ENI in the AppGw subnet and references the
public IP. AGIC may also have created additional probes/listeners. If
`terraform destroy` hangs:

**Fix:**
```bash
# Delete the Ingress (AGIC removes its mutations from the AppGw)
kubectl delete -f k8s/ingress.yaml || true

# Force-delete the Application Gateway if Terraform can't
az network application-gateway delete \
  --resource-group "$RG" --name k8s-azure-simple-app-appgw

# Then retry
cd terraform
terraform destroy
```

Prevention: always run the Ingress delete step in [Teardown](#teardown) first.

### `kubectl` returns `Unauthorized`

Your kubeconfig is stale, pointing at a destroyed cluster, or using an expired
AAD token.

```bash
$(cd terraform && terraform output -raw kubeconfig_command)
az account show                                    # confirm active subscription
kubectl auth can-i get pods -n simple-app
```

If RBAC complains about your AAD identity, add yourself to the
`Azure Kubernetes Service RBAC Cluster Admin` role on the cluster (or use
local accounts via `--admin`, not recommended in production).

### Node `NotReady` or disk pressure

```bash
kubectl describe node <node-name> | tail -40
kubectl top nodes
```

- **Disk pressure** — images / logs filling ephemeral storage. Cycle the
  node — VMSS will replace it:
  ```bash
  kubectl drain <node-name> --ignore-daemonsets --delete-emptydir-data
  az aks nodepool delete-machines --resource-group "$RG" \
    --cluster-name <aks> --nodepool-name default --machine-names <node-name>
  ```
- **Persistent `NotReady`** — `kubectl describe node` events plus
  `az aks nodepool show` will show the failure reason. As a last resort,
  delete the node from the VMSS and let autoscaler replace it.

## Teardown

**Order matters.** Delete the Ingress first so AGIC removes its rules from
the Application Gateway before Terraform tries to delete the gateway and its
subnet.

```bash
# 1. Delete the Ingress (AGIC strips listeners / pools from the AppGw; ~30s)
kubectl delete -f k8s/ingress.yaml

# 2. Remove the app (Deployment, Service, ConfigMap, namespace)
kubectl delete namespace simple-app

# 3. Destroy the Azure infrastructure
cd terraform
terraform destroy
```

If you skip step 1, `terraform destroy` may hang on the Application Gateway
or the AppGw subnet. See the
[incident playbook](#terraform-destroy-hangs-on-subnet--public-ip) for the
manual cleanup path.
