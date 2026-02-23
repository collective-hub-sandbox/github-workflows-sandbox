#!/bin/bash
# End-to-end test script for the reusable ECS deploy workflow.
# Simulates the full deployment pipeline locally: build, push, register, migrate, deploy, monitor.
#
# Usage:
#   ./test-deploy.sh              # Full deploy (build, push, register, migrate, deploy, monitor)
#   ./test-deploy.sh --dry-run    # Render and validate task definitions without deploying
#   ./test-deploy.sh --skip-build # Skip Docker build/push (use existing image)
set -eo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../../.." && pwd)
DEPLOY_SCRIPTS="$REPO_ROOT/.github/scripts/ecs-deploy"
BUILD_SCRIPTS="$REPO_ROOT/.github/scripts/ecr-build"

# Parse flags
DRY_RUN=false
SKIP_BUILD=false
for arg in "$@"; do
  case "$arg" in
    --dry-run)    DRY_RUN=true ;;
    --skip-build) SKIP_BUILD=true ;;
    *)            echo "Unknown flag: $arg"; exit 1 ;;
  esac
done

#
# 1. Load terraform outputs
#
echo "============================================"
echo "Loading Terraform outputs..."
echo "============================================"

TF_OUTPUT=$(cd "$SCRIPT_DIR" && terraform output -json)

ECR_REPOSITORY_URL=$(echo "$TF_OUTPUT" | jq -r '.ecr_repository_url.value')
ECS_CLUSTER_NAME=$(echo "$TF_OUTPUT" | jq -r '.cluster_name.value')
ECS_SERVICE_PREFIX=$(echo "$TF_OUTPUT" | jq -r '.ecs_service_prefix.value')
DEPLOY_ROLE_ARN=$(echo "$TF_OUTPUT" | jq -r '.deploy_role_arn.value')
AWS_ACCOUNT_ID=$(echo "$TF_OUTPUT" | jq -r '.aws_account_id.value')
AWS_REGION=$(echo "$TF_OUTPUT" | jq -r '.aws_region.value')
SUBNET_IDS=$(echo "$TF_OUTPUT" | jq -r '.subnet_ids.value')
SECURITY_GROUP_ID=$(echo "$TF_OUTPUT" | jq -r '.app_security_group_id.value')
DOMAIN_NAME=$(echo "$TF_OUTPUT" | jq -r '.domain_name.value')

IMAGE_TAG="test-$(date +%Y%m%d-%H%M%S)"
IMAGE="${ECR_REPOSITORY_URL}:${IMAGE_TAG}"

echo "  ECR Repository:     $ECR_REPOSITORY_URL"
echo "  ECS Cluster:        $ECS_CLUSTER_NAME"
echo "  ECS Service Prefix: $ECS_SERVICE_PREFIX"
echo "  Deploy Role ARN:    $DEPLOY_ROLE_ARN"
echo "  AWS Account ID:     $AWS_ACCOUNT_ID"
echo "  AWS Region:         $AWS_REGION"
echo "  Image:              $IMAGE"
echo "  Dry Run:            $DRY_RUN"
echo ""

#
# 2. Build and push Docker image
#
if [ "$SKIP_BUILD" = true ]; then
  echo "============================================"
  echo "Skipping Docker build/push (--skip-build)"
  echo "============================================"
  # Find the most recently pushed tag in ECR
  REPO_NAME="${ECR_REPOSITORY_URL##*/}"
  LATEST_TAG=$(aws ecr describe-images \
    --repository-name "$REPO_NAME" \
    --query 'sort_by(imageDetails, &imagePushedAt)[-1].imageTags[0]' \
    --output text 2>/dev/null)
  if [ -z "$LATEST_TAG" ] || [ "$LATEST_TAG" = "None" ]; then
    echo "  Error: No images found in ECR. Run without --skip-build first." >&2
    exit 1
  fi
  IMAGE="${ECR_REPOSITORY_URL}:${LATEST_TAG}"
  echo "  Using image: $IMAGE"
  echo ""
elif [ "$DRY_RUN" = true ]; then
  echo "============================================"
  echo "[DRY RUN] Skipping Docker build/push"
  echo "============================================"
  IMAGE="${ECR_REPOSITORY_URL}:dry-run"
  echo ""
else
  echo "============================================"
  echo "Building and pushing Docker image..."
  echo "============================================"

  export REPOSITORY_URL="$ECR_REPOSITORY_URL"
  export DOCKER_TAG="$IMAGE_TAG"
  export DOCKERFILE="$SCRIPT_DIR/src/Dockerfile"
  export BUILD_CONTEXT="$SCRIPT_DIR/src"
  export AWS_REGION
  export SKIP_CACHE="true"

  "$BUILD_SCRIPTS/build-and-push.sh"

  IMAGE="${ECR_REPOSITORY_URL}:${IMAGE_TAG}"
  echo ""
fi

#
# 3. Register task definitions
#
echo "============================================"
echo "Registering task definitions..."
echo "============================================"

