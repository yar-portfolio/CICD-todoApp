# Terraform Infrastructure

## Purpose

Terraform provisions the AWS infrastructure for the GitHub Actions version of the Todo application. Infrastructure changes are applied manually, while a separate scheduled GitHub Actions workflow checks for Terraform drift.

The project uses:

- `bootstrap/` — creates the S3 state bucket and the GitHub Actions IAM role;
- `terraform/` — manages the application infrastructure and EventBridge drift integration;
- `.github/workflows/drift.yml` in `main` — checks Terraform configuration from `github-actions` against the S3 state.

Ansible is not required for this branch: GitHub Actions uses temporary hosted runners and SonarQube Cloud provides the analysis service.

## Prerequisites

- Terraform `>= 1.10.0, < 2.0.0`;
- AWS CLI and an AWS account;
- AWS credentials on the local workstation with permissions for the required infrastructure;
- an existing default VPC with subnets in at least two Availability Zones;
- a GitHub PAT authorized to dispatch the repository's drift workflow.

Check the environment:

```bash
terraform version
aws sts get-caller-identity
```

## Configuration files

| Path | Responsibility |
| --- | --- |
| `bootstrap/main.tf` | S3 bucket with versioning, encryption, public access blocking |
| `bootstrap/outputs.tf` | Bucket name and GitHub Actions IAM role ARN |
| `terraform/versions.tf` | Required Terraform and AWS provider versions |
| `terraform/providers.tf` | AWS provider and resource tags |
| `terraform/backend.tf` | Remote S3 state key, encryption, and native lockfile |
| `terraform/variables.tf` | Infrastructure inputs |
| `terraform/terraform.tfvars.example` | Local configuration example |
| `terraform/data.tf` | Existing default VPC, subnets, and AWS account |
| `terraform/security-groups.tf` | ALB and ECS security group rules |
| `terraform/alb.tf` | ALB, target group, listener, and health check |
| `terraform/ecr.tf` | Application image repository |
| `terraform/iam.tf` | ECS task execution role |
| `terraform/ecs.tf` | ECS cluster, task definition, service, and logs |
| `terraform/eventbridge.tf` | Drift schedule, API Destination, Connection, and IAM target role |
| `terraform/outputs.tf` | Application infrastructure outputs |

## Infrastructure bootstrap

The bootstrap configuration must be applied before the main Terraform configuration. It creates an S3 bucket using the `todoapp-gha-tfstate-` prefix and enables versioning, server-side encryption, and public access blocking.

The bootstrap also exposes the IAM role ARN used for GitHub Actions OIDC authentication.

```bash
cd bootstrap
terraform init
terraform plan
terraform apply
terraform output bucket_name
terraform output github_actions_role_arn
```

Copy the bucket name and IAM role ARN from these outputs. Their values are configured manually as GitHub Actions Variables `TF_STATE_BUCKET` and `AWS_ROLE_ARN`.

Bootstrap uses a separate Terraform state. Preserve this state and do not remove the S3 state bucket while the main infrastructure is using it. The bucket has `prevent_destroy = true`.

## Remote Terraform state

The main infrastructure uses the S3 backend defined in `terraform/backend.tf`:

| Setting | Value |
| --- | --- |
| Backend | Amazon S3 |
| Region | `us-east-1` |
| State key | `todoapp/github-actions/terraform.tfstate` |
| Encryption | Enabled |
| State locking | S3 native lockfile (`use_lockfile = true`) |

The bucket name is not hardcoded in `backend.tf`; it is passed manually at initialization:

```bash
cd ../terraform
terraform init -backend-config="bucket=YOUR_STATE_BUCKET_NAME"
```

Terraform's remote state allows local operations and the drift workflow to use the same infrastructure state. Access to the bucket, state object, and lockfile must be restricted. State can contain sensitive infrastructure values.

If an older configuration uses local state, **migrate the existing state** to the remote backend rather than creating a new empty state for the same AWS resources.

## Terraform variable file

Create a local variable file:

```bash
cp terraform.tfvars.example terraform.tfvars
```

The example uses `aws_region = "us-east-1"` and `ecs_desired_count = 1`. The local `terraform.tfvars` file is excluded from Git.

## GitHub Personal Access Token

`terraform/eventbridge.tf` declares a sensitive Terraform input variable named `github_pat`. It is used to configure the EventBridge API Connection for the GitHub workflow dispatch endpoint.

The **same GitHub PAT** is supplied in two places:

