# KubeQuest - Architectures proposees

> 2 architectures professionnelles "entreprise" pour repondre au sujet.
> Contrainte commune : 4 VMs AWS (kube-1, kube-2, ingress, monitoring), Terraform, Ansible, Helm.
> Les deux utilisent GitLab (CI/CD, Container Registry, K8s Agent).
> Deploiement from scratch : d'un cloud vide a une infra complete en ~10 min.

### Principes directeurs (issus des retours)

1. **4 repos GitLab** : terraform, ansible, gitops, application
2. **Ansible** pour la configuration des VMs (pas de scripts shell fragiles)
3. **Helm charts officiels** privilegies (bitnami/mysql, kube-prometheus-stack, etc.)
4. **1 fichier YAML par ressource K8s** dans les templates Helm custom
5. **Pas d'auto-scaling par defaut** : replicas=1 et HPA desactive pour pouvoir tester la casse en demo
6. **Pipeline de verification des images** : scan de vulnerabilites (Trivy) dans la CI
7. **From zero** : `terraform apply` + `ansible-playbook` + `kubectl apply` = tout tourne

---

## Couverture des bonus du sujet

Les deux architectures couvrent **100% des bonus**. Voici comment.

| # | Bonus | Archi B | Archi D | Implementation |
|---|---|---|---|---|
| 1 | **Let's Encrypt + cert-manager** | Oui | Oui | Helm chart officiel jetstack/cert-manager + ClusterIssuer Let's Encrypt |
| 2 | **ArgoCD** pour GitOps | Oui | Oui | Coeur des deux architectures (App-of-Apps) |
| 3 | **Multi-tenant + auth Prometheus/Loki** via kube-rbac-proxy | Oui | Oui | Sidecar kube-rbac-proxy devant Prometheus et Loki, auth OIDC via Dex |
| 4 | **Evaluer securite Helm charts** | Oui | Oui | `trivy config` + `kube-score` dans la CI du repo gitops |
| 5 | **Permissions acces orchestrateur** (RBAC K8s) | Oui | Oui | ClusterRoles admin/developer/viewer + RoleBindings mappes groupes Dex/GitLab |
| 6 | **Renforcer l'acces reseau** | Oui (L3/L4) | Oui (L7) | NetworkPolicies natives (B) / CiliumNetworkPolicy L7 (D) |
| 7 | **Images Docker legeres** | Oui | Oui | Multi-stage Dockerfile (builder + runtime alpine/distroless) |
| 8 | **Zero-downtime deployment** | Oui | Oui | RollingUpdate maxUnavailable=0, probes, PDB, preStop hook |
| 9 | **Pull depuis un private registry** | Oui | Oui | GitLab Container Registry + imagePullSecrets |

### Bonus 3 - kube-rbac-proxy (multi-tenant Prometheus/Loki)

```
Requete metriques --> kube-rbac-proxy (sidecar) --> verifie token OIDC via Dex
                          |                              |
                    Si autorise                    Si refuse
                          |                              |
                          v                              v
                    Prometheus/Loki               HTTP 401 Unauthorized
```

Un sidecar `kube-rbac-proxy` est ajoute dans les Deployments Prometheus et Loki
via les values du chart kube-prometheus-stack. Il valide les tokens OIDC emis par Dex.
Seuls les utilisateurs authentifies peuvent requeter les APIs metriques/logs directement.
Grafana reste protege par OAuth2-Proxy (inchange).

Fichiers concernes dans le repo gitops :
- `platform/kube-prometheus-stack/values.yaml` : ajout du sidecar kube-rbac-proxy
- `platform/loki-stack/values.yaml` : idem pour Loki

### Bonus 4 - Scan securite des Helm charts (CI du repo gitops)

```yaml
# kubequest-gitops/.gitlab-ci.yml
stages:
  - lint
  - scan

helm-lint:
  stage: lint
  image: alpine/helm:latest
  script:
    - helm lint apps/kubequest/
    - helm lint apps/kubequest/charts/laravel-app/

scan-manifests:
  stage: scan
  image:
    name: aquasec/trivy:latest
    entrypoint: [""]
  script:
    - helm template apps/kubequest/ > /tmp/rendered.yaml
    - trivy config /tmp/rendered.yaml --exit-code 1 --severity CRITICAL,HIGH

kube-score:
  stage: scan
  image: zegl/kube-score:latest
  script:
    - helm template apps/kubequest/ | kube-score score -
  allow_failure: true

validate-policies:
  stage: scan
  image: ghcr.io/kyverno/kyverno-cli:latest    # Archi D (Kyverno)
  # ou: openpolicyagent/conftest:latest          # Archi B (OPA)
  script:
    - helm template apps/kubequest/ > /tmp/rendered.yaml
    - kyverno apply platform/kyverno/policies/ --resource /tmp/rendered.yaml
```

### Bonus 5 - RBAC K8s granulaire

Fichiers dans `platform/rbac/` (repo gitops), 1 fichier par resource :

```yaml
# cluster-role-admin.yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: kubequest-admin
rules:
  - apiGroups: ["*"]
    resources: ["*"]
    verbs: ["*"]

# cluster-role-developer.yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: kubequest-developer
rules:
  - apiGroups: ["", "apps", "batch"]
    resources: ["pods", "deployments", "services", "configmaps", "jobs"]
    verbs: ["get", "list", "watch", "create", "update", "patch"]
  - apiGroups: [""]
    resources: ["pods/log", "pods/exec"]
    verbs: ["get", "create"]

# cluster-role-viewer.yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: kubequest-viewer
rules:
  - apiGroups: ["", "apps", "batch"]
    resources: ["*"]
    verbs: ["get", "list", "watch"]

# cluster-role-binding-admin.yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: admin-binding
subjects:
  - kind: Group
    name: kubequest-admins         # Groupe venant de Dex (mappe depuis GitLab)
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: kubequest-admin
  apiGroup: rbac.authorization.k8s.io
```

