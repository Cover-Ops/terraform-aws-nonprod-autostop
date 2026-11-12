output "tags" {
  description = "The mandatory tags on everything this kit creates."
  value       = local.tags
}

output "function_name" {
  description = "The Lambda function that stops and starts instances. Test it by hand with {\"action\": \"stop\"} or {\"action\": \"start\"}."
  value       = aws_lambda_function.fn.function_name
}

output "schedule_group" {
  description = "The EventBridge Scheduler group holding the stop and start schedules."
  value       = aws_scheduler_schedule_group.this.name
}

output "alert_topic_arn" {
  description = "SNS topic that emails failed runs. Subscribe more people or a chat webhook to it."
  value       = aws_sns_topic.alerts.arn
}
