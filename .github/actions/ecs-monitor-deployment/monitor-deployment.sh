#!/bin/bash
# Monitors a single ECS service deployment until it completes, fails, or times out.
#
# Required environment variables:
#   ECS_CLUSTER_NAME       - ECS cluster name
#   ECS_SERVICE_PREFIX     - Service name prefix (e.g., "backend-staging")
#   SERVICE_KEY            - Service key from services.yml (e.g., "web", "celery_worker")
#
# Optional environment variables:
#   MAX_WAIT_TIME          - Timeout in seconds (default: 600)
#   INTERVAL               - Poll interval in seconds (default: 15)
set -eo pipefail

for var in ECS_CLUSTER_NAME ECS_SERVICE_PREFIX SERVICE_KEY; do
  if [ -z "${!var}" ]; then
    echo "Error: $var is required but not set." >&2
    exit 1
  fi
done

MAX_WAIT_TIME="${MAX_WAIT_TIME:-600}"
INTERVAL="${INTERVAL:-15}"

# Convert underscores to hyphens for ECS service naming
SERVICE_KEY_HYPHEN=$(echo "$SERVICE_KEY" | tr '_' '-')
ECS_SERVICE_NAME="${ECS_SERVICE_PREFIX}-${SERVICE_KEY_HYPHEN}"

# Get the region for console links (don't overwrite AWS_REGION used by CLI calls)
CONSOLE_REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-$(aws configure get region 2>/dev/null || echo "us-east-1")}}"

end_time=$((SECONDS + MAX_WAIT_TIME))

echo "Monitoring deployment status for $ECS_SERVICE_NAME..."
echo ""

CONSOLE_LINK_PRINTED=false

display_service_events() {
  events=$(aws ecs describe-services \
    --cluster "$ECS_CLUSTER_NAME" \
    --services "$ECS_SERVICE_NAME" \
    --query 'services[0].events[:5]' \
    --output json)

  if [ "$events" != "null" ]; then
    echo "$events" | jq -r '.[] | "\(.createdAt | sub("\\.[0-9]+[+-][0-9]{2}:[0-9]{2}$"; "Z") | fromdateiso8601 | strftime("%Y-%m-%d %H:%M:%S")): \(.message)"'
  else
    echo "No events found for $ECS_SERVICE_NAME."
  fi
}

display_task_status() {
  local deployment_id="$1"

  # Get running/pending and recently stopped tasks
  active_arns=$(aws ecs list-tasks \
    --cluster "$ECS_CLUSTER_NAME" \
    --service-name "$ECS_SERVICE_NAME" \
    --output json 2>/dev/null | jq -r '.taskArns[]' 2>/dev/null)

  stopped_arns=$(aws ecs list-tasks \
    --cluster "$ECS_CLUSTER_NAME" \
    --service-name "$ECS_SERVICE_NAME" \
    --desired-status STOPPED \
    --output json 2>/dev/null | jq -r '.taskArns[]' 2>/dev/null)

  # Combine and deduplicate
  task_arns=$(echo -e "${active_arns}\n${stopped_arns}" | grep -v '^$' | sort -u)

  if [ -z "$task_arns" ]; then
    echo "  No tasks found."
    return
  fi

  # Describe all tasks in one call
  task_details=$(aws ecs describe-tasks \
    --cluster "$ECS_CLUSTER_NAME" \
    --tasks $task_arns \
    --output json 2>/dev/null)

  # Print table header
  printf "  %-14s %-12s %-12s %-12s %s\n" "TASK ID" "STATUS" "HEALTH" "DEPLOYMENT" "CONTAINERS"
  printf "  %-14s %-12s %-12s %-12s %s\n" "──────────────" "────────────" "────────────" "────────────" "──────────────────────"

  # Print each task row — for stopped tasks, include exit codes and stop reason
  echo "$task_details" | jq -r --arg dep_id "$deployment_id" '
    .tasks | sort_by(if .lastStatus == "STOPPED" then 1 else 0 end) | .[] |
    . as $task |
    ($task.taskArn | split("/") | last | .[0:12]) as $short_id |
    ($task.startedBy | if . == $dep_id then "current" else "previous" end) as $dep_label |
    ($task.containers | map(select(.name | startswith("ecs-service-connect") | not))) as $app_containers |
    (if $task.lastStatus == "STOPPED" then
      ($app_containers | map(
        "\(.name):exit(\(.exitCode // "?"))"
      ) | join(", ")) +
      if $task.stoppedReason then " — \($task.stoppedReason)" else "" end
    else
      ($app_containers | map("\(.name):\(.lastStatus | ascii_downcase)") | join(", "))
    end) as $container_info |
    "  \($short_id)   \($task.lastStatus | . + " " * (12 - length)) \($task.healthStatus | . + " " * (12 - length)) \($dep_label | . + " " * (12 - length)) \($container_info)"
  ' 2>/dev/null || echo "  (failed to parse task details)"
}

