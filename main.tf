# CoverOps Marketplace kit: non-production auto-stop.
# Stops EC2 instances, RDS instances and Aurora clusters tagged AutoStop=true in the evening and starts
# them in the morning, office hours IST, Monday to Friday. Apache 2.0.

data "aws_caller_identity" "this" {}
data "aws_partition" "this" {}
data "aws_region" "this" {}

locals {
  tags = merge(var.extra_tags, {
    Project     = var.project
    Environment = var.environment
    Owner       = var.owner
    CostCentre  = var.cost_centre
    ManagedBy   = "terraform"
    Kit         = "coverops/aws-nonprod-autostop"
  })
  name   = "${var.project}-${var.environment}-autostop"
  arn    = "arn:${data.aws_partition.this.partition}"
  region = data.aws_region.this.region
  acct   = data.aws_caller_identity.this.account_id
}

# --- The function ----------------------------------------------------------
# EventBridge Scheduler's built-in AWS SDK targets need instance IDs, not
# tags, so a tiny function finds the tagged instances on each run.

data "archive_file" "fn" {
  type        = "zip"
  source_file = "${path.module}/autostop.py"
  output_path = "${path.root}/.terraform/autostop.zip"
}

resource "aws_cloudwatch_log_group" "fn" {
  name              = "/aws/lambda/${local.name}"
  retention_in_days = 30
  tags              = local.tags
}

data "aws_iam_policy_document" "fn_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "fn" {
  name               = local.name
  assume_role_policy = data.aws_iam_policy_document.fn_trust.json
  tags               = local.tags
}

data "aws_iam_policy_document" "fn" {
  statement {
    sid       = "Find"
    actions   = ["ec2:DescribeInstances", "rds:DescribeDBInstances", "rds:DescribeDBClusters"]
    resources = ["*"] # describe calls cannot be scoped to resources
  }

  statement {
    sid       = "StopStartTaggedEc2"
    actions   = ["ec2:StopInstances", "ec2:StartInstances"]
    resources = ["${local.arn}:ec2:${local.region}:${local.acct}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${var.tag_key}"
      values   = [var.tag_value]
    }
  }

  statement {
    sid       = "StopStartTaggedRds"
    actions   = ["rds:StopDBInstance", "rds:StartDBInstance"]
    resources = ["${local.arn}:rds:${local.region}:${local.acct}:db:*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${var.tag_key}"
      values   = [var.tag_value]
    }
  }

  # Aurora: the cluster carries the tag (#5).
  statement {
    sid       = "StopStartTaggedAurora"
    actions   = ["rds:StopDBCluster", "rds:StartDBCluster"]
    resources = ["${local.arn}:rds:${local.region}:${local.acct}:cluster:*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${var.tag_key}"
      values   = [var.tag_value]
    }
  }

  # Starting an instance whose disks use your own KMS key needs a grant on it (#5).
  dynamic "statement" {
    for_each = length(var.kms_key_arns) > 0 ? [1] : []
    content {
      sid       = "StartWithCustomerKmsKeys"
      actions   = ["kms:CreateGrant"]
      resources = var.kms_key_arns
      condition {
        test     = "Bool"
        variable = "kms:GrantIsForAWSResource"
        values   = ["true"]
      }
    }
  }

  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.fn.arn}:*"]
  }
}

resource "aws_iam_role_policy" "fn" {
  name   = "autostop"
  role   = aws_iam_role.fn.id
  policy = data.aws_iam_policy_document.fn.json
}

resource "aws_lambda_function" "fn" {
  function_name    = local.name
  role             = aws_iam_role.fn.arn
  runtime          = "python3.13"
  architectures    = ["arm64"]
  handler          = "autostop.handler"
  filename         = data.archive_file.fn.output_path
  source_code_hash = data.archive_file.fn.output_base64sha256
  memory_size      = 128
  timeout          = 120

  environment {
    variables = {
      TAG_KEY    = var.tag_key
      TAG_VALUE  = var.tag_value
      SKIP_DATES = join(",", var.skip_dates)
      TIMEZONE   = var.timezone
    }
  }

  tags       = local.tags
  depends_on = [aws_cloudwatch_log_group.fn, aws_iam_role_policy.fn]
}

# --- The schedules ---------------------------------------------------------

data "aws_iam_policy_document" "scheduler_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.acct]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = "${local.name}-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_trust.json
  tags               = local.tags
}

resource "aws_iam_role_policy" "scheduler" {
  name = "invoke-autostop"
  role = aws_iam_role.scheduler.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "lambda:InvokeFunction"
        Resource = aws_lambda_function.fn.arn
      },
      {
        Effect   = "Allow"
        Action   = "sqs:SendMessage"
        Resource = aws_sqs_queue.dlq.arn
      },
    ]
  })
}

# Schedules cannot carry tags; their group can.
resource "aws_scheduler_schedule_group" "this" {
  name = local.name
  tags = local.tags
}

resource "aws_scheduler_schedule" "this" {
  for_each = {
    stop  = var.stop_schedule
    start = var.start_schedule
  }

  name                         = each.key
  group_name                   = aws_scheduler_schedule_group.this.name
  schedule_expression          = each.value
  schedule_expression_timezone = var.timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.fn.arn
    role_arn = aws_iam_role.scheduler.arn
    input    = jsonencode({ action = each.key })

    # A missed run is dropped after an hour, not retried into the night.
    retry_policy {
      maximum_event_age_in_seconds = 3600
      maximum_retry_attempts       = 2
    }

    # A run the scheduler could not deliver lands here and raises an alarm (#4).
    dead_letter_config {
      arn = aws_sqs_queue.dlq.arn
    }
  }
}

# --- Alerts when a run fails (#4) -------------------------------------------
# Email by default. Two ways a run fails: the function raises (an instance
# would not stop or start), or the scheduler cannot invoke it at all.

resource "aws_sns_topic" "alerts" {
  name = "${local.name}-alerts"
  # Encrypted with the SNS service key. CloudWatch alarms cannot publish to a
  # topic encrypted with the AWS-managed aws/sns key, so none is set here.
  tags = local.tags
}

resource "aws_sns_topic_subscription" "email" {
  for_each  = toset(var.alert_emails)
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = each.value
}

resource "aws_sqs_queue" "dlq" {
  name                      = "${local.name}-failed-runs"
  message_retention_seconds = 1209600 # 14 days, the most SQS keeps
  sqs_managed_sse_enabled   = true
  tags                      = local.tags
}

resource "aws_sqs_queue_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "scheduler.amazonaws.com" }
      Action    = "sqs:SendMessage"
      Resource  = aws_sqs_queue.dlq.arn
      Condition = { StringEquals = { "aws:SourceAccount" = local.acct } }
    }]
  })
}

resource "aws_cloudwatch_metric_alarm" "fn_errors" {
  alarm_name          = "${local.name}-run-failed"
  alarm_description   = "Auto-stop could not stop or start at least one tagged instance. Open the function's log group ${aws_cloudwatch_log_group.fn.name}: the last line lists each failed instance and why."
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = aws_lambda_function.fn.function_name }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
  tags                = local.tags
}

resource "aws_cloudwatch_metric_alarm" "not_delivered" {
  alarm_name          = "${local.name}-run-not-delivered"
  alarm_description   = "The scheduler could not run the auto-stop function, so nothing was stopped or started. The failed request is in the SQS queue ${aws_sqs_queue.dlq.name}; its message attributes give the error."
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = aws_sqs_queue.dlq.name }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  tags                = local.tags
}
