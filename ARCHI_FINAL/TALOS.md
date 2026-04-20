# KubeQuest - Architecture Talos (sans Ansible)

> **Philosophie** : pousser Talos Linux au maximum. Pas de SSH, pas de shell, pas d'Ansible.
> Tout passe par **Terraform** (provisionnement OCI + machine config Talos + bootstrap cluster) et **ArgoCD** (tout le reste).
> Deploiement from scratch : d'un cloud OCI vide a une infra complete en ~10 min avec 2 commandes.

---

## Metaphore generale

Imagine que tu construis un restaurant automatise :

- **Terraform** = l'architecte qui dessine le batiment ET commande les machines de cuisine
- **Talos Linux** = des cuisines hermetiques, verrouillees de l'exterieur, sans porte de service (pas de SSH)
- **Kubernetes** = le chef qui coordonne les cuisiniers (les pods)
- **ArgoCD** = le maitre d'hotel qui lit le menu (le repo Git) et s'assure que les plats correspondent toujours
- **Cilium** = le systeme nerveux du restaurant, voit tout ce qui circule entre les cuisines
- **Kyverno** = l'inspecteur d'hygiene qui refuse les plats non conformes avant qu'ils sortent

Le resultat : un seul `terraform apply` construit le batiment, installe les cuisines, allume les fourneaux.
ArgoCD fait le reste tout seul en lisant le menu.

---

## Principes directeurs

1. **Pas d'Ansible**. Terraform gere TOUT : VMs, OS, machine config Talos, bootstrap K8s.
2. **Pas de SSH**. Talos expose uniquement son API mTLS (port 50000). Aucun humain ne se connecte en shell.
3. **3 repos GitLab** seulement : `terraform`, `gitops`, `app`.
4. **Helm charts officiels** pour 90% des composants (ingress-nginx, cert-manager, kube-prometheus-stack, etc.).
5. **1 fichier YAML par ressource K8s** dans les templates Helm custom.
6. **Replicas=1 par defaut** (HPA desactive) pour pouvoir casser en demo et montrer la resilience apres.
7. **Scan securite** dans la CI : Trivy pour les images + Kyverno pour les manifests.

---

## Infrastructure : 4 VMs sur OCI free tier

Cible : region **eu-marseille-1**, instances **ARM Ampere A1** (4 OCPU + 24 Go RAM au total gratuitement).

| VM | Role K8s | Labels | Taints | Composants principaux |
|---|---|---|---|---|
| **kube-1** | control-plane + etcd | `node-role.kubernetes.io/control-plane` | Aucun | ArgoCD, Dex, Kyverno |
| **kube-2** | worker | `node-role=app` | Aucun | App Laravel (r=1), MySQL, Headlamp |
| **ingress** | worker | `node-role=ingress` | `dedicated=ingress:NoSchedule` | Cilium Ingress, cert-manager, oauth2-proxy |
| **monitoring** | worker | `node-role=monitoring` | `dedicated=monitoring:NoSchedule` | Prometheus, Grafana, Loki, Alertmanager |

> Repartition RAM : 8 Go pour kube-1, 8 Go pour kube-2, 4 Go pour ingress, 4 Go pour monitoring.
> A ajuster selon les quotas free tier reels d'OCI.

---

## Schema d'infrastructure

```
                         INTERNET
                            |
                     +------+------+
                     |   ingress   |  Talos Linux (ARM)
                     | Cilium Ingress (eBPF)
                     | cert-manager
                     | oauth2-proxy
                     | Hubble UI
                     +------+------+
                            |
               +------------+------------+
               |                         |
        +------+------+          +-------+------+
        |   kube-1    |          |    kube-2    |
        | Talos       |          |   Talos      |
        | K8s ctrl-pln|          |   K8s worker |
        | etcd        |          |   App Laravel|
        | ArgoCD      |          |   MySQL      |
        | Dex         |          |   Headlamp   |
        | Kyverno     |          |              |
        +-------------+          +--------------+
               |                         |
               +------------+------------+
                            |
                     +------+------+
                     | monitoring  |  Talos Linux
                     | Prometheus  |
                     | Grafana     |
                     | Loki        |
                     | Alertmanager|
                     +-------------+

talosctl (laptop)  ----API mTLS:50000---->  Talos nodes (ZERO SSH)
Terraform (laptop) ----OCI API + Talos API---->  Tout

GitLab (SaaS)
  +-- 3 repos : terraform, gitops, app
  +-- Container Registry (images Docker)
  +-- CI/CD (.gitlab-ci.yml) + Trivy scan
  +-- GitLab Agent for K8s (tunnel securise vers le cluster)
```

---

## Les 3 repos GitLab

### REPO 1 : `kubequest-terraform`
Provisionne les VMs OCI **et** configure Talos **et** bootstrap le cluster.
C'est LE repo qui remplace l'ancien couple terraform+ansible.

Voir [infra/oci-terraform.md](infra/oci-terraform.md) et [infra/talos.md](infra/talos.md).

