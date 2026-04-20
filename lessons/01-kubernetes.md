# Leçon 1 : Kubernetes

## C'est quoi Kubernetes ?

Imagine un **grand restaurant**. Tu as des clients (les utilisateurs), des plats à préparer (ton application), et des cuisiniers (des serveurs/machines).

Sans Kubernetes, c'est toi le chef de cuisine qui fais tout à la main :
- "Toi, cuisinier 1, prépare les pâtes"
- "Le cuisinier 2 est tombé malade ? Mince, je dois trouver un remplaçant..."
- "On a 200 clients d'un coup ? Il faut embaucher des cuisiniers en urgence !"

**Kubernetes, c'est le chef de cuisine automatique.** Tu lui dis simplement :
> "Je veux que 3 cuisiniers préparent des pâtes en permanence."

Et il se débrouille. Si un cuisinier tombe, il en relance un autre. Si le restaurant est plein, il peut en ajouter.

En termes techniques : Kubernetes **orchestre** tes conteneurs Docker. Il décide sur quel serveur les lancer, les surveille, les redémarre si besoin, et gère le trafic réseau entre eux.

---

## Pourquoi pas juste Docker Compose ?

Tu connais déjà Docker Compose — c'est ce qu'utilise l'app Laravel du projet. Alors pourquoi changer ?

| | Docker Compose | Kubernetes |
|---|---|---|
| **Nombre de machines** | 1 seule | Plusieurs (cluster) |
| **Si un conteneur plante** | Il reste planté (sauf `restart`) | Kubernetes le relance automatiquement |
| **Mise à l'échelle** | Manuel | `kubectl scale` → automatique |
| **Mise à jour** | Arrêt → mise à jour → redémarrage | Rolling update (zéro downtime) |
| **Réseau** | Simple (un bridge) | DNS interne, load balancing, ingress |
| **En production** | Risqué | Conçu pour ça |

**En résumé** : Docker Compose c'est bien pour développer sur ton PC. Kubernetes c'est pour la production, avec plusieurs serveurs et de la haute disponibilité.

---

## Les concepts clés

### 1. Le Cluster

Un cluster Kubernetes, c'est un **groupe de machines** qui travaillent ensemble.

```
┌─────────────────────────────────────────┐
│              CLUSTER                     │
│                                         │
│  ┌─────────────┐   ┌─────────────┐     │
│  │   kube-1     │   │   kube-2     │    │
│  │  (master +   │   │  (worker)    │    │
│  │   worker)    │   │              │    │
│  └─────────────┘   └─────────────┘     │
└─────────────────────────────────────────┘
```

- **Master (control-plane)** : le cerveau. Il prend les décisions ("où lancer ce pod ?", "ce pod est mort, il faut le remplacer")
- **Worker** : les bras. C'est là que tes applications tournent réellement

Dans notre projet : `kube-1` fait les deux (cerveau + bras), `kube-2` est juste les bras.

### 2. Le Pod

Le pod, c'est le **plus petit élément** que Kubernetes gère. C'est une "enveloppe" autour d'un ou plusieurs conteneurs Docker.

**Analogie** : si Docker est une boîte qui contient ton app, le Pod est le colis qui contient la boîte. Kubernetes ne manipule pas les boîtes directement — il manipule les colis.

```yaml
# Exemple : un Pod qui fait tourner ton app Laravel
apiVersion: v1
kind: Pod
metadata:
  name: laravel-app
spec:
  containers:
    - name: app
      image: php:8.2-apache    # L'image Docker
      ports:
        - containerPort: 80     # Le port exposé
```

> **Important** : en pratique, tu ne crées presque jamais un Pod directement. Tu utilises un **Deployment** qui crée les Pods pour toi (on voit ça juste après).

### 3. Le Deployment

Le Deployment, c'est un **ordre de mission**. Tu dis à Kubernetes :
> "Je veux 2 copies de mon app Laravel qui tournent en permanence."

Et Kubernetes s'en occupe. Si un pod meurt, il en recrée un. Si tu veux passer à 5 copies, tu changes un chiffre.

```yaml
# Exemple : Deployment pour l'app Laravel
apiVersion: apps/v1
kind: Deployment
metadata:
  name: laravel-app
spec:
  replicas: 2                     # "Je veux 2 copies"
  selector:
    matchLabels:
      app: laravel                # Pour identifier les pods
  template:                       # Le "modèle" de pod à créer
    metadata:
      labels:
        app: laravel
    spec:
      containers:
        - name: app
          image: php:8.2-apache
          ports:
            - containerPort: 80
          env:
            - name: APP_ENV
              value: "production"
          resources:
            requests:              # "Minimum nécessaire"
              memory: "128Mi"
              cpu: "250m"
            limits:                # "Maximum autorisé"
              memory: "256Mi"
              cpu: "500m"
```

