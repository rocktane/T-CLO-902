# ArgoCD - GitOps (Bonus 2)

## Metaphore

**ArgoCD** = un **robot jardinier** qui regarde en permanence un livre (ton repo Git) et compare avec le jardin (le cluster K8s). Des qu'il voit une difference, il remet le jardin conforme au livre.

Concretement :
- Tu changes un fichier YAML dans GitLab (ex: `image.tag: v42`)
- Tu push
- ArgoCD detecte le changement en ~3 minutes (ou webhook = instantane)
- Il applique le changement sur le cluster
- Si quelqu'un fait un `kubectl edit` "a la main" et modifie quelque chose, ArgoCD **repasse par-dessus** pour remettre ce qui est dans Git

Le repo Git devient la **source de verite unique**. Personne ne peut bricoler en prod sans laisser de trace.

---

## Role dans l'architecture

ArgoCD est installe sur `kube-1` par **Terraform** lors du bootstrap initial (voir [../infra/talos.md](../infra/talos.md)). Ensuite, **ArgoCD se gere lui-meme** : sa config est dans le repo gitops, il se synchronise sur ses propres manifests.

**Tout le reste de la plateforme** est deploye par ArgoCD : Cilium (versions suivantes), cert-manager, Kyverno, Prometheus, l'app Laravel, etc.

---

## Le pattern App-of-Apps

Une seule Application ArgoCD ("root") pointe vers un dossier qui contient **toutes les autres Applications**. C'est recursif et scalable.

```
repo kubequest-gitops/
└── argocd/
    ├── app-of-apps.yaml              <-- Application "root"
    └── applications/                  <-- Dossier surveille par root
        ├── cilium.yaml                <-- Chaque fichier = 1 Application
        ├── cert-manager.yaml
        ├── cert-manager-issuer.yaml
        ├── kyverno.yaml
        ├── kyverno-policies.yaml
        ├── dex.yaml
        ├── oauth2-proxy.yaml
        ├── sops-secrets-operator.yaml
        ├── kube-prometheus-stack.yaml
        ├── loki-stack.yaml
        ├── headlamp.yaml
        ├── velero.yaml
        ├── rbac.yaml
        └── kubequest-app.yaml
```

---

## app-of-apps.yaml

```yaml
# kubequest-gitops/argocd/app-of-apps.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: root
  namespace: argocd
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://gitlab.com/yohan/kubequest-gitops.git
    path: argocd/applications
    targetRevision: main
    directory:
      recurse: true
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true                       # Supprime les apps supprimees du repo
      selfHeal: true                    # Corrige les derives manuelles
```

---

## Exemple d'Application pointant vers un Helm chart officiel

ArgoCD supporte les Helm repos nativement (pas besoin de wrapper Chart.yaml) :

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
    targetRevision: 65.1.0              # Version pinnee
    helm:
      # Les values sont chargees depuis le repo gitops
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
      - ServerSideApply=true
```

---

## AppProjects (isolation entre composants)

Pour eviter qu'une Application "app" modifie des ressources "platform", on utilise des AppProjects :

```yaml
# kubequest-gitops/argocd/projects/platform.yaml
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: platform
  namespace: argocd
spec:
  description: "Infrastructure platform components"
  sourceRepos:
    - "https://gitlab.com/yohan/kubequest-gitops.git"
    - "https://charts.jetstack.io"
    - "https://prometheus-community.github.io/helm-charts"
    - "https://grafana.github.io/helm-charts"
    - "https://helm.cilium.io/"
    - "https://kyverno.github.io/kyverno/"
    - "https://charts.dexidp.io"
    - "https://oauth2-proxy.github.io/manifests"
    - "https://headlamp-k8s.github.io/headlamp/"
    - "https://vmware-tanzu.github.io/helm-charts"
  destinations:
    - namespace: "*"
      server: https://kubernetes.default.svc
  clusterResourceWhitelist:
    - group: "*"
      kind: "*"
```

```yaml
# kubequest-gitops/argocd/projects/applications.yaml
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: applications
spec:
  description: "Business applications"
  sourceRepos:
    - "https://gitlab.com/yohan/kubequest-gitops.git"
    - "https://charts.bitnami.com/bitnami"
  destinations:
    - namespace: "kubequest"
      server: https://kubernetes.default.svc
    - namespace: "kubequest-*"
      server: https://kubernetes.default.svc
  namespaceResourceWhitelist:
    - group: "*"
      kind: "*"
```

---

## Sync policies

Pour chaque Application, on choisit :

| Option | Effet |
|---|---|
| `automated: {}` | Sync manuel uniquement (bouton dans l'UI) |
| `automated.prune: true` | Supprime les ressources retirees du Git |
| `automated.selfHeal: true` | Reapplique apres une derive manuelle (`kubectl edit`) |
| `syncOptions: [CreateNamespace=true]` | Cree le namespace s'il n'existe pas |
| `syncOptions: [ServerSideApply=true]` | Pour les CRDs tres gros (kube-prometheus-stack) |

Par defaut dans ce projet : **tout est en selfHeal + prune**. Si quelqu'un fait un `kubectl edit` en prod, ArgoCD repasse par-dessus en 3 min.

---

## Acces UI ArgoCD

L'UI d'ArgoCD est exposee via Cilium Ingress, protegee par Dex + oauth2-proxy :

```yaml
# Extrait de values ArgoCD
server:
  ingress:
    enabled: true
    ingressClassName: cilium
    hosts: ["argocd.kubequest.example.com"]
    tls:
      - secretName: argocd-tls
        hosts: ["argocd.kubequest.example.com"]
    annotations:
      cert-manager.io/cluster-issuer: letsencrypt-prod
  extraArgs:
    - --insecure                       # TLS termine par Ingress
  config:
    dex.config: |
      connectors:
        - type: gitlab
          id: gitlab
          name: GitLab
          config:
            clientID: $dex.gitlab.clientId
            clientSecret: $dex.gitlab.clientSecret
            redirectURI: https://argocd.kubequest.example.com/api/dex/callback
            groups: [kubequest-admins, kubequest-developers]
```

Login via GitLab -> ArgoCD recupere les groupes -> RBAC ArgoCD mappe les groupes vers des roles (admin / readonly).

---

## Webhook GitLab -> ArgoCD (sync instantane)

Par defaut ArgoCD poll Git toutes les 3 minutes. On peut accelerer avec un webhook :

```
GitLab : Settings -> Webhooks
  URL : https://argocd.kubequest.example.com/api/webhook
  Secret : <secret partage>
  Trigger : Push events + Tag push events
```

Au prochain `git push`, ArgoCD sync en moins de 2 secondes.

---

## Question de verification

> 1. Si je fais `kubectl delete deployment kubequest -n kubequest` (alors que le Deployment est gere par ArgoCD), que se passe-t-il dans les 3 minutes qui suivent ?
> 2. Pourquoi c'est mieux de stocker la config du cluster dans Git plutot que de faire `kubectl apply` a la main ?
> 3. Que fait concretement l'option `prune: true` ?

(Reponses : 1. ArgoCD detecte la derive, reapplique le manifest du repo, le Deployment revient. 2. Traceabilite (git blame), rollback en 1 commit, audit, revue de code, reproductibilite. 3. Si tu supprimes un fichier du repo, ArgoCD supprime la ressource correspondante du cluster.)
