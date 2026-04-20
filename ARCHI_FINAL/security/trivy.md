# Trivy - Scan de securite (Bonus 4)

## Metaphore

**Trivy** = un **scanner a rayons X** pour tes images Docker et tes manifests Kubernetes. Il regarde a l'interieur et liste :
- Les **CVE** (vulnerabilites connues) dans les librairies Python / Node / PHP / OS
- Les **secrets** oublies dans le code (tokens AWS, cles privees)
- Les **erreurs de config** dans les Dockerfiles (utilisateur root, ports exposes inutilement)
- Les **manifests K8s non conformes** (pas de resource limits, securityContext manquant)

Si une vulnerabilite CRITICAL est detectee, **le pipeline GitLab echoue** et l'image n'est pas publiee. Zero image verolee en prod.

---

## Role dans l'architecture

Trivy est utilise **deux fois** dans les pipelines GitLab :

1. **Pipeline du repo `kubequest-app`** : scan de l'image Docker avant publication
2. **Pipeline du repo `kubequest-gitops`** : scan des manifests K8s rendered par Helm

Pas d'installation cluster-side. Juste un image docker dans la CI.

---

## Scan de l'image Docker (dans le pipeline `kubequest-app`)

Repris de [../gitops/gitlab.md](../gitops/gitlab.md) :

```yaml
scan:trivy-image:
  stage: scan
  image:
    name: aquasec/trivy:latest
    entrypoint: [""]
  script:
    # Scan complet de l'image
    - trivy image --input image.tar
        --exit-code 1                    # Fail le job si des CVE sont trouvees
        --severity CRITICAL,HIGH         # Ne bloque que sur critique/high
        --ignore-unfixed                 # Ignore les CVE sans fix dispo
        --format table
        --output trivy-report.txt

    # Rapport JSON pour GitLab UI
    - trivy image --input image.tar
        --format json
        --output trivy-report.json

    # Scan des secrets oublies dans l'image
    - trivy image --input image.tar
        --scanners secret
        --exit-code 1

  artifacts:
    paths:
      - trivy-report.txt
      - trivy-report.json
    reports:
      container_scanning: trivy-report.json      # GitLab affiche les CVE dans l'UI MR
    when: always
  needs: [build]
```

---

## Scan du Dockerfile

```yaml
scan:trivy-dockerfile:
  stage: scan
  image:
    name: aquasec/trivy:latest
    entrypoint: [""]
  script:
    - trivy config docker/
        --exit-code 1
        --severity CRITICAL,HIGH
        --format table
```

Exemple de choses que Trivy detecte dans un Dockerfile :
- `USER root` (devrait etre un user non-root)
- `COPY . .` qui copie potentiellement des secrets
- Pas de `HEALTHCHECK`
- Base image deprecated

---

## Scan des manifests K8s rendered (pipeline gitops)

```yaml
# kubequest-gitops/.gitlab-ci.yml
stages: [lint, scan]

helm-lint:
  stage: lint
  image: alpine/helm:latest
  script:
    - helm lint apps/kubequest/
    - helm lint apps/kubequest/charts/laravel-app/

scan:trivy-manifests:
  stage: scan
  image:
    name: aquasec/trivy:latest
    entrypoint: [""]
  script:
    # Render le chart en YAML pur
    - apk add --no-cache curl
    - curl -fsSL https://get.helm.sh/helm-v3.14.0-linux-amd64.tar.gz | tar xz
    - ./linux-amd64/helm template apps/kubequest/ > /tmp/rendered.yaml

    # Trivy scanne les manifests
    - trivy config /tmp/rendered.yaml
        --exit-code 1
        --severity CRITICAL,HIGH
        --format table

  artifacts:
    when: always
    reports:
      container_scanning: trivy-manifests-report.json
```

Exemple de violations detectees :
- AVD-KSV-0001 : `securityContext.runAsNonRoot` manquant
- AVD-KSV-0011 : pas de `resources.limits`
- AVD-KSV-0014 : `readinessProbe` manquante
- AVD-KSV-0104 : image avec tag `:latest`

