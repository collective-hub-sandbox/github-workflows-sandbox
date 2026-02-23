#!/bin/bash
# Test harness for ECS deploy scripts.
# Runs register-task-definitions.sh in dry-run mode against local test fixtures.
#
# Usage:
#   ./test_scripts/test_render_task_definition.sh                    # Test with default fixtures
#   ./test_scripts/test_render_task_definition.sh path/to/template path/to/services.yml  # Test with custom files
#
# Override variables:
#   TASK_DEF_OVERRIDES='{"LOG_LEVEL":"DEBUG"}' ./test_scripts/test_render_task_definition.sh
set -eo pipefail

REPO_ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)
FIXTURES_DIR="$REPO_ROOT/test_scripts/fixtures"

# Allow overriding template and services file via positional args
TASK_DEF_TEMPLATE="${1:-$FIXTURES_DIR/task-definition.json.j2}"
SERVICES_FILE="${2:-$FIXTURES_DIR/services.yml}"

# Ensure jinja2 + pyyaml are available via a local venv
VENV_DIR="$REPO_ROOT/test_scripts/.venv"
if ! python3 -c "import jinja2, yaml" 2>/dev/null; then
  if [ ! -d "$VENV_DIR" ]; then
    echo "Creating venv and installing dependencies..."
    python3 -m venv "$VENV_DIR"
  fi
  source "$VENV_DIR/bin/activate"
  python3 -m pip install --quiet jinja2 pyyaml
elif [ -d "$VENV_DIR" ]; then
  source "$VENV_DIR/bin/activate"
fi

# Set required env vars with test values (can be overridden by caller)
export DRY_RUN="true"
export IMAGE="${IMAGE:-123456789012.dkr.ecr.us-east-1.amazonaws.com/test-app:latest}"
export TASK_DEF_TEMPLATE
export SERVICES_FILE
export ECS_SERVICE_PREFIX="${ECS_SERVICE_PREFIX:-test-app-sandbox}"
export ENVIRONMENT_NAME="${ENVIRONMENT_NAME:-sandbox}"
export DOMAIN_NAME="${DOMAIN_NAME:-api.test.example.com}"
export FRONTEND_DOMAIN_NAME="${FRONTEND_DOMAIN_NAME:-app.test.example.com}"
export SECRETS_BASE="${SECRETS_BASE:-/test-app/sandbox}"
export AWS_ACCOUNT_ID="${AWS_ACCOUNT_ID:-123456789012}"
export DATADOG_API_KEY_ARN="${DATADOG_API_KEY_ARN:-arn:aws:ssm:us-east-1:123456789012:parameter/datadog/sandbox/test-app/api_key}"
if [ -z "${TASK_DEF_OVERRIDES+x}" ]; then
  export TASK_DEF_OVERRIDES="{}"
fi

echo "=== ECS Deploy Scripts - Dry Run Test ==="
echo ""
echo "Template:     $TASK_DEF_TEMPLATE"
echo "Services:     $SERVICES_FILE"
echo "Prefix:       $ECS_SERVICE_PREFIX"
echo "Environment:  $ENVIRONMENT_NAME"
echo "Overrides:    $TASK_DEF_OVERRIDES"
echo ""

exec "$REPO_ROOT/.github/scripts/ecs-deploy/register-task-definitions.sh"
