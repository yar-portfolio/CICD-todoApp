# EC2 is allowed to assume this role
resource "aws_iam_role" "gitlab_runner" {
  name = "${var.project_name}-runner-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })
}

# Instance Profile connects IAM Role to EC2
resource "aws_iam_instance_profile" "gitlab_runner" {
  name = "${var.project_name}-runner-profile"
  role = aws_iam_role.gitlab_runner.name
}


variable "tf_state_bucket" {
  description = "S3 bucket with GitLab Terraform State"
  type        = string
}

resource "aws_iam_role_policy" "gitlab_runner" {
  name = "${var.project_name}-runner-policy"
  role = aws_iam_role.gitlab_runner.id

  policy = jsonencode({
    Version = "2012-10-17"

    Statement = [
      # Read AWS infrastructure for Terraform Plan
      {
        Sid    = "ReadInfrastructure"
        Effect = "Allow"
        Action = [
          "ec2:Describe*",
          "ecs:Describe*",
          "ecs:List*",
          "ecr:Describe*",
          "ecr:List*",
          "elasticloadbalancing:Describe*",
          "logs:Describe*",
          "logs:ListTagsForResource",
          "iam:Get*",
          "iam:List*"
        ]
        Resource = "*"
      },

      # Authenticate Docker to ECR
      {
        Sid      = "ECRLogin"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },

      # Push application images to ECR
      {
        Sid    = "ECRPush"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload",
          "ecr:PutImage",
          "ecr:BatchGetImage",
          "ecr:GetDownloadUrlForLayer"
        ]
        Resource = aws_ecr_repository.todo.arn
      },

      # Deploy new ECS task definitions
      {
        Sid    = "ECSDeploy"
        Effect = "Allow"
        Action = [
          "ecs:RegisterTaskDefinition",
          "ecs:UpdateService",
          "ecs:DescribeServices",
          "ecs:DescribeTaskDefinition"
        ]
        Resource = "*"
      },

      # Allow ECS to use the execution role
      {
        Sid      = "PassExecutionRole"
        Effect   = "Allow"
        Action   = ["iam:PassRole"]
        Resource = aws_iam_role.ecs_task_execution.arn

        Condition = {
          StringEquals = {
            "iam:PassedToService" = "ecs-tasks.amazonaws.com"
          }
        }
      },

      # Access the S3 State bucket
      {
        Sid      = "ListStateBucket"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = "arn:aws:s3:::${var.tf_state_bucket}"
      },

      # Read State, manage its lock, and store drift status
      {
        Sid    = "StateFiles"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject"
        ]
        Resource = [
          "arn:aws:s3:::${var.tf_state_bucket}/todoapp/gitlab-ci/terraform.tfstate",
          "arn:aws:s3:::${var.tf_state_bucket}/todoapp/gitlab-ci/terraform.tfstate.tflock",
          "arn:aws:s3:::${var.tf_state_bucket}/todoapp/gitlab-ci/drift-status.txt"
        ]
      },

      # Release Terraform's S3 lock
      {
        Sid      = "DeleteStateLock"
        Effect   = "Allow"
        Action   = ["s3:DeleteObject"]
        Resource = "arn:aws:s3:::${var.tf_state_bucket}/todoapp/gitlab-ci/terraform.tfstate.tflock"
      }
    ]
  })
}

