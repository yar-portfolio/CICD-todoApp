# AWS Infrastructure and Deployment

## Resources

The Terraform configuration provisions:

- GitLab Runner and Ansible Controller EC2 instances.
- EC2 security groups and an IAM instance profile for the GitLab Runner.
- An ECS task execution role.
- An Amazon ECR repository.
- An ECS cluster, initial task definition and ECS service.
- A CloudWatch log group.
- An Application Load Balancer, listener and target group.

The main Terraform state uses an S3 backend. A separate configuration in `bootstrap/` creates the state bucket with versioning, encryption and public access blocking.

The AWS deployment uses the default VPC and selected subnets.

## Networking

The self-hosted GitLab Runner polls GitLab through outbound HTTPS. No inbound GitLab connection to the Runner is required.

SSH access is limited by the administrator CIDR and the Ansible Controller security group. The Docker daemon port is not publicly exposed.

The ALB listens on HTTP port `80` and forwards traffic to the ECS container on port `8080`.

## IAM

The GitLab Runner EC2 instance uses an IAM instance profile. IMDSv2 requires tokens, and the instance metadata response hop limit is set to `2` so Docker-executor jobs can obtain temporary credentials.

The Runner IAM role includes permission areas for:

- reading infrastructure metadata needed by Terraform planning;
- ECR authentication and publishing application images;
- ECS task definition registration and service updates;
- `iam:PassRole` for the ECS task execution role;
- S3 access to the Terraform state file, state lock and drift status object.

The ECS task execution role is separate from the Runner role. ECS uses that role to retrieve the image from ECR and send container logs to CloudWatch.

The current pipeline does not require persistent AWS Access Keys in GitLab CI/CD Variables.

## Terraform remote state

The bootstrap configuration creates the S3 state bucket and keeps its own local Terraform state.

The main backend in `terraform/backend.tf` uses:

- **Region:** `us-east-1`
- **State key:** `todoapp/gitlab-ci/terraform.tfstate`
- **Encryption:** enabled
- **State locking:** native S3 lockfile (`use_lockfile = true`)

The bucket name is supplied during `terraform init`. The same bucket stores the previous drift-check result at `todoapp/gitlab-ci/drift-status.txt`.

## Container image

The pipeline pushes the application image to ECR using this format:

`$ECR_REPOSITORY_URL:$CI_PIPELINE_IID`

The number identifies the GitLab pipeline used to build and publish the image.

## ECS deployment

The first Terraform-created task definition references the `latest` image tag. A newly created ECR repository has no image, so the initial ECS task may not start until the first successful deployment.

The GitLab `deploy-ecs-job` runs `scripts/deploy-ecs.sh`. The script:

1. Replaces the placeholders in `aws/task-definition-template.json`.
2. Generates `aws/task-definition.json` using the image from the current pipeline.
3. Registers a new task definition revision.
4. Updates the ECS service to the new revision.
5. Waits for the service to become stable.

Terraform ignores later changes to the ECS service task definition because application revisions are managed by GitLab CI/CD.

## Infrastructure drift monitoring

The scheduled `drift-check-job` reads the S3 state and compares Terraform configuration against existing AWS resources. The ECS service uses `local.alb_subnet_ids`, matching the ALB subnet selection to avoid incorrect task placement.

A report is saved as a GitLab artifact. The previous `SUCCESS`, `DRIFT` or `FAILURE` status is stored in S3, and Slack is notified when that status changes.

The drift check does not automatically modify AWS resources.

## Endpoint and cleanup

The public application URL is returned by Terraform as `application_url` and provided to the deployment job through `APPLICATION_URL`.

Run `terraform plan -destroy` and `terraform destroy` from `terraform/` to remove the main infrastructure.

The ECR repository uses `force_delete = true`, so it can be deleted with its images during cleanup. The bootstrap S3 bucket is managed separately and protected against accidental destruction.