# These would normally come from GitHub environment variables
export IMAGE
export TASK_DEF_TEMPLATE="$SCRIPT_DIR/deploy/task-definition.json.j2"
export SERVICES_FILE="$SCRIPT_DIR/deploy/services.yml"
export ECS_SERVICE_PREFIX
export ENVIRONMENT_NAME="sandbox"
export DOMAIN_NAME
export FRONTEND_DOMAIN_NAME="$DOMAIN_NAME"
export SECRETS_BASE="/deploy-wf-test/sandbox"
export AWS_ACCOUNT_ID
export DATADOG_API_KEY_ARN="arn:aws:ssm:${AWS_REGION}:${AWS_ACCOUNT_ID}:parameter/shared/datadog/api-key"
export DRY_RUN

# Capture task definition ARNs from script output
GITHUB_OUTPUT=$(mktemp)
export GITHUB_OUTPUT

"$DEPLOY_SCRIPTS/register-task-definitions.sh"

NEW_TASK_DEFINITIONS=$(grep '^new_task_definitions=' "$GITHUB_OUTPUT" | cut -d= -f2-)
SERVICE_MATRIX=$(grep '^service_matrix=' "$GITHUB_OUTPUT" | cut -d= -f2-)
MIGRATION_TASK_DEFINITION=$(grep '^migration_task_definition=' "$GITHUB_OUTPUT" | cut -d= -f2- || true)
MIGRATION_CONFIG=$(grep '^migration_config=' "$GITHUB_OUTPUT" | cut -d= -f2- || true)
rm -f "$GITHUB_OUTPUT"
unset GITHUB_OUTPUT

echo ""
echo "  Task definitions:         $NEW_TASK_DEFINITIONS"
echo "  Service matrix:           $SERVICE_MATRIX"
echo "  Migration task definition: $MIGRATION_TASK_DEFINITION"
echo "  Migration config:         $MIGRATION_CONFIG"
echo ""

if [ "$DRY_RUN" = true ]; then
  echo "============================================"
  echo "[DRY RUN] Complete - task definitions validated"
  echo "============================================"
  exit 0
fi

#
# 4. Run migration (if defined in services.yml)
#
if [ -n "$MIGRATION_TASK_DEFINITION" ]; then
  echo "============================================"
  echo "Running migration..."
  echo "============================================"

  MIGRATION_LAUNCH_TYPE=$(echo "$MIGRATION_CONFIG" | jq -r '.launch_type // "FARGATE"')

  export ECS_CLUSTER_NAME
  export MIGRATION_TASK_DEFINITION
  export SUBNET_IDS
  export SECURITY_GROUP_ID
  export LAUNCH_TYPE="$MIGRATION_LAUNCH_TYPE"
  export MAX_WAIT_TIME=600
  export INTERVAL=15

  "$DEPLOY_SCRIPTS/run-migration.sh"

  echo ""
else
  echo "============================================"
  echo "No migration defined, skipping..."
  echo "============================================"
  echo ""
fi

#
# 5. Deploy each service
#
echo "============================================"
echo "Deploying services..."
echo "============================================"

for SERVICE_KEY in $(echo "$SERVICE_MATRIX" | jq -r '.include[].service_key'); do
  TASK_DEF_ARN=$(echo "$NEW_TASK_DEFINITIONS" | jq -r --arg key "$SERVICE_KEY" '.[$key]')

  echo "  Deploying $SERVICE_KEY with $TASK_DEF_ARN"

  export ECS_CLUSTER_NAME
  export ECS_SERVICE_PREFIX
  export SERVICE_KEY
  export TASK_DEF_ARN

  "$DEPLOY_SCRIPTS/deploy-service.sh"
  echo ""
done

#
# 6. Monitor service deployments
#
echo "============================================"
echo "Monitoring deployments..."
echo "============================================"

MONITOR_FAILED=false

for SERVICE_KEY in $(echo "$SERVICE_MATRIX" | jq -r '.include[].service_key'); do
  echo "  Monitoring $SERVICE_KEY..."

  export ECS_CLUSTER_NAME
  export ECS_SERVICE_PREFIX
  export SERVICE_KEY
  export MAX_WAIT_TIME=600
  export INTERVAL=15

  if ! "$DEPLOY_SCRIPTS/monitor-deployment.sh"; then
    echo "  WARNING: Deployment monitoring failed for $SERVICE_KEY"
    MONITOR_FAILED=true
  fi
  echo ""
done

#
# 7. Summary
#
echo "============================================"
echo "Deployment Summary"
echo "============================================"
echo "  Cluster:        $ECS_CLUSTER_NAME"
echo "  Service Prefix: $ECS_SERVICE_PREFIX"
echo "  Image:          $IMAGE"
echo "  Services:       $(echo "$SERVICE_MATRIX" | jq -r '[.include[].service_key] | join(", ")')"
echo ""

if [ "$MONITOR_FAILED" = true ]; then
  echo "  Status: COMPLETED WITH WARNINGS (some monitors reported issues)"
  exit 1
else
  echo "  Status: SUCCESS"
fi
