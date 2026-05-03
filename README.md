# k8s-azure-simple-app

A Node.js REST API deployed to Azure Kubernetes Service (AKS) as a hands on
practice project. The goal is pedagogical: every cloud, cluster, and workload
primitive is visible and annotated, so you can trace a request end-to-end from
the public Application Gateway, through the Service, into a pod, and out to a
response.

- **Infrastructure** — Resource Group, VNet, AKS, ACR, Application Gateway,
  Workload Identity (OIDC), and the AGIC add-on are provisioned with
  [**Terraform**](terraform/).
- **Application** — an [Express REST API](app/src/server.js) packaged with a
  multi-stage [Dockerfile](app/Dockerfile) for a small, non-root runtime image.
- **Workload** — deployed with raw [Kubernetes manifests](k8s/) (no Helm, no
  Kustomize) so every field — probes, resource limits, security context, AGIC
  annotations — is explicit.

## Table of contents

- [What you practice](#what-you-practice)
- [Architecture](#architecture)
- [Repository layout](#repository-layout)
- [Prerequisites](#prerequisites)
- [The application](#the-application)
- [Kubernetes manifests](#kubernetes-manifests)
- [Terraform resources](#terraform-resources)
- [Identity and access](#identity-and-access)
- [Step 1 — Provision infrastructure](#step-1--provision-infrastructure)
- [Step 2 — Build and push the image to ACR](#step-2--build-and-push-the-image-to-acr)
- [Step 3 — Update the Deployment image and apply manifests](#step-3--update-the-deployment-image-and-apply-manifests)
- [Step 4 — Reach the API](#step-4--reach-the-api)
- [Configuration reference](#configuration-reference)
- [Operations](#operations)
- [Production hardening notes](#production-hardening-notes)

## What you practice

- Creating an AKS cluster with Terraform (VNet + system node pool + add-ons)
- Building and pushing a container image to Azure Container Registry
- Deployments with resource requests/limits and zero-downtime rolling updates
- ConfigMaps for environment configuration
- ClusterIP Service for in-cluster traffic
- Ingress backed by an Application Gateway via the AGIC add-on
- Liveness, readiness, and startup probes, wired to real HTTP endpoints
- Pod `securityContext`: non-root, read-only root filesystem, dropped
  capabilities, seccomp `RuntimeDefault`
- Workload Identity — OIDC issuer + federated credentials, ready for apps that
  need to call Azure APIs without storing secrets in pods
- `kubectl` debugging workflows: `logs`, `describe`, `exec`, `port-forward`,
  `get events`
- Clean teardown without orphaning Application Gateway / Public IP resources

## Architecture

### Request path (runtime)

```mermaid
flowchart TD
    user([👤 Client])
    user -->|HTTP :80| appgw

    subgraph azure["☁️ Azure · eastus"]
        subgraph rg["Resource Group · k8s-azure-simple-app-rg"]
            subgraph vnet["VNet 10.20.0.0/16"]
                subgraph appgwsub["AppGw subnet 10.20.10.0/24"]
                    appgw["🌐 Application Gateway v2<br/><i>public · Standard_v2</i><br/>reconciled by AGIC add-on<br/>from k8s/ingress.yaml"]
                end
                subgraph akssub["AKS subnet 10.20.1.0/24"]
                    subgraph aks["AKS cluster · system pool · Standard_B2s × 2"]
                        svc["🔀 Service<br/><b>simple-app</b> · ClusterIP :80"]
                        subgraph deploy["Deployment · simple-app · 2 replicas<br/>rolling update maxSurge=1 maxUnavailable=0"]
                            pod1["🟢 Pod 1<br/>:3000"]
                            pod2["🟢 Pod 2<br/>:3000"]
                        end
                        svc --> pod1
                        svc --> pod2
                    end
                end
                appgw -->|backend pool: pod IPs<br/>direct via Azure CNI Overlay| pod1
                appgw -->|backend pool: pod IPs<br/>direct via Azure CNI Overlay| pod2
            end
            acr[("🗄️ ACR<br/>k8sazuresimpleapp&lt;rand&gt;.azurecr.io")]
            aks -.AcrPull.-> acr
        end
    end

    classDef azure fill:#e3f2fd,stroke:#1565c0,stroke-width:1px,color:#000
    classDef rg fill:#fff3e0,stroke:#ff9800,stroke-width:1px,color:#000
    classDef vnet fill:#e8f5e9,stroke:#43a047,stroke-width:1px,color:#000
    classDef appgwsub fill:#fffde7,stroke:#fbc02d,stroke-width:1px,color:#000
    classDef akssub fill:#e1f5fe,stroke:#0288d1,stroke-width:1px,color:#000
    classDef aks fill:#f3e5f5,stroke:#8e24aa,stroke-width:1px,color:#000
    classDef deploy fill:#ede7f6,stroke:#5e35b2,stroke-width:1px,color:#000
    class azure azure
    class rg rg
    class vnet vnet
    class appgwsub appgwsub
    class akssub akssub
    class aks aks
    class deploy deploy
```

### Image delivery (build time)

```mermaid
flowchart LR
    dev([💻 Developer])
    src["📄 app/ source"]
    img["📦 OCI image<br/>linux/amd64"]
    acr[("🗄️ ACR<br/>k8s-azure-simple-app:&lt;sha&gt;")]
    kctl["⚙️ kubectl apply<br/>/ set image"]
    deploy["🚀 Deployment<br/>pulls image (AcrPull)"]

    dev --> src
    src -->|docker build| img
    img -->|az acr login + docker push| acr
    acr -->|imagePullPolicy| deploy
    dev --> kctl --> deploy

    classDef box fill:#e3f2fd,stroke:#1565c0,stroke-width:1px,color:#000
    class src,img,acr,kctl,deploy box
```

## Repository layout

```
k8s-azure-simple-app/
├── app/                        # Node.js Express app
│   ├── .dockerignore
│   ├── Dockerfile              # multi-stage: deps → runtime, non-root user
│   ├── package.json            # single dep: express
│   └── src/
│       └── server.js           # HTTP handlers + liveness/readiness + graceful shutdown
├── k8s/                        # Kubernetes manifests, applied in this order
│   ├── namespace.yaml          # simple-app namespace
│   ├── configmap.yaml          # app env vars
│   ├── deployment.yaml         # pod spec, probes, securityContext, resources
│   ├── service.yaml            # ClusterIP fronting the pods
│   └── ingress.yaml            # AGIC ingress with healthcheck annotations
├── terraform/                  # Azure infrastructure
│   ├── versions.tf             # providers + (commented) AzureRM state backend
│   ├── providers.tf            # azurerm + azuread providers
│   ├── variables.tf            # location, CIDRs, node sizing, etc.
│   ├── outputs.tf              # ACR login server, kubeconfig command, AppGw IP
│   ├── network.tf              # Resource Group + VNet + 2 subnets + AppGw public IP
│   ├── aks.tf                  # AKS cluster + AGIC add-on + role assignments
│   ├── acr.tf                  # ACR + AcrPull binding to kubelet identity
│   └── appgw.tf                # Application Gateway v2 (AGIC overwrites listeners/pools)
├── RUNBOOK.md
└── README.md
```

## Prerequisites

- **Azure** — a subscription with permissions to create resource groups, AKS,
  ACR, VNets, public IPs, and role assignments. `az account show` should
  succeed.
- **Tools** —
  - `terraform` ≥ 1.6
  - `azure-cli` (`az`) — logged in via `az login`
  - `kubectl` (version compatible with the cluster — default is 1.30)
  - `docker` (with buildx if you're on Apple Silicon)
- **Subscription** — pick the right one before applying:
  ```bash
  az account set --subscription "<subscription-id-or-name>"
  ```
- **Region** — defaults to `eastus`. Override via `-var location=...`.
- **Budget awareness** — a running AKS cluster + Application Gateway v2 + a
  static Public IP is not free. Destroy when you're done practicing.

## The application

Source: [app/src/server.js](app/src/server.js)

A minimal Express server that exposes:

| Method | Path         | Purpose                                                                 |
|--------|--------------|-------------------------------------------------------------------------|
| GET    | `/`          | Returns `{ message, env, hostname }` — hostname proves which pod served |
| GET    | `/api/items` | Returns a tiny hard-coded list of items                                 |
| GET    | `/healthz`   | Liveness endpoint — always `200` once the process is up                 |
| GET    | `/readyz`    | Readiness endpoint — returns `503` for the first 3s after boot, then `200` |

Environment variables consumed by the app (all have safe fallbacks for local
runs):

| Var           | Source             | Default                | Description                             |
|---------------|--------------------|------------------------|-----------------------------------------|
| `PORT`        | ConfigMap          | `3000`                 | Listen port                             |
| `APP_NAME`    | ConfigMap          | `k8s-azure-simple-app` | Returned by `/`                         |
| `APP_ENV`     | ConfigMap          | `development`          | Returned by `/`                         |
| `LOG_LEVEL`   | ConfigMap          | `info`                 | (Reserved — not wired to a logger yet)  |

Graceful shutdown: `SIGTERM`/`SIGINT` stop accepting new connections and drain
in-flight requests before exiting. This pairs with the Deployment's
`terminationGracePeriodSeconds: 30` so rolling updates don't cut connections.

### Dockerfile notes

[app/Dockerfile](app/Dockerfile) is a two-stage build: deps → runtime on
`node:20-alpine`, dropping to a non-root `app` user with a local `HEALTHCHECK`
for `docker run` use; AKS uses its own probes.

## Kubernetes manifests

All live in [k8s/](k8s/) and target the `simple-app` namespace.

### [namespace.yaml](k8s/namespace.yaml), [configmap.yaml](k8s/configmap.yaml), [deployment.yaml](k8s/deployment.yaml), [service.yaml](k8s/service.yaml)

Standard pieces — a dedicated namespace, env vars in a ConfigMap, a
Deployment with security context / probes / resource requests / rolling update
strategy, and a ClusterIP Service in front of the pods. The image placeholder
in `deployment.yaml` is `ACR_LOGIN_SERVER/k8s-azure-simple-app:latest`;
replace it with the ACR login server output by Terraform.

### [ingress.yaml](k8s/ingress.yaml)

`ingressClassName: azure-application-gateway` tells the AGIC add-on to
reconcile the supplied Application Gateway from this Ingress. Key annotations:

- `kubernetes.io/ingress.class: azure/application-gateway` — legacy class
  marker AGIC still reads.
- `appgw.ingress.kubernetes.io/backend-protocol: http` — pods speak plain HTTP.
- `appgw.ingress.kubernetes.io/health-probe-path: /healthz` — Application
  Gateway's own probe, independent of the Kubernetes readinessProbe.
- `appgw.ingress.kubernetes.io/health-probe-status-codes: 200-299` — expected
  range for healthy.

Because Azure CNI Overlay assigns pod IPs from a separate space, AGIC sets the
backend pool to **pod IPs directly** — no NodePort indirection.

### Service types — why Ingress, not LoadBalancer

A `LoadBalancer` Service on AKS provisions an Azure Standard Load Balancer
(L4). It works for raw TCP exposure, but it can't do host/path routing, TLS
termination, or WAF. For HTTP workloads you want an L7 entrypoint, which is
why this repo fronts the Service with an Application Gateway via an Ingress.

## Terraform resources

All files live in [terraform/](terraform/).

| File                                    | What it creates                                                                                |
|-----------------------------------------|------------------------------------------------------------------------------------------------|
| [versions.tf](terraform/versions.tf)    | Required providers (`azurerm`, `azuread`, `random`); optional AzureRM state backend (commented). |
| [providers.tf](terraform/providers.tf)  | AzureRM + AzureAD providers; current-client data source.                                       |
| [variables.tf](terraform/variables.tf)  | Inputs — location, CIDRs, K8s version, node sizing, AppGw SKU, tags.                           |
| [outputs.tf](terraform/outputs.tf)      | `acr_login_server`, `kubeconfig_command`, `appgw_public_ip`, `cluster_name`, etc.              |
| [network.tf](terraform/network.tf)      | Resource Group + VNet + AKS subnet + AppGw subnet + AppGw public IP.                           |
| [aks.tf](terraform/aks.tf)              | AKS cluster (Azure CNI Overlay, OIDC + Workload Identity, AGIC add-on, autoscaler).            |
| [acr.tf](terraform/acr.tf)              | ACR (Standard SKU) + `AcrPull` role for the AKS kubelet identity.                              |
| [appgw.tf](terraform/appgw.tf)          | Application Gateway v2 with placeholder listener/rule (AGIC overwrites; `ignore_changes`).     |

## Identity and access

Four distinct identities are in play. Nothing in this repo uses static
credentials — every component authenticates with an Azure AD identity it owns.

| Identity                  | Created by                                  | Granted                                                                  | Used for                                                       |
|---------------------------|---------------------------------------------|--------------------------------------------------------------------------|----------------------------------------------------------------|
| AKS control plane         | `azurerm_kubernetes_cluster.identity` (SystemAssigned) | Implicit access to manage LB, disks, VNet on your behalf       | Internal cluster operations                                    |
| Kubelet identity          | AKS (auto, user-assigned)                   | `AcrPull` on the registry — see [acr.tf](terraform/acr.tf)               | Pulling images from ACR with no `imagePullSecrets`             |
| AGIC add-on identity      | AGIC add-on (auto, user-assigned)           | `Contributor` on AppGw, `Reader` on RG, `Network Contributor` on VNet — see [aks.tf](terraform/aks.tf) | Reconciling listeners/rules/backend pools on the App Gateway from `Ingress` resources |
| Workload Identity (per app) | You, when the app needs to call Azure APIs | A federated credential bound to a `(namespace, serviceaccount)` pair     | Pods exchange a projected SA token for an AAD access token — no secrets on disk |

Workload Identity is enabled at the cluster level (`oidc_issuer_enabled` +
`workload_identity_enabled` in [aks.tf](terraform/aks.tf)) so pods can later
authenticate to Key Vault, Storage, etc. without static credentials. This app
doesn't currently call any Azure API, so no federated credential is wired up
yet — see the hardening notes for the recommended Key Vault CSI flow.

Your own AAD identity (from `az login`) is the fifth implicit actor: Terraform
uses it to create everything, and `az aks get-credentials` writes a kubeconfig
that authenticates to the API server with the same token.

## Step 1 — Provision infrastructure

```bash
az login
az account set --subscription "<subscription-id-or-name>"

cd terraform
terraform init
terraform apply
```

Expect ~10–15 minutes for AKS + Application Gateway to come up on a first
apply. Outputs you'll use next:

```bash
terraform output -raw acr_login_server     # e.g. k8sazuresimpleapp123456.azurecr.io
terraform output -raw kubeconfig_command   # az aks get-credentials ...
terraform output -raw appgw_public_ip      # public IP for the App Gateway
```

Wire kubectl to the new cluster:

```bash
$(terraform output -raw kubeconfig_command)
kubectl get nodes
```

You should see 2 nodes in `Ready` state. If not, jump to the troubleshooting
section in [RUNBOOK.md](RUNBOOK.md).

## Step 2 — Build and push the image to ACR

```bash
cd ../app

ACR_NAME=$(cd ../terraform && terraform output -raw acr_name)
ACR_LOGIN_SERVER=$(cd ../terraform && terraform output -raw acr_login_server)

# Authenticates docker to the registry using your AAD identity.
az acr login --name "$ACR_NAME"

docker build --platform linux/amd64 -t k8s-azure-simple-app:latest .
docker tag k8s-azure-simple-app:latest "$ACR_LOGIN_SERVER/k8s-azure-simple-app:latest"
docker push "$ACR_LOGIN_SERVER/k8s-azure-simple-app:latest"
```

`--platform linux/amd64` matters on Apple Silicon: the default node pool uses
`Standard_B2s` (x86_64), so an arm64 image would `exec format error` on start.
Switch to `Standard_D2pds_v5` (or any `*p*` SKU) + an `arm64` image if you
prefer Ampere.

Tip — for a one-shot ACR build that skips the local `docker build` entirely:

```bash
az acr build --registry "$ACR_NAME" --image k8s-azure-simple-app:latest .
```

## Step 3 — Update the Deployment image and apply manifests

Replace the placeholder image in `k8s/deployment.yaml` with the real ACR login
server:

```bash
cd ../k8s
sed -i.bak "s#ACR_LOGIN_SERVER#${ACR_LOGIN_SERVER}#" deployment.yaml
rm deployment.yaml.bak
```

Apply manifests in dependency order (namespace first, then the config the
Deployment mounts, then the workload, then Service + Ingress):

```bash
kubectl apply -f namespace.yaml
kubectl apply -f configmap.yaml
kubectl apply -f deployment.yaml
kubectl apply -f service.yaml
kubectl apply -f ingress.yaml
```

Watch the rollout:

```bash
kubectl -n simple-app rollout status deploy/simple-app
kubectl -n simple-app get pods,svc,ingress
```

## Step 4 — Reach the API

AGIC typically takes ~30–60 seconds to reconcile the Application Gateway after
the Ingress is applied. Get its public IP (this is also Terraform output
`appgw_public_ip`):

```bash
APPGW_IP=$(kubectl -n simple-app get ingress simple-app \
  -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
```

Then hit the endpoints:

```bash
curl http://$APPGW_IP/
curl http://$APPGW_IP/api/items
curl http://$APPGW_IP/healthz
```

Repeat `curl http://$APPGW_IP/` a few times — the `hostname` field should
alternate between the two pods, confirming Application Gateway is round-
robining across the backend pool.

## Configuration reference

Edit [terraform/variables.tf](terraform/variables.tf) or pass `-var` flags to
change these defaults:

| Variable             | Default                  | Notes                                                            |
|----------------------|--------------------------|------------------------------------------------------------------|
| `project`            | `k8s-azure-simple-app`   | Prefix for RG, AKS, ACR, AppGw names                             |
| `location`           | `eastus`                 | Any AKS-supported Azure region                                   |
| `vnet_cidr`          | `10.20.0.0/16`           | Pick a range that doesn't clash with any peered VNet             |
| `aks_subnet_cidr`    | `10.20.1.0/24`           | Node pool lives here                                             |
| `appgw_subnet_cidr`  | `10.20.10.0/24`          | Application Gateway requires its own subnet                      |
| `kubernetes_version` | `1.30`                   | Check `az aks get-versions -l <location>` for what's supported   |
| `node_vm_size`       | `Standard_B2s`           | Cheap; switch to `Standard_D2s_v5` for production                |
| `node_count`         | `2`                      | Initial desired count                                            |
| `node_min_count`     | `1`                      | Cluster autoscaler floor                                         |
| `node_max_count`     | `3`                      | Cluster autoscaler ceiling                                       |
| `appgw_sku_name`     | `Standard_v2`            | Use `WAF_v2` to enable the Web Application Firewall              |
| `appgw_capacity`     | `1`                      | Static instance count; switch to autoscale_configuration in HCL  |
| `tags`               | `{Project, ManagedBy}`   | Applied to every Azure resource                                  |

## Operations

Day-2 procedures — deploying new versions, rolling back, scaling, upgrading
the cluster, incident response, teardown — live in [RUNBOOK.md](RUNBOOK.md).
That's also where the `kubectl` debugging cheatsheet and troubleshooting
playbooks live.

## Production hardening notes

This repo intentionally prioritizes clarity over production-readiness. Before
running anything like this for real, at minimum:

- **Secrets** — this project currently has no Secret because it has no DB or
  API keys to store. When you add one, don't commit a raw `Secret` manifest
  with base64 values: source credentials from Azure Key Vault via the Secrets
  Store CSI Driver (the AKS `azure-keyvault-secrets-provider` add-on) or the
  External Secrets Operator. Combine with **Workload Identity** (already
  enabled on the cluster) so pods authenticate to Key Vault without secrets
  on disk.
- **State backend** — uncomment the AzureRM backend block in
  [terraform/versions.tf](terraform/versions.tf), create the storage
  account + container once, then `terraform init -migrate-state`. Never share
  state via local files on a team.
- **TLS** — front the Application Gateway with a managed certificate from Key
  Vault (`appgw.ingress.kubernetes.io/appgw-ssl-certificate`) and add an HTTP
  → HTTPS redirect on the Ingress.
- **Image tags** — pin to immutable digests or semver tags, not `:latest`.
  Combine with ACR retention policies (Premium SKU) and a CI pipeline that
  tags by Git SHA.
- **Network** — restrict the AKS API server with `api_server_access_profile`
  (authorized IP ranges) or fully private cluster + jumpbox. For ACR,
  consider a Premium SKU with private endpoint and disable public network
  access.
- **Observability** — enable the AKS Container Insights add-on (Log Analytics
  workspace) and Diagnostic Settings on the Application Gateway. Ship app
  logs (currently plain stdout) through Fluent Bit if you need parsing.
- **Autoscaling** — add a `HorizontalPodAutoscaler` for the Deployment; the
  cluster autoscaler is already configured on the node pool, but consider
  KEDA for event-driven workloads.
- **Policy** — turn on the `azure-policy` add-on, consider Pod Security
  Admission (`restricted` profile) on the namespace, plus Kyverno or Gatekeeper
  to enforce the security context settings across all workloads.
- **Architecture** — to switch to Ampere/arm64 nodes, set
  `node_vm_size = "Standard_D2pds_v5"` and drop `--platform linux/amd64`
  (or build multi-arch with `docker buildx`).
