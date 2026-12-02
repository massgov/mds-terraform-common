variable "name" {
  type        = string
  description = "Name prefix for GuardDuty notification resources."
}

variable "email_recipients" {
  type        = set(string)
  description = "Email addresses to subscribe to the dedicated GuardDuty email topic. Each address must confirm its subscription."
  default     = []
}
