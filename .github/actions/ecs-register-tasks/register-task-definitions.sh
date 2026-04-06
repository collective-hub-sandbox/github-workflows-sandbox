#!/bin/bash
# Registers ECS task definitions for all services defined in a Jsonnet deployment file.
# Extracts the service manifest, renders each task definition, and registers with ECS.
#
# The Jsonnet file must export:
#   .manifest          - Service list and optional migration config
#   .render            - Renders a task definition (requires params ext var)
#
# Required environment variables:
#   IMAGE                  - Docker image URI to deploy
#   TASK_DEF_TEMPLATE      - Path to Jsonnet deployment file
#   ECS_SERVICE_PREFIX     - Service name prefix (e.g., "backend-staging")
#   ENVIRONMENT_NAME       - Environment name (e.g., "staging")
#   DOMAIN_NAME            - App domain name
#   SECRETS_BASE           - SSM parameter path base
#   AWS_ACCOUNT_ID         - AWS account ID
#
# Optional environment variables:
#   DATADOG_API_KEY_ARN    - SSM ARN for Datadog API key (Fargate with Datadog sidecar)
#   TASK_DEF_OVERRIDES     - JSON object for per-env overrides
#   JSONNET_LIB_PATH       - Path to shared Jsonnet libraries
#   DRY_RUN                - Set to "true" to render and validate without registering to AWS
#
# Outputs (via GITHUB_OUTPUT):
#   new_task_definitions     - JSON map of service key -> task definition ARN
#   service_matrix           - JSON matrix object for GitHub Actions strategy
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
for var in IMAGE TASK_DEF_TEMPLATE ECS_SERVICE_PREFIX ENVIRONMENT_NAME DOMAIN_NAME SECRETS_BASE AWS_ACCOUNT_ID; do
  if [ -z "${!var}" ]; then
    echo "Error: $var is required but not set." >&2
    exit 1
  fi
done

# Validate jsonnet is available
if ! command -v jsonnet &>/dev/null; then
  echo "Error: jsonnet is required but not installed." >&2
  echo "Install with: brew install go-jsonnet (macOS) or download from https://github.com/google/go-jsonnet" >&2
  exit 1
fi

# Build jsonnet args for library path
JPATH_ARGS=()
if [ -n "${JSONNET_LIB_PATH:-}" ]; then
  JPATH_ARGS+=(--jpath "$JSONNET_LIB_PATH")
fi

# Extract service manifest from the Jsonnet file
echo "Extracting service manifest from $TASK_DEF_TEMPLATE..."
MANIFEST_JSON=$(jsonnet "${JPATH_ARGS[@]}" \
  -e "(import \"$TASK_DEF_TEMPLATE\").manifest")

SERVICE_KEYS_JSON=$(echo "$MANIFEST_JSON" | jq -c '.services')
MIGRATION_JSON=$(echo "$MANIFEST_JSON" | jq -c '.migration // empty')

if [ "$SERVICE_KEYS_JSON" = "null" ] || [ -z "$SERVICE_KEYS_JSON" ]; then
  echo "Error: Jsonnet manifest must have a 'services' key." >&2
  exit 1
fi

echo "Services: $(echo "$SERVICE_KEYS_JSON" | jq -r 'join(", ")')"
if [ -n "$MIGRATION_JSON" ]; then
  echo "Migration: yes"
fi

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

# Build params JSON for deployment context (service config comes from Jsonnet)
build_params() {
  local service_key="$1"

  jq -n \
    --arg image "$IMAGE" \
    --arg service_key "$service_key" \
    --arg ecs_service_prefix "$ECS_SERVICE_PREFIX" \
    --arg environment_name "$ENVIRONMENT_NAME" \
    --arg domain_name "$DOMAIN_NAME" \
    --arg secrets_base "$SECRETS_BASE" \
    --arg aws_account_id "$AWS_ACCOUNT_ID" \
    --arg aws_region "${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}" \
    --arg datadog_api_key_arn "${DATADOG_API_KEY_ARN:-}" \
    --argjson overrides "${TASK_DEF_OVERRIDES:-"{}"}" \
    '{
      image: $image,
      service_key: $service_key,
      ecs_service_prefix: $ecs_service_prefix,
      environment_name: $environment_name,
      domain_name: $domain_name,
      secrets_base: $secrets_base,
      aws_account_id: $aws_account_id,
      aws_region: $aws_region,
      datadog_api_key_arn: $datadog_api_key_arn,
      overrides: $overrides
    }'
}

# Render and register a single task definition
register_task_def() {
  local service_key="$1"
  local service_key_hyphen
  service_key_hyphen=$(echo "$service_key" | tr '_' '-')
  local service_name="${ECS_SERVICE_PREFIX}-${service_key_hyphen}"

  echo "Rendering task definition for $service_name..."

  local params_file="$WORK_DIR/params-${service_key}.json"
  local output_file="$WORK_DIR/task-def-${service_key}.json"

  build_params "$service_key" > "$params_file"

  jsonnet "${JPATH_ARGS[@]}" \
    --ext-str-file "params=$params_file" \
    -e "(import \"$TASK_DEF_TEMPLATE\").render" | jq '.' > "$output_file"

  echo "Rendered task definition for $service_name -> $output_file"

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
  echo "ARN=$new_arn"
}

TASK_DEF_MAP="{}"

# Register service task definitions
for SERVICE_KEY in $(echo "$SERVICE_KEYS_JSON" | jq -r '.[]'); do
  RESULT=$(register_task_def "$SERVICE_KEY")
  echo "$RESULT" | grep -v '^ARN='
  NEW_ARN=$(echo "$RESULT" | grep '^ARN=' | cut -d= -f2-)

  TASK_DEF_MAP=$(echo "$TASK_DEF_MAP" | jq --arg key "$SERVICE_KEY" --arg arn "$NEW_ARN" '. + {($key): $arn}')
done

# Register migration task definition (if defined)
MIGRATION_TASK_DEF_ARN=""
MIGRATION_CONFIG="{}"

if [ -n "$MIGRATION_JSON" ]; then
  echo ""
  RESULT=$(register_task_def "migration")
  echo "$RESULT" | grep -v '^ARN='
  MIGRATION_TASK_DEF_ARN=$(echo "$RESULT" | grep '^ARN=' | cut -d= -f2-)

  # Pass migration config from manifest to downstream consumers
  MIGRATION_CONFIG=$(echo "$MIGRATION_JSON" | jq -c .)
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
SERVICE_MATRIX=$(echo "$SERVICE_KEYS_JSON" | jq -c '{include: [.[] | {service_key: .}]}')
echo "Service matrix: $SERVICE_MATRIX"

# Set GitHub Actions outputs
if [ -n "$GITHUB_OUTPUT" ]; then
  echo "new_task_definitions=$(echo "$TASK_DEF_MAP" | jq -c .)" >> "$GITHUB_OUTPUT"
  echo "service_matrix=$SERVICE_MATRIX" >> "$GITHUB_OUTPUT"
  echo "migration_task_definition=$MIGRATION_TASK_DEF_ARN" >> "$GITHUB_OUTPUT"
  echo "migration_config=$MIGRATION_CONFIG" >> "$GITHUB_OUTPUT"
fi
