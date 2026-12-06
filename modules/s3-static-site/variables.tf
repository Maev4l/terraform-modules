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
  description = "CloudFront origin request policy ID. Defaults to the AWS managed CORS-S3Origin policy."
  type        = string
  default     = "88a5eaf4-2f7a-4b3b-b694-47856e546348"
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
