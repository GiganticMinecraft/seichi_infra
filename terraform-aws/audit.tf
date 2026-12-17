locals {
  trail_name = "${local.name_prefix}audit"
  trail_arn  = "arn:aws:cloudtrail:ap-northeast-1:${local.account_id}:trail/${local.trail_name}"
}

#region CloudTrail

# 管理イベントはすべてのリージョンで記録する（IAM などのグローバルなイベントも含む）。
# データイベントは state のバケットのオブジェクトだけ記録し、誰がいつ state を読み書きしたかを残す
resource "aws_cloudtrail" "audit" {
  name                          = local.trail_name
  s3_bucket_name                = aws_s3_bucket.audit.id
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true

  advanced_event_selector {
    name = "management-events"

    field_selector {
      field  = "eventCategory"
      equals = ["Management"]
    }
  }

  advanced_event_selector {
    name = "tfstate-object-events"

    field_selector {
      field  = "eventCategory"
      equals = ["Data"]
    }

    field_selector {
      field  = "resources.type"
      equals = ["AWS::S3::Object"]
    }

    field_selector {
      field       = "resources.ARN"
      starts_with = ["${aws_s3_bucket.tfstate.arn}/"]
    }
  }

  depends_on = [aws_s3_bucket_policy.audit]
}

#endregion

#region Discord への通知の送り先（リージョンごとに作る）

# Discord の webhook は認証が要らないが、connection には認証の設定が必須なのでダミーのヘッダーを入れる
resource "aws_cloudwatch_event_connection" "discord" {
  name               = "${local.name_prefix}discord"
  authorization_type = "API_KEY"

  auth_parameters {
    api_key {
      key   = "X-Seichi-Infra-Unused"
      value = "unused"
    }
  }
}

resource "aws_cloudwatch_event_api_destination" "discord" {
  name                             = "${local.name_prefix}discord"
  connection_arn                   = aws_cloudwatch_event_connection.discord.arn
  invocation_endpoint              = var.aws_alert_discord_webhook_url
  http_method                      = "POST"
  invocation_rate_limit_per_second = 1
}

resource "aws_cloudwatch_event_connection" "discord_us_east_1" {
  provider = aws.us_east_1

  name               = "${local.name_prefix}discord"
  authorization_type = "API_KEY"

  auth_parameters {
    api_key {
      key   = "X-Seichi-Infra-Unused"
      value = "unused"
    }
  }
}

resource "aws_cloudwatch_event_api_destination" "discord_us_east_1" {
  provider = aws.us_east_1

  name                             = "${local.name_prefix}discord"
  connection_arn                   = aws_cloudwatch_event_connection.discord_us_east_1.arn
  invocation_endpoint              = var.aws_alert_discord_webhook_url
  http_method                      = "POST"
  invocation_rate_limit_per_second = 1
}

# EventBridge が API Destination を呼ぶときに使うロール
data "aws_iam_policy_document" "alert_invoke_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "alert_invoke" {
  name                 = "${local.name_prefix}alert-invoke"
  assume_role_policy   = data.aws_iam_policy_document.alert_invoke_trust.json
  permissions_boundary = aws_iam_policy.ci_boundary.arn
}

data "aws_iam_policy_document" "alert_invoke" {
  statement {
    effect  = "Allow"
    actions = ["events:InvokeApiDestination"]
    resources = [
      aws_cloudwatch_event_api_destination.discord.arn,
      aws_cloudwatch_event_api_destination.discord_us_east_1.arn,
    ]
  }
}

resource "aws_iam_role_policy" "alert_invoke" {
  name   = "invoke-discord"
  role   = aws_iam_role.alert_invoke.id
  policy = data.aws_iam_policy_document.alert_invoke.json
}

#endregion

#region 通知のルール（ap-northeast-1）

# state のバケット・KMS の鍵・CloudTrail・通知の設定が変わった
module "alert_resource_changes" {
  source = "./modules/discord-alert"

  name                = "${local.name_prefix}resource-changes"
  description         = "state のバケット・KMS の鍵・CloudTrail・通知の設定の変更"
  title               = "AWS: state・監査の設定が変更されました"
  api_destination_arn = aws_cloudwatch_event_api_destination.discord.arn
  invoke_role_arn     = aws_iam_role.alert_invoke.arn

