# GitHub Actions Workflow

## Purpose

The application workflow in `.github/workflows/deploy.yml` builds, tests, analyses, packages, and deploys the Todo application to Amazon ECS. A separate drift workflow checks the Terraform-managed infrastructure without applying changes.

The workflows run on GitHub-hosted `ubuntu-latest` runners.

## Application workflow overview

```text
Checkout → Java 21 → Maven / Checkstyle / SonarQube Cloud Quality Gate
         → Upload JAR → Download JAR → AWS OIDC
         → Docker build → Amazon ECR → ECS deployment script
```

## Application workflow triggers

| Event | `build-test-scan` | `deploy` |
| --- | --- | --- |
| Push to `github-actions` | Runs | Runs |
| Pull request to `github-actions` | Runs | Skipped |

The deployment condition in `deploy.yml` is:

```yaml
if: github.ref == 'refs/heads/github-actions' && github.event_name != 'pull_request'
```

The application workflow does not currently declare `workflow_dispatch`. Use a push to `github-actions` to trigger an application deployment.

## Permissions and environment

The validation job uses read-only repository access. The deployment job requests the additional OIDC permission needed to assume an AWS IAM role:

```yaml
permissions:
  contents: read
  id-token: write
```

The `deploy` job is assigned to the `production` GitHub environment. Its AWS role is configured through the `AWS_ROLE_ARN` GitHub Variable.

The IAM OIDC trust policy in `bootstrap/github-oidc.tf` allows separate subjects for deployments from the `production` environment and drift checks from the `main` branch. The trust policy also validates the `sts.amazonaws.com` audience. Repository identifiers and environment restrictions must match the actual GitHub OIDC claims.

## Job 1: `build-test-scan`

### Checkout and Java setup

The job checks out the complete Git history (`fetch-depth: 0`) and configures Temurin Java 21 with Maven caching.

### Build, tests, Checkstyle, and SonarQube Cloud

Maven verification, Checkstyle, and SonarQube Cloud analysis run in a single step:

```bash
mvn clean verify \
  checkstyle:checkstyle \
  org.sonarsource.scanner.maven:sonar-maven-plugin:5.5.0.6356:sonar \
  -Dsonar.organization=SONAR_ORGANIZATION \
  -Dsonar.projectKey=SONAR_PROJECT_KEY \
  -Dsonar.junit.reportPaths=target/surefire-reports \
  -Dsonar.java.checkstyle.reportPaths=target/checkstyle-result.xml \
  -Dsonar.qualitygate.wait=true
```

The real SonarQube organization and project keys come from GitHub Variables; `SONAR_TOKEN` comes from GitHub Secrets. A failed Quality Gate prevents deployment.

### Artifact upload

The job uploads the built JAR as artifact `todolist-app-1.0.0` from `target/*.jar`.

## Job 2: `deploy`

The `deploy` job requires successful completion of `build-test-scan`. It checks out the repository and downloads the JAR artifact into `target/` because jobs use different runners.

### AWS authentication

The job authenticates through GitHub Actions OpenID Connect (OIDC) using `aws-actions/configure-aws-credentials@v4`.

- `AWS_ROLE_ARN` — AWS IAM role ARN, manually saved as a GitHub Variable.
- `AWS_REGION` — AWS region, manually saved as a GitHub Variable.

The role is assumed using an OIDC token (`id-token: write`). The deployment workflow does not require `AWS_ACCESS_KEY_ID` or `AWS_SECRET_ACCESS_KEY` secrets.

### ECR image

The job logs in to ECR, builds the Docker image, and tags it with `github.run_number`:

```text
ECR_REGISTRY/ECR_REPOSITORY:GITHUB_RUN_NUMBER
```

The complete image URI is passed to the deployment script through `IMAGE_URI`.

### ECS deployment script

Instead of using separate ECS render/deploy GitHub Actions, the workflow runs:

```bash
bash scripts/deploy-ecs.sh
```

It supplies:

- `IMAGE_URI` — ECR image produced by the workflow;
- `ECS_CLUSTER` — cluster from GitHub Variable `CLUSTER`;
- `ECS_SERVICE` — service from GitHub Variable `SERVICE`.

The script retrieves the AWS account ID using STS, replaces `IMAGE_URI_PLACEHOLDER` and `AWS_ACCOUNT_ID_PLACEHOLDER` in `aws/task-definition-template.json`, registers a new ECS task definition revision, updates the service, and waits for ECS stability.

## Infrastructure drift workflow

The drift workflow is `.github/workflows/drift.yml` in the **`main`** branch. It uses `workflow_dispatch` and is triggered every five minutes through Amazon EventBridge. It can also be dispatched manually.

The workflow checks out the **`github-actions`** branch so that drift checking uses this branch's `terraform/` configuration and `scripts/notify-drift.sh`.

It then:

1. Configures Terraform `1.10.5` and assumes the AWS IAM role through OIDC.
2. Initializes the remote S3 backend using `TF_STATE_BUCKET`.
3. Supplies the GitHub PAT as `TF_VAR_github_pat` from `GH_EVENTBRIDGE_PAT`.
4. Runs `terraform plan -detailed-exitcode`.
5. Uploads `terraform-drift-RUN_NUMBER` as an artifact retained for seven days.
6. Runs `scripts/notify-drift.sh` to notify Slack only when the status changes.
7. Marks the workflow as failed when Terraform returns an execution error or unexpected exit code. Detected drift (`2`) does not fail the workflow by itself.

Terraform exit codes are `0` (no changes), `2` (changes detected), and `1` (error). Drift detection does **not** execute `terraform apply`.

The notification script stores the previous result in:

```text
s3://TF_STATE_BUCKET/todoapp/github-actions/drift-status.txt
```

Status values are `SUCCESS`, `DRIFT`, and `FAILURE`. Slack messages contain a link to the GitHub Actions run.

## Required GitHub settings

Add configuration values manually in **Repository → Settings → Secrets and variables → Actions**.

### Repository secrets

| Name | Used by |
| --- | --- |
| `SONAR_TOKEN` | SonarQube Cloud analysis in `deploy.yml` |
| `GH_EVENTBRIDGE_PAT` | Passed to `TF_VAR_github_pat` in `drift.yml` |
| `SLACK_WEBHOOK_URL` | Drift-status change notifications |

### Repository variables

| Name | Purpose |
| --- | --- |
| `SONAR_ORGANIZATION` | SonarQube Cloud organization key |
| `SONAR_PROJECT_KEY` | SonarQube Cloud project key |
| `AWS_REGION` | AWS region (`us-east-1`) |
| `AWS_ROLE_ARN` | IAM role assumed through OIDC |
| `TF_STATE_BUCKET` | S3 bucket for Terraform state and drift status |
| `ECR_REPOSITORY` | ECR repository name (`todo-app`) |
| `SERVICE` | ECS service name (`todo-ecs-service`) |
| `CLUSTER` | ECS cluster name (`newcluster`) |

The same GitHub PAT is passed locally to Terraform through `TF_VAR_github_pat` and stored as the `GH_EVENTBRIDGE_PAT` secret for automated drift checks. It is not written into the repository.

`SONAR_HOST_URL` is not required because this branch uses SonarQube Cloud.

## Successful runs

A successful application deployment confirms that the Java build, quality checks, artifact transfer, ECR push, ECS task definition registration, and ECS service update completed.

A successful drift-check workflow can mean either no infrastructure changes (`0`) or detected drift (`2`). Terraform execution errors (`1` or an unexpected exit code) cause the final exit-code check to fail. Other steps, including Slack notification delivery, can fail independently. Review the Terraform report artifact to confirm the actual infrastructure status.

## References

- [GitHub Actions workflow syntax](https://docs.github.com/actions/using-workflows/workflow-syntax-for-github-actions)
- [SonarQube Cloud with GitHub Actions](https://docs.sonarsource.com/sonarqube-cloud/analyzing-source-code/ci-based-analysis/github-actions-for-sonarcloud)
