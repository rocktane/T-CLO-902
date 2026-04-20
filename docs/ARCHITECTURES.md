# KubeQuest — Architectures possibles avec Talos Linux

> **Contrainte du sujet : exactement 4 instances EC2**
> **Type d'instance : t2.medium** (2 vCPU, 4 Go RAM, ~$34/mois par VM)
> **Coût total : 4 x $34 = ~$136/mois**

---

## Rappels importants avant de lire

### Talos = que Kubernetes, rien d'autre

Avec Ubuntu, tu peux installer ce que tu veux sur une VM : Nginx, Prometheus, Docker, etc.
Avec Talos, **c'est impossible**. Talos ne sait faire qu'une seule chose : faire tourner Kubernetes.

> Imagine un ouvrier qui ne sait faire que des murs en briques. Tu ne peux pas lui demander de faire la plomberie. Si tu veux un plombier, il faut que ce soit **un pod Kubernetes** qui joue ce rôle.

Conséquence : sur une VM Talos, **tout** (monitoring, ingress, app) tourne sous forme de pods Kubernetes.
Sur une VM Ubuntu, tu peux installer ce que tu veux directement (Docker, Nginx, Prometheus...).

### Les composants à placer sur les 4 VMs

| Composant | Rôle | RAM estimée |
|---|---|---|
| **Talos OS** | Système d'exploitation (par VM Talos) | ~300 Mo |
| **Ubuntu OS** | Système d'exploitation (par VM Ubuntu) | ~300 Mo |
| **Control-plane K8s** | Cerveau du cluster (API server, etcd, scheduler) | ~700 Mo |
| **Kubelet + système** | Agent Kubernetes sur chaque nœud Talos | ~300 Mo |
| **Ingress Controller** | Reçoit les requêtes HTTP et les route vers les bons pods | ~100 Mo |
| **Laravel (app)** | Ton application web (x2 replicas pour la redondance) | ~200 Mo / replica |
| **MySQL** | Base de données (StatefulSet avec stockage persistant) | ~400 Mo |
| **Prometheus** | Collecte les métriques de tous les pods toutes les 15s | ~500 Mo |
| **Grafana** | Affiche les dashboards de monitoring | ~200 Mo |
| **Loki + Promtail** | Collecte et centralise les logs de tous les pods | ~300 Mo |
| **ArgoCD** | Synchronise Git → cluster (GitOps) | ~300 Mo |

---

## Architecture A — 4 nœuds Talos, tout dans Kubernetes

### L'idée

Les 4 VMs sont **toutes sous Talos**. Un nœud est control-plane + worker, les 3 autres sont des workers. Chaque worker a un rôle dédié : application, monitoring, ou services d'infrastructure (ingress, GitOps).

> C'est comme un restaurant avec 4 employés polyvalents : 1 chef (qui cuisine aussi) et 3 cuisiniers spécialisés (un pour les entrées, un pour les plats, un pour les desserts).

### Schéma

```
                         Internet
                            │
                            ▼
                     ┌─────────────┐
                     │  AWS NLB    │  Load Balancer AWS (service managé, pas une VM)
                     └──────┬──────┘
                            │
        ┌───────────────────┼───────────────────┐
        │                   │                   │
        ▼                   ▼                   ▼
 ┌─────────────┐    ┌─────────────┐    ┌─────────────┐
 │   kube-1    │    │   kube-2    │    │   kube-3    │
 │   Talos     │    │   Talos     │    │   Talos     │
 │  CP+worker  │    │   worker    │    │   worker    │
 └─────────────┘    └─────────────┘    └─────────────┘
        │
        │  (même cluster Kubernetes)
        │
 ┌─────────────┐
 │   kube-4    │
 │   Talos     │
 │   worker    │
 └─────────────┘
```

### Qui fait quoi sur chaque VM ?

