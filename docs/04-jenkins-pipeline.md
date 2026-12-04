# Jenkins Pipeline

The CI/CD workflow is defined in `Jenkinsfile`. It builds and analyzes the application, publishes a Docker image to AWS ECR, registers a new ECS task definition revision, and rolls the ECS service forward to that revision.

## Pipeline overview

```text
Verify Agent → Fetch Code → Maven Verify → Checkstyle → SonarQube → Quality Gate → Package → Docker Build → ECR Push → ECS Deployment
```

## Execution model

The Pipeline runs on a dedicated Jenkins Agent with the label `docker-aws-maven`.

The Jenkins Controller coordinates the job. The Agent performs Maven builds, Checkstyle and SonarQube analysis, Docker builds, ECR publishing, and ECS deployment. The Controller is not used for resource-intensive builds.

The node label must exactly match the `agent` block in `Jenkinsfile`. If no online node has that label, the Pipeline remains queued and does not start building.

## Required Jenkins plugins

Install these plugins on the Jenkins Controller:

- **Pipeline** — runs the declarative `Jenkinsfile`.
- **Git** — checks out the repository.
- **SSH Build Agents** — connects the Jenkins Controller to the Agent through SSH.
- **SonarQube Scanner for Jenkins** — configures SonarQube Scanner and the Quality Gate integration.
- **Credentials Binding** — exposes credentials securely to Pipeline steps.
- **Slack Notification** — sends drift-check notifications to Slack.

Required dependency plugins are installed automatically by Jenkins.

## Jenkins tools

Open **Manage Jenkins → Tools** and configure these exact names:

| Tool | Jenkins name | Agent installation |
|---|---|---|
| JDK | `JDK21` | `/usr/lib/jvm/java-21-openjdk-amd64` |
| Maven | `MAVEN3.9` | `/opt/apache-maven-3.9.11` |
| SonarQube Scanner | `sonar8.0` | Configure automatic installation in Jenkins |

JDK and Maven are installed on the Agent by Ansible. The symbolic names in Jenkins must match `JDK21`, `MAVEN3.9`, and `sonar8.0` in `Jenkinsfile`.

The `VERIFY AGENT` stage checks `java`, `mvn`, `git`, `docker`, and `aws` before beginning the build. This makes missing dependencies easier to identify.

## Jenkins Agent configuration

Create a permanent Jenkins node with:

- **Node name:** `jenkins-agent`;
- **Remote root directory:** `/home/jenkins/agent`;
- **Labels:** `docker-aws-maven`;
- **Usage:** use this node as much as possible;
- **Launch method:** `Launch agents via SSH`;
- **Host:** Jenkins Agent private IP;
- **Credentials:** SSH username `jenkins` with the matching EC2 private key;
- **Host Key Verification Strategy:** `Manually trusted key Verification Strategy`.

The Jenkins Controller connects to the Agent on TCP port `22`. The Agent Security Group must allow SSH from the Controller Security Group.

After recreating the Agent EC2 instance, Jenkins may request confirmation of a changed SSH host key. Verify the host identity before trusting it, then relaunch the node. Do not disable host key verification globally.

The complete setup is described in `docs/07-terraform-ansible.md`.

## Required credentials

### Jenkins Agent SSH key

Create an **SSH Username with private key** credential:

- **Username:** `jenkins`;
- **Private key:** the private key matching the EC2 key pair used by Terraform;
- **Suggested ID:** `jenkins-agent-ssh`.

### SonarQube token

Create a **Secret text** credential:

- **Secret:** token generated in the self-hosted SonarQube server;
- **ID:** `sonar-token`.

### AWS authentication

The Jenkins Agent EC2 instance uses the `JenkinsInfraRole` IAM Role created by Terraform bootstrap and attached through an Instance Profile.

The AWS CLI obtains temporary credentials through the EC2 Instance Metadata Service. No permanent AWS Access Keys are required in Jenkins Credentials.

Verify the effective identity directly on the Jenkins Agent:

```bash
aws sts get-caller-identity
```

The returned ARN should refer to `assumed-role/JenkinsInfraRole`. Credentials set manually in the environment can override the instance role, so remove stale `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` values if they are not intended.

### Terraform admin CIDR

Create a Jenkins **Secret text** credential:

- **ID:** `terraform-admin-cidr`;
- **Secret:** the administrator IPv4 CIDR used during the original Terraform deployment, for example `203.0.113.10/32`.

`Jenkinsfile.drift` binds this credential to `TF_VAR_admin_cidr`. It must match the active value used by Terraform locally to avoid false Security Group changes.

## SonarQube integration

Open **Manage Jenkins → System → SonarQube servers** and configure:

- **Name:** `sonarserver`;
- **Server URL:** `http://SONARQUBE_PRIVATE_IP:9000`;
- **Server authentication token:** `sonar-token`.

The pipeline calls `withSonarQubeEnv('sonarserver')` and the `sonar8.0` scanner tool. This implementation uses a self-hosted SonarQube server on EC2, not SonarQube Cloud.

Create this webhook in SonarQube:

```text
http://JENKINS_CONTROLLER_PRIVATE_IP:8080/sonarqube-webhook/
```

