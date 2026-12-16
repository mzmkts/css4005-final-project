terraform {
  required_version = ">= 1.6"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  # Remote, versioned, locked state in GCS. The bucket is created once by hand
  # (see docs/DEPLOY.md, step 1), because Terraform cannot create its own backend.
  backend "gcs" {
    bucket = "ci-s23069584-6519-tfstate"
    prefix = "platform"
  }
}

provider "google" {
  project               = var.project_id
  region                = var.region
  user_project_override = true # needed by the Billing Budgets API
  billing_project       = var.project_id
}
