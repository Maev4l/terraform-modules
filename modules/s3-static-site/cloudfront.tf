# Edited by CLAUDE

locals {
  create_domain = var.custom_domain != null

  # Shared by the default and /assets/* behaviors: both target the S3 origin.
  origin_request_policy_id = (
    var.origin_request_policy_id != null
    ? var.origin_request_policy_id
    : data.aws_cloudfront_origin_request_policy.cors_s3_origin[0].id
  )
}

# Looked up by name rather than hard-coded: a mistyped managed-policy ID passes
# plan and only fails at apply. Skipped when the caller passes their own ID.
data "aws_cloudfront_origin_request_policy" "cors_s3_origin" {
  count = var.origin_request_policy_id == null ? 1 : 0

  name = "Managed-CORS-S3Origin"
}

resource "aws_cloudfront_origin_access_control" "this" {
  name                              = var.site_name
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_distribution" "this" {
  enabled = true
  # Unset, the provider sends false, which made the module's AAAA record resolve
  # to nothing.
  is_ipv6_enabled     = var.is_ipv6_enabled
  default_root_object = var.index_document
  price_class         = var.price_class
  aliases             = local.create_domain ? [var.custom_domain.domain_name] : []
  tags                = var.tags

  origin {
    domain_name              = aws_s3_bucket.this.bucket_regional_domain_name
    origin_id                = aws_s3_bucket.this.id
    origin_access_control_id = aws_cloudfront_origin_access_control.this.id
  }

  dynamic "origin" {
    for_each = var.additional_origins

    content {
      domain_name = origin.value.domain_name
      origin_id   = origin.key
      origin_path = origin.value.origin_path

      custom_origin_config {
        origin_protocol_policy = "https-only"
        http_port              = 80
        https_port             = 443
        origin_ssl_protocols   = ["TLSv1.2"]
        origin_read_timeout    = 30
      }
    }
  }

  default_cache_behavior {
    allowed_methods            = ["GET", "HEAD", "OPTIONS"]
    cached_methods             = ["GET", "HEAD"]
    target_origin_id           = aws_s3_bucket.this.id
    viewer_protocol_policy     = "redirect-to-https"
    cache_policy_id            = var.cache_policy_id
    origin_request_policy_id   = local.origin_request_policy_id
    compress                   = true
    response_headers_policy_id = one(aws_cloudfront_response_headers_policy.no_cache[*].id)

    dynamic "function_association" {
      for_each = aws_cloudfront_function.spa_rewrite

      content {
        event_type   = "viewer-request"
        function_arn = function_association.value.arn
      }
    }
  }

  # List order is the evaluation order, so callers control precedence between
  # overlapping path patterns.
  dynamic "ordered_cache_behavior" {
    for_each = var.ordered_behaviors

    content {
      path_pattern     = ordered_cache_behavior.value.path_pattern
      target_origin_id = ordered_cache_behavior.value.target_origin
      allowed_methods  = ordered_cache_behavior.value.allowed_methods
      cached_methods   = ["GET", "HEAD"]
      compress         = true

      viewer_protocol_policy = ordered_cache_behavior.value.viewer_protocol_policy
      cache_policy_id        = ordered_cache_behavior.value.cache_policy_id
      # AllViewerExceptHostHeader by default: API Gateway rejects requests that
      # carry the distribution's own Host header.
      origin_request_policy_id   = ordered_cache_behavior.value.origin_request_policy_id
      response_headers_policy_id = ordered_cache_behavior.value.response_headers_policy_id

      dynamic "function_association" {
        for_each = ordered_cache_behavior.value.function_associations

        content {
          event_type   = function_association.value.event_type
          function_arn = function_association.value.function_arn
        }
      }
    }
  }

  # Appended after the caller's behaviors because the provider matches
  # ordered_cache_behavior blocks by position: this keeps the caller's behaviors
  # stable in the plan, not to change precedence. The exact /assets/* pattern is
  # rejected by the ordered_behaviors validation; broader caller patterns that
  # match asset paths still win, as documented in that variable's description.
  dynamic "ordered_cache_behavior" {
    for_each = aws_cloudfront_function.immutable_assets

    content {
      path_pattern             = "/assets/*"
      target_origin_id         = aws_s3_bucket.this.id
      allowed_methods          = ["GET", "HEAD", "OPTIONS"]
      cached_methods           = ["GET", "HEAD"]
      viewer_protocol_policy   = "redirect-to-https"
      cache_policy_id          = var.cache_policy_id
      origin_request_policy_id = local.origin_request_policy_id
      compress                 = true

      function_association {
        event_type   = "viewer-response"
        function_arn = ordered_cache_behavior.value.arn
      }
    }
  }

  # A custom error response applies to the whole distribution, so it is only used
  # when S3 is the sole origin.
  dynamic "custom_error_response" {
    for_each = var.spa_routing == "error_response" ? [1] : []

    content {
      error_code            = 403
      response_code         = 200
      response_page_path    = "/${var.index_document}"
      error_caching_min_ttl = 0
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = !local.create_domain
    acm_certificate_arn            = local.create_domain ? var.custom_domain.certificate_arn : null
    ssl_support_method             = local.create_domain ? "sni-only" : null
    minimum_protocol_version       = local.create_domain ? "TLSv1.2_2021" : null
  }

  lifecycle {
    precondition {
      # A custom error response is distribution-wide: it would rewrite the
      # additional origins' 403 errors (for example API authorization failures)
      # into the index page.
      condition     = !(var.spa_routing == "error_response" && length(var.additional_origins) > 0)
      error_message = "spa_routing = \"error_response\" cannot be combined with additional_origins, because it would rewrite API errors. Use spa_routing = \"function\" or \"none\"."
    }
  }
}

resource "aws_route53_record" "this" {
  count = local.create_domain ? 1 : 0

  zone_id = var.custom_domain.hosted_zone_id
  name    = var.custom_domain.domain_name
  type    = "A"

  alias {
    name                   = aws_cloudfront_distribution.this.domain_name
    zone_id                = aws_cloudfront_distribution.this.hosted_zone_id
    evaluate_target_health = false
  }
}

resource "aws_route53_record" "ipv6" {
  # Skip the AAAA alias when IPv6 is off: the distribution has no IPv6 address to resolve to.
  count = local.create_domain && var.is_ipv6_enabled ? 1 : 0

  zone_id = var.custom_domain.hosted_zone_id
  name    = var.custom_domain.domain_name
  type    = "AAAA"

  alias {
    name                   = aws_cloudfront_distribution.this.domain_name
    zone_id                = aws_cloudfront_distribution.this.hosted_zone_id
    evaluate_target_health = false
  }
}
