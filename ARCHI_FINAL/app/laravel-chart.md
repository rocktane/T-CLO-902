# Chart Helm custom - Application Laravel (Bonus 7 : image legere)

## Metaphore

Un **chart Helm** = un **kit IKEA**. Il contient les plans (templates YAML), la liste des meubles (values), et un guide de montage. Tu le donnes a Helm avec tes preferences, il construit la ressource K8s complete.

**Notre chart = umbrella** : un meuble principal (chart `kubequest`) avec des sous-meubles (dependency sur `bitnami/mysql` + sous-chart local `laravel-app`).

---

## Role dans l'architecture

Deploye par ArgoCD. Structure en 2 niveaux :

1. **Chart umbrella** (`apps/kubequest/`) : depend de MySQL (bitnami) et inclut le sous-chart `laravel-app`
2. **Sous-chart custom** (`apps/kubequest/charts/laravel-app/`) : l'app Laravel elle-meme, **1 fichier YAML par ressource K8s**

---

## Structure complete

```
apps/kubequest/
├── Chart.yaml                         # Umbrella : dependencies: [bitnami/mysql]
├── values.yaml                        # Values par defaut (replicas: 1, HPA: off)
├── values-prod.yaml                   # Override prod
├── secrets.sops.yaml                  # Secrets chiffres SOPS+age
├── charts/
│   ├── laravel-app/                   # Chart custom de l'app
│   │   ├── Chart.yaml
│   │   ├── values.yaml
│   │   └── templates/
│   │       ├── _helpers.tpl           # Fonctions reutilisables
│   │       ├── deployment.yaml
│   │       ├── service.yaml
│   │       ├── ingress.yaml
│   │       ├── configmap.yaml
│   │       ├── hpa.yaml
│   │       ├── pdb.yaml
│   │       ├── networkpolicy.yaml
│   │       ├── service-account.yaml
│   │       ├── servicemonitor.yaml
│   │       ├── backup-cronjob.yaml
│   │       └── backup-pvc.yaml
│   └── mysql-x.y.z.tgz                # Telecharge via helm dependency update
```

---

## Chart.yaml (umbrella)

```yaml
# apps/kubequest/Chart.yaml
apiVersion: v2
name: kubequest
version: 1.0.0
appVersion: "1.0.0"
description: KubeQuest - Laravel app + MySQL

dependencies:
  - name: mysql
    version: 11.1.x
    repository: https://charts.bitnami.com/bitnami
    condition: mysql.enabled

  - name: laravel-app
    version: 1.0.0
    # Chart local dans charts/laravel-app
```

---

## values.yaml (umbrella, valeurs par defaut)

```yaml
# apps/kubequest/values.yaml

# --- MySQL (chart bitnami, voir mysql.md) ---
mysql:
  enabled: true
  auth:
    existingSecret: mysql-credentials       # Genere par SOPS
    database: kubequest
  primary:
    persistence:
      size: 8Gi
    resources:
      requests: { cpu: 100m, memory: 256Mi }
      limits:   { cpu: 500m, memory: 512Mi }
    nodeSelector:
      node-role: app

# --- Laravel app (sous-chart local) ---
laravel-app:
  replicaCount: 1                            # UN pod par defaut (demo casse)

  image:
    registry: registry.gitlab.com
    repository: yohan/kubequest-app/laravel-app
    tag: ""                                  # Override par CI : le SHA du commit
    pullPolicy: IfNotPresent
    pullSecret: gitlab-registry              # Bonus 9

  # HPA DESACTIVE par defaut
  autoscaling:
    enabled: false
    minReplicas: 1
    maxReplicas: 5
    targetCPUUtilizationPercentage: 80

  # Ingress
  ingress:
    enabled: true
    className: cilium
    host: app.kubequest.example.com
    tls: true
    clusterIssuer: letsencrypt-prod

  # Placement
  nodeSelector:
    node-role: app

  # App config (non-sensible)
  config:
    APP_ENV: production
    APP_DEBUG: "false"
    DB_HOST: kubequest-mysql
    DB_DATABASE: kubequest
    CACHE_DRIVER: redis
    LOG_CHANNEL: stderr

  # Secrets (ref vers le Secret genere par SOPS)
  secrets:
    envFrom: laravel-env

  # Probes
  readinessProbe:
    httpGet: { path: /health, port: http }
    initialDelaySeconds: 5
    periodSeconds: 5
  livenessProbe:
    httpGet: { path: /health, port: http }
    initialDelaySeconds: 15
    periodSeconds: 10

  # Resources
  resources:
    requests: { cpu: 100m, memory: 128Mi }
    limits:   { cpu: 500m, memory: 512Mi }

  # Backup CronJob (mysqldump -> PVC)
  backup:
    enabled: true
    schedule: "0 2 * * *"
    retention: 7
```

---

## Sous-chart : `charts/laravel-app/templates/_helpers.tpl`

```yaml
{{/*
Common labels
*/}}
{{- define "laravel-app.labels" -}}
app.kubernetes.io/name: kubequest
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/component: backend
app.kubernetes.io/part-of: kubequest
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "laravel-app.selectorLabels" -}}
app.kubernetes.io/name: kubequest
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}
```

---

## deployment.yaml (1 fichier = 1 ressource)

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ .Release.Name }}
  labels: {{- include "laravel-app.labels" . | nindent 4 }}
