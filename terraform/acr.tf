# Azure Container Registry — the Azure analog of ECR.
# AKS is granted AcrPull so the kubelet can pull images without imagePullSecrets.

resource "random_string" "acr_suffix" {
  length  = 6
  special = false
  upper   = false
  numeric = true
}

resource "azurerm_container_registry" "app" {
  # ACR names must be globally unique, alphanumeric only.
  name                = "${replace(var.project, "-", "")}${random_string.acr_suffix.result}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = "Standard"
  admin_enabled       = false
  tags                = var.tags
}

# Grant AKS kubelet identity permission to pull from ACR.
resource "azurerm_role_assignment" "aks_acr_pull" {
  scope                = azurerm_container_registry.app.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id
}

# Lifecycle equivalent of "keep last 20 images" requires the Premium SKU
# (azurerm_container_registry_task_schedule_run_now or retention policies via az CLI).
# The Standard SKU above keeps things simple; bump to Premium for retention policies.
