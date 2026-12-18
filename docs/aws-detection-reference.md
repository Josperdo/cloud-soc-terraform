# AWS Detection Reference

The AWS side of the lab runs **13 detections** as CloudWatch Logs metric filters with CloudWatch alarms. Detections 1–10 match the 10 Sentinel rules in [kql-reference.md](kql-reference.md): same behaviours, same MITRE ATT&CK techniques. Detections 11–13 watch the AWS control plane (CloudTrail) and come from the CIS AWS Foundations Benchmark.

All detections are defined in one map in [`modules/aws/detections/main.tf`](../modules/aws/detections/main.tf). Adding an entry there creates its metric filter(s), alarm, and dashboard tile.

---

## How a Detection Works

```
EC2 (rsyslog / auditd / SSM)          AWS API calls
        │ CloudWatch Agent                  │ CloudTrail
        ▼                                   ▼
  /soc-lab/auth   /soc-lab/syslog   /soc-lab/ssm-sessions   /soc-lab/cloudtrail
        │                 │                 │                       │
        └──── metric filter (pattern match → publish 1) ────────────┘
                                │
                 metric: soc/SOC/Detections/<detection>
                                │
             CloudWatch alarm (Sum ≥ threshold in period)
                                │
          SNS topic (KMS-encrypted) → email          ◄── EventBridge ◄── GuardDuty findings
```

| Sentinel concept | AWS equivalent here |
|---|---|
| Analytics rule query (KQL) | Metric filter pattern |
| `query_frequency` / `query_period` | Alarm `period` (5 or 15 min) |
| `trigger_threshold` | Alarm `threshold` |
| Incident | Alarm state change → SNS email |
| Workbook | `<prefix>-detections` CloudWatch dashboard |

### Log groups

| Log group | Source | Contains |
|---|---|---|
| `/soc-lab/auth` | `/var/log/auth.log` | sshd, sudo (incl. `COMMAND=` lines), useradd, usermod, passwd |
| `/soc-lab/syslog` | `/var/log/syslog` | cron, rsyslog, systemd, auditd (via `audisp-syslog`, facility LOCAL6) |
| `/soc-lab/ssm-sessions` | Session Manager | A transcript of every command typed in an SSM session |
| `/soc-lab/cloudtrail` | CloudTrail | AWS API calls (JSON) |

The SSM session log matters. Even if an attacker runs `sudo su` and the commands they type never reach `auth.log`, they still show up in the session transcript. The reverse-shell and systemd detections read both.

---

## Metric Filter Pattern Syntax

| Pattern | Meaning |
|---|---|
| `"Failed password"` | Event contains this exact phrase |
| `"a" "b"` | Contains `a` **and** `b` |
| `?"a" ?"b"` | Contains `a` **or** `b` |
| `"a" -"b"` | Contains `a` and **not** `b` |
| `{ $.eventName = "StopLogging" }` | JSON field match (CloudTrail) |

Rules that bite:
- **Patterns are case-sensitive.** That's why SSH brute force matches both `Invalid user` and `invalid user`.
- **OR and AND can't be mixed** in one unstructured pattern.
- **Exclusions should be exact phrases.** `-root` would drop any line containing "root", including a user named `rootkit`. The cron detection excludes the exact `(root) REPLACE (root)` phrase instead.

---

## Detection Catalogue

### Host detections (parity with Sentinel rules 1–10)

| # | Detection | MITRE | Log group(s) | Pattern | Threshold |
|---|---|---|---|---|---|
| 1 | SSH Brute Force | T1110.001 | auth | `?"Failed password" ?"Invalid user" ?"invalid user"` | ≥ 5 / 5 min |
| 2 | User Added to Sudo Group | T1548.003 | auth | `?"to group 'sudo'" ?"to group 'wheel'" ?"to group sudo" ?"to group wheel"` | ≥ 1 / 5 min |
| 3 | Repeated Failed Sudo | T1548.003 | auth | `?"pam_unix(sudo:auth): authentication failure" ?"incorrect password attempt"` | ≥ 3 / 15 min |
| 4 | Cron Job by Non-Root User | T1053.003 | syslog | `"crontab" "REPLACE" -"(root) REPLACE (root)"` | ≥ 1 / 5 min |
| 5 | New Local User Account | T1136.001 | auth | `"new user: name="` | ≥ 1 / 5 min |
| 6 | Successful Root SSH Login | T1078 | auth | `"Accepted" "for root from"` | ≥ 1 / 5 min |
| 7 | Syslog Daemon Stopped | T1070.002 | syslog | `?"exiting on signal" ?"Stopping System Logging Service"` | ≥ 1 / 5 min |
| 8 | Account Password Changed | T1098 | auth | `"password changed for"` | ≥ 1 / 5 min |
| 9 | Systemd Service Enabled/Modified | T1543.002 | auth, syslog, ssm-sessions | `?"systemctl enable" ?"systemd_persistence"` | ≥ 1 / 5 min |
| 10 | Reverse Shell Indicators | T1059.004 | auth, ssm-sessions | `?"bash -i" ?"/dev/tcp/" ?"nc -e" ?"ncat -e" ?"mkfifo /tmp"` | ≥ 1 / 5 min |

### Control-plane detections (CIS AWS Foundations Benchmark)

| # | Detection | MITRE | CIS | Pattern |
|---|---|---|---|---|
| 11 | CloudTrail Logging Tampered | T1562.008 | 4.5 | `eventName` = `StopLogging`, `StartLogging`, `DeleteTrail`, or `UpdateTrail` |
| 12 | Root Account Used | T1078.004 | 4.3 | `userIdentity.type = "Root"`, not invoked by a service, not an `AwsServiceEvent` |
| 13 | Console Login Without MFA | T1078.004 | 4.2 | `ConsoleLogin` success by an `IAMUser` with `MFAUsed != "Yes"` |

