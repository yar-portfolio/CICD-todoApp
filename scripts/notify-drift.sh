#!/usr/bin/env bash

set -e

# STEP 1: Determine the Terraform result

if [ "$PLAN_EXIT_CODE" = "0" ]; then
    CURRENT_STATUS="SUCCESS"
    MESSAGE="✅ Infrastructure is healthy"

elif [ "$PLAN_EXIT_CODE" = "2" ]; then
    CURRENT_STATUS="DRIFT"
    MESSAGE="⚠️ Terraform detected changes"

else
    CURRENT_STATUS="FAILURE"
    MESSAGE="❌ Terraform check failed"
fi

echo "Current status: $CURRENT_STATUS"


# STEP 2: Get the previous status from S3

S3_FILE="s3://$STATE_BUCKET/todoapp/github-actions/drift-status.txt"

LOCAL_FILE="/tmp/previous-drift-status.txt"

PREVIOUS_STATUS="UNKNOWN"

if aws s3 cp "$S3_FILE" "$LOCAL_FILE" --only-show-errors; then
    PREVIOUS_STATUS=$(cat "$LOCAL_FILE")
fi

echo "Previous status: $PREVIOUS_STATUS"


# STEP 3: Compare the statuses

if [ "$CURRENT_STATUS" = "$PREVIOUS_STATUS" ]; then
    echo "Status has not changed."
    echo "Slack notification is not needed."
    exit 0
fi


# STEP 4: Prepare the Slack message

RUN_URL="https://github.com/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"

cat > /tmp/slack-message.json <<EOF
{
  "text": "$MESSAGE. Report: $RUN_URL"
}
EOF


# STEP 5: Send the message to Slack

curl --fail --silent --show-error \
    -H "Content-Type: application/json" \
    --data @/tmp/slack-message.json \
    "$SLACK_WEBHOOK_URL"

echo "Slack notification sent."


# STEP 6: Save the new status to S3

echo "$CURRENT_STATUS" > /tmp/current-drift-status.txt

aws s3 cp \
    /tmp/current-drift-status.txt \
    "$S3_FILE" \
    --only-show-errors

echo "New status saved to S3."

