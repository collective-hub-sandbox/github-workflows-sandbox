#!/usr/bin/env python3
"""Render a Jinja2 task definition template for a single ECS service.

Reads template variables from environment variables and renders a complete
ECS task definition JSON ready for `aws ecs register-task-definition`.

Required env vars:
    IMAGE                 - Docker image URI
    SERVICE_KEY           - Service key from services.yml (e.g., "web")
    SERVICE_NAME          - Full ECS service name (e.g., "backend-staging-web")
    ECS_SERVICE_PREFIX    - Service prefix (e.g., "backend-staging")
    ENVIRONMENT_NAME      - Environment name (e.g., "staging")
    DOMAIN_NAME           - Backend domain (e.g., "backend.staging-collective.com")
    FRONTEND_DOMAIN_NAME  - Frontend domain (e.g., "app.staging-collective.com")
    SECRETS_BASE          - SSM path base (e.g., "/collective-backend/staging")
    AWS_ACCOUNT_ID        - AWS account ID
    DATADOG_API_KEY_ARN   - SSM ARN for Datadog API key
    COMMAND               - JSON array of command args
    CPU                   - CPU units (e.g., "1024")
    MEMORY                - Memory in MiB (e.g., "2048")

Optional env vars:
    PORT                  - Container port (e.g., "8000")
    ROLE_SERVICE_NAME     - Service name to use for IAM role derivation (defaults to SERVICE_NAME)
    LOG_DRIVER            - Log driver: "firelens" (default) or "awslogs"
    LAUNCH_TYPE           - Launch type: "FARGATE" (default) or "EC2"
    DD_APM_ENABLED        - Enable Datadog APM: "true" (default) or "false"
    TASK_DEF_OVERRIDES    - JSON object of per-env overrides
    SERVICE_ENV           - JSON array of extra env vars [{"name":"K","value":"V"},...]
"""

import json
import os
import sys

from jinja2 import Environment, FileSystemLoader, StrictUndefined


def main():
    import argparse

    parser = argparse.ArgumentParser(description="Render ECS task definition template")
    parser.add_argument("--template", required=True, help="Path to Jinja2 template file")
    parser.add_argument("--output", required=True, help="Output file path for rendered JSON")
    args = parser.parse_args()

    template_dir = os.path.dirname(os.path.abspath(args.template))
    template_name = os.path.basename(args.template)

    env = Environment(
        loader=FileSystemLoader(template_dir),
        undefined=StrictUndefined,
        keep_trailing_newline=True,
    )
    template = env.get_template(template_name)

    # Parse overrides from JSON env var
    overrides_raw = os.environ.get("TASK_DEF_OVERRIDES", "{}")
    try:
        overrides = json.loads(overrides_raw) if overrides_raw else {}
    except json.JSONDecodeError:
        print(f"Warning: TASK_DEF_OVERRIDES is not valid JSON: {overrides_raw}", file=sys.stderr)
        overrides = {}

    # Parse command from JSON
    command_raw = os.environ.get("COMMAND", "[]")
    try:
        command = json.loads(command_raw)
    except json.JSONDecodeError:
        print(f"Error: COMMAND is not valid JSON: {command_raw}", file=sys.stderr)
        sys.exit(1)

    # Parse optional service-specific env vars
    service_env_raw = os.environ.get("SERVICE_ENV", "")
    service_env = None
    if service_env_raw:
        try:
            service_env = json.loads(service_env_raw)
        except json.JSONDecodeError:
            print(f"Warning: SERVICE_ENV is not valid JSON: {service_env_raw}", file=sys.stderr)

    # Parse optional port
    port_raw = os.environ.get("PORT", "")
    port = None
    if port_raw:
        try:
            port = int(port_raw)
        except ValueError:
            print(f"Error: PORT must be a valid integer: {port_raw}", file=sys.stderr)
            sys.exit(1)

    # role_service_name defaults to service_name — used for IAM role ARN derivation.
    # Migration tasks use this to inherit roles from an existing service.
    role_service_name = os.environ.get("ROLE_SERVICE_NAME", "") or os.environ["SERVICE_NAME"]

    log_driver = os.environ.get("LOG_DRIVER", "firelens")
    launch_type = os.environ.get("LAUNCH_TYPE", "primary")
    dd_apm_enabled = os.environ.get("DD_APM_ENABLED", "true").lower() == "true"
    is_fargate = launch_type.upper() == "FARGATE"

    context = {
        "image": os.environ["IMAGE"],
        "service_key": os.environ["SERVICE_KEY"],
        "service_name": os.environ["SERVICE_NAME"],
        "role_service_name": role_service_name,
        "ecs_service_prefix": os.environ["ECS_SERVICE_PREFIX"],
        "environment_name": os.environ["ENVIRONMENT_NAME"],
        "domain_name": os.environ["DOMAIN_NAME"],
        "frontend_domain_name": os.environ["FRONTEND_DOMAIN_NAME"],
        "secrets_base": os.environ["SECRETS_BASE"],
        "aws_account_id": os.environ["AWS_ACCOUNT_ID"],
        "datadog_api_key_arn": os.environ["DATADOG_API_KEY_ARN"],
        "command": command,
        "cpu": int(os.environ["CPU"]),
        "memory": int(os.environ["MEMORY"]),
        "port": port,
        "log_driver": log_driver,
        "launch_type": launch_type,
        "is_fargate": is_fargate,
        "dd_apm_enabled": dd_apm_enabled,
        "overrides": overrides,
        "service_env": service_env,
    }

    rendered = template.render(**context)

    # Validate rendered output is valid JSON
    try:
        parsed = json.loads(rendered)
    except json.JSONDecodeError as e:
        print(f"Error: Rendered template is not valid JSON: {e}", file=sys.stderr)
        print(f"Rendered output:\n{rendered}", file=sys.stderr)
        sys.exit(1)

    # Write pretty-printed JSON
    with open(args.output, "w") as f:
        json.dump(parsed, f, indent=2)

    print(f"Rendered task definition for {context['service_name']} -> {args.output}")


if __name__ == "__main__":
    main()
