# Leçon 6 : Loki

## C'est quoi les logs ?

Avant Loki, comprenons ce qu'on cherche à résoudre.

Chaque application écrit des **logs** — un journal de tout ce qu'elle fait :

```
[2026-03-19 10:15:32] INFO  Laravel app started on port 80
[2026-03-19 10:15:33] INFO  Connected to MySQL at mysql-svc:3306
[2026-03-19 10:16:01] INFO  GET /home → 200 (45ms)
[2026-03-19 10:16:02] INFO  GET /api/users → 200 (120ms)
[2026-03-19 10:16:05] ERROR GET /api/orders → 500 Internal Server Error
[2026-03-19 10:16:05] ERROR SQLSTATE[HY000]: Connection refused to MySQL
```

### Le problème sans centralisation

En Kubernetes, tes pods **meurent et renaissent** constamment. Quand un pod meurt, ses logs disparaissent avec lui.

Et tu as potentiellement des dizaines de pods sur plusieurs machines :

```
kube-1 :
  ├── laravel-pod-abc → ses logs
  ├── laravel-pod-def → ses logs
  └── mysql-pod-xyz   → ses logs

kube-2 :
  ├── laravel-pod-ghi → ses logs
  └── prometheus       → ses logs
```

Pour débugger, tu devrais :
1. Trouver sur quel nœud tourne le pod
2. Te connecter à ce nœud
3. Lire les logs du bon pod
4. Le pod a redémarré ? Les logs ont disparu !

**Analogie** : imagine 50 employés dans un immeuble de bureaux. Chacun écrit dans son propre carnet. Si tu veux savoir ce qui s'est passé à 14h, tu dois faire le tour de tous les bureaux et lire tous les carnets. Et si un employé est parti (pod mort), son carnet est parti avec lui.

### La solution : Loki

**Loki centralise tous les logs** en un seul endroit. C'est le **journal de bord centralisé** du navire. Tous les membres d'équipage écrivent dans le même livre, et tu peux chercher par date, par personne, par type d'événement.

---

## Comment ça marche ?

Loki a 3 composants :

```
┌─────────────┐     envoie les logs     ┌──────────┐
│  Promtail   │ ──────────────────────► │   Loki   │
│  (agent)    │                          │ (stocke) │
│             │                          │          │
│ Tourne sur  │                          └────┬─────┘
│ chaque nœud │                               │
└─────────────┘                               │ requêtes
                                              ▼
                                        ┌──────────┐
                                        │ Grafana  │
                                        │ (affiche)│
                                        └──────────┘
```

| Composant | Rôle | Analogie |
|---|---|---|
| **Promtail** | Agent installé sur chaque nœud. Collecte les logs des pods et les envoie à Loki. | Le facteur qui ramasse le courrier dans chaque boîte aux lettres |
| **Loki** | Stocke les logs et permet de les rechercher. | Le centre de tri postal qui archive tout |
| **Grafana** | Affiche les logs et permet de les explorer. | Le site web de La Poste où tu suis tes colis |

### Loki vs Prometheus

| | Prometheus | Loki |
|---|---|---|
| **Collecte** | Des métriques (chiffres) | Des logs (texte) |
| **Exemple** | "CPU = 45%" | "ERROR: Connection refused" |
| **Sert à** | Surveiller la santé (dashboards, alertes) | Débugger les problèmes (chercher dans les logs) |
| **Analogie** | Le thermomètre | Le carnet médical |

**Ils sont complémentaires** :
1. Prometheus te dit **qu'il y a un problème** ("le taux d'erreurs augmente !")
2. Loki te dit **pourquoi** ("SQLSTATE Connection refused" dans les logs)

---

## LogQL — Le langage de requêtes

Loki a son propre langage de requêtes, inspiré de PromQL.

### Recherche simple par labels

```logql
# Tous les logs de l'app Laravel
{app="laravel"}

# Tous les logs du namespace kubequest
{namespace="kubequest"}

# Les logs d'un pod spécifique
{pod="laravel-app-abc123"}

# Les logs de MySQL
{app="mysql"}
```

Les `{}` contiennent des **labels** — des étiquettes ajoutées automatiquement par Promtail (nom du pod, namespace, app...).

### Filtrer le contenu

```logql
# Logs Laravel qui contiennent "ERROR"
{app="laravel"} |= "ERROR"

# Logs qui NE contiennent PAS "health" (pour exclure les health checks)
{app="laravel"} != "health"

# Logs avec une regex : erreurs SQL
{app="laravel"} |~ "SQL.*error|Connection refused"

# Combiner : erreurs Laravel sauf les 404
{app="laravel"} |= "ERROR" != "404"
```

**Opérateurs de filtre :**
| Opérateur | Signification | Exemple |
|---|---|---|
| `\|=` | Contient | `\|= "ERROR"` |
| `!=` | Ne contient pas | `!= "health"` |
| `\|~` | Correspond à la regex | `\|~ "SQL.*"` |
| `!~` | Ne correspond pas à la regex | `!~ "debug\|trace"` |

### Compter et agréger

```logql
# Nombre d'erreurs par minute sur l'app Laravel
count_over_time({app="laravel"} |= "ERROR" [1m])

# Taux d'erreurs par seconde
rate({app="laravel"} |= "ERROR" [5m])

# Top 5 des pods avec le plus d'erreurs
topk(5, count_over_time({namespace="kubequest"} |= "ERROR" [1h]))
```

