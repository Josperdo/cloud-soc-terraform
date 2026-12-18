# ─── AWS Detections ──────────────────────────────────────────────────────────
#
# AWS equivalent of the Sentinel scheduled analytics rules in
# modules/azure/monitoring/analytics_rules.tf. Each detection is a CloudWatch
# Logs metric filter (the "query") feeding a CloudWatch alarm (the "rule"),
# which notifies an SNS topic (the "incident").
#
# Host detections 1-10 mirror the 10 Sentinel rules one-for-one, same
# behaviours and MITRE techniques. Detections 11-13 are AWS control-plane
# detections on CloudTrail, taken from the CIS AWS Foundations Benchmark
# monitoring controls. Azure has no equivalent rules for these yet.
#
# Metric filter pattern syntax (unstructured logs):
#   "a b"          phrase match          ?"a" ?"b"   OR
#   "a" "b"        AND                   -term       exclude
# Patterns are case-sensitive. OR and AND can't be mixed in one pattern.
#
# Limitation vs. Sentinel: metric filters count matches. They can't group by
# source IP or host the way KQL `summarize ... by` does. Use the Logs Insights
# queries in docs/ to pivot on entities during triage.

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  namespace  = "${var.prefix}/SOC/Detections"

  # log_groups: which log groups the pattern runs against. A detection on
  # several groups publishes to one shared metric, so the alarm sees the total.
  #   auth         — /var/log/auth.log (sshd, sudo COMMAND= lines, useradd, passwd)
  #   syslog       — /var/log/syslog (cron, rsyslog, systemd, auditd via LOCAL6)
  #   ssm_sessions — Session Manager transcripts (every command typed over SSM)
  #   cloudtrail   — AWS API activity (JSON)
  detections = {

    # ── Host detections — parity with Sentinel rules 1-10 ────────────────────

    ssh_brute_force = {
      title       = "SSH Brute Force"
      severity    = "Medium"
      mitre       = "T1110.001"
      tactic      = "Credential Access"
      description = "5+ failed SSH authentication attempts in 5 minutes."
      log_groups  = ["auth"]
      pattern     = "?\"Failed password\" ?\"Invalid user\" ?\"invalid user\""
      threshold   = 5
      period      = 300
    }

    sudo_group_add = {
      title       = "User Added to Sudo Group"
      severity    = "High"
      mitre       = "T1548.003"
      tactic      = "Privilege Escalation"
      description = "A user was added to the sudo or wheel group (usermod/gpasswd)."
      log_groups  = ["auth"]
      pattern     = "?\"to group 'sudo'\" ?\"to group 'wheel'\" ?\"to group sudo\" ?\"to group wheel\""
      threshold   = 1
      period      = 300
    }

    sudo_brute_force = {
      title       = "Repeated Failed Sudo Attempts"
      severity    = "Medium"
      mitre       = "T1548.003"
      tactic      = "Privilege Escalation"
      description = "Repeated failed sudo authentication in 15 minutes. Each failed sudo command logs 2 lines (one PAM failure, one attempt summary), so 3+ lines means at least 2 failed commands."
      log_groups  = ["auth"]
      pattern     = "?\"pam_unix(sudo:auth): authentication failure\" ?\"incorrect password attempt\""
      threshold   = 3
      period      = 900
    }

    cron_persistence = {
      title       = "Cron Job Created by Non-Root User"
      severity    = "Medium"
      mitre       = "T1053.003"
      tactic      = "Persistence"
      description = "A non-root user installed or replaced a crontab. Only the exact root entry is excluded, so names like rootkit still alert."
      log_groups  = ["syslog"]
      pattern     = "\"crontab\" \"REPLACE\" -\"(root) REPLACE (root)\""
      threshold   = 1
      period      = 300
    }

    new_local_account = {
      title       = "New Local User Account Created"
      severity    = "High"
      mitre       = "T1136.001"
      tactic      = "Persistence"
      description = "A new local user account was created (useradd/adduser)."
      log_groups  = ["auth"]
      pattern     = "\"new user: name=\""
      threshold   = 1
      period      = 300
    }

    root_ssh_login = {
      title       = "Successful Root SSH Login"
      severity    = "High"
      mitre       = "T1078"
      tactic      = "Initial Access / Privilege Escalation"
      description = "An SSH login as root was accepted. PermitRootLogin is disabled, so this means hardening drift or compromise."
      log_groups  = ["auth"]
      pattern     = "\"Accepted\" \"for root from\""
      threshold   = 1
      period      = 300
    }

    syslog_daemon_stopped = {
      title       = "Syslog Daemon Stopped"
      severity    = "High"
      mitre       = "T1070.002"
      tactic      = "Defense Evasion"
      description = "rsyslog was stopped, which blinds the log pipeline. Daily logrotate HUPs are deliberately not matched."
      log_groups  = ["syslog"]
      pattern     = "?\"exiting on signal\" ?\"Stopping System Logging Service\""
      threshold   = 1
      period      = 300
    }

    account_password_changed = {
      title       = "Account Password Changed"
      severity    = "Medium"
      mitre       = "T1098"
      tactic      = "Persistence"
      description = "A local account password was changed (passwd/chpasswd)."
      log_groups  = ["auth"]
      pattern     = "\"password changed for\""
      threshold   = 1
      period      = 300
    }

    systemd_service_installed = {
      title       = "Systemd Service Enabled or Modified"
      severity    = "Medium"
      mitre       = "T1543.002"
      tactic      = "Persistence"
      description = "A service was enabled via systemctl, or a unit file was written (auditd key systemd_persistence)."
      log_groups  = ["auth", "syslog", "ssm_sessions"]
      pattern     = "?\"systemctl enable\" ?\"systemd_persistence\""
      threshold   = 1
      period      = 300
    }

    reverse_shell = {
      title       = "Reverse Shell Indicators"
      severity    = "High"
      mitre       = "T1059.004"
      tactic      = "Execution"
      description = "Reverse shell patterns (bash -i, /dev/tcp, nc -e, mkfifo) in sudo command lines or SSM session transcripts."
      log_groups  = ["auth", "ssm_sessions"]
      pattern     = "?\"bash -i\" ?\"/dev/tcp/\" ?\"nc -e\" ?\"ncat -e\" ?\"mkfifo /tmp\""
      threshold   = 1
      period      = 300
    }

    # ── Cloud control-plane detections — CIS AWS Foundations Benchmark ───────

    cloudtrail_tampering = {
      title       = "CloudTrail Logging Tampered"
      severity    = "High"
      mitre       = "T1562.008"
      tactic      = "Defense Evasion"
      description = "CloudTrail was stopped, restarted, deleted, or reconfigured (CIS AWS 4.5). A trail can't deliver its own StopLogging event, so the StartLogging that follows a stop is what usually fires this."
      log_groups  = ["cloudtrail"]
      pattern     = "{ ($.eventName = \"StopLogging\") || ($.eventName = \"StartLogging\") || ($.eventName = \"DeleteTrail\") || ($.eventName = \"UpdateTrail\") }"
      threshold   = 1
      period      = 300
    }

    root_account_usage = {
      title       = "Root Account Used"
      severity    = "High"
      mitre       = "T1078.004"
      tactic      = "Privilege Escalation"
      description = "The AWS account root user made an API call (CIS AWS 4.3)."
      log_groups  = ["cloudtrail"]
      pattern     = "{ $.userIdentity.type = \"Root\" && $.userIdentity.invokedBy NOT EXISTS && $.eventType != \"AwsServiceEvent\" }"
      threshold   = 1
      period      = 300
    }

    console_login_no_mfa = {
      title       = "Console Login Without MFA"
      severity    = "Medium"
      mitre       = "T1078.004"
      tactic      = "Initial Access"
      description = "An IAM user signed in to the console without MFA (CIS AWS 4.2)."
      log_groups  = ["cloudtrail"]
      pattern     = "{ ($.eventName = \"ConsoleLogin\") && ($.additionalEventData.MFAUsed != \"Yes\") && ($.userIdentity.type = \"IAMUser\") && ($.responseElements.ConsoleLogin = \"Success\") }"
      threshold   = 1
      period      = 300
    }
  }

  # One metric filter per (detection, log group) pair.
  metric_filters = merge([
    for key, d in local.detections : {
      for lg in d.log_groups : "${key}-${lg}" => {
        detection = key
        log_group = var.log_group_names[lg]
        pattern   = d.pattern
      }
    }
  ]...)
}

