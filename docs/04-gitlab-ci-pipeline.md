# GitLab CI Pipeline

## Runner

The pipeline runs on a self-hosted GitLab Runner hosted on an AWS EC2 instance. `scripts/setup-ansible.sh` reads Terraform outputs, creates the inventory and runs the Ansible playbook on the Ansible Controller. The playbook installs Docker, registers the Runner with a `glrt-` authentication token and configures the Docker executor with Docker-in-Docker support.

The default runner tags defined in `.gitlab-ci.yml` are:

- `aws`
- `docker`
- `ec2`

The Runner is created in GitLab first, assigned to the project and configured not to accept untagged jobs. The Runner authentication token is supplied to the setup script, not stored in Git. Its EC2 instance profile supplies temporary AWS credentials to the jobs.

## Pipeline stages and jobs

Application delivery:

- **`test-job` — `test`:** runs `mvn --batch-mode --show-version clean test checkstyle:checkstyle`. Publishes classes, JUnit test results and Checkstyle reports.
- **`build-job` — `build`:** packages `target/todolist-app-1.0.0.jar` using Java 21 and Maven 3.9.9. Reuses the artifacts from the test job.
- **`sonarqube-check-job` — `sonarqube-check`:** scans the application with SonarQube Cloud and waits for the Quality Gate.
- **`push-image-job` — `push`:** builds the application image using Docker-in-Docker with TLS and pushes it to ECR.
- **`deploy-ecs-job` — `deploy`:** runs `scripts/deploy-ecs.sh` to register an ECS task definition revision and update the service.

Infrastructure monitoring:

- **`drift-check-job` — `drift`:** runs scheduled Terraform drift checks and sends status-change notifications through Slack.

`build-job` does not run `clean` because the SonarQube analysis needs reports and compiled classes passed between jobs.

## Pipeline rules

- **GitLab `main`:** application tests, build, SonarQube, ECR push and ECS deployment.
- **GitLab `develop`:** tests, build and SonarQube; no AWS deployment.
- **Merge requests:** tests, build and SonarQube; no AWS deployment.
- **Ordinary schedules and manual web runs:** tests and build; on GitLab `main`, the additional SonarQube, push and deploy jobs also match their branch rules.
- **Dedicated drift schedule:** when `DRIFT_CHECK=true`, only `drift-check-job` runs; application jobs are skipped.

The dedicated drift job requires both `CI_PIPELINE_SOURCE=schedule` and `DRIFT_CHECK=true`. In GitLab, this value is configured as a CI/CD **schedule variable**, not a pipeline input. Use **Build → Pipeline schedules → Run** to start a fresh scheduled check after changing the repository code.

## Application variables

Set these values in **GitLab → Settings → CI/CD → Variables**:

- `AWS_DEFAULT_REGION` — AWS region, normally `us-east-1`.
- `ECR_REPOSITORY_URL` — `ecr_repository_url` Terraform output.
- `ECS_CLUSTER` — `ecs_cluster_name` Terraform output.
- `ECS_SERVICE` — `ecs_service_name` Terraform output.
- `ECS_TASK_FAMILY` — `ecs_task_family` Terraform output.
- `ECS_TASK_EXECUTION_ROLE_ARN` — `ecs_task_execution_role_arn` Terraform output.
- `ECS_LOG_GROUP` — `ecs_log_group` Terraform output.
- `APPLICATION_URL` — `application_url` Terraform output.
- `SONAR_ORGANIZATION` — SonarQube Cloud organization key.
- `SONAR_PROJECT_KEY` — SonarQube Cloud project key.
- `SONAR_TOKEN` — SonarQube Cloud analysis token, stored as a secret.

`SONAR_HOST_URL` is configured in `.gitlab-ci.yml` as `https://sonarcloud.io`. The pipeline builds `IMAGE_URI` from `ECR_REPOSITORY_URL` and `CI_PIPELINE_IID`.

The Runner obtains AWS credentials using the EC2 IAM role attached through an instance profile. The current configuration does not require `AWS_ACCESS_KEY_ID` or `AWS_SECRET_ACCESS_KEY` GitLab variables.

## Application deployment

`push-image-job` uses AWS CLI to authenticate Docker to Amazon ECR, builds `$IMAGE_URI` and pushes the image.

`deploy-ecs-job` performs the following operations:

1. Checks AWS identity using `aws sts get-caller-identity`.
2. Executes `scripts/deploy-ecs.sh`.
3. Replaces placeholders in `aws/task-definition-template.json` with the current image, region, task family, execution role and log group.
4. Creates `aws/task-definition.json`.
5. Registers a new ECS task definition revision.
6. Updates the ECS service to use the new revision.
7. Waits until the ECS service is stable.

The generated task definition file is ignored by Git.

## Scheduled drift detection

The `drift-check-job` uses the `hashicorp/terraform:1.15.5` container image and installs Bash, curl and AWS CLI.

A GitLab Pipeline Schedule on the GitLab `main` branch sets `DRIFT_CHECK=true`. The job then:

1. Checks the AWS identity.
2. Enters the `terraform/` directory.
3. Supplies `TF_VAR_tf_state_bucket` from `TF_STATE_BUCKET`.
4. Runs `terraform init` against the existing S3 backend.
5. Executes `terraform plan -detailed-exitcode`.
6. Saves `terraform/drift-report.txt` as an artifact for seven days.
7. Calls `scripts/notify-drift.sh`.

Terraform exit codes are interpreted as:

- `0` — no configuration changes detected (`SUCCESS`).
- `1` — Terraform initialization or planning failed (`FAILURE`).
- `2` — infrastructure changes detected (`DRIFT`).

A detected drift does not fail the job. Terraform execution errors and notification errors can fail the job. No automatic `terraform apply` is performed. A successful drift-check job means that the check completed, not necessarily that the infrastructure has no changes. The report artifact is named `terraform/drift-report.txt`.

## Drift-check variables

- `TF_STATE_BUCKET` — bucket name created by `bootstrap/`.
- `TF_VAR_admin_cidr` — administrator CIDR required by the Terraform configuration.
- `SLACK_WEBHOOK_URL` — Slack incoming webhook, stored securely.
- `DRIFT_CHECK` — schedule variable set to `true`.

Other Terraform input variables must remain consistent with the values used during provisioning if the deployment differs from the defaults.

## Drift notifications

`scripts/notify-drift.sh` reads the previous status from `s3://$TF_STATE_BUCKET/todoapp/gitlab-ci/drift-status.txt`.

When the result changes between `SUCCESS`, `DRIFT` and `FAILURE`, the script sends a Slack message containing the GitLab pipeline URL, then writes the new status back to S3. Repeated checks with the same status do not send another notification.

## GitHub and GitLab repositories

The public project files are maintained in GitHub on the `gitlab-ci` branch. The corresponding `main` branch in GitLab runs the CI/CD pipeline. These are separate Git repositories.

After committing changes locally, publish to both remotes:

- `git push origin gitlab-ci`
- `git fetch gitlab`
- `git push gitlab gitlab-ci:main`

If the GitLab push is rejected as non-fast-forward, inspect the history before changing it. Do not use a force push as the default solution. Create a backup reference before any deliberate history replacement, and prefer `--force-with-lease` when a forced update is explicitly required.

A GitLab job retry uses the original pipeline commit. To test newly committed Terraform code, start a **new** pipeline or run the pipeline schedule again.
