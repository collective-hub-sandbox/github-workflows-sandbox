// Test fixture — mimics a typical app's deploy/task-definition.jsonnet.
//
// The `params` ext var is a JSON object provided by the CI/CD pipeline with
// deployment context that varies per environment:
//
//   image              - Docker image URI to deploy
//   service_key        - Which service to render (e.g., "web", "worker", "migration")
//   ecs_service_prefix - ECS naming prefix (e.g., "myapp-staging")
//   environment_name   - Environment name (e.g., "staging", "production")
//   domain_name        - App domain (e.g., "api.staging.example.com")
//   secrets_base       - SSM parameter path prefix (e.g., "/staging/myapp")
//   aws_account_id     - AWS account ID for IAM role ARNs
//   datadog_api_key_arn - SSM ARN for Datadog API key (optional, for firelens)
//   overrides          - Per-env overrides object (e.g., {"DATABASE_URL_PATH": "/custom/path"})

local ecs = import 'ecs/task-definition.libsonnet';

// -- Service definitions -----------------------------------------------------

local base = {
  command: ['python', '-m', 'myapp.server'],
  cpu: 1024,
  memory: 2048,
};

local services = {
  web: base {
    port: 3000,
  },
  worker: base {
    command: ['python', '-m', 'myapp.worker'],
    cpu: 512,
    memory: 1024,
  },
};

local migration = {
  command: ['python', 'manage.py', 'migrate'],
  cpu: 512,
  memory: 1024,
  launch_type: 'FARGATE',
};

// -- App-specific environment and secrets ------------------------------------

local app = {
  name: 'test-app',

  environment: {
    BACKEND_URL: 'https://api.test.example.com',
  },

  secrets: {
    DATABASE_URL: 'database/connection_string',
    REDIS_URL: 'redis/connection_string',
    API_KEY: 'api/key',
  },
};

// -- Exports -----------------------------------------------------------------

{
  local all = services { migration: migration },
  local params = std.parseJson(std.extVar('params')),

  manifest: ecs.manifest(all),
  render:: ecs.render(all, app, params),
}
