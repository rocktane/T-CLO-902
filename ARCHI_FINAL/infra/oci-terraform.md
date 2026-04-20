# OCI + Terraform - Provisionnement des VMs

## Metaphore

**Terraform** = un architecte-entrepreneur. Tu lui donnes un plan ("je veux 4 VMs ARM, un reseau, des regles de securite"), il passe les commandes, construit, et te remet les cles (les IPs).

**OCI free tier** = le terrain gratuit qu'Oracle te prete. 4 OCPU ARM + 24 Go RAM au total, region eu-marseille-1. Tu peux y poser 4 petites VMs sans payer un centime.

---

## Role dans l'architecture

Ce repo (`kubequest-terraform`) fait **trois choses** en un seul `terraform apply` :

1. **Provisionne OCI** : VCN, subnet, security list, 4 instances ARM, volumes.
2. **Configure Talos** : genere les machine configs et les applique via l'API Talos (voir [talos.md](talos.md)).
3. **Bootstrap K8s** : declenche le bootstrap, recupere le kubeconfig, installe Cilium, puis ArgoCD.

Pas d'Ansible, pas de SSH, pas de script shell fragile. Tout est code declaratif.

---

## Structure du repo

```
kubequest-terraform/
├── main.tf                    # Orchestration : providers + modules + output
├── providers.tf               # oci + talos + helm + kubernetes
├── variables.tf               # compartment_id, region, ssh_pubkey (pas utilise par Talos mais OCI exige une cle)
├── outputs.tf                 # IPs publiques des 4 VMs, kubeconfig
├── terraform.tfvars           # Valeurs reelles (GITIGNORE !)
├── versions.tf                # required_providers et versions pinnees
│
├── modules/
│   ├── network/
│   │   ├── main.tf            # oci_core_vcn, oci_core_subnet, oci_core_internet_gateway
│   │   ├── security-list.tf   # Regles entrantes/sortantes (K8s API, kubelet, Cilium VXLAN, Talos API)
│   │   ├── variables.tf
│   │   └── outputs.tf
│   │
│   ├── compute/
│   │   ├── main.tf            # oci_core_instance x4 (kube-1, kube-2, ingress, monitoring)
│   │   ├── variables.tf
│   │   └── outputs.tf         # IPs + OCIDs
│   │
│   └── talos/                 # Voir talos.md
│       ├── config.tf
│       ├── apply.tf
│       └── bootstrap.tf
│
└── .gitlab-ci.yml             # Pipeline validate/plan/apply
```

---

## providers.tf

```hcl
terraform {
  required_version = ">= 1.6"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 5.40"
    }
    talos = {
      source  = "siderolabs/talos"
      version = "~> 0.6"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.13"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.30"
    }
  }
}

provider "oci" {
  region           = var.region
  tenancy_ocid     = var.tenancy_ocid
  user_ocid        = var.user_ocid
  fingerprint      = var.fingerprint
  private_key_path = var.private_key_path
}
```

---

## modules/network/main.tf

```hcl
# Le VCN = l'equivalent d'un VPC AWS. Un reseau prive virtuel.
resource "oci_core_vcn" "kubequest" {
  compartment_id = var.compartment_id
  display_name   = "kubequest-vcn"
  cidr_blocks    = ["10.0.0.0/16"]
  dns_label      = "kubequest"
}

resource "oci_core_internet_gateway" "igw" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.kubequest.id
  display_name   = "kubequest-igw"
  enabled        = true
}

resource "oci_core_route_table" "public" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.kubequest.id
  display_name   = "kubequest-public-rt"

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.igw.id
  }
}

resource "oci_core_subnet" "public" {
  compartment_id             = var.compartment_id
  vcn_id                     = oci_core_vcn.kubequest.id
  cidr_block                 = "10.0.1.0/24"
  display_name               = "kubequest-public-subnet"
  route_table_id             = oci_core_route_table.public.id
  security_list_ids          = [oci_core_security_list.kube.id]
  prohibit_public_ip_on_vnic = false
  dns_label                  = "public"
}
```

---

## modules/network/security-list.tf

```hcl
# Security List = equivalent des security groups AWS.
# On autorise :
#  - SSH (22) depuis MON IP uniquement - MAIS TALOS N'A PAS DE SSH, on garde desactive
#  - Talos API (50000) depuis mon IP (pour que Terraform applique les configs)
#  - K8s API (6443) depuis mon IP (pour kubectl)
#  - HTTP/HTTPS (80/443) depuis internet (pour l'ingress)
#  - Tout ouvert DANS le VCN (entre les 4 VMs)

resource "oci_core_security_list" "kube" {
  compartment_id = var.compartment_id
  vcn_id         = var.vcn_id
  display_name   = "kubequest-sl"

  egress_security_rules {
    protocol    = "all"
    destination = "0.0.0.0/0"
  }

  # Trafic inter-VMs dans le VCN
  ingress_security_rules {
    protocol = "all"
    source   = "10.0.0.0/16"
  }

  # Talos API (pour que Terraform configure les noeuds)
  ingress_security_rules {
    protocol = "6"                 # TCP
    source   = var.admin_cidr      # ex : ton IP publique /32
    tcp_options { min = 50000, max = 50000 }
  }

  # K8s API
  ingress_security_rules {
    protocol = "6"
    source   = var.admin_cidr
    tcp_options { min = 6443, max = 6443 }
  }

  # HTTP (redirige vers HTTPS par cert-manager)
  ingress_security_rules {
    protocol = "6"
    source   = "0.0.0.0/0"
    tcp_options { min = 80, max = 80 }
  }

  # HTTPS
  ingress_security_rules {
    protocol = "6"
    source   = "0.0.0.0/0"
    tcp_options { min = 443, max = 443 }
  }
}
```

