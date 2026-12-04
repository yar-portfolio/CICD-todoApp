# Terraform and Ansible Infrastructure

This guide takes the environment from an empty AWS account configuration to a working Jenkins CI/CD deployment. Terraform provisions AWS resources, Ansible configures the EC2 hosts, and Jenkins builds and deploys the application.

## What Terraform creates

The main Terraform configuration provisions:

- Jenkins Controller EC2 instance;
- Jenkins Agent EC2 instance;
- Ansible Controller EC2 instance;
- SonarQube EC2 instance;
- Security Groups and ingress rules;
- ECR repository `todo-app`;
- ECS cluster `newcluster`;
- ECS task definition family `todo-task`;
- ECS service `todo-ecs-service`;
- Application Load Balancer, target group, and listener;
- ECS Task Execution IAM role;
- CloudWatch log group `/ecs/todo-task`.

The separate `bootstrap/` configuration creates the Terraform state S3 bucket and the Jenkins Agent IAM Role with its Instance Profile.

## What Ansible configures

- Jenkins Controller with Java 21 and Jenkins;
- Jenkins Agent with Java 21, Maven 3.9.11, Docker, Git, and AWS CLI;
- SonarQube 10.7 as a systemd service.

Ansible runs on the Ansible Controller EC2, but the setup process is initiated from the local computer through `scripts/setup-ansible.sh`.

## Deployment scope and trade-offs

The project uses:

- the default VPC and public subnets;
- public IPv4 addresses on EC2 instances;
- HTTP rather than HTTPS for Jenkins, SonarQube, and the ALB;
- an encrypted S3 backend with native locking for main Terraform state;
- separate local Terraform state for bootstrap;
- manual Jenkins, SonarQube, and Slack integration settings after provisioning;
- SQLite inside the application container without persistent ECS storage.

This is a learning environment. AWS resources may incur charges while running.

## Where to run commands

| Location | Commands |
|---|---|
| Local computer | Bootstrap Terraform, main Terraform, `scripts/setup-ansible.sh` |
| Ansible Controller | Playbooks launched automatically by the setup script |
| Jenkins web interface | Nodes, tools, credentials, SonarQube, Slack, and Pipeline jobs |
| Jenkins Agent | Pipeline build, Docker operations, AWS CLI, Terraform drift check |

Do not run `terraform output` on the Ansible Controller. The main state is initialized and managed from the local project and accessed by Jenkins during drift checks.

## Prerequisites

Install on the local computer:

- Terraform 1.10 or newer;
- AWS CLI;
- Git;
- SSH client and `ssh-agent`.

Prepare AWS access:

1. Configure AWS CLI access for the target account.
2. Select AWS region `us-east-1`.
3. Create an EC2 key pair named `todo-app-key`, or choose another name.
4. Save the private key locally as `~/.ssh/todo-app-key.pem`.
5. Protect it with `chmod 600 ~/.ssh/todo-app-key.pem` where supported.
6. Verify the region has a default VPC and at least two suitable default subnets.
7. Determine your public IPv4 address as a `/32` CIDR for `admin_cidr`.

The Terraform `key_name` variable contains the EC2 key pair name, not the `.pem` filename.

## 1. Bootstrap the infrastructure

From the repository root, initialize, review, and apply the separate bootstrap configuration:

```bash
terraform -chdir=bootstrap init
terraform -chdir=bootstrap plan
terraform -chdir=bootstrap apply
```

Bootstrap creates:

- an S3 state bucket with versioning;
- SSE-S3 encryption and public access restrictions;
- `JenkinsInfraRole` and its Instance Profile;
- S3 state and lockfile permissions;
- broad AWS resource permissions plus restricted `iam:PassRole` for the ECS execution role.

Retrieve the generated bucket name:

```bash
terraform -chdir=bootstrap output -raw bucket_name
```

Open `terraform/backend.tf` and set its `bucket` value to the newly created S3 bucket name. This Jenkins branch stores the bucket name directly in the backend configuration.

The main backend uses:

- **State key:** `todoapp/terraform.tfstate`;
- **Region:** `us-east-1`;
- **Encryption:** enabled;
- **Native S3 locking:** enabled with `use_lockfile = true`.

Bootstrap keeps a **separate local state**. Back up that state securely and never commit state files or sensitive credentials to Git.

The bootstrap bucket must exist before main Terraform initialization. Do not destroy the bucket while the main state is still required.

## 2. Create the main infrastructure

Run the following steps on the local computer.

If necessary, clone the correct repository and switch to the Jenkins branch:

```bash
git clone https://github.com/yar-portfolio/CICD-todoApp.git
cd CICD-todoApp
git switch main
```

