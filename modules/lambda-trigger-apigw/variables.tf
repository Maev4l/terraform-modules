# Edited by CLAUDE

# --- Required ---

variable "api_name" {
  description = "Name of the HTTP API (used for resource naming and tags)."
  type        = string
}

variable "integrations" {
  description = <<-EOT
    Map of Lambda integrations keyed by logical name (e.g. "api", "renderer").
    Each entry wires one Lambda function to one or more routes.
    Routes use HTTP API route-key syntax: "METHOD /path" (e.g. "POST /api/resumes/{id}/publish").
  EOT
  type = map(object({
    function_name = string
    function_arn  = string
    invoke_arn    = string
    routes        = list(string)
  }))

  validation {
    condition     = length(var.integrations) > 0
    error_message = "At least one integration is required."
  }
}

# --- Optional ---

variable "stage_name" {
  description = "Name of the API Gateway stage"
  type        = string
  default     = "$default"
}

variable "custom_domain" {
  description = "Custom domain configuration. Set to null (default) to skip domain setup."
  type = object({
    domain_name     = string
    hosted_zone_id  = string
    certificate_arn = string
  })
  default = null
}

variable "authorizer" {
  description = "JWT authorizer configuration. Set to null (default) to skip authorizer setup. Supports any OIDC provider (Cognito, Auth0, Okta)."
  type = object({
    name             = string
    issuer           = string
    audience         = list(string)
    identity_sources = optional(list(string), ["$request.header.Authorization"])
  })
  default = null
}

variable "cors" {
  description = "CORS configuration. Set to true for permissive defaults, or an object for custom config. Set to null/false to disable."
  type        = any
  default     = null

  validation {
    condition = var.cors == null || var.cors == false || var.cors == true || (
      try(var.cors.allow_origins, null) != null
    )
    error_message = "cors must be null, false, true, or an object with allow_origins."
  }
}

variable "disable_execute_api_endpoint" {
  description = "Whether to disable the default execute API endpoint. Set to true to force traffic through custom domain only."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Map of tags to apply to all resources"
  type        = map(string)
  default     = {}
}

variable "throttling" {
  description = "Stage-wide throttling for all routes. Null (default) sets none, so only account-level limits apply. Changing it back to null later does not remove limits already applied: set higher values instead."
  type = object({
    burst_limit = number # whole requests
    rate_limit  = number # requests per second
  })
  default = null

  validation {
    # A conditional, not `||`: logical operators only short-circuit from Terraform 1.12, and
    # this module supports >= 1.10, where the null default would fail on attribute access.
    condition = var.throttling == null ? true : (
      var.throttling.burst_limit > 0 &&
      var.throttling.rate_limit > 0 &&
      var.throttling.burst_limit == floor(var.throttling.burst_limit)
    )
    error_message = "throttling.burst_limit and throttling.rate_limit must be greater than 0, and burst_limit must be a whole number."
  }
}
