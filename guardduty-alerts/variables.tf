variable "name" {
  type        = string
  description = "Name prefix for GuardDuty notification resources."
  default     = "guardduty-alerts"

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{1,58}$", var.name))
    error_message = "Use 1-58 letters, numbers, underscores, or hyphens for name."
  }
}

variable "email_recipients" {
  type        = set(string)
  description = "Email addresses to subscribe to the dedicated GuardDuty email topic. Each address must confirm its subscription."
  default     = []

  validation {
    condition     = alltrue([for email in var.email_recipients : can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", email))])
    error_message = "Each email recipient must be an email address without whitespace."
  }
}

variable "enabled" {
  type        = bool
  description = "Enable the EventBridge rule. Disabling it stops new events but does not cancel queued invocations."
  default     = true
}

variable "user_types" {
  type        = set(string)
  description = "Allowed GuardDuty accessKeyDetails.userType values (case sensitive). Resource type remains AccessKey."
  default     = ["IAMUser", "AssumedRole"]

  validation {
    condition     = length(var.user_types) > 0 && alltrue([for value in var.user_types : length(trimspace(value)) > 0 && value == trimspace(value)])
    error_message = "Supply at least one user type, without blank values or surrounding whitespace."
  }
}

variable "min_severity" {
  type        = number
  description = "Inclusive minimum finding severity, from 0 to 10. Zero includes every severity."
  default     = 0

  validation {
    condition     = var.min_severity >= 0 && var.min_severity <= 10
    error_message = "min_severity must be between 0 and 10."
  }
}

variable "finding_type_prefixes" {
  type        = set(string)
  description = "Allowed case-sensitive finding type prefixes. Empty includes all types matching the other filters."
  default     = []

  validation {
    condition     = alltrue([for value in var.finding_type_prefixes : length(trimspace(value)) > 0 && value == trimspace(value)])
    error_message = "Finding type prefixes must not be blank or contain surrounding whitespace."
  }
}

variable "account_ids" {
  type        = set(string)
  description = "Allowed finding account IDs (detail.accountId). Empty includes all accounts delivered to this event bus."
  default     = []

  validation {
    condition     = alltrue([for account_id in var.account_ids : can(regex("^[0-9]{12}$", account_id))])
    error_message = "Each account ID must contain exactly 12 digits."
  }
}

variable "notification_subject" {
  type        = string
  description = "SNS subject for Teams and email notifications."
  default     = "New AWS GuardDuty finding"

  validation {
    condition     = length(trimspace(var.notification_subject)) > 0 && length(var.notification_subject) < 100 && !can(regex("[\\r\\n]", var.notification_subject))
    error_message = "The subject must contain 1-99 characters and no line breaks."
  }
}

variable "topic_display_name" {
  type        = string
  description = "Display name for the Teams SNS topic."
  default     = "New GuardDuty Findings"

  validation {
    condition     = length(trimspace(var.topic_display_name)) > 0 && length(var.topic_display_name) <= 100
    error_message = "The topic display name must contain 1-100 characters."
  }
}

variable "email_topic_display_name" {
  type        = string
  description = "Display name for the separate email SNS topic."
  default     = "New GuardDuty IAM Findings Email"

  validation {
    condition     = length(trimspace(var.email_topic_display_name)) > 0 && length(var.email_topic_display_name) <= 100
    error_message = "The email topic display name must contain 1-100 characters."
  }
}

variable "lambda_timeout" {
  type        = number
  description = "Notification filter timeout in seconds."
  default     = 30

  validation {
    condition     = var.lambda_timeout >= 1 && var.lambda_timeout <= 900 && floor(var.lambda_timeout) == var.lambda_timeout
    error_message = "lambda_timeout must be an integer from 1 to 900."
  }
}

variable "lambda_memory_size" {
  type        = number
  description = "Notification filter memory in MB."
  default     = 128

  validation {
    condition     = var.lambda_memory_size >= 128 && var.lambda_memory_size <= 10240 && floor(var.lambda_memory_size) == var.lambda_memory_size
    error_message = "lambda_memory_size must be an integer from 128 to 10240."
  }
}

variable "log_retention_in_days" {
  type        = number
  description = "CloudWatch log retention in days. Zero retains logs indefinitely."
  default     = 30

  validation {
    condition     = contains([0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_in_days)
    error_message = "Use a CloudWatch-supported log retention period (or 0 for indefinite retention)."
  }
}

variable "point_in_time_recovery_enabled" {
  type        = bool
  description = "Enable DynamoDB point-in-time recovery for notification tracking."
  default     = true
}

variable "tags" {
  type        = map(string)
  description = "Additional tags for resources that support tags. These override matching provider default tags."
  default     = {}
}
