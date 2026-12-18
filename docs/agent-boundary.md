# Agent boundary (recommended)

**In short:** the Agent tier can do what its role allows, limited by the boundary on its credsd
credential. This repo ships one example boundary,
[`examples/agent-boundary-readonly.example.json`](https://github.com/Qbandev/credsd-app/blob/main/examples/agent-boundary-readonly.example.json).
It is a starting point, not a policy for your organization. Review it against your own accounts and
apply it yourself. The app calls the boundary **Policy** (Settings → Profiles → Policy). Until one
is set, Settings shows "No policy yet. Agent can do everything its role allows."

This is the deep reference for the **Agent** tier's security boundary. The main
[`README.md`](https://github.com/Qbandev/credsd-app#readme) summarises it; this file explains exactly what the boundary does, what it
does **not** stop, and how to set it with `creds`.

## What a boundary is

**A creds boundary** on the Agent credential is a **scope-down policy that credsd attaches when it
issues the credential**, through `sts:GetScopedCredentials`. credsd applies it once, at issuance; AWS
then **evaluates it on every API call** the resulting credentials make, so the effective permission
is always the intersection of the role's permissions and this policy
([AWS scope-down policies](https://docs.aws.amazon.com/IAM/latest/UserGuide/access_policies.html#policies_scope-down)).
It is **not** an IAM *permissions boundary* (which is attached to an IAM user or role inside IAM) and
**not** a session policy you pass yourself on an `AssumeRole` call — credsd attaches it for you. The
role must itself allow `sts:GetScopedCredentials` or credsd refuses with `SCOPE_DENIED`. (Ref: the
credsd boundary / scope-down docs at [aws/credential-daemon](https://github.com/aws/credential-daemon).)
Giving the Agent credential a scope-down policy, such as the read-only example below, is the
recommended way to turn "access for AI agents and scripts, within its policy" into an enforced
ceiling on the credential — but read the **Same-user limit** below for what it does and does not
stop.

"Read-only" here means **read-only for AWS control-plane APIs, and only within the scope-down
policy**: the policy caps the AWS API actions the credential may call. It does **not** reach
data-plane access that AWS governs outside IAM, and it does **not** change the caller's *identity*.
`sts:GetCallerIdentity` requires no permission and cannot be denied by any policy, and the scoped
session still presents the **underlying role's identity** (its role ARN). So any system that
authorises by AWS IAM *identity* rather than by the scoped permissions sees the **full role**, not
the narrowed one:

- **EKS.** `eks:Describe*` / `eks:List*` let the agent read cluster *metadata* through the AWS API,
  but what it can do **inside** a cluster (the Kubernetes API) is decided by that cluster's
  Kubernetes RBAC and its EKS access entries / `aws-auth` mapping — which key off the role ARN, not
  the scope-down policy. A role ARN mapped to a broad Kubernetes group can read or change in-cluster
  resources regardless of this policy. Map any Agent-allowed role **only** to the read-only
  [`AmazonEKSViewPolicy`](https://docs.aws.amazon.com/eks/latest/userguide/access-policies.html)
  access policy (never an admin/edit policy, and never one granting access to Kubernetes Secrets),
  and scope it to the needed namespaces.
- **HashiCorp Vault AWS IAM auth** (and anything like it) authenticates by the caller's role ARN
  too, so it will bind the Agent session to whatever Vault role that ARN maps to — again, the AWS
  scope-down policy has no say. Do not map an Agent role to a Vault role with secret access.

If an agent must not reach a cluster or a secrets store, scope it **there** (EKS access policy, Vault
role) as well — do not rely on the AWS-side scope-down policy alone.

**Use a separate IAM role for the Agent tier.** Because these systems authorise by role ARN, give
the Agent tier its **own** role rather than sharing one with Personal. If both tiers assume the same
role and you make that role EKS view-only (or restrict it in Vault), you also limit your Personal
access — and, conversely, any in-cluster/Vault permission you keep for Personal is handed to the
Agent session too. A dedicated Agent role lets you make it EKS view-only (and give it no Vault
secret access) without touching your Personal tier.

## Setting a boundary

credsd-app ships **no org-specific policy** and never sets a boundary on its own. You set it in one of
two ways, and both run `creds boundary set` under the hood:

- **In the app.** **Settings → Profiles → Policy** has **Save template…** (writes the example policy
  below so you can edit it), **Load policy JSON…** (checks the file locally, then applies it; it
  reads **Replace…** once a policy is set), and **Remove…** (asks you to confirm first). Agent must
  be signed in, because creds checks the policy with AWS using that session.
- **With creds directly**, using credsd 0.4.x:

```bash
creds boundary set --credential <agent credential name> --policy file://<path-to-policy.json>
creds boundary show --credential <agent credential name>
creds boundary unset --credential <agent credential name>
```

Adding a *first* boundary needs no creds approval; **replacing or removing** one needs creds
approval. AWS validates the policy before it is stored, so a malformed policy is rejected at
`set` time. You can also validate a policy yourself with [IAM Access Analyzer](https://docs.aws.amazon.com/IAM/latest/UserGuide/access-analyzer-policy-validation.html)
before you apply it:

```bash
aws accessanalyzer validate-policy --policy-type IDENTITY_POLICY --policy-document file://<path-to-policy.json>
```

The boundary status is shown in **Settings → Profiles → Policy**, as a status line only — it never
gates a sign-in (both tiers always use Touch ID). After a Touch-ID-gated Agent sign-in the app
**pins** the boundary digest `creds boundary show` reports. The line reads:

- "Policy saved. Agent sessions are now limited by it." when a policy is set and matches the pin (or
  none is pinned yet).
- "Policy changed outside credsd-app. Review in Settings." when the digest no longer matches the pin.
- "No policy yet. Agent can do everything its role allows." when creds reports none, and also when
  the daemon is unreachable or no Agent credential is configured.
- "Policy status unavailable" when `creds boundary show` fails.

A changed boundary is **not** re-pinned silently. While it is changed, clicking an Agent row does not
activate it, and the panel says to review the boundary in Settings first. The changed state clears
only after you sign Agent in again, where the gate tells you the boundary changed and signing in
accepts the new one.

## The example policy

A ready-to-adapt example policy (v2.2) lives at
[`examples/agent-boundary-readonly.example.json`](https://github.com/Qbandev/credsd-app/blob/main/examples/agent-boundary-readonly.example.json): an
`Allow` list of control-plane metadata reads, plus an explicit `Deny` list that carves out the
data-plane and secret reads a broad `Describe*` / `List*` / `Get*` allow would otherwise sweep in.
On AWS an explicit `Deny` always wins, so the `Deny` block holds no matter how the allow wildcards
expand. Review it against your own accounts before you use it. It is **applied by you, in Settings or
with the command above. credsd-app never applies it automatically.** When you run `creds boundary set`, creds
checks the policy with AWS before it is stored.

**Allowed by design.** The `Allow` list is read-only reads of control-plane configuration **and**
observability data — note that it is *not* metadata-only: CloudWatch Logs reads
(`logs:FilterLogEvents` and Logs Insights `StartQuery`/`StopQuery`) return **log line contents**,
which can themselves contain sensitive data, so treat log access as data access. The list is:
EC2/ECS/EKS/ECR describe-and-list, CloudWatch and CloudWatch Logs reads (including the log-content
reads just noted), CloudFormation stack/stack-set listings, S3 **bucket**-level reads
(`ListBucket*`, `GetBucket*`, `Get*Configuration` — never object bytes), DynamoDB describe/list,
KMS `List*` / `DescribeKey` / `GetKey*` (key metadata, never `Decrypt`), Secrets Manager and SSM
*metadata* (`List*` / `DescribeSecret` / `DescribeParameters` — never the values), IAM read-only
(`List*`, `GetRole*`, `GetPolicy*`, `GetAccountSummary`), Lambda configuration reads (never
`GetFunction` code/`Invoke`), ELB/RDS/Auto Scaling/Route 53/SQS/SNS/CloudTrail/ACM/CloudFront reads,
`tag:Get*`, and `sts:GetCallerIdentity`.

Even within these reads, an allowed credential sees plenty that can be sensitive — treat the tier as
low-privilege, not zero-information. It can read: **S3 object key names** (bucket listings expose the
full key namespace, though never the object bytes), **SNS subscription endpoints** (email addresses,
phone numbers, URLs), **CloudTrail event parameters** (`LookupEvents` returns request detail),
**Route 53 records** (your internal and external DNS layout), and **tag values** across resources
(`tag:Get*`), which teams often use to store owners, cost codes, or environment hints.

The `Deny` entries are of two distinct kinds.

**Carve-outs — each denies something a broad `Allow` wildcard would otherwise grant.** These are the
denies that do real work (an explicit `Deny` always wins over the wildcard `Allow`):

- [`iam:ListAccessKeys`](https://docs.aws.amazon.com/IAM/latest/APIReference/API_ListAccessKeys.html)
  — would reveal users' access-key IDs and status; carved out of `iam:List*`.
- [`ec2:DescribeVerifiedAccessTrustProviders`](https://docs.aws.amazon.com/AWSEC2/latest/APIReference/API_DescribeVerifiedAccessTrustProviders.html)
  — returns Verified Access trust-provider configuration (the OIDC / IAM Identity Center / device
  trust settings that gate access); carved out of `ec2:Describe*`, along with
  `ec2:DescribeInstanceAttribute`, `ec2:DescribeLaunchTemplateVersions`, `ec2:DescribeSpot*Requests`
  and `ec2:DescribeVpnConnections` (instance user-data/attributes, launch-template contents, and VPN
  connection detail).
- [`elasticloadbalancing:DescribeRules`](https://docs.aws.amazon.com/elasticloadbalancing/latest/APIReference/API_DescribeRules.html)
  — returns listener-rule configuration, including the **header values configured in `http-header`
  rule conditions**; carved out of `elasticloadbalancing:Describe*`.
- [`cloudfront:ListDistributions*`](https://docs.aws.amazon.com/cloudfront/latest/APIReference/API_ListDistributions.html)
  — enumerates every distribution and its origin configuration, including each origin's **`Origin`
  `CustomHeaders`** values, which commonly carry a shared secret used to authenticate CloudFront to
  the origin; carved out of `cloudfront:List*`.

**Kept as explicit documentation / defense-in-depth.** `s3:GetObject*`, `dynamodb:*Item`,
`secretsmanager:*Value` and `kms:Decrypt` are **not** granted by any `Allow` wildcard, so a
scope-down allow-list already denies them. They are listed explicitly anyway, to document that
object bytes, item data, secret values and decryption are intentionally out of scope and to stay
denied if the `Allow` list is ever broadened. **`kms:Decrypt` in particular stays denied** so the
agent cannot decrypt secrets such as **Lambda environment variables** (or any KMS-wrapped
ciphertext) even if it reaches them by another path.

v2.2 **dropped** a number of other no-op explicit denies that earlier versions carried (for example
`dynamodb:Query`/`Scan`, `lambda:Invoke*`/`GetFunction`, `ecr:GetAuthorizationToken`,
`ssm:GetParameter*`, `sqs:ReceiveMessage`, `sts:Assume*` / `sts:Get*Token`). **Dropping them changes
nothing:** a scope-down policy is an allow-list, so anything the `Allow` list does not permit is
already denied, and none of those actions are in the `Allow` list. Removing them leaves the policy
exactly as tight while making it shorter and easier to audit.

## Same-user limit

A boundary limits the **Agent credential**, not the agent process. credsd serves credentials to any
process running as **you**: while you are signed in, any program under your user account can run
`creds get` for the Personal credential and obtain your full permissions, and `creds login` can be
started by any such process (it can even be started by a `creds get` that needs a fresh session).
credsd is **not a sandbox** and does not isolate one process from another of the same user — that is
explicit in the upstream threat model (credsd v0.4.0). The Agent boundary and Touch ID raise the bar
for a *click* in credsd-app; they do not stop other local code acting as you.

credsd-app narrows the window for Personal: it signs Personal out of credsd when the time limit runs
out, when you deactivate it or switch to Agent, on quit, log out and power-off, and at launch. While
Personal is signed in, that does not help. Agent is never signed out by the app.

If you need an agent that genuinely cannot reach your Personal permissions, isolate it: run it under
a **separate OS user** (its own credsd, its own sessions), or use a per-agent sandbox such as
[Strands Box](https://github.com/strands-agents/box). Treat credsd-app as a convenience over credsd,
not a security boundary between same-user processes.

## What creds will serve (ROLE_NOT_ALLOWED)

`creds get --account <id> --role <role>` serves **only** a credential's stored pair or a pair added
with `--allow-role`; any other account/role is refused with `ROLE_NOT_ALLOWED`. credsd records this
per credential in its non-secret `credentials.toml`, roughly:

```toml
[agent]
type = "aws-idc-sso"
account_id = "<id>"
role_name = "ReadOnly"
allowed_roles = [{ account_id = "<id>", role_name = "Audit" }]
```

You add or change these pairs yourself with credsd; the shape is roughly:

```bash
creds bootstrap --credential <name> aws-idc-sso --start-url <https://…/start> --sso-region <region> --identity-type agent --allow-role <ACCOUNT_ID:ROLE_NAME>
```

`--credential` (and the global `--tag` / `--boundary-policy`) come **before** the `aws-idc-sso`
provider subcommand; `--start-url`, `--sso-region`, `--identity-type` and `--allow-role` belong to
that subcommand and come **after** it.

`--identity-type agent` creates the credential as an **Agent** credential (the tier this
app calls *Agent*). `--allow-role` **replaces** the credential's stored allowed list — it is not
additive — so pass every pair you want on each run. For a **bounded** Agent credential, the role
must itself allow `sts:GetScopedCredentials`; without it credsd refuses with `SCOPE_DENIED` and
serves nothing, because the boundary is applied through that call when credentials are issued.

**The app never runs this (or any) bootstrap command** — changing the allowed list is a credsd
operation that needs creds approval.

At refresh time credsd-app **reads that file read-only** (it contains no secrets) so it does not write a
profile that could only ever fail with `ROLE_NOT_ALLOWED`; the Update account list sheet reports how many pairs
were skipped. credsd-app **never runs any bootstrap command and never changes this list** — adding
pairs is a credsd operation that needs creds approval. If the file cannot be read, credsd-app writes
the full set and the sheet shows the `ROLE_NOT_ALLOWED` note instead of a skipped count.
