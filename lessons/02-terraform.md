# Leçon 2 : Terraform

## C'est quoi Terraform ?

Imagine que tu veux construire une maison. Tu as deux options :

1. **À la main** : tu vas sur la console Oracle Cloud, tu cliques "Créer une VM", tu remplis les champs, tu cliques "Valider"... et tu recommences 4 fois (une par VM). Si tu te trompes, tu dois tout refaire à la main.

2. **Avec un plan d'architecte** : tu dessines ta maison sur papier (4 chambres, 1 garage), tu donnes le plan au constructeur, et il construit tout. Si tu veux ajouter une piscine, tu modifies le plan et le constructeur sait exactement quoi ajouter sans démolir le reste.

**Terraform, c'est le plan d'architecte.** Tu écris du code qui décrit ton infrastructure, et Terraform la construit automatiquement sur Oracle Cloud (ou AWS, Google Cloud, Azure, etc.).

C'est ce qu'on appelle **Infrastructure as Code (IaC)** : ton infrastructure est décrite dans des fichiers texte, versionnés avec Git, reproductibles à l'infini.

---

## Pourquoi c'est mieux que cliquer dans la console OCI ?

| | Console OCI (clic-clic) | Terraform (code) |
|---|---|---|
| **Reproductible** | Non — tu te souviens de tes clics ? | Oui — le code est la doc |
| **Versionné** | Non | Oui — Git garde l'historique |
| **Partageable** | "Clique ici puis là" | `git clone` + `terraform apply` |
| **Erreurs** | Facile d'oublier un truc | Le code est vérifié avant |
| **Nettoyage** | Supprimer à la main... | `terraform destroy` et c'est fini |

---

## Le langage HCL

Terraform utilise un langage appelé **HCL** (HashiCorp Configuration Language). C'est pas un langage de programmation classique — c'est un langage **déclaratif** : tu décris ce que tu veux, pas comment le faire.

**Analogie** : au restaurant, tu dis "je veux une pizza margherita" (déclaratif). Tu ne dis pas "prends de la farine, ajoute de l'eau, pétris 10 minutes..." (impératif).

---

## Structure d'un projet Terraform

```
terraform/
├── main.tf           # Les ressources principales (VMs, réseau...)
├── variables.tf      # Les variables (taille des VMs, région OCI...)
├── outputs.tf        # Ce que Terraform affiche à la fin (IPs des VMs...)
├── providers.tf      # La connexion à Oracle Cloud
└── terraform.tfvars  # Les valeurs des variables (non commité si sensible)
```

---

## Les concepts clés

### 1. Le Provider

Le provider, c'est le **fournisseur** chez qui Terraform va créer les ressources. Pour nous c'est Oracle Cloud (OCI).

```hcl
# providers.tf — On dit à Terraform : "Je veux travailler avec Oracle Cloud"
terraform {
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 5.0"
    }
  }
}

provider "oci" {
  # Terraform lit automatiquement ~/.oci/config
  config_file_profile = "DEFAULT"
  region              = "eu-marseille-1"
}
```

**Analogie** : le provider, c'est comme choisir ton opérateur téléphone. Tu dis "je suis chez Oracle Cloud" avant de pouvoir commander quoi que ce soit.

**Différence avec AWS** : chez AWS le provider s'appelle `aws`, chez Oracle c'est `oci`. Les noms de ressources changent aussi (`aws_instance` → `oci_core_instance`), mais les concepts Terraform restent exactement les mêmes.

### 2. Les Resources

Une resource, c'est **une chose concrète** que Terraform va créer. Une VM, un réseau, un firewall, un disque...

#### Le réseau d'abord : VCN

Chez Oracle Cloud, avant de créer des VMs, il faut créer un **réseau virtuel** (VCN = Virtual Cloud Network). C'est comme construire les routes et les murs avant de poser les maisons.

```hcl
# main.tf — Le réseau virtuel
resource "oci_core_vcn" "kubequest" {
  compartment_id = var.compartment_id
  display_name   = "kubequest-vcn"
  cidr_blocks    = ["10.0.0.0/16"]     # Plage d'adresses IP du réseau
}
```