Dex mappe les groupes GitLab -> groupes K8s. Chaque groupe lie a un ClusterRole.

### Bonus 8 - Zero-downtime deployment

```yaml
# Dans deployment.yaml du chart laravel-app
spec:
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 0            # Jamais moins de pods que le minimum
      maxSurge: 1                  # Cree 1 nouveau avant de supprimer l'ancien
  template:
    spec:
      terminationGracePeriodSeconds: 30
      containers:
        - name: laravel
          readinessProbe:
            httpGet:
              path: /health
              port: 80
            initialDelaySeconds: 5
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /health
              port: 80
            initialDelaySeconds: 15
            periodSeconds: 10
          lifecycle:
            preStop:
              exec:
                command: ["/bin/sh", "-c", "sleep 10"]
                # Attend 10s pour que l'Ingress retire le pod du pool

# Dans pdb.yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: kubequest-pdb
spec:
  minAvailable: 1                  # Au moins 1 pod toujours dispo
  selector:
    matchLabels:
      app.kubernetes.io/name: kubequest
```

Script de demo : `scripts/demo-zero-downtime.sh`
Lance des requetes en continu pendant un `helm upgrade` et verifie 0 erreurs HTTP.

---

## Architecture B : "k3s + ArgoCD + GitLab + Ansible" (Approche entreprise classique)

### Philosophie
k3s pour la simplicite, ArgoCD comme cerveau GitOps avec UI riche, Ansible pour configurer les VMs de maniere idempotente, GitLab comme plateforme unifiee. Approche eprouvee, largement documentee. **Replicas=1 par defaut pour pouvoir casser des choses en demo.**

### Schema d'infrastructure

```
                        INTERNET
                           |
                    +------+------+
                    |   ingress   |  VM dediee
                    | nginx-ingress (Helm chart officiel)
                    | cert-manager (Helm chart officiel)
                    | oauth2-proxy (Helm chart officiel)
                    +------+------+
                           |
              +------------+------------+
              |                         |
       +------+------+          +------+------+
       |   kube-1    |          |   kube-2    |
       | k3s server  |          | k3s agent   |
       | ArgoCD      |          | App (r=1)   |
       | Dex         |          | K8s Dashbrd |
       | OPA/Gatekpr |          |             |
       | Sealed Secr.|          |             |
       +-------------+          +-------------+
              |                         |
              +------------+------------+
                           |
                    +------+------+
                    | monitoring  |  VM dediee
                    | Prometheus  |  (kube-prometheus-stack Helm)
                    | Grafana     |
                    | Loki+Promtail (Helm chart officiel)
                    | Alertmanager|
                    +-------------+

GitLab (SaaS gitlab.com)
  +-- Container Registry (images Docker)
  +-- CI/CD (.gitlab-ci.yml) + Trivy scan
  +-- GitLab Agent for K8s (tunnel securise)
  +-- 4 repos : terraform, ansible, gitops, app
```

### Strategie replicas et scaling

```
Par defaut (values.yaml) :
  replicaCount: 1              # UN SEUL pod par defaut
  autoscaling:
    enabled: false             # PAS de HPA par defaut
    minReplicas: 1
    maxReplicas: 5
    targetCPUUtilizationPercentage: 80

Pour la demo scaling (values-scaled.yaml ou override CLI) :
  replicaCount: 2
  autoscaling:
    enabled: true

Pourquoi : en demo, avec replicas=1, si le pod crash
  -> l'app est DOWN
  -> on voit le probleme en temps reel dans ArgoCD/Grafana
  -> on peut ensuite activer le scaling et montrer la resilience
  -> contraste visuel avant/apres tres parlant pour le jury
```

### Utilisation de Helm : les 3 niveaux

```
Niveau 1 : Charts officiels communautaires (90% de la plateforme)
  Chaque composant utilise le Helm chart officiel via ArgoCD :
  - ingress-nginx/ingress-nginx       -> nginx-ingress
  - jetstack/cert-manager             -> cert-manager
  - prometheus-community/kube-prometheus-stack -> monitoring complet
  - grafana/loki-stack                 -> logging
  - kubernetes-dashboard/kubernetes-dashboard
  - gatekeeper/gatekeeper             -> OPA
  - dex/dex                           -> authentification
  - oauth2-proxy/oauth2-proxy
  - bitnami-labs/sealed-secrets
  - bitnami/mysql                     -> base de donnees (dependency du chart app)

  ArgoCD pointe DIRECTEMENT vers le Helm repo officiel + un fichier values.yaml local.
  PAS de Chart.yaml "wrapper" : ArgoCD gere nativement les sources Helm.

Niveau 2 : Chart Helm custom pour l'application Laravel
  Un seul chart custom : laravel-app/
  Templates maison, 1 fichier YAML par ressource K8s :
    deployment.yaml, service.yaml, ingress.yaml, configmap.yaml,
    sealed-secret.yaml, hpa.yaml, pdb.yaml, networkpolicy.yaml,
    service-account.yaml, backup-cronjob.yaml, backup-pvc.yaml

Niveau 3 : Chart "umbrella" qui combine app + mysql
  Chart.yaml avec dependency sur bitnami/mysql
  -> helm install kubequest . deploit l'app ET la base de donnees
```

### Les 4 repos GitLab

