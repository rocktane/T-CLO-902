# Talos Linux - OS immutable + bootstrap Kubernetes

## Metaphore

**Talos Linux** = un coffre-fort. Il n'y a **pas de porte**, pas de SSH, pas de shell, pas de `bash`, pas de `sudo`. La seule maniere d'interagir avec Talos, c'est une **fente a l'exterieur** (l'API mTLS sur le port 50000). Tu glisses des ordres dedans, Talos les execute, et te renvoie le resultat. Impossible d'entrer physiquement.

Pourquoi c'est genial pour de la secu ?
- **Zero shell = zero compromission par shell**. Pas de reverse-shell possible.
- **Immutable** : le systeme de fichiers est en lecture seule. Un attaquant ne peut pas installer un rootkit.
- **Ephemere** : toute la config tient dans un fichier YAML. Si un noeud est suspect, tu le wipe et le reconstruis en 1 commande.

---

## Role dans l'architecture

Talos est l'OS des 4 VMs. Sur chaque VM, Talos :

1. Boot l'OS minimal (~80 Mo).
2. Ouvre l'API mTLS sur `0.0.0.0:50000`.
3. Attend une **machine config** (YAML decrivant le role du noeud).
4. Une fois la config recue, installe et demarre `kubelet`, `etcd` (si controlplane), le CNI.

**Rien d'autre ne tourne sur le noeud**. Pas de `cron`, pas de `systemd` user, pas de `bash`. Juste le kernel + Talos runtime + K8s.

---

## Remplacer Ansible : le provider Terraform `siderolabs/talos`

C'est LA brique qui tue Ansible dans cette architecture. Le provider permet a Terraform de :

- Generer les **secrets du cluster** (CA, tokens, certs) -> `talos_machine_secrets`
- Generer les **machine configs** (YAML) pour chaque noeud -> `talos_machine_configuration_*`
- **Appliquer** les configs sur les noeuds via l'API mTLS -> `talos_machine_configuration_apply`
- **Bootstrap** etcd sur le premier controlplane -> `talos_machine_bootstrap`
- Recuperer le **kubeconfig** -> `data.talos_cluster_kubeconfig`

Resultat : un seul `terraform apply` fait tout ce qu'Ansible faisait, de maniere declarative.

---

## Structure du module `modules/talos/`

```
modules/talos/
├── secrets.tf       # Genere les secrets du cluster
├── config.tf        # Genere les machine configs + patches par role
├── apply.tf         # Applique les configs sur les noeuds
├── bootstrap.tf     # Bootstrap etcd + recupere kubeconfig
├── cilium.tf        # Installe Cilium (CNI) juste apres le bootstrap
├── argocd.tf        # Installe ArgoCD + App-of-Apps
├── variables.tf
└── outputs.tf
```

---

## secrets.tf

```hcl
# Genere tous les secrets du cluster (CAs, tokens, certificats)
# en UNE fois, reutilisables par les 4 noeuds.
resource "talos_machine_secrets" "this" {
  talos_version = "v1.8.0"
}

# Config client pour talosctl
data "talos_client_configuration" "this" {
  cluster_name         = var.cluster_name
  client_configuration = talos_machine_secrets.this.client_configuration
  endpoints            = [var.node_ips["kube-1"].public]
  nodes                = [for n in var.node_ips : n.public]
}

resource "local_file" "talosconfig" {
  content  = data.talos_client_configuration.this.talos_config
  filename = "${path.root}/talosconfig"
}
```

---

## config.tf

```hcl
# Config de base pour le controlplane (kube-1)
data "talos_machine_configuration" "controlplane" {
  cluster_name     = var.cluster_name
  machine_type     = "controlplane"
  cluster_endpoint = "https://${var.node_ips["kube-1"].public}:6443"
  machine_secrets  = talos_machine_secrets.this.machine_secrets
  kubernetes_version = "1.30.0"

  # Patches : on desactive le CNI par defaut (Talos installe Flannel sinon)
  # car on va installer Cilium ensuite.
  config_patches = [
    yamlencode({
      cluster = {
        network = {
          cni = { name = "none" }
        }
        proxy = { disabled = true }       # Cilium fait kube-proxy replacement
      }
      machine = {
        kubelet = {
          extraArgs = {
            "rotate-server-certificates" = "true"
          }
        }
        # Desactive le module hostPort (on passe par Ingress)
        features = {
          hostDNS = { enabled = true }
        }
      }
    })
  ]
}

# Config pour les 3 workers avec des patches specifiques par role
locals {
  worker_patches = {
    kube-2 = yamlencode({
      machine = {
        nodeLabels = { "node-role" = "app" }
      }
    })
    ingress = yamlencode({
      machine = {
        nodeLabels = { "node-role" = "ingress" }
        nodeTaints = { "dedicated" = "ingress:NoSchedule" }
      }
    })
    monitoring = yamlencode({
      machine = {
        nodeLabels = { "node-role" = "monitoring" }
        nodeTaints = { "dedicated" = "monitoring:NoSchedule" }
      }
    })
  }
}

data "talos_machine_configuration" "worker" {
  for_each         = local.worker_patches
  cluster_name     = var.cluster_name
  machine_type     = "worker"
  cluster_endpoint = "https://${var.node_ips["kube-1"].public}:6443"
  machine_secrets  = talos_machine_secrets.this.machine_secrets
  kubernetes_version = "1.30.0"

  config_patches = [
    yamlencode({
      cluster = { network = { cni = { name = "none" } } }
    }),
    each.value
  ]
}
```

---

## apply.tf

```hcl
# Applique la config au controlplane
resource "talos_machine_configuration_apply" "controlplane" {
  client_configuration        = talos_machine_secrets.this.client_configuration
  machine_configuration_input = data.talos_machine_configuration.controlplane.machine_configuration
  endpoint                    = var.node_ips["kube-1"].public
  node                        = var.node_ips["kube-1"].public
}

# Applique la config aux workers
resource "talos_machine_configuration_apply" "worker" {
  for_each                    = local.worker_patches
  client_configuration        = talos_machine_secrets.this.client_configuration
  machine_configuration_input = data.talos_machine_configuration.worker[each.key].machine_configuration
  endpoint                    = var.node_ips[each.key].public
  node                        = var.node_ips[each.key].public
}
```

---

## bootstrap.tf

```hcl
# Bootstrap etcd sur le controlplane.
# Cette etape ne se fait qu'UNE fois, au tout debut.
resource "talos_machine_bootstrap" "this" {
  depends_on           = [talos_machine_configuration_apply.controlplane]
  client_configuration = talos_machine_secrets.this.client_configuration
  endpoint             = var.node_ips["kube-1"].public
  node                 = var.node_ips["kube-1"].public
}

# Recupere le kubeconfig apres le bootstrap
data "talos_cluster_kubeconfig" "this" {
  depends_on           = [talos_machine_bootstrap.this]
  client_configuration = talos_machine_secrets.this.client_configuration
  endpoint             = var.node_ips["kube-1"].public
  node                 = var.node_ips["kube-1"].public
}

resource "local_file" "kubeconfig" {
  content  = data.talos_cluster_kubeconfig.this.kubeconfig_raw
  filename = "${path.root}/kubeconfig"
}

# Attend que tous les noeuds soient "Ready"
data "talos_cluster_health" "this" {
  depends_on           = [talos_machine_bootstrap.this]
  client_configuration = talos_machine_secrets.this.client_configuration
  endpoints            = [for n in var.node_ips : n.public]
  control_plane_nodes  = [var.node_ips["kube-1"].public]
  worker_nodes         = [for k, v in var.node_ips : v.public if k != "kube-1"]
}
```

---

## cilium.tf (apres bootstrap)

```hcl
# Configure le provider helm/kubernetes avec le kubeconfig fraichement cree
provider "helm" {
  kubernetes {
    config_path = local_file.kubeconfig.filename
  }
}

# Installe Cilium via Helm des que le cluster est sain.
# Voir networking/cilium.md pour les values detaillees.
resource "helm_release" "cilium" {
  depends_on = [data.talos_cluster_health.this]
  name       = "cilium"
  namespace  = "kube-system"
  repository = "https://helm.cilium.io/"
  chart      = "cilium"
  version    = "1.16.0"

  values = [file("${path.module}/values/cilium.yaml")]
}
```

---

## argocd.tf (install initial + app-of-apps)

```hcl
resource "helm_release" "argocd" {
  depends_on = [helm_release.cilium]
  name       = "argocd"
  namespace  = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = "7.6.0"
  create_namespace = true

  values = [file("${path.module}/values/argocd.yaml")]
}

# Applique l'App-of-Apps : ArgoCD prend ensuite le relais pour tout le reste.
resource "kubernetes_manifest" "app_of_apps" {
  depends_on = [helm_release.argocd]
  manifest   = yamldecode(file("${path.module}/manifests/app-of-apps.yaml"))
}
```

---

## Debug sans SSH : `talosctl`

Sans SSH, comment on debug ? Avec `talosctl`, le couteau suisse de Talos :

```bash
# Logs systeme d'un noeud
talosctl --talosconfig ./talosconfig logs -n <IP> kubelet
talosctl --talosconfig ./talosconfig dmesg -n <IP>

# Infos runtime
talosctl --talosconfig ./talosconfig dashboard -n <IP>   # TUI temps reel
talosctl --talosconfig ./talosconfig stats -n <IP>
talosctl --talosconfig ./talosconfig services -n <IP>

# Inspecter un service
talosctl --talosconfig ./talosconfig service kubelet -n <IP>

# Reboot / shutdown
talosctl --talosconfig ./talosconfig reboot -n <IP>

# Reset complet (wipe + reinstall config)
talosctl --talosconfig ./talosconfig reset -n <IP>
```

Tout passe par l'API mTLS. Aucun binaire ne s'execute sur le noeud que Talos n'ait pas prevu.

---

## Upgrade Talos sans downtime

```bash
# Upgrade un worker (drain + reboot + rejoin automatique)
talosctl upgrade --nodes <ingress-ip> \
  --image ghcr.io/siderolabs/installer:v1.9.0

# Upgrade le controlplane en dernier
talosctl upgrade --nodes <kube-1-ip> \
  --image ghcr.io/siderolabs/installer:v1.9.0
```

Demo parlante en soutenance : "Je fais un upgrade d'OS sans downtime. Qui peut faire ca avec Ubuntu + Ansible en 1 commande ?"

---

## Question de verification

> 1. Pourquoi `cluster.network.cni.name = "none"` dans la machine config ?
> 2. Pourquoi Talos n'a pas besoin de user_data / cloud-init ?
> 3. Si un attaquant arrive a obtenir ton fichier `talosconfig`, que peut-il faire ? Comment s'en proteger ?

(Reponses : 1. Pour laisser Cilium gerer le CNI a la place de Flannel par defaut. 2. La config est poussee apres le boot via l'API Talos, pas au boot. 3. Il peut tout faire sur les noeuds -> garder `talosconfig` dans un coffre-fort GitLab variable / vault, jamais dans le repo.)
