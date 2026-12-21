output "resource_group_name" {
  description = "Resource group of the cluster."
  value       = azurerm_resource_group.aks.name
}

output "cluster_name" {
  description = "AKS cluster name (az aks get-credentials -g <resource group> -n <cluster>)."
  value       = azurerm_kubernetes_cluster.aks.name
}

output "kubernetes_version" {
  description = "Kubernetes version AKS is running."
  value       = azurerm_kubernetes_cluster.aks.current_kubernetes_version
}

output "node_resource_group" {
  description = "Resource group AKS manages for the nodes, disks and load balancer."
  value       = azurerm_kubernetes_cluster.aks.node_resource_group
}
