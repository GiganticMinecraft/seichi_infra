resource "aws_iam_openid_connect_provider" "github_actions" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

locals {
  # state を読み書きする CI のロール。
  # sub は GitHub の OIDC トークンの sub と完全一致させる（ワイルドカードは使わない）。
  #   - pull_request: 同じリポジトリのブランチからの PR（fork からの PR には OIDC のトークンが渡らない）
  #   - ref:refs/heads/main: main への push で動く workflow
  state_roles = {
    "tfstate-seichi-infra-plan" = {
      repository = "seichi_infra"
      sub        = "pull_request"
      state_key  = local.state_keys.seichi_infra
      write      = false
    }
    "tfstate-seichi-infra-apply" = {
      repository = "seichi_infra"
      sub        = "ref:refs/heads/main"
      state_key  = local.state_keys.seichi_infra
      write      = true
    }
    "tfstate-teams-plan" = {
      repository = "teams"
      sub        = "pull_request"
      state_key  = local.state_keys.teams
      write      = false
    }
    "tfstate-teams-apply" = {
      repository = "teams"
      sub        = "ref:refs/heads/main"
      state_key  = local.state_keys.teams
      write      = true
    }
  }

  bootstrap_plan_role_name  = "${local.name_prefix}bootstrap-plan"
  bootstrap_apply_role_name = "${local.name_prefix}bootstrap-apply"
  bootstrap_apply_role_arn  = "arn:aws:iam::${local.account_id}:role/${local.bootstrap_apply_role_name}"
  boundary_policy_arn       = "arn:aws:iam::${local.account_id}:policy/${local.name_prefix}ci-boundary"

  # state のバケットと KMS の鍵を使ってよいロール（バケットと鍵のポリシーで、これ以外を拒否する）。
  # リソースを参照すると循環するので、名前から ARN を組み立てる
  state_reader_role_names = concat(
    [for name, _ in local.state_roles : "${local.name_prefix}${name}"],
    [local.bootstrap_plan_role_name, local.bootstrap_apply_role_name],
  )
  state_reader_role_arns = [for name in local.state_reader_role_names : "arn:aws:iam::${local.account_id}:role/${name}"]

  # 土台の plan と apply が、AWS の設定を読むための読み取り専用の操作。
  # AWS 管理の ReadOnlyAccess は s3:GetObject を含み、state を読めてしまうので使わない
  readonly_actions = [
    "s3:GetBucket*",
    "s3:GetEncryptionConfiguration",
    "s3:GetLifecycleConfiguration",
    "s3:GetReplicationConfiguration",
    "s3:GetAccelerateConfiguration",
    "s3:GetAccountPublicAccessBlock",
    "s3:GetIntelligentTieringConfiguration",
    "s3:GetInventoryConfiguration",
    "s3:GetAnalyticsConfiguration",
    "s3:GetMetricsConfiguration",
    "s3:ListBucket",
    "kms:DescribeKey",
    "kms:GetKeyPolicy",
    "kms:GetKeyRotationStatus",
    "kms:ListResourceTags",
    "kms:ListAliases",
    "iam:Get*",
    "iam:List*",
    "cloudtrail:Describe*",
    "cloudtrail:Get*",
    "cloudtrail:List*",
    "events:Describe*",
    "events:List*",
  ]

  kms_use_actions = [
    "kms:Decrypt",
    "kms:Encrypt",
    "kms:GenerateDataKey",
    "kms:DescribeKey",
  ]
}

#region 権限の境界（CI が作るロールに必ず付ける上限）

resource "aws_iam_policy" "ci_boundary" {
  name        = "${local.name_prefix}ci-boundary"
  description = "CI のロールが持てる権限の上限。state の読み書き、AWS の設定の読み取り、Discord への通知の呼び出しだけ"
  policy      = data.aws_iam_policy_document.ci_boundary.json
}

