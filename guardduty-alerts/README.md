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

- Only findings with resource type `AccessKey` and identity type `IAMUser` or
  `AssumedRole` are included. Both EventBridge and the Lambda enforce this scope.
  Root credentials, federated users, and findings for other resources are excluded.
- Findings created before the first deployment are ignored, including later updates.
- The first event received for each new finding ARN sends a notification, even if
  GuardDuty has already aggregated multiple occurrences into that event.
- A DynamoDB table retains notified ARNs per destination without expiry, so later updates and
  ordinary redeliveries do not send another notification.
- The activation time is saved in Terraform state and stays fixed across updates.
  Keep both that state and the DynamoDB records to preserve this behavior.
- There is no severity filter and no historical backfill.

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
```

After deployment and email confirmation, generate a GuardDuty sample finding and
verify its Teams card and email.
Redelivering that finding's event should not publish another SNS message. Also
verify an update to a finding created before activation is ignored. Sample finding
generation changes AWS data and is a separate deployment verification step.
