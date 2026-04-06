#!/bin/bash
set -eo pipefail

echo "Running migrations..."
sleep 3
echo "Migrations complete."

# Set migration message for Slack notification (consumed by the reusable workflow)
if [ -n "$GITHUB_ENV" ]; then
  echo "MIGRATION_MESSAGE=Migrations completed successfully for test-service" >> "$GITHUB_ENV"
fi
