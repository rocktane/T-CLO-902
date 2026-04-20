# === Image Ubuntu 22.04 ===
# On cherche la dernière AMI Ubuntu 22.04 officielle (Canonical).
# Équivalent du data "oci_core_images" chez OCI.

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical (éditeur officiel d'Ubuntu)

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# === Clé SSH ===
# On importe ta clé publique dans AWS pour pouvoir se connecter aux VMs.
# Chez OCI c'était dans metadata, ici c'est une ressource séparée.

resource "aws_key_pair" "kubequest" {
  key_name   = "kubequest-key"
  public_key = file(var.ssh_public_key_path)
}

# === Les 4 VMs (EC2 Instances) ===
# Même logique que chez OCI : une boucle for_each sur vm_config.

resource "aws_instance" "vms" {
  for_each = var.vm_config

  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.kubequest.id
  vpc_security_group_ids = [aws_security_group.kubequest.id]
  key_name               = aws_key_pair.kubequest.key_name

  root_block_device {
    volume_size = 30 # Go (free tier = 30 Go max par volume EBS)
    volume_type = "gp3"
  }

  tags = {
    Name = each.value.display_name
  }
}
