// ECS deployment definition for the deploy-workflow test service.
//
// This file defines services, environment variables, and secrets for the test app.
// The CI/CD pipeline (register-task-definitions.sh) calls it in two modes:
//
//   1. Extract manifest — discover services and build the GHA deploy matrix:
//      jsonnet -e '(import "deploy/task-definition.jsonnet").manifest'
//
//   2. Render a task definition — produce the full ECS JSON for one service:
//      jsonnet --ext-str-file params=params.json \
//        -e '(import "deploy/task-definition.jsonnet").render'
//
// The `params` ext var is a JSON object provided by the CI/CD pipeline with
// deployment context that varies per environment:
//
//   image              - Docker image URI to deploy
//   service_key        - Which service to render (e.g., "web", "worker", "migration")
//   ecs_service_prefix - ECS naming prefix (e.g., "deploy-wf-test-sandbox")
//   environment_name   - Environment name (e.g., "sandbox")
//   domain_name        - App domain (e.g., "deploy-wf-test.eng-collective.com")
//   secrets_base       - SSM parameter path prefix (e.g., "/deploy-wf-test/sandbox")
//   aws_account_id     - AWS account ID for IAM role ARNs
//   datadog_api_key_arn - SSM ARN for Datadog API key (optional, for firelens)
//   overrides          - Per-env overrides object (default: {})

local ecs = import 'ecs/task-definition.libsonnet';

// -- Service definitions -----------------------------------------------------

local base = {
  command: ['gunicorn', '--bind', '0.0.0.0:8000', '--workers', '1', 'server:app'],
  cpu: 256,
  memory: 512,
};

local services = {
  web: base {
    port: 8000,
    healthcheck_path: '/',
  },
  worker: base {
    command: ['python', '-c', 'import time; [time.sleep(60) for _ in iter(int, 1)]'],
  },
};

local migration = {
  command: ['sh', '-c', "echo 'Running migrations...' && sleep 3 && echo 'Migrations complete.'"],
  cpu: 256,
  memory: 512,
};

// -- App-specific environment and secrets ------------------------------------

local app = {
  name: 'deploy-wf-test',

  environment: {
    BACKEND_URL: 'https://deploy-wf-test.eng-collective.com',
  },

  secrets: {},
};

// -- Exports -----------------------------------------------------------------

{
  local all = services { migration: migration },
  local params = std.parseJson(std.extVar('params')),

  manifest: ecs.manifest(all),
  render:: ecs.render(all, app, params),
}
