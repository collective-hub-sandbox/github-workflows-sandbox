// Shared ECS task definition library.
//
// Usage (in an app's deploy/task-definition.jsonnet):
//
//   local ecs = import 'ecs/task-definition.libsonnet';
//
//   {
//     local all = services { migration: migration },
//     local params = std.parseJson(std.extVar('params')),
//
//     manifest: ecs.manifest(all),
//     render:: ecs.render(all, app, params),
//   }
//
// App config uses objects for environment and secrets:
//
//   local app = {
//     name: 'my-app',
//     environment: {
//       BACKEND_URL: 'https://api.example.com',
//     },
//     secrets: {
//       DATABASE_URL: 'database/connection_string',
//       REDIS_URL: { suffix: 'redis/connection_string', override: 'REDIS_URL_PATH' },
//     },
//   };

{
  // -- Public helpers --------------------------------------------------------

  // Build the manifest object consumed by the register script.
  // Pass all task definitions (services + migration) as a single object.
  //
  //   ecs.manifest(services)
  //   ecs.manifest(services { migration: migration })
  //
  manifest(services):: {
    services: [k for k in std.objectFields(services) if k != 'migration'],
    [if std.objectHas(services, 'migration') then 'migration']: {
      launch_type: std.get(services.migration, 'launch_type', 'primary'),
    },
  },

  // Render a task definition from the ext var params.
  // Looks up service config by params.service_key, merges it into params,
  // and calls taskDefinition().
  //
  //   render:: ecs.render(services, app, params),
  //
  render(services, app, params):: (
    local svc = services[params.service_key];

    // Merge app-level + per-service environment/secrets (service wins on conflict)
    local mergedEnv = std.get(app, 'environment', {}) + std.get(svc, 'environment', {});
    local mergedSecrets = std.get(app, 'secrets', {}) + std.get(svc, 'secrets', {});

    // Convert environment object to ECS list format
    local envList = [
      { name: k, value: mergedEnv[k] }
      for k in std.objectFields(mergedEnv)
    ];

    // Convert secrets object to ECS list format, resolving paths
    local secretsList = [
      local v = mergedSecrets[k];
      {
        name: k,
        valueFrom:
          if std.isObject(v) then
            if std.objectHas(v, 'override') && std.objectHas(params.overrides, v.override)
            then params.overrides[v.override]
            else params.secrets_base + '/' + v.suffix
          else
            params.secrets_base + '/' + v,
      }
      for k in std.objectFields(mergedSecrets)
    ];

    self.taskDefinition(
      params {
        command: svc.command,
        cpu: svc.cpu,
        memory: svc.memory,
        port: std.get(svc, 'port', null),
        healthcheck_path: std.get(svc, 'healthcheck_path', '/healthcheck'),
        [if std.objectHas(svc, 'healthcheck_command') then 'healthcheck_command']: svc.healthcheck_command,
        log_driver: std.get(svc, 'log_driver', ''),
        launch_type: std.get(svc, 'launch_type', 'primary'),
      },
      {
        name: app.name,
        environment: envList,
        secrets: secretsList,
      },
    )
  ),

  // -- Main entry point ------------------------------------------------------

  // Build a complete ECS task definition.
  //
  // params: pipeline parameters (image, service_key, cpu, memory, port, etc.)
  //         passed via --ext-str-file from the render script.
  //
  // app: resolved app configuration with:
  //   name         - application name for docker labels (e.g., "collective-backend")
  //   environment  - array of {name, value} env vars (already resolved by render)
  //   secrets      - array of {name, valueFrom} secrets (already resolved by render)
  //
  taskDefinition(params, app)::
    local service_key_hyphen = std.strReplace(params.service_key, '_', '-');
    local service_name = params.ecs_service_prefix + '-' + service_key_hyphen;

    local log_driver = std.get(params, 'log_driver', '');
    local is_fargate = std.asciiUpper(std.get(params, 'launch_type', 'FARGATE')) == 'FARGATE';
    local dd_apm_enabled = std.get(params, 'dd_apm_enabled', true);

    // -- Shared environment variables (Datadog, logging) --------------------
    local platformEnv = [
      { name: 'DD_SERVICE', value: params.service_key },
      { name: 'DD_ENV', value: params.environment_name },
      { name: 'DD_LOGS_INJECTION', value: 'true' },
      { name: 'DD_TRACE_128_BIT_TRACEID_GENERATION_ENABLED', value: 'true' },
      { name: 'DD_RUNTIME_METRICS_ENABLED', value: 'true' },
      { name: 'DD_TRACE_STARTUP_LOGS', value: 'false' },
      { name: 'LOG_FORMATTER', value: 'datadog' },
      { name: 'LOG_LEVEL', value: 'INFO' },
    ];

    local portEnv =
      if params.port != null then [
        { name: 'PORT', value: std.toString(params.port) },
      ] else [];

    // -- Docker labels -------------------------------------------------------
    local dockerLabels = {
      'com.collective.environment': params.environment_name,
      'com.collective.namespace': 'http',
      'com.collective.domain': params.domain_name,
      'com.collective.host': service_name,
      'com.collective.app': app.name,
      'com.collective.env': params.environment_name,
      'com.datadoghq.ad.logs': std.manifestJsonMinified([{
        ecs: { logs: [{ service: params.service_key, source: 'ecs' }] },
      }]),
    };

    // -- Health check & port mappings (only when port is defined) ------------
    local healthCheckAndPorts =
      if params.port != null then {
        [if std.objectHas(params, 'healthcheck_command') then 'healthCheck']: {
          command: ['CMD-SHELL', params.healthcheck_command],
          interval: 30,
          timeout: 5,
          retries: 3,
          startPeriod: 60,
        },
        portMappings: [
          {
            name: 'primary',
            containerPort: params.port,
            hostPort: params.port,
            protocol: 'tcp',
          },
        ],
      }
      else {};

    // -- Log configuration ---------------------------------------------------
    local logConfiguration =
      if log_driver == 'awslogs' then {
        logConfiguration: {
          logDriver: 'awslogs',
          options: {
            'awslogs-group': '/ecs/' + service_name,
            'awslogs-region': std.get(params, 'aws_region', 'us-east-1'),
            'awslogs-stream-prefix': 'ecs',
          },
        },
      }
      else if log_driver == 'firelens' then {
        logConfiguration: {
          logDriver: 'awsfirelens',
          options: {
            Name: 'datadog',
            Host: 'http-intake.logs.datadoghq.com',
            TLS: 'on',
            provider: 'ecs',
            dd_service: params.service_key,
            dd_source: 'ecs',
          },
          secretOptions: [
            { name: 'apikey', valueFrom: params.datadog_api_key_arn },
          ],
        },
      }
      else {};

    // -- Sidecar containers (firelens only) ----------------------------------
    local sidecars =
      if log_driver == 'firelens' then [
        {
          name: 'datadog-agent',
          image: 'public.ecr.aws/datadog/agent:7',
          essential: false,
          environment: [
            { name: 'ECS_FARGATE', value: if is_fargate then 'true' else 'false' },
            { name: 'DD_ECS_TASK_COLLECTION_ENABLED', value: 'true' },
            { name: 'DD_APM_ENABLED', value: if dd_apm_enabled then 'true' else 'false' },
          ],
          secrets: [
            { name: 'DD_API_KEY', valueFrom: params.datadog_api_key_arn },
          ],
          readonlyRootFilesystem: false,
        },
        {
          name: 'log-router',
          image: 'amazon/aws-for-fluent-bit:stable',
          essential: true,
          memoryReservation: 50,
          firelensConfiguration: {
            type: 'fluentbit',
            options: {
              'enable-ecs-log-metadata': 'true',
              'config-file-type': 'file',
              'config-file-value': '/fluent-bit/configs/parse-json.conf',
            },
          },
          readonlyRootFilesystem: false,
        },
      ]
      else [];

    // -- Primary application container ---------------------------------------
    local appContainer = {
      name: params.service_key,
      image: params.image,
      command: params.command,
      cpu: params.cpu,
      memory: params.memory,
      essential: true,
      restartPolicy: { enabled: true },
      startTimeout: 30,
      stopTimeout: 120,
      user: std.get(params, 'user', '0'),
      dockerLabels: dockerLabels,
      environment: platformEnv + portEnv + std.get(app, 'environment', []),
      secrets: std.get(app, 'secrets', []),
      linuxParameters: {
        capabilities: {
          add: [],
          drop: ['NET_RAW'],
        },
        initProcessEnabled: true,
      },
      readonlyRootFilesystem: std.get(params, 'readonly_root_filesystem', false),
    } + healthCheckAndPorts + logConfiguration;

    // -- Task definition -----------------------------------------------------
    {
      family: service_name,
      networkMode: 'awsvpc',
      cpu: std.toString(params.cpu),
      memory: std.toString(params.memory),
      executionRoleArn: 'arn:aws:iam::' + params.aws_account_id + ':role/exec-' + service_name,
      taskRoleArn: 'arn:aws:iam::' + params.aws_account_id + ':role/task-' + service_name,
      runtimePlatform: {
        operatingSystemFamily: 'LINUX',
        cpuArchitecture: 'ARM64',
      },
      containerDefinitions: [appContainer] + sidecars,
    },
}
