# Prometheus + Grafana - Monitoring

## Metaphore

**Prometheus** = le **medecin** du cluster. Il passe voir chaque pod toutes les 15 secondes : "Ca va ? Ta temperature ? Ton rythme cardiaque ? Combien de requetes tu recois ?" Il note tout dans son carnet (une base de donnees de series temporelles).

**Grafana** = le **tableau de bord de l'hopital**. Ecran geant avec des courbes de tous les patients en temps reel. Vert = tout va bien, orange = attention, rouge = urgence.

**Alertmanager** = le **bipeur**. Quand une courbe passe au rouge, il envoie un SMS / email / notification Slack au medecin de garde.

---

## Role dans l'architecture

Tout le monitoring est deploye via **un seul chart Helm** : `kube-prometheus-stack`. Il installe :
- Prometheus (+ operateur)
- Grafana
- Alertmanager
- node-exporter (metriques OS sur chaque noeud)
- kube-state-metrics (metriques K8s)
- ServiceMonitors preconfigures

Tout tourne sur la VM **monitoring** (taint + nodeSelector).

---

## Installation via ArgoCD

```yaml
# kubequest-gitops/argocd/applications/kube-prometheus-stack.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: kube-prometheus-stack
  namespace: argocd
spec:
  project: platform
  source:
    repoURL: https://prometheus-community.github.io/helm-charts
    chart: kube-prometheus-stack
    targetRevision: 65.1.0
    helm:
      valueFiles:
        - $values/platform/kube-prometheus-stack/values.yaml
  sources:
    - repoURL: https://gitlab.com/yohan/kubequest-gitops.git
      targetRevision: main
      ref: values
  destination:
    server: https://kubernetes.default.svc
    namespace: monitoring
  syncPolicy:
    automated: { prune: true, selfHeal: true }
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true             # Necessaire pour les gros CRDs
```

---

## values.yaml

```yaml
# kubequest-gitops/platform/kube-prometheus-stack/values.yaml

# --- Placement : tout sur la VM monitoring ---
commonTolerations: &monitoringToleration
  - key: dedicated
    value: monitoring
    effect: NoSchedule

commonNodeSelector: &monitoringNodeSelector
  node-role: monitoring

# --- Prometheus ---
prometheus:
  prometheusSpec:
    tolerations: *monitoringToleration
    nodeSelector: *monitoringNodeSelector

    retention: 15d                         # Garde les metriques 15 jours
    retentionSize: "8GB"

    resources:
      requests: { cpu: 200m, memory: 1Gi }
      limits:   { cpu: 1000m, memory: 2Gi }

    # Storage persistant (OCI Block Volume via CSI)
    storageSpec:
      volumeClaimTemplate:
        spec:
          accessModes: ["ReadWriteOnce"]
          resources: { requests: { storage: 10Gi } }

    # Scrape les ServiceMonitors et PodMonitors de tous les namespaces
    serviceMonitorSelectorNilUsesHelmValues: false
    podMonitorSelectorNilUsesHelmValues: false
    ruleSelectorNilUsesHelmValues: false

# --- Grafana ---
grafana:
  tolerations: *monitoringToleration
  nodeSelector: *monitoringNodeSelector
  replicas: 1

  # Admin password via SOPS
  admin:
    existingSecret: grafana-admin

  # Ingress
  ingress:
    enabled: true
    ingressClassName: cilium
    hosts: [grafana.kubequest.example.com]
    tls:
      - secretName: grafana-tls
        hosts: [grafana.kubequest.example.com]
    annotations:
      cert-manager.io/cluster-issuer: letsencrypt-prod

  # --- Auth via OAuth2-Proxy / Dex ---
  grafana.ini:
    auth.generic_oauth:
      enabled: true
      name: Dex
      client_id: grafana
      client_secret: $__env{GRAFANA_OIDC_SECRET}
      scopes: "openid profile email groups"
      auth_url: https://dex.kubequest.example.com/auth
      token_url: https://dex.kubequest.example.com/token
      api_url: https://dex.kubequest.example.com/userinfo
      role_attribute_path: "contains(groups[*], 'kubequest-admins') && 'Admin' || contains(groups[*], 'kubequest-developers') && 'Editor' || 'Viewer'"

  # --- Dashboards provisionnes (JSON dans le repo) ---
  dashboardProviders:
    dashboardproviders.yaml:
      apiVersion: 1
      providers:
        - name: kubequest
          orgId: 1
          folder: KubeQuest
          type: file
          disableDeletion: true
          options:
            path: /var/lib/grafana/dashboards/kubequest

  dashboardsConfigMaps:
    kubequest: grafana-dashboards-kubequest

  # Datasource Loki ajoute en plus de Prometheus (auto)
  additionalDataSources:
    - name: Loki
      type: loki
      url: http://loki-gateway.monitoring.svc:80
      access: proxy

# --- Alertmanager ---
alertmanager:
  alertmanagerSpec:
    tolerations: *monitoringToleration
    nodeSelector: *monitoringNodeSelector

  config:
    route:
      receiver: slack
      group_by: [alertname, cluster, service]
    receivers:
      - name: slack
        slack_configs:
          - api_url: $__env{SLACK_WEBHOOK_URL}
            channel: "#alerts-kubequest"
            title: "{{ .GroupLabels.alertname }}"

# --- Exporters sur tous les noeuds ---
nodeExporter:
  enabled: true
  tolerations:
    - operator: Exists                    # Tolere tous les taints (ingress, monitoring)

kubeStateMetrics:
  enabled: true
```

