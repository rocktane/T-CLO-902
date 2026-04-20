terraform {
  required_version = ">= 1.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# --- Mode LocalStack (dev) vs AWS réel (prod) ---
# Contrôlé par la variable "use_localstack" :
#   terraform apply -var="use_localstack=true"   → LocalStack
#   terraform apply                               → AWS réel

provider "aws" {
  region     = var.region
  access_key = var.use_localstack ? "test" : null
  secret_key = var.use_localstack ? "test" : null

  # Endpoints LocalStack : redirige les appels AWS vers localhost
  dynamic "endpoints" {
    for_each = var.use_localstack ? [1] : []
    content {
      ec2 = "http://localhost:4566"
      s3  = "http://localhost:4566"
      iam = "http://localhost:4566"
      sts = "http://localhost:4566"
    }
  }

  # LocalStack ne vérifie pas les credentials ni les métadonnées
  skip_credentials_validation = var.use_localstack
  skip_metadata_api_check     = var.use_localstack
  skip_requesting_account_id  = var.use_localstack
}
