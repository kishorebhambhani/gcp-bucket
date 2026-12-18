provider "google" {
  project = var.project_id
  region  = var.region
}

resource "google_storage_bucket" "demo" {
  name                        = "${var.project_id}-demo-bucket"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true # fine for learning; remove for real data

  versioning {
    enabled = true
  }

  labels = {
    env     = "learning"
    managed = "terraform"
  }
}

output "bucket_url" {
  value = google_storage_bucket.demo.url
}