output "topic_arn" {
  description = "SNS topic containing notifications for new GuardDuty findings."
  value       = aws_sns_topic.findings.arn
}

output "email_topic_arn" {
  description = "SNS topic containing email notifications for new GuardDuty IAM findings."
  value       = aws_sns_topic.email.arn
}
