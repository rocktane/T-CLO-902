# === Configuration AWS ===

variable "region" {
  description = "Région AWS"
  type        = string
  default     = "eu-west-1" # Irlande (la plus proche avec bon free tier)
}

variable "use_localstack" {
  description = "true = mode dev (LocalStack), false = mode prod (AWS réel)"
  type        = bool
  default     = false
}

# === Configuration des VMs ===

variable "ssh_public_key_path" {
  description = "Chemin vers la clé SSH publique pour accéder aux VMs"
  type        = string
  default     = "~/.ssh/kubequest.pub"
}

# t2.medium : 2 vCPU + 4 Go RAM (~$34/mois par instance)
# Nécessaire pour faire tourner Talos + Kubernetes + les pods confortablement
variable "instance_type" {
  description = "Type d'instance EC2"
  type        = string
  default     = "t2.medium"
}

variable "vm_config" {
  description = "Configuration des 4 VMs du cluster"
  type = map(object({
    display_name = string
  }))
  default = {
    kube-1 = {
      display_name = "kube-1"
    }
    kube-2 = {
      display_name = "kube-2"
    }
    ingress = {
      display_name = "ingress"
    }
    monitoring = {
      display_name = "monitoring"
    }
  }
}
