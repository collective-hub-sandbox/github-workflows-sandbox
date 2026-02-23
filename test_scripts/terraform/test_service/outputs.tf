output "ecr_repository_url" {
  description = "ECR repository URL for pushing images"
  value       = module.repo.ecr_repository_url
}

output "service_names" {
  description = "ECS service names created"
  value       = module.test-service.service_names
}

output "deploy_role_arn" {
  description = "IAM role ARN for GitHub Actions ECS deployment"
  value       = module.test-service.gha-ecs-deploy-role-arn
}

output "cluster_name" {
  description = "ECS cluster name"
  value       = var.cluster_name
}

output "ecs_service_prefix" {
  description = "ECS service name prefix (app_name-environment_name)"
  value       = "${var.app_name}-${var.environment_name}"
}

output "aws_account_id" {
  description = "AWS account ID"
  value       = data.aws_caller_identity.current.account_id
}

output "aws_region" {
  description = "AWS region"
  value       = data.aws_region.current.name
}

output "subnet_ids" {
  description = "Private subnet IDs for running ECS tasks"
  value       = join(",", module.test-service.subnet_ids)
}

output "app_security_group_id" {
  description = "Security group ID for ECS tasks"
  value       = module.test-service.app_security_group_id
}

output "domain_name" {
  description = "Backend domain name"
  value       = var.domain_name
}
