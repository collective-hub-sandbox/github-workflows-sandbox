#!/bin/bash
# End-to-end test script for the reusable ECS deploy workflow.
# Simulates the full deployment pipeline locally: build, push, register, migrate, deploy, monitor.
#
# Usage:
#   ./test_scripts/test-deploy.sh <terraform-dir> <task-def-jsonnet>
#   ./test_scripts/test-deploy.sh <terraform-dir> <task-def-jsonnet> --dry-run
#   ./test_scripts/test-deploy.sh <terraform-dir> <task-def-jsonnet> --skip-build
#
# Examples:
#   # Dry run against the test_service workspace
#   ./test_scripts/test-deploy.sh test_scripts/terraform/test_service test_scripts/fixtures/task-definition.jsonnet --dry-run
#
#   # Dry run against infrastructure-automation sandbox
#   ./test_scripts/test-deploy.sh ~/projects/worktrees/infrastructure-automation/INFRA-1217/terraform/sandbox \
#     ~/projects/worktrees/infrastructure-automation/INFRA-1217/deploy/task-definition.jsonnet --dry-run
#
# Terraform outputs required from the workspace:
#   ecr_repository_url    - ECR repository URL for pushing images
#   cluster_name          - ECS cluster name
#   ecs_service_prefix    - ECS service name prefix (app_name-environment_name)
#   deploy_role_arn       - IAM role ARN for GitHub Actions ECS deployment
#   aws_account_id        - AWS account ID
#   aws_region            - AWS region
#   subnet_ids            - Comma-separated private subnet IDs
#   app_security_group_id - Security group ID for ECS tasks
#   domain_name           - App domain name
#   environment_name      - Environment name (e.g., "sandbox", "infra")
#   secrets_base          - SSM parameter path prefix (e.g., "/myapp/sandbox")
#
# Optional environment variables:
#   DATADOG_API_KEY_ARN   - SSM ARN for Datadog API key (for firelens log driver)
#   TASK_DEF_OVERRIDES    - JSON object for per-env overrides (default: "{}")
#   DOCKERFILE            - Path to Dockerfile (required unless --skip-build or --dry-run)
#   BUILD_CONTEXT         - Docker build context directory (required unless --skip-build or --dry-run)
set -eo pipefail

REPO_ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)
REGISTER_SCRIPTS="$REPO_ROOT/.github/actions/ecs-register-tasks"
MIGRATION_SCRIPTS="$REPO_ROOT/.github/actions/ecs-run-migration"
DEPLOY_SCRIPTS="$REPO_ROOT/.github/actions/ecs-deploy-service"
MONITOR_SCRIPTS="$REPO_ROOT/.github/actions/ecs-monitor-deployment"
BUILD_SCRIPTS="$REPO_ROOT/.github/actions/ecr-build"

# Parse positional args and flags
TERRAFORM_DIR=""
TASK_DEF_JSONNET=""
DRY_RUN=false
SKIP_BUILD=false

for arg in "$@"; do
  case "$arg" in
  --dry-run) DRY_RUN=true ;;
  --skip-build) SKIP_BUILD=true ;;
  *)
    if [ -z "$TERRAFORM_DIR" ]; then
      TERRAFORM_DIR="$arg"
    elif [ -z "$TASK_DEF_JSONNET" ]; then
      TASK_DEF_JSONNET="$arg"
    else
      echo "Unknown argument: $arg" >&2
      echo "Usage: $0 <terraform-dir> <task-def-jsonnet> [--dry-run] [--skip-build]" >&2
      exit 1
    fi
    ;;
  esac
done

if [ -z "$TERRAFORM_DIR" ] || [ -z "$TASK_DEF_JSONNET" ]; then
  echo "Usage: $0 <terraform-dir> <task-def-jsonnet> [--dry-run] [--skip-build]" >&2
  exit 1
fi

# Resolve to absolute paths
TERRAFORM_DIR=$(cd "$TERRAFORM_DIR" && pwd)
TASK_DEF_JSONNET=$(cd "$(dirname "$TASK_DEF_JSONNET")" && pwd)/$(basename "$TASK_DEF_JSONNET")

#
# 1. Load terraform outputs
#
echo "============================================"
echo "Loading Terraform outputs from $TERRAFORM_DIR..."
echo "============================================"

TF_OUTPUT=$(cd "$TERRAFORM_DIR" && terraform output -json)

