# Dex + OAuth2-Proxy - Authentification OIDC centralisee

## Metaphore

**Dex** = le **bureau des badges** de l'entreprise. Il ne connait pas les gens directement (les employes), mais il sait a qui demander (Google, GitHub, GitLab, LDAP). Quand tu arrives, Dex te demande : "Montre-moi ton passeport (ton compte GitLab)", puis te remet un badge interne valable dans tout le cluster.

**OAuth2-Proxy** = le **portier** a l'entree de chaque salle (Grafana, Hubble UI, Headlamp). Il regarde ton badge Dex avant de te laisser entrer. Pas de badge = porte fermee.

---

## Role dans l'architecture

Objectif : tu te connectes **une seule fois** avec ton compte GitLab, et tu peux acceder a :
- ArgoCD UI
- Grafana
- Hubble UI
- Headlamp
- Kubernetes API (via kubectl)

Chacun a sa propre auth, mais toutes passent par Dex qui passe par GitLab.

---

## Schema du flow (ArgoCD exemple)

```
  User --(1)--> argocd.kubequest.example.com
                      |
                      v
                (2) Redirect Dex OIDC
                      |
                      v
                (3) Dex redirige vers gitlab.com/oauth/authorize
                      |
                      v
                (4) User s'authentifie sur GitLab
                      |
                      v
                (5) GitLab renvoie un token a Dex avec les groupes
                      |
                      v
                (6) Dex genere un JWT ArgoCD avec les groupes mappes
                      |
                      v
                (7) ArgoCD lit les groupes, applique RBAC
                      |
                      v
                (8) User voit l'UI ArgoCD avec les bonnes permissions
```

Pour Grafana / Hubble / Headlamp (qui n'ont pas d'auth OIDC native propre), on passe par **oauth2-proxy** comme reverse proxy intermediaire.

---

## Installation Dex

```yaml
# kubequest-gitops/argocd/applications/dex.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: dex
  namespace: argocd
spec:
  project: platform
  source:
    repoURL: https://charts.dexidp.io
    chart: dex
    targetRevision: 0.18.0
    helm:
      valueFiles:
        - $values/platform/dex/values.yaml
  sources:
    - repoURL: https://gitlab.com/yohan/kubequest-gitops.git
      targetRevision: main
      ref: values
  destination:
    server: https://kubernetes.default.svc
    namespace: dex
  syncPolicy:
    automated: { prune: true, selfHeal: true }
    syncOptions: [CreateNamespace=true]
```

### values.yaml

```yaml
# kubequest-gitops/platform/dex/values.yaml
replicaCount: 1

# Ingress + TLS
ingress:
  enabled: true
  className: cilium
  hosts:
    - host: dex.kubequest.example.com
      paths:
        - path: /
          pathType: Prefix
  tls:
    - secretName: dex-tls
      hosts: [dex.kubequest.example.com]
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt-prod

config:
  issuer: https://dex.kubequest.example.com

  storage:
    type: kubernetes
    config:
      inCluster: true

  # --- Connectors : d'ou viennent les identites ---
  connectors:
    - type: gitlab
      id: gitlab
      name: GitLab
      config:
        baseURL: https://gitlab.com
        clientID: $GITLAB_CLIENT_ID
        clientSecret: $GITLAB_CLIENT_SECRET
        redirectURI: https://dex.kubequest.example.com/callback
        groups:
          - kubequest-admins
          - kubequest-developers
          - kubequest-viewers

  # --- Clients : qui peut demander un token a Dex ---
  staticClients:
    - id: argocd
      name: ArgoCD
      redirectURIs:
        - https://argocd.kubequest.example.com/api/dex/callback
      secret: $ARGOCD_DEX_SECRET

    - id: oauth2-proxy
      name: OAuth2 Proxy
      redirectURIs:
        - https://oauth2-proxy.kubequest.example.com/oauth2/callback
      secret: $OAUTH2_PROXY_SECRET

    - id: kubernetes
      name: Kubernetes API
      redirectURIs:
        - http://localhost:8000                  # kubectl local
        - urn:ietf:wg:oauth:2.0:oob
      public: true

# Les secrets sont gerees par SOPS (voir sops-age.md)
envFrom:
  - secretRef:
      name: dex-secrets
```

---

## Configurer l'API K8s pour accepter Dex

Dans la machine config Talos (patches) on ajoute l'OIDC au kube-apiserver :

