variable "location" {
  description = "Azure region. The vCPU quota was checked for centralus."
  type        = string
  default     = "centralus"
}

variable "kubernetes_version" {
  description = "Kubernetes minor version; AKS applies the patches (automatic upgrade channel 'patch'). Same minor as kind and CI."
  type        = string
  default     = "1.37"
}

variable "node_size" {
  description = "VM size of the nodes. DSv4: non-burstable, and the subscription has DSv4 quota."
  type        = string
  default     = "Standard_D2s_v4"
}

variable "node_count" {
  description = "Nodes, one per availability zone. 3 x 2 vCPU plus a surge node for upgrades fits a 10-vCPU quota."
  type        = number
  default     = 3
}

variable "api_server_authorized_ip_ranges" {
  description = "CIDRs allowed to reach the Kubernetes API server (your public address as x.x.x.x/32). Set it in personal.auto.tfvars, which is git-ignored."
  type        = list(string)

  validation {
    condition     = length(var.api_server_authorized_ip_ranges) > 0 && alltrue([for cidr in var.api_server_authorized_ip_ranges : can(cidrhost(cidr, 0)) && cidr != "0.0.0.0/0"])
    error_message = "Give at least one CIDR, and not 0.0.0.0/0: the API server must not be open to the internet."
  }
}

variable "cluster_admin_object_ids" {
  description = "Entra ID object IDs given 'Azure Kubernetes Service RBAC Cluster Admin'. Empty: whoever runs Terraform."
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Tags on every resource."
  type        = map(string)
  default = {
    project     = "shopstack"
    environment = "aks"
    managed_by  = "terraform"
    repo        = "gopal-devops-labs/shopstack-gitops"
  }
}