data "aws_iam_policy_document" "ci_boundary" {
  statement {
    sid       = "StateBucket"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:ListBucket"]
    resources = [aws_s3_bucket.tfstate.arn, "${aws_s3_bucket.tfstate.arn}/*"]
  }

  statement {
    sid       = "StateKey"
    effect    = "Allow"
    actions   = local.kms_use_actions
    resources = [aws_kms_key.tfstate.arn]
  }

  statement {
    sid       = "ReadOnly"
    effect    = "Allow"
    actions   = local.readonly_actions
    resources = ["*"]
  }

  statement {
    sid       = "InvokeDiscordAlert"
    effect    = "Allow"
    actions   = ["events:InvokeApiDestination"]
    resources = ["arn:aws:events:*:${local.account_id}:api-destination/${local.name_prefix}*"]
  }
}

#endregion

#region state の plan / apply 用のロール

data "aws_iam_policy_document" "state_role_trust" {
  for_each = local.state_roles

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github_actions.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:GiganticMinecraft/${each.value.repository}:${each.value.sub}"]
    }
  }
}

resource "aws_iam_role" "state" {
  for_each = local.state_roles

  name                 = "${local.name_prefix}${each.key}"
  assume_role_policy   = data.aws_iam_policy_document.state_role_trust[each.key].json
  permissions_boundary = aws_iam_policy.ci_boundary.arn
  max_session_duration = 3600
}

data "aws_iam_policy_document" "state_role" {
  for_each = local.state_roles

  statement {
    sid       = "ListStateBucket"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.tfstate.arn]
  }

  statement {
    sid       = "ReadState"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/${each.value.state_key}"]
  }

  dynamic "statement" {
    for_each = each.value.write ? [1] : []

    content {
      sid       = "WriteState"
      effect    = "Allow"
      actions   = ["s3:PutObject"]
      resources = ["${aws_s3_bucket.tfstate.arn}/${each.value.state_key}"]
    }
  }

  # plan もロックを取るので、ロックファイルは plan 用のロールでも読み書きする
  statement {
    sid       = "LockFile"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/${each.value.state_key}.tflock"]
  }

  statement {
    sid       = "StateKey"
    effect    = "Allow"
    actions   = local.kms_use_actions
    resources = [aws_kms_key.tfstate.arn]
  }
}

resource "aws_iam_role_policy" "state" {
  for_each = local.state_roles

  name   = "state-access"
  role   = aws_iam_role.state[each.key].id
  policy = data.aws_iam_policy_document.state_role[each.key].json
}

#endregion

#region 土台（このディレクトリ）の plan 用のロール

data "aws_iam_policy_document" "bootstrap_plan_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github_actions.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:GiganticMinecraft/seichi_infra:pull_request"]
    }
  }
}

resource "aws_iam_role" "bootstrap_plan" {
  name                 = local.bootstrap_plan_role_name
  assume_role_policy   = data.aws_iam_policy_document.bootstrap_plan_trust.json
  permissions_boundary = aws_iam_policy.ci_boundary.arn
  max_session_duration = 3600
}

data "aws_iam_policy_document" "bootstrap_plan" {
  statement {
    sid       = "ReadOnly"
    effect    = "Allow"
    actions   = local.readonly_actions
    resources = ["*"]
  }

  statement {
    sid       = "ReadBootstrapState"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/${local.state_keys.bootstrap}"]
  }

  statement {
    sid       = "LockFile"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/${local.state_keys.bootstrap}.tflock"]
  }

  statement {
    sid       = "StateKey"
    effect    = "Allow"
    actions   = local.kms_use_actions
    resources = [aws_kms_key.tfstate.arn]
  }
}

resource "aws_iam_role_policy" "bootstrap_plan" {
  name   = "bootstrap-plan"
  role   = aws_iam_role.bootstrap_plan.id
  policy = data.aws_iam_policy_document.bootstrap_plan.json
}

#endregion

