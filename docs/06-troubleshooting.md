# Troubleshooting

This guide covers problems encountered while configuring the Jenkins implementation and common checks for later deployments. It distinguishes build failures, infrastructure problems, and expected Terraform drift results.

Start with the failed Jenkins stage or drift-check build and read the Console Output. For infrastructure issues, also inspect Terraform plans, EC2 service logs, ECS events, and CloudWatch logs.

## Maven build fails

Verify Java 21 and Maven 3.9 or newer:

```bash
java -version
mvn -version
mvn clean verify
```

Run Maven from the repository root. If verification fails outside Jenkins, investigate the application build before changing Jenkins configuration.

## JAR file is missing

The Dockerfile expects:

```text
target/todolist-app-1.0.0.jar
```

Build and verify the artifact:

```bash
mvn clean package
ls -l target/todolist-app-1.0.0.jar
```

Check that the Maven version, project version, and generated JAR filename match the Dockerfile.

## Docker image build fails

Verify the Docker daemon and JAR artifact:

```bash
docker version
ls -l target/todolist-app-1.0.0.jar
docker build -t todo-app:local .
```

On the Jenkins Agent, check whether the `jenkins` user can access `/var/run/docker.sock`:

```bash
groups jenkins
sudo -u jenkins docker version
```

After updating group membership, reconnect or restart the Agent so new permissions take effect.

**Security:** access to the Docker socket effectively grants very high privileges on the host. Keep Docker builds on the dedicated, trusted Jenkins Agent.

## Container starts but the application is unavailable

Inspect the running container and logs:

```bash
docker ps
docker logs CONTAINER_ID
```

The application listens on port `8080`. For local testing:

```bash
docker run --rm -p 8080:8080 todo-app:local
```

Open `http://localhost:8080`.

## Local run fails because the data directory is missing

The application expects a `data/` directory in the project root:

```bash
mkdir -p data
```

The repository preserves this directory with `data/.gitkeep`.

## Terraform reports that a resource already exists

A resource with the same name may already exist in AWS, but not in the current Terraform state.

Check the AWS account, region, resource name, and `terraform state list`. Do not delete existing resources without confirming ownership and backup requirements.

If the resource belongs to this environment, consider importing it into Terraform state. Delete an unused resource only when you are certain it is safe to do so.

`terraform destroy` removes only resources managed by the state currently in use; manually created resources may remain.

## Terraform cannot initialize the S3 backend

The main Terraform configuration uses S3 state key `todoapp/terraform.tfstate` in `us-east-1`, with encryption and native lockfile support.

If initialization fails:

- Confirm the bootstrap configuration has been applied.
- Retrieve the bucket name with `terraform -chdir=bootstrap output -raw bucket_name`.
- Check that `terraform/backend.tf` names the existing bucket.
- Verify the AWS identity and its permissions for the state object and `.tflock` file.
- Use Terraform 1.10 or newer.

Bootstrap keeps a separate **local** state. Back it up securely. Do not delete the S3 backend while the main infrastructure is still managed by it.

Do not run `terraform apply` against an accidentally empty replacement state without first investigating the original state.

## Terraform cannot delete the ECR repository

The `todo-app` repository uses `force_delete = false`. Terraform cannot remove it while Docker images remain.

Open **Amazon ECR → Private repositories → todo-app**, delete images if the environment is being retired, then retry `terraform destroy`.

Destroy the main infrastructure before considering bootstrap cleanup.

## Automated Ansible setup cannot connect

Use the repository script rather than manually copying private SSH keys to the Ansible Controller:

```bash
eval "$(ssh-agent -s)"
ssh-add ~/.ssh/todo-app-key.pem
bash scripts/setup-ansible.sh
```

The script obtains EC2 IP addresses through Terraform outputs, creates a temporary inventory, uses `ssh -A`, updates the repository on the Ansible Controller, transfers the inventory, and runs `ansible-playbook`.

If it fails, verify:

- Terraform state is initialized and the EC2 outputs match current instances.
- The EC2 key pair matches the local private key.
- `ssh-add -l` shows a loaded identity.
- TCP `22` is allowed along the necessary SSH paths.
- The Ansible Controller has finished `cloud-init`.
- The local machine permits SSH agent forwarding.

The private key remains on the local computer; it is not copied to the Ansible Controller. Agent forwarding should only be used with a trusted controller.

## Ansible variable is undefined

When troubleshooting manually on the Ansible Controller, run from the repository's `ansible/` directory:

```bash
cd ~/CICD-todoApp/ansible
ansible-playbook -i inventory/hosts.ini playbooks/site.yml
```

This allows Ansible to locate `ansible.cfg`, `group_vars/`, and the inventory. Check for spelling mistakes and missing variable files.

The normal deployment path is `bash scripts/setup-ansible.sh`, which changes to the correct directory automatically.

## Jenkins Pipeline waits for an Agent

