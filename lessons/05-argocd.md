# Leçon 5 : ArgoCD

## C'est quoi le GitOps ?

Avant de parler d'ArgoCD, il faut comprendre le **GitOps**.

### Le problème sans GitOps

Imaginons la vie sans GitOps :

```
Développeur : "J'ai fini ma feature !"
  → Se connecte au serveur en SSH
  → Tape des commandes kubectl à la main
  → Oublie une commande
  → L'app plante en prod
  → "C'était quoi déjà la commande que j'avais tapée la dernière fois ?"
  → Panique
```

**Problèmes** :
- Personne ne sait exactement ce qui tourne en production
- Pas d'historique des changements
- Impossible de revenir en arrière facilement
- "Ça marchait sur mon PC" → la prod est différente

### La solution : GitOps

**Principe fondamental** : **Git est la source de vérité.** Ce qui est dans le repo Git = ce qui doit tourner en production. Point.

**Analogie** : imagine un restaurant avec une règle stricte. Le menu affiché (Git) doit TOUJOURS correspondre exactement à ce que la cuisine prépare (le cluster). Si quelqu'un ajoute un plat sans l'écrire au menu → le robot manager le retire automatiquement. Si on ajoute un plat au menu → le robot s'assure qu'il est préparé.

```
Le workflow GitOps :

1. Tu modifies un fichier YAML dans Git (ex: replicas: 2 → replicas: 3)
2. Tu fais un commit + push
3. ArgoCD détecte le changement
4. ArgoCD applique le changement au cluster
5. Le cluster correspond maintenant à Git

Si quelqu'un modifie le cluster directement (kubectl edit) :
→ ArgoCD détecte la différence ("drift")
→ ArgoCD peut automatiquement remettre le cluster en accord avec Git
```

---

## ArgoCD

ArgoCD est un outil qui implémente le GitOps pour Kubernetes. C'est un **robot qui surveille ton repo Git** et s'assure que le cluster Kubernetes est toujours synchronisé avec.

**Analogie complète** : ArgoCD c'est comme un chef de chantier très strict. Il a le plan de l'architecte (Git), et il vérifie en permanence que le bâtiment (le cluster) correspond au plan. Si un ouvrier modifie quelque chose sans changer le plan → le chef de chantier le remet comme c'était.

---

## Comment ça marche ?

### Architecture

```
┌─────────────────┐     surveille      ┌──────────────┐
│   Repo Git      │ ◄─────────────── │   ArgoCD     │
│                 │                    │              │
│ helm-chart/     │    synchronise     │ Compare Git  │
│ values-prod.yaml│ ──────────────► │ vs Cluster   │
│                 │                    │              │
└─────────────────┘                    └──────┬───────┘
                                              │
                                              │ applique les changements
                                              ▼
                                    ┌──────────────────┐
                                    │  Cluster K8s     │
                                    │                  │
                                    │  Pods, Services  │
                                    │  Ingress, etc.   │
                                    └──────────────────┘
```

