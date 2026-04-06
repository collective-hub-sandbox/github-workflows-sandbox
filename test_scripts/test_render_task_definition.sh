#!/bin/bash
# Test harness for ECS deploy scripts.
# Runs register-task-definitions.sh in dry-run mode against local test fixtures.
#
# Usage:
#   ./test_scripts/test_render_task_definition.sh                        # Test with default fixture
#   ./test_scripts/test_render_task_definition.sh path/to/template.jsonnet  # Test with custom file
#
# Override variables:
#   TASK_DEF_OVERRIDES='{"LOG_LEVEL":"DEBUG"}' ./test_scripts/test_render_task_definition.sh
set -eo pipefail

REPO_ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)
FIXTURES_DIR="$REPO_ROOT/test_scripts/fixtures"

# Allow overriding template via positional arg
TASK_DEF_TEMPLATE="${1:-$FIXTURES_DIR/task-definition.jsonnet}"

# Set required env vars with test values (can be overridden by caller)
export DRY_RUN="true"
export IMAGE="${IMAGE:-123456789012.dkr.ecr.us-east-1.amazonaws.com/test-app:latest}"
export TASK_DEF_TEMPLATE
export ECS_SERVICE_PREFIX="${ECS_SERVICE_PREFIX:-test-app-sandbox}"
export ENVIRONMENT_NAME="${ENVIRONMENT_NAME:-sandbox}"
export DOMAIN_NAME="${DOMAIN_NAME:-api.test.example.com}"
export SECRETS_BASE="${SECRETS_BASE:-/test-app/sandbox}"
export AWS_ACCOUNT_ID="${AWS_ACCOUNT_ID:-123456789012}"
export DATADOG_API_KEY_ARN="${DATADOG_API_KEY_ARN:-arn:aws:ssm:us-east-1:123456789012:parameter/datadog/sandbox/test-app/api_key}"
export JSONNET_LIB_PATH="$REPO_ROOT/lib"
if [ -z "${TASK_DEF_OVERRIDES+x}" ]; then
  export TASK_DEF_OVERRIDES="{}"
fi

echo "=== ECS Deploy Scripts - Dry Run Test ==="
echo ""
echo "Template:     $TASK_DEF_TEMPLATE"
echo "Prefix:       $ECS_SERVICE_PREFIX"
echo "Environment:  $ENVIRONMENT_NAME"
echo "Overrides:    $TASK_DEF_OVERRIDES"
echo ""

exec "$REPO_ROOT/.github/actions/ecs-register-tasks/register-task-definitions.sh"
