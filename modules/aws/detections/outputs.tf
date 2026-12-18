output "alerts_topic_arn" {
  description = "ARN of the SNS topic that receives all detection alerts."
  value       = aws_sns_topic.alerts.arn
}

output "alarm_names" {
  description = "Names of all detection alarms, keyed by detection."
  value       = { for k, a in aws_cloudwatch_metric_alarm.this : k => a.alarm_name }
}

output "dashboard_url" {
  description = "URL to the CloudWatch detections dashboard."
  value       = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards:name=${aws_cloudwatch_dashboard.detections.dashboard_name}"
}