# ─── KMS Key for SNS ─────────────────────────────────────────────────────────
# A customer-managed key is required, not optional: CloudWatch alarms and
# EventBridge can't publish to a topic encrypted with the AWS-managed
# alias/aws/sns key, because its key policy can't be edited to trust them.
# ~$1/month, prorated hourly, so pennies for a short-lived lab.

resource "aws_kms_key" "alerts" {
  description             = "${var.prefix} SOC alerts SNS topic encryption"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AccountAdministration"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${local.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid    = "AllowAlarmAndEventBridgePublish"
        Effect = "Allow"
        Principal = {
          Service = ["cloudwatch.amazonaws.com", "events.amazonaws.com"]
        }
        Action   = ["kms:Decrypt", "kms:GenerateDataKey*"]
        Resource = "*"
      }
    ]
  })

  tags = var.tags
}

resource "aws_kms_alias" "alerts" {
  name          = "alias/${var.prefix}-soc-alerts"
  target_key_id = aws_kms_key.alerts.key_id
}

# ─── SNS Alert Topic ─────────────────────────────────────────────────────────
# AWS equivalent of a Sentinel incident notification. Alarms and GuardDuty
# findings publish here.

resource "aws_sns_topic" "alerts" {
  name              = "${var.prefix}-soc-alerts"
  kms_master_key_id = aws_kms_key.alerts.arn
  tags              = var.tags
}

