# state を暗号化する KMS の鍵。
# S3 から読めても、この鍵で復号できなければ中身は読めない。
resource "aws_kms_key" "tfstate" {
  description             = "Terraform の state（GiganticMinecraft/seichi_infra、teams）を暗号化する鍵"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.tfstate_key.json
}

resource "aws_kms_alias" "tfstate" {
  name          = "alias/${local.name_prefix}tfstate"
  target_key_id = aws_kms_key.tfstate.key_id
}

data "aws_iam_policy_document" "tfstate_key" {
  # 鍵の権限を IAM のポリシーで渡せるようにする（KMS の標準の書き方。これがないと誰も鍵を管理できなくなる）
  statement {
    sid       = "EnableIAMPolicies"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.account_id}:root"]
    }
  }

  # 暗号化・復号は、決めた CI のロールと管理者だけ
  statement {
    sid    = "DenyUseByUnexpectedPrincipals"
    effect = "Deny"
    actions = [
      "kms:Decrypt",
      "kms:Encrypt",
      "kms:GenerateDataKey*",
      "kms:ReEncrypt*",
    ]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = concat(local.state_reader_role_arns, local.admin_principal_arns)
    }
  }

  # 鍵を消す・止める・grant で抜け道を作るのは管理者だけ
  statement {
    sid    = "DenyDestructiveActionsExceptAdmins"
    effect = "Deny"
    actions = [
      "kms:ScheduleKeyDeletion",
      "kms:DisableKey",
      "kms:DisableKeyRotation",
      "kms:CreateGrant",
    ]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = local.admin_principal_arns
    }
  }
}
