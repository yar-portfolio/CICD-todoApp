# Troubleshooting

This guide covers local builds, GitHub Actions, Amazon ECR and ECS, Terraform remote state, EventBridge drift checks, and Slack notifications.

## Local build fails

Check Java and Maven versions:

```bash
java -version
mvn -version
mvn clean verify
```

The application uses Java 21. Read the first Maven error to find the original cause.

## The JAR is missing

The Dockerfile expects `target/todolist-app-1.0.0.jar`. Create it with:

```bash
mvn clean package
```

## Docker build fails

Confirm Docker is running and the JAR exists:

```bash
docker version
ls -l target/todolist-app-1.0.0.jar
docker build -t todo-app:github-actions .
```

## Container runs but the page does not open

Check the container and its logs:

```bash
docker ps -a
docker logs <container_id>
```

Expose the application on port `8080`:

```bash
docker run --rm -p 8080:8080 todo-app:github-actions
```

## Application deployment workflow does not start

The application workflow is `.github/workflows/deploy.yml` on `github-actions`. Its triggers are push and pull request targeting `github-actions`; it does not declare `workflow_dispatch`.

Check that:

1. The commit was pushed to `origin/github-actions`.
2. GitHub Actions is enabled for the repository.
3. The YAML syntax is valid.
4. The branch is named exactly `github-actions`.

The separate `drift.yml` workflow is stored in `main` and can be dispatched manually.

## SonarQube Cloud analysis fails

Check GitHub Secret `SONAR_TOKEN` and Variables `SONAR_ORGANIZATION` and `SONAR_PROJECT_KEY`. These values must match the SonarQube Cloud project keys, not just display names.

If the analysis is submitted but the job fails while waiting for the result, inspect the SonarQube Cloud Quality Gate, the token permissions, and CI-based analysis settings.

`SONAR_HOST_URL` is not used in this branch.

### SonarQube Cloud returns HTTP 403

The `build-test-scan` job does not use the `production` GitHub Environment. A `SONAR_TOKEN` stored only as a `production` Environment Secret is therefore not available to this job.

Check:

- `SONAR_TOKEN` exists under Repository Secrets and is accessible to the validation job;
- `SONAR_ORGANIZATION` and `SONAR_PROJECT_KEY` match the SonarQube Cloud project;
- the token has analysis permissions for that project.

Environment Secrets and Repository Secrets have different availability rules.

## Quality Gate fails

Open SonarQube Cloud and review the failed condition, such as new issues, coverage, or incomplete analysis. Deployment is intentionally blocked when the Quality Gate fails.

## Pull request analysis cannot access `SONAR_TOKEN`

GitHub does not expose repository secrets to untrusted fork-based pull requests. Review the PR without exposing secrets or run trusted branches in the same repository.

## Artifact upload or download fails

The validation job uploads artifact `todolist-app-1.0.0` from `target/*.jar`. The deployment job downloads that exact artifact into `target/`. Check Maven output and the artifact name if either step fails.

## AWS OIDC authentication fails

The deployment and drift workflows authenticate to AWS through GitHub OIDC, using temporary STS credentials rather than stored AWS access keys.

The IAM trust policy is defined in `bootstrap/github-oidc.tf`. The deployment workflow uses the `production` GitHub Environment, while the drift workflow is dispatched from `main`.

Check:

- GitHub Variable `AWS_ROLE_ARN` points to the expected role.
- GitHub Variable `AWS_REGION` is correct (`us-east-1`).
- The workflow requests `id-token: write`.
- The trust policy's `sub` condition matches the actual repository identity and the workflow context (`environment:production` or `ref:refs/heads/main`).
- The OIDC audience (`aud`) is `sts.amazonaws.com`.
- The GitHub Environment restrictions and role permissions match the workflow.

If `AssumeRoleWithWebIdentity` fails, compare the actual GitHub OIDC claims with the trust policy rather than guessing the subject format. The `Configure AWS Credentials` step must succeed before AWS operations can run.

## ECR image push fails

Open the `Login to Amazon ECR` and `Build, tag and push image to ECR` logs. Check that:

- ECR repository `todo-app` exists in `us-east-1`;
- GitHub Variable `ECR_REPOSITORY` is `todo-app`;
- the AWS role has ECR login and image-push permissions;
- the Docker build succeeds after artifact download.