```
REPO 1 : gitlab.com/yohan/kubequest-terraform/
==============================================
Provisionnement AWS uniquement. Cree les VMs, le reseau, les security groups.
Ne configure RIEN sur les VMs (c'est le role d'Ansible).

  main.tf
  providers.tf                       # provider "aws" { region = "eu-west-1" }
  variables.tf
  outputs.tf                         # IPs publiques/privees des 4 VMs (consomme par Ansible)
  terraform.tfvars

  modules/
    vpc/
      main.tf                        # aws_vpc, aws_subnet, aws_internet_gateway, aws_route_table
      variables.tf
      outputs.tf
    ec2/
      main.tf                        # aws_instance x4, aws_ebs_volume pour MySQL
      variables.tf
      outputs.tf
    security-groups/
      main.tf                        # 3 security groups: kube-sg, ingress-sg, monitoring-sg
      variables.tf
      outputs.tf

  .gitlab-ci.yml                     # Pipeline Terraform
  # stages: [validate, plan, apply, destroy]
  # validate -> terraform validate + terraform fmt --check + tflint
  # plan     -> terraform plan (artifact: plan.out)
  # apply    -> terraform apply plan.out (manual trigger)
  # destroy  -> terraform destroy (manual trigger, protected)


REPO 2 : gitlab.com/yohan/kubequest-ansible/
============================================
Configuration des VMs apres provisionnement Terraform.
Installe k3s, join les nodes, configure les taints/labels, bootstrap ArgoCD.

  ansible.cfg
  inventory/
    hosts.yml                        # Inventaire statique ou dynamique (terraform output -> hosts)
    # Exemple:
    # all:
    #   children:
    #     k3s_server:
    #       hosts:
    #         kube-1: { ansible_host: <IP> }
    #     k3s_agents:
    #       hosts:
    #         kube-2: { ansible_host: <IP> }
    #         ingress: { ansible_host: <IP> }
    #         monitoring: { ansible_host: <IP> }

  group_vars/
    all.yml                          # Variables communes (k3s version, cluster CIDR, etc.)
    k3s_server.yml                   # Variables specifiques au control-plane
    k3s_agents.yml                   # Variables specifiques aux workers

  roles/
    common/                          # Role commun a toutes les VMs
      tasks/
        main.yml                     # apt update, install prereqs, disable swap, firewall
      handlers/
        main.yml

    k3s-server/                      # Role pour kube-1 (control-plane)
      tasks/
        main.yml                     # curl install k3s server, --disable traefik/servicelb
        fetch-token.yml              # Recupere le node token pour les agents
        fetch-kubeconfig.yml         # Recupere le kubeconfig
      templates/
        k3s-config.yaml.j2           # Config k3s server
      handlers/
        main.yml

    k3s-agent/                       # Role pour kube-2, ingress, monitoring
      tasks/
        main.yml                     # curl install k3s agent, join au server
      templates/
        k3s-agent-config.yaml.j2     # Config k3s agent (server URL, token)

    node-labels/                     # Role pour appliquer labels et taints
      tasks/
        main.yml                     # kubectl label/taint selon le role du noeud
      # ingress   -> label: node-role=ingress,   taint: dedicated=ingress:NoSchedule
      # monitoring -> label: node-role=monitoring, taint: dedicated=monitoring:NoSchedule

    argocd/                          # Role pour bootstrapper ArgoCD
      tasks/
        main.yml                     # kubectl create namespace argocd
                                     # kubectl apply -f install.yaml (manifests officiels)
                                     # Attendre que ArgoCD soit ready
                                     # Configurer le repo GitLab dans ArgoCD
                                     # kubectl apply -f app-of-apps.yaml
      templates/
        argocd-repo-secret.yaml.j2   # Secret pour que ArgoCD accede au repo GitLab
      files/
        app-of-apps.yaml             # Copie locale ou reference au repo gitops

    gitlab-agent/                    # Role pour installer le GitLab Agent K8s
      tasks/
        main.yml                     # helm install gitlab-agent

  playbooks/
    site.yml                         # Playbook principal : orchestre tout
    # Ordre d'execution :
    # 1. common       -> toutes les VMs
    # 2. k3s-server   -> kube-1
    # 3. k3s-agent    -> kube-2, ingress, monitoring
    # 4. node-labels  -> taints et labels sur chaque noeud
    # 5. argocd       -> kube-1 (bootstrap ArgoCD)
    # 6. gitlab-agent -> kube-1 (install GitLab Agent)

    teardown.yml                     # Playbook de nettoyage (drain + reset k3s)

  scripts/
    generate-inventory.sh            # terraform output -json | jq -> hosts.yml
    # Ou utiliser le plugin d'inventaire dynamique Terraform pour Ansible

  .gitlab-ci.yml                     # Pipeline Ansible
  # stages: [lint, deploy]
  # lint   -> ansible-lint + yamllint
  # deploy -> ansible-playbook playbooks/site.yml (manual trigger)


REPO 3 : gitlab.com/yohan/kubequest-gitops/
============================================
Source de verite pour ArgoCD. Contient les values des Helm charts officiels
et la configuration de chaque composant de la plateforme.
ArgoCD surveille ce repo et reconcilie automatiquement.

  argocd/
    app-of-apps.yaml                 # Application ArgoCD racine
    applications/                    # 1 fichier YAML par Application ArgoCD
      nginx-ingress.yaml             # -> pointe vers Helm repo officiel + values
      cert-manager.yaml
      cert-manager-issuer.yaml       # -> pointe vers platform/cert-manager/resources/
      kubernetes-dashboard.yaml
      kube-prometheus-stack.yaml
      loki-stack.yaml
      opa-gatekeeper.yaml
      opa-policies.yaml              # -> pointe vers platform/opa-gatekeeper/policies/
      dex.yaml
      oauth2-proxy.yaml
      sealed-secrets.yaml
      rbac.yaml                      # -> pointe vers platform/rbac/ (bonus 5)
      kubequest-app.yaml             # -> pointe vers apps/kubequest/
    projects/
      platform.yaml                  # AppProject : restreint les namespaces/resources autorisees
      applications.yaml              # AppProject pour les apps metier

  platform/                          # Values et resources supplementaires
    nginx-ingress/
      values.yaml                    # Override du chart officiel
                                     # controller.nodeSelector: node-role=ingress
                                     # controller.tolerations: dedicated=ingress:NoSchedule
    cert-manager/
      values.yaml
      resources/                     # Resources post-install (pas dans le chart)
        cluster-issuer-letsencrypt.yaml
    kubernetes-dashboard/
      values.yaml
    kube-prometheus-stack/
      values.yaml                    # nodeSelector monitoring, tolerations, retention
      dashboards/                    # Dashboards Grafana custom (ConfigMaps)
        kubequest-app.json
        cluster-overview.json
        nginx-ingress.json
    loki-stack/
      values.yaml
    opa-gatekeeper/
      values.yaml
      policies/
        templates/                   # ConstraintTemplates (1 fichier par template)
          k8s-required-labels.yaml
          k8s-container-limits.yaml
          k8s-deny-privileged.yaml
          k8s-require-probes.yaml
        constraints/                 # Instances des templates (1 fichier par contrainte)
          require-labels.yaml
          require-limits.yaml
          deny-privileged.yaml
          require-probes.yaml
    dex/
      values.yaml
    oauth2-proxy/
      values.yaml
    sealed-secrets/
      values.yaml
    rbac/                            # Bonus 5 : RBAC K8s granulaire
      cluster-role-admin.yaml
      cluster-role-developer.yaml
      cluster-role-viewer.yaml
      cluster-role-binding-admin.yaml
      cluster-role-binding-developer.yaml
      cluster-role-binding-viewer.yaml

  apps/
    kubequest/                       # Chart umbrella pour l'application
      Chart.yaml                     # dependencies: [bitnami/mysql]
      values.yaml                    # Values par defaut (replicas: 1, HPA: off)
      values-prod.yaml               # Override prod
      charts/
        laravel-app/                 # Chart Helm CUSTOM (1 fichier par resource K8s)
          Chart.yaml
          values.yaml
          templates/
            _helpers.tpl             # Fonctions Helm reutilisables
            deployment.yaml          # 1 fichier = 1 resource
            service.yaml
            ingress.yaml
            configmap.yaml
            sealed-secret.yaml
            hpa.yaml
            pdb.yaml
            networkpolicy.yaml
            service-account.yaml
            backup-cronjob.yaml
            backup-pvc.yaml

  scripts/
    seal-secret.sh                   # Chiffrer un secret avec kubeseal
    load-test.sh                     # hey/siege pour demo (SANS scaling actif)
    enable-scaling.sh                # Active HPA : argocd app set kubequest -p autoscaling.enabled=true
    chaos-monkey.sh                  # Supprime des pods aleatoirement
    rollback-demo.sh                 # Push image cassee
    demo-opa-reject.sh               # Tente un deploy non conforme
    demo-zero-downtime.sh            # Requetes continues pendant upgrade, verifie 0 erreurs


REPO 4 : gitlab.com/yohan/kubequest-app/
=========================================
Code source de l'application Laravel. Pipeline CI/CD avec scan d'images.

  app/                               # Code Laravel existant
    ...
  docker/
    Dockerfile                       # Multi-stage build (image legere)
    Dockerfile.broken                # Image avec memory leak/CPU loop pour demo casse
    .dockerignore
  tests/
    health-check.sh                  # Verification post-deploy
  .gitlab-ci.yml                     # Pipeline CI/CD (voir ci-dessous)
```