sleep "$INTERVAL"

while [ $SECONDS -lt $end_time ]; do
  service_json=$(aws ecs describe-services \
    --cluster "$ECS_CLUSTER_NAME" \
    --services "$ECS_SERVICE_NAME" \
    --output json) || {
      echo "Error: Failed to describe service $ECS_SERVICE_NAME in cluster $ECS_CLUSTER_NAME." >&2
      exit 1
  }

  deployments=$(echo "$service_json" | jq -c '.services[0].deployments')
  deployment_found=false

  while IFS= read -r deployment; do
    status=$(echo "$deployment" | jq -r '.status')
    if [ "$status" == "PRIMARY" ]; then
      rollout_state=$(echo "$deployment" | jq -r '.rolloutState')
      failure_reason=$(echo "$deployment" | jq -r '.rolloutStateReason')
      desired=$(echo "$deployment" | jq -r '.desiredCount')
      running=$(echo "$deployment" | jq -r '.runningCount')
      pending=$(echo "$deployment" | jq -r '.pendingCount')
      failed=$(echo "$deployment" | jq -r '.failedTasks')
      dep_id=$(echo "$deployment" | jq -r '.id')
      deployment_found=true

      if [ "$CONSOLE_LINK_PRINTED" = false ]; then
        DEPLOYMENT_ARN=$(aws ecs list-service-deployments \
          --cluster "$ECS_CLUSTER_NAME" \
          --service "$ECS_SERVICE_NAME" \
          --query 'serviceDeployments[0].serviceDeploymentArn' \
          --output text 2>/dev/null || true)

        if [ -n "$DEPLOYMENT_ARN" ] && [ "$DEPLOYMENT_ARN" != "None" ]; then
          SD_ID="${DEPLOYMENT_ARN##*/}"
          echo "Console: https://${CONSOLE_REGION}.console.aws.amazon.com/ecs/v2/clusters/${ECS_CLUSTER_NAME}/services/${ECS_SERVICE_NAME}/service-deployments/${SD_ID}?region=${CONSOLE_REGION}"
          echo ""
        fi
        CONSOLE_LINK_PRINTED=true
      fi

      echo "[$rollout_state] $ECS_SERVICE_NAME — desired: $desired, running: $running, pending: $pending, failed: $failed"
      display_task_status "$dep_id"
      echo ""

      if [ "$rollout_state" == "COMPLETED" ]; then
        echo "Deployment completed successfully."
        exit 0
      elif [ "$rollout_state" == "FAILED" ]; then
        echo "Failure reason: $failure_reason"
        echo ""
        echo "Recent events:"
        display_service_events
        exit 1
      fi
      break
    fi
  done < <(echo "$deployments" | jq -c '.[]')

  if [ "$deployment_found" = false ]; then
    echo "No PRIMARY deployment found for $ECS_SERVICE_NAME"
  fi

  echo "Waiting $INTERVAL seconds..."
  sleep "$INTERVAL"
done

echo "The deployment failed to complete in the allotted time."
echo ""
echo "Recent events for $ECS_SERVICE_NAME:"
display_service_events
exit 1
