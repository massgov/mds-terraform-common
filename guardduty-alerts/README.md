# New GuardDuty IAM user and role finding notifications

Receives GuardDuty events from the current account/region's default EventBridge
bus. A Lambda filters findings and publishes the same readable JSON message to
separate SNS topics for Teams and email.
Add the `topic_arn` output to the existing Teams alerts module's `topic_map`.

Set `email_recipients` to subscribe email addresses or mailing lists to the
dedicated `${name}-email` topic. After deployment, each recipient must confirm the
SNS subscription using the emailed confirmation link. Email alerts are not
delivered until that subscription is confirmed.
Existing topics and subscriptions are unchanged.
Findings already recorded as notified before email was added are not emailed
retroactively when later updates arrive.

- Resource type stays `AccessKey`. By default, only identity types `IAMUser` and
  `AssumedRole` are included. Set `user_types` to narrow or expand that identity
  list. Both EventBridge and the Lambda enforce the configured filters.
- Findings created before the first deployment are ignored, including later updates.
- The first event received for each new finding ARN sends a notification, even if
  GuardDuty has already aggregated multiple occurrences into that event.
- A DynamoDB table retains notified ARNs per destination without expiry, so later updates and
  ordinary redeliveries do not send another notification.
- The activation time is saved in Terraform state and stays fixed across updates.
  Keep both that state and the DynamoDB records to preserve this behavior.
- All severities are included by default. There is no historical backfill.

The filter runs one invocation at a time. It records each destination after SNS
accepts its message, allowing failed publishes to retry without normally resending
to the successful destination. Both destinations are attempted even if one fails.
SNS acceptance does not prove delivery to the mailbox or Teams channel.
SNS and Lambda use at-least-once
delivery: a failure between publish and recording the ARN, or downstream
redelivery, can still produce a duplicate. This is not an exactly-once guarantee.

The module uses the caller's AWS provider account and region. Findings in other
regions/accounts need their own rules or forwarding to this event bus.
GuardDuty must already be enabled;
this module does not create or change its detector or existing notifications.

## Usage

```hcl
module "guardduty_alerts" {
  source = "git::https://github.com/massgov/mds-terraform-common.git//guardduty-alerts?ref=jimmy%2FDP-49715%2FGuard_duty_alerts"
  name   = "my-guardduty-alerts"

  email_recipients = ["security@example.com"]
}
```

All inputs are optional. The example supplies a unique name and an email
recipient; omit any other input to use the defaults below. Use a different name for each instance in an account/region.

For example, to send only high-severity findings for assumed roles from one
account, add:

```hcl
user_types            = ["AssumedRole"]
min_severity          = 7
account_ids           = ["123456789012"]
finding_type_prefixes = ["UnauthorizedAccess:", "PrivilegeEscalation:"]
notification_subject  = "High severity IAM role finding"
log_retention_in_days = 90
tags                  = { application = "security" }
```

## Inputs

| Input                            | Default                              | Purpose                                                                                                                               |
| -------------------------------- | ------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------- |
| `name`                           | `"guardduty-alerts"`                 | Resource name prefix; 1-58 letters, digits, underscores or hyphens. Changing it renames resources and can replace the tracking table. |
| `email_recipients`               | `[]`                                 | Email addresses or mailing lists to subscribe. Each must confirm.                                                                     |
| `enabled`                        | `true`                               | Enable or disable the EventBridge rule. Resources are kept; queued invocations may still run.                                         |
| `user_types`                     | `["IAMUser", "AssumedRole"]`         | Allowed case-sensitive IAM identity types. Root and federated identities are excluded by default.                                     |
| `min_severity`                   | `0`                                  | Inclusive severity threshold, 0-10. Zero includes all severities.                                                                     |
| `finding_type_prefixes`          | `[]`                                 | Match any of these case-sensitive finding type prefixes; empty means unrestricted.                                                    |
| `account_ids`                    | `[]`                                 | Match any of these 12-digit finding account IDs; empty means all accounts whose findings reach this bus.                              |
| `notification_subject`           | `"New AWS GuardDuty finding"`        | SNS subject for both destinations; 1-99 characters without line breaks.                                                               |
| `topic_display_name`             | `"New GuardDuty Findings"`           | Teams SNS topic display name.                                                                                                         |
| `email_topic_display_name`       | `"New GuardDuty IAM Findings Email"` | Email SNS topic display name.                                                                                                         |
| `lambda_timeout`                 | `30`                                 | Filter timeout, in whole seconds from 1 to 900.                                                                                       |
| `lambda_memory_size`             | `128`                                | Filter memory, in whole MB from 128 to 10240.                                                                                         |
| `log_retention_in_days`          | `30`                                 | A CloudWatch-supported retention period; `0` retains logs indefinitely.                                                               |
| `point_in_time_recovery_enabled` | `true`                               | DynamoDB point-in-time recovery for notification records.                                                                             |
| `tags`                           | `{}`                                 | Additional tags on taggable resources, overriding matching provider default tags.                                                     |

Filters are combined with AND; values within each list are combined with OR.
Account filtering uses the finding's `detail.accountId`, which can differ from
the EventBridge envelope account in centralized GuardDuty setups.

Changing filters affects future events. A post-activation finding that has never
been notified can become eligible on a subsequent event after a filter change.
Already-notified findings remain suppressed. Disabling and re-enabling the rule
does not reset the activation time or notification records.

Serialized execution (concurrency one), permanent notification tracking, and the
initial activation cutoff remain fixed to preserve new-findings-only delivery.
The Teams card name and icon are configured by the consuming Teams module's
`topic_map` entry.

Append this entry to the existing Teams alerts module's `topic_map`, keeping its
other entries:

```hcl
{
  topic_arn  = module.guardduty_alerts.topic_arn
  human_name = "AWS GuardDuty"
  icon_url   = "https://img.icons8.com/color/100/general-warning-sign.png"
}
```

The `topic_arn` output is for Teams; `email_topic_arn` identifies the separate email
topic. The module requires Terraform 1.7.x, AWS provider 6.x, and archive provider
2.7 or later within 2.x. Use a published release tag in the source URL once this
module is released.

## Verification

Run the local filtering tests with:

```sh
node --test guardduty-alerts/tests/index.test.js
terraform -chdir=guardduty-alerts init -backend=false
terraform -chdir=guardduty-alerts test
```

The Terraform tests use mocked providers and plan-only runs. They check defaults,
overrides, and input validation without accessing AWS or creating resources.

After deployment and email confirmation, generate a GuardDuty sample finding and
verify its Teams card and email.
Redelivering that finding's event should not publish another SNS message. Also
verify an update to a finding created before activation is ignored. Sample finding
generation changes AWS data and is a separate deployment verification step.
