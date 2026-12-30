#!/bin/bash
# Config du Database Secrets Engine de Vault (port-forward sur localhost:8200 requis)
set -e
export VAULT_ADDR=http://127.0.0.1:8200
vault login root >/dev/null

vault secrets enable database

# Connexion PostgreSQL, sans rotation du mot de passe root
vault write database/config/postgres \
  plugin_name=postgresql-database-plugin \
  allowed_roles="ro" \
  connection_url="postgresql://{{username}}:{{password}}@postgres.db.svc.cluster.local:5432/tpkubernetes?sslmode=disable" \
  username="todouser" \
  password="Pg-T0d0-2026" \
  disable_automated_rotation=true

vault write database/roles/ro \
  db_name=postgres \
  default_ttl=1h max_ttl=24h \
  creation_statements=@creation.sql \
  revocation_statements=@revocation.sql \
  rollback_statements=@rollback.sql
