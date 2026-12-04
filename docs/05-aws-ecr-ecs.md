# AWS ECR and ECS

Terraform owns the AWS infrastructure, while Jenkins owns application delivery. Each successful Pipeline run publishes a new image to ECR, registers a new ECS task definition revision, and updates the running service.

## AWS services used

- **EC2:** runs Jenkins Controller, Jenkins Agent, Ansible Controller, and SonarQube.
- **ECR:** stores application Docker images.
- **ECS Fargate:** runs the application container.
- **Application Load Balancer:** exposes the application over HTTP.
- **IAM:** provides ECS execution permissions and AWS access for the Jenkins Agent.
- **CloudWatch Logs:** stores ECS container logs.
- **S3:** stores Terraform remote state and the native lockfile.
- **VPC and Security Groups:** control network access between project components.

## Deployment flow

1. Jenkins builds the Spring Boot JAR.
2. Jenkins builds a Docker image tagged with its build number.
3. Jenkins authenticates to ECR using temporary credentials provided by the Jenkins Agent IAM Role.
4. Jenkins pushes the image to `todo-app`.
5. `scripts/deploy-ecs.sh` replaces the image and AWS account placeholders in the ECS task definition template.
6. Jenkins registers a new `todo-task` task definition revision.
7. Jenkins updates `todo-ecs-service` to use that revision.
8. Jenkins waits for the ECS service to become stable.
9. The Application Load Balancer routes traffic to the healthy ECS task.

Pushing a new image to ECR alone does not change the image used by an existing ECS task. The ECS service must be updated to a new task definition revision.

## Terraform-managed resources

Main Terraform creates:

- ECR repository `todo-app`;
- ECS cluster `newcluster`;
- ECS task definition family `todo-task`;
- ECS service `todo-ecs-service`;
- CloudWatch log group `/ecs/todo-task`;
- Application Load Balancer, target group, and HTTP listener;
- Security Groups for the ALB and ECS tasks;
- IAM role `ecsTaskExecutionRole`;
- Jenkins Controller, Jenkins Agent, Ansible Controller, and SonarQube EC2 instances.

Bootstrap Terraform creates the S3 remote state bucket and `JenkinsInfraRole` with its EC2 Instance Profile. Bootstrap keeps a separate local state.

## ECR configuration

| Setting | Value |
|---|---|
| AWS region | `us-east-1` |
| Repository | `todo-app` |
| Registry | `<AWS_ACCOUNT_ID>.dkr.ecr.us-east-1.amazonaws.com` |
| Image tag | Jenkins `BUILD_NUMBER` |

The ECR repository uses mutable tags and does not enable image scanning on push in the current Terraform configuration.

The repository uses `force_delete = false`. If images remain in ECR, `terraform destroy` cannot delete this repository until the images are removed.

Jenkins retrieves the account ID using AWS STS instead of storing a fixed ECR registry URL.

## ECS configuration

| Setting | Value |
|---|---|
| Cluster | `newcluster` |
| Service | `todo-ecs-service` |
| Task definition family | `todo-task` |
| Container name | `todo` |
| Container port | `8080` |
| Launch type | Fargate |
| CPU | `1024` |
| Memory | `3072` MiB |
| Desired task count | `1` |
| CloudWatch log group | `/ecs/todo-task` |

The ECS task uses `awsvpc` networking and receives a public IP in the current design. The ECS Security Group accepts port `8080` only from the ALB Security Group.

### ECS networking and Availability Zones

The Application Load Balancer and ECS service both use:

```hcl
local.alb_subnet_ids
```

Terraform selects two subnets from the default VPC. Using the same list prevents ECS tasks from being placed in Availability Zones that are not enabled for the ALB.

If an ALB target shows `Unused`, compare the subnets in `terraform/alb.tf` and `terraform/ecs.tf` before changing AWS networking manually.

The target group uses HTTP port `8080` and checks `/`. The accepted HTTP response codes are `200-399`.

## ECS task definition template

Jenkins uses `aws/task-definition-template.json`, which contains:

```text
IMAGE_URI_PLACEHOLDER
AWS_ACCOUNT_ID_PLACEHOLDER
```

During deployment, `scripts/deploy-ecs.sh` retrieves the account ID:

```bash
aws sts get-caller-identity --query Account --output text
```

The script replaces both placeholders using `sed` and creates `task-definition.json`, then registers a new task definition revision.

The ECS execution role ARN is generated dynamically:

```text
arn:aws:iam::<AWS_ACCOUNT_ID>:role/ecsTaskExecutionRole
```

This allows the deployment script to work in a different AWS account without manually editing the account ID in its template.

## Terraform and Jenkins task definition revisions

Terraform creates the initial ECS service and task definition. Jenkins owns application revisions after deployment.

`terraform/ecs.tf` contains:

```hcl
lifecycle {
  ignore_changes = [task_definition]
}
```

This prevents Terraform from rolling the ECS service back to its initial revision during a later `terraform apply` or reporting routine Jenkins deployments as task-definition drift.

### Initial ECS deployment

The Terraform-created task definition references `todo-app:bootstrap` before an image is available in ECR.

Since the ECR repository is initially empty, the first ECS task may fail to start after `terraform apply`. The first successful Jenkins deployment publishes the application image, registers a new task definition, and updates the service.

Check ECS service events and stopped tasks if the application remains unavailable after that deployment.

## Jenkins Agent IAM Role

Bootstrap creates `JenkinsInfraRole` and its Instance Profile. Main Terraform attaches the profile to the Jenkins Agent EC2 instance. IMDSv2 tokens are required by the EC2 metadata configuration.

The IAM role has:

- `PowerUserAccess` for the project's AWS resource operations;
- `IAMReadOnlyAccess` for inspecting IAM resources;
- a `TerraformStateAccess` policy for the S3 backend state object and lockfile;
- restricted `iam:PassRole` permission for `ecsTaskExecutionRole` when passed to `ecs-tasks.amazonaws.com`.

The Agent obtains temporary credentials through the EC2 Instance Metadata Service. Permanent IAM user access keys are not required for the Jenkins Pipeline.

Verify:

```bash
aws sts get-caller-identity
```

The response should identify `JenkinsInfraRole` as the assumed role.

`PowerUserAccess` is intentionally broad for a learning project. A production environment should use a narrower custom policy following least privilege.

## ECS Task Execution Role

Main Terraform creates `ecsTaskExecutionRole` and attaches the AWS-managed policy:

```text
service-role/AmazonECSTaskExecutionRolePolicy
```

ECS uses this role to pull the Docker image and publish container logs. It is distinct from the Jenkins Agent's IAM role.

If task registration fails with `AccessDenied` for `iam:PassRole`, check the bootstrap policy and the execution role ARN rather than storing new AWS access keys in Jenkins.

## Deployment verification

After a successful Jenkins run, verify:

1. ECR contains an image tagged with the Jenkins build number.
2. ECS contains a new `todo-task` revision.
3. `todo-ecs-service` uses that revision.
4. The ECS task is running and healthy.
5. CloudWatch has a log stream under `/ecs/todo-task`.
6. The application opens through the ALB URL returned by:

```bash
terraform output -raw application_url
```

Run the Terraform command from the local `terraform/` directory.

## Data persistence

SQLite data is stored inside the container at:

```text
/app/data/TodoList.db
```

The current ECS task definition does not mount persistent storage. Todo records are lost when ECS replaces or recreates the task.

The project uses `ecs_desired_count = 1`. With multiple tasks, each task would have an independent database and users could receive different data depending on which task handled the request.

This is an explicit limitation of the learning environment. Persistent production data would require an external database or persistent storage.
