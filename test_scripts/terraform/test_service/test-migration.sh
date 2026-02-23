#!/bin/bash
# Test script for the migration/await-task flow.
# Registers a migration task definition, fires it as a one-off ECS task, and waits for completion.
#
# Usage:
#   ./test-migration.sh              # Register and run migration task
#   ./test-migration.sh --dry-run    # Render and validate migration task definition only
set -eo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../../.." && pwd)
DEPLOY_SCRIPTS="$REPO_ROOT/.github/scripts/ecs-deploy"

# Parse flags
DRY_RUN=false
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    *)         echo "Unknown flag: $arg"; exit 1 ;;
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
AWS_ACCOUNT_ID=$(echo "$TF_OUTPUT" | jq -r '.aws_account_id.value')
AWS_REGION=$(echo "$TF_OUTPUT" | jq -r '.aws_region.value')
SUBNET_IDS=$(echo "$TF_OUTPUT" | jq -r '.subnet_ids.value')
SECURITY_GROUP_ID=$(echo "$TF_OUTPUT" | jq -r '.app_security_group_id.value')
DOMAIN_NAME=$(echo "$TF_OUTPUT" | jq -r '.domain_name.value')

# Find the most recently pushed image in ECR
REPO_NAME="${ECR_REPOSITORY_URL##*/}"
LATEST_TAG=$(aws ecr describe-images \
  --repository-name "$REPO_NAME" \
  --query 'sort_by(imageDetails, &imagePushedAt)[-1].imageTags[0]' \
  --output text 2>/dev/null)
if [ -z "$LATEST_TAG" ] || [ "$LATEST_TAG" = "None" ]; then
  echo "Error: No images found in ECR. Run test-deploy.sh first to push an image." >&2
  exit 1
fi

IMAGE="${ECR_REPOSITORY_URL}:${LATEST_TAG}"

echo "  ECS Cluster:        $ECS_CLUSTER_NAME"
echo "  ECS Service Prefix: $ECS_SERVICE_PREFIX"
echo "  AWS Region:         $AWS_REGION"
echo "  Image:              $IMAGE"
echo "  Dry Run:            $DRY_RUN"
echo ""

#
# 2. Register task definitions (services + migration)
#
echo "============================================"
echo "Registering task definitions..."
echo "============================================"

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

GITHUB_OUTPUT=$(mktemp)
export GITHUB_OUTPUT

"$DEPLOY_SCRIPTS/register-task-definitions.sh"

MIGRATION_TASK_DEFINITION=$(grep '^migration_task_definition=' "$GITHUB_OUTPUT" | cut -d= -f2- || true)
MIGRATION_CONFIG=$(grep '^migration_config=' "$GITHUB_OUTPUT" | cut -d= -f2- || true)
rm -f "$GITHUB_OUTPUT"
unset GITHUB_OUTPUT

echo ""
echo "  Migration task definition: $MIGRATION_TASK_DEFINITION"
echo "  Migration config:          $MIGRATION_CONFIG"
echo ""

if [ -z "$MIGRATION_TASK_DEFINITION" ]; then
  echo "Error: No migration defined in services.yml" >&2
  exit 1
fi

if [ "$DRY_RUN" = true ]; then
  echo "============================================"
  echo "[DRY RUN] Complete - migration task definition validated"
  echo "============================================"
  exit 0
fi

#
# 3. Run migration
#
echo "============================================"
echo "Running migration..."
echo "============================================"

MIGRATION_LAUNCH_TYPE=$(echo "$MIGRATION_CONFIG" | jq -r '.launch_type // "FARGATE"')

export ECS_CLUSTER_NAME
export MIGRATION_TASK_DEFINITION
export SUBNET_IDS
export SECURITY_GROUP_ID
export LAUNCH_TYPE="$MIGRATION_LAUNCH_TYPE"
export MAX_WAIT_TIME=300
export INTERVAL=10

"$DEPLOY_SCRIPTS/run-migration.sh"

echo ""
echo "============================================"
echo "Migration test complete!"
echo "============================================"
