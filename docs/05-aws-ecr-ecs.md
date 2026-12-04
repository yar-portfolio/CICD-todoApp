# AWS ECR and ECS

## Purpose

Terraform provisions the infrastructure, while GitHub Actions builds and publishes Docker images to Amazon ECR and deploys new ECS task definition revisions to Amazon ECS Fargate.

## Responsibilities

| Responsibility | Tool |
| --- | --- |
| Create ECR, ECS, ALB, security groups, task execution role, and logs | Terraform |
| Build and push a new application image | GitHub Actions |
| Register a new task definition revision and update the ECS service | `scripts/deploy-ecs.sh` |
| Trigger Terraform drift checks on a schedule | Amazon EventBridge |

## AWS resources

| Resource | Configuration |
| --- | --- |
| Region | `us-east-1` |
| ECR repository | `todo-app` |
| ECS cluster | `newcluster` |
| ECS service | `todo-ecs-service` |
| Task definition family | `todo-task` |
| Container | `todo`, port `8080` |
| Launch type | Fargate |
| CloudWatch Logs | `/ecs/todo-task` |
| Load balancer | `todo-ELB`, port `80` |
| Target group | `todo-target-group`, port `8080` |
| ECS task execution role | `ecsTaskExecutionRole` |

## Network flow

```text
Internet → ALB port 80 → ECS task port 8080
```

The load balancer security group allows public HTTP. The ECS task security group accepts port `8080` only from the load balancer security group. The service assigns public task IPs because it uses the default VPC without a NAT gateway.

The ECS service uses `local.alb_subnet_ids` in `terraform/ecs.tf`, keeping task placement within the Availability Zones enabled for the Application Load Balancer.

## Image publishing

After validation and the SonarQube Cloud Quality Gate pass, the deployment job authenticates to ECR, builds the Docker image, and pushes it using the GitHub Actions run number:

```text
AWS_ACCOUNT_ID.dkr.ecr.us-east-1.amazonaws.com/todo-app:GITHUB_RUN_NUMBER
```

To verify the push, open the `todo-app` repository in Amazon ECR and check that the image tag matches the workflow run number.

## Task definition deployment

The workflow invokes `scripts/deploy-ecs.sh`, passing `IMAGE_URI`, `ECS_CLUSTER`, and `ECS_SERVICE`.

The script:

1. Retrieves the AWS account ID with `aws sts get-caller-identity`.
2. Replaces `IMAGE_URI_PLACEHOLDER` and `AWS_ACCOUNT_ID_PLACEHOLDER` in `aws/task-definition-template.json`.
3. Registers a new `todo-task` revision using `aws ecs register-task-definition`.
4. Updates `todo-ecs-service` with `aws ecs update-service`.
5. Waits for stability using `aws ecs wait services-stable`.

The ECS task definition template specifies Fargate, Linux/x86-64, `1024` CPU units, `3072` MiB memory, port `8080`, the ECS execution role, and CloudWatch Logs.

## Load balancer health

The ALB target group checks `/` and accepts HTTP status codes `200` through `399` as healthy.

To verify a deployment:

1. Open Amazon ECS and select `newcluster`.
2. Open `todo-ecs-service`.
3. Confirm the new task definition revision and that the task is running.
4. Check the service **Events** and the load balancer target health.
5. Open the Terraform `application_url` output in a browser.

## CloudWatch Logs

Application logs are stored under `/ecs/todo-task`. If a task stops or becomes unhealthy, inspect the latest ECS service events and CloudWatch log stream before changing the infrastructure.

## AWS access used by GitHub Actions

GitHub Actions uses OIDC to assume the AWS IAM role identified by the manually configured `AWS_ROLE_ARN` variable. The deployment workflow does not use static AWS access-key secrets.

The IAM role needs permissions for:

- ECR authentication and image push;
- ECS task definition registration and service updates;
- reading ECS service and task definition information;
- `iam:PassRole` for `ecsTaskExecutionRole`.

The ECS task execution role, created by Terraform, is separate from the GitHub Actions deployment role. ECS uses the execution role to pull ECR images and send container logs to CloudWatch.

The drift workflow also assumes `AWS_ROLE_ARN` through OIDC. Its permissions must allow Terraform to read AWS infrastructure and access the S3 state file, lockfile, and previous drift-status object.

## Terraform and ECS revisions

Terraform creates the initial task definition and service. GitHub Actions registers a new task definition revision on each deployment. The Terraform ECS service has:

```hcl
lifecycle {
  ignore_changes = [task_definition]
}
```

This prevents a later Terraform apply from reverting the deployed application revision.

## First-image behaviour

The initial Terraform task definition references the image tag **`bootstrap`**, not `latest`. If the new ECR repository has no such image, an initial ECS task may stop until the first GitHub Actions deployment pushes a real image and registers a new revision.

First deployment order:

1. Apply the bootstrap configuration.
2. Initialize the main Terraform configuration with the S3 backend and run `terraform apply`.
3. Configure the GitHub Actions Secrets and Variables.
4. Push to `github-actions` and wait for ECS to become stable.

## EventBridge and drift monitoring

The `terraform/eventbridge.tf` configuration creates a five-minute EventBridge schedule and an API Destination that invokes `.github/workflows/drift.yml` in `main`. The drift workflow checks out `github-actions`, runs `terraform plan -detailed-exitcode`, and sends Slack notifications when infrastructure status changes.

The GitHub PAT is provided manually when running Terraform and is stored as `GH_EVENTBRIDGE_PAT` for the drift workflow. AWS infrastructure changes are not applied by the drift workflow.

## Cost considerations

The ALB and Fargate tasks contribute most of the ongoing cost. ECR storage, CloudWatch, and EventBridge-related usage can also incur charges.

When decommissioning, review the plan and empty the ECR repository before `terraform destroy` because it uses `force_delete = false`. Keep the separate bootstrap state bucket protected. See [Terraform Infrastructure](07-terraform.md).
