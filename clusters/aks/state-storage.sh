#!/usr/bin/env bash
# Create (setup) or delete (cleanup) the Azure Storage account that holds the AKS environment's
# Terraform state, and write terraform/backend.hcl (git-ignored). Run once per subscription.
#
#   setup    resource group, storage account (Entra ID auth only, no public access, TLS 1.2,
#            versioning and soft delete), container, your data role; writes backend.hcl
#   cleanup  deletes it all; refuses while the state still tracks resources (run `make aks-down`)
#
# Safe to re-run: each step checks what exists. Same names on every run (a short hash of the
# subscription ID keeps the storage account name unique without putting the ID in Git).
set -euo pipefail

dir="$(cd "$(dirname "$0")" && pwd)"
location=centralus
rg="rg-shopstack-tfstate-cus"
container=tfstate
key=aks/shopstack.tfstate
role="Storage Blob Data Contributor"
backend="$dir/terraform/backend.hcl"
tags=(project=shopstack environment=aks managed_by=state-storage.sh)

die() { echo "error: $*" >&2; exit 1; }

az account show -o none 2>/dev/null || die "not signed in to Azure: run az login"
sa="stshopstack$(az account show --query id -o tsv | shasum | cut -c1-6)"

setup() {
  echo "subscription: $(az account show --query name -o tsv); state storage: $sa in $rg"
  az group create -n "$rg" -l "$location" --tags "${tags[@]}" -o none
  if az storage account show -n "$sa" -g "$rg" -o none 2>/dev/null; then
    echo "exists   storage account $sa"
  else
    az storage account create -n "$sa" -g "$rg" -l "$location" --sku Standard_LRS --kind StorageV2 \
      --min-tls-version TLS1_2 --allow-blob-public-access false --allow-shared-key-access false \
      --tags "${tags[@]}" -o none
    echo "created  storage account $sa"
  fi
  az storage account blob-service-properties update --account-name "$sa" -g "$rg" \
    --enable-versioning true --enable-delete-retention true --delete-retention-days 7 \
    --enable-container-delete-retention true --container-delete-retention-days 7 -o none
  echo "set      versioning, 7-day soft delete"
  if [[ "$(az storage container-rm exists --storage-account "$sa" -g "$rg" -n "$container" --query exists -o tsv)" == true ]]; then
    echo "exists   container $container"
  else
    az storage container-rm create --storage-account "$sa" -g "$rg" -n "$container" -o none
    echo "created  container $container"
  fi
  local me scope
  me="$(az ad signed-in-user show --query id -o tsv)"
  scope="$(az storage account show -n "$sa" -g "$rg" --query id -o tsv)"
  if [[ "$(az role assignment list --assignee "$me" --role "$role" --scope "$scope" --query 'length(@)' -o tsv)" -gt 0 ]]; then
    echo "exists   role $role"
  else
    az role assignment create --assignee-object-id "$me" --assignee-principal-type User \
      --role "$role" --scope "$scope" -o none
    echo "created  role $role (can take a few minutes to apply)"
  fi
  printf '%s\n' "resource_group_name  = \"$rg\"" "storage_account_name = \"$sa\"" \
    "container_name       = \"$container\"" "key                  = \"$key\"" \
    "use_azuread_auth     = true" >"$backend"
  echo "wrote    clusters/aks/terraform/backend.hcl (git-ignored)"
}

cleanup() {
  if ! az group show -n "$rg" -o none 2>/dev/null; then
    echo "no resource group $rg: nothing to delete"
  else
    # Deleting a state that still tracks resources would leave them running with nothing that knows them.
    local tmp count
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    if az storage blob download --account-name "$sa" -c "$container" -n "$key" --auth-mode login \
         -f "$tmp/state.json" -o none 2>/dev/null; then
      count="$(python3 -I -c 'import json, sys; print(len(json.load(open(sys.argv[1])).get("resources", [])))' "$tmp/state.json")"
      [[ "$count" == 0 ]] || die "the state still tracks $count resources: run make aks-down first"
    fi
    az group delete -n "$rg" --yes
    echo "deleted  $rg"
  fi
  rm -f "$backend"
}

case "${1:-}" in
  setup) setup ;;
  cleanup) cleanup ;;
  *) echo "usage: $0 setup|cleanup" >&2; exit 2 ;;
esac