The main `Jenkinsfile` and `Jenkinsfile.drift` require the label:

```text
docker-aws-maven
```

Open **Manage Jenkins → Nodes**. Check that the Agent is online, has the matching label, and is available to accept builds.

If the Agent is offline, investigate SSH connectivity and the node log before changing the Pipeline definition.

## Jenkins cannot connect to the SSH Agent

Open **Manage Jenkins → Nodes → jenkins-agent → Configure**.

Check:

- **Launch method:** `Launch agents via SSH`;
- **Host:** private IP of Jenkins Agent EC2;
- **Username:** `jenkins`;
- **Remote root directory:** `/home/jenkins/agent`;
- **Credentials:** matching SSH private key;
- **Security Group:** TCP port `22` from Jenkins Controller;
- **Host Key Verification Strategy:** `Manually trusted key Verification Strategy`.

After EC2 recreation, the Agent's SSH host key may change. Verify the new host key before accepting it in Jenkins and relaunch the node.

## Jenkins cannot find Java or Maven

In **Manage Jenkins → Tools**, the configured names must be:

- JDK: `JDK21`;
- Maven: `MAVEN3.9`;
- SonarQube Scanner: `sonar8.0`.

On the Jenkins Agent check:

```bash
java -version
mvn -version
docker --version
aws --version
```

The `VERIFY AGENT` stage checks these dependencies before building.

## Jenkins cannot clone the repository

The Pipeline checks out the GitHub `main` branch from:

```text
https://github.com/yar-portfolio/CICD-todoApp.git
```

Confirm the repository URL, selected branch, installed Git binary, and outbound internet access from the Agent. The repository is public and does not require Git credentials for normal checkout.

## SonarQube analysis fails

This Jenkins implementation uses a self-hosted SonarQube EC2 server, not SonarQube Cloud.

Check **Manage Jenkins → System → SonarQube servers**:

- Server name `sonarserver`;
- Server URL `http://SONARQUBE_PRIVATE_IP:9000`;
- Valid `sonar-token` credential.

Check **Manage Jenkins → Tools** for scanner name `sonar8.0`.

On the SonarQube EC2 instance:

```bash
sudo systemctl status sonarqube
sudo journalctl -u sonarqube -n 100 --no-pager
```

## Jenkins Agent cannot reach SonarQube

The SonarQube Security Group must allow TCP `9000` from the Jenkins Agent Security Group.

Test from the Agent:

```bash
curl http://SONARQUBE_PRIVATE_IP:9000/api/system/status
```

If the connection fails, check the IP address, EC2 instance state, service, and inbound Security Group rule.

## Quality Gate stage is stuck

`waitForQualityGate abortPipeline: true` requires a webhook response from SonarQube to the **Jenkins Controller**.

Configure the webhook under **SonarQube → Administration → Configuration → Webhooks**:

```text
http://JENKINS_CONTROLLER_PRIVATE_IP:8080/sonarqube-webhook/
```

The trailing slash is important. Check that SonarQube can reach the Controller on TCP `8080` and inspect the webhook delivery status. Successful scanner execution alone does not complete the Quality Gate step.

## AWS authentication or ECR push fails

On the Jenkins Agent run:

```bash
aws sts get-caller-identity
```

The identity should reference `assumed-role/JenkinsInfraRole`.

The role is attached through an EC2 Instance Profile; permanent AWS Access Keys are not needed in Jenkins. Verify that stale environment credentials are not overriding the instance role.

For ECR push problems, check that `todo-app` exists in `us-east-1` and that the role can authenticate to ECR and publish images.

For task definition registration, verify `iam:PassRole` on `ecsTaskExecutionRole`. A role that can push images is not necessarily allowed to register and deploy ECS tasks.

The learning environment uses broad `PowerUserAccess` permissions. Production permissions should be narrowed to least privilege.

## ECS deployment fails

Open **AWS Console → ECS → Clusters → newcluster → Services → todo-ecs-service → Events**.

Check:

- ECR contains the expected image tag, generated from Jenkins `BUILD_NUMBER`.
- A new revision exists under task definition family `todo-task`.
- `scripts/deploy-ecs.sh` registered that revision and called `update-service`.
- Jenkins can pass `ecsTaskExecutionRole`.
- The region is `us-east-1`.

Pushing the Docker image does not by itself update a running ECS service.

## First ECS task fails before the first Jenkins deployment

The Terraform-created task definition initially references the image tag `bootstrap`, but ECR is empty after the first `terraform apply`.

The initial ECS task may fail to pull the image. Run the first successful Jenkins Pipeline to push a real image, register a new task definition revision, and update the service.

If the failure continues after deployment, inspect ECS events and stopped-task reasons.

## ECS task starts and then stops

Open the ECS service, filter **Tasks** by **Stopped**, and inspect the latest task's stopped reason, container exit code, and message.

Read CloudWatch logs under `/ecs/todo-task`.