ArgoCD tourne **dans** le cluster Kubernetes (c'est lui-même un ensemble de pods).

### Les concepts clés

#### 1. Application

Dans ArgoCD, une "Application" c'est le lien entre :
- **Source** : un repo Git (contenant un chart Helm ou des manifestes YAML)
- **Destination** : un namespace dans un cluster Kubernetes

```yaml
# Exemple : Application ArgoCD pour KubeQuest
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: kubequest
  namespace: argocd              # ArgoCD vit dans ce namespace
spec:
  project: default

  source:
    repoURL: https://github.com/yohan/kubequest-gitops.git
    targetRevision: main         # La branche à surveiller
    path: helm-chart             # Le dossier dans le repo
    helm:
      valueFiles:
        - values-prod.yaml       # Le fichier de values à utiliser

  destination:
    server: https://kubernetes.default.svc   # Le cluster local
    namespace: kubequest

  syncPolicy:
    automated:                   # Synchronisation automatique
      prune: true                # Supprimer les ressources qui ne sont plus dans Git
      selfHeal: true             # Remettre en état si quelqu'un modifie le cluster à la main
    syncOptions:
      - CreateNamespace=true     # Créer le namespace s'il n'existe pas
```

**Décortiquons :**
- `source` → "Où trouver le code" (repo Git + branche + dossier)
- `destination` → "Où le déployer" (quel cluster + quel namespace)
- `syncPolicy.automated` → "Synchronise automatiquement quand Git change"
- `prune: true` → "Si je supprime un fichier dans Git, supprime la ressource dans le cluster"
- `selfHeal: true` → "Si quelqu'un modifie le cluster à la main, remets comme dans Git"

#### 2. Sync (Synchronisation)

La sync c'est le moment où ArgoCD **applique les changements** de Git vers le cluster.

États possibles :
| État | Signification | Icône |
|---|---|---|
| **Synced** | Le cluster = Git | ✅ Vert |
| **OutOfSync** | Le cluster ≠ Git | 🟡 Jaune |
| **Progressing** | Sync en cours | 🔄 Bleu |
| **Degraded** | Quelque chose ne va pas | ❌ Rouge |
| **Healthy** | Tout fonctionne bien | 💚 Vert |
| **Missing** | Ressource dans Git mais pas dans le cluster | ⚠️ Orange |

#### 3. Projet

Un projet ArgoCD c'est un **groupe de permissions**. Il définit :
- Quels repos Git sont autorisés
- Quels clusters/namespaces sont accessibles
- Quelles ressources Kubernetes peuvent être créées

Pour notre projet, le projet `default` suffit.

---

## Installation d'ArgoCD

```bash
# Créer le namespace
kubectl create namespace argocd

# Installer ArgoCD via Helm
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update

helm install argocd argo/argo-cd \
  --namespace argocd \
  -f values-argocd.yaml
```

```yaml
# values-argocd.yaml
server:
  ingress:
    enabled: true
    hosts:
      - argocd.kubequest.example.com

configs:
  params:
    server.insecure: true    # Si tu utilises un reverse proxy pour le TLS
```

```bash
# Récupérer le mot de passe admin initial
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath="{.data.password}" | base64 -d
```

---

## Le repo GitOps

ArgoCD surveille un repo Git. Voici comment le structurer :

```
kubequest-gitops/
├── apps/                          # Les Applications ArgoCD
│   ├── kubequest-app.yaml         # L'app Laravel
│   ├── monitoring.yaml            # Prometheus + Grafana
│   └── argocd.yaml                # ArgoCD lui-même (inception !)
│
├── helm-chart/                    # Le chart Helm de l'app
│   ├── Chart.yaml
│   ├── values.yaml
│   ├── values-prod.yaml
│   └── templates/
│       ├── deployment.yaml
│       ├── service.yaml
│       └── ...
│
└── README.md
```

---

## Le workflow au quotidien

### Déployer une nouvelle version

```
1. Tu modifies le code Laravel
2. Tu builds une nouvelle image Docker (tag: v1.2.0)
3. Tu push l'image sur un registry
4. Tu modifies values-prod.yaml :
   image:
     tag: "v1.2.0"    # Anciennement "v1.1.0"
5. Tu commit + push sur Git
6. ArgoCD détecte le changement (en ~3 minutes)
7. ArgoCD met à jour le Deployment dans le cluster
8. Kubernetes fait un rolling update (zéro downtime)
9. Terminé ! Pas de SSH, pas de kubectl manuel.
```

### Rollback (retour en arrière)

Option A — via Git :
```bash
# Revenir au commit précédent dans Git
git revert HEAD
git push
# ArgoCD détecte et synchronise → retour à l'ancienne version
```

Option B — via ArgoCD :
```bash
# Voir l'historique
argocd app history kubequest

# Revenir à une version précédente
argocd app rollback kubequest --revision 3
```

Option C — via l'interface web d'ArgoCD (la plus visuelle)

### L'interface web

ArgoCD a une **interface web magnifique** qui montre :
- L'arbre des ressources (Application → Deployment → ReplicaSet → Pods)
- L'état de synchronisation
- Les logs des pods
- Les diffs entre Git et le cluster
- Un bouton "Sync" pour synchroniser manuellement

```
┌──────────────────────────────────────────────────────┐
│  ArgoCD - kubequest                    ✅ Synced     │
├──────────────────────────────────────────────────────┤
│                                                      │
│  Application          Deployment         Pods        │
│  ┌──────────┐       ┌──────────┐     ┌────────┐     │
│  │kubequest │──────►│laravel   │────►│pod-abc │ ✅  │
│  │          │       │          │     │pod-def │ ✅  │
│  │          │       └──────────┘     └────────┘     │
│  │          │       ┌──────────┐     ┌────────┐     │
│  │          │──────►│mysql     │────►│pod-xyz │ ✅  │
│  │          │       └──────────┘     └────────┘     │
│  │          │       ┌──────────┐                     │
│  │          │──────►│laravel   │ (Service)    ✅    │
│  │          │       │-svc      │                     │
│  └──────────┘       └──────────┘                     │
└──────────────────────────────────────────────────────┘
```

---

## Erreurs courantes de débutant

### 1. Modifier le cluster à la main

```bash
# ❌ MAUVAIS — ArgoCD va le remettre comme avant
kubectl edit deployment laravel-app

# ✅ BON — Modifier dans Git
# Édite values-prod.yaml → commit → push → ArgoCD synchronise
```

Avec `selfHeal: true`, ta modification manuelle sera écrasée. C'est fait exprès ! Git est la source de vérité.

### 2. Oublier de pousser l'image Docker avant de changer le tag

```
Tu changes values.yaml : image.tag = "v2.0.0"
Mais tu n'as pas encore build/push l'image v2.0.0
→ ArgoCD va sync, Kubernetes va essayer de pull l'image
→ ImagePullBackOff (l'image n'existe pas)
→ Le pod reste en erreur
```

### 3. Repo Git privé sans configurer l'accès

Si ton repo est privé, ArgoCD ne peut pas le lire. Il faut configurer les credentials :

```bash
argocd repo add https://github.com/yohan/kubequest-gitops.git \
  --username yohan \
  --password <token-github>
```

---

## Questions de vérification

1. **C'est quoi la "source de vérité" dans le GitOps ?**
2. **Tu fais `kubectl scale deployment laravel --replicas=5` directement sur le cluster. Que va faire ArgoCD ?**
3. **Quelle est la différence entre `prune: true` et `selfHeal: true` ?**
4. **Tu veux déployer une nouvelle version de l'app. Décris les étapes dans l'ordre.**
5. **Pourquoi ArgoCD est installé DANS le cluster Kubernetes et pas sur ta machine ?**
