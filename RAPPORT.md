# Rapport - Examen Kubernetes

**Rawane OUFFA**

J'ai déployé l'application todolist (backend FastAPI, frontend React, PostgreSQL) sur Minikube. Chaque phase du sujet est faite, plus le bonus Vault PKI. Je n'ai pas fait les autres bonus (Terraform/OpenTofu, Sealed Secrets/SOPS, CockroachDB, auth Kubernetes de Vault).

Environnement : Linux, Minikube v1.39 (driver docker, 8 CPU, 14 Go), Kubernetes v1.37, Helm v3.16, Vault CLI 1.18.

## 1. Architecture finale

```
navigateur --https--> Ingress nginx (ns ingress-nginx) app.localhost
                         |  /api -> Service backend :8000
                         |  /    -> Service frontend :80
  ns todolist:  frontend (nginx) --/api--> backend (FastAPI) --+--> ns db : postgres (PVC)
                                              |                |
                                     /metrics |                +-- (Vault donne des creds dynamiques en lecture seule)
  ns monitoring: Prometheus + Grafana + Alertmanager  (ServiceMonitor + PrometheusRule)
  ns vault:      Vault dev (Database engine, PKI, AppRole)
  ns cert-manager: cert-manager (Issuer self-signed + Issuer Vault)
  ns logging:    Fluent Bit (DaemonSet) -> OpenSearch <- OpenSearch Dashboards
```

Le frontend est buildé avec `VITE_API_BASE_URL=""`. Il appelle donc `/api` sur le même domaine. Les appels passent par l'Ingress, ou par le proxy nginx du frontend vers `BACKEND_URL`.

## 2. Phase 1 - Kubernetes Core

Décisions :
- **Namespaces** `todolist` (appli) et `db` (base), pour isoler la base de l'appli.
- **Images** : buildées en local et chargées avec `minikube image load`, avec `imagePullPolicy: IfNotPresent` (sinon Kubernetes essaie de les télécharger sur Docker Hub).
- **Probes** du backend : liveness sur `/health` (toujours 200, sert à savoir si le process vit) et readiness sur `/ready` (teste la DB). Tant que la DB n'était pas là, le pod restait en `0/1` et les logs montraient `GET /ready 503`. Le pod est passé en `1/1` une fois PostgreSQL déployé.
- **Resources** : requests/limits exactement comme dans le sujet.
- **ConfigMap / Secret** : la config non sensible (`APP_NAME`, `DB_HOST`...) est dans une ConfigMap, `DB_USER` et `DB_PASSWORD` dans un Secret. `DB_HOST` est le FQDN `postgres.db.svc.cluster.local`, car le backend et la base sont dans deux namespaces différents. Les deux sont injectés avec `envFrom`.
- **RBAC** : ServiceAccount `todolist-sa` utilisé par backend et frontend, avec un Role qui autorise seulement `create` sur `pods` dans `todolist`, et un RoleBinding. Le bouton "Créer un pod de test" a créé le pod `test-pod-1798664194` (capture 01), donc les droits sont bons.
- **PostgreSQL** : image `postgres:16-alpine`, Deployment avec `strategy: Recreate` (un seul pod peut monter le volume), PVC de 2 Go monté sur `/var/lib/postgresql/data`. J'ai mis `PGDATA` dans un sous-dossier `pgdata`, sinon Postgres refuse de démarrer à cause du dossier `lost+found` du volume. Le Secret contient `POSTGRES_DB`, `POSTGRES_USER` et `POSTGRES_PASSWORD`.
- **Init de la table** : `kubectl cp` de `init_db.py` dans le pod backend puis `kubectl exec`. La table `items` est créée.

Limite : les Secrets sont en `stringData` dans les YAML, donc lisibles dans le repo. Je n'ai pas fait le bonus Sealed Secrets/SOPS.

## 3. Phase 2 - Prometheus et Grafana

