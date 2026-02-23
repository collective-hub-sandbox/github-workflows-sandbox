#!/bin/bash
# Registers ECS task definitions for all services defined in services.yml.
# Renders each service's task definition from a Jinja2 template and registers it with ECS.
#
# services.yml format:
#   services:
#     web:
#       command: ["gunicorn", "..."]
#       cpu: 1024
#       memory: 2048
#       port: 8000
#     worker:
#       command: ["celery", "..."]
#       cpu: 512
#       memory: 1024
#   migration:
#     command: ["python", "manage.py", "migrate"]
#     cpu: 256
#     memory: 512
#     launch_type: FARGATE  # or a capacity provider name
#
# Required environment variables:
#   IMAGE                  - Docker image URI to deploy
#   TASK_DEF_TEMPLATE      - Path to Jinja2 task definition template
#   SERVICES_FILE          - Path to services.yml manifest
#   ECS_SERVICE_PREFIX     - Service name prefix (e.g., "backend-staging")
#   ENVIRONMENT_NAME       - Environment name (e.g., "staging")
#   DOMAIN_NAME            - App domain name
#   FRONTEND_DOMAIN_NAME   - Frontend domain name
#   SECRETS_BASE           - SSM parameter path base
#   AWS_ACCOUNT_ID         - AWS account ID
#   DATADOG_API_KEY_ARN    - SSM ARN for Datadog API key
#
# Optional environment variables:
#   TASK_DEF_OVERRIDES     - JSON object for per-env overrides
#   DRY_RUN                - Set to "true" to render and validate without registering to AWS
#
# Outputs (via GITHUB_OUTPUT):
#   new_task_definitions     - JSON map of service key -> task definition ARN
#   service_matrix           - JSON matrix object for GitHub Actions strategy: {"include":[{"service_key":"web"},...]}
#   migration_task_definition - Task definition ARN for migration (empty if no migration defined)
#   migration_config          - JSON object with migration config (launch_type, command, etc.)
set -eo pipefail

DRY_RUN="${DRY_RUN:-false}"

if [ "$DRY_RUN" != "true" ]; then
  export AWS_MAX_ATTEMPTS=10
  export AWS_RETRY_MODE="adaptive"
fi

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)

# Validate required inputs
for var in IMAGE TASK_DEF_TEMPLATE SERVICES_FILE ECS_SERVICE_PREFIX ENVIRONMENT_NAME DOMAIN_NAME FRONTEND_DOMAIN_NAME SECRETS_BASE AWS_ACCOUNT_ID DATADOG_API_KEY_ARN; do
  if [ -z "${!var}" ]; then
    echo "Error: $var is required but not set." >&2
    exit 1
  fi
done

# Install jinja2 and pyyaml if not available
if ! python3 -c "import jinja2, yaml" 2>/dev/null; then
  if python3 -m pip install --quiet jinja2 pyyaml 2>/dev/null; then
    true
  else
    # Fallback for externally-managed Python (e.g., macOS Homebrew) — use a venv
    VENV_DIR="${TMPDIR:-/tmp}/ecs-deploy-venv"
    if [ ! -d "$VENV_DIR" ]; then
      python3 -m venv "$VENV_DIR"
    fi
    # shellcheck disable=SC1091
    source "$VENV_DIR/bin/activate"
    python3 -m pip install --quiet jinja2 pyyaml
  fi
fi