**Décortiquons :**
- `replicas: 2` → Kubernetes maintiendra toujours 2 pods en vie
- `selector` → comment Kubernetes identifie "ses" pods (via le label `app: laravel`)
- `template` → le modèle utilisé pour créer chaque pod
- `resources` → combien de CPU/RAM le pod peut utiliser (comme un budget)
  - `requests` : ce qui est garanti (la réservation)
  - `limits` : le plafond (le découvert autorisé)

### 4. Le Service

**Problème** : les Pods ont des adresses IP, mais elles changent à chaque fois qu'un Pod est recréé. Comment tes autres services savent où trouver l'app Laravel ?

**Solution** : le Service. C'est un **annuaire téléphonique stable**.

```
Sans Service :                    Avec Service :

Pod laravel-1 → IP 10.0.0.5     ┌──────────────┐
Pod laravel-2 → IP 10.0.0.9     │ laravel-svc  │
(les IPs changent !)             │ IP: 10.0.1.1 │ ← Adresse fixe !
                                 └──────┬───────┘
                                        │ répartit le trafic
                                   ┌────┴────┐
                                   ▼         ▼
                               pod-1      pod-2
```

```yaml
# Exemple : Service pour l'app Laravel
apiVersion: v1
kind: Service
metadata:
  name: laravel-svc
spec:
  selector:
    app: laravel          # "Trouve tous les pods avec ce label"
  ports:
    - port: 80            # Le port du Service
      targetPort: 80      # Le port du conteneur
  type: ClusterIP         # Accessible uniquement dans le cluster
```

**Types de Service :**
- `ClusterIP` (défaut) : accessible uniquement depuis l'intérieur du cluster
- `NodePort` : expose un port sur chaque machine du cluster (pour tester)
- `LoadBalancer` : demande un load balancer externe (en cloud)

### 5. L'Ingress

Le Service rend ton app accessible **à l'intérieur** du cluster. Mais comment les utilisateurs externes y accèdent ?

**L'Ingress** c'est le **réceptionniste à l'entrée**. Il prend les requêtes HTTP et les redirige vers le bon Service selon l'URL.

```
Internet → Ingress → Service → Pods

Exemple :
  monapp.com/       → laravel-svc
  monapp.com/api    → api-svc
  grafana.monapp.com → grafana-svc
```

```yaml
# Exemple : Ingress pour l'app Laravel
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: laravel-ingress
spec:
  rules:
    - host: kubequest.example.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: laravel-svc
                port:
                  number: 80
```

### 6. ConfigMap et Secret

**ConfigMap** = post-it sur le frigo (infos non sensibles)
**Secret** = coffre-fort (mots de passe, clés)

```yaml
# ConfigMap : configuration non sensible
apiVersion: v1
kind: ConfigMap
metadata:
  name: laravel-config
data:
  APP_ENV: "production"
  APP_DEBUG: "false"
  DB_HOST: "mysql-svc"
  DB_PORT: "3306"
  DB_DATABASE: "app_database"
```

```yaml
# Secret : données sensibles (encodées en base64)
apiVersion: v1
kind: Secret
metadata:
  name: laravel-secrets
type: Opaque
data:
  DB_PASSWORD: YXBwX3Bhc3N3b3Jk        # "app_password" en base64
  APP_KEY: YmFzZTY0OkRKWVR2YVJrRVo=    # La clé Laravel en base64
```

Pour les utiliser dans un Deployment :
```yaml
env:
  - name: DB_HOST
    valueFrom:
      configMapKeyRef:
        name: laravel-config
        key: DB_HOST
  - name: DB_PASSWORD
    valueFrom:
      secretKeyRef:
        name: laravel-secrets
        key: DB_PASSWORD
```

### 7. PersistentVolume (PV) et PersistentVolumeClaim (PVC)

Les Pods sont **éphémères** : quand ils meurent, leurs données disparaissent. Problème : MySQL stocke ses données sur le disque !

**PersistentVolume** = un disque dur externe branché au cluster
**PersistentVolumeClaim** = la demande "j'ai besoin d'un disque de 10 Go"