Create the local Terraform variables file:

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
```

Edit `terraform.tfvars` to match your environment:

```hcl
aws_region = "us-east-1"
key_name   = "todo-app-key"
admin_cidr = "YOUR_PUBLIC_IP/32"

jenkins_controller_instance_type = "t3.medium"
jenkins_agent_instance_type      = "t3.medium"
ansible_controller_instance_type = "t3.micro"
sonarqube_instance_type          = "t3.medium"

ecs_desired_count = 1
```

Replace `YOUR_PUBLIC_IP/32` with the real administrator IPv4 CIDR. An example is `203.0.113.10/32`, but do not use an example address in a real deployment.

Initialize and validate the S3-backed main configuration:

```bash
terraform init
terraform fmt -check
terraform validate
```

Review and apply the plan:

```bash
terraform plan -out=tfplan
terraform apply tfplan
terraform output
```

The first ECS service task may fail while ECR is empty. The initial task definition uses an image tagged `bootstrap`, which is not pushed by Terraform. The first Jenkins deployment will publish a usable image and update the service.

### Network and task revision configuration

The ALB and ECS Service use the same subnet list, `local.alb_subnet_ids`. This prevents ECS tasks from being placed in Availability Zones not enabled for the ALB.

Main Terraform has `ignore_changes = [task_definition]` on the ECS service. Jenkins creates the application task definition revisions, so later Terraform plans should not roll back the service to its initial revision.

## 3. Configure EC2 instances using Ansible

The project includes the automated setup script:

```text
scripts/setup-ansible.sh
```

Run it locally after `terraform apply`. First load the EC2 SSH key into the local SSH agent:

```bash
eval "$(ssh-agent -s)"
ssh-add ~/.ssh/todo-app-key.pem
ssh-add -l
```

Return to the repository root and execute:

```bash
cd ..
bash scripts/setup-ansible.sh
```

The script:

1. Reads `ansible_controller_public_ip`, `jenkins_controller_private_ip`, `jenkins_agent_private_ip`, and `sonarqube_private_ip` from Terraform outputs.
2. Generates a temporary `hosts.ini` inventory.
3. Checks the local SSH agent for a loaded identity.
4. Connects to the Ansible Controller with `ssh -A` and waits for `cloud-init`.
5. Clones the repository's `main` branch on the Ansible Controller or updates it with a fast-forward pull.
6. Transfers the generated inventory to `ansible/inventory/hosts.ini` on the Controller.
7. Runs `ansible-inventory` and `ansible-playbook -i inventory/hosts.ini playbooks/site.yml` from the `ansible/` directory.

The Ansible playbook configures Jenkins Controller, Jenkins Agent, and SonarQube.

The private SSH key **stays on the local computer**. SSH agent forwarding lets the trusted Ansible Controller authenticate to the other EC2 hosts without storing the private key there. Do not use agent forwarding through untrusted hosts.

A successful setup should end with:

```text
=== Ansible configuration completed ===
```

Confirm that the script reached the playbook stage; connecting to EC2 or waiting for cloud-init alone does not establish that configuration succeeded.

No manual EC2 IP substitution, inventory editing, or repository cloning is required. Run the setup script again if the EC2 hosts are recreated.

### Ansible working directory

If a playbook needs to be run manually for troubleshooting, execute it on the Ansible Controller from the checked-out project's `ansible/` directory:

```bash
cd ~/CICD-todoApp/ansible
ansible-playbook -i inventory/hosts.ini playbooks/site.yml
```

This ensures Ansible can load the expected `ansible.cfg`, inventory, and `group_vars` files.

## 4. Finish the Jenkins and SonarQube setup

### 4.1 Open Jenkins

From the local `terraform/` directory:

```bash
terraform output -raw jenkins_controller_url
```

Open the URL in a browser.

### 4.2 Read the initial Jenkins password

From the local `terraform/` directory:

```bash
ssh -i ~/.ssh/todo-app-key.pem \
  ubuntu@$(terraform output -raw jenkins_controller_public_ip) \
  'sudo cat /var/lib/jenkins/secrets/initialAdminPassword'
