# Creating the Secrets in AWS Secrets Manager

resource "random_password" "postgres_password" {
  length           = 20
  special          = true
  override_special = "-_."
}

resource "random_password" "jwt_secret" {
  length  = 32
  special = false
}

resource "random_password" "grafana_admin_password" {
  length  = 24
  special = false
}

resource "aws_secretsmanager_secret" "kubernetes_secrets" {
  name                    = "${var.environment}-kubernetes-secrets"
  recovery_window_in_days = var.recovery_window_in_days
}

data "aws_region" "current" {}

resource "aws_secretsmanager_secret_version" "kubernetes_secret_version" {
  secret_id = aws_secretsmanager_secret.kubernetes_secrets.id
  secret_string = jsonencode({
    "postgres-user"            = var.postgres_user
    "postgres-db"              = var.postgres_db
    "postgres-password"        = random_password.postgres_password.result
    "postgres-snapshot-bucket" = "${var.environment}-${var.s3_postgresql_snapshot_bucket_name}"
    "database-url"             = "postgres://${var.postgres_user}:${random_password.postgres_password.result}@postgres.postgres.svc.cluster.local:5432/${var.postgres_db}?sslmode=disable"
    "sqs-queue-url"            = var.worker_queue_url
    "aws-region"               = data.aws_region.current.region
    "jwt-secret"               = random_password.jwt_secret.result
    "grafana-admin-user"       = "admin"
    "grafana-admin-password"   = random_password.grafana_admin_password.result
  })
}