---

## Configuration fine

Pour ignorer certaines CVE connues et acceptees :

```yaml
# .trivyignore a la racine du repo
CVE-2023-12345    # Accepte car pas exploitable dans notre contexte
CVE-2024-01234    # En attente du patch upstream
```

Pour definir le seuil de severite differemment selon l'env :

```bash
# Dev : warn mais ne bloque pas
trivy image --severity HIGH,CRITICAL --exit-code 0 ...

# Prod : bloque sur HIGH et CRITICAL
trivy image --severity HIGH,CRITICAL --exit-code 1 ...
```

---

## Dashboard GitLab

Les rapports JSON Trivy sont parses automatiquement par GitLab. Sur chaque Merge Request :

```
Security & Compliance > Container Scanning
  [CVE-2023-12345] CRITICAL - Werkzeug < 2.3.8 - Fixed: Yes -> Upgrade to 2.3.9
  [CVE-2024-01234] HIGH     - openssl 3.0.8   - Fixed: Yes -> Upgrade to 3.0.12
```

---

## Integration avec l'image Docker Laravel

Extrait du Dockerfile (multi-stage, image legere = moins de CVE potentielles) :

```dockerfile
# docker/Dockerfile
# Stage 1 : builder (dependencies composer + assets npm)
FROM composer:2.7 AS deps
WORKDIR /app
COPY composer.json composer.lock ./
RUN composer install --no-dev --prefer-dist --no-scripts --no-autoloader

FROM node:20-alpine AS assets
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci
COPY resources/ ./resources/
COPY vite.config.js ./
RUN npm run build

# Stage 2 : runtime (PHP + Apache MINIMAL)
FROM php:8.2-apache-bookworm AS runtime

# Install PHP extensions strictement necessaires
RUN apt-get update && apt-get install -y --no-install-recommends \
      libzip-dev libpng-dev libonig-dev \
  && docker-php-ext-install pdo_mysql mbstring zip gd \
  && apt-get clean \
  && rm -rf /var/lib/apt/lists/*

# User non-root
RUN groupadd -r app && useradd -r -g app -u 1000 app
WORKDIR /var/www/html
COPY --from=deps    --chown=app:app /app/vendor ./vendor
COPY --from=assets  --chown=app:app /app/public/build ./public/build
COPY --chown=app:app . .
RUN php artisan key:generate --force \
  && chown -R app:app storage bootstrap/cache

USER app                               # <-- non-root
EXPOSE 80
HEALTHCHECK --interval=30s --timeout=3s CMD curl -f http://localhost/health || exit 1

CMD ["apache2-foreground"]
```

Resultat : image `~350 Mo` au lieu de `~900 Mo`, et beaucoup moins de CVE (pas de build tools, pas de node_modules dans l'image finale).

---

## Demo en soutenance

```bash
# Montrer le rapport Trivy d'une image saine
trivy image registry.gitlab.com/yohan/kubequest-app/laravel-app:v1.0.0

# Tenter de publier une image volontairement vulnerable
# -> Le pipeline echoue avec un rapport detaille
git push origin feature/vulnerable-image
# -> GitLab UI : "Pipeline failed: scan:trivy-image"
# -> Ouvrir le rapport : liste des CVE avec severities
```

---

## Question de verification

> 1. Quelle est la difference entre `trivy image` et `trivy config` ?
> 2. Pourquoi on utilise `--ignore-unfixed` en prod ?
> 3. Comment gerer une CVE critique qui n'a pas encore de patch upstream ?

(Reponses : 1. `image` scanne une image Docker (CVE des packages installes). `config` scanne les fichiers de config (Dockerfile, manifests K8s, Terraform) pour les erreurs de configuration. 2. Parce qu'on ne peut rien faire pour une CVE sans fix : bloquer le pipeline serait inutile et empecherait de shipper. 3. L'ignorer temporairement dans `.trivyignore` AVEC UN COMMENTAIRE expliquant pourquoi et quand re-verifier.)