```

Use the password to complete the Jenkins setup wizard. Create an administrator account and install:

- Pipeline;
- Git;
- SSH Build Agents;
- SonarQube Scanner for Jenkins;
- Credentials Binding;
- Slack Notification.

### 4.3 Prepare SSH access to the Jenkins Agent

Ansible creates the `jenkins` user on the Agent and adds the EC2 public key to:

```text
/home/jenkins/.ssh/authorized_keys
```

This allows the Jenkins Controller to connect using the `jenkins` user when Jenkins has the matching private key stored as a credential.

### 4.4 Add the Jenkins Agent SSH credential

Open **Manage Jenkins → Credentials → System → Global credentials** and create:

- **Kind:** `SSH Username with private key`;
- **ID:** `jenkins-agent-ssh`;
- **Username:** `jenkins`;
- **Private key:** the matching EC2 private key from the local computer.

Store the key only in the secured Jenkins Credentials system; do not commit it or include it in screenshots.

### 4.5 Create the Jenkins Agent node

Open **Manage Jenkins → Nodes → New Node**.

Configure a permanent Agent:

- **Node name:** `jenkins-agent`;
- **Remote root directory:** `/home/jenkins/agent`;
- **Labels:** `docker-aws-maven`;
- **Usage:** `Use this node as much as possible`;
- **Launch method:** `Launch agents via SSH`;
- **Host:** Jenkins Agent private IP;
- **Credentials:** `jenkins-agent-ssh`;
- **Host Key Verification Strategy:** `Manually trusted key Verification Strategy`.

Save the node and select **Relaunch agent** if necessary. When Jenkins requests host-key confirmation, verify the target and accept the correct key. Recreated EC2 instances may have different host keys.

The Agent must show **Online** before starting a Pipeline.

### 4.6 Configure Jenkins tools

Open **Manage Jenkins → Tools**.

Configure JDK:

- **Name:** `JDK21`;
- disable automatic installation;
- **JAVA_HOME:** `/usr/lib/jvm/java-21-openjdk-amd64`.

Configure Maven:

- **Name:** `MAVEN3.9`;
- disable automatic installation;
- **MAVEN_HOME:** `/opt/apache-maven-3.9.11`.

Configure SonarQube Scanner:

- **Name:** `sonar8.0`;
- select automatic installation of an available SonarScanner CLI version.

The names must match `Jenkinsfile` exactly.

### 4.7 Configure SonarQube

Get the public SonarQube URL locally:

```bash
terraform output -raw sonarqube_url
```

Open the URL, sign in, and change the default password on a new installation.

Generate a SonarQube token under **My Account → Security**. Copy it immediately and create a Jenkins **Secret text** credential with ID `sonar-token`.

Get SonarQube's private IP:

```bash
terraform output -raw sonarqube_private_ip
```

Open **Manage Jenkins → System → SonarQube servers** and configure:

- **Name:** `sonarserver`;
- **Server URL:** `http://SONARQUBE_PRIVATE_IP:9000`;
- **Server authentication token:** `sonar-token`.

Jenkins Agent must be able to reach the SonarQube EC2 on TCP port `9000`.

### 4.8 Add the SonarQube webhook

Get the Jenkins Controller private IP locally:

```bash
terraform output -raw jenkins_controller_private_ip
```

Create a SonarQube webhook under **Administration → Configuration → Webhooks**:

- **Name:** `jenkins`;
- **URL:** `http://JENKINS_CONTROLLER_PRIVATE_IP:8080/sonarqube-webhook/`.

Keep the trailing `/`. SonarQube must reach the Jenkins Controller on TCP `8080` for `waitForQualityGate` to finish. The scanner runs on the Agent, but the webhook goes to the Controller.

### 4.9 Verify Jenkins AWS authentication

The Jenkins Agent has the `JenkinsInfraRole` IAM Role through its EC2 Instance Profile. Jenkins does not need permanent AWS access keys.

On the Agent, run:

```bash
aws sts get-caller-identity
```

Verify that the identity corresponds to the expected assumed role and AWS account.

## 5. Check account-specific Pipeline values

From the local `terraform/` directory:

```bash
terraform output -raw aws_account_id
terraform output -raw ecr_repository_url
terraform output -raw ecs_cluster_name
terraform output -raw ecs_service_name
terraform output -raw ecs_task_execution_role_arn
```

The Jenkins Pipeline dynamically retrieves the AWS Account ID through STS. `scripts/deploy-ecs.sh` replaces the account and image placeholders in the task definition template, then registers and deploys a new revision.

The current resource names are:

```text
ECR repository: todo-app
ECS cluster: newcluster
ECS service: todo-ecs-service
Task family: todo-task
Container: todo
```

The Jenkins Agent IAM Role must have permission to pass `ecsTaskExecutionRole` to the ECS service.

## 6. Create and run the Jenkins Pipeline

Create a Jenkins **Pipeline** job using **Pipeline script from SCM**:

- **SCM:** Git;
- **Repository URL:** `https://github.com/yar-portfolio/CICD-todoApp.git`;
- **Branch Specifier:** `*/main`;
- **Script Path:** `Jenkinsfile`.

Run it manually once after job creation. The `Jenkinsfile` uses:

```groovy
pollSCM('H/3 * * * *')
```

