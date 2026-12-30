#!/bin/bash
# Bonus : PKI Vault + AppRole pour cert-manager (port-forward sur localhost:8200 requis)
set -e
export VAULT_ADDR=http://127.0.0.1:8200
vault login root >/dev/null

# 0. audit (pour la vérification des logs)
vault audit enable file file_path=stdout

# 1. PKI + CA racine
vault secrets enable pki
vault secrets tune -max-lease-ttl=87600h pki
vault write pki/root/generate/internal common_name="exam-kubernetes-ca" ttl=87600h
vault write pki/config/urls \
  issuing_certificates="http://vault.vault.svc.cluster.local:8200/v1/pki/ca" \
  crl_distribution_points="http://vault.vault.svc.cluster.local:8200/v1/pki/crl"

# 2. Rôle PKI pour app.localhost
vault write pki/roles/app-localhost \
  allowed_domains="app.localhost" \
  allow_bare_domains=true allow_subdomains=false \
  max_ttl=720h

# 3. Policy + AppRole pour cert-manager (droit de signer uniquement)
vault policy write cert-manager - <<POL
path "pki/sign/app-localhost" {
  capabilities = ["create", "update"]
}
POL
vault auth enable approle
vault write auth/approle/role/cert-manager token_policies=cert-manager token_ttl=1h token_max_ttl=4h

# 4. role_id affiché, secret_id stocké dans un Secret k8s (pas dans git)
echo "role_id: $(vault read -field=role_id auth/approle/role/cert-manager/role-id)"
kubectl create secret generic vault-approle -n todolist \
  --from-literal=secretId="$(vault write -f -field=secret_id auth/approle/role/cert-manager/secret-id)" \
  --dry-run=client -o yaml | kubectl apply -f -
