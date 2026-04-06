#!/bin/bash
# Waits for an ECS task to complete and returns appropriate exit codes.
#
# Required environment variables:
#   ECS_CLUSTER_NAME  - ECS cluster name
#   TASK_ARN          - Full ARN of the ECS task to monitor
#
# Optional environment variables:
#   MAX_WAIT_TIME     - Maximum time to wait in seconds (default: 600)
#   INTERVAL          - Check interval in seconds (default: 15)
#
# Exit codes:
#   0 - Task completed successfully (exit code 0)
#   1 - Task failed (non-zero exit code)
#   2 - Task timed out
#   3 - Unexpected task status
#   4 - Missing required environment variable
#
# Stdout output (structured, for capture by caller):
#   TASK_STATUS=SUCCESS|FAILED|TIMEOUT|ERROR|UNEXPECTED
#   EXIT_CODE=<number>
#   STOP_REASON=<reason>
#   CONTAINER_REASON=<reason>
#   TASK_ID=<id>
set -eo pipefail

for var in ECS_CLUSTER_NAME TASK_ARN; do
  if [ -z "${!var}" ]; then
    echo "Error: $var is required but not set." >&2
    exit 4
  fi
done

MAX_WAIT_TIME="${MAX_WAIT_TIME:-600}"
INTERVAL="${INTERVAL:-15}"

# Extract task ID from ARN for display
TASK_ID=$(echo "$TASK_ARN" | awk -F'/' '{print $NF}')

echo "Monitoring ECS task: $TASK_ID" >&2
echo "Cluster: $ECS_CLUSTER_NAME" >&2
echo "Maximum wait time: ${MAX_WAIT_TIME}s" >&2

end_time=$((SECONDS + MAX_WAIT_TIME))

while [ $SECONDS -lt $end_time ]; do
  TASK_STATUS=$(aws ecs describe-tasks \
    --cluster "$ECS_CLUSTER_NAME" \
    --tasks "$TASK_ARN" \
    --query 'tasks[0].lastStatus' \
    --output text 2>/dev/null || echo "UNKNOWN")

  echo "Task status: $TASK_STATUS" >&2

  if [ "$TASK_STATUS" = "STOPPED" ]; then
    TASK_DETAILS=$(aws ecs describe-tasks \
      --cluster "$ECS_CLUSTER_NAME" \
      --tasks "$TASK_ARN" \
      --query 'tasks[0].{exitCode:containers[0].exitCode,stopReason:stoppedReason,containerReason:containers[0].reason}' \
      --output json 2>/dev/null || echo '{}')

    EXIT_CODE=$(echo "$TASK_DETAILS" | jq -r '.exitCode // "null"')
    STOP_REASON=$(echo "$TASK_DETAILS" | jq -r '.stopReason // "unknown"')
    CONTAINER_REASON=$(echo "$TASK_DETAILS" | jq -r '.containerReason // "unknown"')

    if [ "$EXIT_CODE" = "0" ]; then
      echo "Task completed successfully" >&2
      echo "TASK_STATUS=SUCCESS"
      echo "EXIT_CODE=0"
      echo "TASK_ID=$TASK_ID"
      exit 0
    else
      echo "Task failed with exit code: $EXIT_CODE" >&2
      echo "Stop reason: $STOP_REASON" >&2
      echo "Container reason: $CONTAINER_REASON" >&2
      echo "TASK_STATUS=FAILED"
      echo "EXIT_CODE=$EXIT_CODE"
      echo "STOP_REASON=$STOP_REASON"
      echo "CONTAINER_REASON=$CONTAINER_REASON"
      echo "TASK_ID=$TASK_ID"
      exit 1
    fi
  elif [[ "$TASK_STATUS" =~ ^(PROVISIONING|PENDING|ACTIVATING|RUNNING|DEACTIVATING|STOPPING|DEPROVISIONING)$ ]]; then
    echo "Task in progress, waiting ${INTERVAL}s..." >&2
    sleep "$INTERVAL"
  elif [ "$TASK_STATUS" = "UNKNOWN" ]; then
    echo "Failed to retrieve task status" >&2
    echo "TASK_STATUS=ERROR"
    echo "TASK_ID=$TASK_ID"
    exit 3
  else
    echo "Unexpected task status: $TASK_STATUS" >&2
    echo "TASK_STATUS=UNEXPECTED"
    echo "LAST_STATUS=$TASK_STATUS"
    echo "TASK_ID=$TASK_ID"
    exit 3
  fi
done

# Timeout reached
echo "Task monitoring timed out after ${MAX_WAIT_TIME}s" >&2
echo "TASK_STATUS=TIMEOUT"
echo "MAX_WAIT_TIME=$MAX_WAIT_TIME"
echo "TASK_ID=$TASK_ID"
exit 2
