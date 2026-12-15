import Foundation

/// The bundled read-only Agent policy template. "Save template…" writes these exact
/// bytes (plus a trailing newline) so a team has a starting point to edit; it is never applied.
/// A test asserts this is byte-for-byte `examples/agent-boundary-readonly.example.json`, the same
/// template the README documents, so the two never drift.
public extension AgentPolicy {
    /// The template JSON, without a trailing newline (the writer adds one to match the shipped file).
    static let readOnlyTemplateJSON = #"{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["ec2:Describe*","ec2:GetManagedPrefixListEntries","ec2:GetSecurityGroupsForVpc","ecs:List*","ecs:DescribeC*","ecs:DescribeService*","ecs:DescribeTaskSets","eks:Describe*","eks:List*","logs:Describe*","logs:List*","logs:Get*","logs:FilterLogEvents","logs:StartQuery","logs:StopQuery","cloudwatch:Describe*","cloudwatch:Get*","cloudwatch:List*","cloudformation:ListStacks","cloudformation:ListStackResources","cloudformation:ListChangeSets","cloudformation:ListStackSets","cloudformation:GetStackPolicy","s3:ListAllMyBuckets","s3:ListBucket*","s3:GetBucket*","s3:Get*Configuration","ecr:Describe*","ecr:List*","dynamodb:Describe*","dynamodb:List*","kms:List*","kms:DescribeKey","kms:GetKey*","secretsmanager:List*","secretsmanager:DescribeSecret","ssm:DescribeParameters","iam:List*","iam:GetRole","iam:GetRolePolicy","iam:GetPolicy","iam:GetPolicyVersion","iam:GetAccountSummary","lambda:List*","lambda:GetFunctionConfiguration","lambda:GetPolicy","lambda:GetAlias","lambda:GetEventSourceMapping","elasticloadbalancing:Describe*","rds:Describe*","autoscaling:DescribeA*","autoscaling:DescribeS*","tag:Get*","route53:List*","sqs:List*","sqs:Get*","sns:ListT*","sns:ListSubscriptions*","sns:GetTopicAttributes","cloudtrail:LookupEvents","cloudtrail:DescribeTrails","acm:DescribeCertificate","acm:ListCertificates","cloudfront:List*","sts:GetCallerIdentity"],"Resource":"*"},{"Effect":"Deny","Action":["ec2:DescribeInstanceAttribute","ec2:DescribeLaunchTemplateVersions","ec2:DescribeSpot*Requests","ec2:DescribeVpnConnections","ec2:DescribeVerifiedAccessTrustProviders","s3:GetObject*","dynamodb:*Item","kms:Decrypt","secretsmanager:*Value","iam:ListAccessKeys","elasticloadbalancing:DescribeRules","cloudfront:ListDistributions*"],"Resource":"*"}]}"#

    /// The bytes "Save template…" writes: the template JSON followed by a single newline.
    static var readOnlyTemplateData: Data { Data((readOnlyTemplateJSON + "\n").utf8) }
}
