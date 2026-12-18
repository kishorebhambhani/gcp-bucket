terraform {
  required_version = ">= 1.5"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }

  backend "gcs" {
    bucket = "tf-learning-bucket-518122-tfstate"   # <-- your STATE_BUCKET
    prefix = "terraform/state"
  }
}