---

## Installation dans KubeQuest

Loki s'installe via Helm, souvent inclus dans la stack de monitoring.

```bash
# Ajouter le repo
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update

# Installer Loki + Promtail
helm install loki grafana/loki-stack \
  --namespace monitoring \
  -f values-loki.yaml
```

```yaml
# values-loki.yaml
loki:
  persistence:
    enabled: true
    size: 20Gi              # Espace pour stocker les logs

promtail:
  config:
    clients:
      - url: http://loki:3100/loki/api/v1/push
    snippets:
      scrapeConfigs: |
        - job_name: kubernetes-pods
          kubernetes_sd_configs:
            - role: pod
          relabel_configs:
            - source_labels: [__meta_kubernetes_pod_label_app]
              target_label: app
            - source_labels: [__meta_kubernetes_namespace]
              target_label: namespace
            - source_labels: [__meta_kubernetes_pod_name]
              target_label: pod
```

**Ce que fait cette config :**
1. Loki stocke les logs avec 20 Go d'espace
2. Promtail collecte les logs de tous les pods Kubernetes
3. Promtail ajoute automatiquement des labels (app, namespace, pod)
4. Promtail envoie tout à Loki

---

## Utiliser Loki dans Grafana

Une fois Loki installé et connecté à Grafana :

1. **Ajouter Loki comme source de données** dans Grafana :
   - Settings → Data Sources → Add → Loki
   - URL : `http://loki:3100`

2. **Explorer les logs** : menu "Explore" → sélectionne Loki → tape ta requête LogQL

3. **Créer un dashboard** avec un panel de type "Logs" :

```
┌──────────────────────────────────────────────────────┐
│  Dashboard "KubeQuest Logs"                          │
├──────────────────────────────────────────────────────┤
│  Erreurs par minute (graphique)                      │
│  ▁▂▁▁▃▁▁▁▇▅▃▁▁                                      │
│                    ↑ pic d'erreurs à 14h05            │
├──────────────────────────────────────────────────────┤
│  Logs en temps réel                                  │
│  10:16:01 [laravel-abc] INFO  GET /home → 200        │
│  10:16:02 [laravel-def] INFO  GET /api → 200         │
│  10:16:05 [laravel-abc] ERROR GET /api/orders → 500  │
│  10:16:05 [laravel-abc] ERROR SQLSTATE Connection... │
│  10:16:10 [mysql-xyz]   WARN  Too many connections   │
└──────────────────────────────────────────────────────┘
```

---

## Scénario de debug réel

Voici comment Prometheus + Loki travaillent ensemble pour résoudre un problème :

```
1. 🔔 ALERTE Prometheus : "Taux d'erreurs 5xx > 5% depuis 5 minutes"

2. 📊 Tu ouvres Grafana → Dashboard App → tu vois le pic d'erreurs
   "Hmm, ça a commencé à 14h05"

3. 📝 Tu vas dans Explore → Loki → requête :
   {app="laravel"} |= "ERROR"
   Tu filtres autour de 14h05

4. 🔍 Tu trouves :
   [14:05:01] ERROR SQLSTATE[HY000]: Connection refused to MySQL
   [14:05:01] ERROR SQLSTATE[HY000]: Connection refused to MySQL
   [14:05:02] ERROR SQLSTATE[HY000]: Connection refused to MySQL

5. 💡 "Ah, c'est MySQL qui ne répond plus !"

6. 📝 Tu cherches les logs MySQL :
   {app="mysql"} |= "ERROR"
   → [14:04:58] ERROR InnoDB: No space left on device

7. 🎯 Cause trouvée : le disque de MySQL est plein !
   → Solution : augmenter le PersistentVolume
```

Sans Loki, tu aurais dû te connecter en SSH sur chaque nœud, trouver le bon pod, et espérer qu'il n'a pas redémarré (ce qui aurait effacé les logs).

---

## Bonnes pratiques

### 1. Utiliser des labels, pas du grep massif

```logql
# ❌ Lent — cherche dans TOUS les logs du cluster
{} |= "laravel" |= "ERROR"

# ✅ Rapide — utilise les labels pour filtrer d'abord
{app="laravel"} |= "ERROR"
```

Les labels sont indexés (rapides), le contenu ne l'est pas (lent).

### 2. Définir une rétention

Les logs prennent de la place. Configure une durée de rétention :

```yaml
loki:
  config:
    table_manager:
      retention_deletes_enabled: true
      retention_period: 336h          # 14 jours
```

### 3. Structurer les logs dans l'application

```php
// ❌ Log pas très utile
Log::error("Something went wrong");

// ✅ Log structuré et utile
Log::error("Order creation failed", [
    'user_id' => $user->id,
    'order_id' => $orderId,
    'error' => $exception->getMessage(),
]);
```

Des logs bien écrits = un debug 10x plus rapide.

---

## Questions de vérification

1. **Quelle est la différence entre Prometheus et Loki ?** (qu'est-ce que chacun collecte ?)
2. **Pourquoi les logs disparaissent quand un pod meurt ?**
3. **Quel composant de Loki tourne sur chaque nœud et pourquoi ?**
4. **Tu as une alerte "erreurs 5xx en hausse". Décris les étapes pour trouver la cause avec Grafana + Loki.**
5. **Pourquoi `{app="laravel"} |= "ERROR"` est plus rapide que `{} |= "laravel" |= "ERROR"` ?**