### ECR returns HTTP 403 during image publishing

Docker can upload image layers and still fail while publishing or checking the manifest.

Check the IAM policy defined in `bootstrap/github-oidc.tf`. The ECR permissions include:

- `ecr:GetAuthorizationToken`
- `ecr:BatchCheckLayerAvailability`
- `ecr:InitiateLayerUpload`
- `ecr:UploadLayerPart`
- `ecr:CompleteLayerUpload`
- `ecr:PutImage`
- `ecr:BatchGetImage`
- `ecr:GetDownloadUrlForLayer`

After changing the IAM policy, apply the bootstrap Terraform configuration before rerunning the deployment workflow.

## ECS task definition registration fails

The workflow runs `scripts/deploy-ecs.sh` rather than an ECS render/deploy GitHub Action.

Check that:

- `aws/task-definition-template.json` contains valid JSON;
- both `IMAGE_URI_PLACEHOLDER` and `AWS_ACCOUNT_ID_PLACEHOLDER` exist;
- `IMAGE_URI` contains a valid ECR image URI;
- `CLUSTER` and `SERVICE` GitHub Variables refer to the expected ECS resources;
- the IAM role has `ecs:RegisterTaskDefinition`, `ecs:UpdateService`, and `iam:PassRole` permissions;
- the ECS task execution role exists.

The script retrieves the current AWS account ID, renders `task-definition.json`, registers a new revision, updates the service, and waits for service stability.

## ECS deployment fails

Check `CLUSTER = newcluster` and `SERVICE = todo-ecs-service` in GitHub Variables. In Amazon ECS, inspect the latest service events, stopped task reasons, and CloudWatch Logs.

## ECS task cannot pull the image

The initial Terraform task definition uses the `bootstrap` image tag. On a new ECR repository, that tag does not yet exist. The first application workflow pushes an image tagged with the GitHub Actions run number and registers a new revision.

If a later deployment fails, check that the new image exists and that `ecsTaskExecutionRole` has the required ECR permissions.

## Target is unhealthy or the application does not open

Check the running ECS task, ALB target health, target group port `8080`, health path `/`, security group rules from the ALB, listener port `80`, and CloudWatch Logs. Use the Terraform `application_url` output to open the app.

If an ALB target is shown as `Unused`, check the Availability Zones and subnets assigned to the ALB and ECS service. The ECS service uses `local.alb_subnet_ids` in `terraform/ecs.tf` so that tasks run within ALB-enabled zones.

## Terraform initialization fails

The main Terraform configuration uses an S3 backend. The bucket is created by `bootstrap/` and its name is supplied manually at initialization.

```bash
cd terraform
terraform init -backend-config="bucket=YOUR_STATE_BUCKET_NAME"
```

Check the bucket exists in `us-east-1` and that the AWS identity has access to the state object and S3 lockfile. The backend key is `todoapp/github-actions/terraform.tfstate`.

When migrating an existing local state to S3, preserve that state and use Terraform's backend migration procedure. Do not initialize an empty replacement state against live resources.

## Terraform reports existing resources or unexpected changes

Check that the correct state bucket and key are configured, the AWS account is correct, and the state contains the expected resources. Read the plan before applying any changes.

If a resource already exists outside the state, determine whether it should be imported rather than recreated. Never delete resources without verifying ownership.

### Terraform state bucket is missing

If Terraform reports `NoSuchBucket`, check whether the original S3 backend bucket still exists and whether its state object can be recovered through S3 versioning or another verified backup.

A changed bucket name can be applied to the local backend configuration using:

```bash
terraform init -reconfigure -backend-config="bucket=NEW_BUCKET_NAME"
```

This command changes the backend connection; it does not recreate lost infrastructure state. Do not run `terraform apply` against an empty replacement state while the existing infrastructure is still running.

If a verified state backup such as `errored.tfstate` is available, inspect it and confirm that it corresponds to the correct account and resources before any recovery procedure. Do not publish state files or tokens.

## Terraform plan requests `github_pat`

The EventBridge configuration declares a required, sensitive Terraform variable named `github_pat`. Supply it locally as an environment variable:

```bash
read -rsp "GitHub PAT: " TF_VAR_github_pat; echo
export TF_VAR_github_pat
terraform plan
unset TF_VAR_github_pat
```