### Managed detections

GuardDuty findings at or above `guardduty_min_severity` (default 4 = Medium) go to the same SNS topic through an EventBridge rule. The email is a one-line summary: severity, finding type, title, region, finding ID.

---

## Notes per Detection

**1 — SSH Brute Force.** Ubuntu logs `Invalid user` *before* authentication, so even key-only attempts count. A single failed attempt from an invalid user produces 2 matching lines (`Invalid user …` and `Connection closed by invalid user …`).

**3 — Repeated Failed Sudo.** PAM logs **one** `authentication failure` line per failed sudo *command*, not per wrong password, and sudo then logs an `N incorrect password attempts` summary. Counting both lines with a threshold of 3 means 2 failed commands fire the alarm, and one typo doesn't. (Found during live testing. The first version counted only the PAM line and needed 3 failed commands, which is 9 wrong passwords.)

**4 — Cron Persistence.** Ubuntu sends the `cron` facility to `/var/log/syslog` (there's no separate `cron.log` by default), so this reads the syslog group. `crontab -e` without any change logs `BEGIN EDIT` but not `REPLACE`, and doesn't fire.

**5 — New Local Account.** Fires at deploy time on system accounts: `ubuntu` (cloud-init default user), `lxd`, `cwagent` (CloudWatch Agent), and `ssm-user` (created on the first SSM connect). These are expected baseline events. To tune, add `-"name=ssm-user"`-style exclusions for known service accounts.

**6 — Root SSH Login.** Not triggerable in this lab by design: cloud-init sets `PermitRootLogin no`. If it fires, the hardening has drifted.

**7 — Syslog Stopped.** Daily logrotate sends rsyslog a HUP, which logs `rsyslogd was HUPed`. That line is deliberately **not** matched, to avoid a false positive every day.

**9 — Systemd Service.** `systemctl enable` prints its "Created symlink" message to the terminal, not to syslog. So the detection matches the `sudo … COMMAND=/usr/bin/systemctl enable …` line, the SSM transcript, and the auditd `systemd_persistence` key (writes to unit file directories).

**11 — CloudTrail Tampering.** **A trail can't deliver its own `StopLogging` event.** Once logging stops, nothing more goes to the log group, so the event appears only in CloudTrail Event history. Matching `StartLogging` (as the CIS reference pattern does) catches the common stop → act → restart sequence. A trail that is stopped and **never** restarted can't be detected from inside that trail. The fix for that is an alarm on the log group going silent (`AWS/Logs IncomingLogEvents < 1` with missing data treated as breaching), which is on the roadmap.

**12 — Root Account Used.** Fires on the AWS console's background calls when you're signed in as root, even if you don't click anything. During live testing it fired on a real root console session, and GuardDuty raised `Policy:IAMUser/RootCredentialUsage` for the same activity.

---

## Limitations vs. Sentinel

- **No entity grouping.** A metric filter counts matches; it can't `summarize … by SourceIP`. Use the Logs Insights queries below to pivot during triage.
- **One email per state change.** An alarm notifies when it moves to ALARM. Repeat matches while it's already in ALARM don't send more emails until it resets (after one quiet period).
- **Filters aren't retroactive.** A new or changed pattern only applies to log events that arrive after the change.

---

## Logs Insights Triage Queries

Run in **CloudWatch → Logs Insights**, selecting the log group noted.

```
# SSH brute force: who and from where   [/soc-lab/auth]
fields @timestamp, @message
| filter @message like /Invalid user|Failed password/
| parse @message /(?:Invalid user|for invalid user|for) (?<user>\S+) from (?<src_ip>[\d.]+)/
| stats count() as attempts by src_ip, user
| sort attempts desc
```

```
# Everything a suspect account did via sudo   [/soc-lab/auth]
fields @timestamp, @message
| filter @message like /sudo:/ and @message like /COMMAND=/
| parse @message /sudo:\s+(?<user>\S+) : .*COMMAND=(?<command>.*)/
| display @timestamp, user, command
| sort @timestamp desc
```

```
# Commands typed in SSM sessions   [/soc-lab/ssm-sessions]
fields @timestamp, @message
| sort @timestamp desc
| limit 100
```

```
# auditd events by key   [/soc-lab/syslog]
fields @timestamp, @message
| filter @message like /type=SYSCALL/
| parse @message /key="(?<key>[^"]+)"/
| stats count() by key
```

```
# CloudTrail: trail changes and root activity   [/soc-lab/cloudtrail]
fields @timestamp, eventName, userIdentity.type, userIdentity.arn, sourceIPAddress
| filter eventSource = "cloudtrail.amazonaws.com" or userIdentity.type = "Root"
| sort @timestamp desc
```

---

## Testing a Pattern Before Deploying

`aws logs test-metric-filter` runs a pattern against sample lines without creating anything:

```bash
aws logs test-metric-filter \
  --filter-pattern '"crontab" "REPLACE" -"(root) REPLACE (root)"' \
  --log-event-messages \
    "crontab[3001]: (eve) REPLACE (eve)" \
    "crontab[3001]: (root) REPLACE (root)" \
    "crontab[3001]: (rootkit) REPLACE (rootkit)"
# Expect matches on events 1 and 3 only
```

Every pattern here was tested this way against positive and negative sample lines (13/13 behaving as expected) before the live test.
