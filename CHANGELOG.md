# Changelog

Semantic versions. Every release lists its sandbox test result.

## 0.2.0 (2026-11-11)
- Failed runs email you (#4): an SNS topic, a CloudWatch alarm on function errors and one on runs the scheduler could not deliver (dead-letter SQS queue). New required input `alert_emails`; new output `alert_topic_arn`.
- Cases where it silently did the wrong thing (#5): Auto Scaling, Spot and instance-store instances, RDS read replicas (and their sources) and SQL Server Multi-AZ are skipped with a reason in the log. Aurora clusters tagged `AutoStop=true` now stop and start as a whole. New inputs `kms_key_arns` (grant for instances on your own KMS keys) and `skip_dates` (holidays). README "Limits" section.
- Sandbox test: **passed 2026-11-12** (AWS ap-south-1: apply, re-plan with no changes, destroy, nothing left).

## 0.1.0 (2026-11-10)
- First release: stops EC2 and RDS instances tagged `AutoStop=true` at 20:00 IST and starts them at 08:00 IST, Monday to Friday, with EventBridge Scheduler and a small Lambda function. Roles limited to tagged instances.
- Mandatory tags on everything: Project, Environment, Owner, CostCentre, ManagedBy, Kit.
- Sandbox test: **not run yet**.