For the automated drift workflow, the same token value is stored in GitHub Secret `GH_EVENTBRIDGE_PAT`, which is mapped to `TF_VAR_github_pat`.

### Terraform detects an unexpected EventBridge Connection change

A Terraform plan may propose updating `aws_cloudwatch_event_connection.github_drift` if the PAT passed locally differs from `GH_EVENTBRIDGE_PAT` in GitHub Actions.

Keep the token values consistent when rotating or configuring the EventBridge API Connection. Do not print token values or retrieve them from Terraform state for routine troubleshooting.

## Drift workflow does not start

EventBridge invokes `.github/workflows/drift.yml` in the default `main` branch. The workflow checks out `github-actions` for the Terraform code.

Check:

1. The `todoapp-gha-drift-rule` EventBridge rule is enabled.
2. The API Destination and Connection are active.
3. The GitHub PAT is valid and has permission to dispatch the workflow.
4. The EventBridge target sends `ref = "main"`.
5. The EventBridge IAM role can invoke the API Destination.
6. `drift.yml` exists in `main` and declares `workflow_dispatch`.

A direct GitHub API dispatch returning HTTP `204` confirms that the token and request work independently of EventBridge. It does not confirm the EventBridge Connection or API Destination is healthy.

## Drift workflow fails

Open the GitHub Actions run and download its `terraform-drift-RUN_NUMBER` artifact. Reports are retained for seven days.

Check:

- `AWS_ROLE_ARN` and `AWS_REGION`;
- `TF_STATE_BUCKET` and S3 backend access;
- `GH_EVENTBRIDGE_PAT` and the `TF_VAR_github_pat` mapping;
- Terraform permissions to read AWS resources;
- Terraform exit codes: `0` = no changes, `2` = changes detected, `1` = error.

Terraform exit code `2` means drift was detected and does not fail the workflow by itself. The final exit-code check fails for Terraform execution errors (`1`) or unexpected codes. A successful drift-check run can therefore report either `SUCCESS` or `DRIFT`.

Review the report artifact to identify the actual result. The workflow never runs `terraform apply`. Separate failures, such as Slack delivery errors, can still fail the job.

### Drift check cannot read CloudWatch resource tags

If the AWS provider reports `AccessDenied` for `logs:ListTagsForResource`, verify the read permissions of `GitHubActionsRole` in `bootstrap/github-oidc.tf`. After updating the policy, apply the bootstrap Terraform configuration and rerun the check.

## Slack notification is missing

Check `SLACK_WEBHOOK_URL` and the S3 status object:

```text
s3://TF_STATE_BUCKET/todoapp/github-actions/drift-status.txt
```

The notification script sends a message only when the status changes between `SUCCESS`, `DRIFT`, and `FAILURE`. Repeated checks with the same status intentionally do not generate more Slack messages.

Check that the GitHub Actions AWS role can read and write this S3 object and that the webhook accepts the POST request.

### Initial drift status object is missing

On the first drift check, the status object may not exist. `scripts/notify-drift.sh` initializes the previous status as `UNKNOWN` and writes the current result to S3 after sending a status-change notification.

The current script also treats other S3 read failures as `UNKNOWN`. If the object should already exist, inspect the logs for `AccessDenied` or network errors rather than assuming it is a first run.

## Local Terraform cannot start on Windows

Windows Application Control can block a package-manager shim even when the underlying Terraform binary is valid.

If Git Bash or PowerShell reports `Permission denied`, inspect Windows Event Viewer for code-integrity events and verify the location and signature of the Terraform executable.

For Chocolatey installations, a shell-specific workaround may be to put the trusted Terraform tools directory before the Chocolatey shim in `PATH`:

```bash
export PATH="/c/ProgramData/chocolatey/lib/terraform/tools:$PATH"
hash -r
terraform version
```

Do not disable Windows security controls solely to run Terraform.

## `terraform destroy` cannot delete ECR

The ECR repository uses `force_delete = false`. Delete images from `todo-app` before destroying the main infrastructure.

Terraform destroy works against the initialized remote backend; the separate bootstrap bucket is protected by `prevent_destroy` and should be managed separately.

## Screenshot safety

Before committing screenshots, hide access keys, tokens, webhook URLs, personal data, and sensitive infrastructure details.