```
┌──────────────────────────────────────────────────────────┐
│                        kube-1                            │
│              (Talos — control-plane + worker)             │
│                                                          │
│  C'est le CERVEAU du cluster. Il pilote tout ET fait     │
│  tourner les services d'infrastructure.                   │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  CONTROL-PLANE                            ~700 Mo│    │
│  │  ├── API Server : reçoit les commandes kubectl    │   │
│  │  │                (le standard téléphonique)      │   │
│  │  ├── etcd       : base de données du cluster      │   │
│  │  │                (le registre de l'état civil)   │   │
│  │  ├── Scheduler  : décide sur quel nœud placer     │   │
│  │  │                chaque nouveau pod              │   │
│  │  └── Controller : vérifie en boucle que l'état    │   │
│  │                   réel = l'état désiré            │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  PODS INFRASTRUCTURE                              │   │
│  │  ├── Ingress Controller (Traefik)        ~100 Mo │   │
│  │  │   → le réceptionniste qui route les requêtes   │   │
│  │  ├── ArgoCD                              ~300 Mo │   │
│  │  │   → le robot qui synchronise Git → cluster     │   │
│  │  └── Promtail (collecteur de logs)        ~50 Mo │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  RAM : ~300 (OS) + 700 (CP) + 300 (kubelet) + 450 (pods)│
│      ≈ 1.8 Go / 4 Go disponibles                        │
└──────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────┐
│                        kube-2                            │
│                   (Talos — worker)                        │
│                                                          │
│  C'est le nœud APPLICATION. Ton app Laravel et sa base   │
│  de données tournent ici.                                │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  PODS APPLICATION                                 │   │
│  │  ├── Laravel replica 1                   ~200 Mo │   │
│  │  │   → une copie de ton app qui traite les        │   │
│  │  │     requêtes des utilisateurs                  │   │
│  │  ├── Laravel replica 2                   ~200 Mo │   │
│  │  │   → une 2ème copie pour la redondance          │   │
│  │  │     (si replica 1 tombe, replica 2 prend       │   │
│  │  │      le relais sans interruption)              │   │
│  │  ├── MySQL (StatefulSet)                 ~400 Mo │   │
│  │  │   → la base de données, avec un disque         │   │
│  │  │     persistant (PVC) pour ne pas perdre        │   │
│  │  │     les données si le pod redémarre            │   │
│  │  └── Promtail                             ~50 Mo │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  RAM : ~300 (OS) + 300 (kubelet) + 850 (pods)            │
│      ≈ 1.5 Go / 4 Go disponibles                        │
└──────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────┐
│                        kube-3                            │
│                   (Talos — worker)                        │
│                                                          │
│  C'est le nœud MONITORING. Toute la stack d'observabilité│
│  tourne ici, isolée de l'application.                    │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  PODS MONITORING                                  │   │
│  │  ├── Prometheus                          ~500 Mo │   │
│  │  │   → le médecin qui prend la température de     │   │
│  │  │     tous les pods toutes les 15 secondes       │   │
│  │  ├── Grafana                             ~200 Mo │   │
│  │  │   → le tableau de bord de l'hôpital avec       │   │
│  │  │     les courbes de santé en temps réel         │   │
│  │  ├── Loki                                ~300 Mo │   │
│  │  │   → le journal de bord : centralise les logs   │   │
│  │  │     de tous les pods du cluster                │   │
│  │  └── Promtail                             ~50 Mo │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  RAM : ~300 (OS) + 300 (kubelet) + 1050 (pods)           │
│      ≈ 1.7 Go / 4 Go disponibles                        │
└──────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────┐
│                        kube-4                            │
│                   (Talos — worker)                        │
│                                                          │
│  C'est le nœud de RESERVE / OVERFLOW. Il absorbe les     │
│  pods supplémentaires et offre de la résilience.         │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  PODS                                             │   │
│  │  ├── OPA / Gatekeeper                    ~200 Mo │   │
│  │  │   → l'agent de sécurité qui vérifie chaque     │   │
│  │  │     déploiement avant de l'autoriser           │   │
│  │  ├── Dex + OAuth2-proxy                  ~150 Mo │   │
│  │  │   → le système de badge d'accès pour           │   │
│  │  │     sécuriser Grafana et ArgoCD                │   │
│  │  ├── cert-manager                        ~100 Mo │   │
│  │  │   → le facteur qui renouvelle les certificats  │   │
│  │  │     HTTPS automatiquement                      │   │
│  │  ├── Alertmanager                        ~100 Mo │   │
│  │  │   → envoie des notifications quand quelque     │   │
│  │  │     chose va mal (email, Slack...)             │   │
│  │  └── Promtail                             ~50 Mo │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  RAM : ~300 (OS) + 300 (kubelet) + 600 (pods)            │
│      ≈ 1.2 Go / 4 Go disponibles                        │
│                                                          │
│  → Beaucoup de marge pour accueillir des pods            │
│    supplémentaires si un autre nœud est surchargé.       │
│    Kubernetes les déplace automatiquement ici.           │
└──────────────────────────────────────────────────────────┘
```

