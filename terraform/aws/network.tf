# === VPC (Virtual Private Cloud) ===
# Équivalent du VCN chez OCI : le "terrain clôturé" où vivent toutes nos VMs.

resource "aws_vpc" "kubequest" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "kubequest-vpc"
  }
}

# === Internet Gateway ===
# La "porte d'entrée" vers Internet (identique au concept OCI).

resource "aws_internet_gateway" "kubequest" {
  vpc_id = aws_vpc.kubequest.id

  tags = {
    Name = "kubequest-igw"
  }
}

# === Route Table ===
# Les "panneaux de signalisation" : tout le trafic vers Internet passe par l'IGW.

resource "aws_route_table" "kubequest" {
  vpc_id = aws_vpc.kubequest.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.kubequest.id
  }

  tags = {
    Name = "kubequest-rt"
  }
}

# === Subnet ===
# La "parcelle" dans le VPC. On prend la première AZ disponible.

data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_subnet" "kubequest" {
  vpc_id                  = aws_vpc.kubequest.id
  cidr_block              = "10.0.0.0/24"
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true

  tags = {
    Name = "kubequest-subnet"
  }
}

# Association du subnet à la route table
resource "aws_route_table_association" "kubequest" {
  subnet_id      = aws_subnet.kubequest.id
  route_table_id = aws_route_table.kubequest.id
}

# === Security Group ===
# Équivalent de la Security List chez OCI : les mêmes règles firewall.

resource "aws_security_group" "kubequest" {
  name        = "kubequest-sg"
  description = "Regles firewall pour le cluster KubeQuest"
  vpc_id      = aws_vpc.kubequest.id

  # --- Trafic sortant : tout autoriser ---
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Autoriser tout le trafic sortant"
  }

  # --- Trafic entrant ---

  # SSH (port 22)
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    description = "SSH"
  }

  # HTTP (port 80)
  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    description = "HTTP"
  }

  # HTTPS (port 443)
  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    description = "HTTPS"
  }

  # API Kubernetes (port 6443)
  ingress {
    from_port   = 6443
    to_port     = 6443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Kubernetes API"
  }

  # Trafic interne au subnet
  ingress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["10.0.0.0/24"]
    description = "Trafic interne au subnet"
  }

  # ICMP (ping)
  ingress {
    from_port   = -1
    to_port     = -1
    protocol    = "icmp"
    cidr_blocks = ["0.0.0.0/0"]
    description = "ICMP (ping)"
  }

  tags = {
    Name = "kubequest-sg"
  }
}
