# Non-production auto-stop

A CoverOps Marketplace kit. Stops the EC2 instances, RDS instances and Aurora clusters you tag `AutoStop=true` at 20:00 IST and starts them at 08:00 IST, Monday to Friday, so staging and development don't run all night and all weekend. That is about 60 of the week's 168 hours: up to 64% off their compute bill. Terraform ≥ 1.6 or OpenTofu ≥ 1.6, AWS provider 6.x. Apache 2.0.

> Status: **v0.2.0, tested on 2026-11-12**: applied, re-planned with no changes and destroyed on a sandbox AWS account (ap-south-1), nothing left behind. Run `terraform plan` before you apply it to your account.

## What it creates

| Resource | Why | Cost |
|---|---|---|
| Lambda function (Python, arm64, 128 MB) | Finds the tagged instances and stops or starts them | Free tier (about 44 runs a month) |
| IAM role for the function, allowed to stop and start only instances carrying the tag | Least privilege: it can't touch anything untagged | Free |
| CloudWatch log group, 30-day retention | A record of what was stopped and started | Free tier; a few KB a month |
| EventBridge Scheduler group + stop and start schedules (IST) | Runs the function at office hours | Free tier (14 million invocations a month) |
| IAM role for the scheduler, allowed only to invoke the function and write to its failed-runs queue | Least privilege | Free |
| SNS topic + email subscription per `alert_emails` address | Emails you when a run fails | Free tier |
| CloudWatch alarm "run failed" (function errors ≥ 1 in 5 minutes) | An instance would not stop or start | About ₹8 a month |
| CloudWatch alarm "run not delivered" + SQS queue for undelivered runs | The scheduler could not run the function at all | About ₹8 a month; the queue is free tier |

**Estimated monthly cost: about ₹20** (estimate, at AWS list prices: two alarms at $0.10 each). It saves money: a `t3.medium` and a `db.t3.medium` in Mumbai stopped 108 hours a week save about ₹5,000 a month (estimate).

## Mandatory tags
Everything the kit creates carries `Project`, `Environment`, `Owner`, `CostCentre`, `ManagedBy` and `Kit`.

## Use

```hcl
module "autostop" {
  source = "github.com/Cover-Ops/terraform-aws-nonprod-autostop?ref=v0.2.0"

  project      = "acme"
  environment  = "development"
  owner        = "platform@acme.example"
  alert_emails = ["platform@acme.example"]
}
```

Then tag what should sleep: `AutoStop = "true"` on the EC2 instance, RDS instance or Aurora cluster. Full example: [`examples/basic`](examples/basic).

## Inputs

| Name | Description | Default |
|---|---|---|
| `project` | Short product/company name (lowercase, digits, hyphens) | required |
| `environment` | `staging` or `development` (not production, on purpose) | required |
| `owner` | Team or email that answers for spend | required |
| `alert_emails` | Who is emailed when a run fails (at least one) | required |
| `cost_centre` | Budget line for the CostCentre tag | `engineering` |
| `tag_key` | Tag key that opts an instance in | `AutoStop` |
| `tag_value` | Tag value that opts an instance in | `true` |
| `stop_schedule` | When to stop (Scheduler cron, in `timezone`) | `cron(0 20 ? * MON-FRI *)` |
| `start_schedule` | When to start | `cron(0 8 ? * MON-FRI *)` |
| `timezone` | Time zone of the schedules | `Asia/Kolkata` |
| `kms_key_arns` | Your own KMS keys on tagged instances' disks (see Limits) | `[]` |
| `skip_dates` | Dates with no morning start, e.g. holidays | `[]` |
| `extra_tags` | More tags on everything | `{}` |

## Outputs
`tags`, `function_name`, `schedule_group`, `alert_topic_arn`.

## When a run fails

Each address in `alert_emails` gets an email from AWS asking to confirm the subscription: click it once, or no alert reaches you.

You then get an email titled `ALARM: "<project>-<environment>-autostop-run-failed"` within about 5 minutes of a failed run, and an `OK` email when the next run succeeds. What to check:

1. Open the log group `/aws/lambda/<project>-<environment>-autostop`. The last line of the run lists `done`, `skipped` and `failed`, with the AWS error for each failed instance (for example `UnauthorizedOperation`, or a KMS key the function may not use).
2. Fix the cause, then run the function by hand with `{"action": "stop"}` or `{"action": "start"}` so nothing is left running.

`ALARM: "...-run-not-delivered"` means the scheduler could not call the function at all (deleted function, changed role). The failed request waits in the SQS queue `<project>-<environment>-autostop-failed-runs` for 14 days; delete the message once fixed, or the alarm stays on.

## Good to know
- It works in the region you apply it in. Apply it once per region you use.
- Test it without waiting for 20:00: run the function from the Lambda console with `{"action": "stop"}`, then `{"action": "start"}`.
- Working late? Start the instance by hand; it stops again at the next 20:00. To keep one running, remove its tag (or set it to anything but `true`).
- Stopped instances still pay for their disks and Elastic IPs; only compute stops.
- `python test_autostop.py` checks the function's logic offline.

## Limits

What AWS will not let it do, and what the kit does instead. Every skip is written to the log with its reason (the run's last line lists `done`, `skipped` and `failed`).

| Case | What happens |
|---|---|
| EC2 instance in an Auto Scaling group (`aws:autoscaling:groupName` tag) | **Skipped.** Stopping it would make the group replace it. Scale the group to zero on a schedule instead. |
| Spot instance | **Skipped.** |
| Instance-store root volume | **Skipped.** AWS cannot stop these. |
| EC2 disks encrypted with your own KMS key | Starting fails (and alerts) unless the key is in `kms_key_arns`, which grants the function `kms:CreateGrant` on it for AWS services only. The default `aws/ebs` key needs nothing. |
| RDS read replica, or an RDS instance that has read replicas | **Skipped.** RDS cannot stop either. |
| RDS SQL Server in Multi-AZ | **Skipped.** RDS cannot stop it. |
| Aurora | Tag the **cluster**, not its instances: the whole cluster stops and starts. Tags on Aurora instances are ignored. Aurora Serverless v1 and replica clusters are skipped. DocumentDB and Neptune clusters are left alone. |
| RDS and Aurora stopped for 7 days | AWS starts them again by itself. The weekday schedule never reaches 7 days, but a long `skip_dates` run can: check after a long holiday. |
| Public holidays | List them in `skip_dates` (`YYYY-MM-DD`, in `timezone`): that morning nothing is started; the evening stop still runs. Or start by hand / remove the tag. |
| Global Aurora databases and anything else AWS refuses | The call fails, the run carries on with the rest, and the "run failed" alarm emails you with the AWS error in the log. |

## Support
Open an issue on GitHub. Want Coverops engineers to apply it for you? ₹19,999 + GST per kit, or the fee back if it doesn't apply cleanly: marketplace.coverops.dev.
