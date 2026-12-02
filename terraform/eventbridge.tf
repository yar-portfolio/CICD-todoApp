# GitHub Personal Access Token
variable "github_pat" {
  description = "GitHub PAT for EventBridge"
  type        = string
  sensitive   = true
}

# 1. Connection - GitHub authorization
resource "aws_cloudwatch_event_connection" "github_drift" {
  name               = "todoapp-gha-drift-connection"
  authorization_type = "API_KEY"

  auth_parameters {
    api_key {
      key   = "Authorization"
      value = "Bearer ${var.github_pat}"
    }
  }
}

# 2. API Destination - GitHub workflow endpoint
resource "aws_cloudwatch_event_api_destination" "github_drift" {
  name = "todoapp-gha-drift-api"

  connection_arn = aws_cloudwatch_event_connection.github_drift.arn

  invocation_endpoint = "https://api.github.com/repos/yar-portfolio/CICD-todoApp/actions/workflows/drift.yml/dispatches"

  http_method                      = "POST"
  invocation_rate_limit_per_second = 1
}

# 3. Schedule - every 5 minutes
resource "aws_cloudwatch_event_rule" "github_drift" {
  name                = "todoapp-gha-drift-rule"
  schedule_expression = "rate(5 minutes)"
  state               = "ENABLED"
}

# 4. IAM Role for EventBridge
resource "aws_iam_role" "eventbridge_drift" {
  name = "todoapp-gha-eventbridge-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"

    Statement = [{
      Effect = "Allow"

      Principal = {
        Service = "events.amazonaws.com"
      }

      Action = "sts:AssumeRole"
    }]
  })
}

# 5. Permission to invoke API Destination
resource "aws_iam_role_policy" "eventbridge_drift" {
  name = "InvokeGitHubDriftAPI"
  role = aws_iam_role.eventbridge_drift.id

  policy = jsonencode({
    Version = "2012-10-17"

    Statement = [{
      Effect   = "Allow"
      Action   = "events:InvokeApiDestination"
      Resource = aws_cloudwatch_event_api_destination.github_drift.arn
    }]
  })
}

# 6. Target - connect schedule to GitHub
resource "aws_cloudwatch_event_target" "github_drift" {
  rule      = aws_cloudwatch_event_rule.github_drift.name
  target_id = "GitHubDriftWorkflow"

  arn      = aws_cloudwatch_event_api_destination.github_drift.arn
  role_arn = aws_iam_role.eventbridge_drift.arn

  input = jsonencode({
    ref = "main"
  })

  depends_on = [
    aws_iam_role_policy.eventbridge_drift,
    aws_ecs_service.todo
  ]
}

