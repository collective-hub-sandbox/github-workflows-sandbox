#!/bin/bash
# Deploys a single ECS service with a new task definition.
#
# Required environment variables:
#   ECS_CLUSTER_NAME       - ECS cluster name
#   ECS_SERVICE_PREFIX     - Service name prefix (e.g., "backend-staging")
#   SERVICE_KEY            - Service key from services.yml (e.g., "web", "celery_worker")
#   TASK_DEF_ARN           - Task definition ARN to deploy
set -eo pipefail

export AWS_MAX_ATTEMPTS=10
export AWS_RETRY_MODE="adaptive"

for var in ECS_CLUSTER_NAME ECS_SERVICE_PREFIX SERVICE_KEY TASK_DEF_ARN; do
  if [ -z "${!var}" ]; then
    echo "Error: $var is required but not set." >&2
    exit 1
  fi
done

# Convert underscores to hyphens for ECS service naming
SERVICE_KEY_HYPHEN=$(echo "$SERVICE_KEY" | tr '_' '-')
SERVICE_NAME="${ECS_SERVICE_PREFIX}-${SERVICE_KEY_HYPHEN}"

echo "Deploying $SERVICE_NAME with task definition $TASK_DEF_ARN"

aws ecs update-service \
  --cluster "$ECS_CLUSTER_NAME" \
  --service "$SERVICE_NAME" \
  --task-definition "$TASK_DEF_ARN" \
  --force-new-deployment > /dev/null

echo "Successfully triggered deployment for $SERVICE_NAME"
