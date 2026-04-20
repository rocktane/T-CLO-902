# cert-manager - HTTPS automatique avec Let's Encrypt

## Metaphore

**cert-manager** = le **facteur** qui vient chaque 60 jours remplacer tes certificats HTTPS. Tu ne fais rien, il :
1. Frappe a la porte de Let's Encrypt
2. Prouve que tu es bien le proprietaire du domaine (challenge DNS ou HTTP)
3. Recoit le nouveau certificat
4. Le stocke dans un `Secret` Kubernetes
5. Le renouvelle automatiquement avant expiration

Avant cert-manager : tu `certbot` a la main tous les 3 mois, tu oublies, le site tombe en `NET::ERR_CERT_DATE_INVALID`.
Apres : plus jamais.

---

## Role dans l'architecture

Genere les certificats TLS pour **tous les hosts** exposes :
- `app.kubequest.example.com` (l'app Laravel)
- `argocd.kubequest.example.com` (UI ArgoCD)
- `grafana.kubequest.example.com`
- `hubble.kubequest.example.com`
- `headlamp.kubequest.example.com`

Deploye via ArgoCD (Helm chart officiel `jetstack/cert-manager`).

---

## Installation via ArgoCD

```yaml
# kubequest-gitops/argocd/applications/cert-manager.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: cert-manager
  namespace: argocd
spec:
  project: platform
  source:
    repoURL: https://charts.jetstack.io
    chart: cert-manager
    targetRevision: v1.15.3
    helm:
      values: |
        installCRDs: true
        prometheus:
          enabled: true                # Expose metriques pour Prometheus
  destination:
    server: https://kubernetes.default.svc
    namespace: cert-manager
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
```

---

## ClusterIssuer Let's Encrypt (Bonus 1)

Un `ClusterIssuer` definit **comment** cert-manager demande les certificats. On en fait deux : un pour tester (staging) et un pour la prod.

### Version staging (illimitee, faux certs)

```yaml
# kubequest-gitops/platform/cert-manager/resources/cluster-issuer-staging.yaml
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-staging
spec:
  acme:
    server: https://acme-staging-v02.api.letsencrypt.org/directory
    email: bondaz.theo@gmail.com
    privateKeySecretRef:
      name: letsencrypt-staging-key
    solvers:
      - http01:
          ingress:
            class: cilium
```

### Version prod (rate-limitee, vrais certs)

```yaml
# kubequest-gitops/platform/cert-manager/resources/cluster-issuer-prod.yaml
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-prod
spec:
  acme:
    server: https://acme-v02.api.letsencrypt.org/directory
    email: bondaz.theo@gmail.com
    privateKeySecretRef:
      name: letsencrypt-prod-key
    solvers:
      - http01:
          ingress:
            class: cilium
```

Ces deux fichiers sont dans un dossier synchronise par une Application ArgoCD separee :

```yaml
# kubequest-gitops/argocd/applications/cert-manager-issuer.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: cert-manager-issuer
spec:
  source:
    repoURL: https://gitlab.com/yohan/kubequest-gitops.git
    path: platform/cert-manager/resources
    targetRevision: main
  destination:
    server: https://kubernetes.default.svc
    namespace: cert-manager
  syncPolicy:
    automated: { prune: true, selfHeal: true }
```

---

## Utilisation dans un Ingress

Il suffit d'ajouter une annotation et une section `tls` :

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: kubequest
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt-prod        # <-- magie
spec:
  ingressClassName: cilium
  tls:
    - hosts: ["app.kubequest.example.com"]
      secretName: app-tls                                    # <-- cert-manager cree ce secret
  rules:
    - host: app.kubequest.example.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: kubequest
                port:
                  number: 80
```

cert-manager va :
1. Detecter l'annotation
2. Creer un `Certificate` et un `Order` (CRDs cert-manager)
3. Demarrer un challenge HTTP-01 via Cilium Ingress
4. Stocker le cert dans `Secret/app-tls`
5. Le renouveler automatiquement 30 jours avant expiration

---

## Prerequis DNS

Pour que HTTP-01 fonctionne, tes DNS doivent pointer vers l'IP publique de la VM `ingress` AVANT que cert-manager demande le cert.

```
app.kubequest.example.com       A    <ip-publique-ingress-vm>
argocd.kubequest.example.com    A    <ip-publique-ingress-vm>
grafana.kubequest.example.com   A    <ip-publique-ingress-vm>
hubble.kubequest.example.com    A    <ip-publique-ingress-vm>
headlamp.kubequest.example.com  A    <ip-publique-ingress-vm>
```

Option simplifiee : un seul record wildcard `*.kubequest.example.com` + challenge DNS-01 (plus avance).

---

## Verification

```bash
kubectl get certificate -A
# NAME      READY   SECRET    AGE
# app-tls   True    app-tls   2m

kubectl describe certificate app-tls -n kubequest
# Events:
#   Issuing    Requesting new certificate
#   Generated  Stored new private key
#   Requested  Created new CertificateRequest
#   Issuing    The certificate has been successfully issued
```

---

## Demo parlante

```bash
# Montrer le cert dans le navigateur
curl -vI https://app.kubequest.example.com 2>&1 | grep "issuer"
# *  issuer: C=US; O=Let's Encrypt; CN=R3
```

Pour le jury : "HTTPS automatique, renouvele par un robot, 0 action humaine. Si le cert expire, j'ai une alerte Prometheus qui me previent 7 jours avant."

Alerte Prometheus incluse dans kube-prometheus-stack :
```
certmanager_certificate_expiration_timestamp_seconds - time() < 7 * 24 * 3600
```

---

## Question de verification

> 1. Pourquoi on utilise d'abord `letsencrypt-staging` avant de passer a `letsencrypt-prod` ?
> 2. Ou est stocke physiquement le certificat apres generation ? Qui peut y acceder ?
> 3. Que se passe-t-il si tes DNS ne pointent pas encore vers l'ingress quand cert-manager essaie de generer ?

(Reponses : 1. Let's Encrypt prod a des rate limits stricts (50 certs/semaine/domain). En testant en staging tu ne les consommes pas. 2. Dans un `Secret` K8s dans le namespace de l'Ingress. Les pods du namespace + les admins RBAC peuvent le lire. 3. Le challenge HTTP-01 echoue, cert-manager retry toutes les quelques minutes jusqu'a ce que ca marche.)
