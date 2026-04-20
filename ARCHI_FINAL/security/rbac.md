# RBAC Kubernetes - Permissions granulaires (Bonus 5)

## Metaphore

**RBAC** = les **badges d'acces** d'une entreprise. Chaque role a un badge different :
- **Admin** : badge or. Ouvre toutes les portes.
- **Developer** : badge argent. Peut voir les logs, creer des pods dans son namespace, mais pas supprimer des noeuds.
- **Viewer** : badge blanc. Peut lire, rien d'autre.

**RoleBinding** = associer un badge a une personne (ou un groupe).

---

## Role dans l'architecture

RBAC est **natif K8s**. Pas d'installation a faire. On definit simplement des manifests YAML stockes dans le repo gitops, synchronises par ArgoCD.

Les **utilisateurs** viennent de GitLab via Dex (voir [dex-oauth2-proxy.md](dex-oauth2-proxy.md)). Dex mappe les groupes GitLab -> groupes K8s. On bind les groupes K8s aux ClusterRoles.

---

## Les 3 ClusterRoles

### admin (kubequest-admins)

```yaml
# kubequest-gitops/platform/rbac/cluster-role-admin.yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: kubequest-admin
rules:
  - apiGroups: ["*"]
    resources: ["*"]
    verbs: ["*"]
  - nonResourceURLs: ["*"]
    verbs: ["*"]
```

### developer (kubequest-developers)

```yaml
# kubequest-gitops/platform/rbac/cluster-role-developer.yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: kubequest-developer
rules:
  # Workload management
  - apiGroups: ["", "apps", "batch"]
    resources:
      - pods
      - deployments
      - statefulsets
      - services
      - configmaps
      - jobs
      - cronjobs
    verbs: ["get", "list", "watch", "create", "update", "patch"]

  # Logs et exec (pour debug)
  - apiGroups: [""]
    resources: ["pods/log", "pods/exec"]
    verbs: ["get", "create"]

  # Events (pour voir ce qui se passe)
  - apiGroups: [""]
    resources: ["events"]
    verbs: ["get", "list", "watch"]

  # Ingress et NetworkPolicies en lecture seule
  - apiGroups: ["networking.k8s.io", "cilium.io"]
    resources: ["ingresses", "networkpolicies", "ciliumnetworkpolicies"]
    verbs: ["get", "list", "watch"]

  # PAS de delete sur les namespaces, PAS d'acces aux secrets par defaut
```

### viewer (kubequest-viewers)

```yaml
# kubequest-gitops/platform/rbac/cluster-role-viewer.yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: kubequest-viewer
rules:
  - apiGroups: ["", "apps", "batch", "networking.k8s.io"]
    resources: ["*"]
    verbs: ["get", "list", "watch"]
  - apiGroups: [""]
    resources: ["pods/log"]
    verbs: ["get"]
  # PAS d'exec, PAS de create/update/delete
```

---

## Les ClusterRoleBindings (mapping groupes -> roles)

```yaml
# kubequest-gitops/platform/rbac/cluster-role-bindings.yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: kubequest-admins-binding
subjects:
  - kind: Group
    name: kubequest-admins                  # Groupe Dex (mappe depuis GitLab)
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: kubequest-admin
  apiGroup: rbac.authorization.k8s.io
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: kubequest-developers-binding
subjects:
  - kind: Group
    name: kubequest-developers
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: kubequest-developer
  apiGroup: rbac.authorization.k8s.io
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: kubequest-viewers-binding
subjects:
  - kind: Group
    name: kubequest-viewers
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: kubequest-viewer
  apiGroup: rbac.authorization.k8s.io
```

---

## Application ArgoCD pour le RBAC

```yaml
# kubequest-gitops/argocd/applications/rbac.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: rbac
  namespace: argocd
spec:
  project: platform
  source:
    repoURL: https://gitlab.com/yohan/kubequest-gitops.git
    path: platform/rbac
    targetRevision: main
    directory:
      recurse: true
  destination:
    server: https://kubernetes.default.svc
    namespace: kube-system
  syncPolicy:
    automated: { prune: true, selfHeal: true }
```

---

## Flow complet (exemple)

```
1. Developpeur se connecte a ArgoCD UI
   -> Redirige vers Dex
2. Dex redirige vers GitLab OAuth
3. Developpeur s'authentifie sur GitLab
4. GitLab renvoie un token OIDC avec ses groupes : [kubequest-developers]
5. Dex renvoie ce groupe a ArgoCD
6. ArgoCD + K8s voient : "ce user appartient au groupe kubequest-developers"
7. Le ClusterRoleBinding "kubequest-developers-binding" s'applique
8. L'utilisateur peut faire `kubectl get pods`, mais pas `kubectl delete node`
```

---

## Verification

```bash
# Simuler l'acces d'un user developer
kubectl auth can-i get pods --as=alice --as-group=kubequest-developers
# yes

kubectl auth can-i delete nodes --as=alice --as-group=kubequest-developers
# no

kubectl auth can-i create pods --as=bob --as-group=kubequest-viewers
# no
```

---

## Comptes de service pour la CI

En plus des humains, on a besoin d'un compte pour la CI GitLab :

```yaml
# kubequest-gitops/platform/rbac/service-account-ci.yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: gitlab-ci
  namespace: kube-system
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: gitlab-ci-binding
subjects:
  - kind: ServiceAccount
    name: gitlab-ci
    namespace: kube-system
roleRef:
  kind: ClusterRole
  name: kubequest-developer           # Le CI a les droits d'un dev
  apiGroup: rbac.authorization.k8s.io
```

---

## Question de verification

> 1. Quelle est la difference entre un `Role` et un `ClusterRole` ?
> 2. Pourquoi le `developer` n'a pas le droit de lire les `Secret` ?
> 3. Si tu veux qu'un dev puisse redeployer l'app mais pas lire les mots de passe, comment tu configures ca ?

(Reponses : 1. Role = limite a un namespace. ClusterRole = tout le cluster ou ressources non-namespaced. 2. Pour eviter la fuite de mots de passe MySQL / tokens API. 3. Il faut un ClusterRole qui inclut `deployments` et `pods/delete` mais EXCLUT `secrets`. Mots de passe via SOPS+age ou External Secrets.)
