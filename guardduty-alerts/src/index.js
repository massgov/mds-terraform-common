const assert = require("node:assert/strict");

function createHandler({
  getFinding,
  publish,
  recordFinding,
  activatedAt,
  destinations,
  userTypes = ["IAMUser", "AssumedRole"],
  minSeverity = 0,
  findingTypePrefixes = [],
  accountIds = [],
  notificationSubject = "New AWS GuardDuty finding",
}) {
  const activation = Date.parse(activatedAt);
  assert(Number.isFinite(activation), "Invalid activation timestamp");

  return async (event) => {
    assert.equal(event.source, "aws.guardduty");
    assert.equal(event["detail-type"], "GuardDuty Finding");
    const finding = event.detail;
    assert(finding?.arn && finding.id, "Missing finding identity");
    const resource = finding.resource;
    const identity = resource?.accessKeyDetails;
    if (resource?.resourceType !== "AccessKey") return;
    if (!userTypes.includes(identity?.userType)) return;
    if (!Number.isFinite(finding.severity) || finding.severity < minSeverity)
      return;
    if (
      findingTypePrefixes.length &&
      !findingTypePrefixes.some((prefix) => finding.type?.startsWith(prefix))
    )
      return;
    if (accountIds.length && !accountIds.includes(finding.accountId)) return;

    const created = Date.parse(finding.createdAt);
    assert(Number.isFinite(created), "Invalid finding creation timestamp");

    if (created < activation) return;
    // The original ARN record means this finding was already fully notified.
    // Preserve those records when adding email so updates cannot cause backfill.
    if (await getFinding(finding.arn)) return;

    const region = finding.region || event.region;
    const account = finding.accountId || event.account;
    const consoleUrl = `https://console.aws.amazon.com/guardduty/home?region=${encodeURIComponent(region)}#/findings?search=id%3D${encodeURIComponent(finding.id)}`;

    const message = {
      Subject: notificationSubject,
      Message: JSON.stringify({
        Title: finding.title,
        Description: finding.description,
        Severity: finding.severity,
        Type: finding.type,
        Account: account,
        Region: region,
        "IAM identity": identity.userName,
        "Identity type": identity.userType,
        "Finding ID": finding.id,
        "Created at": finding.createdAt,
        "GuardDuty console": consoleUrl,
      }),
    };

    const errors = [];
    for (const { id, topicArn } of destinations) {
      const deliveryKey = `${finding.arn}#${id}`;
      try {
        if (await getFinding(deliveryKey)) continue;
        await publish({ TopicArn: topicArn, ...message });
        // Record each accepted publish separately so partial failures can retry.
        await recordFinding(deliveryKey);
      } catch (error) {
        // Attempt the other destination even if this one fails.
        errors.push(error);
      }
    }
    if (errors.length === 1) throw errors[0];
    if (errors.length > 1)
      throw new AggregateError(errors, "GuardDuty notifications failed");
    await recordFinding(finding.arn);
  };
}

let runtimeHandler;

exports.handler = async (event) => {
  if (!runtimeHandler) {
    // These clients are included in the Lambda Node.js runtime.
    const {
      DynamoDBClient,
      GetItemCommand,
      PutItemCommand,
    } = require("@aws-sdk/client-dynamodb");
    const { SNSClient, PublishCommand } = require("@aws-sdk/client-sns");
    const dynamodb = new DynamoDBClient({});
    const sns = new SNSClient({});
    const TableName = process.env.FINDINGS_TABLE;

    runtimeHandler = createHandler({
      activatedAt: process.env.ACTIVATED_AT,
      userTypes: JSON.parse(
        process.env.USER_TYPES ?? '["IAMUser","AssumedRole"]',
      ),
      minSeverity: Number(process.env.MIN_SEVERITY ?? 0),
      findingTypePrefixes: JSON.parse(
        process.env.FINDING_TYPE_PREFIXES ?? "[]",
      ),
      accountIds: JSON.parse(process.env.ACCOUNT_IDS ?? "[]"),
      notificationSubject:
        process.env.NOTIFICATION_SUBJECT ?? "New AWS GuardDuty finding",
      destinations: [
        { id: "teams", topicArn: process.env.TOPIC_ARN },
        { id: "email", topicArn: process.env.EMAIL_TOPIC_ARN },
      ],
      getFinding: async (arn) => {
        const result = await dynamodb.send(
          new GetItemCommand({
            TableName,
            Key: { finding_arn: { S: arn } },
            ConsistentRead: true,
          }),
        );
        return Boolean(result.Item);
      },
      publish: (message) =>
        sns.send(
          new PublishCommand({
            ...message,
          }),
        ),
      recordFinding: (arn) =>
        dynamodb.send(
          new PutItemCommand({
            TableName,
            Item: { finding_arn: { S: arn } },
          }),
        ),
    });
  }

  return runtimeHandler(event);
};

exports.createHandler = createHandler;