```yaml
# Patch dans modules/talos/config.tf (controlplane_patches)
cluster:
  apiServer:
    extraArgs:
      oidc-issuer-url: https://dex.kubequest.example.com
      oidc-client-id: kubernetes
      oidc-username-claim: email
      oidc-groups-claim: groups
      oidc-ca-file: /etc/kubernetes/pki/oidc-ca.pem
```

Apres ca, `kubectl --token=<jwt-dex>` fonctionne et les groupes du JWT sont utilises pour RBAC.

---

## OAuth2-Proxy (pour Grafana, Hubble, Headlamp)

Les outils qui n'ont pas d'OIDC natif sont proteges par oauth2-proxy.

### Installation

```yaml
# kubequest-gitops/argocd/applications/oauth2-proxy.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: oauth2-proxy
  namespace: argocd
spec:
  source:
    repoURL: https://oauth2-proxy.github.io/manifests
    chart: oauth2-proxy
    targetRevision: 7.7.0
    helm:
      valueFiles:
        - $values/platform/oauth2-proxy/values.yaml
  sources:
    - repoURL: https://gitlab.com/yohan/kubequest-gitops.git
      targetRevision: main
      ref: values
```

### values.yaml

```yaml
# kubequest-gitops/platform/oauth2-proxy/values.yaml
config:
  clientID: oauth2-proxy
  clientSecret: ""                       # depuis envFrom (SOPS)
  cookieSecret: ""

  configFile: |
    provider = "oidc"
    oidc_issuer_url = "https://dex.kubequest.example.com"
    email_domains = ["*"]
    upstreams = ["static://200"]
    scope = "openid profile email groups"
    allowed_groups = ["kubequest-admins", "kubequest-developers", "kubequest-viewers"]

    # Cookie partage entre tous les sous-domaines kubequest.example.com
    cookie_domains = [".kubequest.example.com"]
    whitelist_domains = [".kubequest.example.com"]
    pass_access_token = true
    set_xauthrequest = true

ingress:
  enabled: true
  className: cilium
  hosts:
    - oauth2-proxy.kubequest.example.com
  tls:
    - secretName: oauth2-proxy-tls
      hosts: [oauth2-proxy.kubequest.example.com]
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt-prod

extraEnv:
  - name: OAUTH2_PROXY_REDIRECT_URL
    value: https://oauth2-proxy.kubequest.example.com/oauth2/callback
```

### Comment proteger une UI (ex: Grafana)

Dans l'Ingress de Grafana :

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: grafana
  annotations:
    # Redirige vers oauth2-proxy si non authentifie
    nginx.ingress.kubernetes.io/auth-url: "https://oauth2-proxy.kubequest.example.com/oauth2/auth"
    nginx.ingress.kubernetes.io/auth-signin: "https://oauth2-proxy.kubequest.example.com/oauth2/start?rd=$escaped_request_uri"
spec:
  ingressClassName: cilium
  rules:
    - host: grafana.kubequest.example.com
      ...
```

Note : l'equivalent Cilium utilise `ExternalAuth` via `CiliumEnvoyConfig` ou on reste sur des annotations compatibles.

---

## Connexion kubectl avec Dex

Pour se connecter a l'API K8s avec son compte GitLab :

```bash
# 1. Installer kubelogin
brew install kubelogin

# 2. Configurer le kubeconfig
kubectl config set-credentials yohan \
  --exec-api-version=client.authentication.k8s.io/v1beta1 \
  --exec-command=kubelogin \
  --exec-arg=get-token \
  --exec-arg=--oidc-issuer-url=https://dex.kubequest.example.com \
  --exec-arg=--oidc-client-id=kubernetes \
  --exec-arg=--oidc-extra-scope=email,groups

# 3. Premiere commande -> ouvre le navigateur -> GitLab -> Dex -> token
kubectl get pods
```

---

## Question de verification

> 1. Pourquoi on utilise Dex au lieu de laisser K8s parler directement a GitLab OIDC ?
> 2. Que se passe-t-il si GitLab est down ? Peut-on encore administrer le cluster ?
> 3. Quel est le role du champ `oidc-groups-claim: groups` dans le kube-apiserver ?

(Reponses : 1. Dex permet d'abstraire le provider d'identite. On peut changer de GitLab a GitHub sans reconfigurer chaque service. Plus, Dex centralise les groupes et peut agreger plusieurs sources. 2. Oui, un admin peut utiliser le kubeconfig "break-glass" genere par Talos qui utilise les certs CA, pas l'OIDC. 3. Il dit a K8s ou trouver les groupes de l'utilisateur dans le JWT. K8s les utilise pour RBAC.)