- `kube-prometheus-stack` installé avec Helm dans `monitoring` (6 pods Running).
- **ServiceMonitor** `backend` : il sélectionne le Service par le label `app=backend`, scrape le port nommé `http` sur `/metrics` toutes les 15 s, et ajoute les labels `pod_name` et `namespace` avec `relabelings`. Il porte le label `release: prometheus`, sinon Prometheus ne le découvre pas (le chart filtre sur ce label). La cible apparaît `UP` (capture 03).
- **PrometheusRule** : celle du sujet, avec les 5 alertes. Elle porte aussi `release: prometheus`.
- **Test des alertes** : j'ai mis le backend à 0 réplica. `BackendDown` est passée en `firing` après 2 minutes (capture 06), puis j'ai remis 1 réplica. `HighErrorRate` est passée en `pending` quand j'ai appelé `/api/error` en boucle.
- **Dashboard** : `resources/dashboard.json` importé dans l'interface Grafana. Les 6 panneaux affichent des données (capture 02). Le JSON exporté est dans `manifests/monitoring/dashboard-export.json`.

Problème : l'import par l'API Grafana répondait `success` mais le dashboard n'apparaissait pas. Je l'ai donc importé par l'interface, comme demandé dans le sujet.

## 4. Phase 3 - Vault

- Vault installé avec Helm dans `vault`, avec `server.dev.enabled=true` (token root `root`).
- **Database Secrets Engine** : connexion `postgres` vers `postgres.db.svc.cluster.local:5432/tpkubernetes` avec l'utilisateur de la base, sans rotation du mot de passe root. Rôle `ro` avec TTL 1h et max 24h. Les statements de création, révocation et rollback sont ceux du sujet (`manifests/vault/*.sql`). La config complète est dans `manifests/vault/setup-db.sh`.
- **Test** : `vault read database/creds/ro` donne un utilisateur `v-token-ro-...` avec un mot de passe qui expire. Avec un pod `alpine/psql`, le `SELECT` marche, et `INSERT` et `DELETE` donnent `permission denied for table items` (capture 13). Le rôle est bien en lecture seule.

Limites : le mode dev garde tout en mémoire. Si le pod Vault redémarre, la config est perdue et il faut relancer `setup-db.sh`. Le mot de passe de la DB est en clair dans ce script. L'authentification Kubernetes (bonus de la phase 3) n'est pas faite.

## 5. Phase 4 - HTTPS avec cert-manager

- cert-manager installé avec Helm dans `cert-manager`, avec `crds.enabled=true`.
- **Ingress controller** : addon `ingress` de Minikube (nginx, namespace `ingress-nginx`).
- **Issuer self-signed** `selfsigned-issuer` et **Certificate** `app-localhost-tls` pour `app.localhost` dans `todolist`. cert-manager a créé le Secret `app-localhost-tls` tout seul. Le Certificate est `Ready`.
- **Ingress** `todolist` avec TLS et `ingressClassName: nginx` : `/api` va vers `backend:8000` et `/` vers `frontend:80`. Les deux routes marchent en `https://app.localhost`. Le navigateur affiche un avertissement, car le certificat n'est pas signé par une autorité connue. C'est normal pour un certificat auto-signé.

### Bonus : Vault PKI

- `setup-pki.sh` active le moteur `pki`, génère une CA racine `exam-kubernetes-ca` et crée un rôle `app-localhost` limité au domaine `app.localhost`.
- cert-manager s'authentifie avec un **AppRole** `cert-manager`. Sa policy autorise seulement `create`/`update` sur `pki/sign/app-localhost`. J'ai préféré l'AppRole au token root, pour que cert-manager ne puisse que signer. Le `secretId` est dans un Secret Kubernetes créé par le script et n'est pas dans le repo.
- **Issuer** `vault-issuer` (type `vault`, `Ready`), puis **Certificate** `app-localhost-vault-tls`. L'Ingress final (`ingress-vault.yaml`) utilise ce Secret.
- Vérifications :
  - `curl --cacert` avec la CA de Vault réussit, et l'émetteur du certificat est `CN=exam-kubernetes-ca` (capture 14).
  - Les certificats apparaissent dans `vault list pki/certs` et dans l'interface (capture 09).
  - J'ai activé un audit device (stdout) puis supprimé le Secret pour forcer une nouvelle émission. Les logs de `vault-0` contiennent une ligne `pki/sign/app-localhost` faite par l'AppRole `cert-manager`.

## 6. Phase 5 - Logs

- OpenSearch et OpenSearch Dashboards installés avec Helm dans `logging`, avec les fichiers `values` du sujet. Fluent Bit est installé avec son `values` et la ConfigMap de parsers créée avant.
- L'index pattern `todolist*` (champ `@timestamp`) est créé. Les logs arrivent dans l'index `todolist-AAAA.MM.JJ`. Je filtre par `kubernetes.namespace_name`, par pod ou par container (captures 10 à 12).

