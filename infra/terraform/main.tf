# Cloud resources for the final milestone: one GCS bucket (the lake for raw
# API responses) and one BigQuery dataset (staging + marts).
# Usage: see README, "Setup and run".

terraform {
  required_version = ">= 1.6"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }
}

provider "google" {
  project     = var.project_id
  region      = var.region
  credentials = file(var.credentials_file)
}

# Lake: untouched API responses, one object per page / snapshot file.
resource "google_storage_bucket" "lake" {
  name                        = coalesce(var.bucket_name, "${var.project_id}-rage-lake")
  location                    = var.region
  uniform_bucket_level_access = true
  # lets `terraform destroy` remove the bucket even when it still holds files
  force_destroy = true
}

# Warehouse: staging and mart tables live in one dataset, told apart by prefix.
resource "google_bigquery_dataset" "rage" {
  dataset_id = var.dataset_id
  location   = var.region
  # lets `terraform destroy` remove the dataset even when it still has tables
  delete_contents_on_destroy = true
}

# --- tables that point at the lake -------------------------------------------
# External tables read the JSON files in the bucket directly, so BigQuery
# always sees exactly what is in the lake. The SQL in sql/bigquery/ turns them
# into native, partitioned tables.

# grain: one row per review per fetched page (the same review appears again
# each time a run fetches it; stg_reviews keeps the newest version)
resource "google_bigquery_table" "ext_reviews" {
  dataset_id          = google_bigquery_dataset.rage.dataset_id
  table_id            = "ext_reviews"
  deletion_protection = false

  external_data_configuration {
    source_format         = "NEWLINE_DELIMITED_JSON"
    source_uris           = ["gs://${google_storage_bucket.lake.name}/reviews/*"]
    autodetect            = false
    ignore_unknown_values = true # Steam sends ~25 fields; we read only these
    schema = jsonencode([
      { name = "recommendationid", type = "STRING" },
      { name = "language", type = "STRING" },
      { name = "review", type = "STRING" },
      { name = "timestamp_created", type = "INT64" },
      { name = "timestamp_updated", type = "INT64" },
      { name = "voted_up", type = "BOOL" },
      { name = "author", type = "RECORD", fields = [
        { name = "playtime_at_review", type = "INT64" },
      ] },
    ])
  }
}

# grain: one row per snapshot day (the whole API response of that day)
resource "google_bigquery_table" "ext_achievement_snapshots" {
  dataset_id          = google_bigquery_dataset.rage.dataset_id
  table_id            = "ext_achievement_snapshots"
  deletion_protection = false

  external_data_configuration {
    source_format         = "NEWLINE_DELIMITED_JSON"
    source_uris           = ["gs://${google_storage_bucket.lake.name}/achievements/*"]
    autodetect            = false
    ignore_unknown_values = true
    schema = jsonencode([
      { name = "snapshot_date", type = "DATE" },
      { name = "fetched_at", type = "STRING" },
      { name = "response", type = "RECORD", fields = [
        { name = "achievementpercentages", type = "RECORD", fields = [
          { name = "achievements", type = "RECORD", mode = "REPEATED", fields = [
            { name = "name", type = "STRING" },
            { name = "percent", type = "STRING" }, # Steam sends it as text ("74.9")
          ] },
        ] },
      ] },
    ])
  }
}

# grain: one row per ingestion run (written by the ingestion modules at the end of a run)
resource "google_bigquery_table" "ingestion_runs" {
  dataset_id          = google_bigquery_dataset.rage.dataset_id
  table_id            = "ingestion_runs"
  deletion_protection = false

  schema = jsonencode([
    { name = "run_id", type = "STRING", mode = "REQUIRED" },
    { name = "source", type = "STRING", mode = "REQUIRED" },
    { name = "started_at", type = "TIMESTAMP", mode = "REQUIRED" },
    { name = "finished_at", type = "TIMESTAMP" },
    { name = "status", type = "STRING", mode = "REQUIRED" }, # success | partial | failed
    { name = "mark_from", type = "INT64" },                  # reviews: only updated after this (unix)
    { name = "high_water_mark", type = "INT64" },            # reviews: newest timestamp_updated seen
    { name = "files_written", type = "INT64" },
    { name = "rows_fetched", type = "INT64" },
    { name = "gcs_prefix", type = "STRING" },
    { name = "note", type = "STRING" },
  ])
}