### Comment les requêtes arrivent jusqu'à l'app ?

```
1. L'utilisateur tape ton-site.com
                    │
2. Le DNS pointe vers le Load Balancer AWS (NLB)
   → le répartiteur de files au supermarché
                    │
3. Le NLB envoie la requête vers un nœud du cluster
                    │
4. L'Ingress Controller (Traefik, pod sur kube-1) reçoit la requête
   → le réceptionniste regarde l'URL demandée
                    │
5. Traefik consulte les règles Ingress :
   "/ → Service laravel, port 80"
                    │
6. Le Service "laravel" choisit un des 2 pods Laravel (sur kube-2)
   → l'annuaire téléphonique interne
                    │
7. Le pod Laravel traite la requête, parle à MySQL si besoin
   (MySQL est joignable via le Service "mysql" sur kube-2)
                    │
8. La réponse remonte : pod → Service → Traefik → NLB → utilisateur
```

### Comment on force les pods sur le bon nœud ?

Avec des **labels** sur les nœuds et des **nodeSelector** sur les pods.

> C'est comme des **étiquettes sur les portes de bureau** :
> - kube-2 a l'étiquette `role: application`
> - kube-3 a l'étiquette `role: monitoring`
> - kube-4 a l'étiquette `role: security`
> - Chaque pod dit "je veux aller dans le bureau étiqueté X"

```yaml
# Exemple : forcer Prometheus sur kube-3
spec:
  nodeSelector:
    role: monitoring
```

### Avantages

- **100% Talos** : infrastructure entièrement immutable et sécurisée, pas de SSH, pas de maintenance OS
- **GitOps complet** : ArgoCD gère tout depuis Git (app + monitoring + sécurité)
- **Un seul workflow** : tout se déploie avec kubectl / Helm, un seul outil à maîtriser
- **Séparation claire** : chaque nœud a un rôle dédié, facile à expliquer en soutenance
- **4ème nœud = marge** : de la place pour la sécurité (OPA, Dex) et pour absorber la charge
- **RAM confortable** : aucun nœud ne dépasse 50% de sa RAM

### Inconvénients

- **Single control-plane** : si kube-1 tombe, on ne peut plus piloter le cluster (les pods continuent de tourner mais `kubectl` ne répond plus)
- **Monitoring aveugle** : si le cluster plante, Prometheus/Grafana tombent aussi — on ne voit pas ce qui s'est passé
- **Pas de SSH** : debug uniquement via `talosctl` — plus difficile quand on apprend
- **etcd sur 1 nœud** : la base de données du cluster n'est pas répliquée

---

## Architecture B — 3 nœuds Talos + 1 VM Ubuntu monitoring

### L'idée

3 VMs sous Talos forment le cluster Kubernetes (app + ingress + sécurité). La 4ème VM tourne sous **Ubuntu** et héberge le monitoring **en dehors du cluster**, avec Docker Compose. Elle surveille le cluster "de l'extérieur".

> C'est comme un restaurant avec 3 cuisiniers (Talos/K8s) et 1 médecin du travail (Ubuntu/monitoring) dans un bureau séparé. Si la cuisine prend feu, le médecin est toujours là pour constater les dégâts.

### Schéma