**Décortiquons :**
- `oci_core_vcn` → le type de ressource (un réseau virtuel chez OCI)
- `"kubequest"` → le nom interne dans Terraform
- `compartment_id` → le "dossier" dans lequel créer la ressource (chez OCI, tout est organisé en compartments — pense à des dossiers)
- `cidr_blocks` → la plage d'adresses IP privées du réseau. `10.0.0.0/16` = 65 536 adresses disponibles

#### Le subnet (sous-réseau)

Un subnet, c'est une **subdivision du réseau**. Les VMs seront placées dans un subnet.

```hcl
resource "oci_core_subnet" "kubequest" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.kubequest.id     # Lié au VCN créé au-dessus
  display_name   = "kubequest-subnet"
  cidr_block     = "10.0.1.0/24"                 # 256 adresses dans ce sous-réseau
}
```

**Analogie** : le VCN c'est ton quartier, le subnet c'est ta rue. Les VMs sont les maisons dans la rue.

#### Les règles de firewall (Security List)

Chez OCI, le firewall s'appelle une **Security List** (chez AWS c'est un Security Group). Même concept, nom différent.

```hcl
resource "oci_core_security_list" "kubequest" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.kubequest.id
  display_name   = "kubequest-security-list"

  # Autoriser SSH (port 22)
  ingress_security_rules {
    protocol = "6"              # 6 = TCP
    source   = "0.0.0.0/0"     # Depuis n'importe où
    tcp_options {
      min = 22
      max = 22
    }
  }

  # Autoriser HTTP (port 80)
  ingress_security_rules {
    protocol = "6"
    source   = "0.0.0.0/0"
    tcp_options {
      min = 80
      max = 80
    }
  }

  # Autoriser HTTPS (port 443)
  ingress_security_rules {
    protocol = "6"
    source   = "0.0.0.0/0"
    tcp_options {
      min = 443
      max = 443
    }
  }

  # Autoriser tout le trafic sortant
  egress_security_rules {
    protocol    = "all"
    destination = "0.0.0.0/0"
  }
}
```

#### Les VMs (Compute Instances)

```hcl
# Créer la VM kube-1
resource "oci_core_instance" "kube_1" {
  compartment_id      = var.compartment_id
  availability_domain = var.availability_domain
  display_name        = "kube-1"
  shape               = "VM.Standard.A1.Flex"      # ARM Ampere (free tier !)

  shape_config {
    ocpus         = 2       # 2 cœurs ARM
    memory_in_gbs = 12      # 12 Go RAM
  }

  source_details {
    source_type = "image"
    source_id   = var.ubuntu_image_id    # Ubuntu 22.04 ARM
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.kubequest.id
    assign_public_ip = true
  }

  metadata = {
    ssh_authorized_keys = file("~/.ssh/id_rsa.pub")   # Ta clé SSH publique
  }

  freeform_tags = {
    Role    = "master+worker"
    Project = "kubequest"
  }
}
```

**Décortiquons :**
- `shape` → la forme/taille de la VM (équivalent de `instance_type` chez AWS)
  - `VM.Standard.A1.Flex` = VM ARM flexible du free tier (tu choisis CPU et RAM)
- `shape_config` → combien de CPU et RAM tu veux
  - Le free tier donne **4 OCPU + 24 Go RAM** au total, à répartir entre tes VMs
- `source_details` → l'image OS (comme `ami` chez AWS)
- `create_vnic_details` → la config réseau (quel subnet, IP publique ou non)
- `metadata.ssh_authorized_keys` → ta clé SSH pour te connecter
- `freeform_tags` → des étiquettes (comme `tags` chez AWS)

### 3. Les Variables

Les variables, c'est pour **ne pas écrire les mêmes valeurs en dur** partout.

```hcl
# variables.tf
variable "compartment_id" {
  description = "OCID du compartment OCI (le 'dossier' qui contient les ressources)"
  type        = string
}

variable "availability_domain" {
  description = "Zone de disponibilité OCI (ex: EU-MARSEILLE-1-AD-1)"
  type        = string
}

variable "ubuntu_image_id" {
  description = "OCID de l'image Ubuntu 22.04 ARM"
  type        = string
}

variable "kube_ocpus" {
  description = "Nombre de CPU pour les VMs Kubernetes"
  type        = number
  default     = 2
}

variable "kube_memory_gbs" {
  description = "RAM en Go pour les VMs Kubernetes"
  type        = number
  default     = 12
}
```

