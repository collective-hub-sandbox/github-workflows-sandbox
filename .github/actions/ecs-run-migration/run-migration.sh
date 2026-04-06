#!/bin/bash
# Runs a one-off ECS migration task and waits for it to complete.
#
# Registers the task, fires it via run-task, monitors via await-task.sh,
# and reports status with links to Datadog logs and the ECS console.
#
# Required environment variables:
#   ECS_CLUSTER_NAME           - ECS cluster name
#   MIGRATION_TASK_DEFINITION  - Task definition ARN for migration
#   SUBNET_IDS                 - Comma-separated subnet IDs
#   SECURITY_GROUP_ID          - Security group ID
#
# Optional environment variables:
#   LAUNCH_TYPE                - "FARGATE" (default) or a capacity provider name
#   MAX_WAIT_TIME              - Timeout in seconds (default: 600)
#   INTERVAL                   - Poll interval in seconds (default: 15)
#   DEBUG_ENABLED              - Set to "1" for debug output
set -eo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)

function debug() {
  if [ "${DEBUG_ENABLED:-0}" = "1" ]; then
    echo "[DEBUG] $1" >&2
  fi
}

function set_output() {
  if [ -n "$GITHUB_ENV" ]; then
    local status="$1"
    local message="$2"
    local escaped_message
    escaped_message=$(echo "$message" | awk '{printf "%s\\n", $0}' | sed 's/\\n$//')
    echo "MIGRATION_MESSAGE=$escaped_message" >> "$GITHUB_ENV"
    echo "MIGRATION_STATUS=$status" >> "$GITHUB_ENV"
  fi
}

# Validate required inputs
for var in ECS_CLUSTER_NAME MIGRATION_TASK_DEFINITION SUBNET_IDS SECURITY_GROUP_ID; do
  if [ -z "${!var}" ]; then
    echo "Error: $var is required but not set." >&2
    exit 1
  fi
done

LAUNCH_TYPE="${LAUNCH_TYPE:-FARGATE}"
MAX_WAIT_TIME="${MAX_WAIT_TIME:-600}"
INTERVAL="${INTERVAL:-15}"

# Get the region
AWS_REGION=$(aws configure get region 2>/dev/null || echo "us-east-1")

task_definition_short=$(echo "$MIGRATION_TASK_DEFINITION" | cut -d'/' -f2)
echo "Starting migration task with task definition $task_definition_short..."
debug "Full task definition ARN: $MIGRATION_TASK_DEFINITION"

# Build run-task arguments based on launch type
RUN_TASK_ARGS=(
  --cluster "$ECS_CLUSTER_NAME"
  --task-definition "$MIGRATION_TASK_DEFINITION"
  --network-configuration "awsvpcConfiguration={subnets=[$SUBNET_IDS],securityGroups=[$SECURITY_GROUP_ID]}"
)

if [ "$LAUNCH_TYPE" = "FARGATE" ]; then
  RUN_TASK_ARGS+=(--launch-type FARGATE)
else
  # Treat as a capacity provider name (e.g., "primary")
  RUN_TASK_ARGS+=(--capacity-provider-strategy "capacityProvider=$LAUNCH_TYPE,weight=1,base=0")
fi

TASK=$(aws ecs run-task "${RUN_TASK_ARGS[@]}")

# Check for run-task failures
TASK_ERROR=$(echo "$TASK" | jq -r '.failures[0].reason')

if [ "$TASK_ERROR" != "null" ]; then
  friendly_error="$TASK_ERROR"

  # Friendly messages for common ECS placement errors
  # https://docs.aws.amazon.com/AmazonECS/latest/developerguide/api_failures_messages.html
  [[ "$TASK_ERROR" == "AGENT" ]] && friendly_error="ECS Agent isn't responding on container instance"
  [[ "$TASK_ERROR" == "RESOURCE:ENI" ]] && friendly_error="Not enough available network interfaces in the cluster to place this task."
  [[ "$TASK_ERROR" == "RESOURCE:GPU" ]] && friendly_error="Not enough available GPUs in the cluster to place this task."
  [[ "$TASK_ERROR" == "RESOURCE:MEMORY" ]] && friendly_error="Not enough available memory in the cluster to place this task."
  [[ "$TASK_ERROR" == "RESOURCE:CPU" ]] && friendly_error="Not enough available CPU in the cluster to place this task."

  full_error="ERROR: Migration task failed to start: $friendly_error

