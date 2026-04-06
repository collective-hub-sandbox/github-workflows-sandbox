variable "app_name" {
  description = "Application name used for ECS service naming"
  type        = string
  default     = "deploy-wf-test"
}

variable "cluster_name" {
  description = "Name of the existing Sandbox ECS cluster"
  type        = string
}

variable "domain_name" {
  description = "Domain name for the ALB"
  type        = string
  default     = "deploy-wf-test.eng-collective.com"
}

variable "capacity_provider" {
  description = "ECS capacity provider name"
  type        = string
  default     = "primary"
}

variable "environment_name" {
  description = "Environment name used for ECS service naming"
  type        = string
  default     = "sandbox"
}

variable "cloudflare_api_token" {
  description = "Cloudflare API token"
  type        = string
  sensitive   = true
}

variable "cloudflare_account_id" {
  description = "Cloudflare account ID"
  type        = string
  default     = ""
}
