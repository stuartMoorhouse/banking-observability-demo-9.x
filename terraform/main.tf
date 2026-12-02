terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    ec = {
      source  = "elastic/ec"
      version = "~> 0.15"
    }
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.2"
    }
    elasticstack = {
      source  = "elastic/elasticstack"
      version = ">= 0.11"
    }
  }
}

provider "aws" {
  region  = var.region
  profile = var.aws_profile

  # Org SCP denies ec2:RunInstances unless division, org, team and project tags are present.
  default_tags {
    tags = var.aws_tags
  }
}

# Auth via EC_API_KEY environment variable
provider "ec" {}
