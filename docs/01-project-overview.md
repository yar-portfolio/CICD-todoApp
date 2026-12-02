# Project Overview

## Purpose

This branch delivers a Java Spring Boot Todo application to AWS with GitHub Actions. Terraform manages the AWS infrastructure; the application workflow builds, verifies, scans, publishes, and deploys the application.

Infrastructure provisioning and application delivery are separate. Terraform changes are applied manually, while an independent GitHub Actions workflow checks for infrastructure drift automatically.

## Architecture

### Infrastructure provisioning

```text
Local workstation → Terraform bootstrap → Amazon S3 backend
                  → Terraform → VPC resources, ALB, ECR, ECS, IAM, CloudWatch
```

The default VPC and its subnets are reused; Terraform manages the application resources. The main Terraform state is stored in S3 with server-side encryption and native lockfiles.

### Application delivery

```text
GitHub (github-actions) → GitHub Actions → Maven and Checkstyle
                        → SonarQube Cloud Quality Gate
                        → Docker → Amazon ECR → ECS Fargate → ALB
```

### Infrastructure drift monitoring

```text
EventBridge schedule → GitHub Actions drift.yml (main)
                     → checkout github-actions → Terraform plan
                     → S3 status tracking → Slack notification on status change
```

The EventBridge rule is scheduled every five minutes. The drift workflow uses remote Terraform state but does not modify AWS infrastructure.

## Responsibilities

| Component | Responsibility |
| --- | --- |
| Terraform bootstrap | Creates S3 backend resources and the IAM role used by GitHub Actions |
| Terraform | Creates and updates application infrastructure |
| Amazon S3 | Stores remote Terraform state, lockfiles, and previous drift status |
| GitHub Actions deployment workflow | Builds, checks, packages, and deploys the application |
| Maven / Checkstyle | Builds the application and generates code-style results |
| SonarQube Cloud | Performs analysis and enforces the Quality Gate |
| Docker / Amazon ECR | Packages and stores versioned application images |
| Amazon ECS Fargate | Runs the deployed application container |
| Application Load Balancer | Serves HTTP traffic and checks ECS target health |
| CloudWatch Logs | Stores application container logs |
| Amazon EventBridge | Triggers scheduled infrastructure drift checks |
| GitHub Actions drift workflow | Runs Terraform plan and publishes the report |
| Slack | Receives drift-status change notifications |

## First deployment

1. Apply the `bootstrap/` Terraform configuration.
2. Copy the S3 bucket name and GitHub Actions IAM role ARN from bootstrap outputs.
3. Initialize `terraform/` with the existing S3 bucket and supply `TF_VAR_github_pat` securely.
4. Run `terraform apply` to create the application resources and EventBridge integration.
5. Add the required GitHub Actions Variables and Secrets manually.
6. Push to `github-actions` to build and deploy the first application image.

The initial ECS task definition references the `bootstrap` image tag. An initial stopped task is possible until the first application image is pushed and deployed.

## Workflow behaviour

| Trigger | Result |
| --- | --- |
| Push to `github-actions` | Build, tests, analysis, ECR push, and ECS deployment |
| Pull request to `github-actions` | Build, tests, and analysis only |
| EventBridge every five minutes | Trigger drift check workflow in `main` |
| Manual `workflow_dispatch` of `drift.yml` | Run a drift check on demand |

The `deploy` job runs only after `build-test-scan` succeeds. The drift workflow is independent of application deployment and does not execute `terraform apply`.

## AWS resources

Terraform manages the `todo-app` ECR repository, `newcluster` ECS cluster, `todo-ecs-service` Fargate service, `todo-task` task definition, `/ecs/todo-task` CloudWatch log group, ALB, target group, security groups, and ECS execution role.

The ALB listens on port `80` and forwards traffic to the application on port `8080`.

The `terraform/eventbridge.tf` configuration also creates the EventBridge schedule, API Destination, Connection, and IAM role needed to trigger the GitHub workflow.

## Repository layout

| Path | Content |
| --- | --- |
| `.github/workflows/deploy.yml` | GitHub Actions application delivery workflow |
| `bootstrap/` | S3 state bucket and GitHub Actions role |
| `terraform/` | Application and EventBridge infrastructure |
| `terraform/backend.tf` | Remote S3 backend with locking |
| `terraform/eventbridge.tf` | EventBridge drift scheduling and GitHub API dispatch |
| `scripts/deploy-ecs.sh` | ECS image rendering and deployment |
| `scripts/notify-drift.sh` | Drift-status comparison and Slack notification |
| `aws/task-definition-template.json` | ECS task definition template |
| `Dockerfile` / `.dockerignore` | Container build configuration |
| `pom.xml` / `src/` | Java application and tests |
| `data/` | Local application data directory placeholder |
| `docs/` | Setup, architecture, deployment, and troubleshooting |

`.github/workflows/drift.yml` is stored in the `main` branch, where GitHub accepts the scheduled EventBridge workflow dispatch. It checks out `github-actions` for Terraform configuration and scripts.

## Important design decisions

- GitHub-hosted runners are temporary; Ansible is not needed to provision them.
- SonarQube Cloud is used instead of a self-hosted SonarQube server.
- GitHub Actions authenticates to AWS through OIDC and an IAM role, not static AWS access keys.
- Terraform state is stored in S3 with locking; the bootstrap uses a separate state.
- Infrastructure changes are manual, but drift detection runs automatically using Terraform plan.
- Terraform ignores the ECS service task definition revision because GitHub Actions manages application revisions.
- SQLite data in the ECS task is not persistent across task replacement.
