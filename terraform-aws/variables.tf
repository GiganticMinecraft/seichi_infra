variable "aws_alert_discord_webhook_url" {
  description = "AWS の警報を送る Discord の webhook の URL（infra-alert チャンネルの AWS 専用のもの）"
  type        = string
  sensitive   = true
}

variable "admin_permission_set_name" {
  description = "緊急時に人が使う IAM Identity Center の許可セットの名前。この許可セットのロールは state のバケットと KMS の鍵から締め出さない"
  type        = string
  default     = "AdministratorAccess"
}
