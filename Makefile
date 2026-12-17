# shopstack-gitops: the lab environments. Run `make help` for the list.
# Today: a 3-node kind cluster with the platform pieces, and both services
# installed from their published, signed charts. Argo CD takes over next.

PYTHON ?= python3

.DEFAULT_GOAL := help
.PHONY: help kind-up kind-secrets kind-deploy kind-test kind-status kind-down

help: ## Show this help
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  %-13s %s\n", $$1, $$2}'

kind-up: ## Create the cluster: metrics-server, namespace guardrails, Secrets, PostgreSQL
	./scripts/kind-up.sh

kind-secrets: ## Create the lab Secrets in the cluster once (never written to the repo)
	./scripts/kind-secrets.sh

kind-deploy: ## Verify signatures, then deploy API and web at the pinned chart versions
	./scripts/kind-deploy.sh

kind-test: ## End-to-end smoke test through port-forwards (14 checks, places a test order)
	PYTHON=$(PYTHON) ./scripts/kind-test.sh

kind-status: ## Show nodes, pods, HPAs and PDBs in the shopstack namespace
	@kubectl get nodes
	@kubectl -n shopstack get pods,hpa,pdb -o wide

kind-down: ## Delete the cluster (database volume and Secrets included)
	./scripts/kind-down.sh