---

## Dashboards Grafana custom (ConfigMap)

On stocke les dashboards JSON dans le repo gitops :

```
kubequest-gitops/platform/kube-prometheus-stack/dashboards/
├── kubequest-app.json         # Requetes/latence/erreurs de l'app Laravel
├── cluster-overview.json      # Vue d'ensemble cluster
├── cilium-network.json        # Flux reseau, drops
└── mysql.json                 # Connections, slow queries, binlog
```

Conversion en ConfigMap via un kustomization :

```yaml
# kubequest-gitops/platform/kube-prometheus-stack/dashboards/kustomization.yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
configMapGenerator:
  - name: grafana-dashboards-kubequest
    namespace: monitoring
    files:
      - kubequest-app.json
      - cluster-overview.json
      - cilium-network.json
      - mysql.json
generatorOptions:
  labels:
    grafana_dashboard: "1"                # Sidecar Grafana detecte ce label
```

---

## ServiceMonitor pour scraper l'app Laravel

Ajoute dans le chart `laravel-app` :

```yaml
# apps/kubequest/charts/laravel-app/templates/servicemonitor.yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: kubequest-app
  labels:
    release: kube-prometheus-stack
spec:
  selector:
    matchLabels:
      app.kubernetes.io/name: kubequest
  endpoints:
    - port: http
      path: /metrics
      interval: 30s
```

L'app Laravel doit exposer `/metrics` via un package comme `prometheus/laravel-exporter`.

---

## Alertes custom (PrometheusRule)

```yaml
# kubequest-gitops/platform/kube-prometheus-stack/rules/app-alerts.yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: kubequest-app-alerts
  namespace: monitoring
spec:
  groups:
    - name: kubequest-app
      rules:
        - alert: KubequestAppDown
          expr: up{job="kubequest-app"} == 0
          for: 2m
          labels:
            severity: critical
          annotations:
            summary: "KubeQuest app is down"

        - alert: KubequestHighErrorRate
          expr: rate(http_requests_total{job="kubequest-app",status=~"5.."}[5m]) > 0.05
          for: 5m
          labels:
            severity: warning
          annotations:
            summary: "More than 5% of requests returning 5xx"

        - alert: KubequestHighMemory
          expr: container_memory_usage_bytes{namespace="kubequest",pod=~"kubequest-.*"} / container_spec_memory_limit_bytes > 0.9
          for: 10m
          labels:
            severity: warning
```

---

## Acces UI Grafana

```
URL : https://grafana.kubequest.example.com
Login : via Dex (GitLab OAuth)

Dashboards accessibles :
  - KubeQuest > App overview   (requetes, latence, erreurs)
  - KubeQuest > MySQL          (connections, slow queries)
  - KubeQuest > Cilium network (drops, flux)
  - Kubernetes > Cluster       (nodes, pods, CPU, RAM)
  - Kubernetes > Deployments
  - Nginx Ingress              (si on avait nginx, ici c'est Cilium)
```

---

## Multi-tenant (bonus 3)

Pour l'acces direct a l'API Prometheus (pas via Grafana), voir [kube-rbac-proxy.md](kube-rbac-proxy.md).

---

## Question de verification

> 1. Quelle est la difference entre un `Deployment` Prometheus et un `Prometheus` CRD (utilise par kube-prometheus-stack) ?
> 2. Pourquoi on garde seulement 15j de metriques ?
> 3. Que se passe-t-il si le pod Prometheus crash et qu'il n'y a pas de stockage persistant ?

(Reponses : 1. Le CRD `Prometheus` est gere par l'operateur prometheus-operator, qui cree automatiquement le Deployment/StatefulSet, les ConfigMaps de scrape, etc. Plus declaratif. 2. Compromis espace disque / retention. Pour du long terme on exporte vers un storage remote (Thanos, Cortex). 3. Toutes les metriques sont perdues. D'ou le `storageSpec` avec PVC.)