```
                         Internet
                            │
                            ▼
                     ┌─────────────┐
                     │  AWS NLB    │
                     └──────┬──────┘
                            │
        ┌───────────────────┼───────────────────┐
        ▼                   ▼                   ▼
 ┌─────────────┐    ┌─────────────┐    ┌─────────────┐
 │   kube-1    │    │   kube-2    │    │   kube-3    │
 │   Talos     │    │   Talos     │    │   Talos     │
 │  CP+worker  │    │   worker    │    │   worker    │
 └──────┬──────┘    └──────┬──────┘    └──────┬──────┘
        │                  │                  │
        │     métriques + logs                │
        └──────────────────┼──────────────────┘
                           ▼
                  ┌──────────────┐
                  │  monitoring  │
                  │   Ubuntu     │  ← VM classique, SSH disponible
                  │  t2.medium   │
                  └──────────────┘
```

### Qui fait quoi sur chaque VM ?

```
┌──────────────────────────────────────────────────────────┐
│                        kube-1                            │
│              (Talos — control-plane + worker)             │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  CONTROL-PLANE                            ~700 Mo│    │
│  │  ├── API Server                                   │   │
│  │  ├── etcd                                         │   │
│  │  ├── Scheduler                                    │   │
│  │  └── Controller Manager                           │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  PODS INFRASTRUCTURE                              │   │
│  │  ├── Ingress Controller (Traefik)        ~100 Mo │   │
│  │  ├── ArgoCD                              ~300 Mo │   │
│  │  └── Promtail → pousse les logs vers monitoring   │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  RAM : ≈ 1.8 Go / 4 Go                                  │
└──────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────┐
│                        kube-2                            │
│                   (Talos — worker)                        │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  PODS APPLICATION                                 │   │
│  │  ├── Laravel replica 1                   ~200 Mo │   │
│  │  ├── Laravel replica 2                   ~200 Mo │   │
│  │  ├── MySQL (StatefulSet + PVC)           ~400 Mo │   │
│  │  └── Promtail → pousse les logs vers monitoring   │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  RAM : ≈ 1.5 Go / 4 Go                                  │
└──────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────┐
│                        kube-3                            │
│                   (Talos — worker)                        │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  PODS SECURITE + EXTRAS                           │   │
│  │  ├── OPA / Gatekeeper                    ~200 Mo │   │
│  │  │   → valide chaque déploiement avant passage    │   │
│  │  ├── Dex + OAuth2-proxy                  ~150 Mo │   │
│  │  │   → authentification pour ArgoCD/Grafana       │   │
│  │  ├── cert-manager                        ~100 Mo │   │
│  │  │   → certificats HTTPS automatiques             │   │
│  │  └── Promtail → pousse les logs vers monitoring   │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  RAM : ≈ 1.1 Go / 4 Go (beaucoup de marge)              │
└──────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────┐
│                      monitoring                          │
│               (Ubuntu — VM classique)                    │
│                                                          │
│  ⚠ PAS dans le cluster Kubernetes !                      │
│  ⚠ Géré avec Docker Compose, pas avec kubectl            │
│  ⚠ SSH disponible : ssh ubuntu@<IP>                      │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  DOCKER COMPOSE                                   │   │
│  │  ├── Prometheus                          ~500 Mo │   │
│  │  │   → tire (pull) les métriques depuis le cluster│   │
│  │  │     toutes les 15 secondes via l'API K8s       │   │
│  │  ├── Grafana                             ~200 Mo │   │
│  │  │   → dashboards accessibles sur le port 3000    │   │
│  │  ├── Loki                                ~300 Mo │   │
│  │  │   → reçoit (push) les logs envoyés par         │   │
│  │  │     Promtail depuis chaque nœud Talos          │   │
│  │  └── Alertmanager                        ~100 Mo │   │
│  │      → envoie des alertes (email, Slack)          │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  RAM : ≈ 1.4 Go / 4 Go                                  │
└──────────────────────────────────────────────────────────┘
```

### Comment le monitoring voit le cluster "de l'extérieur"

