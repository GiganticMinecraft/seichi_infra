terraform {
  required_version = ">= 1.14.4"

  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.0"
    }
    github = {
      source  = "integrations/github"
      version = "6.13.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "3.9.1"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "3.3.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "3.6.0"
    }
  }

  # state は AWS の S3 に置く（バケット・KMS の鍵・IAM ロールは ../terraform-aws で管理）。
  # GitHub Actions は OIDC で seichi-infra-tfstate-seichi-infra-{plan,apply} のロールを引き受けて読み書きする
  backend "s3" {
    bucket       = "giganticminecraft-seichi-infra-tfstate"
    key          = "seichi_infra/terraform.tfstate"
    region       = "ap-northeast-1"
    encrypt      = true
    kms_key_id   = "alias/seichi-infra-tfstate"
    use_lockfile = true
  }
}

locals {
  # NOTE: account_idとzone_idは非シークレット
  # https://github.com/cloudflare/wrangler-legacy/issues/209#issuecomment-541654484
  cloudflare_account_id = "9e9e88e2b19878c4a911c3c8a715a168"
  cloudflare_zone_id    = "77c10fdfa7c65de4d14903ed8879ebcb"
  root_domain           = "seichi.click"
  github_org_name       = "GiganticMinecraft"
}

#region cloudflare provider

variable "cloudflare_email" {
  description = "email used for Cloudflare API authentication"
  type        = string
  sensitive   = true
}

variable "cloudflare_api_key" {
  description = "API key used for Cloudflare API authentication"
  type        = string
  sensitive   = true
}

provider "cloudflare" {
  email   = var.cloudflare_email
  api_key = var.cloudflare_api_key
}

#endregion

#region cloudflare-github integration settings

variable "github_cloudflare_oauth_client_id" {
  description = "Client ID of Cloudflare as seens as an OAuth App on GitHub"
  type        = string
  sensitive   = true
}

variable "github_cloudflare_oauth_client_secret" {
  description = "Client secret of Cloudflare as seens as an OAuth App on GitHub"
  type        = string
  sensitive   = true
}

#endregion

#region terraform-github integration settings

variable "terraform_github_app_id" {
  description = "App ID of the GitHub App used for Terraform automation"
  type        = string
  sensitive   = true
}

# Found at
# https://github.com/organizations/GiganticMinecraft/settings/installations/:installation_id
variable "terraform_github_app_installation_id" {
  description = "Client installation ID of the GitHub App used for Terraform automation"
  type        = string
  sensitive   = true
}

variable "terraform_github_app_pem" {
  description = "Client private key of the GitHub App used for Terraform automation"
  type        = string
  sensitive   = true
}

provider "github" {
  owner = local.github_org_name
  app_auth {
    id              = var.terraform_github_app_id
    installation_id = var.terraform_github_app_installation_id
    pem_file        = var.terraform_github_app_pem
  }
}

#endregion

#region on-premise k8s access configuration

variable "onp_k8s_server_url" {
  description = "URL at which k8s server is exposed"
  type        = string
  sensitive   = true
}

variable "onp_k8s_kubeconfig" {
  description = "On-premise cluster's kubeconfig.yaml content"
  type        = string
  sensitive   = true
}

# オンプレクラスタの kubeconfig.yaml は、cluster CA certificate、client certificate、client keyをそれぞれ
#  - clusters[?].cluster.certificate-authority-data に
#  - users[?].user.client-certificate-data に
#  - users[?].user.client-key-data に
# base64で保持している。

locals {
  onp_kubernetes_cluster_ca_certificate = base64decode(yamldecode(var.onp_k8s_kubeconfig).clusters[0].cluster.certificate-authority-data)
  onp_kubernetes_client_certificate     = base64decode(yamldecode(var.onp_k8s_kubeconfig).users[0].user.client-certificate-data)
  onp_kubernetes_client_key             = base64decode(yamldecode(var.onp_k8s_kubeconfig).users[0].user.client-key-data)
}

provider "kubernetes" {
  host                   = var.onp_k8s_server_url
  cluster_ca_certificate = local.onp_kubernetes_cluster_ca_certificate
  client_certificate     = local.onp_kubernetes_client_certificate
  client_key             = local.onp_kubernetes_client_key
}

provider "helm" {
  kubernetes = {
    host                   = var.onp_k8s_server_url
    cluster_ca_certificate = local.onp_kubernetes_cluster_ca_certificate
    client_certificate     = local.onp_kubernetes_client_certificate
    client_key             = local.onp_kubernetes_client_key
  }
}

#endregion

