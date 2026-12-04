#!/usr/bin/env bash

set -e

# STEP 1: Determine the current status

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

if aws s3 cp "$STATUS_FILE" previous-status.txt --only-show-errors; then
    PREVIOUS_STATUS=$(cat previous-status.txt)
fi

echo "Previous status: $PREVIOUS_STATUS"


# STEP 3: Stop if nothing changed

if [ "$CURRENT_STATUS" = "$PREVIOUS_STATUS" ]; then
    echo "Status unchanged. No Slack notification."
    exit 0
fi


# STEP 4: Prepare Slack message

cat > slack-message.json <<EOF
{
  "text": "$MESSAGE. Pipeline: $CI_PIPELINE_URL"
}

