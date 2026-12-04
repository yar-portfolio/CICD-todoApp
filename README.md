# CI/CD Todo App — GitLab CI, Terraform and Ansible

Java 21 Spring Boot Todo application deployed to Amazon ECS Fargate through GitLab CI/CD. The project uses a self-hosted GitLab Runner on AWS EC2, Terraform for infrastructure provisioning, Ansible for Runner configuration, and scheduled infrastructure drift checks with Slack notifications.

The CI/CD pipeline runs from the `main` branch of the project hosted on GitLab. The `gitlab-ci` branch in the GitHub portfolio repository contains the corresponding implementation and documentation. Changes are maintained in the GitHub branch and pushed to GitLab `main` for execution.

## Tech stack

- **Application:** Java 21, Spring Boot, Maven
- **CI/CD:** GitLab CI/CD, self-hosted GitLab Runner with Docker executor
- **Code quality:** Checkstyle, SonarQube Cloud Quality Gate
- **Containers:** Docker, Docker-in-Docker
- **Infrastructure:** Terraform, Ansible
- **AWS:** EC2, IAM, ECR, ECS Fargate, ALB, CloudWatch Logs, S3
- **Monitoring:** GitLab Pipeline Schedules, Terraform drift detection, Slack

## Architecture

1. Terraform bootstrap creates an S3 bucket for the main Terraform state.
2. Terraform provisions the EC2 instances, IAM roles, ECR repository, ECS resources, ALB and CloudWatch Logs.
3. `scripts/setup-ansible.sh` prepares the inventory and runs Ansible to configure a self-hosted GitLab Runner on EC2.
4. GitLab CI runs Maven tests, Checkstyle and SonarQube Cloud analysis.
5. The pipeline builds a Docker image and pushes it to Amazon ECR.
6. The deployment script registers a new ECS task definition revision and updates the ECS service.
7. The ALB provides an HTTP endpoint for the application.

Infrastructure monitoring runs separately: a scheduled GitLab pipeline performs a Terraform plan against the S3 remote state and notifies Slack when the infrastructure status changes.

## Pipeline

Application delivery uses five jobs:

- **test — `test-job`:** Maven tests and Checkstyle reports.
- **build — `build-job`:** application JAR and build artifacts.
- **sonarqube-check — `sonarqube-check-job`:** SonarQube Cloud scan and Quality Gate.
- **push — `push-image-job`:** Docker image published to ECR.
- **deploy — `deploy-ecs-job`:** new ECS task definition revision and service update.

The sixth stage, **drift — `drift-check-job`**, is reserved for scheduled Terraform drift checks.

Application tests and builds run for `main`, `develop`, merge requests, schedules and manual web pipelines, subject to the job rules. Image publishing and ECS deployment run only on the GitLab `main` branch and are skipped during dedicated drift-check schedules.

## Infrastructure drift detection

The `drift-check-job` runs on a GitLab Pipeline Schedule with `DRIFT_CHECK=true`.

- Terraform reads the remote state from Amazon S3.
- `terraform plan -detailed-exitcode` compares the current infrastructure with the configuration.
- `drift-report.txt` is saved as a GitLab artifact for seven days.
- `scripts/notify-drift.sh` tracks the previous result in S3 and sends a Slack notification when the status changes.
- Drift detection does not automatically apply Terraform changes.

Terraform distinguishes `SUCCESS`, `DRIFT` and `FAILURE` statuses.

## Repository structure

- `.gitlab-ci.yml` — application delivery and scheduled drift-check jobs.
- `src/` — Spring Boot application source code.
- `Dockerfile` — Java 21 application container.
- `aws/task-definition-template.json` — ECS task definition template.
- `scripts/deploy-ecs.sh` — ECS revision registration and deployment.
- `scripts/setup-ansible.sh` — Terraform-driven inventory, SSH forwarding and Ansible Runner configuration.
- `scripts/notify-drift.sh` — drift status tracking and Slack notifications.
- `bootstrap/` — S3 backend bootstrap configuration.
- `terraform/` — AWS infrastructure, IAM roles and remote backend.
- `ansible/` — configuration of the self-hosted GitLab Runner.
- `data/` — required directory for local application execution.
- `docs/` — setup, deployment and troubleshooting documentation.

## Quick start

1. Apply the configuration in `bootstrap/` to create the S3 state bucket.
2. Configure the bucket name in `terraform.tfvars` and initialize the S3 backend in `terraform/`.
3. Apply the main Terraform infrastructure.
4. Create a Project Runner in GitLab, load the SSH key into the local SSH agent and run `bash scripts/setup-ansible.sh` to configure it.
5. Configure SonarQube Cloud and the required GitLab CI/CD variables.
6. Push the application to the GitLab `main` branch to run the deployment pipeline.
7. Create a separate GitLab Pipeline Schedule on `main` with `DRIFT_CHECK=true` for drift detection.

The complete setup, including GitLab synchronization, is described in `docs/07-terraform-ansible.md`.

## GitLab CI/CD configuration

The Runner is hosted on an AWS EC2 instance and selected through the `aws`, `docker` and `ec2` tags.

AWS access is provided by the EC2 instance profile attached to the Runner. Static AWS access keys are not required in GitLab CI/CD variables for this configuration.

Application deployment values:

- `AWS_DEFAULT_REGION` — AWS region.
- `ECR_REPOSITORY_URL` — ECR repository URI.
- `ECS_CLUSTER` — ECS cluster name.
- `ECS_SERVICE` — ECS service name.
- `ECS_TASK_FAMILY` — ECS task definition family.
- `ECS_TASK_EXECUTION_ROLE_ARN` — ECS task execution role.
- `ECS_LOG_GROUP` — CloudWatch log group.
- `APPLICATION_URL` — application endpoint.

Code analysis values:

- `SONAR_ORGANIZATION` — SonarQube Cloud organization key.
- `SONAR_PROJECT_KEY` — SonarQube Cloud project key.
- `SONAR_TOKEN` — SonarQube Cloud analysis token.

Infrastructure monitoring values:

- `TF_STATE_BUCKET` — Terraform state bucket name.
- `TF_VAR_admin_cidr` — administrator CIDR used during Terraform provisioning.
- `SLACK_WEBHOOK_URL` — Slack notification endpoint.
- `DRIFT_CHECK` — set to `true` in the drift-check schedule.

Store `SONAR_TOKEN` and `SLACK_WEBHOOK_URL` securely in GitLab CI/CD Variables. Protected variables must be accessible to the target branch and pipeline schedule.

## Documentation

- `docs/01-project-overview.md` — architecture and responsibilities.
- `docs/02-local-run.md` — local Java application run.
- `docs/03-docker.md` — local Docker image build and run.
- `docs/04-gitlab-ci-pipeline.md` — GitLab Runner, jobs, rules and variables.
- `docs/05-aws-ecr-ecs.md` — AWS infrastructure and ECS deployment.
- `docs/06-troubleshooting.md` — common setup, pipeline and drift-check issues.
- `docs/07-terraform-ansible.md` — complete Terraform, Ansible and GitLab setup.
- `docs/screenshots/` — screenshots of CI/CD and deployment results.

## Security and cleanup

AWS permissions are granted to the GitLab Runner through an EC2 IAM role. The ECS task execution role is separate. Terraform remote state is stored in S3 with encryption and native state locking.

From the `terraform/` directory, run `terraform plan -destroy` and then `terraform destroy` to remove the main infrastructure.

The S3 bootstrap bucket is managed separately and protected against accidental Terraform destruction. Running EC2, ECS, ALB, storage and data transfer can incur AWS charges.
