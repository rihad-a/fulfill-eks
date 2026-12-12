# Outputs to be used by other modules

output "kubernetes_secret_arn" {
  value = aws_secretsmanager_secret.kubernetes_secrets.arn
}