1. **Local Terraform:** through the environment variable `TF_VAR_github_pat` during `terraform plan` and `terraform apply`.
2. **GitHub Actions:** as repository Secret `GH_EVENTBRIDGE_PAT`, which `drift.yml` maps to `TF_VAR_github_pat` for automated planning.

For a local Terraform session, enter the PAT without writing its value into your command history:

```bash
read -rsp "GitHub PAT: " TF_VAR_github_pat; echo
export TF_VAR_github_pat
```

Do not save the token in source files or commit it to the repository. Protect Terraform state because provider-managed secret material may be reflected in state.

### Consistent PAT configuration

The EventBridge API Connection is managed by `terraform/eventbridge.tf`. Local Terraform operations and automated drift checks must use the same PAT value:

- **Local Terraform:** `TF_VAR_github_pat`
- **GitHub Actions:** Repository Secret `GH_EVENTBRIDGE_PAT`

Using different values can cause Terraform to propose an unexpected change to `aws_cloudwatch_event_connection.github_drift` even when the AWS infrastructure has not otherwise changed.

When rotating the PAT, update the local environment and the GitHub Secret consistently. Do not store the token in Git, display it in logs, or expose Terraform state.

## Create or update the infrastructure

After bootstrap, initialize the main backend, configure the PAT, and run Terraform:

```bash
cd terraform
terraform init -backend-config="bucket=YOUR_STATE_BUCKET_NAME"
cp terraform.tfvars.example terraform.tfvars
read -rsp "GitHub PAT: " TF_VAR_github_pat; echo
export TF_VAR_github_pat
terraform fmt -check
terraform validate
terraform plan
terraform apply
unset TF_VAR_github_pat
```

The `cd terraform` command assumes execution from the repository root. If already inside `terraform/`, run the remaining commands there.

Review the plan before applying. Terraform manages the AWS application environment, not the built application image.

## Resources created

Terraform creates:

- ECR repository `todo-app`;
- ECS cluster `newcluster`;
- ECS service `todo-ecs-service` with one Fargate task by default;
- initial task definition family `todo-task`;
- CloudWatch log group `/ecs/todo-task`;
- ALB `todo-ELB`, target group `todo-target-group`, and HTTP listener on port `80`;
- separate ALB and ECS security groups;
- ECS task execution role `ecsTaskExecutionRole`;
- EventBridge rule, Connection, API Destination, and IAM role for GitHub drift workflow dispatch.

The existing default VPC and subnets are reused. The application listens on port `8080` behind the ALB.

## Terraform outputs

From `terraform/`, run:

```bash
terraform output
```

| Output | Purpose |
| --- | --- |
| `aws_account_id` | Target AWS account |
| `ecr_repository_url` | ECR repository address |
| `ecs_cluster_name` | Value for `CLUSTER` |
| `ecs_service_name` | Value for `SERVICE` |
| `ecs_task_execution_role_arn` | ECS task execution role |
| `application_url` | Public ALB URL |

Bootstrap provides `bucket_name` and `github_actions_role_arn` separately.

## GitHub Actions Variables and Secrets

Configure these manually in **Repository → Settings → Secrets and variables → Actions**.

### Variables

| Variable | Value |
| --- | --- |
| `AWS_REGION` | `us-east-1` |
| `AWS_ROLE_ARN` | OIDC IAM role ARN from bootstrap output |
| `TF_STATE_BUCKET` | S3 state bucket name from bootstrap output |
| `ECR_REPOSITORY` | `todo-app` |
| `SERVICE` | `todo-ecs-service` |
| `CLUSTER` | `newcluster` |
| `SONAR_ORGANIZATION` | SonarQube Cloud organization key |
| `SONAR_PROJECT_KEY` | SonarQube Cloud project key |

### Secrets

| Secret | Purpose |
| --- | --- |
| `SONAR_TOKEN` | SonarQube Cloud authentication |
| `GH_EVENTBRIDGE_PAT` | Same GitHub PAT used locally as `TF_VAR_github_pat` |
| `SLACK_WEBHOOK_URL` | Drift-status change notifications |

GitHub Actions uses OIDC to assume `AWS_ROLE_ARN`. Static AWS access keys are not required for the application or drift workflows.

## First deployment sequence

1. Apply the bootstrap configuration and record the S3 bucket name and IAM role ARN.
2. Initialize and apply the main Terraform configuration using the S3 backend and `TF_VAR_github_pat`.
3. Configure GitHub Actions Variables and Secrets manually.
4. Push a commit to `github-actions` to run `deploy.yml`.
5. Wait for both jobs to succeed, then open the Terraform `application_url`.

