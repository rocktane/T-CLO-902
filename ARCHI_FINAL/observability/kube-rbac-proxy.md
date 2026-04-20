# kube-rbac-proxy - Multi-tenant auth (Bonus 3)

## Metaphore

**kube-rbac-proxy** = un **vigile** place devant Prometheus et Loki. Il verifie chaque requete entrante :
- "Tu as un badge valide ?" (token OIDC de Dex)
- "Tu as le droit de lire ces metriques ?" (RBAC K8s)
- Si oui -> fait suivre vers Prometheus/Loki
- Si non -> HTTP 401 Unauthorized

Avant : l'API Prometheus etait accessible a qui ouvrait un tunnel. Maintenant : meme avec un `kubectl port-forward`, il faut un token valide.

---

## Role dans l'architecture

Le bonus 3 du sujet demande **"multi-tenant + auth Prometheus/Loki via kube-rbac-proxy"**. Concretement :
- Tout le monde passe par Grafana (auth OAuth2-Proxy deja en place)
- MAIS si quelqu'un veut requeter **directement** Prometheus ou Loki (API REST), kube-rbac-proxy bloque les non-autorises.
- Chaque equipe / groupe Dex voit uniquement les metriques/logs de SES namespaces.

---

## Flow

```
  Client (curl avec token JWT)
           |
           v  HTTPS + Bearer token
  +---------------------+
  | kube-rbac-proxy     |  sidecar dans le pod Prometheus
  |---------------------|
  | 1. Verifier token   |--> Dex (OIDC)
  | 2. Verifier perms   |--> K8s RBAC (SubjectAccessReview)
  | 3. Rewrite tenant   |
  +---------------------+
           |
           v  HTTP localhost:9090
       Prometheus
```

---

## Ajout du sidecar dans kube-prometheus-stack

```yaml
# kubequest-gitops/platform/kube-prometheus-stack/values.yaml (extrait)

prometheus:
  prometheusSpec:
    # Le pod Prometheus utilise un containerPort interne seulement
    listenLocal: true                            # Prometheus ecoute sur 127.0.0.1:9090

    # Sidecar kube-rbac-proxy qui expose 9091 avec auth
    containers:
      - name: kube-rbac-proxy
        image: quay.io/brancz/kube-rbac-proxy:v0.18.0
        args:
          - --secure-listen-address=0.0.0.0:9091
          - --upstream=http://127.0.0.1:9090
          - --config-file=/etc/kube-rbac-proxy/config.yaml
          - --tls-cert-file=/etc/tls/tls.crt
          - --tls-private-key-file=/etc/tls/tls.key
        ports:
          - containerPort: 9091
            name: https
        volumeMounts:
          - name: rbac-config
            mountPath: /etc/kube-rbac-proxy
          - name: tls-certs
            mountPath: /etc/tls
        resources:
          requests: { cpu: 20m, memory: 32Mi }
          limits:   { cpu: 100m, memory: 64Mi }

    volumes:
      - name: rbac-config
        configMap:
          name: kube-rbac-proxy-config
      - name: tls-certs
        secret:
          secretName: prometheus-rbac-proxy-tls    # Cree par cert-manager
```

---

## ConfigMap de config du proxy

```yaml
# kubequest-gitops/platform/kube-prometheus-stack/resources/rbac-proxy-config.yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: kube-rbac-proxy-config
  namespace: monitoring
data:
  config.yaml: |
    authorization:
      resourceAttributes:
        namespace: monitoring
        apiVersion: monitoring.coreos.com/v1
        resource: prometheuses
        subresource: metrics
        name: kube-prometheus-stack
```

Ce fichier dit : "pour acceder, l'utilisateur doit avoir le droit K8s `get prometheuses/metrics` dans le namespace `monitoring`".

---

## ClusterRoles dedies

```yaml
# kubequest-gitops/platform/rbac/cluster-role-metrics-reader.yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: kubequest-metrics-reader
rules:
  - apiGroups: ["monitoring.coreos.com"]
    resources: ["prometheuses/metrics", "loki/metrics"]
    verbs: ["get"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: metrics-reader-binding
subjects:
  - kind: Group
    name: kubequest-admins
    apiGroup: rbac.authorization.k8s.io
  - kind: Group
    name: kubequest-developers
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: kubequest-metrics-reader
  apiGroup: rbac.authorization.k8s.io
```

Seuls les admins et developers peuvent requeter directement les metriques. Les `kubequest-viewers` doivent passer par Grafana.

---

## Meme setup pour Loki

```yaml
# kubequest-gitops/platform/loki-stack/values.yaml (extrait)

loki:
  extraContainers:
    - name: kube-rbac-proxy
      image: quay.io/brancz/kube-rbac-proxy:v0.18.0
      args:
        - --secure-listen-address=0.0.0.0:3101
        - --upstream=http://127.0.0.1:3100
        - --config-file=/etc/kube-rbac-proxy/config.yaml
      ports:
        - containerPort: 3101
          name: https

loki:
  service:
    port: 3101                                # Service expose le port du proxy, pas de Loki direct
    targetPort: 3101
```

---

## Ingress protege

```yaml
# kubequest-gitops/platform/kube-prometheus-stack/resources/prometheus-ingress.yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: prometheus
  namespace: monitoring
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt-prod
spec:
  ingressClassName: cilium
  tls:
    - hosts: [prometheus.kubequest.example.com]
      secretName: prometheus-tls
  rules:
    - host: prometheus.kubequest.example.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: kube-prometheus-stack-prometheus
                port:
                  number: 9091                  # Port du sidecar, pas Prometheus direct
```

---

## Test d'acces

```bash
# 1. Recuperer un token JWT via Dex
TOKEN=$(kubelogin get-token --oidc-issuer-url=https://dex.kubequest.example.com ...)

# 2. Requete avec le token -> OK
curl -H "Authorization: Bearer $TOKEN" \
     https://prometheus.kubequest.example.com/api/v1/query?query=up

# 3. Sans token -> 401
curl https://prometheus.kubequest.example.com/api/v1/query?query=up
# HTTP/1.1 401 Unauthorized

# 4. Avec token mais utilisateur dans le groupe "viewers" (pas de metrics-reader) -> 403
curl -H "Authorization: Bearer $VIEWER_TOKEN" \
     https://prometheus.kubequest.example.com/api/v1/query?query=up
# HTTP/1.1 403 Forbidden
```

---

## Grafana continue de marcher

Grafana n'est pas impacte : il est dans le meme cluster et parle a Prometheus via `http://kube-prometheus-stack-prometheus.monitoring.svc:9091` avec son propre ServiceAccount qui a les droits metrics-reader.

---

## Question de verification

> 1. Si kube-rbac-proxy plante, est-ce que Prometheus est encore joignable via le port-forward ?
> 2. Pourquoi le champ `listenLocal: true` dans les prometheusSpec est crucial ?
> 3. Comment un utilisateur obtient-il un token JWT Dex pour tester ?

(Reponses : 1. Non, parce que le Service et l'Ingress pointent vers le port du sidecar, pas vers Prometheus direct. Ceci dit, `kubectl port-forward pod/prometheus-xxx 9090:9090` marcherait, mais il faut les droits K8s pour faire ca. 2. Sans ca, Prometheus ecouterait sur 0.0.0.0:9090 et un attaquant pourrait skipper le proxy en ciblant directement le port. 3. Via `kubelogin get-token` qui ouvre le navigateur, login GitLab via Dex, renvoie le JWT.)