J'ai dû modifier le `values-fluentbit.yaml` fourni :
- Les logs des conteneurs sont au format CRI (`date stdout F message`). J'ai ajouté `Parser cri` dans l'INPUT et mis `Key_Name message` dans les deux filtres `parser`. Sans ça, les parsers ne voyaient jamais le bon texte.
- Après ça, les logs du **frontend** sont bien parsés (`method`, `path`, `status`...).
- Les logs du **backend** ne sont pas parsés. La regex `uvicorn_access` attend une date au début de la ligne, mais uvicorn n'en écrit pas par défaut (`INFO: 10.244.0.1:40118 - "GET /ready ..."`). Les logs du backend restent visibles et filtrables par namespace et par pod, mais sans champs `method`/`status`.

## 7. CRD utilisés

cert-manager :
- `Issuer` : d'où vient le certificat. Utilisé en version `selfSigned` et en version `vault`.
- `Certificate` : le certificat voulu (domaine, durée, issuer). cert-manager crée le Secret TLS correspondant.
- `CertificateRequest` : créé automatiquement par cert-manager pour chaque demande, je n'ai rien eu à écrire.
- Les autres CRD installés (`ClusterIssuer`, `Order`, `Challenge`) ne servent pas ici : `ClusterIssuer` est un Issuer valable pour tout le cluster, `Order` et `Challenge` sont pour Let's Encrypt (ACME).

Prometheus Operator :
- `ServiceMonitor` : dit à Prometheus quel Service scraper, sur quel port et quel chemin.
- `PrometheusRule` : définit les règles d'alerte.
- `Prometheus` et `Alertmanager` : les instances créées par le chart. Je ne les ai pas modifiées.

## 8. Choix de la base de données

J'ai pris **PostgreSQL**. Le backend utilise `psycopg2`, donc il marche sans changement. Une seule instance suffit pour cet examen, alors que CockroachDB demande un opérateur et plusieurs pods, donc plus de mémoire. Le Database Secrets Engine de Vault et les statements du sujet sont aussi écrits pour PostgreSQL.

## 9. Limites liées à Minikube

- **Cluster à un seul nœud** : pas de haute disponibilité. Un seul réplica par composant, et OpenSearch en un seul nœud (l'index est `yellow` car il ne peut pas répliquer).
- **Volumes** : le PVC utilise le provisioner `hostPath` de Minikube. Les données sont sur la machine, pas sur un stockage répliqué.
- **Images locales** : pas de registry, les images sont chargées à la main avec `minikube image load`.
- **Accès réseau** : le Service de l'ingress est de type NodePort. Je l'ai passé en `LoadBalancer` pour utiliser `minikube tunnel`. Mais avec le driver docker sur Linux, le tunnel donne une IP interne (`10.x.x.x`) et non `127.0.0.1`, donc `app.localhost` ne pointait pas dessus. J'ai ajouté un `kubectl port-forward` sur les ports 80 et 443, lancé avec sudo, pour atteindre `https://app.localhost`.
- **Ressources** : j'ai dû donner 14 Go à Minikube pour faire tourner Prometheus, OpenSearch et Vault en même temps.
- **Vault** : mode dev, en mémoire, non sécurisé. Il ne faut pas l'utiliser en production.

## 10. Captures d'écran

Dans `screenshots/` :
- 01 : application en HTTPS, pod de test créé
- 02 : dashboard Grafana
- 03 : cible ServiceMonitor dans Prometheus
- 04 : métriques du backend dans Prometheus
- 05 : alertes et règles `backend.rules`
- 06 : alerte `BackendDown` en `firing`
- 07 : secrets engines Vault (`database` et `pki`)
- 08 : credentials dynamiques générés dans Vault (valeurs masquées par l'interface)
- 09 : certificats dans le PKI Vault
- 10 à 12 : logs dans OpenSearch Dashboards (Discover)
- 13 : test `alpine/psql` en lecture seule (mot de passe masqué)
- 14 : état du cluster, Issuers, Certificates et CRD

Les captures 13 et 14 sont des sorties de terminal copiées, affichées dans une page HTML.

Le sujet cite deux URL différentes (`app.localhost` et `app.local`). J'ai utilisé `app.localhost`, comme dans les phases.