The initial ECS task definition uses `todo-app:bootstrap`. If the ECR repository is still empty, the initial task may stop. The first successful GitHub Actions deployment publishes a real image and registers a new revision.

If needed, start the first application deployment with an empty commit:

```bash
git switch github-actions
git commit --allow-empty -m "ci: trigger first deployment"
git push origin github-actions
```

## Later application deployments

Pushes to `github-actions` build and deploy new images without running Terraform apply. Terraform is run manually when the infrastructure configuration must change.

The ECS service resource includes:

```hcl
lifecycle {
  ignore_changes = [task_definition]
}
```

This prevents Terraform from rolling the service back to its initial task definition revision after GitHub Actions deploys a new one.

## Automated Terraform drift detection

Terraform drift is checked by a dedicated GitHub Actions workflow, not by the application deployment workflow.

### Schedule and workflow location

`terraform/eventbridge.tf` creates an EventBridge rule with `rate(5 minutes)`, an authenticated API Destination, and a target that dispatches `.github/workflows/drift.yml` with `ref = "main"`.

The drift workflow is stored in **`main`**. It checks out **`github-actions`**, so the Terraform configuration and notification script come from this branch.

### Drift check process

1. GitHub Actions assumes the AWS IAM role using OIDC.
2. Terraform `1.10.5` initializes the S3 backend using `TF_STATE_BUCKET`.
3. The workflow supplies `GH_EVENTBRIDGE_PAT` to Terraform as `TF_VAR_github_pat`.
4. It runs `terraform plan -detailed-exitcode` and saves the output as `terraform/drift-report.txt`.
5. The report is uploaded as `terraform-drift-RUN_NUMBER`, retained for seven days.
6. `scripts/notify-drift.sh` compares the current and previous status and sends Slack a message if the status changed.
7. The workflow's final exit-code check fails only when Terraform returns an execution error or unexpected exit code. Detected drift (`2`) does not fail the workflow by itself.

### Terraform exit codes

| Exit code | Meaning | Stored status |
| --- | --- | --- |
| `0` | No changes detected | `SUCCESS` |
| `2` | Infrastructure changes detected | `DRIFT` |
| `1` or another error | Terraform failed | `FAILURE` |

Exit code `2` is a successful detection of infrastructure changes, not a Terraform execution failure. A green workflow does not necessarily mean the infrastructure is drift-free; inspect the plan artifact for the actual result. Slack notification or other step failures can also cause the job to fail independently of the Terraform exit code.

The drift workflow never runs `terraform apply` and does not automatically change AWS infrastructure.

The notification script stores the last status at:

```text
s3://TF_STATE_BUCKET/todoapp/github-actions/drift-status.txt
```

A Slack notification is sent only when the status changes. Messages include the GitHub Actions run URL. The workflow **never runs `terraform apply`**.

### Required access

The GitHub Actions IAM role needs permissions for:

- reading Terraform-managed AWS resources;
- accessing the S3 state and lockfile;
- reading and updating the drift-status object;
- application ECR and ECS deployment actions handled by the separate deployment workflow.

The EventBridge IAM role requires `events:InvokeApiDestination`. The GitHub PAT must be valid and able to dispatch the workflow.

## Review the current infrastructure

For an on-demand local review, supply `TF_VAR_github_pat` and run:

```bash
terraform plan
```

For the scheduled check, inspect the GitHub Actions drift run and download its report artifact. No drift-check workflow automatically changes infrastructure.

## Destroy the main infrastructure

AWS charges continue while the ALB and Fargate task exist. When removing the application environment:

1. Remove Docker images from ECR repository `todo-app` (the repository has `force_delete = false`).
2. Initialize the correct S3 backend and supply `TF_VAR_github_pat`.
3. Review `terraform plan -destroy`.
4. Run `terraform destroy` only after confirming the plan.

Terraform destroy operates on resources tracked in the main remote state. The separate bootstrap bucket has `prevent_destroy = true`; preserve it and its state until the infrastructure has been safely decommissioned.

## Known limitations

- Resource names are fixed and can conflict with older resources in the same AWS account.
- The first ECS task may fail until the first real Docker image is published.
- The environment uses the default VPC and public task IPs for simplicity.
- SQLite data inside ECS tasks does not persist after task replacement.
- The EventBridge PAT is managed manually and must be rotated if revoked or expired.
- Bootstrap state is separate from the main S3-backed state and must be kept safe.
