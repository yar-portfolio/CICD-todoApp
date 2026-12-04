# Terraform and Ansible Setup

## 1. Requirements

- Terraform 1.10 or newer for native S3 state locking.
- AWS CLI and AWS credentials authorized to provision EC2, IAM, ECR, ECS, ALB, CloudWatch and S3 resources.
- An existing EC2 key pair in the target AWS region.
- An SSH client, `ssh-agent`, the local private key and a terminal.
- A GitLab project with the application code on its `main` branch.
- A SonarQube Cloud project and a Slack incoming webhook for monitoring.

Verify the local environment with `terraform version`, `aws --version` and `aws sts get-caller-identity`.

Do not use AWS root credentials.

## 2. Bootstrap the Terraform state bucket

The `bootstrap/` configuration creates an S3 bucket for the main Terraform state with versioning, AES-256 server-side encryption and public access blocking. Bootstrap has its own local Terraform state.

From the repository root:

1. Run `cd bootstrap`.
2. Run `terraform init`.
3. Run `terraform apply`.
4. Get the bucket name using `terraform output -raw bucket_name`.
5. Record the bucket name for Terraform initialization and GitLab CI/CD Variables.

The S3 bucket uses `prevent_destroy = true` and is managed separately from the application infrastructure.

## 3. Terraform variables

From the repository root, enter `terraform/` and create a local variables file:

- `cd terraform`
- `cp terraform.tfvars.example terraform.tfvars`

Set the values for the AWS deployment, including:

- `aws_region` — AWS region, normally `us-east-1`.
- `key_name` — existing EC2 SSH key pair.
- `admin_cidr` — administrator public IPv4 CIDR.
- `gitlab_runner_instance_type` — EC2 type for the GitLab Runner.
- `ansible_controller_instance_type` — EC2 type for the Ansible Controller.
- `ecs_desired_count` — number of running application tasks.
- `tf_state_bucket` — S3 bucket name returned by bootstrap.

The `tf_state_bucket` variable is required by `terraform/gitlab-runner-iam.tf` to grant the Runner IAM role access to the Terraform state, lockfile and drift status.

Add `tf_state_bucket = "BUCKET_NAME"` to your local `terraform.tfvars` file, replacing the placeholder with the actual bootstrap bucket name.

The local `terraform.tfvars` file is excluded from Git.

## 4. Initialize the S3 backend and apply Terraform

From the `terraform/` directory:

1. Run `terraform init -backend-config="bucket=BUCKET_NAME"`.
2. Run `terraform fmt -check`.
3. Run `terraform validate`.
4. Run `terraform plan`.
5. Run `terraform apply`.
6. Run `terraform output`.

The backend stores state at `todoapp/gitlab-ci/terraform.tfstate` in the selected S3 bucket. The backend enables encryption and native S3 lockfile-based state locking.

Useful Terraform outputs:

- `gitlab_runner_private_ip`
- `gitlab_runner_public_ip`
- `ansible_controller_public_ip`
- `ecr_repository_url`
- `ecs_cluster_name`
- `ecs_service_name`
- `ecs_task_family`
- `ecs_task_execution_role_arn`
- `ecs_log_group`
- `application_url`

AWS deployment jobs use the IAM instance profile attached to the EC2 Runner; Terraform does not export AWS Access Keys for GitLab CI.

## 5. Create the GitLab Runner

In the GitLab application project, open **Settings → CI/CD → Runners → New project runner**.

Configure:

- **Tags:** `aws`, `docker`, `ec2`.
- **Run untagged jobs:** disabled.
- **Project assignment:** this project only.
- **Protected:** enable only when compatible with the branches that should use the Runner.

Copy the `glrt-` Runner authentication token. Ansible uses it to register the Docker executor.

## 6. Configure the Runner automatically with Ansible

The setup script uses the Terraform outputs to locate the Ansible Controller and GitLab Runner. It prepares the inventory and runs the Ansible playbook remotely without copying a private SSH key to the Controller.

From the project root on your local machine:

1. Ensure the AWS credentials used for local Terraform can read the existing state and outputs.
2. Start the SSH agent if necessary: `eval "$(ssh-agent -s)"`.
3. Load your EC2 SSH key: `ssh-add ~/.ssh/todo-app-key.pem`.
4. Check the key with `ssh-add -l`.
5. Run `bash scripts/setup-ansible.sh`.
6. When prompted, supply the GitLab Runner authentication token beginning with `glrt-`.

The setup script:

1. Reads `ansible_controller_public_ip` and `gitlab_runner_private_ip` from Terraform outputs.
2. Generates a temporary Ansible inventory with the Runner private IP.
3. Checks the local SSH agent and waits for cloud-init on the Ansible Controller.
4. Clones or updates the `gitlab-ci` branch of the GitHub portfolio repository on the Controller.
5. Copies the temporary inventory to the Controller.
6. Uses SSH agent forwarding and passes the token through the SSH session.
7. Runs `ansible-playbook -i inventory/hosts.ini playbooks/site.yml`.

The playbook installs Docker and GitLab Runner, configures the Docker executor, registers the Runner and checks its GitLab connection. Its Runner registration task uses `no_log: true` to avoid printing the token.

The inventory is generated for the setup process and is not tracked by Git. The token and private SSH key must not be stored in the repository or copied into project files.

## 7. Verify GitLab Runner registration

After the setup script completes:

- Open **GitLab → Settings → CI/CD → Runners** and verify the Runner is **Online**.
- Confirm the Runner belongs to the correct GitLab project and uses the tags `aws`, `docker` and `ec2`.
- Confirm **Run untagged jobs** is disabled.
- If registration fails, inspect the setup output and the Runner's service logs. See `docs/06-troubleshooting.md`.

Terraform creates the EC2 infrastructure; Ansible installs and configures the GitLab Runner. The Runner object and authentication token are created manually in GitLab once, before running the setup script.

## 9. Configure GitLab CI/CD variables

Open **GitLab → Settings → CI/CD → Variables**.

Application deployment variables:

- `AWS_DEFAULT_REGION` — AWS region from `terraform.tfvars`.
- `ECR_REPOSITORY_URL` — `terraform output -raw ecr_repository_url`.
- `ECS_CLUSTER` — `terraform output -raw ecs_cluster_name`.
- `ECS_SERVICE` — `terraform output -raw ecs_service_name`.
- `ECS_TASK_FAMILY` — `terraform output -raw ecs_task_family`.
- `ECS_TASK_EXECUTION_ROLE_ARN` — `terraform output -raw ecs_task_execution_role_arn`.
- `ECS_LOG_GROUP` — `terraform output -raw ecs_log_group`.
- `APPLICATION_URL` — `terraform output -raw application_url`.

SonarQube Cloud variables:

- `SONAR_ORGANIZATION` — organization key.
- `SONAR_PROJECT_KEY` — project key.
- `SONAR_TOKEN` — analysis token, stored securely.

Infrastructure drift variables:

- `TF_STATE_BUCKET` — S3 bucket name returned by bootstrap.
- `TF_VAR_admin_cidr` — the **same** administrator CIDR used during `terraform apply` to avoid configuration differences in the drift plan.
- `SLACK_WEBHOOK_URL` — Slack incoming webhook URL, stored securely.

If the Terraform infrastructure uses non-default input values, make the same values available to drift checks through corresponding `TF_VAR_` variables.

The Runner obtains temporary AWS credentials through its EC2 IAM instance profile. Do not add long-lived `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` variables for this setup.

Protected variables must be available to the branch and Pipeline Schedule that use them. Do not include token values in screenshots.

## 10. Synchronize the GitHub and GitLab repositories

The project is maintained publicly on GitHub in the `gitlab-ci` branch and executed on GitLab in the `main` branch. The two Git histories must be kept synchronized.

When GitLab has been configured as a Git remote named `gitlab`, publish updates from the local project:

- `git push origin gitlab-ci`
- `git fetch gitlab`
- `git push gitlab gitlab-ci:main`

If a push is rejected as non-fast-forward, inspect the target history before resolving it. Do not use `--force` as a routine synchronization command. Back up the target branch before an intentional history replacement.

## 11. Run the application pipeline

Push the project to the `main` branch in GitLab.

Expected application jobs:

1. `test-job`
2. `build-job`
3. `sonarqube-check-job`
4. `push-image-job`
5. `deploy-ecs-job`

After a successful deployment, open `APPLICATION_URL` and verify that the application is reachable through the ALB.

The GitHub `gitlab-ci` branch stores the public portfolio copy; it is not the execution target for this GitLab pipeline.

## 12. Create the drift-check schedule

Open **GitLab → Build → Pipeline schedules** in the GitLab project.

Create a schedule with:

- **Target branch:** `main`.
- **Schedule:** for example `*/5 * * * *` for checks every five minutes, subject to GitLab schedule limits.
- **Variable:** `DRIFT_CHECK`.
- **Value:** `true`.

A pipeline started by this schedule runs `drift-check-job` and skips the application delivery jobs. Add `DRIFT_CHECK` as a schedule **CI/CD variable**, not a pipeline input.

The job uses Terraform `1.15.5`, reads the S3 state and executes `terraform plan -detailed-exitcode`. It does not apply changes.

## 13. Verify infrastructure drift detection

Start a **new** run from **Build → Pipeline schedules → Run** to confirm its configuration. Retrying an older job reuses the original commit SHA and does not test newly pushed Terraform changes.

Verify:

1. Only `drift-check-job` runs.
2. AWS identity verification succeeds.
3. Terraform initializes the S3 backend.
4. Terraform completes its plan.
5. `terraform/drift-report.txt` is available as an artifact for seven days.
6. The notification script records status in `s3://TF_STATE_BUCKET/todoapp/gitlab-ci/drift-status.txt`.
7. Slack receives a notification when the status differs from the previously stored value.

The possible status values are `SUCCESS`, `DRIFT` and `FAILURE`. Repeated checks with an unchanged status do not send additional messages. On the first check, the status object may not exist yet; the notification script treats an S3 404 as an initial `UNKNOWN` status, then stores the new result after successfully notifying Slack.

## 14. Verify application deployment

- GitLab Runner is Online and matches the job tags.
- Maven tests and Checkstyle pass.
- SonarQube Cloud Quality Gate passes.
- ECR contains the image tagged with the GitLab pipeline number.
- ECS uses a new task definition revision.
- ECS service runs the required number of tasks.
- ALB serves the application.

## 15. Destroy the environment

From the main `terraform/` directory:

- `terraform plan -destroy`
- `terraform destroy`

Remove the application CI/CD variables and Runner configuration from GitLab if the environment is no longer needed.

The S3 state bucket belongs to the separate `bootstrap/` configuration and is protected against Terraform destruction. Do not delete the bucket or its state objects while the main infrastructure is still managed by Terraform. Keep the bootstrap local state as long as the bucket is managed by Terraform.
