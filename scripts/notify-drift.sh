#!/usr/bin/env bash

set -e

# STEP 1: Determine Terraform status

if [ "$PLAN_EXIT_CODE" = "0" ]; then
    CURRENT_STATUS="SUCCESS"
    MESSAGE="Infrastructure is healthy"

elif [ "$PLAN_EXIT_CODE" = "2" ]; then
    CURRENT_STATUS="DRIFT"
    MESSAGE="Terraform detected infrastructure changes"

else
    CURRENT_STATUS="FAILURE"
    MESSAGE="Terraform check failed"
fi

echo "Current status: $CURRENT_STATUS"


# STEP 2: Read previous status from S3

STATUS_FILE="s3://$TF_STATE_BUCKET/todoapp/gitlab-ci/drift-status.txt"
PREVIOUS_STATUS="UNKNOWN"

if aws s3 cp "$STATUS_FILE" previous-status.txt --only-show-errors 2> s3-error.txt; then
    PREVIOUS_STATUS=$(cat previous-status.txt)

elif grep -q "404" s3-error.txt; then
    echo "No previous status found. First run."

else
    cat s3-error.txt
    exit 1
fi

echo "Previous status: $PREVIOUS_STATUS"


# STEP 3: Compare statuses

if [ "$CURRENT_STATUS" = "$PREVIOUS_STATUS" ]; then
    echo "Status unchanged. No notification needed."
    exit 0
fi


# STEP 4: Prepare Slack message

printf '{"text":"%s. Pipeline: %s"}\n' \
    "$MESSAGE" "$CI_PIPELINE_URL" > slack-message.json


# STEP 5: Send notification to Slack

if [ -z "${SLACK_WEBHOOK_URL:-}" ]; then
    echo "ERROR: SLACK_WEBHOOK_URL is missing."
    exit 1
fi

echo "Sending Slack notification..."

curl --fail --silent --show-error \
    -H "Content-Type: application/json" \
    --data @slack-message.json \
    "$SLACK_WEBHOOK_URL"

echo "Slack notification sent."


# STEP 6: Save new status to S3

echo "$CURRENT_STATUS" > current-status.txt

aws s3 cp current-status.txt "$STATUS_FILE" --only-show-errors

echo "New status saved to S3."


