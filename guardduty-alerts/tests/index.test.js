const { test } = require("node:test");
const assert = require("node:assert/strict");
const { createHandler } = require("../src/index");

function event(overrides = {}) {
  return {
    source: "aws.guardduty",
    "detail-type": "GuardDuty Finding",
    region: "us-east-1",
    account: "123456789012",
    detail: {
      arn: "arn:aws:guardduty:us-east-1:123456789012:detector/detector-id/finding/finding-id",
      id: "finding-id",
      createdAt: "2026-12-01T00:01:00Z",
      updatedAt: "2026-12-01T00:01:00Z",
      title: "Example finding",
      description: "Example finding description",
      severity: 2,
      type: "Recon:IAMUser/MaliciousIPCaller",
      resource: {
        resourceType: "AccessKey",
        accessKeyDetails: { userType: "IAMUser", userName: "example-user" },
      },
      service: { count: 1 },
      ...overrides,
    },
  };
}

function setup(overrides = {}) {
  const notified = new Set();
  const messages = [];
  const handler = createHandler({
    activatedAt: "2026-12-01T00:00:00Z",
    destinations: [{ id: "teams", topicArn: "teams-topic" }],
    getFinding: async (arn) => notified.has(arn),
    publish: async (message) => messages.push(message),
    recordFinding: async (arn) => notified.add(arn),
    ...overrides,
  });
  return { handler, notified, messages };
}

test("publishes a new finding with readable fields, including low severity", async () => {
  const { handler, notified, messages } = setup();
  const findingEvent = event();
  await handler(findingEvent);
  assert.equal(messages.length, 1);
  assert(notified.has(findingEvent.detail.arn));
  const message = JSON.parse(messages[0].Message);
  assert.equal(message.Title, findingEvent.detail.title);
  assert.equal(message.Severity, 2);
  assert.equal(message.Account, findingEvent.account);
  assert.equal(message.Region, findingEvent.region);
  assert.equal(message["IAM identity"], "example-user");
  assert.equal(message["Identity type"], "IAMUser");
  assert(message["GuardDuty console"].includes("finding-id"));
});

test("includes assumed IAM role findings", async () => {
  const { handler, messages } = setup();
  await handler(
    event({
      resource: {
        resourceType: "AccessKey",
        accessKeyDetails: { userType: "AssumedRole", userName: "example-role" },
      },
    }),
  );
  assert.equal(messages.length, 1);
  assert.equal(JSON.parse(messages[0].Message)["IAM identity"], "example-role");
});

test("excludes other resources even when IAM identity details are present", async () => {
  const { handler, messages, notified } = setup();
  for (const resourceType of [
    "Instance",
    "S3Bucket",
    "KubernetesCluster",
    "Lambda",
    undefined,
  ]) {
    await handler(
      event({
        resource: {
          resourceType,
          accessKeyDetails: { userType: "IAMUser", userName: "example-user" },
        },
      }),
    );
  }
  assert.equal(messages.length, 0);
  assert.equal(notified.size, 0);
});

test("excludes root, federated users, and missing identity information", async () => {
  const { handler, messages, notified } = setup();
  for (const userType of ["Root", "FederatedUser", "AWSService", undefined]) {
    await handler(
      event({
        resource: { resourceType: "AccessKey", accessKeyDetails: { userType } },
      }),
    );
  }
  await handler(event({ resource: { resourceType: "AccessKey" } }));
  await handler(event({ resource: undefined }));
  assert.equal(messages.length, 0);
  assert.equal(notified.size, 0);
});

test("does not lose a new finding whose first event contains multiple occurrences", async () => {
  const { handler, messages } = setup();
  await handler(event({ service: { count: 5 } }));
  assert.equal(messages.length, 1);
});

test("ignores findings created before activation even when updated afterward", async () => {
  const { handler, messages, notified } = setup();
  await handler(
    event({
      createdAt: "2026-11-30T23:59:59Z",
      updatedAt: "2026-12-01T01:00:00Z",
      service: { count: 8 },
    }),
  );
  assert.equal(messages.length, 0);
  assert.equal(notified.size, 0);
});

test("suppresses repeated deliveries and subsequent updates to a notified finding", async () => {
  const { handler, messages } = setup();
  await handler(event());
  await handler(event());
  await handler(
    event({
      updatedAt: "2026-12-01T06:00:00Z",
      service: { count: 12 },
      severity: 8,
    }),
  );
  assert.equal(messages.length, 1);
});

test("sends a separate notification for each distinct finding ARN", async () => {
  const { handler, messages } = setup();
  await handler(event());
  await handler(event({ arn: `${event().detail.arn}-other`, id: "other" }));
  assert.equal(messages.length, 2);
});

test("a failed publish remains eligible for retry", async () => {
  let attempts = 0;
  const { handler, notified } = setup({
    publish: async () => {
      attempts += 1;
      if (attempts === 1) throw new Error("SNS unavailable");
    },
  });
  await assert.rejects(handler(event()), /SNS unavailable/);
  assert.equal(notified.size, 0);
  await handler(event());
  assert.equal(attempts, 2);
  assert(notified.has(event().detail.arn));
});