#region on-premise ArgoCD to GitHub integration

variable "onp_k8s_argocd_github_oauth_app_secret" {
  description = "The OAuth app secret for ArgoCD-GitHub integration on On-Premise Kubernetes cluster"
  type        = string
  sensitive   = true
}

variable "onp_k8s_argocd_applicationset_controller_github_app_id" {
  description = "App ID of the GitHub App used to avoid GitHub rate limit on the ApplicationSet Controller"
  type        = string
  sensitive   = true
}

# Found at
# https://github.com/organizations/GiganticMinecraft/settings/installations/:installation_id
variable "onp_k8s_argocd_applicationset_controller_github_app_installation_id" {
  description = "Client installation ID of the GitHub App used to avoid GitHub rate limit on the ApplicationSet Controller"
  type        = string
  sensitive   = true
}

variable "onp_k8s_argocd_applicationset_controller_github_app_pem" {
  description = "Client private key of the GitHub App used to avoid GitHub rate limit on the ApplicationSet Controller"
  type        = string
  sensitive   = true
}

variable "onp_k8s_argo_workflows_sso_client_secret" {
  description = "Client Secret of Argo Workflows SSO on ArgoCD dex"
  type        = string
  sensitive   = true
}

#endregion

#region on-premise kubechecks GitHub App integration

variable "onp_k8s_kubechecks_github_app_id" {
  description = "App ID of the GitHub App used by kubechecks"
  type        = string
  sensitive   = true
}

# Found at
# https://github.com/organizations/GiganticMinecraft/settings/installations/:installation_id
variable "onp_k8s_kubechecks_github_app_installation_id" {
  description = "Installation ID of the GitHub App used by kubechecks"
  type        = string
  sensitive   = true
}

variable "onp_k8s_kubechecks_github_app_pem" {
  description = "Private key of the GitHub App used by kubechecks"
  type        = string
  sensitive   = true
}

variable "onp_k8s_kubechecks_argocd_api_token" {
  description = "ArgoCD API token for the kubechecks account"
  type        = string
  sensitive   = true
  default     = ""
}

#endregion

#region on-premise Grafana to GitHub integration

variable "onp_k8s_grafana_github_oauth_app_id" {
  description = "The OAuth app id for Grafana-GitHub integration on On-Premise Kubernetes cluster"
  type        = string
  sensitive   = true
}

variable "onp_k8s_grafana_github_oauth_app_secret" {
  description = "The OAuth app secret for Grafana-GitHub integration on On-Premise Kubernetes cluster"
  type        = string
  sensitive   = true
}

#endregion

#region on-premise Synology CSI Driver Secret

variable "onp_k8s_synology_csi_config" {
  description = "Synology CSI Driver Token for On-Premise Kubernetes Cluster"
  type        = string
  sensitive   = true
}

#endregion

#region on-premise democratic-csi (sc-truenas-03) Driver Secret

variable "onp_k8s_democratic_csi_sc_truenas_03_driver_config" {
  description = "democratic-csi driver config for sc-truenas-03 (TrueNAS Scale at 192.168.16.234)"
  type        = string
  sensitive   = true
}

#endregion

#region on-premise Cloudflared tunnel secret

# オンプレ k8s で走る cloudflared の認証情報。
# cloudflared login で得られる .pem ファイルの中身を設定してください。 
#
# 2022/06/01 現在、適切な権限を持った Cloduflare ユーザーが
# https://dash.cloudflare.com/argotunnel にアクセスして seichi-network を対象に認証することでも .pem が得られます。
variable "onp_k8s_cloudflared_tunnel_credential" {
  description = "Cloudflared tunnel credential for On-Premise Kubernetes Cluster"
  type        = string
  sensitive   = true
}

#endregion

#region on-premise Garage (S3-compatible object storage)

variable "garage_loki_access_key_id" {
  description = "Garage access key ID for Loki"
  type        = string
  sensitive   = true
}

variable "garage_loki_secret_access_key" {
  description = "Garage secret access key for Loki"
  type        = string
  sensitive   = true
}

variable "garage_thanos_access_key_id" {
  description = "Garage access key ID for Thanos"
  type        = string
  sensitive   = true
}

variable "garage_thanos_secret_access_key" {
  description = "Garage secret access key for Thanos"
  type        = string
  sensitive   = true
}

variable "garage_pyroscope_access_key_id" {
  description = "Garage access key ID for Pyroscope (v2 object storage backend)"
  type        = string
  sensitive   = true
}

variable "garage_pyroscope_secret_access_key" {
  description = "Garage secret access key for Pyroscope (v2 object storage backend)"
  type        = string
  sensitive   = true
}

