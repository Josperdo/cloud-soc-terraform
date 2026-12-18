variable "prefix" {
  description = "Resource name prefix."
  type        = string
}

variable "region" {
  description = "AWS region (used by the dashboard)."
  type        = string
}

variable "log_group_names" {
  description = "CloudWatch log group names the detections run against."
  type = object({
    auth         = string
    syslog       = string
    ssm_sessions = string
    cloudtrail   = string
  })
}

variable "alert_email" {
  description = "Email address subscribed to the SOC alerts topic. Empty string skips the subscription."
  type        = string
  default     = ""

  validation {
    condition     = var.alert_email == "" || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "alert_email must be empty or a valid email address."
  }
}

variable "enable_guardduty_alerts" {
  description = "Route GuardDuty findings to the alerts topic via EventBridge. Only meaningful when GuardDuty is enabled."
  type        = bool
  default     = false
}

variable "guardduty_min_severity" {
  description = "Minimum GuardDuty finding severity to alert on (1-8.9; 4 = Medium, 7 = High)."
  type        = number
  default     = 4

  validation {
    condition     = var.guardduty_min_severity >= 1 && var.guardduty_min_severity <= 8.9
    error_message = "guardduty_min_severity must be between 1 and 8.9."
  }
}

variable "tags" {
  description = "Tags to apply to all detection resources."
  type        = map(string)
  default     = {}
}
