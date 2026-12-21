terraform {
  required_version = ">= 1.9"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0" # exact version in .terraform.lock.hcl (committed)
    }
  }
  # State in Azure Storage, Entra ID auth (no account keys). The values come from backend.hcl,
  # which is git-ignored (the storage account name stays out of the public repo):
  #   ../state-storage.sh setup   writes it, then   terraform init -backend-config=backend.hcl
  backend "azurerm" {}
}

provider "azurerm" {
  features {}
  # The subscription comes from ARM_SUBSCRIPTION_ID (the Makefile sets it from `az account show`).
}