variable "garage_seichi_minecraft_access_key_id" {
  description = "Garage access key ID for seichi-minecraft (plugins, backups, worlds)"
  type        = string
  sensitive   = true
}

variable "garage_seichi_minecraft_secret_access_key" {
  description = "Garage secret access key for seichi-minecraft"
  type        = string
  sensitive   = true
}

variable "garage_backup_access_key_id" {
  description = "Garage access key ID for PBS backup (requires access to all buckets)"
  type        = string
  sensitive   = true
}

variable "garage_backup_secret_access_key" {
  description = "Garage secret access key for PBS backup"
  type        = string
  sensitive   = true
}

variable "garage_restore_access_key_id" {
  description = "Garage access key ID for restoring from PBS (requires write access to the backed up buckets)"
  type        = string
  sensitive   = true
}

variable "garage_restore_secret_access_key" {
  description = "Garage secret access key for restoring from PBS"
  type        = string
  sensitive   = true
}

#endregion

#region Garage Admin Console secrets

variable "garage_admin_github_client_id" {
  description = "GitHub OAuth Client ID for Garage Admin Console"
  type        = string
  sensitive   = true
}

variable "garage_admin_github_client_secret" {
  description = "GitHub OAuth Client Secret for Garage Admin Console"
  type        = string
  sensitive   = true
}

variable "garage_admin_session_secret" {
  description = "Session cookie encryption key for Garage Admin Console"
  type        = string
  sensitive   = true
}

variable "garage_admin_api_token" {
  description = "Garage Admin API bearer token for Garage Admin Console"
  type        = string
  sensitive   = true
}

variable "garage_admin_s3_access_key_id" {
  description = "Garage S3 access key ID for Garage Admin Console (object browse/upload/download)"
  type        = string
  sensitive   = true
}

variable "garage_admin_s3_secret_access_key" {
  description = "Garage S3 secret access key for Garage Admin Console"
  type        = string
  sensitive   = true
}

#endregion

#region seichi-debug-minecraft secrets

variable "minecraft__debug_s1_seichiassist_webhook_url" {
  description = "Webhook URL for SeichiAssist on s1 server in debug env"
  type        = string
  sensitive   = true
}

variable "minecraft__debug_s2_seichiassist_webhook_url" {
  description = "Webhook URL for SeichiAssist on s2 server in debug env"
  type        = string
  sensitive   = true
}

variable "seichiassist_downloader_develop_release_notify_webhook_url" {
  description = "Webhook URL for develop release notifications from seichiassist-downloader workflow"
  type        = string
  sensitive   = true
}

variable "seichiassist_downloader_master_release_notify_webhook_url" {
  description = "Webhook URL for master release notifications from seichiassist-downloader workflow"
  type        = string
  sensitive   = true
}

variable "backup_failure_notify_webhook_url" {
  description = "Webhook URL for failure notifications from backup workflows"
  type        = string
  sensitive   = true
}

variable "portal_alert_discord_webhook_url" {
  description = "Discord webhook URL used by Alertmanager receiver discord-portal (notify=discord + team=portal alerts)"
  type        = string
  sensitive   = true
}

variable "infra_alert_discord_webhook_url" {
  description = "Discord webhook URL used by Alertmanager receiver discord-infra (notify=discord alerts without team=portal)"
  type        = string
  sensitive   = true
}

#endregion

#region on-premise minecraft config secrets

variable "minecraft__discordsrv_bot_token" {
  description = "DiscordSRV bot token"
  type        = string
  sensitive   = true
}

variable "minecraft__gt_seichi_discordsrv_bot_token" {
  description = "DiscordSRV bot token for GT Seichi"
  type        = string
  sensitive   = true
}

variable "minecraft__prod_one_day_to_reset__morning_glory_seed_webhook_url" {
  description = "Webhook URL for MorningGlorySeeds on one-day-to-reset server in production env"
  type        = string
  sensitive   = true
}

variable "minecraft__prod_kagawa__morning_glory_seed_webhook_url" {
  description = "Webhook URL for MorningGlorySeeds on kagawa server in production env"
  type        = string
  sensitive   = true
}

variable "minecraft__prod_game_db__password" {
  description = "Password set to the production game database"
  type        = string
  sensitive   = true
}

variable "minecraft__prod_s1_seichiassist_webhook_url" {
  description = "Webhook URL for SeichiAssist on s1 server in production env"
  type        = string
  sensitive   = true
}