# Parse services.yml into JSON
MANIFEST_JSON=$(python3 -c "
import yaml, json, sys
with open('$SERVICES_FILE') as f:
    data = yaml.safe_load(f)
print(json.dumps(data))
")

SERVICES_JSON=$(echo "$MANIFEST_JSON" | jq -c '.services')
MIGRATION_JSON=$(echo "$MANIFEST_JSON" | jq -c '.migration // empty')

if [ "$SERVICES_JSON" = "null" ] || [ -z "$SERVICES_JSON" ]; then
  echo "Error: services.yml must have a top-level 'services' key." >&2
  exit 1
fi

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

# Helper function to render and register a single task definition
register_task_def() {
  local service_key="$1"
  local service_name="$2"
  local config_json="$3"
  local role_service_name="${4:-}"  # Optional: inherit IAM roles from another service

  local command cpu memory port service_env log_driver launch_type dd_apm_enabled

  command=$(echo "$config_json" | jq -c '.command')
  cpu=$(echo "$config_json" | jq -r '.cpu')
  memory=$(echo "$config_json" | jq -r '.memory')
  port=$(echo "$config_json" | jq -r '.port // empty')
  service_env=$(echo "$config_json" | jq -c '.environment // empty')
  log_driver=$(echo "$config_json" | jq -r '.log_driver // "firelens"')
  launch_type=$(echo "$config_json" | jq -r '.launch_type // "primary"')
  dd_apm_enabled=$(echo "$config_json" | jq -r '.dd_apm_enabled // "true"')

  echo "Rendering task definition for $service_name..."

  local output_file="$WORK_DIR/task-def-${service_key}.json"

  SERVICE_KEY="$service_key" \
  SERVICE_NAME="$service_name" \
  ROLE_SERVICE_NAME="$role_service_name" \
  COMMAND="$command" \
  CPU="$cpu" \
  MEMORY="$memory" \
  PORT="$port" \
  SERVICE_ENV="$service_env" \
  LOG_DRIVER="$log_driver" \
  LAUNCH_TYPE="$launch_type" \
  DD_APM_ENABLED="$dd_apm_enabled" \
  python3 "$SCRIPT_DIR/render-task-definition.py" \
    --template "$TASK_DEF_TEMPLATE" \
    --output "$output_file"

  local new_arn
  if [ "$DRY_RUN" = "true" ]; then
    echo "[DRY RUN] Rendered task definition for $service_name:"
    jq . "$output_file"
    echo ""
    new_arn="arn:aws:ecs:us-east-1:000000000000:task-definition/${service_name}:dry-run"
  else
    echo "Registering task definition for $service_name..."

    local register_result
    if ! register_result=$(aws ecs register-task-definition --cli-input-json "file://$output_file"); then
      echo "Error: Failed to register task definition for $service_name" >&2
      exit 1
    fi

    new_arn=$(echo "$register_result" | jq -r '.taskDefinition.taskDefinitionArn')
  fi

  echo "Registered: $service_name -> $new_arn"
  # Return the ARN via stdout convention (caller captures last line)
  echo "ARN=$new_arn"
}

TASK_DEF_MAP="{}"

# Register service task definitions
for SERVICE_KEY in $(echo "$SERVICES_JSON" | jq -r 'keys[]'); do
  SERVICE_CONFIG=$(echo "$SERVICES_JSON" | jq -c --arg key "$SERVICE_KEY" '.[$key]')

  # Convert underscores to hyphens for ECS service naming
  SERVICE_KEY_HYPHEN=$(echo "$SERVICE_KEY" | tr '_' '-')
  SERVICE_NAME="${ECS_SERVICE_PREFIX}-${SERVICE_KEY_HYPHEN}"

  RESULT=$(register_task_def "$SERVICE_KEY" "$SERVICE_NAME" "$SERVICE_CONFIG")
  echo "$RESULT" | grep -v '^ARN='
  NEW_ARN=$(echo "$RESULT" | grep '^ARN=' | cut -d= -f2-)

  TASK_DEF_MAP=$(echo "$TASK_DEF_MAP" | jq --arg key "$SERVICE_KEY" --arg arn "$NEW_ARN" '. + {($key): $arn}')
done

# Register migration task definition (if defined)
MIGRATION_TASK_DEF_ARN=""
MIGRATION_CONFIG="{}"

if [ -n "$MIGRATION_JSON" ]; then
  echo ""
  MIGRATION_SERVICE_NAME="${ECS_SERVICE_PREFIX}-migration"

  # Use the first service's name for IAM role derivation so the migration
  # task inherits existing execution/task roles rather than requiring its own.
  FIRST_SERVICE_KEY=$(echo "$SERVICES_JSON" | jq -r 'keys[0]')
  FIRST_SERVICE_HYPHEN=$(echo "$FIRST_SERVICE_KEY" | tr '_' '-')
  ROLE_SOURCE_NAME="${ECS_SERVICE_PREFIX}-${FIRST_SERVICE_HYPHEN}"

  RESULT=$(register_task_def "migration" "$MIGRATION_SERVICE_NAME" "$MIGRATION_JSON" "$ROLE_SOURCE_NAME")
  echo "$RESULT" | grep -v '^ARN='
  MIGRATION_TASK_DEF_ARN=$(echo "$RESULT" | grep '^ARN=' | cut -d= -f2-)

  # Build migration config for downstream consumers
  MIGRATION_CONFIG=$(echo "$MIGRATION_JSON" | jq -c '{
    launch_type: (.launch_type // "primary"),
    command: .command
  }')
fi

echo ""
if [ "$DRY_RUN" = "true" ]; then
  echo "All task definitions rendered and validated successfully (dry run)."
else
  echo "All task definitions registered successfully."
fi
echo "$TASK_DEF_MAP" | jq .

if [ -n "$MIGRATION_TASK_DEF_ARN" ]; then
  echo "Migration task definition: $MIGRATION_TASK_DEF_ARN"
  echo "Migration config: $MIGRATION_CONFIG"
fi

# Build matrix for GitHub Actions strategy
SERVICE_MATRIX=$(echo "$SERVICES_JSON" | jq -c '{include: [keys[] | {service_key: .}]}')
echo "Service matrix: $SERVICE_MATRIX"

# Set GitHub Actions outputs
if [ -n "$GITHUB_OUTPUT" ]; then
  echo "new_task_definitions=$(echo "$TASK_DEF_MAP" | jq -c .)" >> "$GITHUB_OUTPUT"
  echo "service_matrix=$SERVICE_MATRIX" >> "$GITHUB_OUTPUT"
  echo "migration_task_definition=$MIGRATION_TASK_DEF_ARN" >> "$GITHUB_OUTPUT"
  echo "migration_config=$MIGRATION_CONFIG" >> "$GITHUB_OUTPUT"
fi
