#!/usr/bin/env bash
# Delete the ShopStack lab cluster, including the database volume and Secrets.
set -euo pipefail
kind delete cluster --name shopstack
