variable "project" {
  description = "Short name of the product or company, used in names and the Project tag (lowercase, digits, hyphens)."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,30}$", var.project))
    error_message = "Use 2-31 characters: lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "environment" {
  description = "Which non-production environment this is: staging or development."
  type        = string
  validation {
    condition     = contains(["staging", "development"], var.environment)
    error_message = "Use staging or development. This kit is for non-production."
  }
}

variable "owner" {
  description = "Who answers for spend here: a team or a person's email. Goes in the Owner tag."
  type        = string
}

variable "alert_emails" {
  description = "Who is emailed when a stop or start run fails. At least one address; each must confirm the AWS subscription email once."
  type        = list(string)
  validation {
    condition     = length(var.alert_emails) > 0 && alltrue([for e in var.alert_emails : can(regex("^[^@ ]+@[^@ ]+[.][^@ ]+$", e))])
    error_message = "Give at least one valid email address."
  }
}

variable "cost_centre" {
  description = "Cost centre or budget line for the CostCentre tag, e.g. engineering."
  type        = string
  default     = "engineering"
}

variable "tag_key" {
  description = "Tag key that opts an EC2 instance, RDS instance or Aurora cluster in to auto-stop."
  type        = string
  default     = "AutoStop"
}

variable "tag_value" {
  description = "Tag value that opts an instance in."
  type        = string
  default     = "true"
}

variable "stop_schedule" {
  description = "When to stop tagged instances: an EventBridge Scheduler cron expression in var.timezone. Default 20:00, Monday to Friday."
  type        = string
  default     = "cron(0 20 ? * MON-FRI *)"
}

variable "start_schedule" {
  description = "When to start them again. Default 08:00, Monday to Friday, so they stay off over the weekend."
  type        = string
  default     = "cron(0 8 ? * MON-FRI *)"
}

variable "timezone" {
  description = "Time zone the schedules run in."
  type        = string
  default     = "Asia/Kolkata"
}

variable "kms_key_arns" {
  description = "ARNs of your own KMS keys that encrypt the disks of tagged EC2 instances. Starting such an instance needs kms:CreateGrant on the key. Leave empty if they use the default aws/ebs key."
  type        = list(string)
  default     = []
}

variable "skip_dates" {
  description = "Dates (YYYY-MM-DD, in var.timezone) when the morning start is skipped, e.g. public holidays. The evening stop still runs."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for d in var.skip_dates : can(regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", d))])
    error_message = "Write each date as YYYY-MM-DD."
  }
}

variable "extra_tags" {
  description = "More tags to add to everything this kit creates."
  type        = map(string)
  default     = {}
}