```hcl
# terraform.tfvars — Les valeurs (à adapter)
compartment_id      = "ocid1.tenancy.oc1..aaaaaaaac2g35rxci..."
availability_domain = "EU-MARSEILLE-1-AD-1"
ubuntu_image_id     = "ocid1.image.oc1.eu-marseille-1.aaaa..."
```

**Analogie** : les variables c'est comme un menu de restaurant avec des options. Au lieu d'écrire "pizza margherita" 4 fois, tu écris `var.pizza_type` et tu peux changer la saveur une seule fois.

### 4. Les Outputs

Les outputs affichent des **informations utiles** après la création.

```hcl
# outputs.tf — Afficher les IPs des VMs après création
output "kube_1_ip" {
  description = "IP publique de kube-1"
  value       = oci_core_instance.kube_1.public_ip
}

output "kube_2_ip" {
  description = "IP publique de kube-2"
  value       = oci_core_instance.kube_2.public_ip
}

output "ingress_ip" {
  description = "IP publique de la VM ingress"
  value       = oci_core_instance.ingress.public_ip
}

output "monitoring_ip" {
  description = "IP publique de la VM monitoring"
  value       = oci_core_instance.monitoring.public_ip
}
```

Après `terraform apply`, tu verras :
```
kube_1_ip     = "144.24.123.45"
kube_2_ip     = "144.24.123.46"
ingress_ip    = "144.24.123.47"
monitoring_ip = "144.24.123.48"
```

### 5. Le State (l'état)

C'est un concept crucial. Terraform garde un **fichier d'état** (`terraform.tfstate`) qui mémorise ce qu'il a créé.

**Analogie** : imagine que tu construis avec des LEGO et que tu prends une photo à chaque étape. Si quelqu'un te demande "ajoute une tour", tu regardes ta dernière photo pour savoir ce qui existe déjà, et tu n'ajoutes que la tour.

Sans le state, Terraform ne saurait pas ce qui existe déjà sur OCI et essaierait de tout recréer à chaque fois.

```
terraform.tfstate ← NE JAMAIS MODIFIER À LA MAIN
                   ← NE JAMAIS COMMITER SI CONTIENT DES SECRETS
```

---

## Exemple complet pour KubeQuest

Voici l'infrastructure complète avec les 4 VMs sur Oracle Cloud free tier :

```hcl
# providers.tf
terraform {
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 5.0"
    }
  }
}

provider "oci" {
  config_file_profile = "DEFAULT"
  region              = "eu-marseille-1"
}
```

```hcl
# variables.tf
variable "compartment_id" {
  description = "OCID du compartment"
  type        = string
}

variable "availability_domain" {
  description = "Zone de disponibilité"
  type        = string
}

variable "ubuntu_image_id" {
  description = "OCID de l'image Ubuntu 22.04 ARM"
  type        = string
}
```

