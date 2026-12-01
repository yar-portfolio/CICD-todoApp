#!/usr/bin/env bash
set -e

# 1. Determine the Terraform result
case "$PLAN_EXIT_CODE" in
  0) STATUS="SUCCESS"; MESSAGE="✅ Infrastructure is healthy" ;;
  2) STATUS="DRIFT";   MESSAGE="⚠️ Terraform detected changes" ;;
  *) STATUS="FAILURE"; MESSAGE="❌ Terraform check failed" ;;
esac

# 2. Read the previous status from S3
S3_PATH="s3://$STATE_BUCKET/todoapp/github-actions/drift-status.txt"

PREVIOUS=$(aws s3 cp "$S3_PATH" - 2>/dev/null || echo "UNKNOWN")

# 3. Stop if nothing changed
if [ "$STATUS" = "$PREVIOUS" ]; then
  echo "No status change. Skipping Slack."
  exit 0
fi

# 4. Send Slack notification
RUN_URL="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"

jq -n --arg text "$MESSAGE | $RUN_URL" '{text: $text}' |
  curl -fsS -H "Content-Type: application/json" \
    -d @- "$SLACK_WEBHOOK_URL"

# 5. Save the current status
echo "$STATUS" | aws s3 cp - "$S3_PATH"

echo "Notification sent: $STATUS"

