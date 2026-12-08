locals {
  finding_filters = merge(
    {
      resource = {
        resourceType = ["AccessKey"]
        accessKeyDetails = {
          userType = sort(tolist(var.user_types))
        }
      }
      severity = [{ numeric = [">=", var.min_severity] }]
    },
    length(var.finding_type_prefixes) > 0 ? { type = [for prefix in sort(tolist(var.finding_type_prefixes)) : { prefix = prefix }] } : {},
    length(var.account_ids) > 0 ? { accountId = sort(tolist(var.account_ids)) } : {},
  )
}

# Keep the original activation time across deployments. Updates to findings
# created before this time must not become new notifications.
resource "terraform_data" "activation" {
  input = timestamp()

  lifecycle {
    ignore_changes = [input]
  }
}

resource "aws_sns_topic" "findings" {
  name         = var.name
  display_name = var.topic_display_name
  tags         = var.tags
}

resource "aws_sns_topic" "email" {
  name         = "${var.name}-email"
  display_name = var.email_topic_display_name
  tags         = var.tags
}

resource "aws_sns_topic_subscription" "email" {
  for_each = var.email_recipients

  topic_arn = aws_sns_topic.email.arn
  protocol  = "email"
  endpoint  = each.value
}

resource "aws_dynamodb_table" "notified_findings" {
  name         = var.name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "finding_arn"
  tags         = var.tags

  attribute {
    name = "finding_arn"
    type = "S"
  }

  # Do not expire IDs: later updates must remain suppressed.
  point_in_time_recovery {
    enabled = var.point_in_time_recovery_enabled
  }
}

resource "aws_cloudwatch_log_group" "filter" {
  name              = "/aws/lambda/${var.name}"
  retention_in_days = var.log_retention_in_days
  tags              = var.tags
}

resource "aws_iam_role" "filter" {
  name = var.name
  tags = var.tags
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "filter" {
  role = aws_iam_role.filter.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:PutItem"]
        Resource = aws_dynamodb_table.notified_findings.arn
      },
      {
        Effect   = "Allow"
        Action   = "sns:Publish"
        Resource = [aws_sns_topic.findings.arn, aws_sns_topic.email.arn]
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.filter.arn}:*"
      }
    ]
  })
}

data "archive_file" "filter" {
  type        = "zip"
  source_file = "${path.module}/src/index.js"
  output_path = "${path.root}/.terraform/${var.name}.zip"
}

resource "aws_lambda_function" "filter" {
  function_name    = var.name
  role             = aws_iam_role.filter.arn
  runtime          = "nodejs24.x"
  handler          = "index.handler"
  filename         = data.archive_file.filter.output_path
  source_code_hash = data.archive_file.filter.output_base64sha256
  timeout          = var.lambda_timeout
  memory_size      = var.lambda_memory_size
  tags             = var.tags

  # Serialize the lookup/publish/record sequence, including asynchronous retries.
  reserved_concurrent_executions = 1

  environment {
    variables = {
      FINDINGS_TABLE        = aws_dynamodb_table.notified_findings.name
      TOPIC_ARN             = aws_sns_topic.findings.arn
      EMAIL_TOPIC_ARN       = aws_sns_topic.email.arn
      ACTIVATED_AT          = terraform_data.activation.output
      USER_TYPES            = jsonencode(sort(tolist(var.user_types)))
      MIN_SEVERITY          = tostring(var.min_severity)
      FINDING_TYPE_PREFIXES = jsonencode(sort(tolist(var.finding_type_prefixes)))
      ACCOUNT_IDS           = jsonencode(sort(tolist(var.account_ids)))
      NOTIFICATION_SUBJECT  = var.notification_subject
    }
  }

  depends_on = [aws_iam_role_policy.filter]
}

resource "aws_cloudwatch_event_rule" "findings" {
  name        = var.name
  description = "Notify Teams and email about new GuardDuty findings matching the configured IAM filters"
  state       = var.enabled ? "ENABLED" : "DISABLED"
  tags        = var.tags

  event_pattern = jsonencode({
    source        = ["aws.guardduty"]
    "detail-type" = ["GuardDuty Finding"]
    detail        = local.finding_filters
  })
}

resource "aws_lambda_permission" "eventbridge" {
  statement_id  = "AllowGuardDutyEvents"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.filter.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.findings.arn
}

resource "aws_cloudwatch_event_target" "filter" {
  rule      = aws_cloudwatch_event_rule.findings.name
  target_id = "new-guardduty-findings"
  arn       = aws_lambda_function.filter.arn

  depends_on = [aws_lambda_permission.eventbridge]
}
