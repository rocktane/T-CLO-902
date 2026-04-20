# Leçon 4 : Prometheus + Grafana

## C'est quoi le monitoring ?

Imagine que tu gères un hôpital. Tu as des patients (tes pods/services), et tu veux savoir à tout moment :
- Est-ce que tout le monde va bien ? (santé)
- Qui a de la fièvre ? (problèmes)
- Depuis quand le patient en chambre 3 a une température anormale ? (historique)
- Prévenir le médecin si quelqu'un dépasse 39°C (alertes)

**Prometheus** = le médecin qui fait les rondes et note les constantes de chaque patient
**Grafana** = le tableau de bord central qui affiche les courbes de santé en temps réel

Sans monitoring, tu es aveugle. Tu ne sais pas que ton app Laravel consomme 95% de la RAM jusqu'à ce qu'elle plante. Avec le monitoring, tu le vois venir et tu peux agir avant.

---

## Prometheus

### Comment ça marche ?

Prometheus fonctionne par **pull** (il va chercher les données) et non par push (les apps ne lui envoient pas).

```
Prometheus toutes les 15 secondes :
"Hey pod Laravel, comment tu vas ?"
"Hey pod MySQL, comment tu vas ?"
"Hey kube-1, comment tu vas ?"

Chaque pod répond :
"CPU: 45%, RAM: 128Mo, requêtes: 250/sec, erreurs: 2"
```

**Analogie** : Prometheus c'est comme un inspecteur qui fait sa ronde. Toutes les 15 secondes, il passe devant chaque porte et note les infos affichées sur le panneau. Il ne rentre pas dans les chambres — il lit juste les métriques exposées.

### Les métriques

Chaque application expose ses métriques sur un **endpoint HTTP** (généralement `/metrics`).

Exemple de ce que ton app Traefik expose déjà (regarde le `docker-compose.yaml` du projet) :

```
# HELP traefik_entrypoint_requests_total Total requests
# TYPE traefik_entrypoint_requests_total counter
traefik_entrypoint_requests_total{method="GET",code="200"} 1542
traefik_entrypoint_requests_total{method="GET",code="404"} 23
traefik_entrypoint_requests_total{method="POST",code="500"} 3

# HELP process_cpu_seconds_total Total CPU time
process_cpu_seconds_total 45.2

# HELP process_resident_memory_bytes Memory usage
process_resident_memory_bytes 67108864
```

C'est du texte brut avec un format simple :
- `nom_de_la_metrique{labels} valeur`
- Les **labels** (entre `{}`) permettent de filtrer (par méthode HTTP, code de retour, pod...)

### Types de métriques

| Type | Description | Exemple | Analogie |
|---|---|---|---|
| **Counter** | Compteur qui ne fait qu'augmenter | Nombre total de requêtes | Le compteur kilométrique de ta voiture |
| **Gauge** | Valeur qui monte et descend | Utilisation CPU actuelle | La température sur un thermomètre |
| **Histogram** | Distribution des valeurs | Temps de réponse des requêtes | Le temps d'attente aux urgences (min, max, moyen) |

### PromQL — Le langage de requêtes

Prometheus a son propre langage pour interroger les métriques. C'est comme SQL mais pour les métriques.

```promql
# Nombre total de requêtes HTTP sur l'app Laravel
http_requests_total{app="laravel"}

# Taux de requêtes par seconde (sur les 5 dernières minutes)
rate(http_requests_total{app="laravel"}[5m])

# Utilisation mémoire en Mo
container_memory_usage_bytes{pod=~"laravel.*"} / 1024 / 1024

# Pourcentage de requêtes en erreur (5xx)
rate(http_requests_total{code=~"5.."}[5m])
/
rate(http_requests_total[5m])
* 100

# CPU utilisé par pod
rate(container_cpu_usage_seconds_total{namespace="kubequest"}[5m])
```

**Décortiquons :**
- `{app="laravel"}` → filtre par label
- `rate(...[5m])` → calcule le taux de changement sur 5 minutes
- `{pod=~"laravel.*"}` → regex : tous les pods dont le nom commence par "laravel"
- `/`, `*` → opérations mathématiques classiques

### Configuration de Prometheus

En Kubernetes, on utilise généralement le **Helm chart kube-prometheus-stack** qui installe tout d'un coup.

```bash
# Ajouter le repo Helm
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

# Installer la stack complète (Prometheus + Grafana + alertes)
helm install monitoring prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --create-namespace \
  -f values-monitoring.yaml
```

```yaml
# values-monitoring.yaml
prometheus:
  prometheusSpec:
    retention: 30d                    # Garder 30 jours d'historique
    scrapeInterval: 15s               # Collecter toutes les 15 secondes
    resources:
      requests:
        cpu: 500m
        memory: 512Mi
      limits:
        cpu: "1"
        memory: 1Gi
    storageSpec:
      volumeClaimTemplate:
        spec:
          accessModes: ["ReadWriteOnce"]
          resources:
            requests:
              storage: 50Gi           # 50 Go pour stocker les métriques

grafana:
  adminPassword: "changeme"           # À ne pas commiter !
  ingress:
    enabled: true
    hosts:
      - grafana.kubequest.example.com
```

---

## Grafana

### C'est quoi ?

Grafana, c'est le **tableau de bord visuel**. Il se connecte à Prometheus (et d'autres sources) et affiche des graphiques, jauges, alertes.

