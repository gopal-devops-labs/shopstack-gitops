#!/usr/bin/env bash
# Create the Sealed Secrets key pair for the lab, once, and publish its certificate.
#
# The private key stays outside the repo, in ~/.config/shopstack/ (mode 600; override with
# SEALING_KEY_DIR). `make kind-up` loads it into every new cluster, so the SealedSecrets in Git
# decrypt without re-sealing. Whoever has it can read every secret in Git: keep a copy in a
# password manager, never in a repository. The certificate is public and goes in
# bootstrap/sealed-secrets/cert.pem, so anyone can seal a value without cluster access.
# Safe to re-run: an existing key is kept.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
dir="${SEALING_KEY_DIR:-$HOME/.config/shopstack}"
key="$dir/sealed-secrets.key"
crt="$dir/sealed-secrets.crt"

if [[ -f "$key" && -f "$crt" ]]; then
  echo "kept     $key"
else
  mkdir -p "$dir"
  chmod 700 "$dir"
  (
    umask 077
    openssl req -x509 -nodes -newkey rsa:4096 -days 3650 -subj "/CN=shopstack-lab sealed-secrets" \
      -keyout "$key" -out "$crt" 2>/dev/null
  )
  echo "created  $key (back it up in a password manager; never commit it)"
fi

cp "$crt" "$root/bootstrap/sealed-secrets/cert.pem"
echo "wrote    bootstrap/sealed-secrets/cert.pem ($(openssl x509 -in "$crt" -noout -enddate))"
