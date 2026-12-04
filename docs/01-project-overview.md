# Project Overview

## Purpose

This project demonstrates application delivery and infrastructure management for a Java 21 Spring Boot Todo application using GitLab CI/CD, Terraform, Ansible and AWS.

GitLab is the CI/CD execution platform. The `gitlab-ci` branch of the GitHub portfolio repository holds a copy of the corresponding project files; GitLab pipelines run from the GitLab project's `main` branch.

## Application workflow

1. Terraform provisions AWS infrastructure using an encrypted S3 remote state backend.
2. `scripts/setup-ansible.sh` uses Terraform outputs and SSH agent forwarding to start Ansible configuration of the EC2 GitLab Runner.
3. GitLab Runner executes jobs using the Docker executor.
4. Maven runs tests, Checkstyle and application packaging.
5. SonarQube Cloud checks code quality and the Quality Gate.
6. GitLab builds and publishes a Docker image in Amazon ECR.
7. `scripts/deploy-ecs.sh` registers a new task definition revision and updates Amazon ECS.
8. The ALB exposes the running application through HTTP.

## Infrastructure monitoring

A separate GitLab Pipeline Schedule triggers `drift-check-job` when `DRIFT_CHECK=true`.

The job initializes the S3 backend, runs a Terraform plan, saves the report as an artifact and invokes `scripts/notify-drift.sh`. The script compares the new result with the last status recorded in S3 and sends a Slack notification when the status changes.

Drift monitoring does not execute `terraform apply`.

## Responsibilities

- **Terraform:** EC2, IAM, ECR, ECS, ALB, CloudWatch resources and remote state configuration.
- **Terraform bootstrap:** S3 bucket for state storage, versioning, encryption and public access blocking.
- **Ansible Controller:** runs the playbook that installs Docker and registers the self-hosted GitLab Runner.
- **GitLab Runner:** executes CI/CD and drift-check jobs with the Docker executor.
- **Setup script:** `scripts/setup-ansible.sh` creates the inventory, connects to the controller and passes the Runner authentication token without committing it.
- **SonarQube Cloud:** static analysis and Quality Gate.
- **Amazon ECR:** stores application container images.
- **Amazon ECS Fargate:** runs the application tasks.
- **Application Load Balancer:** public endpoint and health checks.
- **CloudWatch Logs:** application container logs.
- **Amazon S3:** remote Terraform state, state locking and drift status history.
- **Slack:** notifications when the infrastructure status changes.

## Security

- The GitLab Runner runs on EC2 using an attached IAM instance profile rather than static AWS keys in GitLab variables.
- The Runner role allows the required ECR, ECS, IAM PassRole, S3 and read-only infrastructure operations.
- The ECS task execution role is separate from the Runner role.
- The main Terraform state is stored remotely in an encrypted S3 bucket with native locking.
- The bootstrap Terraform state is maintained separately.
- Secrets such as `SONAR_TOKEN` and `SLACK_WEBHOOK_URL` are managed through GitLab CI/CD Variables.
- SSH access is restricted through security groups; EC2 requires IMDSv2 with a metadata response hop limit that supports the Docker executor.
- The Runner is assigned to the GitLab project and does not accept untagged jobs.

Docker-in-Docker requires privileged mode. The Runner is intended for trusted project workloads.

## First deployment

Terraform initially configures the ECS task with the ECR `latest` image tag. A newly created ECR repository has no image yet, so the initial task may fail to start. The first successful deployment pipeline pushes a numbered image and updates the ECS service to a new task definition revision.