**Analogie** : Prometheus collecte les données brutes (comme un capteur de température). Grafana les affiche joliment (comme l'écran de ton thermostat avec les courbes, couleurs, alertes).

### Les Dashboards

Un dashboard Grafana, c'est une page avec des **panneaux** (panels). Chaque panel affiche une métrique sous forme de graphique, jauge, tableau, etc.

```
┌─────────────────────────────────────────────────┐
│           Dashboard "KubeQuest App"             │
├──────────────────┬──────────────────────────────┤
│  CPU Usage       │  Memory Usage                │
│  ▓▓▓░░ 45%      │  ▓▓▓▓░ 78%                   │
│  [graphique]     │  [graphique]                  │
├──────────────────┼──────────────────────────────┤
│  Requests/sec    │  Error Rate                   │
│  250 req/s       │  0.5%                         │
│  [graphique]     │  [graphique]                  │
├──────────────────┴──────────────────────────────┤
│  HTTP Response Time (p95)                       │
│  [graphique sur toute la largeur]               │
│  ────────────── 120ms ──────────────            │
└─────────────────────────────────────────────────┘
```

### Dashboards prêts à l'emploi

La communauté a créé des milliers de dashboards. Quelques incontournables pour notre projet :

| Dashboard | ID Grafana | Ce qu'il montre |
|---|---|---|
| Kubernetes Cluster | 7249 | Vue d'ensemble du cluster |
| Node Exporter | 1860 | CPU, RAM, disque de chaque VM |
| Kubernetes Pods | 6417 | Détails par pod |
| MySQL Overview | 7362 | Métriques MySQL |
| Nginx Ingress | 9614 | Trafic entrant |

Pour importer un dashboard :
1. Va dans Grafana → "+" → "Import"
2. Entre l'ID (ex: 7249)
3. Sélectionne la source de données Prometheus
4. C'est prêt !

### Les Alertes

Grafana (ou Prometheus via AlertManager) peut envoyer des alertes quand quelque chose va mal.

```yaml
# Exemple d'alerte : le pod utilise plus de 80% de sa limite mémoire
groups:
  - name: kubequest-alerts
    rules:
      - alert: HighMemoryUsage
        expr: |
          container_memory_usage_bytes{namespace="kubequest"}
          /
          container_spec_memory_limit_bytes{namespace="kubequest"}
          > 0.8
        for: 5m                       # Doit être vrai pendant 5 min
        labels:
          severity: warning
        annotations:
          summary: "Pod {{ $labels.pod }} utilise plus de 80% de sa mémoire"
          description: "Le pod {{ $labels.pod }} utilise {{ $value | humanizePercentage }} de sa mémoire depuis 5 minutes."

      - alert: PodCrashLooping
        expr: rate(kube_pod_container_status_restarts_total{namespace="kubequest"}[15m]) > 0
        for: 5m
        labels:
          severity: critical
        annotations:
          summary: "Le pod {{ $labels.pod }} redémarre en boucle !"
```

**Analogie** : c'est comme configurer une alarme chez toi. Tu dis : "Si la température dépasse 50°C pendant plus de 5 minutes → appelle les pompiers". Tu définis le seuil, la durée, et l'action.

---

## Comment tout s'assemble dans KubeQuest

```
┌──────────────────────────────────────────────┐
│              VM monitoring                    │
│                                              │
│  ┌────────────┐  ┌─────────┐  ┌──────────┐  │
│  │ Prometheus │  │ Grafana │  │AlertMgr  │  │
│  │            │  │         │  │          │  │
│  │ Collecte   │→ │ Affiche │  │ Envoie   │  │
│  │ métriques  │  │ graphs  │  │ alertes  │  │
│  └─────┬──────┘  └─────────┘  └──────────┘  │
│        │ scrape toutes les 15s               │
└────────┼─────────────────────────────────────┘
         │
    ┌────┴──────────────────────┐
    │                           │
    ▼                           ▼
┌────────────┐           ┌────────────┐
│  kube-1    │           │  kube-2    │
│ ┌────────┐ │           │ ┌────────┐ │
│ │Laravel │ │           │ │Laravel │ │
│ │pod     │ │           │ │pod     │ │
│ │/metrics│ │           │ │/metrics│ │
│ └────────┘ │           │ └────────┘ │
│ ┌────────┐ │           │            │
│ │MySQL   │ │           │            │
│ │pod     │ │           │            │
│ └────────┘ │           │            │
└────────────┘           └────────────┘
```

### Métriques importantes à surveiller

| Catégorie | Métrique | Pourquoi |
|---|---|---|
| **App** | Requêtes/seconde | Savoir si l'app est utilisée |
| **App** | Taux d'erreurs (5xx) | Détecter les bugs |
| **App** | Temps de réponse (p95) | Détecter les lenteurs |
| **Infra** | CPU par pod | Voir si un pod est surchargé |
| **Infra** | RAM par pod | Prévenir les OOMKill |
| **Infra** | Espace disque | Prévenir le disque plein (surtout MySQL) |
| **K8s** | Pod restarts | Détecter les crashs en boucle |
| **K8s** | Pods non ready | Détecter les déploiements échoués |
| **MySQL** | Connexions actives | Détecter une surcharge de la BDD |
| **MySQL** | Requêtes lentes | Optimiser les performances |

---

## Questions de vérification

1. **Quelle est la différence entre Prometheus et Grafana ?** (qui collecte, qui affiche ?)
2. **Prometheus fonctionne en "pull". Qu'est-ce que ça signifie concrètement ?**
3. **Pourquoi c'est important de surveiller le taux d'erreurs 5xx plutôt que juste le nombre de requêtes ?**
4. **Un pod utilise 95% de sa limite mémoire. Que va-t-il se passer si ça continue ?**
5. **Tu ouvres Grafana et tu vois que le temps de réponse p95 est passé de 100ms à 2 secondes. Quelles sont les premières choses que tu vérifies ?**
