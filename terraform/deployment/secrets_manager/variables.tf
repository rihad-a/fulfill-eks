# General Variables

variable "environment" {
  description = "The environment name (e.g., dev, staging, prod)"
  type        = string
}

# Secrets Manager Variables

variable "s3_postgresql_snapshot_bucket_name" {
  description = "The name of the S3 bucket for PostgreSQL snapshots"
  type        = string
}

variable "postgres_user" {
  description = "The name of the PostgreSQL user"
  type        = string
}

variable "postgres_db" {
  description = "The name of the PostgreSQL database"
  type        = string
}

variable "recovery_window_in_days" {
  description = "The number of days before the secret is deleted"
  type        = number
}

# Module Variables

variable "worker_queue_url" {
  description = "The URL of the SQS worker queue"
  type        = string
}