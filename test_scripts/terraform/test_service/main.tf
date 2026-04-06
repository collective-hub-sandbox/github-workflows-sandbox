terraform {
  required_version = ">= 1.10"

  cloud {
    organization = "collective-inc"

    workspaces {
      name = "github-workflows-test-service"
    }
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.28"
    }

    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.0"
    }

    datadog = {
      source = "DataDog/datadog"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

module "repo" {
  source  = "app.terraform.io/collective-inc/container-registry/aws"
  version = "~> 2.0"

  name              = "deploy-workflow-test"
  github_repository = "github-workflows"
}

module "test-service" {
  source  = "app.terraform.io/collective-inc/application/aws"
  version = "~> 5.0"

  github_repository = "github-workflows"

  environment_name = var.environment_name
  app_name         = var.app_name
  cluster_name     = var.cluster_name
  namespace        = "http"
  enable_migration = true

  task_exec_ssm_param_arns = [
    "arn:aws:ssm:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:parameter/${var.app_name}/${var.environment_name}/*"
  ]

  domain_name = var.domain_name

  capacity_provider_strategy = {
    (var.capacity_provider) = {
      capacity_provider = var.capacity_provider
      weight            = 1
      base              = 1
    }
  }

  service_definitions = {
    web = {
      port = 8000

      autoscaling = {
        desired_count = 1
        min_capacity  = 1
        max_capacity  = 1
      }

      load_balancer = {
        rules = {
          actions = [{
            type             = "forward"
            target_group_key = "web"
          }]

          conditions = [{
            path_pattern = {
              values = ["/*"]
            }
          }]
        }

        health_check = {
          path                = "/"
          healthy_threshold   = 3
          interval            = 30
          timeout             = 5
          unhealthy_threshold = 2
          status_code         = "200"
        }
      }
    }

    worker = {
      autoscaling = {
        desired_count = 1
        min_capacity  = 1
        max_capacity  = 1
      }
    }
  }
}