```
┌───────────────────────────┐         ┌───────────────────────────┐
│      Cluster Talos        │         │    VM monitoring (Ubuntu)  │
│   (kube-1, kube-2, kube-3)│         │                           │
│                           │         │                           │
│  Promtail (1 par nœud)    │  push   │                           │
│  collecte les logs  ─────────────►  │  Loki (reçoit les logs)   │
│  des pods locaux          │  logs   │                           │
│                           │         │                           │
│  Kubelet + pods exposent  │  pull   │                           │
│  des métriques sur   ◄─────────────  │  Prometheus (scrape les   │
│  /metrics                 │ metrics │  métriques via l'API K8s) │
│                           │         │                           │
│                           │         │  Grafana (affiche tout    │
│                           │         │  sur http://<IP>:3000)    │
└───────────────────────────┘         └───────────────────────────┘

Communication via le réseau privé du VPC (10.0.0.0/24)
→ rapide et sécurisé, ne passe pas par Internet
```

### Avantages

- **Monitoring indépendant** : si le cluster K8s plante, Prometheus/Grafana continuent de tourner — tu vois ce qui s'est passé
- **SSH sur le monitoring** : `ssh ubuntu@<IP>`, `docker logs`, `docker-compose restart` — pratique pour debug
- **RAM libérée sur le cluster** : ~1 Go de RAM en plus pour l'app (pas de Prometheus/Grafana dans K8s)
- **Séparation des responsabilités** : le cluster fait tourner l'app, la VM surveille — comme un médecin qui observe le patient sans être dans le lit

### Inconvénients

- **Deux workflows** : kubectl/Helm/ArgoCD pour le cluster + docker-compose/SSH pour le monitoring
- **Pas de GitOps pour le monitoring** : le monitoring échappe à ArgoCD (pas piloté depuis Git)
- **Maintenance Ubuntu** : mises à jour OS, patches sécurité, mises à jour Docker... (Talos est immutable, pas Ubuntu)
- **Pas 100% cloud-native** : approche hybride, le jury pourrait questionner ce choix

---

## Architecture C — 2 control-planes Talos + 2 workers Talos (HA)

### L'idée

2 VMs sont des **control-planes** (haute disponibilité du cerveau) et 2 VMs sont des **workers** (app + monitoring). Si un control-plane tombe, l'autre prend le relais.

> C'est comme un restaurant avec **2 chefs** au lieu de 1. Si un chef tombe malade, l'autre peut continuer à diriger la cuisine. Les 2 cuisiniers continuent de travailler normalement.

**Attention** : 2 control-planes avec etcd, c'est un cas particulier. Normalement etcd a besoin de 3 nœuds pour le consensus (majorité 2/3). Avec 2 nœuds, si 1 tombe, le restant n'a pas la majorité (1/2 ≠ majorité). Talos gère ça en configurant etcd différemment, mais c'est **moins résilient** que 3 CP.

### Schéma

```
                         Internet
                            │
                            ▼
                     ┌─────────────┐
                     │  AWS NLB    │
                     └──────┬──────┘
                            │
               ┌────────────┴────────────┐
               ▼                         ▼
        ┌─────────────┐          ┌─────────────┐
        │   kube-1    │          │   kube-2    │
        │   Talos     │◄────────►│   Talos     │
        │  control-   │  etcd    │  control-   │
        │  plane      │  sync    │  plane      │
        └─────────────┘          └─────────────┘

        ┌─────────────┐          ┌─────────────┐
        │   kube-3    │          │   kube-4    │
        │   Talos     │          │   Talos     │
        │   worker    │          │   worker    │
        │  (app)      │          │ (monitoring)│
        └─────────────┘          └─────────────┘
```

### Qui fait quoi sur chaque VM ?