```hcl
# main.tf

# --- Réseau ---
resource "oci_core_vcn" "kubequest" {
  compartment_id = var.compartment_id
  display_name   = "kubequest-vcn"
  cidr_blocks    = ["10.0.0.0/16"]
}

resource "oci_core_internet_gateway" "kubequest" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.kubequest.id
  display_name   = "kubequest-igw"
  enabled        = true
}

resource "oci_core_route_table" "kubequest" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.kubequest.id
  display_name   = "kubequest-rt"

  route_rules {
    destination       = "0.0.0.0/0"
    network_entity_id = oci_core_internet_gateway.kubequest.id
  }
}

resource "oci_core_security_list" "kubequest" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.kubequest.id
  display_name   = "kubequest-sl"

  ingress_security_rules {
    protocol = "6"
    source   = "0.0.0.0/0"
    tcp_options { min = 22; max = 22 }
  }
  ingress_security_rules {
    protocol = "6"
    source   = "0.0.0.0/0"
    tcp_options { min = 80; max = 80 }
  }
  ingress_security_rules {
    protocol = "6"
    source   = "0.0.0.0/0"
    tcp_options { min = 443; max = 443 }
  }
  ingress_security_rules {
    protocol = "6"
    source   = "10.0.0.0/16"
    tcp_options { min = 6443; max = 6443 }
    description = "Kubernetes API server (interne)"
  }
  egress_security_rules {
    protocol    = "all"
    destination = "0.0.0.0/0"
  }
}

resource "oci_core_subnet" "kubequest" {
  compartment_id      = var.compartment_id
  vcn_id              = oci_core_vcn.kubequest.id
  display_name        = "kubequest-subnet"
  cidr_block          = "10.0.1.0/24"
  route_table_id      = oci_core_route_table.kubequest.id
  security_list_ids   = [oci_core_security_list.kubequest.id]
}

# --- VMs ---
resource "oci_core_instance" "kube_1" {
  compartment_id      = var.compartment_id
  availability_domain = var.availability_domain
  display_name        = "kube-1"
  shape               = "VM.Standard.A1.Flex"

  shape_config {
    ocpus         = 2
    memory_in_gbs = 12
  }

  source_details {
    source_type = "image"
    source_id   = var.ubuntu_image_id
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.kubequest.id
    assign_public_ip = true
  }

  metadata = {
    ssh_authorized_keys = file("~/.ssh/id_rsa.pub")
  }

  freeform_tags = { Name = "kube-1", Role = "master+worker" }
}

resource "oci_core_instance" "kube_2" {
  compartment_id      = var.compartment_id
  availability_domain = var.availability_domain
  display_name        = "kube-2"
  shape               = "VM.Standard.A1.Flex"

  shape_config {
    ocpus         = 1
    memory_in_gbs = 6
  }

  source_details {
    source_type = "image"
    source_id   = var.ubuntu_image_id
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.kubequest.id
    assign_public_ip = true
  }

  metadata = {
    ssh_authorized_keys = file("~/.ssh/id_rsa.pub")
  }

  freeform_tags = { Name = "kube-2", Role = "worker" }
}

resource "oci_core_instance" "ingress" {
  compartment_id      = var.compartment_id
  availability_domain = var.availability_domain
  display_name        = "ingress"
  shape               = "VM.Standard.A1.Flex"

  shape_config {
    ocpus         = 0.5
    memory_in_gbs = 3
  }

  source_details {
    source_type = "image"
    source_id   = var.ubuntu_image_id
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.kubequest.id
    assign_public_ip = true
  }

  metadata = {
    ssh_authorized_keys = file("~/.ssh/id_rsa.pub")
  }

  freeform_tags = { Name = "ingress", Role = "load-balancer" }
}

resource "oci_core_instance" "monitoring" {
  compartment_id      = var.compartment_id
  availability_domain = var.availability_domain
  display_name        = "monitoring"
  shape               = "VM.Standard.A1.Flex"

  shape_config {
    ocpus         = 0.5
    memory_in_gbs = 3
  }

  source_details {
    source_type = "image"
    source_id   = var.ubuntu_image_id
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.kubequest.id
    assign_public_ip = true
  }

  metadata = {
    ssh_authorized_keys = file("~/.ssh/id_rsa.pub")
  }

  freeform_tags = { Name = "monitoring", Role = "monitoring" }
}
```

```hcl
# outputs.tf
output "kube_1_public_ip" {
  value = oci_core_instance.kube_1.public_ip
}
output "kube_2_public_ip" {
  value = oci_core_instance.kube_2.public_ip
}
output "ingress_public_ip" {
  value = oci_core_instance.ingress.public_ip
}
output "monitoring_public_ip" {
  value = oci_core_instance.monitoring.public_ip
}
```

### Répartition du free tier ARM (4 OCPU + 24 Go RAM)

| VM | OCPU | RAM | Justification |
|---|---|---|---|
| kube-1 (master + worker) | 2 | 12 Go | Le plus gourmand : control-plane + pods |
| kube-2 (worker) | 1 | 6 Go | Exécute des pods |
| ingress | 0.5 | 3 Go | Juste du routing HTTP |
| monitoring | 0.5 | 3 Go | Prometheus + Grafana |
| **Total** | **4** | **24 Go** | **= 100% du free tier** |

---

## Correspondance AWS → OCI

Si tu lis des tutoriels qui parlent d'AWS, voici comment traduire :