### Pipeline CI/CD GitLab avec scan d'images (.gitlab-ci.yml de l'app)

```yaml
# gitlab.com/yohan/kubequest-app/.gitlab-ci.yml
stages:
  - build
  - test
  - scan          # <-- NOUVEAU : verification des images
  - publish
  - deploy

variables:
  IMAGE: $CI_REGISTRY_IMAGE/laravel-app

# --- BUILD ---
build:
  stage: build
  image: docker:24
  services:
    - docker:24-dind
  script:
    - docker build -t $IMAGE:$CI_COMMIT_SHA -f docker/Dockerfile .
    - docker save $IMAGE:$CI_COMMIT_SHA > image.tar
  artifacts:
    paths: [image.tar]
    expire_in: 1 hour

# --- TEST ---
test:unit:
  stage: test
  image: $IMAGE:$CI_COMMIT_SHA
  script:
    - php artisan test
  needs: [build]

test:lint:
  stage: test
  image: $IMAGE:$CI_COMMIT_SHA
  script:
    - ./vendor/bin/pint --test
  needs: [build]
  allow_failure: true

# --- SCAN SECURITE DES IMAGES ---
scan:trivy:
  stage: scan
  image:
    name: aquasec/trivy:latest
    entrypoint: [""]
  script:
    - trivy image --input image.tar --exit-code 1 --severity CRITICAL,HIGH
        --format table --output trivy-report.txt
    - trivy image --input image.tar --format json --output trivy-report.json
  artifacts:
    paths:
      - trivy-report.txt
      - trivy-report.json
    reports:
      container_scanning: trivy-report.json
    when: always
  needs: [build]
  # exit-code 1 = fail le pipeline si vulnerabilite CRITICAL ou HIGH trouvee

scan:dockerfile:
  stage: scan
  image:
    name: aquasec/trivy:latest
    entrypoint: [""]
  script:
    - trivy config docker/ --exit-code 1 --severity CRITICAL,HIGH
  needs: []
  # Scan du Dockerfile lui-meme (mauvaises pratiques, secrets exposes, etc.)

# --- PUBLISH ---
publish:
  stage: publish
  image: docker:24
  services:
    - docker:24-dind
  script:
    - docker login -u $CI_REGISTRY_USER -p $CI_REGISTRY_PASSWORD $CI_REGISTRY
    - docker load < image.tar
    - docker tag $IMAGE:$CI_COMMIT_SHA $IMAGE:latest
    - docker push $IMAGE:$CI_COMMIT_SHA
    - docker push $IMAGE:latest
  needs: [build, test:unit, scan:trivy]
  only:
    - main

# --- DEPLOY (met a jour le repo GitOps -> ArgoCD sync) ---
deploy:
  stage: deploy
  image: alpine/git
  script:
    - git clone https://oauth2:$GITOPS_TOKEN@gitlab.com/yohan/kubequest-gitops.git
    - cd kubequest-gitops
    - "sed -i 's|tag: .*|tag: \"'$CI_COMMIT_SHA'\"|' apps/kubequest/values-prod.yaml"
    - git add .
    - git commit -m "deploy: update app image to $CI_COMMIT_SHA [skip ci]"
    - git push
  needs: [publish]
  only:
    - main
  # ArgoCD detecte le changement dans le repo gitops et sync automatiquement
```

