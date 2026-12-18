# shopstack-gitops: the lab environments. Run `make help` for the list.
# A 3-node kind cluster; Argo CD deploys everything else from this repo.
PYTHON ?= python3

.DEFAULT_GOAL := help
.PHONY: help sealing-key seal-secrets kind-up argocd-up argocd-ui verify kind-test kind-status kind-down

help: ## Show this help
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  %-13s %s\n", $$1, $$2}'

sealing-key: ## Create the Sealed Secrets key pair once (private key outside the repo)
	./scripts/sealing-key.sh

seal-secrets: ## Write new SealedSecrets to platform/secrets/ (commit them via a pull request)
	./scripts/seal-secrets.sh

kind-up: ## Create the cluster: metrics-server, the namespace and the sealing key
	./scripts/kind-up.sh

argocd-up: ## Install Argo CD and hand the cluster to Git (root Application)
	./scripts/argocd-up.sh

argocd-ui: ## Argo CD UI on http://localhost:8081 (prints the admin password first)
	@kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo '  <- admin password'
	kubectl -n argocd port-forward service/argocd-server 8081:80

verify: ## Check signatures and digests of every pinned chart and image (CI runs this too)
	./scripts/verify-pinned.sh

kind-test: ## End-to-end smoke test through port-forwards (14 checks, places a test order)
	PYTHON=$(PYTHON) ./scripts/kind-test.sh

kind-status: ## Show nodes, pods, HPAs and PDBs in the shopstack namespace
	@kubectl get nodes
	@kubectl -n shopstack get pods,hpa,pdb -o wide

kind-down: ## Delete the cluster (database volume and Secrets included)
	./scripts/kind-down.sh