variable "minecraft__prod_s2_seichiassist_webhook_url" {
  description = "Webhook URL for SeichiAssist on s2 server in production env"
  type        = string
  sensitive   = true
}

variable "minecraft__prod_s3_seichiassist_webhook_url" {
  description = "Webhook URL for SeichiAssist on s3 server in production env"
  type        = string
  sensitive   = true
}

variable "minecraft__prod_s5_seichiassist_webhook_url" {
  description = "Webhook URL for SeichiAssist on s5 server in production env"
  type        = string
  sensitive   = true
}

variable "minecraft__prod_s7_seichiassist_webhook_url" {
  description = "Webhook URL for SeichiAssist on s7 server in production env"
  type        = string
  sensitive   = true
}

variable "minecraft__prod_votelistener_default_token" {
  description = "votelistener default token"
  type        = string
  sensitive   = true
}

#endregion

#region lobby server secrets

variable "minecraft__prod_lobby_anti_proxy_api_key" {
  description = "Anti Proxy API Key"
  type        = string
  sensitive   = true
}

#endregion

#region on-premise discord bot secrets

variable "discord_bot__idea_reaction__discord_token" {
  description = "Token set to the production idea-reaction"
  type        = string
  sensitive   = true
}

variable "discord_bot__idea_reaction__redmine_api_key" {
  description = "Redmine API Key set to the production idea-reaction"
  type        = string
  sensitive   = true
}

variable "discord_bot__babyrite__discord_token" {
  description = "Token set to the production babyrite"
  type        = string
  sensitive   = true
}

#endregion

#region TrueNAS Exporter

variable "truenas_exporter_api_key" {
  description = "TrueNAS REST API key for the Prometheus exporter"
  type        = string
  sensitive   = true
}

#endregion

# region ArgoCD backup-workflow account token

variable "argocd_backup_workflow_auth_token" {
  description = "ArgoCD auth token for the backup-workflow account, used to sync apps after backup"
  type        = string
  sensitive   = true
}

# endregion

# region env variables for ArgoEvents

variable "argo_events_github_access_token" {
  description = "ArgoEvents GitHub access token"
  type        = string
  sensitive   = true
}

# endregion

# region env variables for proxmox-backup-client

variable "proxmox_backup_client__user" {
  description = "proxmox-backup-client user name"
  type        = string
  sensitive   = true
}

variable "proxmox_backup_client__host" {
  description = "proxmox-backup-client host"
  type        = string
  sensitive   = true
}

variable "proxmox_backup_client__datastore" {
  description = "proxmox-backup-client datastore"
  type        = string
  sensitive   = true
}

variable "proxmox_backup_client__password" {
  description = "proxmox-backup-client password"
  type        = string
  sensitive   = true
}

variable "proxmox_backup_client__fingerprint" {
  description = "proxmox-backup-client fingerprint at target server"
  type        = string
  sensitive   = true
}

# endregion

#region meilisearch secrets

variable "meilisearch__master_key" {
  description = "Meilisearch master key for seichi-portal-meilisearch"
  type        = string
  sensitive   = true
}

#endregion

#region seichi-portal-backend secrets

variable "seichi_portal_backend__discord_bot_token" {
  description = "Discord bot token for seichi-portal-backend"
  type        = string
  sensitive   = true
}

#endregion

#region seichi-portal-frontend secrets

variable "seichi_portal_frontend__ms_app_client_id" {
  description = "Microsoft Entra ID application client ID for seichi-portal-frontend"
  type        = string
  sensitive   = true
}

variable "seichi_portal_frontend__discord_client_id" {
  description = "Discord application client ID for seichi-portal-frontend"
  type        = string
  sensitive   = true
}

variable "seichi_portal_frontend__discord_client_secret" {
  description = "Discord application client secret for seichi-portal-frontend"
  type        = string
  sensitive   = true
}

#endregion

#region tailscale-approval-bot secrets

variable "tailscale_approval_bot__tailnet" {
  description = "Tailscale tailnet name for approval bot"
  type        = string
  sensitive   = true
}

variable "tailscale_approval_bot__api_key" {
  description = "Tailscale API key for approval bot"
  type        = string
  sensitive   = true
}

variable "tailscale_approval_bot__discord_bot_token" {
  description = "Discord bot token for approval bot"
  type        = string
  sensitive   = true
}

variable "tailscale_approval_bot__discord_guild_id" {
  description = "Discord guild ID for approval bot"
  type        = string
  sensitive   = true
}

variable "tailscale_approval_bot__discord_channel_id" {
  description = "Discord channel ID for approval bot notifications"
  type        = string
  sensitive   = true
}

#endregion
