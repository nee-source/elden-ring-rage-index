variable "project_id" {
  description = "Your GCP project id"
  type        = string
}

variable "credentials_file" {
  description = "Path to the service account JSON key (keep it outside the repo)"
  type        = string
}

variable "region" {
  description = "Location of the bucket and the dataset"
  type        = string
  default     = "europe-west6" # Zurich
}

variable "dataset_id" {
  description = "BigQuery dataset name"
  type        = string
  default     = "rage_index"
}

variable "bucket_name" {
  description = "Lake bucket name; leave empty for <project_id>-rage-lake (bucket names are global)"
  type        = string
  default     = null
}