| Concept | AWS | Oracle Cloud (OCI) |
|---|---|---|
| Provider Terraform | `hashicorp/aws` | `oracle/oci` |
| VM | `aws_instance` | `oci_core_instance` |
| Taille VM | `instance_type = "t3.medium"` | `shape = "VM.Standard.A1.Flex"` |
| Image OS | `ami = "ami-xxx"` | `source_id = "ocid1.image..."` |
| Réseau privé | VPC | VCN (Virtual Cloud Network) |
| Sous-réseau | Subnet | Subnet (pareil !) |
| Firewall | Security Group | Security List |
| Passerelle internet | Internet Gateway | Internet Gateway (pareil !) |
| Étiquettes | `tags` | `freeform_tags` |
| Identifiants | ARN (`arn:aws:...`) | OCID (`ocid1.xxx.oc1...`) |
| CLI | `aws` | `oci` |
| Config CLI | `~/.aws/credentials` | `~/.oci/config` |

---

## Les commandes Terraform essentielles

```bash
# 1. Initialiser le projet (télécharge le provider OCI)
terraform init

# 2. Voir ce que Terraform va faire AVANT de le faire
terraform plan
# C'est comme un "dry run" — il te montre ce qu'il va créer/modifier/supprimer
# TOUJOURS vérifier le plan avant d'appliquer !

# 3. Appliquer les changements (créer l'infrastructure)
terraform apply
# Terraform te demandera confirmation : "Do you want to perform these actions?"

# 4. Voir l'état actuel
terraform show

# 5. Tout détruire (quand tu as fini ou pour recommencer)
terraform destroy
# ⚠️ Supprime TOUTES les ressources ! À utiliser avec précaution.
```

**Le workflow typique :**
```
terraform init → terraform plan → terraform apply → (modifier le code) → terraform plan → terraform apply → ...
```

---

## Spécificités OCI à connaître

### Trouver les OCIDs nécessaires

```bash
# Trouver ton compartment (tenancy = root compartment)
oci iam compartment list --output table

# Trouver la zone de disponibilité
oci iam availability-domain list --output table

# Trouver l'image Ubuntu 22.04 ARM
oci compute image list \
  --compartment-id <ton-compartment-id> \
  --operating-system "Canonical Ubuntu" \
  --operating-system-version "22.04" \
  --shape "VM.Standard.A1.Flex" \
  --output table
```

### Le VCN a besoin d'une Internet Gateway

Chez OCI, un VCN est isolé par défaut (pas d'accès internet). Il faut créer une **Internet Gateway** + une **Route Table** pour que les VMs aient accès à internet. C'est ce qu'on fait dans l'exemple complet ci-dessus.

---

## Erreurs courantes de débutant

### 1. Oublier `terraform init`
```
Error: Could not load plugin
```
→ Tu as oublié de faire `terraform init`. C'est la première commande à lancer dans un nouveau projet.

### 2. Modifier le state à la main
Ne touche JAMAIS au fichier `terraform.tfstate`. Si tu le modifies ou le supprimes, Terraform ne saura plus ce qui existe sur OCI et risque de créer des doublons.

### 3. Hardcoder des secrets
```hcl
# ❌ MAUVAIS
provider "oci" {
  tenancy_ocid = "ocid1.tenancy..."
  user_ocid    = "ocid1.user..."
  private_key  = "-----BEGIN RSA PRIVATE KEY-----..."   # Clé en clair !
  fingerprint  = "aa:bb:cc..."
}

# ✅ BON — utiliser le fichier config
provider "oci" {
  config_file_profile = "DEFAULT"    # Lit ~/.oci/config automatiquement
}
```

### 4. Ne pas faire `terraform plan` avant `terraform apply`
`plan` c'est gratuit et ça peut t'éviter de grosses erreurs. Toujours vérifier avant d'appliquer.

### 5. Dépasser le free tier OCI
Le free tier ARM donne **4 OCPU + 24 Go RAM**. Si tu demandes plus, OCI refusera la création (ou pire, te facturera si tu es en compte payant). Vérifie la répartition dans le tableau ci-dessus.

---

## Questions de vérification

1. **Quelle est la différence entre `terraform plan` et `terraform apply` ?**
2. **Pourquoi on utilise des variables au lieu d'écrire les valeurs en dur ?**
3. **Que se passe-t-il si tu supprimes le fichier `terraform.tfstate` et que tu refais `terraform apply` ?**
4. **Pourquoi on ne met jamais les clés privées OCI directement dans le code Terraform ?**
5. **Si tu veux ajouter une 5ème VM au projet, quelles étapes dois-tu suivre ? Quel problème risques-tu avec le free tier ?**
6. **Chez OCI, pourquoi faut-il créer un VCN + Internet Gateway + Route Table avant de créer des VMs ?**