Typical problems include missing images, failure to pull an image, an application startup error, the wrong container port, or unhealthy ALB targets.

## ECS target is in a disabled Availability Zone

In **EC2 → Target Groups → todo-target-group → Targets**, a target may display `Unused` when the task's Availability Zone is not enabled for the ALB.

Both `terraform/alb.tf` and `terraform/ecs.tf` now use `local.alb_subnet_ids`, selecting the same subnets for ALB and ECS. Verify that this code is applied before manually changing networking in AWS.

## Application works but Todo data disappears

SQLite data lives inside the container at `/app/data/TodoList.db`. ECS task replacement starts a new container without the previous database because no persistent volume is mounted.

The Terraform configuration uses `ecs_desired_count = 1`. With multiple tasks, each container would have a different SQLite database.

This is a known limitation of the demonstration environment, not a CI/CD deployment error.

## Terraform drift check reports unexpected changes

Open the Jenkins drift-check build and download the archived artifact:

```text
terraform/drift-report.txt
```

`Jenkinsfile.drift` runs `terraform plan -detailed-exitcode`, not `terraform apply` or `-refresh-only`.

The Jenkins status mapping is:

- `SUCCESS` — exit code `0`, no changes proposed;
- `UNSTABLE` — exit code `2`, Terraform proposes changes;
- `FAILURE` — exit code `1` or another error.

A `UNSTABLE` result means the check detected differences. It does **not** necessarily mean the pipeline malfunctioned.

Investigate the specific resource in the report before applying any changes.

### False drift caused by admin_cidr

Security Group changes may appear when the local `terraform.tfvars` value differs from the Jenkins `terraform-admin-cidr` Secret text credential.

`Jenkinsfile.drift` maps the credential to `TF_VAR_admin_cidr`. Keep it equal to the effective value used during provisioning.

Changing an administrator's public IP intentionally changes the desired Security Group rule, so review the security implications before updating the credential.

### False drift caused by CRLF and LF

Windows and Linux can produce different line endings in EC2 user data. Since `terraform/ec2.tf` sets `user_data_replace_on_change = true` for the Ansible Controller, a change in user data can cause Terraform to propose replacing that EC2 instance.

The current code normalizes the template:

```hcl
user_data = replace(
  templatefile("${path.module}/templates/ansible-controller-user-data.sh.tftpl", {}),
  "\r\n",
  "\n"
)
```

The repository `.gitattributes` also enforces LF endings for `.tf`, `.tftpl`, and `.sh` files.

Avoid `ignore_changes = [user_data]` as a general workaround; it would hide legitimate configuration changes from drift detection.

If Terraform still proposes replacement, inspect the full plan before applying it. A previously created EC2 instance can differ from the normalized user data and may require an explicitly reviewed one-time replacement.

## Drift-check Slack notifications are missing or repeated

`Jenkinsfile.drift` uses `post { changed { ... } }` with the Slack Notification plugin.

The pipeline sends notifications only when the **Jenkins build result changes** between runs, for example:

- `SUCCESS → UNSTABLE`;
- `UNSTABLE → SUCCESS`;
- `SUCCESS → FAILURE`.

Check the Slack plugin integration, bot token in Jenkins Credentials, configured workspace, and channel `#infra-alerts`.

A repeated `UNSTABLE` result does not send a new message every three minutes. The Slack message links to the archived Terraform report.

## Jenkins trigger does not run as expected

The main `Jenkinsfile` uses `pollSCM('H/3 * * * *')`, which starts builds after detecting source changes. `Jenkinsfile.drift` uses `cron('H/3 * * * *')`, which schedules checks whether or not the source changed.

These triggers are not interchangeable. The hash `H` distributes the schedule and does not guarantee an exact wall-clock execution time.

After creating a Pipeline job, run it manually once to load its definition and trigger settings. An inbound GitHub webhook is not required for the main job.

## SonarQube service fails to start

Check the service and logs:

```bash
sudo systemctl status sonarqube
sudo journalctl -u sonarqube -n 100 --no-pager
sudo tail -n 50 /opt/sonarqube/logs/sonar.log
sudo tail -n 50 /opt/sonarqube/logs/es.log
```

Check Java compatibility, memory, kernel settings, file limits, and service ownership before restarting the process.

## Shell script executable permission is missing on Windows

Git Bash may not preserve the expected Git executable bit when running `chmod +x` on Windows.

Run the setup script explicitly through Bash:

```bash
bash scripts/setup-ansible.sh
```

If Git needs to record the executable bit:

```bash
git update-index --chmod=+x scripts/setup-ansible.sh
```

Running `bash script.sh` does not require the script's executable bit.

## Screenshot safety check

Before committing screenshots, verify that they do not contain AWS credentials, SonarQube or Jenkins tokens, Slack credentials, passwords, SSH private keys, session cookies, Terraform state content, or personal information.