The trailing `/` is required. SonarQube sends the Quality Gate result to the Jenkins Controller, even though analysis itself runs on the Jenkins Agent.

The Controller Security Group must allow the webhook traffic from the SonarQube Security Group on TCP port `8080`.

## Pipeline job

Create a Jenkins **Pipeline** job and select **Pipeline script from SCM**.

Use:

- **SCM:** Git;
- **Repository URL:** `https://github.com/yar-portfolio/CICD-todoApp.git`;
- **Branch Specifier:** `*/main`;
- **Script Path:** `Jenkinsfile`.

The repository is public, so Git credentials are not required for checkout.

## Pipeline trigger

The main Pipeline uses SCM polling:

```groovy
triggers {
    pollSCM('H/3 * * * *')
}
```

Jenkins checks for new commits approximately every three minutes and starts a build when changes are detected. The `H` value distributes polling times; it is not an exact three-minute timer.

An inbound GitHub webhook is not required. Run the job manually once after creating it so Jenkins can load the Pipeline definition and establish its trigger.

## Environment values

The `environment` block in `Jenkinsfile` uses:

| Variable | Value |
|---|---|
| `AWS_REGION` | `us-east-1` |
| `ECR_REPOSITORY` | `todo-app` |
| `ECS_CLUSTER` | `newcluster` |
| `ECS_SERVICE` | `todo-ecs-service` |
| `ECS_TASK_FAMILY` | `todo-task` |
| `CONTAINER_NAME` | `todo` |

The AWS Account ID is retrieved using `aws sts get-caller-identity`. It is not hard-coded in `Jenkinsfile` or `aws/task-definition-template.json`.

## Pipeline stages

### 1. VERIFY AGENT

Checks that Java, Maven, Git, Docker, and AWS CLI are available on the Jenkins Agent.

### 2. Fetch code

Checks out the `main` branch of `https://github.com/yar-portfolio/CICD-todoApp.git`.

### 3. UNIT TEST

Runs:

```bash
mvn clean verify
```

### 4. Checkstyle Analysis

Runs:

```bash
mvn checkstyle:checkstyle
```

The generated Checkstyle report is passed to SonarQube.

### 5. Sonar Code Analysis

Uses `sonar8.0` with the server `sonarserver` and project key `todo-sonar`. Scanner configuration is defined in `Jenkinsfile`.

### 6. Quality Gate

Runs `waitForQualityGate abortPipeline: true` and waits up to one hour for the SonarQube webhook. A failed Quality Gate stops the Pipeline.

### 7. Build

Runs:

```bash
mvn package -DskipTests
```

The artifact `target/todolist-app-1.0.0.jar` is archived after a successful build.

### 8. Build and Push to ECR

Jenkins retrieves the AWS Account ID, authenticates to ECR through the Jenkins Agent IAM Role, builds the image, and pushes it using the Jenkins `BUILD_NUMBER` as the image tag.

### 9. Deploy to ECS

Jenkins runs `bash scripts/deploy-ecs.sh`.

The script replaces `IMAGE_URI_PLACEHOLDER` and `AWS_ACCOUNT_ID_PLACEHOLDER`, registers a new ECS task definition revision, updates `todo-ecs-service`, and waits for service stability.

Simply pushing an image to ECR does not update a running ECS service; the revision registration and service update are required.

## Infrastructure Drift Monitoring

A separate Jenkins Pipeline uses `Jenkinsfile.drift` with **Pipeline script from SCM**, the `main` branch, and the same Agent label `docker-aws-maven`.

It uses a scheduled trigger:

```groovy
triggers {
    cron('H/3 * * * *')
}
```

Unlike `pollSCM`, the cron trigger runs the job independently of source-code changes. `disableConcurrentBuilds()` prevents overlapping drift-check builds.

The job initializes the Terraform S3 backend and executes:

```bash
terraform plan -detailed-exitcode -input=false -no-color
```

The plan output is saved to `terraform/drift-report.txt` and archived as a Jenkins artifact, including when the Terraform command returns a nonzero exit code.

Terraform exit codes are interpreted as follows:

| Exit code | Jenkins result | Meaning |
|---|---|---|
| `0` | `SUCCESS` | No changes proposed |
| `1` | `FAILURE` | Terraform execution error |
| `2` | `UNSTABLE` | Terraform proposes changes |

This Jenkins implementation deliberately uses `UNSTABLE` for detected drift. That is different from the GitHub Actions and GitLab CI implementations.

A successful or unstable check does not automatically run `terraform apply`. Drift is a monitoring result, not an instruction to modify AWS.

### Slack notifications

The Pipeline uses the Slack Notification plugin with the channel `#infra-alerts` and a `post { changed { ... } }` condition.

Notifications are sent when the Jenkins job result changes, such as `SUCCESS → UNSTABLE` or `UNSTABLE → SUCCESS`. A repeated result does not produce a new notification every three minutes.

The message includes a link to the archived Terraform plan. A first-time notification depends on whether Jenkins has an earlier build result to compare.

## Expected outcome

A successful application Pipeline publishes a versioned image, creates a new `todo-task` revision, updates the ECS service and makes the application available through the ALB.

A drift-check Pipeline produces an archived Terraform report and sends Slack alerts only when its build status changes.
