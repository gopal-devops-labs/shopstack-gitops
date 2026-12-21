# shopstack-gitops: the lab environments. Run `make help` for the list.
# kind (a 3-node local cluster) and aks (Azure, created by Terraform); Argo CD deploys everything
# else from this repo. ENV picks the environment for argocd-up, verify and e2e-test.
PYTHON ?= python3
ENV ?= kind

.DEFAULT_GOAL := help
.PHONY: help sealing-key seal-secrets rotate-admin-key rotate-grafana-admin kind-up argocd-up argocd-ui grafana-ui prometheus-ui verify e2e-test kind-test kind-status kind-down aks-state aks-up aks-stop aks-start aks-status aks-down

help: ## Show this help
	@grep -E '^[a-z0-9-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  %-13s %s\n", $$1, $$2}'

sealing-key: ## Create the Sealed Secrets key pair once (private key outside the repo)
	./scripts/sealing-key.sh

seal-secrets: ## New SealedSecrets for a new environment (NEW_ENVIRONMENT=1 replaces existing ones)
	./scripts/seal-secrets.sh all $(if $(NEW_ENVIRONMENT),--replace)

rotate-admin-key: ## Re-seal only the API admin key (commit via a pull request, then restart the API)
	./scripts/seal-secrets.sh admin_api_key

rotate-grafana-admin: ## New Grafana admin password (pull request, then `kubectl -n monitoring rollout restart deploy/grafana`)
	./scripts/seal-secrets.sh grafana_admin

kind-up: ## Create the cluster: metrics-server, the namespace and the sealing key
	./scripts/kind-up.sh

argocd-up: ## Install Argo CD and hand the cluster to Git (root Application; ENV=kind|aks)
	./scripts/argocd-up.sh $(ENV)

argocd-ui: ## Argo CD UI on http://localhost:8081 (prints the admin password first)
	@kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo '  <- admin password'
	kubectl -n argocd port-forward service/argocd-server 8081:80

grafana-ui: ## Grafana on http://localhost:3000 (prints the admin password first)
	@kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo '  <- Grafana admin password (user admin)'
	kubectl -n monitoring port-forward service/grafana 3000:80

prometheus-ui: ## Prometheus on http://localhost:9090
	kubectl -n monitoring port-forward service/kps-prometheus 9090:9090

verify: ## Check signatures and digests of every pinned chart and image (ENV=kind|aks; CI checks both)
	./scripts/verify-pinned.sh $(ENV)

e2e-test: ## End-to-end smoke test through port-forwards (14 checks, places a test order; ENV=kind|aks)
	ENV=$(ENV) PYTHON=$(PYTHON) ./scripts/kind-test.sh

kind-test: ## Same as e2e-test ENV=kind
	ENV=kind PYTHON=$(PYTHON) ./scripts/kind-test.sh

kind-status: ## Show nodes, pods, HPAs and PDBs in the shopstack namespace
	@kubectl get nodes
	@kubectl -n shopstack get pods,hpa,pdb -o wide

kind-down: ## Delete the cluster (database volume and Secrets included)
	./scripts/kind-down.sh

aks-state: ## AKS: create the Terraform state storage once (writes clusters/aks/terraform/backend.hcl)
	./clusters/aks/state-storage.sh setup

aks-up: ## AKS: Terraform, Entra ID kubeconfig, sealing key, Argo CD (about 15 min; shows the plan first)
	./scripts/aks.sh up

aks-stop: ## AKS: stop the cluster between sessions (stops the node charges)
	./scripts/aks.sh stop

aks-start: ## AKS: start it again
	./scripts/aks.sh start

aks-status: ## AKS: power state, nodes, Applications
	./scripts/aks.sh status

aks-down: ## AKS: destroy everything Terraform created (state storage stays)
	./scripts/aks.sh down
