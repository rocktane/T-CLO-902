# Loki - Logs centralises

## Metaphore

**Loki** = le **journal de bord d'un navire**. Chaque pod ecrit ce qu'il fait (stdout/stderr), un matelot (Promtail ou Alloy) ramasse les pages, et Loki les classe dans une grande bibliotheque indexee.

Quand le capitaine veut savoir "qu'est-ce qui s'est passe a 14h quand l'app a plante ?", il ouvre le journal et fait une recherche instantanee.

Difference avec Prometheus : Prometheus = **chiffres** (metriques). Loki = **texte** (logs). Les deux se complementent.

---

## Role dans l'architecture

Loki est deploye sur la VM **monitoring**. Un agent collecte les logs de TOUS les pods et les pousse dans Loki.

Les logs sont consultables dans **Grafana** (datasource Loki preconfiguree).

---

## Le stack : loki-stack

On utilise le chart communautaire `grafana/loki-stack` qui inclut :
- **Loki** : le serveur
- **Promtail** : l'agent sur chaque noeud (DaemonSet) qui lit `/var/log/containers/`

Note : Grafana Labs recommande maintenant **Alloy** a la place de Promtail, mais Promtail reste supporte et plus simple pour ce projet.

---

## Installation via ArgoCD

```yaml
# kubequest-gitops/argocd/applications/loki-stack.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: loki-stack
  namespace: argocd
spec:
  project: platform
  source:
    repoURL: https://grafana.github.io/helm-charts
    chart: loki-stack
    targetRevision: 2.10.2
    helm:
      valueFiles:
        - $values/platform/loki-stack/values.yaml
  sources:
    - repoURL: https://gitlab.com/yohan/kubequest-gitops.git
      targetRevision: main
      ref: values
  destination:
    server: https://kubernetes.default.svc
    namespace: monitoring
  syncPolicy:
    automated: { prune: true, selfHeal: true }
```

---

## values.yaml

```yaml
# kubequest-gitops/platform/loki-stack/values.yaml

# --- Loki server ---
loki:
  enabled: true

  # Placement sur monitoring VM
  tolerations:
    - key: dedicated
      value: monitoring
      effect: NoSchedule
  nodeSelector:
    node-role: monitoring

  # Storage persistant (OCI Block Volume)
  persistence:
    enabled: true
    accessModes: ["ReadWriteOnce"]
    size: 10Gi

  config:
    # Retention : 7 jours
    limits_config:
      retention_period: 168h
      reject_old_samples: true
      reject_old_samples_max_age: 168h

    # Ingester + Compactor
    ingester:
      chunk_idle_period: 3m
      chunk_block_size: 262144
      max_chunk_age: 1h

    compactor:
      retention_enabled: true

  # Monitoring : Loki s'auto-monitoring via Prometheus
  serviceMonitor:
    enabled: true
    labels:
      release: kube-prometheus-stack

# --- Promtail : agent sur chaque noeud ---
promtail:
  enabled: true

  # Tolere TOUS les taints (doit tourner partout)
  tolerations:
    - operator: Exists

  config:
    clients:
      - url: http://loki:3100/loki/api/v1/push

    snippets:
      # Parsing des labels K8s
      pipelineStages:
        - docker: {}
        - labels:
            namespace:
            pod:
            container:

# --- Pas de Grafana ici, deja installe par kube-prometheus-stack ---
grafana:
  enabled: false

# --- Pas de Prometheus ici non plus ---
prometheus:
  enabled: false
```

---

## Queries LogQL (langage de Loki)

LogQL = syntaxe inspiree de PromQL mais pour les logs.

```logql
# Tous les logs de l'app kubequest
{namespace="kubequest"}

# Filtrer par container
{namespace="kubequest", container="laravel"}

# Texte contenu
{namespace="kubequest"} |= "error"
{namespace="kubequest"} |= "error" != "debug"

# Regex
{namespace="kubequest"} |~ "error|critical"

# Parser JSON et filtrer sur un champ
{namespace="kubequest"} | json | level="error"

# Compter les erreurs par minute
sum by (namespace) (rate({namespace="kubequest"} |= "error" [1m]))
```

---

## Dashboard Grafana pour les logs

Dans Grafana, on peut mixer metriques (Prometheus) et logs (Loki) :

```
[Panel 1] Graph Prometheus : taux d'erreurs HTTP 5xx par seconde
[Panel 2] Logs panel Loki   : {namespace="kubequest"} |= "error" -> derniers logs
[Panel 3] Stat panel       : nombre total d'erreurs sur 1h
```

Quand tu cliques sur un pic du graph (14h32), Grafana filtre automatiquement les logs a 14h32. **Super puissant pour debugger**.

---

## Multi-tenant (bonus 3)

Pour que Grafana/Loki puissent separer les logs par tenant (ex: equipes), Loki supporte `X-Scope-OrgID` dans les requetes. Couple avec kube-rbac-proxy, chaque groupe Dex n'accede qu'aux logs de son namespace.

Voir [kube-rbac-proxy.md](kube-rbac-proxy.md) pour le setup complet du sidecar.

---

## Alertes sur les logs

LogQL permet des alertes Prometheus :

```yaml
# kubequest-gitops/platform/loki-stack/rules/log-alerts.yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: loki-log-alerts
  namespace: monitoring
spec:
  groups:
    - name: log-alerts
      rules:
        - alert: HighErrorLogRate
          expr: sum(rate({namespace="kubequest"} |= "ERROR"[5m])) > 10
          for: 5m
          labels:
            severity: warning
          annotations:
            summary: "More than 10 error logs/sec in kubequest namespace"
```

---

## Demo en soutenance

```bash
# 1. Injecter une erreur dans l'app
kubectl exec -n kubequest deploy/kubequest -- sh -c 'echo "ERROR: simulated error" >&2'

# 2. Ouvrir Grafana -> Explore -> Loki
# 3. Requete : {namespace="kubequest"} |= "ERROR"
# -> Le log apparait en 2 secondes
# 4. Cliquer sur la ligne -> voir les labels (pod, container)
# 5. "Copy link to this log" -> lien partageable
```

---

## Comparaison Loki vs alternatives

| Solution | Storage | Query language | Scalabilite |
|---|---|---|---|
| **Loki** | Objet (S3 compat) | LogQL (simple) | Grande horizontale |
| **Elasticsearch** | Index complet | Lucene (complexe) | Tres grande |
| **CloudWatch Logs** | Cloud proprietaire | Insights | Grande |
| **OpenSearch** | Fork de ES | Lucene | Tres grande |

Pourquoi Loki pour ce projet : leger (pas d'index full-text a la Elasticsearch), gratuit, integre a Grafana.

---

## Question de verification

> 1. Pourquoi Loki est moins gourmand en ressources qu'Elasticsearch ?
> 2. Que se passe-t-il si la VM monitoring tombe ? Est-ce qu'on perd les logs ?
> 3. Ou sont stockes physiquement les logs ? Peux-tu dumper 3 mois de logs ?

(Reponses : 1. Loki n'indexe que les **labels** (pod, namespace), pas le contenu des logs. Les logs bruts sont compresses et stockes tels quels. C'est plus rapide a ingerer, moins de RAM, moins de disque. 2. Promtail continue de collecter sur les autres noeuds, mais ne peut plus pousser vers Loki. Les logs sont bufferises sur le disque de chaque noeud Promtail jusqu'a ce que Loki revienne. 3. Dans le PVC `loki-0` (OCI Block Volume). Retention configuree a 7 jours. Pour 3 mois, augmenter `retention_period` a `2160h` et la taille du PVC.)