```
┌──────────────────────────────────────────────────────────┐
│                   kube-1 et kube-2                        │
│           (Talos — control-plane uniquement)              │
│                                                          │
│  Ces 2 nœuds forment le CERVEAU REDONDANT du cluster.    │
│  Ils ne font tourner AUCUN pod applicatif.               │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  CONTROL-PLANE (identique sur les 2 nœuds)       │   │
│  │  ├── API Server                                   │   │
│  │  │   → les 2 reçoivent les requêtes kubectl       │   │
│  │  │     (le NLB répartit entre les 2)              │   │
│  │  ├── etcd                                         │   │
│  │  │   → synchronisé entre kube-1 et kube-2         │   │
│  │  │   → ⚠ avec 2 nœuds : si 1 tombe, l'autre      │   │
│  │  │     n'a pas la majorité (1/2). Le cluster       │   │
│  │  │     passe en lecture seule.                     │   │
│  │  ├── Scheduler (1 actif, 1 en standby)            │   │
│  │  └── Controller (1 actif, 1 en standby)           │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  Nœuds "taintés" : Kubernetes ne place aucun pod         │
│  applicatif dessus. Réservés au control-plane.           │
│                                                          │
│  RAM : ~300 (OS) + 700 (CP) ≈ 1 Go / 4 Go               │
│  → 3 Go de RAM inutilisés par nœud (6 Go au total)      │
└──────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────┐
│                        kube-3                            │
│                   (Talos — worker)                        │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  PODS APPLICATION + INFRASTRUCTURE                │   │
│  │  ├── Ingress Controller (Traefik)        ~100 Mo │   │
│  │  ├── ArgoCD                              ~300 Mo │   │
│  │  ├── Laravel replica 1                   ~200 Mo │   │
│  │  ├── Laravel replica 2                   ~200 Mo │   │
│  │  ├── MySQL (StatefulSet + PVC)           ~400 Mo │   │
│  │  ├── OPA / Gatekeeper                    ~200 Mo │   │
│  │  ├── cert-manager                        ~100 Mo │   │
│  │  └── Promtail                             ~50 Mo │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  RAM : ~300 (OS) + 300 (kubelet) + 1550 (pods)           │
│      ≈ 2.2 Go / 4 Go (ça passe, mais serré)             │
└──────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────┐
│                        kube-4                            │
│                   (Talos — worker)                        │
│                                                          │
│  ┌──────────────────────────────────────────────────┐    │
│  │  PODS MONITORING                                  │   │
│  │  ├── Prometheus                          ~500 Mo │   │
│  │  ├── Grafana                             ~200 Mo │   │
│  │  ├── Loki                                ~300 Mo │   │
│  │  ├── Alertmanager                        ~100 Mo │   │
│  │  └── Promtail                             ~50 Mo │   │
│  └──────────────────────────────────────────────────┘    │
│                                                          │
│  RAM : ~300 (OS) + 300 (kubelet) + 1150 (pods)           │
│      ≈ 1.8 Go / 4 Go                                    │
└──────────────────────────────────────────────────────────┘
```

### Que se passe-t-il quand un control-plane tombe ?

```
 Situation normale :          kube-1 tombe :
 
 kube-1 ✓ ──┐                kube-1 ✗
             ├── etcd sync
 kube-2 ✓ ──┘                kube-2 ✓ (seul)
                              │
 kubectl → NLB → kube-1      │ etcd 1/2 → pas de majorité
            ou → kube-2      │ → cluster en LECTURE SEULE
                              │ → les pods existants continuent
 = tout va bien               │   de tourner mais on ne peut plus
                              │   créer/modifier/supprimer de pods
                              │
                              │ → il faut relancer kube-1 pour
                              │   retrouver le contrôle total
```

> Avec 2 CP, c'est comme un duo de DJs : si l'un lâche la platine, l'autre ne peut pas prendre toutes les décisions seul (pas de majorité). La musique continue (les pods tournent) mais on ne peut plus changer de morceau (pas de nouvelles opérations).

### Avantages

- **Redondance du control-plane** : si kube-1 redémarre, le cluster se resynchronise sans perte
- **Séparation stricte** : les control-planes ne font QUE de la gestion, les workers ne font QUE des pods
- **100% Talos** : infrastructure immutable
- **Montre la compréhension HA en soutenance** : tu peux expliquer le consensus etcd et les limites du 2-nœuds

### Inconvénients

