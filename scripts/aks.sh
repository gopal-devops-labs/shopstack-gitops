#!/usr/bin/env bash
# The AKS environment's lifecycle, from the operator's machine.
#
#   up      Terraform (clusters/aks/terraform), a kubeconfig that signs in through Entra ID
#           (kubelogin, Azure CLI token), the namespace and sealing key, then Argo CD and the root
#           Application: from there everything comes from Git (apps/aks/).
#   stop    stop the cluster between sessions (nodes and control plane released; disks kept)
#   start   start it again; Argo CD picks up where it was
#   status  power state, version, nodes, Applications
#   down    destroy everything Terraform created (the state storage stays: state-storage.sh)
#
# Needs: az (signed in), terraform, kubectl, kubelogin; clusters/aks/terraform/backend.hcl
# (state-storage.sh setup) and personal.auto.tfvars (from the .example). Terraform shows its plan
# and asks before changing anything; AUTO_APPROVE=1 skips the question.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tf_dir="$root/clusters/aks/terraform"
context="aks-shopstack"
# Same names as clusters/aks/terraform/main.tf.
rg="rg-shopstack-aks-cus"
cluster="aks-shopstack-cus"

die() { echo "error: $*" >&2; exit 1; }

az account show -o none 2>/dev/null || die "not signed in to Azure: run az login"
ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
export ARM_SUBSCRIPTION_ID
approve=()
[[ "${AUTO_APPROVE:-}" == 1 ]] && approve=(-auto-approve)

tf_init() {
  [[ -f "$tf_dir/backend.hcl" ]] || die "no clusters/aks/terraform/backend.hcl: run make aks-state"
  terraform -chdir="$tf_dir" init -input=false -backend-config=backend.hcl >/dev/null
}

up() {
  [[ -f "$tf_dir/personal.auto.tfvars" ]] \
    || die "no clusters/aks/terraform/personal.auto.tfvars: copy the .example and set your address"
  command -v kubelogin >/dev/null || die "kubelogin not found (README, Prerequisites)"
  tf_init
  terraform -chdir="$tf_dir" apply -input=false ${approve[@]+"${approve[@]}"}

  # The kubeconfig holds no credential: kubelogin gets a token from the Azure CLI on each call.
  az aks get-credentials -g "$rg" -n "$cluster" --context "$context" --overwrite-existing -o none
  kubelogin convert-kubeconfig -l azurecli --context "$context"
  kubectl --context "$context" get nodes

  "$root/scripts/cluster-prepare.sh" "$context"
  "$root/scripts/argocd-up.sh" aks
}

down() {
  tf_init
  terraform -chdir="$tf_dir" destroy -input=false ${approve[@]+"${approve[@]}"}
  kubectl config delete-context "$context" >/dev/null 2>&1 || true
  echo "destroyed; the state storage stays (clusters/aks/state-storage.sh cleanup removes it)"
}

status() {
  az aks show -g "$rg" -n "$cluster" -o table \
    --query '{power:powerState.code, version:currentKubernetesVersion, nodes:agentPoolProfiles[0].count, size:agentPoolProfiles[0].vmSize}'
  if [[ "$(az aks show -g "$rg" -n "$cluster" --query powerState.code -o tsv)" == Running ]]; then
    kubectl --context "$context" get nodes
    kubectl --context "$context" -n argocd get applications
  fi
}

case "${1:-}" in
  up) up ;;
  down) down ;;
  stop) az aks stop -g "$rg" -n "$cluster" && echo "stopped $cluster" ;;
  start) az aks start -g "$rg" -n "$cluster" && status ;;
  status) status ;;
  *) echo "usage: $0 up|stop|start|status|down" >&2; exit 2 ;;
esac
