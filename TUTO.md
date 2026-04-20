# KubeQuest - Tutoriel pas-à-pas

> Ce guide t'accompagne de zéro jusqu'au déploiement complet de l'application sur un cluster Kubernetes hébergé sur AWS.
> Chaque étape explique **pourquoi** on fait les choses avant de montrer **comment**.

---

## Table des matières

1. [Vue d'ensemble du projet](#1-vue-densemble-du-projet)
2. [Prérequis et outils](#2-prérequis-et-outils)
3. [Comprendre Terraform](#3-comprendre-terraform)
4. [Comprendre LocalStack](#4-comprendre-localstack)
5. [Etape 1 — Tester l'infra en local avec LocalStack](#5-etape-1--tester-linfra-en-local-avec-localstack)
6. [Etape 2 — Basculer sur AWS réel](#6-etape-2--basculer-sur-aws-réel)
7. [Comprendre l'infrastructure réseau](#7-comprendre-linfrastructure-réseau)
8. [Comprendre les instances EC2](#8-comprendre-les-instances-ec2)
9. [Etape 3 — Installer Kubernetes (k3s)](#9-etape-3--installer-kubernetes-k3s)
10. [Etape 4 — Migrer l'application vers Kubernetes](#10-etape-4--migrer-lapplication-vers-kubernetes)
11. [Etape 5 — Helm Charts](#11-etape-5--helm-charts)
12. [Etape 6 — Monitoring](#12-etape-6--monitoring)
13. [Etape 7 — GitOps avec ArgoCD](#13-etape-7--gitops-avec-argocd)
14. [Etape 8 — Sécurité](#14-etape-8--sécurité)
15. [Résumé des commandes clés](#15-résumé-des-commandes-clés)
16. [Troubleshooting](#16-troubleshooting)

---

## 1. Vue d'ensemble du projet

### L'objectif

Tu as une application web (Laravel + MySQL) qui tourne avec Docker Compose. L'objectif est de la migrer vers un **cluster Kubernetes** hébergé sur **AWS**, avec tout ce qu'il faut en production : monitoring, GitOps, sécurité.

### L'architecture cible

```
                    Internet
                       │
                       ▼
                ┌──────────────┐
                │   ingress    │  ← Point d'entrée (load balancer / reverse proxy)
                │   (EC2)      │
                └──────┬───────┘
                       │
            ┌──────────┴──────────┐
            ▼                     ▼
    ┌──────────────┐     ┌──────────────┐
    │   kube-1     │     │   kube-2     │
    │ control-plane│     │   worker     │
    │  + worker    │     │              │
    └──────────────┘     └──────────────┘
                                          ┌──────────────┐
                                          │  monitoring  │
                                          │  Prometheus  │
                                          │  Grafana     │
                                          │  Loki        │
                                          └──────────────┘
```

**4 VMs EC2**, chacune avec un rôle précis :

| VM | Rôle | Métaphore |
|---|---|---|
| **kube-1** | Chef d'orchestre Kubernetes + cuisinier | Le chef de cuisine qui donne les ordres ET cuisine lui-même |
| **kube-2** | Cuisinier Kubernetes | Un cuisinier supplémentaire pour gérer la charge |
| **ingress** | Point d'entrée réseau | Le videur à l'entrée du restaurant qui dirige les clients |
| **monitoring** | Surveillance | Le tableau de bord de santé du restaurant |

---

## 2. Prérequis et outils

Vérifie que tout est installé :

```bash
terraform --version    # >= 1.0.0
aws --version          # AWS CLI v2
localstack --version   # LocalStack CLI
docker --version       # Docker (requis par LocalStack)
```

### Générer une clé SSH (si pas déjà fait)

Cette clé te permettra de te connecter aux VMs EC2 une fois créées :

```bash
ssh-keygen -t ed25519 -f ~/.ssh/kubequest -C "kubequest"
```

> Tu auras deux fichiers :
> - `~/.ssh/kubequest` → la clé **privée** (ne la partage JAMAIS)
> - `~/.ssh/kubequest.pub` → la clé **publique** (celle qu'on donne à AWS)

---

## 3. Comprendre Terraform

### La métaphore

Terraform, c'est le **plan d'architecte de ta maison**. Tu décris ce que tu veux ("je veux 4 chambres, 1 garage, 1 piscine"), et Terraform construit tout automatiquement. Si tu modifies le plan ("ajouter une véranda"), il sait exactement quoi ajouter sans tout démolir.

### Comment ça marche

Terraform fonctionne en 3 étapes :

```
   Tes fichiers .tf          terraform plan           terraform apply
   (le plan)          →      (la simulation)    →     (la construction)
   
   "Je veux 4 EC2,           "Voilà ce que je          "OK, je crée tout
    1 VPC, 1 subnet"          vais créer/modifier"      pour de vrai"
```

1. **Tu écris** des fichiers `.tf` qui décrivent l'infrastructure souhaitée
2. **`terraform plan`** te montre ce qui va être créé/modifié/supprimé (sans rien toucher)
3. **`terraform apply`** exécute le plan pour de vrai

### Les fichiers du projet

```
terraform/aws/
├── provider.tf      # "Chez quel fournisseur je construis ?" → AWS (ou LocalStack)
├── variables.tf     # "Quels paramètres sont configurables ?" → région, type d'instance...
├── network.tf       # "Quel est le réseau ?" → VPC, subnet, firewall
├── compute.tf       # "Quelles machines ?" → les 4 EC2
├── outputs.tf       # "Qu'est-ce que j'affiche à la fin ?" → les adresses IP
├── dev.tfvars       # Profil développement (LocalStack)
└── prod.tfvars      # Profil production (AWS réel)
```

### Le state (état)

Terraform garde un fichier `terraform.tfstate` qui mémorise l'état actuel de ton infrastructure. C'est grâce à ce fichier qu'il sait quoi modifier quand tu changes tes `.tf`.

> **Attention** : ne modifie JAMAIS ce fichier à la main, et ne le commite pas dans Git (il peut contenir des secrets). Il est déjà dans le `.gitignore`.

---

## 4. Comprendre LocalStack

### La métaphore

LocalStack, c'est un **simulateur de vol pour AWS**. Au lieu de piloter un vrai avion (et risquer de le crasher — ou de recevoir une facture surprise), tu t'entraînes dans un simulateur qui reproduit tous les instruments et réactions. Les commandes sont les mêmes, les résultats sont les mêmes, mais rien n'est réel.

### Pourquoi l'utiliser

| | LocalStack (dev) | AWS réel (prod) |
|---|---|---|
| **Coût** | Gratuit | Free tier limité, puis payant |
| **Vitesse** | Instantané (tout est local) | Quelques minutes par opération |
| **Risque** | Zéro — tu peux tout casser et recommencer | Erreur = facture ou infra cassée |
| **Réseau** | Pas de vraies IPs publiques | Vraies IPs, vraie connectivité |
| **Fidélité** | ~90% du comportement AWS | 100% (c'est le vrai AWS) |

### Comment ça marche

LocalStack lance un serveur local sur le port `4566` qui **imite les APIs AWS**. Quand Terraform envoie une requête "crée une instance EC2", LocalStack la reçoit et répond "OK, voici ton instance" — mais c'est simulé, rien ne tourne vraiment.

```
   Terraform                    LocalStack (:4566)
   "Crée une EC2"     →        "OK, id=i-abc123" (simulé)
   "Crée un VPC"      →        "OK, id=vpc-xyz" (simulé)
   
   Terraform                    AWS réel
   "Crée une EC2"     →        Vraie VM qui démarre (facturée)
   "Crée un VPC"      →        Vrai réseau dans le datacenter
```

### Ce qu'on peut et ne peut pas tester avec LocalStack

**On PEUT tester :**
- La syntaxe et la logique de tes fichiers Terraform
- Que les ressources se créent dans le bon ordre
- Que les dépendances entre ressources fonctionnent (ex : EC2 dans le bon subnet)
- Les modifications d'infrastructure (ajouter/supprimer des VMs)
- La destruction complète (`terraform destroy`)

**On NE PEUT PAS tester :**
- La connectivité réseau réelle (SSH vers les VMs)
- Les performances des instances
- Les vrais coûts
- L'installation de logiciels sur les VMs (k3s, etc.)

---

## 5. Etape 1 — Tester l'infra en local avec LocalStack

### 5.1 Démarrer LocalStack

```bash
localstack start -d
```

> Le `-d` lance en arrière-plan (mode détaché). Pour voir les logs : `localstack logs -f`

Vérifie que ça tourne :

```bash
localstack status services
```

Tu devrais voir `ec2 : available`, `s3 : available`, etc.

### 5.2 Initialiser Terraform

```bash
cd terraform/aws

# Télécharge les plugins nécessaires (le provider AWS)
terraform init
```

> `terraform init`, c'est comme faire `npm install` — ça télécharge les dépendances.
> Tu ne le fais qu'une fois (ou quand tu changes de provider).

### 5.3 Voir le plan (simulation)

```bash
terraform plan -var-file="dev.tfvars"
```

Le flag `-var-file="dev.tfvars"` dit à Terraform : "utilise le profil de dev" (qui active LocalStack).

Tu devrais voir quelque chose comme :

```
Plan: 8 to add, 0 to change, 0 to destroy.
```

Ces 8 ressources sont :
1. `aws_vpc` — le réseau privé
2. `aws_internet_gateway` — la porte vers Internet
3. `aws_route_table` — les règles de routage
4. `aws_subnet` — le sous-réseau
5. `aws_route_table_association` — lier le subnet à la route table
6. `aws_security_group` — le firewall
7. `aws_key_pair` — ta clé SSH
8. `aws_instance` x4 — les 4 VMs

### 5.4 Appliquer (créer l'infra)

```bash
terraform apply -var-file="dev.tfvars"
```

Terraform te montre le plan et demande confirmation. Tape `yes`.

> Avec LocalStack, c'est quasi instantané. Sur AWS réel, ça prend 2-3 minutes.

### 5.5 Vérifier les ressources créées

```bash
# Voir les outputs Terraform (IPs des VMs)
terraform output

# Vérifier via la CLI AWS pointée sur LocalStack
aws --endpoint-url=http://localhost:4566 ec2 describe-instances \
  --query "Reservations[].Instances[].{Name:Tags[?Key=='Name'].Value|[0],State:State.Name,IP:PublicIpAddress}" \
  --output table
```

### 5.6 Expérimenter sans risque

C'est le moment de **jouer** avec Terraform. Essaie :

```bash
# Modifier une variable et voir l'impact
terraform plan -var-file="dev.tfvars" -var="instance_type=t3.medium"

# Détruire une seule ressource
terraform destroy -var-file="dev.tfvars" -target="aws_instance.vms[\"monitoring\"]"

# Tout détruire et recréer
terraform destroy -var-file="dev.tfvars"
terraform apply -var-file="dev.tfvars"
```

> L'avantage de LocalStack : tu peux tout casser et recommencer en secondes. Profites-en pour bien comprendre le cycle de vie Terraform.

### 5.7 Arrêter LocalStack

```bash
localstack stop
```

---

## 6. Etape 2 — Basculer sur AWS réel

### 6.1 Ce qui change (et ce qui ne change pas)

**Ce qui NE change PAS :**
- Tes fichiers `.tf` (network.tf, compute.tf, etc.)
- La commande `terraform plan` / `terraform apply`
- La structure de l'infrastructure

**Ce qui change :**
- Le fichier de variables : `prod.tfvars` au lieu de `dev.tfvars`
- Terraform parle au **vrai** AWS au lieu de LocalStack
- Les ressources créées sont **réelles** (et potentiellement facturées)
- Tu obtiens de **vraies** adresses IP publiques

### 6.2 Configurer AWS CLI

```bash
aws configure
```

Renseigne :
- **AWS Access Key ID** : ta clé d'accès (depuis la console AWS → IAM → Security Credentials)
- **AWS Secret Access Key** : ta clé secrète
- **Default region** : `eu-west-1`
- **Default output format** : `json`

> Ces credentials sont stockés dans `~/.aws/credentials`. Terraform les lit automatiquement.

### 6.3 Réinitialiser l'état Terraform

**Important** : l'état LocalStack et l'état AWS réel sont **deux choses différentes**. Il faut repartir d'un état propre.

```bash
cd terraform/aws

# Supprime l'état LocalStack (les ressources LocalStack n'existent plus de toute façon)
rm -f terraform.tfstate terraform.tfstate.backup

# Réinitialise
terraform init
```

### 6.4 Planifier sur AWS réel

```bash
terraform plan -var-file="prod.tfvars"
```

Vérifie bien le plan. Cette fois, **tout sera créé pour de vrai**. Assure-toi que :
- La région est correcte (`eu-west-1`)
- Le type d'instance est `t2.micro` (free tier)
- Il y a bien 4 instances

### 6.5 Appliquer sur AWS réel

```bash
terraform apply -var-file="prod.tfvars"
```

Cette fois, ça prend 2-3 minutes. Terraform crée vraiment les ressources dans le cloud AWS.

### 6.6 Se connecter aux VMs

```bash
# Récupère les IPs
terraform output vm_public_ips

# Connexion SSH (remplace <IP> par l'IP de kube-1)
ssh -i ~/.ssh/kubequest ubuntu@<IP>
```

### 6.7 Vérifier les coûts

Surveille ta facturation AWS :
- Console AWS → **Billing Dashboard**
- Active les **alertes de facturation** pour ne pas avoir de surprise

> **Free tier** : 750 heures de t2.micro par mois. Avec 4 VMs, tu utilises ~2920 heures/mois, donc 3 VMs seront facturées (~$25/mois environ). Pense à `terraform destroy` quand tu ne travailles pas dessus.

### Résumé : le switch en une commande

```bash
# Dev (LocalStack)
localstack start -d
terraform apply -var-file="dev.tfvars"

# Prod (AWS réel)
terraform apply -var-file="prod.tfvars"

# Toujours détruire quand tu as fini de travailler (surtout en prod !)
terraform destroy -var-file="prod.tfvars"
```

---

## 7. Comprendre l'infrastructure réseau

### La métaphore

Imagine que tu construis un **complexe de bureaux** :

- **VPC** (Virtual Private Cloud) = le terrain clôturé. Tout ce qui est dedans est ton réseau privé.
- **Subnet** = un bâtiment dans le terrain. Tes VMs sont dans ce bâtiment.
- **Internet Gateway** = le portail d'entrée du terrain, connecté à la route publique.
- **Route Table** = les panneaux de signalisation ("pour aller sur Internet → passer par le portail").
- **Security Group** = le vigile à l'entrée de chaque bâtiment. Il a une liste de qui peut entrer (et par quelle porte).

### Ce que fait `network.tf`

```
Internet
   │
   ▼
Internet Gateway (kubequest-igw)
   │
   ▼
Route Table (0.0.0.0/0 → IGW)
   │
   ▼
Subnet (10.0.0.0/24) ← 254 adresses IP disponibles
   │
   ├── kube-1    (10.0.0.x)
   ├── kube-2    (10.0.0.y)
   ├── ingress   (10.0.0.z)
   └── monitoring(10.0.0.w)
```

### Les règles du Security Group (le vigile)

| Port | Protocole | Qui peut entrer | Pourquoi |
|------|-----------|-----------------|----------|
| 22   | TCP       | Tout le monde   | SSH (pour administrer les VMs) |
| 80   | TCP       | Tout le monde   | HTTP (l'application web) |
| 443  | TCP       | Tout le monde   | HTTPS (l'application sécurisée) |
| 6443 | TCP       | Tout le monde   | API Kubernetes (pour kubectl) |
| Tout | Tout      | 10.0.0.0/24     | Communication interne entre VMs |
| ICMP | ICMP      | Tout le monde   | Ping (pour diagnostiquer le réseau) |

> **Note sécurité** : en production, on restreindrait SSH et l'API Kubernetes à ton IP uniquement. Pour le projet, on garde ouvert pour simplifier.

---

## 8. Comprendre les instances EC2

### La métaphore

Une instance EC2, c'est un **ordinateur virtuel dans le cloud**. Tu choisis :
- La **taille** (t2.micro = un petit PC, t3.medium = un PC correct)
- Le **système d'exploitation** (Ubuntu 22.04)
- La **clé SSH** (pour pouvoir te connecter)
- Le **réseau** (dans quel subnet la placer)

### Ce que fait `compute.tf`

1. **Cherche l'image Ubuntu** la plus récente (AMI = Amazon Machine Image)
2. **Enregistre ta clé SSH** dans AWS
3. **Crée 4 instances** identiques, chacune avec un nom différent

### Le `for_each` — créer 4 VMs avec un seul bloc

Au lieu d'écrire 4 fois le même code, on utilise `for_each` :

```hcl
resource "aws_instance" "vms" {
  for_each = var.vm_config    # Boucle sur {kube-1, kube-2, ingress, monitoring}
  # ... même config pour chacune
  tags = {
    Name = each.value.display_name   # Seul le nom change
  }
}
```

C'est comme un **copier-coller intelligent**. Si demain tu veux ajouter une 5ème VM, tu ajoutes juste une entrée dans `vm_config`.

---

## 9. Etape 3 — Installer Kubernetes (k3s)

> Cette étape se fait **sur les vraies VMs AWS** (pas LocalStack — il simule les ressources AWS mais ne fait pas tourner de vrais serveurs).

### Pourquoi k3s ?

k3s c'est Kubernetes **version allégée**. Comme la différence entre un camion 38 tonnes (Kubernetes classique) et un utilitaire (k3s) : ils transportent tous les deux des marchandises, mais le second est plus facile à garer, consommer moins, et suffisant pour la plupart des livraisons.

- Installation en **1 commande** (vs. des dizaines pour kubeadm)
- Consomme **512 Mo de RAM** (vs. 2+ Go pour k8s standard)
- Parfait pour des t2.micro avec 1 Go de RAM

### 9.1 Installer le control-plane (kube-1)

```bash
ssh -i ~/.ssh/kubequest ubuntu@<IP_KUBE1>

# Installer k3s en mode serveur (control-plane + worker)
curl -sfL https://get.k3s.io | sh -

# Vérifier que ça tourne
sudo kubectl get nodes
```

Tu devrais voir :

```
NAME     STATUS   ROLES                  AGE   VERSION
kube-1   Ready    control-plane,master   30s   v1.28.x
```

### 9.2 Récupérer le token pour les workers

```bash
# Sur kube-1 : récupère le token d'authentification
sudo cat /var/lib/rancher/k3s/server/node-token
```

> Ce token, c'est le **badge d'entrée**. Les autres nœuds en ont besoin pour rejoindre le cluster.

### 9.3 Ajouter le worker (kube-2)

```bash
ssh -i ~/.ssh/kubequest ubuntu@<IP_KUBE2>

# Installer k3s en mode agent (worker uniquement)
curl -sfL https://get.k3s.io | K3S_URL=https://<IP_PRIVEE_KUBE1>:6443 K3S_TOKEN=<TOKEN> sh -
```

> On utilise l'**IP privée** de kube-1 (10.0.0.x) pour la communication interne — c'est plus rapide et sécurisé que de passer par Internet.

### 9.4 Vérifier le cluster

```bash
# Retour sur kube-1
sudo kubectl get nodes
```

```
NAME     STATUS   ROLES                  AGE   VERSION
kube-1   Ready    control-plane,master   5m    v1.28.x
kube-2   Ready    <none>                 30s   v1.28.x
```

### 9.5 Configurer kubectl en local (sur ton Mac)

Pour piloter le cluster depuis ton Mac sans SSH :

```bash
# Sur kube-1 : copie la config
sudo cat /etc/rancher/k3s/k3s.yaml

# Sur ton Mac : colle-la dans ~/.kube/config
# IMPORTANT : remplace 127.0.0.1 par l'IP publique de kube-1
mkdir -p ~/.kube
scp -i ~/.ssh/kubequest ubuntu@<IP_KUBE1>:/etc/rancher/k3s/k3s.yaml ~/.kube/config

# Edite le fichier pour remplacer l'adresse
sed -i '' "s/127.0.0.1/<IP_PUBLIQUE_KUBE1>/" ~/.kube/config

# Teste
kubectl get nodes
```

---

## 10. Etape 4 — Migrer l'application vers Kubernetes

### Ce qui change par rapport à Docker Compose

| Docker Compose | Kubernetes | Pourquoi |
|---|---|---|
| `services.app` | **Deployment** + **Service** | Le Deployment gère les replicas, le Service donne une adresse stable |
| `services.db` | **StatefulSet** + **Service** + **PVC** | StatefulSet car MySQL a besoin de stocker des données de façon persistante |
| `services.traefik` | **Ingress Controller** (déjà inclus dans k3s) | Traefik est intégré à k3s, plus besoin de le déployer manuellement |
| `environment:` | **ConfigMap** + **Secret** | On sépare les configs non sensibles (ConfigMap) des mots de passe (Secret) |
| `volumes: db_data` | **PersistentVolumeClaim** | Le disque dur externe qui survit aux redémarrages |

### 10.1 Créer le namespace

```bash
kubectl create namespace kubequest
```

> Un namespace, c'est un **étage dans un immeuble**. Ça isole tes ressources des autres applications du cluster.

### 10.2 Créer les Secrets

```bash
kubectl create secret generic mysql-secret \
  --namespace kubequest \
  --from-literal=MYSQL_ROOT_PASSWORD=app_root_password \
  --from-literal=MYSQL_PASSWORD=app_password
```

> Les Secrets, c'est le **coffre-fort** : les mots de passe sont encodés en base64 et l'accès est restreint par RBAC.

### 10.3 Créer le ConfigMap

```yaml
# configmap.yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: app-config
  namespace: kubequest
data:
  APP_DEBUG: "true"
  APP_ENV: "dev"
  DB_CONNECTION: "mysql"
  DB_HOST: "mysql"
  DB_PORT: "3306"
  DB_DATABASE: "app_database"
  DB_USERNAME: "app_user"
```

```bash
kubectl apply -f configmap.yaml
```

### 10.4 Déployer MySQL (StatefulSet)

```yaml
# mysql.yaml
apiVersion: v1
kind: Service
metadata:
  name: mysql
  namespace: kubequest
spec:
  ports:
    - port: 3306
  selector:
    app: mysql
  clusterIP: None    # Headless service pour le StatefulSet
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: mysql
  namespace: kubequest
spec:
  serviceName: mysql
  replicas: 1
  selector:
    matchLabels:
      app: mysql
  template:
    metadata:
      labels:
        app: mysql
    spec:
      containers:
        - name: mysql
          image: mysql:8.0
          ports:
            - containerPort: 3306
          env:
            - name: MYSQL_DATABASE
              value: "app_database"
            - name: MYSQL_USER
              value: "app_user"
            - name: MYSQL_ROOT_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: mysql-secret
                  key: MYSQL_ROOT_PASSWORD
            - name: MYSQL_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: mysql-secret
                  key: MYSQL_PASSWORD
          volumeMounts:
            - name: mysql-data
              mountPath: /var/lib/mysql
          resources:
            requests:
              memory: "256Mi"
              cpu: "250m"
            limits:
              memory: "512Mi"
              cpu: "500m"
  volumeClaimTemplates:
    - metadata:
        name: mysql-data
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 5Gi
```

### 10.5 Déployer l'application Laravel (Deployment)

```yaml
# app.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: laravel
  namespace: kubequest
spec:
  replicas: 2
  selector:
    matchLabels:
      app: laravel
  template:
    metadata:
      labels:
        app: laravel
    spec:
      containers:
        - name: laravel
          image: <TON_IMAGE_DOCKER>    # À remplacer par ton image
          ports:
            - containerPort: 80
          envFrom:
            - configMapRef:
                name: app-config
          env:
            - name: DB_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: mysql-secret
                  key: MYSQL_PASSWORD
            - name: APP_KEY
              value: "base64:DJYTvaRkEZ/YcQsX3TMpB0iCjgme2rhlIOus9A1hnj4="
          resources:
            requests:
              memory: "128Mi"
              cpu: "100m"
            limits:
              memory: "256Mi"
              cpu: "500m"
---
apiVersion: v1
kind: Service
metadata:
  name: laravel
  namespace: kubequest
spec:
  selector:
    app: laravel
  ports:
    - port: 80
      targetPort: 80
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: laravel
  namespace: kubequest
spec:
  rules:
    - http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: laravel
                port:
                  number: 80
```

### 10.6 Appliquer et vérifier

```bash
kubectl apply -f mysql.yaml
kubectl apply -f app.yaml

# Vérifier que tout tourne
kubectl get all -n kubequest

# Voir les logs en cas de problème
kubectl logs -n kubequest deployment/laravel
kubectl logs -n kubequest statefulset/mysql
```

---

## 11. Etape 5 — Helm Charts

### La métaphore

Helm, c'est un **kit IKEA**. Au lieu de fabriquer chaque meuble à la main (écrire chaque YAML manuellement), tu as un package prêt à monter avec des options de personnalisation (couleur, taille). Et tu peux avoir des **profils** : les meubles du salon en mode "sobre" (prod) ou "coloré" (dev).

### 11.1 Créer la structure du chart

```bash
mkdir -p helm/kubequest/templates
```

```
helm/kubequest/
├── Chart.yaml                # Identité du package (nom, version)
├── values.yaml               # Valeurs par défaut
├── values-dev.yaml           # Surcharges pour le dev
├── values-prod.yaml          # Surcharges pour la prod
└── templates/
    ├── configmap.yaml
    ├── secret.yaml
    ├── mysql-statefulset.yaml
    ├── mysql-service.yaml
    ├── app-deployment.yaml
    ├── app-service.yaml
    └── app-ingress.yaml
```

### 11.2 Utiliser des values par environnement

```bash
# Déployer en dev
helm install kubequest ./helm/kubequest -f helm/kubequest/values-dev.yaml -n kubequest

# Déployer en prod
helm install kubequest ./helm/kubequest -f helm/kubequest/values-prod.yaml -n kubequest

# Mettre à jour après un changement
helm upgrade kubequest ./helm/kubequest -f helm/kubequest/values-prod.yaml -n kubequest
```

> C'est comme les **profils Netflix** : le même compte (chart), mais chacun a ses préférences (values-dev = debug activé, 1 replica ; values-prod = debug off, 3 replicas).

---

## 12. Etape 6 — Monitoring

### La métaphore

- **Prometheus** = un médecin qui prend la température de tous tes pods régulièrement et note les résultats
- **Grafana** = le tableau de bord à l'hôpital qui affiche les courbes de santé de chaque patient
- **Loki** = le journal de bord du navire — chaque pod écrit ce qu'il fait, et Loki centralise tout

### 12.1 Installer Prometheus + Grafana avec Helm

```bash
# Ajouter le repo Helm officiel
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

# Installer la stack complète (Prometheus + Grafana + Alertmanager)
helm install monitoring prometheus-community/kube-prometheus-stack \
  --namespace monitoring --create-namespace
```

### 12.2 Accéder à Grafana

```bash
# Récupérer le mot de passe admin
kubectl get secret -n monitoring monitoring-grafana -o jsonpath="{.data.admin-password}" | base64 -d

# Port-forward pour accéder depuis ton Mac
kubectl port-forward -n monitoring svc/monitoring-grafana 3000:80
```

Ouvre http://localhost:3000 → login : `admin` / le mot de passe récupéré.

### 12.3 Installer Loki (logs centralisés)

```bash
helm repo add grafana https://grafana.github.io/helm-charts

helm install loki grafana/loki-stack \
  --namespace monitoring \
  --set promtail.enabled=true \
  --set loki.persistence.enabled=true
```

---

## 13. Etape 7 — GitOps avec ArgoCD

### La métaphore

ArgoCD, c'est un **robot qui surveille ton repo Git en permanence**. Dès que tu push un changement, il l'applique automatiquement au cluster. Le repo Git devient la "source de vérité" : ce qui est dans Git = ce qui tourne en production.

### 13.1 Installer ArgoCD

```bash
kubectl create namespace argocd
kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml

# Récupérer le mot de passe admin
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d

# Accéder à l'interface web
kubectl port-forward svc/argocd-server -n argocd 8080:443
```

### 13.2 Configurer une application

ArgoCD surveille un repo Git et synchronise automatiquement les manifestes :

```yaml
# argocd-app.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: kubequest
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/<TON_USER>/kubequest-gitops.git
    targetRevision: main
    path: helm/kubequest
    helm:
      valueFiles:
        - values-prod.yaml
  destination:
    server: https://kubernetes.default.svc
    namespace: kubequest
  syncPolicy:
    automated:
      prune: true       # Supprime les ressources retirées du Git
      selfHeal: true     # Remet en place si quelqu'un modifie manuellement
```

---

## 14. Etape 8 — Sécurité

### 14.1 OPA / Gatekeeper

> L'agent de sécurité à l'entrée. Avant qu'un nouveau pod soit déployé, il vérifie qu'il respecte les règles.

```bash
helm repo add gatekeeper https://open-policy-agent.github.io/gatekeeper/charts
helm install gatekeeper gatekeeper/gatekeeper --namespace gatekeeper-system --create-namespace
```

### 14.2 RBAC

> Les niveaux d'accès dans un jeu vidéo. Un admin peut tout faire, un viewer peut juste regarder.

Kubernetes a un système de rôles intégré. Exemple :

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  namespace: kubequest
  name: developer
rules:
  - apiGroups: [""]
    resources: ["pods", "services", "configmaps"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["apps"]
    resources: ["deployments"]
    verbs: ["get", "list", "watch"]
```

### 14.3 Network Policies

> Les murs coupe-feu. Seul le pod Laravel peut contacter MySQL.

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: mysql-access
  namespace: kubequest
spec:
  podSelector:
    matchLabels:
      app: mysql
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app: laravel
      ports:
        - port: 3306
```

---

## 15. Résumé des commandes clés

### Terraform

```bash
# Développement (LocalStack)
localstack start -d
terraform init
terraform plan -var-file="dev.tfvars"
terraform apply -var-file="dev.tfvars"
terraform destroy -var-file="dev.tfvars"
localstack stop

# Production (AWS réel)
terraform plan -var-file="prod.tfvars"
terraform apply -var-file="prod.tfvars"
terraform destroy -var-file="prod.tfvars"    # IMPORTANT : détruire après travail !
```

### Kubernetes

```bash
kubectl get nodes                        # Voir les nœuds du cluster
kubectl get all -n kubequest             # Voir toutes les ressources
kubectl get pods -n kubequest            # Voir les pods
kubectl logs -n kubequest <pod>          # Voir les logs d'un pod
kubectl describe pod -n kubequest <pod>  # Détails d'un pod (utile pour debug)
kubectl exec -it -n kubequest <pod> -- bash  # Entrer dans un pod
kubectl delete pod -n kubequest <pod>    # Supprimer un pod (il sera recréé !)
```

### Helm

```bash
helm install <nom> <chart> -n <namespace>           # Installer
helm upgrade <nom> <chart> -n <namespace>            # Mettre à jour
helm uninstall <nom> -n <namespace>                  # Désinstaller
helm list -n <namespace>                             # Lister les releases
```

---

## 16. Troubleshooting

### "terraform apply" échoue avec LocalStack

```bash
# Vérifie que LocalStack tourne
localstack status

# Vérifie que le port 4566 est accessible
curl http://localhost:4566/_localstack/health
```

### Un pod reste en "Pending"

```bash
kubectl describe pod -n kubequest <pod-name>
```

Regarde la section **Events** en bas. Les causes fréquentes :
- `Insufficient memory` → le nœud n'a plus assez de RAM (réduis les `requests` ou ajoute un nœud)
- `no persistent volumes available` → le PV n'est pas créé

### Un pod est en "CrashLoopBackOff"

```bash
kubectl logs -n kubequest <pod-name> --previous
```

Le `--previous` montre les logs du container **avant** qu'il crash. Souvent c'est une erreur de configuration (mauvais mot de passe DB, variable d'env manquante).

### Impossible de se connecter en SSH

```bash
# Vérifie que le Security Group autorise le port 22
aws ec2 describe-security-groups --group-ids <sg-id> --query "SecurityGroups[0].IpPermissions"

# Vérifie que la clé SSH est la bonne
ssh -i ~/.ssh/kubequest -v ubuntu@<IP>   # Le -v active le mode verbose
```

### "Connection refused" sur le port 6443

L'API Kubernetes n'est pas accessible. Vérifie :
1. Que k3s tourne : `sudo systemctl status k3s`
2. Que le Security Group autorise le port 6443
3. Que tu utilises la bonne IP dans `~/.kube/config`
