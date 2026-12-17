terraform {
  required_version = ">= 1.14.4"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.75.0"
    }
  }

  # このディレクトリ自身の state も、ここで作るバケットに置く。
  # バケットができる前の初回だけはローカルの state で apply する（README.md を参照）。
  backend "s3" {
    bucket       = "giganticminecraft-seichi-infra-tfstate"
    key          = "bootstrap/terraform.tfstate"
    region       = "ap-northeast-1"
    encrypt      = true
    kms_key_id   = "alias/seichi-infra-tfstate"
    use_lockfile = true
  }
}

provider "aws" {
  region = "ap-northeast-1"

  default_tags {
    tags = local.default_tags
  }
}

# IAM・サインインのイベントは us-east-1 の EventBridge に届くので、その通知のためだけに使う
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = local.default_tags
  }
}

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id

  default_tags = {
    ManagedBy  = "terraform"
    Repository = "GiganticMinecraft/seichi_infra"
    Stack      = "terraform-aws"
  }

  # このスタックが作る IAM のロールとポリシーは、すべてこの接頭辞で始める。
  # 土台 apply 用のロールが作成・変更できるのは、この接頭辞のものだけ
  name_prefix = "seichi-infra-"

  state_bucket_name = "giganticminecraft-seichi-infra-tfstate"
  audit_bucket_name = "giganticminecraft-seichi-infra-audit"

  # state のキー。ロールごとに読み書きできるキーを分ける
  state_keys = {
    seichi_infra = "seichi_infra/terraform.tfstate"
    teams        = "teams/terraform.tfstate"
    bootstrap    = "bootstrap/terraform.tfstate"
  }

  # 緊急時に人が使う管理者。バケットや KMS の鍵のポリシーで締め出さないようにする
  admin_principal_arns = [
    "arn:aws:iam::${local.account_id}:root",
    "arn:aws:iam::${local.account_id}:role/aws-reserved/sso.amazonaws.com/*AWSReservedSSO_${var.admin_permission_set_name}_*",
  ]
}
