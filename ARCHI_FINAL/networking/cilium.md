# Cilium - CNI eBPF + Ingress + Network Policies L7

## Metaphore

**Cilium** = le systeme nerveux du cluster. Chaque paquet reseau est "senti" par des sondes (eBPF) directement dans le kernel Linux, a la vitesse de la lumiere. Rien ne passe inapercu.

Compare a un CNI classique (Flannel, Calico en mode iptables) :

- **Flannel** = un policier qui arrete chaque voiture a chaque intersection pour verifier les papiers. Lent.
- **Cilium eBPF** = des cameras intelligentes a toutes les intersections qui reconnaissent les plaques instantanement et routent sans jamais arreter les voitures. Rapide.

En plus de transporter les paquets (CNI), Cilium fait 3 jobs en 1 :
1. **Ingress** : point d'entree HTTP/HTTPS (remplace nginx-ingress)
2. **NetworkPolicies L7** : regles de firewall qui comprennent le HTTP (verbes GET/POST, chemins, headers)
3. **Observabilite** : chaque flux reseau est visible dans Hubble

---

## Role dans l'architecture

Cilium est installe **directement par Terraform** juste apres le bootstrap K8s (voir [infra/talos.md](../infra/talos.md)). C'est prerequis : sans CNI, les pods ne peuvent pas communiquer.

Ensuite ArgoCD gere les versions futures et les values.

---

## Pourquoi Cilium plutot que nginx-ingress + Calico ?

| Aspect | nginx-ingress + Flannel | Cilium (CNI + Ingress) |
|---|---|---|
| Nombre de composants | 2 | 1 |
| Performance | Bonne | Excellente (eBPF) |
| Network Policies | L3/L4 uniquement | L3/L4 + **L7 (HTTP, gRPC, Kafka)** |
| Observabilite | Logs nginx | **Hubble UI** : voir le trafic en temps reel |
| kube-proxy | Oui (iptables) | Non (remplace par Cilium) |
| Compatibilite Talos | Oui | **Tres bonne** (Talos + Cilium = combo recommande) |

---

## Installation via Terraform (juste apres bootstrap)

Voir [infra/talos.md](../infra/talos.md) pour `cilium.tf`. Le fichier `values/cilium.yaml` :

```yaml
# modules/talos/values/cilium.yaml
# Talos = kernel 6.x donc eBPF complet supporte.
# On active : kube-proxy replacement, Ingress, Hubble.

kubeProxyReplacement: true
k8sServiceHost: "localhost"            # Talos utilise un KubePrism local
k8sServicePort: 7445

# Remplace entierement kube-proxy (plus rapide, plus observable)
securityContext:
  capabilities:
    ciliumAgent:
      - CHOWN
      - KILL
      - NET_ADMIN
      - NET_RAW
      - IPC_LOCK
      - SYS_ADMIN
      - SYS_RESOURCE
      - DAC_OVERRIDE
      - FOWNER
      - SETGID
      - SETUID
    cleanCiliumState:
      - NET_ADMIN
      - SYS_ADMIN
      - SYS_RESOURCE

cgroup:
  autoMount:
    enabled: false
  hostRoot: /sys/fs/cgroup

# --- Ingress Controller integre ---
ingressController:
  enabled: true
  default: true
  loadbalancerMode: shared             # Une seule IP pour tous les Ingress
  service:
    type: NodePort                     # Sur OCI : NodePort car pas de cloud LB gratuit
    insecureNodePort: 30080
    secureNodePort: 30443

# --- Hubble (observability) ---
hubble:
  enabled: true
  relay:
    enabled: true
  ui:
    enabled: true
    ingress:
      enabled: true
      className: cilium
      hosts: ["hubble.kubequest.example.com"]
      tls:
        - secretName: hubble-ui-tls
          hosts: ["hubble.kubequest.example.com"]

# --- Node selector pour les pods Cilium operator ---
operator:
  replicas: 1                          # 1 pour le controlplane unique

# --- Routage : on laisse le defaut VXLAN (fonctionne sur OCI) ---
routingMode: tunnel
tunnelProtocol: vxlan
```

---

## Network Policies L7 (bonus 6)

La force de Cilium : des policies qui comprennent le HTTP. Fichier dans le repo gitops :

```yaml
# kubequest-gitops/apps/kubequest/charts/laravel-app/templates/networkpolicy.yaml
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: laravel-app
  namespace: kubequest
spec:
  endpointSelector:
    matchLabels:
      app.kubernetes.io/name: kubequest
  ingress:
    # Seul l'Ingress Cilium peut parler a l'app, et UNIQUEMENT sur GET/POST
    - fromEndpoints:
        - matchLabels:
            "io.cilium.k8s.policy.serviceaccount": "cilium-ingress"
      toPorts:
        - ports:
            - port: "80"
              protocol: TCP
          rules:
            http:
              - method: "GET"
              - method: "POST"
              - method: "HEAD"
    # Prometheus peut scraper les metriques
    - fromEndpoints:
        - matchLabels:
            app.kubernetes.io/name: prometheus
      toPorts:
        - ports:
            - port: "9090"
              protocol: TCP
          rules:
            http:
              - method: "GET"
                path: "/metrics"
  egress:
    # L'app peut parler a MySQL (et RIEN d'autre)
    - toEndpoints:
        - matchLabels:
            app.kubernetes.io/name: mysql
      toPorts:
        - ports:
            - port: "3306"
              protocol: TCP
    # DNS
    - toEndpoints:
        - matchLabels:
            "k8s:io.kubernetes.pod.namespace": kube-system
            "k8s:k8s-app": kube-dns
      toPorts:
        - ports:
            - port: "53"
              protocol: UDP
          rules:
            dns:
              - matchPattern: "*"
```

Ce qui est magique : une policy L7 refuse une requete `DELETE /api/users` meme si la source est autorisee en L4. Tu peux dire "cette app ne peut que lire la base, pas supprimer".

---

## IngressClass Cilium (utilisation dans les charts)

```yaml
# Dans un Ingress de l'app Laravel :
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: kubequest
  namespace: kubequest
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt-prod
spec:
  ingressClassName: cilium              # <-- au lieu de "nginx"
  tls:
    - hosts: ["app.kubequest.example.com"]
      secretName: app-tls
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

---

## Demo parlante : Hubble en temps reel

Voir [hubble.md](hubble.md). Pendant un load test, Hubble montre :
- Chaque requete HTTP avec son code de reponse
- Le chemin reseau pod -> pod
- Les connexions refusees par NetworkPolicy (en rouge)

---

## Question de verification

> 1. Pourquoi desactiver kube-proxy quand on installe Cilium ?
> 2. Qu'est-ce qui change entre une NetworkPolicy native K8s (L3/L4) et une CiliumNetworkPolicy (L7) ?
> 3. Sur OCI free tier, pourquoi on expose Cilium Ingress en NodePort et pas en LoadBalancer ?

(Reponses : 1. Cilium le remplace en eBPF, plus rapide et evite la duplication. 2. L7 peut filtrer par methode HTTP, chemin, headers (ex: "autoriser GET /api mais pas DELETE /api"). 3. OCI LoadBalancer n'est pas dans le free tier, NodePort + DNS pointant vers l'IP publique de la VM `ingress` suffit.)