- **HA incomplète** : 2 CP etcd = pas de vrai consensus (1 panne → lecture seule, pas d'auto-guérison)
- **RAM gaspillée** : 6 Go de RAM inutilisés sur les 2 CP (sur 16 Go totales)
- **Worker kube-3 chargé** : app + infra + sécurité sur 1 seul nœud → ~2.2 Go, moins de marge
- **Complexité** : NLB devant 2 API servers, config etcd spécifique, bootstrap plus complexe
- **Monitoring in-cluster** : si le cluster plante, Prometheus tombe aussi

---

## Tableau comparatif final

> 4 instances **t2.medium** (2 vCPU, 4 Go RAM) — Coût : **~$136/mois** pour toutes les architectures

| Critère | A — 4 Talos (1CP+3W) | B — 3 Talos + 1 Ubuntu | C — 2CP + 2W Talos |
|---|:---:|:---:|:---:|
| **Nombre de VMs** | 4 | 4 | 4 |
| **Nœuds Talos** | 4 | 3 | 4 |
| **Nœuds Ubuntu** | 0 | 1 (monitoring) | 0 |
| **Control-planes** | 1 | 1 | 2 |
| **Workers** | 3 | 2 | 2 |
| **Coût mensuel** | ~$136 | ~$136 | ~$136 |
| **RAM totale** | 16 Go | 16 Go | 16 Go |
| **RAM utilisée** | ~6.2 Go | ~5.8 Go | ~6.8 Go |
| **RAM disponible** | ~9.8 Go | ~10.2 Go | ~9.2 Go |
| | | | |
| **100% Talos** | Oui | Non (1 Ubuntu) | Oui |
| **SSH disponible** | Non | Oui (VM monitoring) | Non |
| **GitOps complet** | Oui | Partiel (monitoring hors GitOps) | Oui |
| **HA control-plane** | Non | Non | Partielle (2 CP, lecture seule si 1 tombe) |
| **Monitoring si cluster down** | Non | **Oui** | Non |
| | | | |
| **Complexité setup** | Moyenne | Moyenne | Elevée |
| **Complexité maintenance** | Faible | Moyenne (2 workflows) | Moyenne |
| **Facilité de debug** | `talosctl` seul | `talosctl` + SSH | `talosctl` seul |
| **Equilibre de charge entre nœuds** | **Bon** (bien réparti) | Correct | Déséquilibré (CP sous-chargés) |
| **Marge pour ajouter des services** | **Bonne** (kube-4 léger) | Moyenne | Faible (kube-3 chargé) |
| **Pertinence soutenance** | **Excellent** | Bon | Bon mais complexe |

### Lecture du tableau

- **HA control-plane** : si le cerveau du cluster tombe, est-ce qu'on garde le contrôle ?
  - A et B : Non — 1 seul CP, s'il tombe, `kubectl` ne répond plus (mais les pods continuent)
  - C : Partielle — 2 CP, mais etcd à 2 nœuds = pas de vraie tolérance de panne
- **Monitoring si cluster down** : peut-on voir les métriques/logs si K8s plante ?
  - Seule l'archi B le permet (monitoring sur une VM séparée hors K8s)
- **GitOps complet** : ArgoCD gère-t-il 100% de l'infra depuis Git ?
  - A et C : Oui — tout est dans Kubernetes, tout est dans Git
  - B : Non — le monitoring sur Ubuntu se gère à la main

---

## Recommandation

**Architecture A** est le meilleur choix pour ton projet :

1. **4 VMs bien utilisées** : chaque nœud a un rôle clair et une charge équilibrée
2. **100% Talos + 100% Kubernetes** : cohérent de bout en bout, un seul outil à maîtriser
3. **GitOps complet** : tout est piloté par ArgoCD depuis Git — c'est exactement ce que le sujet demande
4. **Le 4ème nœud n'est pas gaspillé** : il héberge la sécurité (OPA, Dex, cert-manager) et sert de réserve
5. **Facile à expliquer en soutenance** : "1 CP, 1 worker app, 1 worker monitoring, 1 worker sécurité"

Le seul vrai risque (monitoring aveugle si le cluster plante) est acceptable pour un projet de formation. En soutenance, tu peux dire : *"En production, on ajouterait un monitoring externe ou on utiliserait un service managé comme CloudWatch pour avoir de la visibilité même en cas de panne cluster."*