This checks the repository for new commits approximately every three minutes. No inbound GitHub webhook is required. Polling is different from the scheduled drift job.

A successful Pipeline:

1. verifies tools on the Jenkins Agent;
2. checks out the `main` branch;
3. tests and packages the application with Maven;
4. runs Checkstyle and SonarQube analysis;
5. waits for the Quality Gate webhook;
6. builds and pushes a versioned Docker image to ECR;
7. registers a new `todo-task` revision;
8. updates `todo-ecs-service`;
9. waits for service stability.

Terraform ignores ECS service task definition changes after Jenkins deployment, preventing a subsequent Terraform plan from rolling back the application revision.

## Configure Terraform drift monitoring

Create a second Jenkins **Pipeline script from SCM** job:

- **Job name:** `terraform-drift-check`;
- **Repository URL:** the same GitHub repository;
- **Branch Specifier:** `*/main`;
- **Script Path:** `Jenkinsfile.drift`.

The drift job uses:

```groovy
cron('H/3 * * * *')
```

This runs approximately every three minutes even when there are no new commits. Concurrent drift-check builds are disabled.

### Terraform admin CIDR credential

Create a Jenkins **Secret text** credential:

- **ID:** `terraform-admin-cidr`;
- **Secret:** exactly the administrator IPv4 CIDR used by the active Terraform configuration.

`Jenkinsfile.drift` binds this value to `TF_VAR_admin_cidr`. Different local and Jenkins values can generate false Security Group drift.

### Drift-check results

The job runs:

```bash
terraform plan -detailed-exitcode -input=false -no-color
```

- Exit code `0` → Jenkins `SUCCESS`: no changes proposed.
- Exit code `1` → Jenkins `FAILURE`: Terraform execution error.
- Exit code `2` → Jenkins `UNSTABLE`: changes proposed.

The complete report is archived as `terraform/drift-report.txt`. This implementation uses `UNSTABLE` deliberately for detected drift; it does not run `terraform apply`.

### Slack configuration

Create or select Slack channel `#infra-alerts`.

Configure the Jenkins Slack Notification plugin with a Slack App bot token stored in Jenkins Credentials. Set the workspace, credentials, bot-user settings, and channel; test the connection.

`Jenkinsfile.drift` uses `post { changed { ... } }`: it sends Slack notifications when the **build result changes**, rather than on every check. The notification contains a link to the archived Terraform report.

### Line-ending consistency

The Ansible Controller EC2 user data is generated from `terraform/templates/ansible-controller-user-data.sh.tftpl`.

Windows CRLF and Linux LF differences can appear as infrastructure changes or even a planned EC2 replacement because `user_data_replace_on_change = true`.

The current Terraform code normalizes line endings with `replace(..., "\r\n", "\n")`. The `.gitattributes` file enforces LF for `.tf`, `.tftpl`, and `.sh` files.

When working on Windows, keep these files normalized. Always inspect a plan that proposes replacing EC2 resources; do not automatically apply it.

## 7. Open the application

After a successful Jenkins Pipeline, run locally from `terraform/`:

```bash
terraform output -raw application_url
```

Open the returned ALB URL. If unavailable, inspect the ECS service events, stopped-task reasons, target group health checks, and CloudWatch log group `/ecs/todo-task`.

## Data persistence

SQLite data is stored inside the running container at `/app/data/TodoList.db`.

The ECS task definition does not mount persistent storage. New task revisions can replace the application container and its database. Keep `ecs_desired_count = 1`; additional tasks would have separate SQLite databases.

## Cleanup

Run cleanup from the local `terraform/` directory.

The ECR repository uses `force_delete = false`, so remove Docker images from ECR before destroying the infrastructure.

Check the resources tracked in the main state:

```bash
terraform state list
```

Review and run:

```bash
terraform destroy
```

Confirm the destroy plan before approving it. Manually created AWS resources or resources from other Terraform states are not necessarily removed.

### Bootstrap cleanup

The main Terraform state does not manage the bootstrap bucket or Jenkins IAM Role. Bootstrap maintains its own local state.

Before removing bootstrap resources:

1. Destroy the main infrastructure while its remote state still exists.
2. Preserve a secure backup of the main and bootstrap states.
3. Verify that no Terraform client or Jenkins drift job needs the bucket.
4. Stop or remove the Jenkins drift job so it cannot keep attempting checks against deleted resources.
5. Carefully review the separate bootstrap destroy plan.

The S3 bucket may contain state object versions or lockfiles that must be dealt with appropriately before bucket deletion.

**Do not delete the Terraform backend bucket before destroying the infrastructure it tracks.** Losing state makes future recovery and clean destruction substantially more difficult.
