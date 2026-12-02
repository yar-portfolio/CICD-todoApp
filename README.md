# CI/CD Todo App — GitHub Actions

Java Spring Boot Todo application delivered to AWS using GitHub Actions. Terraform provisions the infrastructure, while GitHub Actions builds and tests the application, runs Checkstyle and SonarQube Cloud analysis, publishes a Docker image to Amazon ECR, and deploys it to Amazon ECS Fargate.

This branch contains the GitHub Actions implementation of the project. Infrastructure changes are applied separately from application deployments.

## Architecture

**Infrastructure provisioning:**

```text
Local workstation → Terraform bootstrap → S3 state backend
                  → Terraform → AWS infrastructure
```

**Application delivery:**

```text
Push to github-actions → GitHub Actions → Maven / Checkstyle / SonarQube Cloud
                       → Docker → Amazon ECR → Amazon ECS Fargate → ALB
```

**Infrastructure monitoring:**

```text
Amazon EventBridge (every 5 minutes) → drift.yml (main branch)
    → checkout github-actions → Terraform plan → S3 status → Slack on status change
```

Terraform infrastructure changes are applied manually. Application deployments run on pushes to `github-actions`; drift monitoring uses a separate GitHub Actions workflow and never applies infrastructure changes.

## Delivery flow

1. A push or pull request to `github-actions` starts `.github/workflows/deploy.yml`.
2. A GitHub-hosted runner sets up Java 21 and runs Maven, Checkstyle, and SonarQube Cloud analysis.
3. The Quality Gate must pass before deployment can proceed.
4. The JAR is uploaded as a workflow artifact.
5. On a push, a separate deployment runner downloads the JAR and assumes an AWS IAM role through OIDC.
6. The runner builds and pushes a Docker image to Amazon ECR, tagged with the workflow run number.
7. `scripts/deploy-ecs.sh` creates a new ECS task definition revision, updates the ECS service, and waits for stability.

Pull requests run validation only; they do not deploy to AWS.

## Technology stack

| Area | Tools |
| --- | --- |
| Application | Java 21, Spring Boot, Maven |
| CI/CD | GitHub Actions |
| Code quality | Checkstyle, SonarQube Cloud Quality Gate |
| Infrastructure as Code | Terraform |
| State and drift monitoring | Amazon S3, EventBridge, GitHub Actions, Slack |
| Containers | Docker |
| AWS runtime | ECR, ECS Fargate, ALB, IAM, CloudWatch Logs |
| Version control | Git, GitHub |

## Repository structure

| Path | Purpose |
| --- | --- |
| `.github/workflows/deploy.yml` | Application CI/CD workflow |
| `bootstrap/` | Creates the Terraform state bucket and provides the GitHub Actions IAM role |
| `terraform/` | AWS infrastructure configuration |
| `terraform/backend.tf` | Encrypted S3 state backend and native locking |
| `terraform/eventbridge.tf` | Scheduled GitHub Actions drift-check dispatch |
| `scripts/deploy-ecs.sh` | Registers an ECS task definition and deploys the image |
| `scripts/notify-drift.sh` | Sends status-change notifications to Slack |
| `aws/task-definition-template.json` | ECS task definition template |
| `Dockerfile` and `.dockerignore` | Container build configuration |
| `pom.xml` and `src/` | Application build and source files |
| `data/` | Local SQLite data directory placeholder |
| `docs/` | Technical documentation |

The drift workflow, `.github/workflows/drift.yml`, is stored in the default `main` branch. It checks out `github-actions` to run this branch's Terraform configuration and notification script.

## CI/CD implementations

| Branch | CI/CD platform | Infrastructure |
| --- | --- | --- |
| `main` | Jenkins | Terraform and Ansible |
| `github-actions` | GitHub Actions | Terraform |
| `gitlab-ci` | GitLab CI | Terraform and Ansible |

## Run locally

Prerequisites: Java 21, Maven 3.9+, and Git.

```bash
git clone https://github.com/yar-portfolio/CICD-todoApp.git
cd CICD-todoApp
git switch github-actions
mvn clean verify
mvn spring-boot:run
```

Open `http://localhost:8080`. The repository contains `data/.gitkeep` to preserve the local data directory. See [Local Run Guide](docs/02-local-run.md).

## Run with Docker