### REPO 2 : `kubequest-gitops`
Source de verite pour ArgoCD. Contient les values des Helm charts et les manifests custom.
ArgoCD surveille ce repo et reconcilie automatiquement.

Voir [gitops/argocd.md](gitops/argocd.md) et [gitops/gitlab.md](gitops/gitlab.md).

### REPO 3 : `kubequest-app`
Code source Laravel + Dockerfile + pipeline CI/CD (build, test, scan Trivy, push image, update GitOps).

Voir [gitops/gitlab.md](gitops/gitlab.md) et [app/laravel-chart.md](app/laravel-chart.md).

---

## Deploiement from scratch (cloud vide -> tout tourne)

```
Prerequis :
  - Compte OCI avec API key configuree (~/.oci/config)
  - Compte GitLab avec les 3 repos pousses
  - Image Talos ARM64 uploadee comme "custom image" sur OCI
  - talosctl + terraform + kubectl + helm installes en local

Etape 1 : terraform apply                                  (~5 min)
  $ cd kubequest-terraform
  $ terraform init
  $ terraform apply -auto-approve
  -> Cree : VCN, subnet, security list, 4 instances ARM, volumes
  -> Genere les machine configs Talos (controlplane + workers)
  -> Applique les configs via l'API Talos
  -> Bootstrap le cluster Kubernetes
  -> Recupere le kubeconfig
  -> Installe Cilium comme CNI
  -> Bootstrap ArgoCD
  -> Applique l'App-of-Apps

Etape 2 : ArgoCD prend le relais                           (~5 min automatique)
  -> Lit le repo kubequest-gitops
  -> Deploie dans l'ordre :
     1. cert-manager + Cilium Ingress
     2. SOPS + sealed-secrets
     3. Kyverno + policies
     4. Dex + oauth2-proxy
     5. kube-prometheus-stack + Loki
     6. Headlamp
     7. Velero
     8. App Laravel + MySQL

Etape 3 : Verification
  $ kubectl get applications -n argocd
  -> Tout "Synced" et "Healthy"
  $ open https://argocd.kubequest.example.com

TOTAL : ~10 min d'un cloud vide a une infra complete, en 2 commandes.
```

---

## Couverture des bonus du sujet

| # | Bonus | Fichier concerne |
|---|---|---|
| 1 | **Let's Encrypt + cert-manager** | [networking/cert-manager.md](networking/cert-manager.md) |
| 2 | **ArgoCD GitOps** | [gitops/argocd.md](gitops/argocd.md) |
| 3 | **Multi-tenant auth Prometheus/Loki** | [observability/kube-rbac-proxy.md](observability/kube-rbac-proxy.md) |
| 4 | **Evaluation securite Helm charts** | [security/trivy.md](security/trivy.md) |
| 5 | **RBAC K8s granulaire** | [security/rbac.md](security/rbac.md) |
| 6 | **Renforcement reseau L7** | [networking/cilium.md](networking/cilium.md) |
| 7 | **Images Docker legeres** | [app/laravel-chart.md](app/laravel-chart.md) |
| 8 | **Zero-downtime deployment** | [app/zero-downtime.md](app/zero-downtime.md) |
| 9 | **Private registry** | [gitops/gitlab.md](gitops/gitlab.md) |

---

## Plan de lecture suggere

1. **Commence par l'infra** : [infra/oci-terraform.md](infra/oci-terraform.md) -> [infra/talos.md](infra/talos.md)
2. **Puis le reseau** : [networking/cilium.md](networking/cilium.md) -> [networking/cert-manager.md](networking/cert-manager.md)
3. **Puis GitOps** : [gitops/argocd.md](gitops/argocd.md) -> [gitops/gitlab.md](gitops/gitlab.md)
4. **Puis securite** : [security/kyverno.md](security/kyverno.md) -> [security/rbac.md](security/rbac.md) -> [security/dex-oauth2-proxy.md](security/dex-oauth2-proxy.md) -> [security/sops-age.md](security/sops-age.md) -> [security/trivy.md](security/trivy.md)
5. **Puis observabilite** : [observability/prometheus-grafana.md](observability/prometheus-grafana.md) -> [observability/loki.md](observability/loki.md) -> [observability/kube-rbac-proxy.md](observability/kube-rbac-proxy.md)
6. **Puis l'app** : [app/laravel-chart.md](app/laravel-chart.md) -> [app/mysql.md](app/mysql.md) -> [app/zero-downtime.md](app/zero-downtime.md) -> [app/velero.md](app/velero.md)
7. **Enfin la demo** : [demo/scenarios.md](demo/scenarios.md)

---

## Question de verification

> Sans Ansible, qui s'occupe de :
> - Creer les VMs sur OCI ?
> - Installer l'OS (Talos) ?
> - Configurer les noeuds Kubernetes (quel role, quels taints) ?
> - Faire demarrer le cluster ?
>
> Et sur la machine Talos elle-meme, si tu veux debugger un probleme, qu'est-ce que tu utilises a la place de `ssh root@kube-1` ?

(Reponse dans [infra/talos.md](infra/talos.md).)