ECR_REPOSITORY_URL=$(echo "$TF_OUTPUT" | jq -r '.ecr_repository_url.value')
ECS_CLUSTER_NAME=$(echo "$TF_OUTPUT" | jq -r '.cluster_name.value')
ECS_SERVICE_PREFIX=$(echo "$TF_OUTPUT" | jq -r '.ecs_service_prefix.value')
DEPLOY_ROLE_ARN=$(echo "$TF_OUTPUT" | jq -r '.deploy_role_arn.value')
AWS_ACCOUNT_ID=$(echo "$TF_OUTPUT" | jq -r '.aws_account_id.value')
AWS_REGION=$(echo "$TF_OUTPUT" | jq -r '.aws_region.value')
SUBNET_IDS=$(echo "$TF_OUTPUT" | jq -r '.subnet_ids.value')
SECURITY_GROUP_ID=$(echo "$TF_OUTPUT" | jq -r '.app_security_group_id.value')
MIGRATION_SECURITY_GROUP_ID=$(echo "$TF_OUTPUT" | jq -r '.migration_security_group_id.value // empty')
DOMAIN_NAME=$(echo "$TF_OUTPUT" | jq -r '.domain_name.value')
ENVIRONMENT_NAME=$(echo "$TF_OUTPUT" | jq -r '.environment_name.value')
SECRETS_BASE=$(echo "$TF_OUTPUT" | jq -r '.secrets_base.value')

IMAGE_TAG="test-$(date +%Y%m%d-%H%M%S)"
IMAGE="${ECR_REPOSITORY_URL}:${IMAGE_TAG}"

echo "  Terraform Dir:      $TERRAFORM_DIR"
echo "  Task Def Jsonnet:   $TASK_DEF_JSONNET"
echo "  ECR Repository:     $ECR_REPOSITORY_URL"
echo "  ECS Cluster:        $ECS_CLUSTER_NAME"
echo "  ECS Service Prefix: $ECS_SERVICE_PREFIX"
echo "  Deploy Role ARN:    $DEPLOY_ROLE_ARN"
echo "  AWS Account ID:     $AWS_ACCOUNT_ID"
echo "  AWS Region:         $AWS_REGION"
echo "  Environment:        $ENVIRONMENT_NAME"
echo "  Secrets Base:       $SECRETS_BASE"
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
  if [ -z "${DOCKERFILE:-}" ] || [ -z "${BUILD_CONTEXT:-}" ]; then
    echo "Error: DOCKERFILE and BUILD_CONTEXT env vars are required for builds." >&2
    echo "Set them or use --dry-run / --skip-build." >&2
    exit 1
  fi

  echo "============================================"
  echo "Building and pushing Docker image..."
  echo "============================================"

  export REPOSITORY_URL="$ECR_REPOSITORY_URL"
  export DOCKER_TAG="$IMAGE_TAG"
  export DOCKERFILE
  export BUILD_CONTEXT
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

export IMAGE
export TASK_DEF_TEMPLATE="$TASK_DEF_JSONNET"
export ECS_SERVICE_PREFIX
export ENVIRONMENT_NAME
export DOMAIN_NAME
export SECRETS_BASE
export AWS_ACCOUNT_ID
export DATADOG_API_KEY_ARN="${DATADOG_API_KEY_ARN:-arn:aws:ssm:${AWS_REGION}:${AWS_ACCOUNT_ID}:parameter/shared/datadog/api-key}"
export TASK_DEF_OVERRIDES="${TASK_DEF_OVERRIDES:-"{}"}"
export JSONNET_LIB_PATH="${JSONNET_LIB_PATH:-$REPO_ROOT/lib}"
export DRY_RUN

# Capture task definition ARNs from script output
GITHUB_OUTPUT=$(mktemp)
export GITHUB_OUTPUT

"$REGISTER_SCRIPTS/register-task-definitions.sh"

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
# 4. Run migration (if defined)
#
if [ -n "$MIGRATION_TASK_DEFINITION" ]; then
  echo "============================================"
  echo "Running migration..."
  echo "============================================"

  MIGRATION_LAUNCH_TYPE=$(echo "$MIGRATION_CONFIG" | jq -r '.launch_type // "FARGATE"')

  export ECS_CLUSTER_NAME
  export MIGRATION_TASK_DEFINITION
  export SUBNET_IDS
  export SECURITY_GROUP_ID="${MIGRATION_SECURITY_GROUP_ID:-$SECURITY_GROUP_ID}"
  export LAUNCH_TYPE="$MIGRATION_LAUNCH_TYPE"
  export MAX_WAIT_TIME=600
  export INTERVAL=15

  "$MIGRATION_SCRIPTS/run-migration.sh"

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

  if ! "$MONITOR_SCRIPTS/monitor-deployment.sh"; then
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
