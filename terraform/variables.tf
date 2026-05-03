variable "project" {
  type        = string
  default     = "k8s-azure-simple-app"
  description = "Project / repo name. Used as the name prefix for all Azure resources."
}

variable "location" {
  type        = string
  default     = "eastus"
  description = "Azure region to deploy into."
}

variable "vnet_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

# Subnet for AKS node pool.
variable "aks_subnet_cidr" {
  type    = string
  default = "10.20.1.0/24"
}

# Subnet dedicated to the Application Gateway (AGIC requires a dedicated subnet).
variable "appgw_subnet_cidr" {
  type    = string
  default = "10.20.10.0/24"
}

variable "kubernetes_version" {
  type    = string
  default = "1.30"
}

variable "node_vm_size" {
  type    = string
  default = "Standard_B2s"
}

variable "node_count" {
  type    = number
  default = 2
}

variable "node_min_count" {
  type    = number
  default = 1
}

variable "node_max_count" {
  type    = number
  default = 3
}

variable "appgw_sku_name" {
  type    = string
  default = "Standard_v2"
}

variable "appgw_capacity" {
  type    = number
  default = 1
}

variable "tags" {
  type = map(string)
  default = {
    Project   = "k8s-azure-simple-app"
    ManagedBy = "terraform"
  }
}
