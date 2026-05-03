output "location" {
  value = var.location
}

output "subscription_id" {
  value = data.azurerm_client_config.current.subscription_id
}

output "resource_group" {
  value = azurerm_resource_group.main.name
}

output "cluster_name" {
  value = azurerm_kubernetes_cluster.main.name
}

output "cluster_fqdn" {
  value = azurerm_kubernetes_cluster.main.fqdn
}

output "acr_login_server" {
  value       = azurerm_container_registry.app.login_server
  description = "Use this in k8s/deployment.yaml as the container image prefix."
}

output "acr_name" {
  value = azurerm_container_registry.app.name
}

output "appgw_public_ip" {
  value = azurerm_public_ip.appgw.ip_address
}

output "kubeconfig_command" {
  value = "az aks get-credentials --resource-group ${azurerm_resource_group.main.name} --name ${azurerm_kubernetes_cluster.main.name} --overwrite-existing"
}

output "acr_login_command" {
  value = "az acr login --name ${azurerm_container_registry.app.name}"
}
