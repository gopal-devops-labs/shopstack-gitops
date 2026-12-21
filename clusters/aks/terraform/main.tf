# The ShopStack AKS environment: one resource group, one cluster, and the role assignments that let
# the operator use it. Everything inside the cluster comes from Git through Argo CD
# (make argocd-up ENV=aks), not from Terraform.

data "azurerm_client_config" "current" {}

locals {
  name = "shopstack"
  # Who may administer the cluster through Entra ID: the given IDs, or whoever runs Terraform.
  cluster_admins = length(var.cluster_admin_object_ids) > 0 ? var.cluster_admin_object_ids : [data.azurerm_client_config.current.object_id]
}

resource "azurerm_resource_group" "aks" {
  name     = "rg-${local.name}-aks-cus"
  location = var.location
  tags     = var.tags
}

resource "azurerm_kubernetes_cluster" "aks" {
  name                = "aks-${local.name}-cus"
  location            = azurerm_resource_group.aks.location
  resource_group_name = azurerm_resource_group.aks.name
  dns_prefix          = "${local.name}-aks"
  kubernetes_version  = var.kubernetes_version
  # Free tier: no uptime SLA on the control plane. Production would use Standard.
  sku_tier = "Free"
  tags     = var.tags

  # Kept up to date by AKS: Kubernetes patches, and weekly node images (OS fixes), each in a window.
  automatic_upgrade_channel = "patch"
  node_os_upgrade_channel   = "NodeImage"

  maintenance_window_auto_upgrade {
    frequency   = "Weekly"
    interval    = 1
    day_of_week = "Saturday"
    start_time  = "06:00"
    utc_offset  = "+00:00"
    duration    = 4
  }

  maintenance_window_node_os {
    frequency   = "Weekly"
    interval    = 1
    day_of_week = "Saturday"
    start_time  = "10:00"
    utc_offset  = "+00:00"
    duration    = 4
  }

  default_node_pool {
    name                        = "system"
    vm_size                     = var.node_size
    node_count                  = var.node_count
    zones                       = ["1", "2", "3"]
    os_sku                      = "AzureLinux"
    os_disk_type                = "Managed"
    os_disk_size_gb             = 64
    temporary_name_for_rotation = "systemtmp"
    tags                        = var.tags

    upgrade_settings {
      # One extra node during upgrades: 3 x 2 + 2 = 8 vCPUs, inside the 10-vCPU regional quota.
      max_surge                     = "1"
      drain_timeout_in_minutes      = 30
      node_soak_duration_in_minutes = 0
    }
  }

  identity {
    type = "SystemAssigned"
  }

  # Sign-in through Entra ID only, authorization by Azure RBAC; no local admin certificate.
  local_account_disabled = true
  azure_active_directory_role_based_access_control {
    tenant_id          = data.azurerm_client_config.current.tenant_id
    azure_rbac_enabled = true
  }

  # Public API server endpoint, reachable only from the listed addresses (a private cluster needs a
  # VPN or a jump host; out of scope for the lab).
  api_server_access_profile {
    authorized_ip_ranges = var.api_server_authorized_ip_ranges
  }

  # `az aks command invoke` would run commands through ARM, around the authorized IP ranges.
  run_command_enabled = false

  # Azure CNI overlay with the Cilium data plane: pod IPs outside the VNet, and Cilium enforces the
  # repo's NetworkPolicies. The load balancer carries outbound traffic only; no service is public.
  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    load_balancer_sku   = "standard"
    outbound_type       = "loadBalancer"
  }
}

# Data-plane access through Entra ID: full admin in the cluster for the operator. In a company these
# go to groups (platform team admin, service teams scoped to their namespace), not to people.
resource "azurerm_role_assignment" "cluster_admin" {
  for_each             = toset(local.cluster_admins)
  scope                = azurerm_kubernetes_cluster.aks.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = each.value
}

# Lets the operator download a kubeconfig (az aks get-credentials); it holds no credential, only
# the kubelogin settings.
resource "azurerm_role_assignment" "cluster_user" {
  for_each             = toset(local.cluster_admins)
  scope                = azurerm_kubernetes_cluster.aks.id
  role_definition_name = "Azure Kubernetes Service Cluster User Role"
  principal_id         = each.value
}