### Pipeline Terraform (.gitlab-ci.yml du repo terraform)

```yaml
# gitlab.com/yohan/kubequest-terraform/.gitlab-ci.yml
stages:
  - validate
  - plan
  - apply

validate:
  stage: validate
  image: hashicorp/terraform:latest
  script:
    - terraform init
    - terraform validate
    - terraform fmt -check

plan:
  stage: plan
  image: hashicorp/terraform:latest
  script:
    - terraform init
    - terraform plan -out=plan.out
  artifacts:
    paths: [plan.out]
  only:
    - merge_requests
    - main

apply:
  stage: apply
  image: hashicorp/terraform:latest
  script:
    - terraform init
    - terraform apply plan.out
  needs: [plan]
  when: manual                       # Declenchement manuel obligatoire
  only:
    - main
```

### Pipeline Ansible (.gitlab-ci.yml du repo ansible)

```yaml
# gitlab.com/yohan/kubequest-ansible/.gitlab-ci.yml
stages:
  - lint
  - deploy

lint:
  stage: lint
  image: cytopia/ansible-lint:latest
  script:
    - ansible-lint playbooks/site.yml
    - yamllint .

deploy:
  stage: deploy
  image: willhallonline/ansible:latest
  script:
    - ansible-playbook playbooks/site.yml -i inventory/hosts.yml
  when: manual                       # Declenchement manuel
  only:
    - main
```

### ArgoCD : comment il pointe vers les Helm charts officiels

Chaque Application ArgoCD dans `argocd/applications/` pointe **directement** vers le Helm repo officiel. Pas de Chart.yaml "wrapper".

```yaml
# argocd/applications/nginx-ingress.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: nginx-ingress
  namespace: argocd
spec:
  project: platform
  source:
    repoURL: https://kubernetes.github.io/ingress-nginx   # Helm repo OFFICIEL
    chart: ingress-nginx                                    # Chart OFFICIEL
    targetRevision: 4.11.3                                  # Version pinnee
    helm:
      valueFiles: []
      values: |
        controller:
          nodeSelector:
            node-role: ingress
          tolerations:
            - key: dedicated
              value: ingress
              effect: NoSchedule
          resources:
            requests:
              cpu: 100m
              memory: 128Mi
            limits:
              cpu: 500m
              memory: 512Mi
  # OU pointer vers un fichier values.yaml dans le repo gitops :
  # sources:
  #   - repoURL: https://kubernetes.github.io/ingress-nginx
  #     chart: ingress-nginx
  #     targetRevision: 4.11.3
  #   - repoURL: https://gitlab.com/yohan/kubequest-gitops.git
  #     targetRevision: main
  #     ref: values
  #     path: platform/nginx-ingress
  destination:
    server: https://kubernetes.default.svc
    namespace: ingress-system
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
```

### App-of-Apps (le bootstrap)

```yaml
# argocd/app-of-apps.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: root
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://gitlab.com/yohan/kubequest-gitops.git
    path: argocd/applications          # Dossier contenant TOUTES les Applications
    targetRevision: main
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

### Deploiement from scratch (cloud vide -> tout tourne)

```
Prerequis : un compte AWS vide + un compte GitLab avec les 4 repos pousses

Etape 1 : terraform apply                              (~3 min)
  $ cd kubequest-terraform
  $ terraform init && terraform apply -auto-approve
  -> Cree : VPC, subnets, security groups, 4 EC2, EBS volumes
  -> Output : IPs des 4 VMs

Etape 2 : generer l'inventaire Ansible                  (~10 sec)
  $ cd kubequest-ansible
  $ ./scripts/generate-inventory.sh   # terraform output -> hosts.yml
  # Ou : copier manuellement les IPs dans inventory/hosts.yml

Etape 3 : ansible-playbook site.yml                     (~5 min)
  $ ansible-playbook playbooks/site.yml -i inventory/hosts.yml
  -> Installe k3s server sur kube-1
  -> Join kube-2, ingress, monitoring comme agents
  -> Applique les labels et taints sur chaque noeud
  -> Installe ArgoCD sur kube-1
  -> Configure le repo GitLab dans ArgoCD
  -> kubectl apply -f app-of-apps.yaml
  -> Installe le GitLab Agent for K8s

Etape 4 : ArgoCD prend le relais                        (~5 min, automatique)
  -> ArgoCD lit app-of-apps.yaml
  -> Cree les Applications pour chaque composant
  -> Deploie dans l'ordre :
     1. nginx-ingress + cert-manager (infra reseau)
     2. sealed-secrets (prerequis pour les secrets)
     3. OPA/Gatekeeper + policies (securite)
     4. Dex + OAuth2-Proxy (authentification)
     5. kube-prometheus-stack + Loki (monitoring)
     6. Kubernetes Dashboard
     7. App Laravel + MySQL (applicatif)

Etape 5 : Verification
  $ kubectl get applications -n argocd
  -> Tout doit etre "Synced" et "Healthy"
  $ open https://argocd.kubequest.example.com
  -> UI ArgoCD : tout est vert

TOTAL : ~13 min d'un cloud vide a une infra complete
Les etapes 1-3 sont manuelles (ou automatisees via GitLab CI).
L'etape 4 est 100% automatique (ArgoCD).
```

### Demo de casse (replicas=1, pas de HPA)

```
Scenario 1 : "Mon app crash, pas de replicas"
  $ kubectl delete pod -l app.kubernetes.io/name=kubequest -n kubequest
  -> L'app est DOWN pendant ~30 sec (le Deployment recree le pod)
  -> Grafana : trou dans les metriques, erreurs 502 sur nginx
  -> ArgoCD : statut "Progressing" puis "Healthy" quand le pod revient
  -> Message : "Avec 1 seul replica, si le pod meurt, l'app est indisponible"

