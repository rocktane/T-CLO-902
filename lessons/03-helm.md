# Leçon 3 : Helm

## C'est quoi Helm ?

Tu te souviens de la leçon Kubernetes ? Pour déployer l'app Laravel, il faut écrire :
- Un Deployment (pour l'app)
- Un Service (pour le réseau)
- Un Ingress (pour l'accès externe)
- Un ConfigMap (pour la config)
- Un Secret (pour les mots de passe)
- Un StatefulSet (pour MySQL)
- Un PVC (pour le stockage MySQL)
- ... et encore d'autres

Ça fait beaucoup de fichiers YAML à gérer, maintenir, et ne pas se tromper dedans.

**Helm, c'est un kit IKEA.** Au lieu de fabriquer chaque meuble à la main, tu as un package prêt à installer avec une notice et des options de personnalisation.

En termes techniques : Helm est un **gestionnaire de packages pour Kubernetes**. Un package s'appelle un **Chart**.

---

## Les concepts clés

### 1. Le Chart

Un Chart, c'est un **dossier structuré** qui contient tous les fichiers YAML nécessaires pour déployer une application.

**Analogie** : c'est comme un modèle de document Word. Tu as la structure de base, et tu remplis les champs avec tes informations.

```
kubequest-chart/
├── Chart.yaml          # La carte d'identité du chart (nom, version)
├── values.yaml         # Les valeurs par défaut (personnalisables)
├── templates/          # Les fichiers YAML Kubernetes avec des {{ variables }}
│   ├── deployment.yaml
│   ├── service.yaml
│   ├── ingress.yaml
│   ├── configmap.yaml
│   ├── secret.yaml
│   └── _helpers.tpl    # Des fonctions utilitaires
└── charts/             # Les dépendances (d'autres charts, ex: MySQL)
```

### 2. Chart.yaml — La carte d'identité

```yaml
# Chart.yaml
apiVersion: v2
name: kubequest
description: Application Laravel pour le projet KubeQuest
type: application
version: 0.1.0          # Version du chart (le packaging)
appVersion: "1.0.0"     # Version de l'application (Laravel)
```

- `version` : la version du chart (le packaging). Tu l'incrémentes quand tu modifies les templates.
- `appVersion` : la version de ton application. Tu l'incrémentes quand tu mets à jour le code Laravel.

**Analogie** : `version` c'est le numéro de version de la boîte IKEA (le packaging a changé). `appVersion` c'est le numéro de version du meuble à l'intérieur.

### 3. values.yaml — Les options de personnalisation

C'est le fichier le plus important. Il contient **toutes les valeurs par défaut** que les templates vont utiliser.

```yaml
# values.yaml
replicaCount: 2

image:
  repository: kubequest/laravel-app
  tag: "1.0.0"
  pullPolicy: IfNotPresent

service:
  type: ClusterIP
  port: 80

ingress:
  enabled: true
  host: kubequest.example.com

app:
  env: production
  debug: false
  key: ""                # À remplir au déploiement !

database:
  host: kubequest-mysql  # Nom du service MySQL
  port: 3306
  name: app_database
  user: app_user
  password: ""           # À remplir au déploiement !

resources:
  requests:
    cpu: 250m
    memory: 128Mi
  limits:
    cpu: 500m
    memory: 256Mi

mysql:
  enabled: true
  auth:
    rootPassword: ""
    database: app_database
    username: app_user
    password: ""
  primary:
    persistence:
      size: 10Gi
```

### 4. Les Templates — Le cœur de Helm

Les templates sont des fichiers YAML Kubernetes avec des **placeholders** `{{ }}` qui seront remplacés par les valeurs de `values.yaml`.

```yaml
# templates/deployment.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ .Release.Name }}-app
  labels:
    app: {{ .Release.Name }}
spec:
  replicas: {{ .Values.replicaCount }}
  selector:
    matchLabels:
      app: {{ .Release.Name }}
  template:
    metadata:
      labels:
        app: {{ .Release.Name }}
    spec:
      containers:
        - name: laravel
          image: "{{ .Values.image.repository }}:{{ .Values.image.tag }}"
          ports:
            - containerPort: 80
          env:
            - name: APP_ENV
              value: {{ .Values.app.env | quote }}
            - name: APP_DEBUG
              value: {{ .Values.app.debug | quote }}
            - name: APP_KEY
              valueFrom:
                secretKeyRef:
                  name: {{ .Release.Name }}-secrets
                  key: APP_KEY
            - name: DB_HOST
              value: {{ .Values.database.host | quote }}
            - name: DB_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: {{ .Release.Name }}-secrets
                  key: DB_PASSWORD
          resources:
            requests:
              cpu: {{ .Values.resources.requests.cpu }}
              memory: {{ .Values.resources.requests.memory }}
            limits:
              cpu: {{ .Values.resources.limits.cpu }}
              memory: {{ .Values.resources.limits.memory }}
```

**Décortiquons la syntaxe :**
- `{{ .Release.Name }}` → le nom que tu donnes quand tu installes le chart (ex: "kubequest")
- `{{ .Values.replicaCount }}` → lit la valeur dans `values.yaml` → `2`
- `{{ .Values.image.repository }}` → `kubequest/laravel-app`
- `| quote` → met des guillemets autour de la valeur (sécurité YAML)

**Analogie** : c'est comme un courrier type avec des `[NOM]`, `[ADRESSE]`, `[DATE]`. Helm remplace les champs par les vraies valeurs au moment de l'installation.

```yaml
# templates/service.yaml
apiVersion: v1
kind: Service
metadata:
  name: {{ .Release.Name }}-svc
spec:
  type: {{ .Values.service.type }}
  selector:
    app: {{ .Release.Name }}
  ports:
    - port: {{ .Values.service.port }}
      targetPort: 80
```

```yaml
# templates/configmap.yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ .Release.Name }}-config
data:
  APP_ENV: {{ .Values.app.env | quote }}
  APP_DEBUG: {{ .Values.app.debug | quote }}
  DB_HOST: {{ .Values.database.host | quote }}
  DB_PORT: {{ .Values.database.port | quote }}
  DB_DATABASE: {{ .Values.database.name | quote }}
```

```yaml
# templates/secret.yaml
apiVersion: v1
kind: Secret
metadata:
  name: {{ .Release.Name }}-secrets
type: Opaque
data:
  DB_PASSWORD: {{ .Values.database.password | b64enc }}
  APP_KEY: {{ .Values.app.key | b64enc }}
```

### 5. Values par environnement

Au lieu de Kustomize, Helm gère les environnements avec des **fichiers values différents**.

```yaml
# values-dev.yaml — Surcharges pour le dev
replicaCount: 1
app:
  env: development
  debug: true
resources:
  requests:
    cpu: 100m
    memory: 64Mi
  limits:
    cpu: 250m
    memory: 128Mi
```

```yaml
# values-prod.yaml — Surcharges pour la prod
replicaCount: 3
app:
  env: production
  debug: false
ingress:
  host: kubequest.mondomaine.com
resources:
  requests:
    cpu: 500m
    memory: 256Mi
  limits:
    cpu: "1"
    memory: 512Mi
```

Tu déploies avec le bon fichier :
```bash
# En dev
helm install kubequest ./kubequest-chart -f values-dev.yaml

# En prod
helm install kubequest ./kubequest-chart -f values-prod.yaml
```

**Analogie Netflix** : le même compte (chart), mais chaque profil (values file) a ses préférences. Le profil "dev" a le debug, le profil "prod" a 3 replicas.

---

## Les commandes Helm essentielles

```bash
# Installer un chart (= déployer l'application)
helm install kubequest ./kubequest-chart
# "kubequest" = le nom de la release (instance installée)
# "./kubequest-chart" = le chemin vers le dossier du chart

# Installer avec des values custom
helm install kubequest ./kubequest-chart -f values-prod.yaml

# Installer avec une valeur en ligne de commande
helm install kubequest ./kubequest-chart --set database.password=monmotdepasse

# Voir ce que Helm va générer SANS installer (dry-run)
helm template kubequest ./kubequest-chart -f values-prod.yaml
# Super utile pour débugger ! Tu vois les YAML générés.

# Mettre à jour une release existante
helm upgrade kubequest ./kubequest-chart -f values-prod.yaml

# Voir les releases installées
helm list

# Voir l'historique d'une release
helm history kubequest

# Revenir à une version précédente (rollback)
helm rollback kubequest 1
# Le "1" = numéro de révision (visible dans helm history)

# Désinstaller
helm uninstall kubequest

# Vérifier la syntaxe du chart
helm lint ./kubequest-chart
```

---

## Les dépendances (sous-charts)

Helm peut inclure d'autres charts comme dépendances. Par exemple, au lieu de créer toi-même les manifestes MySQL, tu peux utiliser le chart officiel MySQL de Bitnami.

```yaml
# Chart.yaml — Ajouter MySQL comme dépendance
apiVersion: v2
name: kubequest
version: 0.1.0
appVersion: "1.0.0"

dependencies:
  - name: mysql
    version: "9.14.0"
    repository: "https://charts.bitnami.com/bitnami"
    condition: mysql.enabled      # Ne l'installer que si mysql.enabled=true
```

```bash
# Télécharger les dépendances
helm dependency update ./kubequest-chart

# Ça crée un dossier charts/ avec le chart MySQL dedans
```

Les valeurs du sous-chart MySQL se configurent dans ton `values.yaml` sous la clé `mysql:` (le nom de la dépendance).

**Analogie** : c'est comme importer une bibliothèque dans du code. Au lieu de recoder MySQL from scratch, tu utilises un package maintenu par la communauté.

---

## Erreurs courantes de débutant

### 1. Oublier `| quote` sur les chaînes
```yaml
# ❌ MAUVAIS — si la valeur contient des caractères spéciaux, le YAML casse
value: {{ .Values.app.env }}

# ✅ BON
value: {{ .Values.app.env | quote }}
```

### 2. Confondre `helm install` et `helm upgrade`
- `helm install` → première installation (échoue si la release existe déjà)
- `helm upgrade` → mise à jour d'une release existante
- `helm upgrade --install` → installe si ça n'existe pas, met à jour sinon (le plus pratique)

### 3. Oublier `helm dependency update`
Si tu ajoutes une dépendance dans `Chart.yaml` mais que tu ne fais pas `helm dependency update`, le sous-chart ne sera pas téléchargé et l'installation échouera.

### 4. Mettre des secrets dans values.yaml et les commiter
```yaml
# ❌ Ne jamais commiter ça dans Git
database:
  password: "mon_vrai_mot_de_passe"
```
→ Passe les secrets en ligne de commande avec `--set` ou utilise un fichier `values-secrets.yaml` ajouté au `.gitignore`.

---

## Helm dans le contexte KubeQuest

Voici comment Helm s'intègre dans le projet :

```
1. Tu écris le chart Helm (templates + values)
         │
         ▼
2. Tu le push sur Git
         │
         ▼
3. ArgoCD surveille le repo Git
         │
         ▼
4. ArgoCD installe/met à jour le chart sur le cluster
         │
         ▼
5. Kubernetes crée les pods, services, etc.
```

---

## Questions de vérification

1. **Quelle est la différence entre `values.yaml` et `values-prod.yaml` ?**
2. **À quoi sert `{{ .Release.Name }}` dans les templates ?**
3. **Pourquoi utiliser un sous-chart Bitnami pour MySQL au lieu de tout écrire à la main ?**
4. **Tu veux changer le nombre de replicas de 2 à 5 en production. Que fais-tu ?**
5. **Tu as déployé une version buggée. Comment revenir en arrière rapidement ?**
