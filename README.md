# Examen Kubernetes - Rawane OUFFA

Déploiement d'une application todolist (FastAPI + React + PostgreSQL) sur Minikube, avec monitoring (Prometheus/Grafana), Vault, HTTPS (cert-manager) et logs (OpenSearch/Fluent Bit). Le bonus Vault PKI est fait. Le rapport est dans [RAPPORT.md](RAPPORT.md) et les captures dans `screenshots/`.

## Contenu du repo

```
backend/ frontend/        code de l'application (fourni) pour builder les images
resources/                fichiers fournis (init_db.py, dashboard.json, values-*.yaml)
manifests/
  namespaces.yaml
  database/               PostgreSQL (namespace db)
  backend/ frontend/      ConfigMap, Secret, RBAC, Deployment, Service
  monitoring/             ServiceMonitor, PrometheusRule, dashboard Grafana exporté
  vault/                  scripts de config Vault (database engine, PKI)
  cert-manager/           Issuer self-signed, Certificate, Issuer Vault (bonus)
  ingress/                Ingress (self-signed) et Ingress final (certificat Vault)
  logging/                values OpenSearch, Dashboards, Fluent Bit, ConfigMap parsers
screenshots/
RAPPORT.md
```

## Ordre de déploiement

```bash
minikube start --driver=docker --cpus=8 --memory=14336
minikube addons enable ingress

# images
docker build -t exam-kubernetes-backend:latest ./backend
docker build -t exam-kubernetes-frontend:latest --build-arg VITE_API_BASE_URL="" ./frontend
minikube image load exam-kubernetes-backend:latest
minikube image load exam-kubernetes-frontend:latest

# phase 1
kubectl apply -f manifests/namespaces.yaml
kubectl apply -f manifests/database/postgres.yaml
kubectl apply -f manifests/backend/ -f manifests/frontend/
kubectl cp resources/init_db.py <pod-backend>:/tmp/init_db.py -n todolist
kubectl exec <pod-backend> -n todolist -- python3 /tmp/init_db.py

# phase 2
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm install prometheus prometheus-community/kube-prometheus-stack -n monitoring --create-namespace
kubectl apply -f manifests/monitoring/servicemonitor.yaml -f manifests/monitoring/prometheusrule.yaml
# dashboard : Grafana > Dashboards > Import > resources/dashboard.json

# phase 3
helm repo add hashicorp https://helm.releases.hashicorp.com
helm install vault hashicorp/vault -n vault --create-namespace --set server.dev.enabled=true
kubectl port-forward svc/vault 8200 -n vault &
./manifests/vault/setup-db.sh

# phase 4
helm repo add jetstack https://charts.jetstack.io
helm install cert-manager jetstack/cert-manager -n cert-manager --create-namespace --set crds.enabled=true
kubectl apply -f manifests/cert-manager/issuer.yaml -f manifests/cert-manager/certificate.yaml
kubectl apply -f manifests/ingress/ingress.yaml
kubectl patch svc ingress-nginx-controller -n ingress-nginx -p '{"spec":{"type":"LoadBalancer"}}'
sudo -E minikube tunnel

# bonus Vault PKI (remplacer le roleId dans vault-issuer.yaml par celui affiché par le script)
./manifests/vault/setup-pki.sh
kubectl apply -f manifests/cert-manager/vault-issuer.yaml -f manifests/cert-manager/vault-certificate.yaml
kubectl apply -f manifests/ingress/ingress-vault.yaml

# phase 5
helm repo add opensearch https://opensearch-project.github.io/helm-charts/
helm repo add fluent https://fluent.github.io/helm-charts
kubectl create ns logging
helm install opensearch opensearch/opensearch -f manifests/logging/values-opensearch.yaml -n logging
helm install opensearch-dashboards opensearch/opensearch-dashboards -f manifests/logging/values-opensearch-dashboards.yaml -n logging
kubectl apply -f manifests/logging/fluent-bit-parsers-configmap.yaml
helm install fluent-bit fluent/fluent-bit -f manifests/logging/values-fluentbit.yaml -n logging
```

Accès : `https://app.localhost`
