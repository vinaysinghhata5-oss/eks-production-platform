# In-cluster platform components live in a separate stack from the cluster itself.
# Reason: the helm/kubernetes providers need a running cluster to configure, and
# mixing them into the cluster stack causes "unknown provider config" failures on
# first create and on cluster replacement. Separate state = separate blast radius.
terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.38"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }

  backend "s3" {}
}