# Least privilege: only CloudWatch and EventBridge from this account can publish.
resource "aws_sns_topic_policy" "alerts" {
  arn = aws_sns_topic.alerts.arn

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowCloudWatchAlarms"
        Effect    = "Allow"
        Principal = { Service = "cloudwatch.amazonaws.com" }
        Action    = "sns:Publish"
        Resource  = aws_sns_topic.alerts.arn
        Condition = {
          StringEquals = { "aws:SourceAccount" = local.account_id }
        }
      },
      {
        Sid       = "AllowEventBridgeRules"
        Effect    = "Allow"
        Principal = { Service = "events.amazonaws.com" }
        Action    = "sns:Publish"
        Resource  = aws_sns_topic.alerts.arn
        Condition = {
          StringEquals = { "aws:SourceAccount" = local.account_id }
        }
      }
    ]
  })
}

# Email subscription — optional. AWS emails a confirmation link after deploy.
# The subscription stays "pending confirmation" until you click it.
resource "aws_sns_topic_subscription" "email" {
  count     = var.alert_email != "" ? 1 : 0
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# ─── Metric Filters ──────────────────────────────────────────────────────────
# Each match publishes 1 to the detection's metric. Without a default_value,
# nothing is published when there's no match, so the metric stays empty
# rather than filling with zeros.

resource "aws_cloudwatch_log_metric_filter" "this" {
  for_each = local.metric_filters

  name           = "${var.prefix}-${replace(each.key, "_", "-")}"
  log_group_name = each.value.log_group
  pattern        = each.value.pattern

  metric_transformation {
    name      = each.value.detection
    namespace = local.namespace
    value     = "1"
    unit      = "Count"
  }
}

# ─── Alarms ──────────────────────────────────────────────────────────────────
# Missing data is treated as "not breaching", so a quiet log group means OK
# and the alarm doesn't sit in INSUFFICIENT_DATA.

resource "aws_cloudwatch_metric_alarm" "this" {
  for_each = local.detections

  alarm_name          = "${var.prefix}-det-${replace(each.key, "_", "-")}"
  alarm_description   = "[${each.value.severity}] ${each.value.mitre} ${each.value.tactic}: ${each.value.title}. ${each.value.description}"
  namespace           = local.namespace
  metric_name         = each.key
  statistic           = "Sum"
  period              = each.value.period
  evaluation_periods  = 1
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  tags = merge(var.tags, {
    severity        = each.value.severity
    mitre_technique = each.value.mitre
  })

  depends_on = [aws_cloudwatch_log_metric_filter.this]
}

# ─── GuardDuty Findings → SNS ────────────────────────────────────────────────
# AWS-managed detections (GuardDuty) routed through the same alert topic, so
# one inbox gets both custom and managed findings. Only created when GuardDuty
# is enabled.

resource "aws_cloudwatch_event_rule" "guardduty" {
  count       = var.enable_guardduty_alerts ? 1 : 0
  name        = "${var.prefix}-guardduty-findings"
  description = "GuardDuty findings at severity >= ${var.guardduty_min_severity}"

  event_pattern = jsonencode({
    source        = ["aws.guardduty"]
    "detail-type" = ["GuardDuty Finding"]
    detail = {
      severity = [{ numeric = [">=", var.guardduty_min_severity] }]
    }
  })

  tags = var.tags
}

resource "aws_cloudwatch_event_target" "guardduty_sns" {
  count     = var.enable_guardduty_alerts ? 1 : 0
  rule      = aws_cloudwatch_event_rule.guardduty[0].name
  target_id = "sns"
  arn       = aws_sns_topic.alerts.arn

  # Turns the raw finding JSON into a one-line, readable alert.
  input_transformer {
    input_paths = {
      severity = "$.detail.severity"
      type     = "$.detail.type"
      title    = "$.detail.title"
      region   = "$.region"
      id       = "$.detail.id"
    }
    input_template = "\"GuardDuty finding (severity <severity>) | <type> | <title> | region <region> | finding id <id>\""
  }
}

# ─── Detections Dashboard ────────────────────────────────────────────────────
# Alarm state for every detection, plus hit counts over time. Complements the
# raw-log SOC dashboard in the monitoring module.

resource "aws_cloudwatch_dashboard" "detections" {
  dashboard_name = "${var.prefix}-soc-detections"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "alarm"
        x      = 0
        y      = 0
        width  = 24
        height = 6
        properties = {
          title  = "Detection Status"
          alarms = [for a in aws_cloudwatch_metric_alarm.this : a.arn]
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 6
        width  = 24
        height = 6
        properties = {
          title   = "Detection Hits (5-minute sum)"
          region  = var.region
          view    = "timeSeries"
          stacked = true
          stat    = "Sum"
          period  = 300
          metrics = [for key in keys(local.detections) : [local.namespace, key]]
        }
      }
    ]
  })
}
