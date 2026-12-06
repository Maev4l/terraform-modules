# Edited by CLAUDE

output "api_id" {
  description = "ID of the HTTP API"
  value       = aws_apigatewayv2_api.this.id
}

output "api_endpoint" {
  description = "Default API Gateway endpoint URL"
  value       = aws_apigatewayv2_api.this.api_endpoint
}

output "execution_arn" {
  description = "Execution ARN of the HTTP API"
  value       = aws_apigatewayv2_api.this.execution_arn
}

output "stage_id" {
  description = "ID of the API Gateway stage"
  value       = aws_apigatewayv2_stage.this.id
}

output "custom_domain_url" {
  description = "Custom domain URL (null if no custom domain configured)"
  value       = local.create_domain ? "https://${var.custom_domain.domain_name}" : null
}

output "authorizer_id" {
  description = "ID of the JWT authorizer (null if no authorizer configured)"
  value       = local.create_authorizer ? aws_apigatewayv2_authorizer.this[0].id : null
}

# Map of integration logical name → integration ID. Exposes each integration
# so consumers can reference them by the same key they used as input.
output "integration_ids" {
  description = "Map of integration logical name → integration ID."
  value       = { for k, int in aws_apigatewayv2_integration.this : k => int.id }
}

# CloudFront wants a bare host as origin domain_name, not a URL. Exposing it
# here spares callers string handling on api_endpoint.
output "api_domain_name" {
  description = "Host of the default execute-api endpoint, without scheme. Meant for a CloudFront origin domain_name. It addresses the default execute-api endpoint, so disable_execute_api_endpoint must be false for CloudFront to reach it."
  value       = trimprefix(aws_apigatewayv2_api.this.api_endpoint, "https://")
}

# The $default stage is served at the root; a named stage is a path prefix that
# CloudFront must add itself, hence origin_path is empty or "/<stage>" (never
# with a trailing slash, which CloudFront rejects).
output "stage_path" {
  description = "Path prefix of the stage ('' for $default, '/<stage_name>' otherwise). Meant for a CloudFront origin origin_path. It addresses the default execute-api endpoint, so disable_execute_api_endpoint must be false for CloudFront to reach it."
  value       = var.stage_name == "$default" ? "" : "/${var.stage_name}"
}
