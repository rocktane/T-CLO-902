# === Outputs ===
# Mêmes infos que pour OCI : les adresses IP de chaque VM.

output "vm_public_ips" {
  description = "Adresses IP publiques des VMs"
  value = {
    for name, vm in aws_instance.vms :
    name => vm.public_ip
  }
}

output "vm_private_ips" {
  description = "Adresses IP privees des VMs (pour la communication interne)"
  value = {
    for name, vm in aws_instance.vms :
    name => vm.private_ip
  }
}