#region 土台（このディレクトリ）の apply 用のロール
#
# main への push で、このディレクトリを apply する。
# 権限の境界は付けない代わりに、下の明示的な Deny で次を禁止する:
#   1. IAM のユーザー・アクセスキー・ログインプロファイルを作る（ジョブの後も残る認証情報を作らせない）
#   2. このロール自身の信頼の条件・権限と、権限の境界のポリシーを変える
#   3. 権限の境界を付けずにロールを作る・ロールに権限を足す
#   4. バケットや KMS の鍵や CloudTrail・通知を消す・止める、バージョニングやライフサイクルを変える
# これらを変えるときは、管理者が一時的な認証情報で手で apply する（README.md を参照）。

data "aws_iam_policy_document" "bootstrap_apply_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github_actions.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:GiganticMinecraft/seichi_infra:ref:refs/heads/main"]
    }
  }
}

resource "aws_iam_role" "bootstrap_apply" {
  name                 = local.bootstrap_apply_role_name
  assume_role_policy   = data.aws_iam_policy_document.bootstrap_apply_trust.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "bootstrap_apply" {
  #region 許可

  statement {
    sid       = "ReadOnly"
    effect    = "Allow"
    actions   = local.readonly_actions
    resources = ["*"]
  }

  statement {
    sid       = "ManageBuckets"
    effect    = "Allow"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.tfstate.arn, aws_s3_bucket.audit.arn]
  }

  statement {
    sid       = "BootstrapState"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/${local.state_keys.bootstrap}", "${aws_s3_bucket.tfstate.arn}/${local.state_keys.bootstrap}.tflock"]
  }

  statement {
    sid       = "ManageStateKey"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = [aws_kms_key.tfstate.arn, "arn:aws:kms:*:${local.account_id}:alias/${local.name_prefix}*"]
  }

  statement {
    sid     = "ManageIam"
    effect  = "Allow"
    actions = ["iam:*"]
    resources = [
      "arn:aws:iam::${local.account_id}:role/${local.name_prefix}*",
      "arn:aws:iam::${local.account_id}:policy/${local.name_prefix}*",
      aws_iam_openid_connect_provider.github_actions.arn,
    ]
  }

  statement {
    sid       = "ManageTrail"
    effect    = "Allow"
    actions   = ["cloudtrail:*"]
    resources = [local.trail_arn]
  }

  statement {
    sid     = "ManageAlerts"
    effect  = "Allow"
    actions = ["events:*"]
    resources = [
      "arn:aws:events:*:${local.account_id}:rule/${local.name_prefix}*",
      "arn:aws:events:*:${local.account_id}:connection/${local.name_prefix}*",
      "arn:aws:events:*:${local.account_id}:api-destination/${local.name_prefix}*",
    ]
  }

  # EventBridge の connection は、認証の値を Secrets Manager に置く
  statement {
    sid    = "ConnectionSecrets"
    effect = "Allow"
    actions = [
      "secretsmanager:CreateSecret",
      "secretsmanager:UpdateSecret",
      "secretsmanager:PutSecretValue",
      "secretsmanager:DescribeSecret",
      "secretsmanager:GetSecretValue",
      "secretsmanager:DeleteSecret",
      "secretsmanager:TagResource",
      "secretsmanager:UntagResource",
    ]
    resources = ["arn:aws:secretsmanager:*:${local.account_id}:secret:events!connection/${local.name_prefix}*"]
  }

  #endregion

  #region 禁止（1. 残る認証情報を作らせない）

  statement {
    sid       = "DenyIamUsersAndGroups"
    effect    = "Deny"
    actions   = ["iam:*"]
    resources = ["arn:aws:iam::${local.account_id}:user/*", "arn:aws:iam::${local.account_id}:group/*"]
  }

  statement {
    sid    = "DenyLongLivedCredentials"
    effect = "Deny"
    actions = [
      "iam:CreateAccessKey",
      "iam:CreateLoginProfile",
      "iam:UpdateLoginProfile",
      "iam:CreateServiceSpecificCredential",
      "iam:UploadSSHPublicKey",
      "iam:UploadSigningCertificate",
    ]
    resources = ["*"]
  }

  #endregion

  #region 禁止（2. 自分自身と権限の境界を変えさせない）

  statement {
    sid    = "DenyModifyingSelf"
    effect = "Deny"
    actions = [
      "iam:UpdateAssumeRolePolicy",
      "iam:PutRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
      "iam:PutRolePermissionsBoundary",
      "iam:DeleteRolePermissionsBoundary",
      "iam:DeleteRole",
      "iam:UpdateRole",
      "iam:UpdateRoleDescription",
      "iam:TagRole",
      "iam:UntagRole",
    ]
    resources = [local.bootstrap_apply_role_arn]
  }

  statement {
    sid    = "DenyModifyingBoundary"
    effect = "Deny"
    actions = [
      "iam:CreatePolicyVersion",
      "iam:DeletePolicy",
      "iam:DeletePolicyVersion",
      "iam:SetDefaultPolicyVersion",
      "iam:TagPolicy",
      "iam:UntagPolicy",
    ]
    resources = [local.boundary_policy_arn]
  }

  statement {
    sid    = "DenyModifyingOidcProvider"
    effect = "Deny"
    actions = [
      "iam:DeleteOpenIDConnectProvider",
      "iam:AddClientIDToOpenIDConnectProvider",
      "iam:RemoveClientIDFromOpenIDConnectProvider",
      "iam:UpdateOpenIDConnectProviderThumbprint",
    ]
    resources = ["*"]
  }

  #endregion

  #region 禁止（3. 権限の境界のないロールを作らせない）

  statement {
    sid    = "DenyRolesWithoutBoundary"
    effect = "Deny"
    actions = [
      "iam:CreateRole",
      "iam:PutRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
      "iam:PutRolePermissionsBoundary",
    ]
    resources = ["*"]

    condition {
      test     = "StringNotEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.boundary_policy_arn]
    }
  }

  statement {
    sid       = "DenyRemovingBoundary"
    effect    = "Deny"
    actions   = ["iam:DeleteRolePermissionsBoundary"]
    resources = ["*"]
  }

  # ロールを渡せるのは EventBridge（Discord への通知）にだけ
  statement {
    sid       = "DenyPassRoleExceptEventBridge"
    effect    = "Deny"
    actions   = ["iam:PassRole"]
    resources = ["*"]

    condition {
      test     = "StringNotEquals"
      variable = "iam:PassedToService"
      values   = ["events.amazonaws.com"]
    }
  }

  #endregion

  #region 禁止（4. 記録と state を消させない、止めさせない）

  statement {
    sid    = "DenyDestructiveActions"
    effect = "Deny"
    actions = [
      "s3:DeleteBucket",
      "s3:DeleteBucketPolicy",
      "s3:PutBucketVersioning",
      "s3:PutLifecycleConfiguration",
      "s3:PutEncryptionConfiguration",
      "s3:PutBucketPublicAccessBlock",
      "s3:PutAccountPublicAccessBlock",
      "s3:DeleteObjectVersion",
      "kms:ScheduleKeyDeletion",
      "kms:DisableKey",
      "kms:DisableKeyRotation",
      "kms:CreateGrant",
      "kms:CreateKey",
      "cloudtrail:StopLogging",
      "cloudtrail:DeleteTrail",
      "events:DeleteRule",
      "events:DisableRule",
      "events:RemoveTargets",
      "events:DeleteConnection",
      "events:DeleteApiDestination",
    ]
    resources = ["*"]
  }

  #endregion
}

resource "aws_iam_role_policy" "bootstrap_apply" {
  name   = "bootstrap-apply"
  role   = aws_iam_role.bootstrap_apply.id
  policy = data.aws_iam_policy_document.bootstrap_apply.json
}

#endregion
