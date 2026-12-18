## Changelog

### v2.2.0 (2026-12-17)
- Added `modules/aws/detections`: 13 CloudWatch Logs metric filter + alarm detections mapped to MITRE ATT&CK
  - 10 host detections matching the 10 Sentinel analytics rules (same behaviours and techniques)
  - 3 CloudTrail control-plane detections from the CIS AWS Foundations Benchmark (trail tampering, root account usage, console login without MFA)
- Added SNS alerting with a customer-managed KMS key and a least-privilege topic policy, plus an optional email subscription (`alert_email`)
- Added an EventBridge rule routing GuardDuty findings (severity ≥ `guardduty_min_severity`) to the alert topic
- Added a CloudWatch detections dashboard (alarm status + hit counts)
- Live-tested the AWS stack end to end: 11/13 detections fired, and GuardDuty alerts were delivered by email. Testing found and fixed:
  - auditd events never reached syslog on either cloud: the audit 2.x `builtin_syslog` dispatcher is rejected by audit 3.x (Ubuntu 22.04); now `/sbin/audisp-syslog`
  - Failed-sudo detection under-counted (PAM logs one failure per command); it now counts both failure lines
  - CloudTrail tampering couldn't fire on a stop (a trail can't deliver its own `StopLogging`); it now also matches `StartLogging`
- Narrowed the cron detection's root exclusion to the exact root entry (a user named `rootkit` could previously evade it)
- Docs: new `docs/aws-detection-reference.md`; AWS sections in the attack simulation playbook, lab guide, and troubleshooting guide; README detection table covering both clouds, screenshots, and live-test lessons
- Fixed quick start running `make` from inside `environments/<cloud>` (the Makefile is at the repo root)
- Corrected earlier CHANGELOG entries that listed features never built (SNS alerting in v2.0.0, Conditional Access in v1.0.0)

### v2.1.1 (2026-11-07)
- Added `terraform.tfvars.payg.example` for `environments/aws` — a pay-as-you-go profile with GuardDuty + Security Hub enabled by default and 90-day log retention
- Live-tested end-to-end on a fully-activated AWS account: GuardDuty and Security Hub enable cleanly, then torn down

### v2.1.0 (2026-07-08)
- Added `terraform.tfvars.payg.example` for `environments/azure` — a pay-as-you-go profile (Standard Bastion SKU, 90-day log retention) alongside the existing free-trial-oriented example
- Exposed `bastion_sku` as an `environments/azure` variable (was hardcoded to the module default)
- Fixed `modules/azure/bastion` to explicitly set `tunneling_enabled` / `ip_connect_enabled` on Standard/Premium SKU — selecting the SKU alone doesn't turn on native-client support, found via live deploy testing of the PAYG profile
- Documented the Azure trial vs. pay-as-you-go tfvars profiles and their cost delta in `README.md`
- Live-verified end-to-end: Azure PAYG profile deploys, native client Bastion SSH (`az network bastion ssh`) connects, hardening and Sentinel log ingestion confirmed

### v2.0.0 (2026-03-14)
- Added AWS multi-cloud support alongside existing Azure deployment
- New `modules/aws/` with network, compute, bastion, and monitoring submodules
- New `environments/aws/` root module wired to all AWS modules
- Reorganized Azure modules under `modules/azure/` and `environments/azure/` for consistency
- Added `Makefile` for single-command deploy to either cloud (`make deploy target=azure|aws`)
- Updated CI/CD pipeline to validate and tfsec/checkov-scan both Azure and AWS configurations
- Added AWS monitoring module: CloudTrail, CloudWatch log groups + SOC dashboard, and optional GuardDuty + Security Hub (`enable_threat_detection`)
- Added cloud-init hardening for AWS EC2 instances (mirrors Azure VM hardening)
- Added `terraform.tfvars.example` for AWS environment
- Added screenshots: security alerts, syslog attack events, SOC workbook

### v1.0.0 (2026-02-24)
- Initial release
- Azure Sentinel deployment
- Log Analytics workspace
- Basic detection rules