---

## modules/compute/main.tf

```hcl
# 4 instances ARM Ampere A1, toutes avec l'image Talos custom.
# Le champ "image_id" pointe vers une image Talos ARM64 uploadee manuellement
# dans OCI Object Storage puis importee comme "custom image".

locals {
  nodes = {
    kube-1     = { role = "controlplane", ocpus = 2, memory_gb = 12 }
    kube-2     = { role = "worker",       ocpus = 1, memory_gb = 6  }
    ingress    = { role = "worker",       ocpus = 0.5, memory_gb = 3 }
    monitoring = { role = "worker",       ocpus = 0.5, memory_gb = 3 }
  }
}

resource "oci_core_instance" "node" {
  for_each            = local.nodes
  compartment_id      = var.compartment_id
  availability_domain = var.availability_domain
  display_name        = each.key
  shape               = "VM.Standard.A1.Flex"            # ARM Ampere A1

  shape_config {
    ocpus         = each.value.ocpus
    memory_in_gbs = each.value.memory_gb
  }

  source_details {
    source_type = "image"
    source_id   = var.talos_image_ocid                   # image Talos ARM64 custom
  }

  create_vnic_details {
    subnet_id        = var.subnet_id
    assign_public_ip = true
    hostname_label   = each.key
  }

  # PAS de metadata user_data : Talos ne lit pas cloud-init.
  # La config se fait apres, via l'API Talos (voir talos.md).

  freeform_tags = {
    role    = each.value.role
    project = "kubequest"
  }
}

output "node_ips" {
  value = {
    for name, instance in oci_core_instance.node :
    name => {
      public  = instance.public_ip
      private = instance.private_ip
      role    = local.nodes[name].role
    }
  }
}
```

---

## Image Talos sur OCI

OCI ne fournit pas Talos en image native. Procedure :

```bash
# 1. Telecharger l'image Talos ARM64 pour OCI depuis l'image factory Sidero
# URL : https://factory.talos.dev/ -> generer une image avec extensions pour OCI

# 2. Uploader sur OCI Object Storage
oci os object put \
  --bucket-name kubequest-images \
  --file talos-arm64-oci.qcow2 \
  --name talos-1.8.0-arm64.qcow2

# 3. Importer comme custom image
oci compute image import from-object \
  --compartment-id $COMPARTMENT_OCID \
  --namespace-name $NAMESPACE \
  --bucket-name kubequest-images \
  --name talos-1.8.0-arm64.qcow2 \
  --display-name "Talos 1.8.0 ARM64" \
  --launch-mode PARAVIRTUALIZED \
  --source-image-type QCOW2

# 4. Recuperer l'OCID de l'image importee et le passer en variable Terraform
```

Cette etape est faite une seule fois. Ensuite Terraform reutilise l'OCID.

---

## Pipeline GitLab CI

```yaml
# kubequest-terraform/.gitlab-ci.yml
stages: [validate, plan, apply, destroy]

variables:
  TF_ROOT: ${CI_PROJECT_DIR}
  TF_VAR_tenancy_ocid: $TF_VAR_tenancy_ocid
  TF_VAR_user_ocid: $TF_VAR_user_ocid
  TF_VAR_fingerprint: $TF_VAR_fingerprint

default:
  image: hashicorp/terraform:1.6
  before_script:
    - terraform init

validate:
  stage: validate
  script:
    - terraform fmt -check
    - terraform validate

plan:
  stage: plan
  script:
    - terraform plan -out=plan.out
  artifacts:
    paths: [plan.out]
    expire_in: 1 week

apply:
  stage: apply
  script:
    - terraform apply -auto-approve plan.out
  needs: [plan]
  when: manual
  only: [main]

destroy:
  stage: destroy
  script:
    - terraform destroy -auto-approve
  when: manual
  only: [main]
```

---

## Question de verification

> Pourquoi Terraform peut-il configurer un noeud Talos SANS SSH ?
> Quel port est ouvert a la place ? Comment les cles sont-elles echangees de maniere sure ?

Indice : regarde [talos.md](talos.md), section "Provider siderolabs/talos".
