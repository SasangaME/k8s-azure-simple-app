# AKS cluster with:
#  - System-assigned managed identity for the control plane
#  - Azure CNI Overlay networking (pods get IPs from an overlay, not the VNet)
#  - OIDC issuer + Workload Identity enabled (Azure analog of EKS IRSA)
#  - Application Gateway Ingress Controller (AGIC) add-on, attached to the AppGw below
#  - Cluster autoscaler on the default node pool

resource "azurerm_kubernetes_cluster" "main" {
  name                = "${var.project}-aks"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  dns_prefix          = "${var.project}-aks"
  kubernetes_version  = var.kubernetes_version
  tags                = var.tags

  # Workload Identity (federated credentials) — Azure analog of EKS IRSA.
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  default_node_pool {
    name                 = "default"
    vm_size              = var.node_vm_size
    vnet_subnet_id       = azurerm_subnet.aks.id
    auto_scaling_enabled = true
    node_count           = var.node_count
    min_count            = var.node_min_count
    max_count            = var.node_max_count
    orchestrator_version = var.kubernetes_version
    node_labels = {
      role = "general"
    }
  }

  identity {
    type = "SystemAssigned"
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_policy      = "calico"
    pod_cidr            = "10.244.0.0/16"
    service_cidr        = "10.0.0.0/16"
    dns_service_ip      = "10.0.0.10"
    load_balancer_sku   = "standard"
  }

  # AGIC add-on — Microsoft maintains this and wires the cluster RBAC + identity
  # so AGIC can manage the supplied Application Gateway.
  ingress_application_gateway {
    gateway_id = azurerm_application_gateway.main.id
  }
}

# AGIC's managed identity needs Contributor on the Application Gateway and
# Reader on the resource group (so it can read VNet/subnet metadata when
# attaching backend pools). The AKS provider creates the identity, but the
# role assignments must be done explicitly.
resource "azurerm_role_assignment" "agic_appgw_contributor" {
  scope                = azurerm_application_gateway.main.id
  role_definition_name = "Contributor"
  principal_id         = azurerm_kubernetes_cluster.main.ingress_application_gateway[0].ingress_application_gateway_identity[0].object_id
}

resource "azurerm_role_assignment" "agic_rg_reader" {
  scope                = azurerm_resource_group.main.id
  role_definition_name = "Reader"
  principal_id         = azurerm_kubernetes_cluster.main.ingress_application_gateway[0].ingress_application_gateway_identity[0].object_id
}

# Allow the AGIC identity to join devices to the AppGw subnet (needed when
# AGIC reconciles backends that target pod IPs in the AKS subnet).
resource "azurerm_role_assignment" "agic_vnet_network_contributor" {
  scope                = azurerm_virtual_network.main.id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_kubernetes_cluster.main.ingress_application_gateway[0].ingress_application_gateway_identity[0].object_id
}