Scenario 2 : "On active le scaling"
  $ argocd app set kubequest-app -p laravel-app.replicaCount=3
  $ argocd app set kubequest-app -p laravel-app.autoscaling.enabled=true
  -> ArgoCD sync, 3 pods tournent maintenant
  -> kubectl delete pod ... -> l'app reste UP (les 2 autres pods prennent le relais)
  -> Message : "Avec 3 replicas + HPA, l'app est resiliente"

Scenario 3 : "Load test avec auto-scaling"
  $ ./scripts/load-test.sh   # hey -n 10000 -c 100 https://app.kubequest.example.com
  -> HPA detecte le CPU > 80%
  -> Scale de 3 a 5 pods automatiquement
  -> Grafana : courbe de CPU, nombre de pods, latence
  -> ArgoCD : affiche les nouveaux pods en temps reel

Scenario 4 : "Deploiement casse + rollback"
  # Dans le repo app, push l'image cassee (Dockerfile.broken avec memory leak)
  # GitLab CI build + scan (Trivy passe car pas de CVE, juste du code foireux)
  # GitLab CI met a jour le tag dans kubequest-gitops
  # ArgoCD sync la nouvelle version
  -> Le pod crash en boucle (OOMKilled)
  -> ArgoCD : statut "Degraded" (rouge)
  -> Grafana : alerte OOMKilled
  -> Fix : git revert dans kubequest-gitops + push
  -> ArgoCD resync l'ancienne version -> tout revient au vert
```

### Repartition des workloads par VM

| VM | Node labels | Taints | Composants | Justification |
|---|---|---|---|---|
| **kube-1** | `node-role.kubernetes.io/control-plane` | Aucun | k3s server, etcd, ArgoCD, Dex, OPA/Gatekeeper, Sealed Secrets | Control-plane + workloads de gestion |
| **kube-2** | `node-role.kubernetes.io/worker` | Aucun | App Laravel (r=1), MySQL StatefulSet, K8s Dashboard | Worker applicatif |
| **ingress** | `node-role=ingress` | `dedicated=ingress:NoSchedule` | nginx-ingress, cert-manager, oauth2-proxy | Point d'entree isole |
| **monitoring** | `node-role=monitoring` | `dedicated=monitoring:NoSchedule` | Prometheus, Grafana, Loki, Promtail, Alertmanager | Observabilite isolee |

### Points forts
- **Helm charts officiels** pour 90% des composants (pas de YAML a la main)
- **Ansible** : VMs configurees de maniere idempotente et reproductible
- **Trivy** : scan d'images dans la CI, bloque les CVE critiques
- **Replicas=1** par defaut : permet de montrer la casse avant d'activer la resilience
- **From scratch** : `terraform apply` + `ansible-playbook` + ArgoCD = tout tourne
- **1 fichier YAML par resource** dans le chart custom
- UI ArgoCD pour la soutenance

### Points faibles
- ArgoCD consomme ~500MB RAM sur kube-1
- k3s = pas un "vrai" K8s vanilla
- SSH aux VMs = surface d'attaque

---

## Architecture D : "Talos Linux + ArgoCD + Cilium + Ansible" (Approche securite maximale)

### Philosophie
Talos Linux (OS immutable, pas de SSH) + Cilium (eBPF) + Kyverno + ArgoCD. Ansible orchestre `talosctl` au lieu de SSH. Memes principes : Helm charts officiels, replicas=1 par defaut, scan Trivy, deploiement from scratch. **La version "securite maximale" du meme projet.**

### Schema d'infrastructure

```
                        INTERNET
                           |
                    +------+------+
                    |   ingress   |  Talos Linux
                    | Cilium Ingress (eBPF, Helm chart)
                    | cert-manager (Helm chart officiel)
                    | Hubble UI (network observability)
                    +------+------+
                           |
              +------------+------------+
              |                         |
       +------+------+          +------+------+
       |   kube-1    |          |   kube-2    |
       | Talos Linux |          | Talos Linux |
       | K8s ctrl-pln|          | K8s worker  |
       | ArgoCD      |          | App (r=1)   |
       | Kyverno     |          | Headlamp    |
       | Dex         |          |             |
       +-------------+          +-------------+
              |                         |
              +------------+------------+
                           |
                    +------+------+
                    | monitoring  |  Talos Linux
                    | Prometheus  |  (kube-prometheus-stack Helm)
                    | Grafana     |
                    | Loki+Promtail (Helm chart)
                    | Alertmanager|
                    +-------------+

GitLab (SaaS gitlab.com)
  +-- Container Registry + Trivy scan
  +-- CI/CD (.gitlab-ci.yml)
  +-- GitLab Agent for K8s
  +-- 4 repos : terraform, ansible (talosctl), gitops, app

talosctl (laptop ou Ansible) ---API mTLS---> Talos nodes (PAS de SSH)
```

### Differences avec l'Architecture B

| Aspect | Archi B (k3s + Ubuntu) | Archi D (Talos + Cilium) |
|---|---|---|
| **OS** | Ubuntu 22.04 | Talos Linux (immutable, pas de SSH) |
| **Kubernetes** | k3s | Kubernetes vanilla (via Talos) |
| **Ansible fait quoi** | SSH -> install k3s, config | Orchestre `talosctl` (API, pas SSH) |
| **CNI / Ingress** | Flannel + nginx-ingress | Cilium eBPF + Cilium Ingress |
| **Network observability** | Aucune | Hubble UI (trafic temps reel) |
| **Dashboard** | Kubernetes Dashboard | Headlamp (CNCF, plus moderne) |
| **Policy engine** | OPA Gatekeeper (Rego) | Kyverno (YAML natif) |
| **Secrets** | Sealed Secrets (in-cluster) | SOPS + age (chiffrement client) |
| **Backup** | CronJob mysqldump | Velero (cluster complet vers S3) |
| **Securite OS** | Hardening manuel | Securise par design |
| **Debug** | SSH + kubectl | talosctl + kubectl |

### Les 4 repos GitLab

```
REPO 1 : gitlab.com/yohan/kubequest-terraform/
==============================================
Identique a Archi B SAUF :
  - AMI Talos Linux au lieu d'Ubuntu
  - Pas besoin de aws_key_pair (pas de SSH)
  - aws_s3_bucket pour Velero backups en plus

  modules/
    ec2-talos/
      main.tf                        # data source AMI Talos, aws_instance x4
      variables.tf
      outputs.tf
    vpc/
      main.tf
    security-groups/
      main.tf                        # Ports Talos: 50000 (talosctl), 50001 (apid)
                                     # Ports Cilium: 4240, 4244, 8472
  ...


