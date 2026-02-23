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
  version = "~> 4.0"

  github_repository = "github-workflows"

  environment_name   = var.environment_name
  app_name           = var.app_name
  cluster_name       = var.cluster_name
  namespace          = "http"
  is_product_related = false

  image       = "${module.repo.ecr_repository_url}:latest"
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
      cpu    = 256
      memory = 512
      port   = 8000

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
      cpu    = 256
      memory = 512

      autoscaling = {
        desired_count = 1
        min_capacity  = 1
        max_capacity  = 1
      }
    }
  }

  environment_variables = {
    HOSTNAME = "0.0.0.0"
    PORT     = "8000"
  }

  secret_environment_variables = {}
}