```bash
mvn clean package -DskipTests
docker build -t todo-app:github-actions .
docker run --rm -p 8080:8080 todo-app:github-actions
```

See [Docker Guide](docs/03-docker.md).

## Create the AWS infrastructure

Terraform uses two separate configurations: `bootstrap/` for the state bucket and GitHub Actions IAM role, and `terraform/` for application infrastructure and EventBridge drift scheduling.

First run the bootstrap:

```bash
cd bootstrap
terraform init
terraform apply
terraform output bucket_name
terraform output github_actions_role_arn
```

Save the displayed bucket name and role ARN. Configure the state bucket when initializing the main Terraform configuration. The EventBridge GitHub PAT is supplied at runtime rather than committed to Git:

```bash
cd ../terraform
cp terraform.tfvars.example terraform.tfvars
terraform init -backend-config="bucket=YOUR_STATE_BUCKET_NAME"
read -rsp "GitHub PAT: " TF_VAR_github_pat; echo
export TF_VAR_github_pat
terraform fmt -check
terraform validate
terraform plan
terraform apply
unset TF_VAR_github_pat
```

After applying, enter the GitHub Actions Variables and Secrets listed below. The application deployment starts on the next push to `github-actions`. See [Terraform Infrastructure](docs/07-terraform.md) for the full setup and drift monitoring flow.

## GitHub Actions configuration

Open **Repository → Settings → Secrets and variables → Actions**. Add the values manually.

**Secrets:**

| Name | Purpose |
| --- | --- |
| `SONAR_TOKEN` | SonarQube Cloud authentication |
| `GH_EVENTBRIDGE_PAT` | GitHub PAT passed to Terraform during drift checking |
| `SLACK_WEBHOOK_URL` | Slack notifications when infrastructure status changes |

**Variables:**

| Name | Purpose / value |
| --- | --- |
| `SONAR_ORGANIZATION` | SonarQube Cloud organization key |
| `SONAR_PROJECT_KEY` | SonarQube Cloud project key |
| `AWS_REGION` | `us-east-1` |
| `AWS_ROLE_ARN` | IAM role ARN from `bootstrap/` output |
| `TF_STATE_BUCKET` | S3 bucket name from `bootstrap/` output |
| `ECR_REPOSITORY` | `todo-app` |
| `SERVICE` | `todo-ecs-service` |
| `CLUSTER` | `newcluster` |

AWS access uses GitHub OIDC and `AWS_ROLE_ARN`; static AWS access-key secrets are not required. The same GitHub PAT value is supplied locally via `TF_VAR_github_pat` and stored as `GH_EVENTBRIDGE_PAT` for the drift workflow.

## Workflow triggers

| Event | Validation | Application deployment |
| --- | --- | --- |
| Push to `github-actions` | Yes | Yes |
| Pull request to `github-actions` | Yes | No |

The application workflow does not currently use `workflow_dispatch`. After infrastructure creation, use a push to `github-actions` to start the first deployment. If necessary:

```bash
git switch github-actions
git commit --allow-empty -m "ci: trigger first deployment"
git push origin github-actions
```

**Infrastructure drift checking** is separate: an EventBridge rule runs every five minutes and calls `.github/workflows/drift.yml` in `main`. The workflow checks out `github-actions`, executes `terraform plan -detailed-exitcode` against the S3 state, retains a seven-day report artifact, and sends a Slack notification when the status changes. It never runs `terraform apply`.

## Documentation

- [Project Overview](docs/01-project-overview.md)
- [Local Run Guide](docs/02-local-run.md)
- [Docker Guide](docs/03-docker.md)
- [GitHub Actions Workflow](docs/04-github-actions-workflow.md)
- [AWS ECR and ECS](docs/05-aws-ecr-ecs.md)
- [Troubleshooting](docs/06-troubleshooting.md)
- [Terraform Infrastructure](docs/07-terraform.md)

## Security

Tokens, GitHub Secrets, local variable files, and Terraform state are not committed to the repository. The main infrastructure state is stored in an encrypted S3 bucket with native state locking; bootstrap state is managed separately. Access to both state locations must be protected because Terraform state may contain sensitive infrastructure data.

The GitHub PAT is entered manually for local Terraform operations and stored in GitHub Secrets for automated drift checks. Screenshots must not expose tokens, keys, private addresses, or sensitive account information.