  event_pattern = {
    source      = ["aws.s3", "aws.kms", "aws.cloudtrail", "aws.events"]
    detail-type = ["AWS API Call via CloudTrail"]
    detail = {
      eventName = [
        "PutBucketPolicy",
        "DeleteBucketPolicy",
        "PutBucketPublicAccessBlock",
        "DeleteBucketPublicAccessBlock",
        "PutAccountPublicAccessBlock",
        "DeleteAccountPublicAccessBlock",
        "PutBucketVersioning",
        "PutBucketLifecycle",
        "PutBucketEncryption",
        "DeleteBucketEncryption",
        "DeleteBucket",
        "PutKeyPolicy",
        "CreateGrant",
        "ScheduleKeyDeletion",
        "DisableKey",
        "DisableKeyRotation",
        "StopLogging",
        "DeleteTrail",
        "UpdateTrail",
        "PutEventSelectors",
        "PutRule",
        "DeleteRule",
        "DisableRule",
        "PutTargets",
        "RemoveTargets",
        "UpdateConnection",
        "DeleteConnection",
        "UpdateApiDestination",
        "DeleteApiDestination",
      ]
    }
  }
}

# CI のロール以外（人のロール）が state を読み書きした
module "alert_state_access_by_others" {
  source = "./modules/discord-alert"

  name                = "${local.name_prefix}state-access-by-others"
  description         = "CI のロール以外による state の読み書き"
  title               = "AWS: CI 以外が state にアクセスしました"
  api_destination_arn = aws_cloudwatch_event_api_destination.discord.arn
  invoke_role_arn     = aws_iam_role.alert_invoke.arn

  event_pattern = {
    source      = ["aws.s3"]
    detail-type = ["AWS API Call via CloudTrail"]
    detail = {
      eventSource       = ["s3.amazonaws.com"]
      eventName         = ["GetObject", "PutObject", "DeleteObject"]
      requestParameters = { bucketName = [local.state_bucket_name] }
      userIdentity = {
        sessionContext = {
          sessionIssuer = {
            userName = [{ anything-but = local.state_reader_role_names }]
          }
        }
      }
    }
  }
}

# root や IAM ユーザー（ロールでないもの）が state を読み書きした
module "alert_state_access_by_non_role" {
  source = "./modules/discord-alert"

  name                = "${local.name_prefix}state-access-by-non-role"
  description         = "root・IAM ユーザーによる state の読み書き"
  title               = "AWS: root または IAM ユーザーが state にアクセスしました"
  api_destination_arn = aws_cloudwatch_event_api_destination.discord.arn
  invoke_role_arn     = aws_iam_role.alert_invoke.arn

  event_pattern = {
    source      = ["aws.s3"]
    detail-type = ["AWS API Call via CloudTrail"]
    detail = {
      eventSource       = ["s3.amazonaws.com"]
      eventName         = ["GetObject", "PutObject", "DeleteObject"]
      requestParameters = { bucketName = [local.state_bucket_name] }
      userIdentity      = { type = ["Root", "IAMUser"] }
    }
  }
}

#endregion

#region 通知のルール（us-east-1: IAM とサインインのイベントはここに届く）

module "alert_iam_changes" {
  source = "./modules/discord-alert"
  providers = {
    aws = aws.us_east_1
  }

  name                = "${local.name_prefix}iam-changes"
  description         = "IAM のユーザー・キー・ロール・ポリシー・OIDC プロバイダの変更"
  title               = "AWS: IAM が変更されました"
  api_destination_arn = aws_cloudwatch_event_api_destination.discord_us_east_1.arn
  invoke_role_arn     = aws_iam_role.alert_invoke.arn

  event_pattern = {
    source      = ["aws.iam"]
    detail-type = ["AWS API Call via CloudTrail"]
    detail = {
      eventName = [
        "CreateUser",
        "CreateAccessKey",
        "CreateLoginProfile",
        "UpdateLoginProfile",
        "AttachUserPolicy",
        "PutUserPolicy",
        "AddUserToGroup",
        "CreateRole",
        "DeleteRole",
        "UpdateAssumeRolePolicy",
        "PutRolePolicy",
        "DeleteRolePolicy",
        "AttachRolePolicy",
        "DetachRolePolicy",
        "PutRolePermissionsBoundary",
        "DeleteRolePermissionsBoundary",
        "CreatePolicy",
        "CreatePolicyVersion",
        "SetDefaultPolicyVersion",
        "DeletePolicy",
        "CreateOpenIDConnectProvider",
        "DeleteOpenIDConnectProvider",
        "AddClientIDToOpenIDConnectProvider",
        "UpdateOpenIDConnectProviderThumbprint",
      ]
    }
  }
}

module "alert_root_sign_in" {
  source = "./modules/discord-alert"
  providers = {
    aws = aws.us_east_1
  }

  name                = "${local.name_prefix}root-sign-in"
  description         = "root ユーザーのサインイン"
  title               = "AWS: root ユーザーがサインインしました"
  api_destination_arn = aws_cloudwatch_event_api_destination.discord_us_east_1.arn
  invoke_role_arn     = aws_iam_role.alert_invoke.arn

  event_pattern = {
    source      = ["aws.signin"]
    detail-type = ["AWS Console Sign In via CloudTrail"]
    detail = {
      userIdentity = { type = ["Root"] }
    }
  }
}

#endregion