Find more information here: https://docs.aws.amazon.com/AmazonECS/latest/developerguide/api_failures_messages.html"

  echo "$full_error" >&2
  set_output "ERROR" "@engs-infra - $full_error"
  exit 1
fi

debug "Run-task output: $TASK"

TASK_ARN=$(echo "$TASK" | jq -r '.tasks[0].taskArn')
TASK_ID=$(echo "$TASK_ARN" | cut -d'/' -f3)
TASK_AZ=$(echo "$TASK" | jq -r '.tasks[0].availabilityZone')

LOGS_LINK="https://app.datadoghq.com/logs?query=task_arn%3A%2A${TASK_ID}%2A"
TASK_LINK="https://${AWS_REGION}.console.aws.amazon.com/ecs/v2/clusters/${ECS_CLUSTER_NAME}/tasks/${TASK_ID}/configuration?region=${AWS_REGION}"

cat <<EOF
Started migration task in $TASK_AZ

View the migration logs: $LOGS_LINK
View the migration task: $TASK_LINK

Note: It may take a few minutes before the task starts and the logs start appearing.
EOF

# Wait for the migration task to complete
echo "Waiting for migration task to complete..."

set +e
TASK_RESULT=$(
  ECS_CLUSTER_NAME="$ECS_CLUSTER_NAME" \
  TASK_ARN="$TASK_ARN" \
  MAX_WAIT_TIME="$MAX_WAIT_TIME" \
  INTERVAL="$INTERVAL" \
  "$SCRIPT_DIR/await-task.sh"
)
TASK_RESULT_STATUS=$?
set -e

if [ $TASK_RESULT_STATUS -eq 0 ]; then
  echo "Migration completed successfully!"
  MIGRATION_STATUS="SUCCESS"
  MIGRATION_MESSAGE=$(cat <<EOF
*Migration completed successfully*

View the migration logs <$LOGS_LINK|HERE>
View the migration task <$TASK_LINK|HERE>
EOF
  )
else
  TASK_STATUS=$(echo "$TASK_RESULT" | sed -n 's/^TASK_STATUS=//p')
  TASK_STATUS="${TASK_STATUS:-unknown}"
  TASK_EXIT_CODE=$(echo "$TASK_RESULT" | sed -n 's/^EXIT_CODE=//p')
  TASK_EXIT_CODE="${TASK_EXIT_CODE:-unknown}"
  STOP_REASON=$(echo "$TASK_RESULT" | sed -n 's/^STOP_REASON=//p')
  STOP_REASON="${STOP_REASON:-unknown}"
  CONTAINER_REASON=$(echo "$TASK_RESULT" | sed -n 's/^CONTAINER_REASON=//p')
  CONTAINER_REASON="${CONTAINER_REASON:-unknown}"

  debug "EXIT_CODE=$TASK_RESULT_STATUS"
  debug "TASK_RESULT=$TASK_RESULT"

  case $TASK_RESULT_STATUS in
  1) # Task failed
    echo "Migration failed with exit code: $TASK_EXIT_CODE" >&2
    MIGRATION_STATUS="FAILED"
    MESSAGE_TITLE="*Migration FAILED*"
    MESSAGE_DETAILS="Exit code: $TASK_EXIT_CODE
Stop reason: $STOP_REASON
Container reason: $CONTAINER_REASON"
    ;;
  2) # Task timed out
    echo "Migration task timed out" >&2
    MIGRATION_STATUS="TIMEOUT"
    MESSAGE_TITLE="*Migration TIMED OUT*"
    MESSAGE_DETAILS="The migration task did not complete within the allowed time."
    ;;
  3) # Unexpected status
    echo "Migration task encountered unexpected status" >&2
    MIGRATION_STATUS="FAILED"
    MESSAGE_TITLE="*Migration failed with unexpected status*"
    MESSAGE_DETAILS="Task status: $TASK_STATUS"
    ;;
  *) # Other error
    echo "Migration monitoring failed" >&2
    MIGRATION_STATUS="ERROR"
    MESSAGE_TITLE="*Migration monitoring failed*"
    MESSAGE_DETAILS="See workflow logs for details."
    ;;
  esac

  MIGRATION_MESSAGE=$(cat <<EOF
$MESSAGE_TITLE

$MESSAGE_DETAILS

View the migration logs <$LOGS_LINK|HERE>
View the migration task <$TASK_LINK|HERE>

*DEPLOYMENT ABORTED* - Application deployment has been cancelled due to migration failure.
EOF
  )
fi

set_output "$MIGRATION_STATUS" "$MIGRATION_MESSAGE"

exit $TASK_RESULT_STATUS
