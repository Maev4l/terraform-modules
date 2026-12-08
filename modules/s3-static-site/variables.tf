# Edited by CLAUDE

# --- Required ---

variable "site_name" {
  description = "Name for the static site (used for S3 bucket and CloudFront naming)"
  type        = string
}

# --- Optional: Content ---

variable "index_document" {
  description = "The default index document served at the root path"
  type        = string
  default     = "index.html"
}

variable "spa_routing" {
  description = "How client-side routes reach the index document. 'error_response' maps 403 to the index document with status 200 (distribution-wide). 'function' rewrites extensionless paths on the default behavior with a CloudFront Function and keeps real 403s. 'none' does neither, for multi-page sites."
  type        = string
  default     = "error_response"

  validation {
    condition     = contains(["error_response", "function", "none"], var.spa_routing)
    error_message = "spa_routing must be 'error_response', 'function' or 'none'."
  }
}

# --- Optional: CloudFront ---

variable "cache_policy_id" {
  description = "CloudFront cache policy ID. Defaults to the AWS managed CachingOptimized policy."
  type        = string
  default     = "658327ea-f89d-4fab-a63d-7e88639e58f6"
}

variable "origin_request_policy_id" {
  description = "CloudFront origin request policy ID for the default and /assets/* behaviors. Null (default) looks up the AWS managed CORS-S3Origin policy by name."
  type        = string
  # Null instead of a hard-coded ID: a mistyped managed-policy ID only fails at
  # apply, while a lookup by name resolves the real ID at plan time.
  default = null
}

variable "price_class" {
  description = "CloudFront distribution price class. Determines which edge locations are used."
  type        = string
  default     = "PriceClass_100"
}

variable "is_ipv6_enabled" {
  description = "Enable IPv6 on the CloudFront distribution."
  type        = bool
  default     = true
}

variable "pwa_cache_headers" {
  description = "Apply the PWA cache rule: the default behavior (app shell) always revalidates with Cache-Control: no-cache, and /assets/* (content-hashed files) gets a one-year immutable header on successful responses only."
  type        = bool
  default     = false
}

# --- Optional: Additional origins ---

variable "additional_origins" {
  description = "Extra HTTPS origins (for example an API Gateway endpoint), keyed by origin id. Reached through ordered_behaviors. Connection settings are fixed: https-only, TLSv1.2, 30 s read timeout."
  type = map(object({
    domain_name = string
    origin_path = optional(string, "")
  }))
  default = {}

  validation {
    # The S3 origin uses the bucket id (the site name) as its origin id, and
    # CloudFront rejects duplicate origin ids.
    condition     = !contains(keys(var.additional_origins), var.site_name)
    error_message = "additional_origins keys must differ from site_name, which is the S3 origin id."
  }

  validation {
    # CloudFront rejects an origin path with a trailing slash or without a leading
    # one; failing at plan time avoids an apply-time error.
    condition = alltrue([
      for o in values(var.additional_origins) :
      o.origin_path == "" || (startswith(o.origin_path, "/") && !endswith(o.origin_path, "/"))
    ])
    error_message = "origin_path must be empty or start with '/' and not end with '/' (for example '/prod')."
  }

  validation {
    # CloudFront wants a bare host name; a URL, path or port only fails at apply.
    condition = alltrue([
      for o in values(var.additional_origins) :
      can(regex("^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$", o.domain_name))
    ])
    error_message = "additional_origins domain_name must be a bare host name without scheme, path, port or trailing dot (for example 'abc123.execute-api.eu-central-1.amazonaws.com'). With lambda-trigger-apigw, use its api_domain_name output."
  }
}

variable "ordered_behaviors" {
  description = "Cache behaviors routing path patterns to additional_origins, evaluated in the given order. Defaults suit an API Gateway origin: no caching, all viewer headers except Host, all methods. The path pattern /assets/* is reserved when pwa_cache_headers = true. The module's own /assets/* behavior is evaluated after these, so a broader pattern that matches /assets/... paths takes precedence and those assets lose the immutable header."
  type = list(object({
    path_pattern               = string
    target_origin              = string
    allowed_methods            = optional(list(string), ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"])
    cache_policy_id            = optional(string, "4135ea2d-6df8-44a3-9df3-4b5a84be39ad") # CachingDisabled
    origin_request_policy_id   = optional(string, "b689b0a8-53d0-40ab-baf2-68738e2966ac") # AllViewerExceptHostHeader
    viewer_protocol_policy     = optional(string, "redirect-to-https")
    response_headers_policy_id = optional(string)
    function_associations = optional(list(object({
      event_type   = string
      function_arn = string
    })), [])
  }))
  default = []

  validation {
    # Routing to S3 is not supported: the default behavior already covers it.
    condition     = alltrue([for b in var.ordered_behaviors : contains(keys(var.additional_origins), b.target_origin)])
    error_message = "Each ordered_behaviors target_origin must be a key of additional_origins."
  }

  validation {
    condition = alltrue([
      for b in var.ordered_behaviors : alltrue([
        for f in b.function_associations : contains(["viewer-request", "viewer-response"], f.event_type)
      ])
    ])
    error_message = "function_associations event_type must be 'viewer-request' or 'viewer-response'."
  }

  validation {
    # CloudFront allows one function per event type on a behavior.
    condition = alltrue([
      for b in var.ordered_behaviors :
      length(distinct([for f in b.function_associations : f.event_type])) == length(b.function_associations)
    ])
    error_message = "A behavior can have at most one function association per event_type."
  }

  validation {
    condition = alltrue([
      for b in var.ordered_behaviors : contains(["allow-all", "https-only", "redirect-to-https"], b.viewer_protocol_policy)
    ])
    error_message = "viewer_protocol_policy must be 'allow-all', 'https-only' or 'redirect-to-https'."
  }

  validation {
    # CloudFront requires unique path patterns and treats the leading '/' as
    # implied, so 'assets/*' collides with the module's own /assets/* behavior.
    condition = !var.pwa_cache_headers || alltrue([
      for b in var.ordered_behaviors : trimprefix(b.path_pattern, "/") != "assets/*"
    ])
    error_message = "ordered_behaviors must not contain a '/assets/*' path_pattern when pwa_cache_headers is true: the module reserves it. Drop the entry or set pwa_cache_headers to false."
  }
}

# --- Optional: Custom Domain ---

variable "custom_domain" {
  description = "Custom domain configuration. Set to null (default) to skip domain setup. ACM certificate must be in us-east-1."
  type = object({
    domain_name     = string
    hosted_zone_id  = string
    certificate_arn = string
  })
  default = null
}

# --- Optional: Tags ---

variable "tags" {
  description = "Map of tags to apply to all resources"
  type        = map(string)
  default     = {}
}