spec:
  replicas: {{ .Values.replicaCount }}
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 0                    # Zero downtime (bonus 8)
      maxSurge: 1
  selector:
    matchLabels: {{- include "laravel-app.selectorLabels" . | nindent 6 }}
  template:
    metadata:
      labels: {{- include "laravel-app.labels" . | nindent 8 }}
    spec:
      serviceAccountName: {{ .Release.Name }}
      imagePullSecrets:
        - name: {{ .Values.image.pullSecret }}
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        fsGroup: 1000
      terminationGracePeriodSeconds: 30
      containers:
        - name: laravel
          image: "{{ .Values.image.registry }}/{{ .Values.image.repository }}:{{ .Values.image.tag }}"
          imagePullPolicy: {{ .Values.image.pullPolicy }}
          ports:
            - name: http
              containerPort: 80
          envFrom:
            - configMapRef:
                name: {{ .Release.Name }}-config
            - secretRef:
                name: {{ .Values.secrets.envFrom }}
          readinessProbe:
            {{- toYaml .Values.readinessProbe | nindent 12 }}
          livenessProbe:
            {{- toYaml .Values.livenessProbe | nindent 12 }}
          resources:
            {{- toYaml .Values.resources | nindent 12 }}
          lifecycle:
            preStop:
              exec:
                command: ["/bin/sh", "-c", "sleep 10"]
```

---

## service.yaml

```yaml
apiVersion: v1
kind: Service
metadata:
  name: {{ .Release.Name }}
  labels: {{- include "laravel-app.labels" . | nindent 4 }}
spec:
  type: ClusterIP
  ports:
    - port: 80
      targetPort: http
      protocol: TCP
      name: http
  selector: {{- include "laravel-app.selectorLabels" . | nindent 4 }}
```

---

## ingress.yaml

```yaml
{{- if .Values.ingress.enabled }}
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: {{ .Release.Name }}
  labels: {{- include "laravel-app.labels" . | nindent 4 }}
  annotations:
    cert-manager.io/cluster-issuer: {{ .Values.ingress.clusterIssuer }}
spec:
  ingressClassName: {{ .Values.ingress.className }}
  tls:
    - hosts:
        - {{ .Values.ingress.host }}
      secretName: {{ .Release.Name }}-tls
  rules:
    - host: {{ .Values.ingress.host }}
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: {{ .Release.Name }}
                port:
                  number: 80
{{- end }}
```

---

## configmap.yaml

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ .Release.Name }}-config
  labels: {{- include "laravel-app.labels" . | nindent 4 }}
data:
  {{- range $key, $value := .Values.config }}
  {{ $key }}: {{ $value | quote }}
  {{- end }}
```

---

## hpa.yaml

```yaml
{{- if .Values.autoscaling.enabled }}
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: {{ .Release.Name }}
  labels: {{- include "laravel-app.labels" . | nindent 4 }}
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: {{ .Release.Name }}
  minReplicas: {{ .Values.autoscaling.minReplicas }}
  maxReplicas: {{ .Values.autoscaling.maxReplicas }}
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: {{ .Values.autoscaling.targetCPUUtilizationPercentage }}
{{- end }}
```

---

## pdb.yaml, networkpolicy.yaml, service-account.yaml, servicemonitor.yaml

Voir respectivement :
- [zero-downtime.md](zero-downtime.md) pour le PDB
- [../networking/cilium.md](../networking/cilium.md) pour la NetworkPolicy
- [../observability/prometheus-grafana.md](../observability/prometheus-grafana.md) pour le ServiceMonitor

---

## Application ArgoCD

```yaml
# kubequest-gitops/argocd/applications/kubequest-app.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: kubequest-app
  namespace: argocd
spec:
  project: applications
  source:
    repoURL: https://gitlab.com/yohan/kubequest-gitops.git
    path: apps/kubequest
    targetRevision: main
    helm:
      valueFiles:
        - values.yaml
        - values-prod.yaml
  destination:
    server: https://kubernetes.default.svc
    namespace: kubequest
  syncPolicy:
    automated: { prune: true, selfHeal: true }
    syncOptions: [CreateNamespace=true]
```

---

## Image Docker legere (Bonus 7)

Voir [../security/trivy.md](../security/trivy.md) pour le Dockerfile multi-stage qui passe de **~900 Mo** a **~350 Mo** :

- Stage 1 : `composer install` (builder PHP)
- Stage 2 : `npm build` (builder assets)
- Stage 3 : `php:8.2-apache` minimal, user non-root, extensions strictement necessaires

---

## Question de verification

> 1. Pourquoi on utilise un chart **umbrella** au lieu de 2 Applications ArgoCD separees (une pour MySQL, une pour l'app) ?
> 2. Quelle est la difference entre `values.yaml` et `values-prod.yaml` ?
> 3. Si je change `replicaCount: 3` dans `values.yaml` et je push, que se passe-t-il ?

(Reponses : 1. L'umbrella deploie l'app ET la DB dans l'ordre (wait MySQL ready avant Laravel) avec une seule Application. Plus simple. 2. `values.yaml` = valeurs par defaut (utiles en dev / pour comprendre la structure), `values-prod.yaml` = overrides (tag image SHA, replicas, etc.). Helm merge les deux. 3. ArgoCD detecte le diff, applique le nouveau manifest, K8s cree 2 nouveaux pods, le Service routera vers les 3.)
