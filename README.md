# Cloud Security Operations Lab Infrastructure

![Terraform CI](https://github.com/Josperdo/cloud-soc-terraform/actions/workflows/terraform-ci.yml/badge.svg)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://github.com/Josperdo/cloud-soc-terraform/blob/main/LICENSE)
[![GitHub last commit](https://img.shields.io/github/last-commit/Josperdo/cloud-soc-terraform)](https://github.com/Josperdo/cloud-soc-terraform/commits/main)

Modular Terraform deployment for a multi-cloud Security Operations Center (SOC) lab environment spanning **Azure** and **AWS**. Demonstrates cloud security architecture, detection engineering, and DevSecOps practices across both major cloud platforms.

- **23 detections** mapped to MITRE ATT&CK: 10 Sentinel analytics rules (KQL) on Azure, plus the same 10 behaviours and 3 CIS AWS Benchmark control-plane detections as CloudWatch alarms on AWS
- **Alerting:** CloudWatch alarms and GuardDuty findings (via EventBridge) delivered to a KMS-encrypted SNS topic
- **Live-tested:** the AWS stack was attacked end to end, and 11/13 detections fired. Testing found and fixed 3 bugs that static checks missed ([details](#lessons-from-live-testing))
- **CI:** every PR runs `terraform fmt`, `validate`, tfsec, and checkov against both clouds

```bash
make deploy target=azure
make deploy target=aws
```

---

## What This Deploys

### Azure Stack

- **Virtual Network** — three segmented subnets with least-privilege NSG rules
- **Azure Bastion** — browser-based SSH with no public IP on any VM
- **Ubuntu 22.04 LTS VM** — hardened target for attack simulation
- **Log Analytics Workspace** — centralized syslog collection and KQL querying
- **Microsoft Sentinel** — cloud-native SIEM with 10 scheduled analytics rules mapped to MITRE ATT&CK
- **Data Collection Rule + Azure Monitor Agent** — automated log forwarding via managed identity
- **cloud-init hardening** — auditd + audisp-syslog with kernel audit rules on first boot
- **Least-privilege RBAC** — VM managed identity scoped to `Monitoring Metrics Publisher` only
- **Azure Policy guardrail** — `Allowed locations` enforced at resource group scope

### AWS Stack

- **VPC + Subnets** — management and isolated workload subnets with Security Groups and NACLs
- **SSM Session Manager** — shell access with zero open inbound ports
- **Ubuntu 22.04 LTS EC2** — hardened target with IMDSv2 enforced, encrypted EBS, IAM Instance Profile
- **CloudTrail** — account-level API logging to CloudWatch Logs + S3
- **CloudWatch Log Groups** — `/soc-lab/syslog`, `/soc-lab/auth`, `/soc-lab/ssm-sessions`, `/soc-lab/cloudtrail`
- **CloudWatch Dashboard** — SOC visibility panel for auth events, syslog, SSM sessions, and API activity
- **13 detections** — CloudWatch Logs metric filters + alarms: 10 host detections matching the Sentinel rules, plus 3 CIS AWS Foundations Benchmark CloudTrail detections
- **SNS alerting** — KMS-encrypted topic (customer-managed key) with a least-privilege topic policy; optional email subscription
- **EventBridge** — routes GuardDuty findings (severity ≥ 4 by default) to the same alert topic
- **Detections dashboard** — live alarm status and hit counts for every detection
- **GuardDuty** *(optional — 30-day trial)* — threat detection across CloudTrail, VPC Flow Logs, and DNS
- **Security Hub** *(optional — 30-day trial)* — aggregated findings with AWS Foundational Security Best Practices
- **cloud-init hardening** — same auditd ruleset as Azure; CloudWatch Agent ships logs on first boot

---

## Architecture

### Azure

```
Internet
   │
   │ HTTPS (443) only
   ▼
┌───────────────────────────────────────────────────────┐
│                  Azure Virtual Network                │
│                  10.0.0.0/16                          │
│                                                       │
│  ┌─────────────────────┐   ┌──────────────────────┐   │
│  │  AzureBastionSubnet │   │  management-subnet   │   │
│  │  10.0.3.0/26        │   │  10.0.1.0/24         │   │
│  │                     │   │                      │   │
│  │  [Azure Bastion]────┼───┼──► SSH (port 22)     │   │
│  └─────────────────────┘   └──────────────────────┘   │
│                                      │                │
│                             ┌────────▼─────────────┐  │
│                             │  workload-subnet     │  │
│                             │  10.0.2.0/24         │  │
│                             │  [Ubuntu 22.04 LTS]  │  │
│                             └──────────┬───────────┘  │
└────────────────────────────────────────┼──────────────┘
                                         │ Syslog (DCR + AMA)
                              ┌──────────▼────────────────┐
                              │  Log Analytics Workspace  │
                              │  + Microsoft Sentinel     │
                              └───────────────────────────┘
```

### AWS

```
Internet
   │
   │ Outbound 443 only (SSM agent)
   ▼
┌───────────────────────────────────────────────────────┐
│                       VPC                             │
│                  10.0.0.0/16                          │
│                                                       │
│  ┌──────────────────────────────────────────────────┐ │
│  │  management-subnet  10.0.1.0/24                  │ │
│  │  [Ubuntu 22.04 LTS EC2]                          │ │
│  │  - IAM Instance Profile (SSM + CloudWatch)       │ │
│  │  - IMDSv2 enforced                               │ │
│  │  - Encrypted EBS                                 │ │
│  └──────────────────┬───────────────────────────────┘ │
│                     │                                 │
│  ┌──────────────────▼───────────────────────────────┐ │
│  │  workload-subnet  10.0.2.0/24  (isolated)        │ │
│  └──────────────────────────────────────────────────┘ │
└─────────────────────┬─────────────────────────────────┘
                      │ CloudWatch Agent + CloudTrail
         ┌────────────▼──────────────────────┐
         │  CloudWatch Log Groups            │
         │  /soc-lab/syslog                  │
         │  /soc-lab/auth                    │
         │  /soc-lab/ssm-sessions            │
         │  /soc-lab/cloudtrail              │
         └────────────┬──────────────────────┘
                      │ metric filters (13 detections)
         ┌────────────▼──────────────────────┐      ┌──────────────────────────┐
         │  CloudWatch Alarms                │      │  GuardDuty + Security Hub│
         │  + detections dashboard           │      │  (optional)              │
         └────────────┬──────────────────────┘      └────────────┬─────────────┘
                      │ alarm actions                            │ EventBridge rule
         ┌────────────▼──────────────────────────────────────────▼─┐
         │  SNS topic (KMS-encrypted)  ──►  email                   │
         └──────────────────────────────────────────────────────────┘
```

---

## Azure vs AWS — Service Mapping

| Concept | Azure | AWS |
|---|---|---|
| Networking | VNet + Subnets + NSGs | VPC + Subnets + Security Groups + NACLs |
| Secure shell access | Azure Bastion (dedicated host) | SSM Session Manager (no host) |
| VM identity | System-assigned Managed Identity | IAM Instance Profile |
| Log collection | Azure Monitor Agent + DCR | CloudWatch Agent |
| Log storage | Log Analytics Workspace | CloudWatch Log Groups |
| Custom detections | Sentinel scheduled analytics rules (KQL) | CloudWatch metric filters + alarms |
| Managed threat detection | Defender for Cloud *(not deployed)* | GuardDuty + Security Hub |
| Alerting | Sentinel incidents | SNS (KMS-encrypted) via alarms + EventBridge |
| Detection dashboard | Sentinel workbook | CloudWatch dashboard |
| API activity logging | Azure Activity Log + Diagnostic Settings | CloudTrail |
| Guardrails | Azure Policy | AWS Config / Security Hub standards |
| CI/CD scanning | tfsec + checkov | tfsec + checkov |

---

## Detection Coverage

The same 10 host behaviours are detected on both clouds, each mapped to a MITRE ATT&CK technique. AWS adds 3 control-plane detections on CloudTrail.

| # | Detection | Technique | Tactic | Severity | Azure (Sentinel) | AWS (CloudWatch) |
|---|---|---|---|---|---|---|
| 1 | SSH Brute Force | T1110.001 | Credential Access | Medium | ✅ | ✅ live-tested |
| 2 | User Added to Sudo Group | T1548.003 | Privilege Escalation | High | ✅ | ✅ live-tested |
| 3 | Repeated Failed Sudo Attempts | T1548.003 | Privilege Escalation | Medium | ✅ | ✅ live-tested |
| 4 | Cron Job Created by Non-Root User | T1053.003 | Persistence | Medium | ✅ | ✅ live-tested |
| 5 | New Local User Account Created | T1136.001 | Persistence | High | ✅ | ✅ live-tested |
| 6 | Account Password Changed | T1098 | Persistence | Medium | ✅ | ✅ live-tested |
| 7 | New Systemd Service Installed | T1543.002 | Persistence | Medium | ✅ | ✅ live-tested |
| 8 | Successful Root SSH Login | T1078 | Defense Evasion | High | ✅ | ✅ pattern-tested¹ |
| 9 | Syslog Daemon Stopped or Restarted | T1070.002 | Defense Evasion | High | ✅ | ✅ live-tested |
| 10 | Reverse Shell Indicators | T1059.004 | Execution | High | ✅ | ✅ live-tested |
| 11 | CloudTrail Logging Tampered (CIS 4.5) | T1562.008 | Defense Evasion | High | — | ✅ live-tested |
| 12 | Root Account Used (CIS 4.3) | T1078.004 | Privilege Escalation | High | — | ✅ live-tested |
| 13 | Console Login Without MFA (CIS 4.2) | T1078.004 | Initial Access | Medium | — | ✅ pattern-tested¹ |

¹ Can't be triggered safely in the lab (root SSH is disabled by the hardening; the other would need an insecure login). Verified with `aws logs test-metric-filter` against positive and negative sample events.

GuardDuty findings are also routed to the alert topic. A sample High-severity finding was delivered by email during the live test.

Rule logic, tuning notes, and triage queries: [KQL reference (Azure)](docs/kql-reference.md) · [AWS detection reference](docs/aws-detection-reference.md) · [Attack simulation playbook](docs/attack-simulation.md)

---

## Screenshots

### AWS — detections dashboard during the live test
Alarm status for all 13 detections and hit counts over the attack window.

![AWS detections dashboard](docs/screenshots/04-aws-detections-dashboard.png)

### AWS — CloudWatch alarms

![CloudWatch alarm list](docs/screenshots/05-aws-cloudwatch-alarms.png)

### AWS — GuardDuty findings
GuardDuty independently flagged the same root-credential use and CloudTrail stop that the custom detections caught, alongside the sample backdoor finding.

![GuardDuty findings](docs/screenshots/06-aws-guardduty-finding.png)

### Azure — Sentinel alerts, attack events, and SOC workbook

![Sentinel security alerts](docs/screenshots/01-security-alerts.png)
![Syslog attack events](docs/screenshots/02-syslog-attack-events.png)
![SOC workbook](docs/screenshots/03-soc-workbook.png)

---

## Lessons from Live Testing

Deploying the AWS stack and attacking it end to end found three bugs that `fmt`, `validate`, tfsec, checkov, and pattern unit tests all passed:

1. **auditd events never reached either SIEM.** cloud-init configured the audit 2.x syslog dispatcher (`path = builtin_syslog`). Ubuntu 22.04 ships audit 3.0.7, which logs `Unknown builtin builtin_syslog` once and keeps running without forwarding. Fixed in both clouds with `path = /sbin/audisp-syslog`. Rules were loaded and `audit.log` was full the whole time; the events just never left the box.
2. **The failed-sudo detection under-counted.** PAM logs one failure per sudo *command*, not per wrong password. The detection now counts both the PAM line and sudo's `N incorrect password attempts` summary, matching the Sentinel rule.
3. **A CloudTrail trail can't report its own shutdown.** `StopLogging` appears in CloudTrail Event history but is never delivered by the trail it stops. The detection now also matches `StartLogging`, which fired ~3 minutes after a stop/restart.

The root-account detection also fired on a real root console session during the test, and GuardDuty raised `Policy:IAMUser/RootCredentialUsage` for the same activity.

---

## Prerequisites

### Azure

| Tool | Notes |
|---|---|
| Terraform >= 1.5.0 | [Install](https://developer.hashicorp.com/terraform/install) |
| Azure CLI | [Install](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli) |
| Azure Subscription | Owner role required (policy assignment needs Owner) |

### AWS

| Tool | Notes |
|---|---|
| Terraform >= 1.5.0 | Same installation as above |
| AWS CLI v2 | [Install](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) |
| AWS Account | Free Tier covers all lab resources for 12 months |
| Credentials | IAM Identity Center (SSO) user with `AdministratorAccess` recommended (`aws configure sso`); never use root or long-lived access keys |

### Makefile (optional but recommended)

```bash
winget install GnuWin32.Make   # Windows
brew install make              # macOS
sudo apt install make          # Linux
```

---

## Quick Start

**Both Azure and AWS** ship two tfvars profiles each — pick whichever matches your account:

| Profile | File | Use when |
|---|---|---|
| Free trial | `terraform.tfvars.example` | New account, stretching free trial credit |
| Pay-as-you-go | `terraform.tfvars.payg.example` | Fully-activated account, not optimizing for trial credit |

The Azure PAYG profile enables Standard-SKU Bastion (native client + IP-based
connect) and longer log retention by default — see
[Cost Estimate](#cost-estimate) for the delta. The AWS PAYG profile enables
GuardDuty and Security Hub by default (instead of waiting on account
activation) and bumps log retention to 90 days. Both clouds' PAYG profiles
are plain `cp` swaps into `terraform.tfvars`; nothing else changes.

### Azure

```bash
# 1. Authenticate
az login
az account set --subscription "<your-subscription-id>"

# 2. Generate SSH key
ssh-keygen -t rsa -b 4096 -f ~/.ssh/azure_soc_key

# 3. Configure variables
cd environments/azure
cp terraform.tfvars.example terraform.tfvars       # free trial profile
# cp terraform.tfvars.payg.example terraform.tfvars  # or: pay-as-you-go profile
# Edit terraform.tfvars — set subscription_id and admin_ssh_public_key
cd ../..                     # back to repo root, where the Makefile is

# 4. Deploy
make deploy target=azure

# 5. Connect
#    Basic SKU:    Azure Portal → Resource Group → VM → Connect → Bastion
#    Standard SKU: az network bastion ssh --name <bastion-name> --resource-group <rg-name> \
#                    --target-resource-id <vm-resource-id> --auth-type ssh-key \
#                    --username azureadmin --ssh-key ~/.ssh/azure_soc_key
#    (requires: az extension add -n ssh)

# 6. Tear down
make destroy target=azure
```

### AWS

```bash
# 1. Authenticate (IAM Identity Center / SSO recommended)
aws configure sso            # one-time setup
aws sso login                # each session
aws sts get-caller-identity  # verify

# 2. Generate SSH key (or reuse your Azure key)
ssh-keygen -t rsa -b 4096 -f ~/.ssh/aws_soc_key

# 3. Configure variables
cd environments/aws
cp terraform.tfvars.example terraform.tfvars          # new/activating account
# cp terraform.tfvars.payg.example terraform.tfvars  # or: fully activated account
# Set admin_ssh_public_key and alert_email
# (free-trial profile: set enable_threat_detection = true once activated)
cd ../..                     # back to repo root, where the Makefile is

# 4. Deploy
make deploy target=aws

# 5. Confirm the "AWS Notification - Subscription Confirmation" email,
#    wait 5–10 min for cloud-init, then connect via SSM (no open ports)
terraform -chdir=environments/aws output -raw ssm_connect_command   # run what it prints

# 6. Trigger detections: docs/attack-simulation.md#aws-attack-simulation

# 7. Tear down — run before day 30 if GuardDuty/Security Hub are enabled
make destroy target=aws
```

---

## Key Outputs

### Azure

| Output | Description |
|---|---|
| `resource_group_name` | Resource group containing all lab resources |
| `vm_private_ip` | Private IP of the workload VM |
| `log_analytics_workspace_id` | Resource ID of the Log Analytics workspace |
| `sentinel_workspace_id` | Workspace where Sentinel is enabled |

### AWS

| Output | Description |
|---|---|
| `instance_id` | EC2 instance ID |
| `ssm_connect_command` | Exact CLI command to start an SSM session |
| `soc_dashboard_url` | Direct link to the CloudWatch SOC dashboard |
| `cloudtrail_arn` | ARN of the CloudTrail trail |
| `guardduty_detector_id` | GuardDuty detector ID (empty if threat detection disabled) |
| `detections_dashboard_url` | Direct link to the detections dashboard (alarm status + hits) |
| `detection_alarm_names` | CloudWatch alarm name for each detection |
| `alerts_topic_arn` | ARN of the SNS topic receiving all alerts |

---

## Cost Estimate

### Azure

| Resource | Approximate Monthly Cost |
|---|---|
| Azure Bastion Basic SKU | ~$140 |
| Standard_B2s VM (running 24/7) | ~$30 |
| Public IP (Standard) | ~$4 |
| Log Analytics (30-day retention) | ~$2–5 |
| VNet, NSGs, Managed Identity | Free |

> Running costs approximately **$5–6/day**. The $200 Azure free trial credit covers ~30+ days of continuous use. Run `terraform destroy` between sessions to avoid idle Bastion charges.

**Pay-as-you-go profile** (`terraform.tfvars.payg.example`): swaps Bastion to Standard SKU with native client + IP-based connect enabled, and bumps log retention to 90 days. Adds roughly **~$0.05–0.15/hr** on top of the Basic SKU cost — see [Azure Bastion pricing](https://azure.microsoft.com/en-us/pricing/details/azure-bastion/) for current rates — plus a small increase in Log Analytics ingestion/retention cost.

### AWS

| Resource | Free Tier | Cost after free tier |
|---|---|---|
| EC2 t3.micro | 750 hrs/month (12 months) | ~$8/month |
| GuardDuty | 30-day trial | Per GB analyzed |
| Security Hub | 30-day trial | Per finding |
| CloudTrail (mgmt events) | Free | Free |
| CloudWatch Logs | 5 GB/month | ~$0.50/GB |
| SSM Session Manager | Always free | Free |
| CloudWatch alarms (13) | 10 alarms free | ~$0.30/month for the other 3 |
| KMS key (SNS encryption) | — | ~$1/month, prorated hourly |
| SNS email + EventBridge (AWS events) | 1,000 emails/month free | Free at lab volume |

> AWS lab costs are **near zero** within Free Tier limits. Set a $5/month billing alert in AWS Budgets and run `terraform destroy` after each session. If using GuardDuty or Security Hub, destroy before day 30 on new accounts. On the pay-as-you-go profile (GuardDuty + Security Hub on by default), a $15/month budget alert is recommended instead — see `terraform.tfvars.payg.example`.

---

## Troubleshooting

**Azure: `SkuNotAvailable` error during VM creation**

B-series VMs have capacity restrictions in some regions. Set `vm_size = "Standard_D2s_v3"` in `terraform.tfvars`. If `East US` fails, try `location = "East US 2"`.

**Azure: Sentinel 409 Conflict on redeploy**

Azure soft-deletes Sentinel alert rule IDs with a cooldown before reuse. Wait 15 minutes before redeploying, or change your `prefix` to generate fresh resource names.

**AWS: `SubscriptionRequiredException` for GuardDuty or Security Hub**

Your account isn't fully activated yet. Credit card verification can take up to 24 hours on new accounts. Deploy with `enable_threat_detection = false` (the default) and set it to `true` once activated.

**AWS: `TargetNotConnected` when running SSM start-session**

The SSM agent installs via cloud-init on first boot — wait 3–4 minutes after `terraform apply` completes. Confirm EC2 Status Checks shows 2/2 passed before connecting.

**AWS: no alert emails**

Confirm the SNS subscription (check for the "Subscription Confirmation" email). Alarms also only email on a state *change*, so activity while an alarm is already in ALARM doesn't re-notify. More in [docs/troubleshooting.md](docs/troubleshooting.md#aws-issues).

**General: `terraform apply` fails partway through**

Re-run `terraform apply` — Terraform skips what already exists and only retries what failed. Most mid-deploy failures are transient API timing issues that resolve on retry.

---

## Repository Structure

```
multi-cloud-soc-terraform/
  environments/
    azure/          # Azure root module — providers, variables, main, outputs
    aws/            # AWS root module — providers, variables, main, outputs
  modules/
    azure/          # Azure child modules
      resource_group/
      network/
      compute/
      bastion/
      monitoring/
    aws/            # AWS child modules
      network/
      compute/
      bastion/      # SSM Session Manager config
      monitoring/   # GuardDuty, Security Hub, CloudTrail, CloudWatch
      detections/   # 13 metric filters + alarms, SNS/KMS alerting, GuardDuty routing
  docs/             # lab guide, attack simulation, detection references, troubleshooting
  Makefile          # make deploy target=azure|aws
  .github/
    workflows/
      terraform-ci.yml   # Validates + scans both clouds on every PR
```

---

## Roadmap

- [x] AWS detections with parity to the Sentinel rules, plus SNS/EventBridge alerting
- [ ] LLM-assisted alert triage (EventBridge → Lambda → Amazon Bedrock)
- [ ] Ingest AWS CloudTrail and GuardDuty into Sentinel for single-pane multi-cloud SIEM
- [ ] CloudTrail "log source silent" alarm to catch a trail stopped without restart
- [ ] GitHub Actions OIDC (no static credentials) and Terraform remote state
- [ ] Azure Activity Log detections to match the AWS CloudTrail ones

---

## License

MIT — see [LICENSE](LICENSE). Feel free to fork and adapt for your own lab environment.

---

## References

**Azure**
- [Microsoft Sentinel Documentation](https://learn.microsoft.com/en-us/azure/sentinel/)
- [Azure Bastion NSG Requirements](https://learn.microsoft.com/en-us/azure/bastion/bastion-nsg)
- [Azure Monitor Agent Overview](https://learn.microsoft.com/en-us/azure/azure-monitor/agents/azure-monitor-agent-overview)
- [Terraform AzureRM Provider](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs)

**AWS**
- [SSM Session Manager Setup](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-getting-started.html)
- [GuardDuty Documentation](https://docs.aws.amazon.com/guardduty/latest/ug/what-is-guardduty.html)
- [Security Hub Documentation](https://docs.aws.amazon.com/securityhub/latest/userguide/what-is-securityhub.html)
- [CloudWatch Metric Filter Pattern Syntax](https://docs.aws.amazon.com/AmazonCloudWatch/latest/logs/FilterAndPatternSyntax.html)
- [CIS AWS Foundations Benchmark — CloudWatch monitoring controls](https://docs.aws.amazon.com/securityhub/latest/userguide/cis-aws-foundations-benchmark.html)
- [Terraform AWS Provider](https://registry.terraform.io/providers/hashicorp/aws/latest/docs)

**General**
- [MITRE ATT&CK Framework](https://attack.mitre.org/)
- [Atomic Red Team](https://github.com/redcanaryco/atomic-red-team)
- [tfsec — Terraform Security Scanner](https://github.com/aquasecurity/tfsec)
- [checkov — IaC Security Scanner](https://github.com/bridgecrewio/checkov)