```yaml
# PVC : "Je demande 10 Go de stockage"
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: mysql-data
spec:
  accessModes:
    - ReadWriteOnce       # Un seul pod peut écrire à la fois
  resources:
    requests:
      storage: 10Gi       # 10 Go demandés
```

Utilisé dans le pod MySQL :
```yaml
volumes:
  - name: mysql-storage
    persistentVolumeClaim:
      claimName: mysql-data
containers:
  - name: mysql
    volumeMounts:
      - mountPath: /var/lib/mysql    # Là où MySQL écrit ses données
        name: mysql-storage
```

### 8. Namespace

Les namespaces, ce sont les **étages d'un immeuble**. Chaque étage isole ses ressources.

```bash
# Créer un namespace
kubectl create namespace kubequest

# Déployer dans ce namespace
kubectl apply -f deployment.yaml -n kubequest

# Voir les pods de ce namespace
kubectl get pods -n kubequest
```

Typiquement :
- `kubequest` → ton app Laravel + MySQL
- `monitoring` → Prometheus, Grafana, Loki
- `argocd` → ArgoCD
- `ingress-nginx` → le contrôleur Ingress

---

## Les commandes kubectl essentielles

`kubectl` c'est ta **télécommande** pour parler à Kubernetes.

```bash
# Voir ce qui tourne
kubectl get pods                    # Liste les pods
kubectl get pods -n kubequest       # Dans un namespace spécifique
kubectl get services                # Liste les services
kubectl get all                     # Tout voir

# Détails sur une ressource
kubectl describe pod laravel-app-xxx    # Infos détaillées sur un pod
kubectl logs laravel-app-xxx            # Voir les logs d'un pod
kubectl logs -f laravel-app-xxx         # Logs en temps réel (comme tail -f)

# Appliquer / supprimer des fichiers YAML
kubectl apply -f deployment.yaml        # Créer ou mettre à jour
kubectl delete -f deployment.yaml       # Supprimer

# Débugger
kubectl exec -it laravel-app-xxx -- bash    # Entrer dans un pod (comme docker exec)
kubectl get events                           # Voir les événements récents

# Mise à l'échelle
kubectl scale deployment laravel-app --replicas=5   # Passer à 5 copies
```

---

## Comment tout s'assemble dans notre projet

Voici le schéma global de ce que tu vas construire :

```
                    Internet
                       │
                       ▼
              ┌────────────────┐
              │    Ingress     │  (VM ingress)
              │  (Nginx/LB)   │
              └───────┬────────┘
                      │
         ┌────────────┼────────────┐
         ▼            ▼            ▼
   ┌──────────┐ ┌──────────┐ ┌──────────┐
   │ Laravel  │ │ Grafana  │ │ ArgoCD   │
   │ Service  │ │ Service  │ │ Service  │
   └────┬─────┘ └────┬─────┘ └────┬─────┘
        │             │            │
   ┌────┴─────┐      ...         ...
   ▼          ▼
┌──────┐ ┌──────┐
│Pod 1 │ │Pod 2 │  (replicas de l'app Laravel)
└──┬───┘ └──┬───┘
   │        │
   ▼        ▼
┌──────────────┐
│  MySQL Pod   │
│  + PV (10Go) │  (données persistantes)
└──────────────┘
```

---

## Récapitulatif : Docker Compose → Kubernetes

| Docker Compose | Kubernetes | Pourquoi |
|---|---|---|
| `services.app` | Deployment + Service | Scaling, self-healing |
| `services.db` | StatefulSet + Service + PVC | Données persistantes |
| `services.traefik` | Ingress Controller | Natif à Kubernetes |
| `environment:` | ConfigMap + Secret | Séparation sensible/non sensible |
| `volumes: db_data` | PersistentVolumeClaim | Stockage durable |
| `ports: "80:80"` | Service (NodePort/LB) + Ingress | Routing HTTP avancé |
| `depends_on` | Readiness probes | Vérification que le service est prêt |

---

## Questions de vérification

Avant de passer à la suite, essaie de répondre à ces questions :

1. **Si un pod Laravel plante, que se passe-t-il ?** (indice : qui le surveille ?)
2. **Pourquoi on ne met pas le mot de passe MySQL dans un ConfigMap ?**
3. **Si tu n'as pas de PersistentVolume sur MySQL et que le pod redémarre, que se passe-t-il pour tes données ?**
4. **Quelle est la différence entre un Pod et un Deployment ?**
5. **Un utilisateur tape `kubequest.example.com` dans son navigateur. Décris le chemin de la requête jusqu'au pod Laravel.**
