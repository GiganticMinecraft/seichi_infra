# EventBridge のルール 1 つを、Discord の webhook（API Destination）に送る。
# 呼び出し側の provider のリージョンにルールを作る。

terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
  }
}

variable "name" {
  description = "ルールの名前（seichi-infra- で始めること）"
  type        = string
}

variable "description" {
  type = string
}

variable "event_pattern" {
  description = "EventBridge のイベントパターン（オブジェクト。JSON にして渡す）"
  type        = any
}

variable "api_destination_arn" {
  type = string
}

variable "invoke_role_arn" {
  description = "API Destination を呼び出すための、EventBridge に渡すロール"
  type        = string
}

variable "title" {
  description = "Discord に送る文面の先頭に付ける見出し"
  type        = string
}

resource "aws_cloudwatch_event_rule" "this" {
  name          = var.name
  description   = var.description
  event_pattern = jsonencode(var.event_pattern)
}

resource "aws_cloudwatch_event_target" "this" {
  rule     = aws_cloudwatch_event_rule.this.name
  arn      = var.api_destination_arn
  role_arn = var.invoke_role_arn

  # CloudTrail 経由のイベントから「誰が・何を・どこから」を取り出して 1 行にする。
  # 値に " を含むものは入れない（Discord に送る JSON が壊れるため）
  input_transformer {
    input_paths = {
      event  = "$.detail.eventName"
      actor  = "$.detail.userIdentity.arn"
      source = "$.detail.sourceIPAddress"
      region = "$.detail.awsRegion"
      time   = "$.time"
      error  = "$.detail.errorCode"
      bucket = "$.detail.requestParameters.bucketName"
      key    = "$.detail.requestParameters.key"
    }

    input_template = <<-EOT
      {"content": ":rotating_light: **${var.title}**\n- 操作: `<event>` <error>\n- 誰が: `<actor>`\n- どこから: `<source>`\n- 対象: `<bucket>/<key>`\n- リージョン / 時刻: <region> / <time>"}
    EOT
  }
}
