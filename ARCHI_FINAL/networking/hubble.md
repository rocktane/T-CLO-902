# Hubble - Observabilite reseau temps reel

## Metaphore

**Hubble** = les **cameras de surveillance** du cluster. Cilium voit tout ce qui passe (eBPF dans le kernel), et Hubble te donne un **ecran de controle** pour regarder.

Compare a nginx-ingress : tu as des logs texte, tu dois `grep` pendant des heures.
Avec Hubble, tu as une **UI web** qui te montre en temps reel :
- Qui parle a qui (pod A -> pod B)
- Le verbe HTTP, le code de reponse, la latence
- Les flux refuses par les NetworkPolicies (en rouge)

---

## Role dans l'architecture

Hubble est un **sous-composant de Cilium**, installe automatiquement quand on met `hubble.enabled: true` dans les values Cilium (voir [cilium.md](cilium.md)).

Trois composants :
- **hubble** : agent qui collecte les flux eBPF sur chaque noeud
- **hubble-relay** : centralise les flux de tous les noeuds
- **hubble-ui** : interface web

---

## Activation (deja fait dans cilium.yaml)

```yaml
hubble:
  enabled: true
  metrics:
    enabled:
      - dns
      - drop
      - tcp
      - flow
      - port-distribution
      - icmp
      - http
    enableOpenMetrics: true            # Pour que Prometheus scrape
  relay:
    enabled: true
  ui:
    enabled: true
    ingress:
      enabled: true
      className: cilium
      hosts: ["hubble.kubequest.example.com"]
```

---

## Acces a l'UI (protege par OAuth2-Proxy)

L'UI Hubble n'a **pas d'auth native**. Donc on la met derriere **oauth2-proxy + Dex** (voir [../security/dex-oauth2-proxy.md](../security/dex-oauth2-proxy.md)).

URL finale : `https://hubble.kubequest.example.com` -> login via GitLab -> UI Hubble.

---

## Ce qu'on voit dans l'UI

```
 +--------------------------------------------------+
 |  Namespace: kubequest                            |
 |                                                  |
 |   [cilium-ingress] --GET /login 200 5ms--> [laravel-app]
 |   [laravel-app] ---SELECT * FROM users--> [mysql]
 |   [prometheus] -------scrape 9090-------> [laravel-app]
 |                                                  |
 |   [?unknown?]  X-- DENIED by policy -->  [mysql] |   <-- en rouge
 +--------------------------------------------------+
```

---

## Demo en soutenance

```bash
# 1. Ouvrir Hubble UI
open https://hubble.kubequest.example.com

# 2. Lancer un load test (voir demo/scenarios.md)
./scripts/load-test.sh

# -> En temps reel, on voit :
#    - Les requetes qui rentrent via cilium-ingress
#    - Le flux jusqu'a mysql
#    - La latence

# 3. Tenter une connexion non autorisee
kubectl run intruder --image=alpine --rm -it -- wget http://mysql.kubequest:3306

# -> Hubble montre la tentative en ROUGE : "DROPPED by CiliumNetworkPolicy"
```

C'est la demo la plus visuelle du projet. Personne d'autre ne l'aura.

---

## Requetes CLI (pour les geeks)

```bash
# Flux en temps reel d'un namespace
hubble observe --namespace kubequest --follow

# Flux HTTP avec leurs codes de retour
hubble observe --protocol http --namespace kubequest

# Flux refuses par les policies
hubble observe --verdict DROPPED
```

---

## Metriques Prometheus

Hubble expose des metriques reseau consommables par Prometheus :

- `hubble_flows_processed_total` : nombre total de flux
- `hubble_http_requests_total` : par code de retour, methode, source/dest
- `hubble_drop_total` : paquets dropped (utile pour alerter)
- `hubble_tcp_flags_total` : flags TCP (SYN, RST, etc.)

Dashboard Grafana inclus dans kube-prometheus-stack quand Cilium est detecte.

---

## Question de verification

> Un pod compromis essaie de scanner le reseau interne du cluster.
> - Avec Flannel + policies L3/L4, comment le detectes-tu ?
> - Avec Cilium + Hubble, comment le detectes-tu ?
>
> Lequel te permet de reagir le plus vite ?

(Reponse : avec Hubble, en temps reel via des alertes sur `hubble_drop_total` ou via l'UI. Avec Flannel, il faut activer des logs iptables et parser, beaucoup plus lent.)
