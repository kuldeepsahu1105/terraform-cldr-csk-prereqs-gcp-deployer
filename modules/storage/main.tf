locals {
  default_bucket_name_candidate = "${var.project_id}-${var.prefix}-artifacts"
  default_bucket_name = (
    length(local.default_bucket_name_candidate) <= 63
    ? local.default_bucket_name_candidate
    : "${trim(substr(local.default_bucket_name_candidate, 0, 54), "-")}-${substr(sha256(local.default_bucket_name_candidate), 0, 8)}"
  )
  effective_bucket_name = coalesce(var.bucket_name, local.default_bucket_name)
}

resource "google_storage_bucket" "this" {
  project                     = var.project_id
  name                        = local.effective_bucket_name
  location                    = var.region
  storage_class               = "STANDARD"
  force_destroy               = var.force_destroy
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  labels                      = var.labels

  versioning {
    enabled = true
  }

  dynamic "retention_policy" {
    for_each = var.retention_days == null ? [] : [var.retention_days]
    content {
      retention_period = retention_policy.value * 86400
    }
  }

  lifecycle_rule {
    condition {
      num_newer_versions = 3
    }
    action {
      type = "Delete"
    }
  }
}

resource "google_storage_bucket_iam_member" "service_account" {
  bucket = google_storage_bucket.this.name
  # This bucket-scoped role includes storage.multipartUploads create, abort,
  # list, and listParts; list is the GCS equivalent of s3:ListBucketMultipartUploads.
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${var.service_account}"
}
