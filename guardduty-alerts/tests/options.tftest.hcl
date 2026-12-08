mock_provider "aws" {}
mock_provider "archive" {}

run "defaults_preserve_behavior" {
  command = plan

  assert {
    condition     = aws_sns_topic.findings.name == "guardduty-alerts" && aws_sns_topic.email.name == "guardduty-alerts-email"
    error_message = "Omitted names must resolve to the module defaults."
  }
  assert {
    condition     = aws_lambda_function.filter.timeout == 30 && aws_lambda_function.filter.memory_size == 128 && aws_lambda_function.filter.reserved_concurrent_executions == 1
    error_message = "Default runtime settings and serialized delivery must remain unchanged."
  }
  assert {
    condition     = toset(jsondecode(aws_cloudwatch_event_rule.findings.event_pattern).detail.resource.accessKeyDetails.userType) == toset(["IAMUser", "AssumedRole"]) && aws_cloudwatch_event_rule.findings.state == "ENABLED"
    error_message = "Defaults must retain IAM user and role findings with the rule enabled."
  }
  assert {
    condition     = length(aws_sns_topic_subscription.email) == 0 && aws_cloudwatch_log_group.filter.retention_in_days == 30 && aws_dynamodb_table.notified_findings.point_in_time_recovery[0].enabled
    error_message = "Optional email recipients, log retention, and recovery defaults changed."
  }
}

run "custom_options_are_applied" {
  command = plan
  variables {
    name                           = "custom-guardduty"
    email_recipients               = ["security@example.com"]
    enabled                        = false
    user_types                     = ["AssumedRole"]
    min_severity                   = 7
    finding_type_prefixes          = ["Recon:", "UnauthorizedAccess:"]
    account_ids                    = ["123456789012"]
    notification_subject           = "Security finding"
    topic_display_name             = "Security Teams"
    email_topic_display_name       = "Security Email"
    lambda_timeout                 = 60
    lambda_memory_size             = 256
    log_retention_in_days          = 90
    point_in_time_recovery_enabled = false
    tags                           = { application = "security" }
  }

  assert {
    condition     = jsondecode(aws_cloudwatch_event_rule.findings.event_pattern).detail.severity[0].numeric[1] == 7 && aws_lambda_function.filter.environment[0].variables.MIN_SEVERITY == "7"
    error_message = "The severity threshold must reach both EventBridge and the Lambda."
  }
  assert {
    condition     = jsondecode(aws_cloudwatch_event_rule.findings.event_pattern).detail.resource.accessKeyDetails.userType[0] == "AssumedRole" && jsondecode(aws_lambda_function.filter.environment[0].variables.USER_TYPES)[0] == "AssumedRole"
    error_message = "Identity filtering must agree between EventBridge and the Lambda."
  }
  assert {
    condition     = jsondecode(aws_cloudwatch_event_rule.findings.event_pattern).detail.type[0].prefix == "Recon:" && jsondecode(aws_cloudwatch_event_rule.findings.event_pattern).detail.accountId[0] == "123456789012" && jsondecode(aws_lambda_function.filter.environment[0].variables.FINDING_TYPE_PREFIXES)[0] == "Recon:" && jsondecode(aws_lambda_function.filter.environment[0].variables.ACCOUNT_IDS)[0] == "123456789012"
    error_message = "Account and finding type filters must reach both EventBridge and the Lambda."
  }
  assert {
    condition     = aws_cloudwatch_event_rule.findings.state == "DISABLED" && aws_lambda_function.filter.timeout == 60 && aws_lambda_function.filter.memory_size == 256 && aws_cloudwatch_log_group.filter.retention_in_days == 90 && !aws_dynamodb_table.notified_findings.point_in_time_recovery[0].enabled
    error_message = "Operational overrides must be applied."
  }
  assert {
    condition     = aws_sns_topic.findings.display_name == "Security Teams" && aws_sns_topic.email.display_name == "Security Email" && aws_sns_topic_subscription.email["security@example.com"].endpoint == "security@example.com" && aws_lambda_function.filter.environment[0].variables.NOTIFICATION_SUBJECT == "Security finding"
    error_message = "Notification labels and recipient overrides must be applied."
  }
  assert {
    condition     = aws_sns_topic.findings.tags.application == "security" && aws_sns_topic.email.tags.application == "security" && aws_dynamodb_table.notified_findings.tags.application == "security" && aws_lambda_function.filter.tags.application == "security" && aws_cloudwatch_log_group.filter.tags.application == "security" && aws_iam_role.filter.tags.application == "security" && aws_cloudwatch_event_rule.findings.tags.application == "security"
    error_message = "Additional tags must reach all taggable resources."
  }
}

run "invalid_options_fail_before_deployment" {
  command = plan
  variables {
    name                     = "invalid name"
    email_recipients         = ["invalid"]
    user_types               = []
    min_severity             = 11
    finding_type_prefixes    = [""]
    account_ids              = ["123"]
    notification_subject     = "invalid\nsubject"
    topic_display_name       = ""
    email_topic_display_name = ""
    lambda_timeout           = 0
    lambda_memory_size       = 64
    log_retention_in_days    = 2
  }
  expect_failures = [
    var.name, var.email_recipients, var.user_types, var.min_severity,
    var.finding_type_prefixes, var.account_ids, var.notification_subject,
    var.topic_display_name, var.email_topic_display_name,
    var.lambda_timeout, var.lambda_memory_size, var.log_retention_in_days,
  ]
}