REPO 2 : gitlab.com/yohan/kubequest-ansible/
============================================
Ansible orchestre talosctl au lieu de SSH.
Connection plugin: local (les commandes talosctl sont executees depuis le control node).

  ansible.cfg                        # connection = local (pas de SSH)
  inventory/
    hosts.yml                        # IPs des nodes Talos

  roles/
    talos-generate-config/           # Genere les machine configs Talos
      tasks/
        main.yml                     # talosctl gen config kubequest https://<kube-1-ip>:6443
      templates/
        controlplane-patch.yaml.j2   # Patches: Cilium CNI, cluster DNS, etc.
        worker-patch.yaml.j2
        worker-ingress-patch.yaml.j2 # Taints pour ingress
        worker-monitoring-patch.yaml.j2

    talos-apply-config/              # Applique la config sur chaque noeud
      tasks/
        main.yml                     # talosctl apply-config --nodes <IP> --file <config>
                                     # Boucle sur tous les noeuds

    talos-bootstrap/                 # Bootstrap le cluster Kubernetes
      tasks:
        main.yml                     # talosctl bootstrap --nodes <kube-1-ip>
                                     # talosctl kubeconfig
                                     # Attendre que les nodes soient Ready

    cilium/                          # Installe Cilium (car Talos n'a pas de CNI par defaut)
      tasks/
        main.yml                     # helm install cilium cilium/cilium

    argocd/                          # Identique a Archi B
      tasks/
        main.yml
      files/
        app-of-apps.yaml

    gitlab-agent/
      tasks/
        main.yml

  playbooks/
    site.yml
    # Ordre :
    # 1. talos-generate-config -> control node local
    # 2. talos-apply-config    -> applique configs via talosctl (API)
    # 3. talos-bootstrap       -> bootstrap K8s
    # 4. cilium                -> installe le CNI
    # 5. argocd                -> bootstrap ArgoCD
    # 6. gitlab-agent          -> install GitLab Agent

  scripts/
    generate-inventory.sh


REPO 3 : gitlab.com/yohan/kubequest-gitops/
============================================
Quasi-identique a Archi B, avec les substitutions :

  argocd/
    applications/                    # 1 fichier par Application ArgoCD
      cilium.yaml                    # Remplace nginx-ingress.yaml
      cert-manager.yaml
      cert-manager-issuer.yaml
      headlamp.yaml                  # Remplace kubernetes-dashboard.yaml
      kube-prometheus-stack.yaml
      loki-stack.yaml
      kyverno.yaml                   # Remplace opa-gatekeeper.yaml
      kyverno-policies.yaml
      dex.yaml
      oauth2-proxy.yaml
      velero.yaml                    # Nouveau : backup cluster
      rbac.yaml                      # Bonus 5 : RBAC K8s
      kubequest-app.yaml

  platform/
    cilium/
      values.yaml                    # ingressController.enabled, hubble.enabled
    headlamp/
      values.yaml
    kyverno/
      values.yaml
      policies/                      # ClusterPolicies en YAML pur
        require-labels.yaml
        require-limits.yaml
        deny-privileged.yaml
        require-probes.yaml
        require-non-root.yaml
        restrict-image-registries.yaml
    velero/
      values.yaml                    # backend S3, schedule daily
      schedules/
        daily-backup.yaml
    rbac/                            # Bonus 5 : RBAC K8s granulaire
      cluster-role-admin.yaml
      cluster-role-developer.yaml
      cluster-role-viewer.yaml
      cluster-role-binding-admin.yaml
      cluster-role-binding-developer.yaml
      cluster-role-binding-viewer.yaml
    # cert-manager, kube-prometheus-stack, loki-stack, dex, oauth2-proxy : identiques

  apps/
    kubequest/                       # Identique a Archi B
      Chart.yaml
      values.yaml                    # replicas: 1, HPA: off
      values-prod.yaml
      values-prod.sops.yaml          # Secrets chiffres SOPS+age
      charts/
        laravel-app/
          templates/                 # 1 fichier par resource
            deployment.yaml
            service.yaml
            ingress.yaml             # Cilium IngressClass
            configmap.yaml
            hpa.yaml
            pdb.yaml
            networkpolicy.yaml       # CiliumNetworkPolicy
            service-account.yaml
            backup-cronjob.yaml
            backup-pvc.yaml

  scripts/
    load-test.sh
    enable-scaling.sh
    chaos-monkey.sh
    rollback-demo.sh
    demo-kyverno-reject.sh
    demo-hubble-traffic.sh
    demo-velero-restore.sh
    demo-zero-downtime.sh


REPO 4 : gitlab.com/yohan/kubequest-app/
=========================================
Identique a Archi B (meme pipeline CI/CD avec Trivy scan).
```

### Deploiement from scratch (cloud vide -> tout tourne)

```
Etape 1 : terraform apply                              (~3 min)
  -> Cree les 4 VMs avec AMI Talos Linux
  -> Output : IPs des noeuds

Etape 2 : generate inventory                            (~10 sec)
  $ ./scripts/generate-inventory.sh

Etape 3 : ansible-playbook site.yml                     (~7 min)
  -> Genere les machine configs Talos (avec patches Cilium, taints, etc.)
  -> Applique les configs via talosctl (API, pas SSH)
  -> Bootstrap le cluster Kubernetes
  -> Installe Cilium comme CNI
  -> Installe ArgoCD + configure le repo GitLab
  -> kubectl apply -f app-of-apps.yaml
  -> Installe le GitLab Agent

