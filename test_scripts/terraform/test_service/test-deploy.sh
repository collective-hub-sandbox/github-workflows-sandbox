#!/bin/bash
# Convenience wrapper — runs test-deploy.sh against the test_service workspace.
# Passes all arguments through (e.g., --dry-run, --skip-build).
set -eo pipefail

TEST_SERVICE_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
REPO_ROOT=$(cd "$TEST_SERVICE_DIR/../../.." && pwd)

export DOCKERFILE="$TEST_SERVICE_DIR/src/Dockerfile"
export BUILD_CONTEXT="$TEST_SERVICE_DIR/src"

exec "$REPO_ROOT/test_scripts/test-deploy.sh" \
  "$TEST_SERVICE_DIR" \
  "$TEST_SERVICE_DIR/deploy/task-definition.jsonnet" \
  "$@"