test("a failed lookup does not publish an unchecked finding", async () => {
  const { handler, messages } = setup({
    getFinding: async () => {
      throw new Error("DynamoDB unavailable");
    },
  });
  await assert.rejects(handler(event()), /DynamoDB unavailable/);
  assert.equal(messages.length, 0);
});

test("rejects missing or invalid creation timestamps", async () => {
  const { handler, messages } = setup();
  await assert.rejects(
    handler(event({ createdAt: undefined })),
    /creation timestamp/,
  );
  await assert.rejects(
    handler(event({ createdAt: "invalid" })),
    /creation timestamp/,
  );
  assert.equal(messages.length, 0);
});

test("rejects an invalid activation timestamp", () => {
  assert.throws(
    () => setup({ activatedAt: "invalid" }),
    /activation timestamp/,
  );
});

const destinations = [
  { id: "teams", topicArn: "teams-topic" },
  { id: "email", topicArn: "email-topic" },
];

test("sends the same new finding to Teams and email, suppressing later updates", async () => {
  const { handler, messages } = setup({ destinations });
  await handler(event());
  await handler(event({ service: { count: 9 } }));
  assert.deepEqual(
    messages.map(({ TopicArn }) => TopicArn),
    ["teams-topic", "email-topic"],
  );
  assert.equal(messages[0].Message, messages[1].Message);
});

for (const failedTopic of ["teams-topic", "email-topic"]) {
  test(`retries only the failed destination when ${failedTopic} fails`, async () => {
    const attempts = [];
    let fail = true;
    const { handler } = setup({
      destinations,
      publish: async ({ TopicArn }) => {
        attempts.push(TopicArn);
        if (TopicArn === failedTopic && fail) {
          fail = false;
          throw new Error("SNS unavailable");
        }
      },
    });
    await assert.rejects(handler(event()), /SNS unavailable/);
    assert.deepEqual(attempts, ["teams-topic", "email-topic"]);
    await handler(event());
    assert.deepEqual(attempts, ["teams-topic", "email-topic", failedTopic]);
    await handler(event());
    assert.equal(attempts.length, 3);
  });
}

test("existing notification records prevent backfill to either destination", async () => {
  const { handler, notified, messages } = setup({ destinations });
  notified.add(event().detail.arn);
  await handler(event());
  assert.equal(messages.length, 0);
});

test("historical and out-of-scope findings reach neither destination", async () => {
  const { handler, messages } = setup({ destinations });
  await handler(event({ createdAt: "2026-11-30T23:59:59Z" }));
  await handler(event({ resource: { resourceType: "Instance" } }));
  assert.equal(messages.length, 0);
});

test("custom severity is inclusive and excludes lower-severity findings", async () => {
  const { handler, messages, notified } = setup({
    minSeverity: 5,
    destinations,
  });
  await handler(event({ severity: 4.9 }));
  assert.equal(notified.size, 0);
  await handler(event({ severity: 5 }));
  assert.equal(messages.length, 2);
});

test("custom identity selection can narrow the default scope to roles", async () => {
  const { handler, messages } = setup({ userTypes: ["AssumedRole"] });
  await handler(event());
  assert.equal(messages.length, 0);
  await handler(
    event({
      resource: {
        resourceType: "AccessKey",
        accessKeyDetails: { userType: "AssumedRole", userName: "example-role" },
      },
    }),
  );
  assert.equal(messages.length, 1);
});

test("additional identity types require explicit configuration", async () => {
  const { handler, messages } = setup({ userTypes: ["Root"] });
  await handler(
    event({
      resource: {
        resourceType: "AccessKey",
        accessKeyDetails: { userType: "Root", userName: "root" },
      },
    }),
  );
  assert.equal(messages.length, 1);
});

test("finding prefixes use case-sensitive OR matching", async () => {
  const { handler, messages } = setup({
    findingTypePrefixes: ["Recon:", "UnauthorizedAccess:"],
  });
  await handler(event({ type: "recon:IAMUser/MaliciousIPCaller" }));
  await handler(event({ type: "Discovery:IAMUser/AnomalousBehavior" }));
  assert.equal(messages.length, 0);
  await handler(event({ type: "UnauthorizedAccess:IAMUser/TorIPCaller" }));
  assert.equal(messages.length, 1);
});

test("account filtering uses the finding account, not the event envelope account", async () => {
  const { handler, messages } = setup({ accountIds: ["222222222222"] });
  await handler(event({ accountId: "123456789012" }));
  assert.equal(messages.length, 0);
  await handler(event({ accountId: "222222222222" }));
  assert.equal(messages.length, 1);
  assert.equal(JSON.parse(messages[0].Message).Account, "222222222222");
});

test("custom notification subject is used for both destinations", async () => {
  const { handler, messages } = setup({
    destinations,
    notificationSubject: "Security finding",
  });
  await handler(event());
  assert.deepEqual(
    messages.map(({ Subject }) => Subject),
    ["Security finding", "Security finding"],
  );
});

test("custom filters still exclude historical findings and notified updates", async () => {
  const { handler, messages } = setup({
    minSeverity: 5,
    findingTypePrefixes: ["Recon:"],
  });
  await handler(event({ severity: 9, createdAt: "2026-11-30T23:59:59Z" }));
  assert.equal(messages.length, 0);
  await handler(event({ severity: 5 }));
  await handler(event({ severity: 9, service: { count: 10 } }));
  assert.equal(messages.length, 1);
});