Etape 4 : ArgoCD prend le relais                        (~5 min, automatique)
  -> Deploie tous les composants via Helm charts officiels

TOTAL : ~15 min d'un cloud vide a une infra complete
```

### Demos supplementaires (specifiques Talos)

```
Demo 1 : "Pas de SSH = securise"
  $ ssh root@kube-1               -> Connection refused
  $ talosctl dashboard --nodes kube-1  -> Dashboard system temps reel
  -> "Aucun humain ne peut se connecter en shell. Zero surface d'attaque."

Demo 2 : "Hubble - voir le trafic en temps reel"
  $ open https://hubble.kubequest.example.com
  $ ./scripts/load-test.sh
  -> Voir : client -> Cilium Ingress -> app pod -> MySQL pod
  -> Bloquer une connexion non autorisee -> Hubble la montre en rouge

Demo 3 : "Velero - backup/restore complet"
  $ velero backup create pre-demo --wait
  $ kubectl delete namespace kubequest
  $ velero restore create --from-backup pre-demo
  -> Tout revient (pods, services, PVs, secrets)

Demo 4 : "Upgrade Talos sans downtime"
  $ talosctl upgrade --nodes kube-2 --image ghcr.io/siderolabs/installer:v1.x
  -> Drain automatique, reboot, rejoint le cluster
```

### Points forts
- Tout ce que l'Archi B a + securite maximale
- Hubble UI : visualisation trafic reseau (tres impressionnant)
- Kyverno : policies en YAML pur (pas de Rego)
- Velero : backup/restore cluster complet
- Talos : demos uniques (pas de SSH, upgrade live)

### Points faibles
- Courbe d'apprentissage Talos + Cilium
- Debug sans shell (talosctl logs, talosctl dmesg)
- AMI Talos a recuperer
- ~2 semaines de plus que l'Archi B

---

## Comparaison synthetique finale

| Critere | Archi B (k3s + ArgoCD) | Archi D (Talos + Cilium) |
|---|---|---|
| **Repos** | 4 (terraform, ansible, gitops, app) | 4 (terraform, ansible/talos, gitops, app) |
| **Complexite setup** | Moyenne | Elevee |
| **Securite** | Bonne (hardening Ansible) | Excellente (secure by design) |
| **Helm charts officiels** | Oui (10+ charts) | Oui (10+ charts) |
| **Scan images (Trivy)** | Oui (CI GitLab) | Oui (CI GitLab) |
| **Ansible** | SSH -> install k3s | talosctl via API |
| **Replicas par defaut** | 1 (pas de HPA) | 1 (pas de HPA) |
| **From scratch** | ~13 min | ~15 min |
| **UI visualisation** | ArgoCD + Grafana | ArgoCD + Grafana + Hubble + Headlamp |
| **Networking** | Flannel + NP L3/L4 | Cilium eBPF + policies L7 + Hubble |
| **Debug** | SSH + kubectl | talosctl + kubectl |
| **Backup** | CronJob mysqldump | Velero (cluster complet) |
| **Bonus sujet couverts** | 100% (9/9) | 100% (9/9) |
| **Effet "wow" soutenance** | Fort | Tres fort |
| **Risque technique** | Faible | Moyen |
| **Temps d'implementation** | ~3-4 semaines | ~5-6 semaines |

---

## Recommandation finale

### Option pragmatique : Architecture B
Maximise les chances de reussite. Stack eprouvee, documentation abondante.

### Option ambitieuse : Architecture D
Impressionne le jury. Peu d'etudiants iront sur Talos + Cilium + Hubble.

### Approche hybride recommandee
1. Commence par l'Archi B (base fonctionnelle rapidement)
2. Migre vers l'Archi D quand tout marche
3. Si la migration prend trop de temps, l'Archi B est deja un projet solide

---

## Detail technique commun aux 2 architectures

### Terraform (AWS)

```hcl
aws_vpc                    # Reseau isole
aws_subnet                 # Subnet prive + public
aws_internet_gateway       # Acces internet
aws_security_group         # Regles firewall entre VMs
  - kube-sg: 6443 (API), 10250 (kubelet), 2379-2380 (etcd),
             8472 (VXLAN/Cilium), 50000 (talosctl)
  - ingress-sg: 80, 443
  - monitoring-sg: 9090, 3000, 3100
aws_instance x4            # Ubuntu AMI (B) ou Talos AMI (D)
aws_ebs_volume             # MySQL + backups
aws_key_pair               # SSH (B) / inutile (D)
aws_s3_bucket              # tfstate + Velero (D)
```

### Labels Kubernetes (best practices)

```yaml
metadata:
  labels:
    app.kubernetes.io/name: kubequest
    app.kubernetes.io/instance: kubequest-prod
    app.kubernetes.io/version: "1.0.0"
    app.kubernetes.io/component: backend
    app.kubernetes.io/part-of: kubequest
    app.kubernetes.io/managed-by: helm
```

### Resource Limits

```yaml
resources:
  requests:
    cpu: 100m
    memory: 128Mi
  limits:
    cpu: 500m
    memory: 512Mi
```

### Affinity Rules (quand replicas > 1)

```yaml
affinity:
  podAntiAffinity:
    preferredDuringSchedulingIgnoredDuringExecution:
      - weight: 100
        podAffinityTerm:
          labelSelector:
            matchExpressions:
              - key: app.kubernetes.io/name
                operator: In
                values:
                  - kubequest
          topologyKey: kubernetes.io/hostname
```

### Dex + OAuth2-Proxy (authentification)

```
Utilisateur --> oauth2-proxy --> Dex --> GitLab OAuth
                    |                        |
                    v                        v
              Si authentifie           Verification identite
                    |                        |
                    v                        v
              Acces autorise          Token JWT retourne
              a Grafana/ArgoCD/       a oauth2-proxy
              Dashboard/Hubble
```
