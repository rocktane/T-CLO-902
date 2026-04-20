# GitLab - 3 repos + CI/CD + Container Registry + K8s Agent (Bonus 9)

## Metaphore

**GitLab** = l'usine complete : le coffre-fort (repos), le tapis roulant (CI/CD), l'entrepot (Container Registry), le robot livreur (Agent K8s). Un seul compte SaaS (gitlab.com, gratuit), tu branches tout.

---

## Role dans l'architecture

- **Repos** : 3 repos Git (terraform, gitops, app)
- **CI/CD** : builds, tests, scans, deploiements
- **Container Registry** : stocke les images Docker de l'app Laravel (bonus 9)
- **GitLab Agent for K8s** : tunnel securise GitLab <-> cluster (sans exposer l'API K8s)

---

## Les 3 repos

### Repo 1 : `kubequest-terraform`

Provisionne OCI + configure Talos + bootstrap K8s + installe ArgoCD. **Remplace l'ancien repo ansible.**

```
kubequest-terraform/
├── main.tf
├── providers.tf
├── variables.tf
├── outputs.tf
├── modules/
│   ├── network/
│   ├── compute/
│   └── talos/
│       ├── secrets.tf
│       ├── config.tf
│       ├── apply.tf
│       ├── bootstrap.tf
│       ├── cilium.tf
│       ├── argocd.tf
│       ├── values/
│       │   ├── cilium.yaml
│       │   └── argocd.yaml
│       └── manifests/
│           └── app-of-apps.yaml
├── .gitlab-ci.yml
└── README.md
```

Voir [../infra/oci-terraform.md](../infra/oci-terraform.md) et [../infra/talos.md](../infra/talos.md).

### Repo 2 : `kubequest-gitops`

Source de verite pour ArgoCD.

```
kubequest-gitops/
├── argocd/
│   ├── app-of-apps.yaml
│   ├── applications/          # 1 fichier = 1 Application ArgoCD
│   │   ├── cilium.yaml
│   │   ├── cert-manager.yaml
│   │   ├── cert-manager-issuer.yaml
│   │   ├── kyverno.yaml
│   │   ├── kyverno-policies.yaml
│   │   ├── dex.yaml
│   │   ├── oauth2-proxy.yaml
│   │   ├── sops-secrets-operator.yaml
│   │   ├── kube-prometheus-stack.yaml
│   │   ├── loki-stack.yaml
│   │   ├── headlamp.yaml
│   │   ├── velero.yaml
│   │   ├── rbac.yaml
│   │   └── kubequest-app.yaml
│   └── projects/
│       ├── platform.yaml
│       └── applications.yaml
│
├── platform/                    # Values + ressources custom
│   ├── cilium/values.yaml
│   ├── cert-manager/
│   │   ├── values.yaml
│   │   └── resources/
│   │       ├── cluster-issuer-staging.yaml
│   │       └── cluster-issuer-prod.yaml
│   ├── kyverno/
│   │   ├── values.yaml
│   │   └── policies/
│   │       ├── require-labels.yaml
│   │       ├── require-limits.yaml
│   │       ├── deny-privileged.yaml
│   │       └── require-probes.yaml
│   ├── dex/values.yaml
│   ├── oauth2-proxy/values.yaml
│   ├── sops-secrets-operator/values.yaml
│   ├── kube-prometheus-stack/
│   │   ├── values.yaml
│   │   └── dashboards/
│   │       ├── kubequest-app.json
│   │       └── cluster-overview.json
│   ├── loki-stack/values.yaml
│   ├── headlamp/values.yaml
│   ├── velero/
│   │   ├── values.yaml
│   │   └── schedules/daily-backup.yaml
│   └── rbac/
│       ├── cluster-role-admin.yaml
│       ├── cluster-role-developer.yaml
│       ├── cluster-role-viewer.yaml
│       └── cluster-role-bindings.yaml
│
├── apps/
│   └── kubequest/               # Chart umbrella (app Laravel + MySQL)
│       ├── Chart.yaml           # dependencies: [bitnami/mysql]
│       ├── values.yaml          # replicas: 1, HPA: off
│       ├── values-prod.yaml
│       ├── secrets.sops.yaml    # Chiffre avec age
│       └── charts/
│           └── laravel-app/
│               ├── Chart.yaml
│               ├── values.yaml
│               └── templates/
│                   ├── _helpers.tpl
│                   ├── deployment.yaml
│                   ├── service.yaml
│                   ├── ingress.yaml
│                   ├── configmap.yaml
│                   ├── hpa.yaml
│                   ├── pdb.yaml
│                   ├── networkpolicy.yaml
│                   ├── service-account.yaml
│                   ├── backup-cronjob.yaml
│                   └── backup-pvc.yaml
│
├── scripts/
│   ├── seal-secret.sh
│   ├── load-test.sh
│   ├── enable-scaling.sh
│   ├── chaos-monkey.sh
│   ├── demo-kyverno-reject.sh
│   ├── demo-hubble-traffic.sh
│   ├── demo-velero-restore.sh
│   └── demo-zero-downtime.sh
│
└── .gitlab-ci.yml               # Lint Helm + scan Trivy + validate Kyverno
```

### Repo 3 : `kubequest-app`

Code source Laravel + Dockerfile.

```
kubequest-app/
├── app/                         # Code Laravel (Controllers, Models, etc.)
├── config/
├── database/
├── routes/
├── docker/
│   ├── Dockerfile               # Multi-stage, image ARM64 legere
│   ├── Dockerfile.broken        # Image buggy pour demo rollback
│   └── .dockerignore
├── tests/
├── composer.json
└── .gitlab-ci.yml
```

---

## Pipeline CI/CD de l'app Laravel (.gitlab-ci.yml du repo app)

```yaml
stages:
  - build
  - test
  - scan
  - publish
  - deploy

variables:
  IMAGE: $CI_REGISTRY_IMAGE/laravel-app

# --- BUILD (ARM64 car OCI Ampere) ---
build:
  stage: build
  image: docker:24
  services:
    - docker:24-dind
  script:
    - docker buildx create --use
    - docker buildx build
        --platform linux/arm64
        --tag $IMAGE:$CI_COMMIT_SHA
        --file docker/Dockerfile
        --output type=docker,dest=image.tar
        .
  artifacts:
    paths: [image.tar]
    expire_in: 1 hour

# --- TESTS ---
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

# --- SCAN SECURITE (Bonus 4) ---
scan:trivy-image:
  stage: scan
  image:
    name: aquasec/trivy:latest
    entrypoint: [""]
  script:
    - trivy image --input image.tar
        --exit-code 1
        --severity CRITICAL,HIGH
        --format table
        --output trivy-report.txt
    - trivy image --input image.tar
        --format json
        --output trivy-report.json
  artifacts:
    paths: [trivy-report.txt, trivy-report.json]
    reports:
      container_scanning: trivy-report.json
    when: always
  needs: [build]

scan:trivy-dockerfile:
  stage: scan
  image:
    name: aquasec/trivy:latest
    entrypoint: [""]
  script:
    - trivy config docker/ --exit-code 1 --severity CRITICAL,HIGH

# --- PUBLISH (Bonus 9 : private registry) ---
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
  needs: [build, test:unit, scan:trivy-image]
  only: [main]

# --- DEPLOY (update GitOps repo) ---
deploy:
  stage: deploy
  image: alpine/git
  before_script:
    - apk add --no-cache yq
  script:
    - git clone https://oauth2:$GITOPS_TOKEN@gitlab.com/yohan/kubequest-gitops.git
    - cd kubequest-gitops
    - yq -i ".image.tag = \"$CI_COMMIT_SHA\"" apps/kubequest/values-prod.yaml
    - git config user.email "ci@gitlab.com"
    - git config user.name "GitLab CI"
    - git add .
    - git commit -m "deploy: update app image to $CI_COMMIT_SHA [skip ci]"
    - git push
  needs: [publish]
  only: [main]
```

Le flux complet : commit app -> build ARM64 -> test -> scan Trivy -> push Registry -> update gitops -> ArgoCD sync -> prod.

---

## GitLab Agent for K8s (tunnel securise)

Pour que GitLab CI puisse interagir avec le cluster sans exposer l'API K8s publiquement, on utilise l'**Agent K8s**.

### Installation (via ArgoCD ou Terraform)

```yaml
# Application ArgoCD
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: gitlab-agent
  namespace: argocd
spec:
  source:
    repoURL: https://charts.gitlab.io
    chart: gitlab-agent
    targetRevision: 2.2.0
    helm:
      values: |
        config:
          token: <vu depuis SOPS ou Sealed Secret>
          kasAddress: wss://kas.gitlab.com
  destination:
    server: https://kubernetes.default.svc
    namespace: gitlab-agent
```

### Declaration dans GitLab

```yaml
# Dans le repo gitops : .gitlab/agents/kubequest/config.yaml
ci_access:
  projects:
    - id: yohan/kubequest-app
    - id: yohan/kubequest-terraform

user_access:
  access_as: agent
  groups:
    - yohan
```

Une fois l'agent connecte, depuis n'importe quel pipeline GitLab :

```yaml
# Dans un job .gitlab-ci.yml
kube-context:
  image: bitnami/kubectl:latest
  before_script:
    - kubectl config use-context yohan/kubequest-gitops:kubequest
  script:
    - kubectl get pods -A
```

---

## Container Registry (Bonus 9 - private registry)

Active automatiquement sur tout projet GitLab. URL :
```
registry.gitlab.com/yohan/kubequest-app/laravel-app:<tag>
```

### ImagePullSecret dans K8s

```yaml
# Cree via un Secret managed par SOPS (voir ../security/sops-age.md)
apiVersion: v1
kind: Secret
metadata:
  name: gitlab-registry
  namespace: kubequest
type: kubernetes.io/dockerconfigjson
data:
  .dockerconfigjson: <base64 encoded gitlab deploy token>
```

```yaml
# Dans deployment.yaml de l'app
spec:
  template:
    spec:
      imagePullSecrets:
        - name: gitlab-registry
      containers:
        - name: laravel
          image: registry.gitlab.com/yohan/kubequest-app/laravel-app:abc123
```

---

## Questions de verification

> 1. Pourquoi 3 repos plutot qu'un monorepo ?
> 2. Que se passe-t-il si le pipeline du repo `app` push l'image mais que le job "deploy" echoue ?
> 3. Pourquoi c'est **plus sur** d'utiliser le GitLab Agent qu'un kubeconfig direct dans GitLab CI ?

(Reponses : 1. Separation des concerns : l'infra change rarement, le code app souvent, le gitops est le chef d'orchestre. Permissions RBAC differentes pour chaque repo. 2. L'image est dans le registry mais pas deployee. Pas grave, on peut retrigger le job deploy ou modifier le gitops a la main. 3. L'Agent initie une connexion **sortante** depuis le cluster, donc pas besoin d'exposer l'API K8s. Et le token est revocable par cluster, pas par utilisateur.)
