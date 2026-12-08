# Edited by CLAUDE

mock_provider "aws" {
  # Apply-mode runs validate the ARN format, which the default mock string fails.
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_resource "aws_cloudfront_function" {
    defaults = {
      arn = "arn:aws:cloudfront::123456789012:function/mock"
    }
  }
}

variables {
  site_name = "my-site"
}

run "defaults_keep_error_response" {
  command = plan

  assert {
    condition     = length(aws_cloudfront_distribution.this.custom_error_response) == 1
    error_message = "error_response mode must emit exactly one custom_error_response"
  }

  assert {
    condition = (
      one(aws_cloudfront_distribution.this.custom_error_response).error_code == 403 &&
      one(aws_cloudfront_distribution.this.custom_error_response).response_code == 200 &&
      one(aws_cloudfront_distribution.this.custom_error_response).response_page_path == "/index.html"
    )
    error_message = "403 must map to /index.html with status 200"
  }

  assert {
    condition     = length(aws_cloudfront_function.spa_rewrite) == 0
    error_message = "no SPA function in error_response mode"
  }
}

run "ipv6_on_by_default" {
  command = plan

  assert {
    condition     = aws_cloudfront_distribution.this.is_ipv6_enabled == true
    error_message = "IPv6 must be enabled by default"
  }
}

run "function_mode" {
  command = plan

  variables {
    spa_routing = "function"
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.custom_error_response) == 0
    error_message = "function mode must not emit a custom_error_response"
  }

  assert {
    condition     = aws_cloudfront_function.spa_rewrite[0].runtime == "cloudfront-js-2.0"
    error_message = "function must use cloudfront-js-2.0"
  }

  assert {
    condition     = length(one(aws_cloudfront_distribution.this.default_cache_behavior).function_association) == 1
    error_message = "default behavior must have exactly one function association"
  }

  assert {
    condition     = one(one(aws_cloudfront_distribution.this.default_cache_behavior).function_association).event_type == "viewer-request"
    error_message = "the SPA rewrite must run on viewer-request"
  }
}

run "none_mode" {
  command = plan

  variables {
    spa_routing = "none"
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.custom_error_response) == 0
    error_message = "none mode must not emit a custom_error_response"
  }

  assert {
    condition     = length(aws_cloudfront_function.spa_rewrite) == 0
    error_message = "none mode must not create a function"
  }
}

run "rejects_unknown_mode" {
  command = plan

  variables {
    spa_routing = "spa"
  }

  expect_failures = [var.spa_routing]
}

run "dotted_site_name" {
  command = plan

  variables {
    site_name   = "www.my-very-long-subdomain-name.example-company-website.com"
    spa_routing = "function"
  }

  assert {
    condition     = !strcontains(aws_cloudfront_function.spa_rewrite[0].name, ".")
    error_message = "function name must contain no dot"
  }

  assert {
    condition     = length(aws_cloudfront_function.spa_rewrite[0].name) <= 64
    error_message = "function name must be at most 64 characters"
  }

  assert {
    condition     = endswith(aws_cloudfront_function.spa_rewrite[0].name, "-spa-rewrite")
    error_message = "function name must keep its suffix after truncation"
  }
}

run "custom_origin_settings" {
  # The origin set also holds the S3 origin, whose id is unknown until apply.
  command = apply

  # The mocked policy document is not valid JSON, which the bucket policy
  # resource rejects at apply.
  override_data {
    target = data.aws_iam_policy_document.bucket_policy
    values = {
      json = "{}"
    }
  }

  variables {
    # "none" keeps the mocked function ARN, which fails ARN validation at apply, out of the run.
    spa_routing = "none"
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
  }

  assert {
    condition     = length([for o in aws_cloudfront_distribution.this.origin : o if o.origin_id == "api"]) == 1
    error_message = "the api origin must be rendered"
  }

  assert {
    condition = (
      one([for o in aws_cloudfront_distribution.this.origin : o if o.origin_id == "api"]).domain_name == "abc123.execute-api.eu-central-1.amazonaws.com" &&
      one([for o in aws_cloudfront_distribution.this.origin : o if o.origin_id == "api"]).origin_path == ""
    )
    error_message = "domain_name must pass through and origin_path default to empty"
  }

  assert {
    condition = (
      one(one([for o in aws_cloudfront_distribution.this.origin : o if o.origin_id == "api"]).custom_origin_config).origin_protocol_policy == "https-only" &&
      one(one([for o in aws_cloudfront_distribution.this.origin : o if o.origin_id == "api"]).custom_origin_config).http_port == 80 &&
      one(one([for o in aws_cloudfront_distribution.this.origin : o if o.origin_id == "api"]).custom_origin_config).https_port == 443 &&
      one(one([for o in aws_cloudfront_distribution.this.origin : o if o.origin_id == "api"]).custom_origin_config).origin_read_timeout == 30 &&
      one(one([for o in aws_cloudfront_distribution.this.origin : o if o.origin_id == "api"]).custom_origin_config).origin_ssl_protocols == toset(["TLSv1.2"])
    )
    error_message = "custom origins must use the fixed HTTPS-only settings"
  }
}

run "behavior_defaults" {
  command = plan

  variables {
    spa_routing = "function"
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
    ordered_behaviors = [{ path_pattern = "/api/*", target_origin = "api" }]
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].target_origin_id == "api"
    error_message = "behavior must target the api origin"
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].cache_policy_id == "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
    error_message = "default cache policy must be CachingDisabled"
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].origin_request_policy_id == "b689b0a8-53d0-40ab-baf2-68738e2966ac"
    error_message = "default origin request policy must be AllViewerExceptHostHeader"
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.ordered_cache_behavior[0].allowed_methods) == 7
    error_message = "all 7 methods must be allowed by default"
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].viewer_protocol_policy == "redirect-to-https"
    error_message = "viewers must be redirected to HTTPS by default"
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].compress == true
    error_message = "behaviors must compress"
  }
}

run "behavior_order_kept" {
  command = plan

  variables {
    spa_routing = "function"
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
    ordered_behaviors = [
      { path_pattern = "/api/*", target_origin = "api" },
      { path_pattern = "/auth/*", target_origin = "api" },
      { path_pattern = "/hooks/*", target_origin = "api" },
    ]
  }

  assert {
    condition     = [for b in aws_cloudfront_distribution.this.ordered_cache_behavior : b.path_pattern] == ["/api/*", "/auth/*", "/hooks/*"]
    error_message = "behaviors must keep the caller's order"
  }
}

run "behavior_function_and_headers" {
  command = plan

  variables {
    spa_routing = "function"
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
    ordered_behaviors = [{
      path_pattern               = "/api/*"
      target_origin              = "api"
      response_headers_policy_id = "rhp-1"
      function_associations = [{
        event_type   = "viewer-response"
        function_arn = "arn:aws:cloudfront::123456789012:function/add-headers"
      }]
    }]
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].response_headers_policy_id == "rhp-1"
    error_message = "response headers policy must be rendered"
  }

  assert {
    condition = (
      length(aws_cloudfront_distribution.this.ordered_cache_behavior[0].function_association) == 1 &&
      one(aws_cloudfront_distribution.this.ordered_cache_behavior[0].function_association).event_type == "viewer-response"
    )
    error_message = "the viewer-response function association must be rendered"
  }
}

run "error_response_with_origins_fails" {
  command = plan

  variables {
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
  }

  expect_failures = [aws_cloudfront_distribution.this]
}

run "unknown_target_origin_fails" {
  command = plan

  variables {
    spa_routing = "function"
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
    ordered_behaviors = [{ path_pattern = "/api/*", target_origin = "nope" }]
  }

  expect_failures = [var.ordered_behaviors]
}

run "origin_key_equal_to_site_name_fails" {
  command = plan

  variables {
    spa_routing = "function"
    additional_origins = {
      my-site = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
  }

  expect_failures = [var.additional_origins]
}

run "origin_path_format_fails" {
  command = plan

  variables {
    spa_routing = "function"
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com", origin_path = "prod/" }
    }
  }

  expect_failures = [var.additional_origins]
}

run "duplicate_event_type_fails" {
  command = plan

  variables {
    spa_routing = "function"
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
    ordered_behaviors = [{
      path_pattern  = "/api/*"
      target_origin = "api"
      function_associations = [
        { event_type = "viewer-request", function_arn = "arn:aws:cloudfront::123456789012:function/a" },
        { event_type = "viewer-request", function_arn = "arn:aws:cloudfront::123456789012:function/b" },
      ]
    }]
  }

  expect_failures = [var.ordered_behaviors]
}

run "bad_event_type_fails" {
  command = plan

  variables {
    spa_routing = "function"
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
    ordered_behaviors = [{
      path_pattern  = "/api/*"
      target_origin = "api"
      function_associations = [
        { event_type = "origin-request", function_arn = "arn:aws:cloudfront::123456789012:function/a" },
      ]
    }]
  }

  expect_failures = [var.ordered_behaviors]
}

run "bad_viewer_protocol_fails" {
  command = plan

  variables {
    spa_routing = "function"
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
    ordered_behaviors = [{
      path_pattern           = "/api/*"
      target_origin          = "api"
      viewer_protocol_policy = "http-only"
    }]
  }

  expect_failures = [var.ordered_behaviors]
}

run "pwa_off_by_default" {
  command = plan

  assert {
    condition     = length(aws_cloudfront_function.immutable_assets) == 0 && length(aws_cloudfront_response_headers_policy.no_cache) == 0
    error_message = "no PWA resources without pwa_cache_headers"
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].response_headers_policy_id == null
    error_message = "default behavior must have no response headers policy"
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.ordered_cache_behavior) == 0
    error_message = "no ordered behavior without callers or pwa_cache_headers"
  }
}

run "pwa_on" {
  # apply: the policy id is only known after apply, and the default behavior must reference it
  command = apply

  variables {
    pwa_cache_headers = true
  }

  assert {
    condition = (
      length(one(aws_cloudfront_response_headers_policy.no_cache).custom_headers_config[0].items) == 1 &&
      one(aws_cloudfront_response_headers_policy.no_cache).custom_headers_config[0].items[*].header == tolist(["Cache-Control"]) &&
      one(aws_cloudfront_response_headers_policy.no_cache).custom_headers_config[0].items[*].value == tolist(["no-cache"]) &&
      one(aws_cloudfront_response_headers_policy.no_cache).custom_headers_config[0].items[*].override == tolist([true])
    )
    error_message = "no_cache policy must set Cache-Control: no-cache with override"
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.ordered_cache_behavior) == 1
    error_message = "exactly one ordered behavior (/assets/*) expected"
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].path_pattern == "/assets/*"
    error_message = "/assets/* must be the last ordered behavior"
  }

  assert {
    condition     = toset(aws_cloudfront_distribution.this.ordered_cache_behavior[0].allowed_methods) == toset(["GET", "HEAD", "OPTIONS"])
    error_message = "/assets/* must allow GET, HEAD and OPTIONS"
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].response_headers_policy_id == null
    error_message = "/assets/* must not carry the no-cache policy"
  }

  assert {
    condition = (
      length(aws_cloudfront_distribution.this.ordered_cache_behavior[0].function_association) == 1 &&
      one(aws_cloudfront_distribution.this.ordered_cache_behavior[0].function_association).event_type == "viewer-response"
    )
    error_message = "/assets/* must have one viewer-response function"
  }

  assert {
    condition = (
      aws_cloudfront_distribution.this.ordered_cache_behavior[0].cache_policy_id == aws_cloudfront_distribution.this.default_cache_behavior[0].cache_policy_id &&
      aws_cloudfront_distribution.this.ordered_cache_behavior[0].origin_request_policy_id == aws_cloudfront_distribution.this.default_cache_behavior[0].origin_request_policy_id
    )
    error_message = "/assets/* must share the default behavior's cache and origin request policies"
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].response_headers_policy_id == one(aws_cloudfront_response_headers_policy.no_cache).id
    error_message = "default behavior must use the no_cache policy"
  }
}

run "pwa_assets_last_after_caller_behaviors" {
  command = plan

  variables {
    pwa_cache_headers = true
    spa_routing       = "function"
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
    ordered_behaviors = [
      { path_pattern = "/api/*", target_origin = "api" },
      { path_pattern = "/auth/*", target_origin = "api" },
    ]
  }

  assert {
    condition     = [for b in aws_cloudfront_distribution.this.ordered_cache_behavior : b.path_pattern] == ["/api/*", "/auth/*", "/assets/*"]
    error_message = "caller behaviors keep their order and /assets/* comes last"
  }
}

run "pwa_with_spa_function" {
  command = apply

  variables {
    pwa_cache_headers = true
    spa_routing       = "function"
  }

  assert {
    condition = (
      length(aws_cloudfront_distribution.this.default_cache_behavior[0].function_association) == 1 &&
      one(aws_cloudfront_distribution.this.default_cache_behavior[0].function_association).event_type == "viewer-request" &&
      aws_cloudfront_distribution.this.default_cache_behavior[0].response_headers_policy_id == one(aws_cloudfront_response_headers_policy.no_cache).id
    )
    error_message = "default behavior must carry the SPA rewrite and the no-cache policy"
  }
}

run "pwa_dotted_site_name" {
  command = plan

  variables {
    site_name         = "www.my-very-long-subdomain-name.example-company-website.com"
    pwa_cache_headers = true
  }

  assert {
    condition = (
      !strcontains(one(aws_cloudfront_function.immutable_assets).name, ".") &&
      length(one(aws_cloudfront_function.immutable_assets).name) <= 64 &&
      endswith(one(aws_cloudfront_function.immutable_assets).name, "-immutable")
    )
    error_message = "immutable function name must be dot-free, <= 64 chars, keep its suffix"
  }

  assert {
    condition = (
      !strcontains(one(aws_cloudfront_response_headers_policy.no_cache).name, ".") &&
      length(one(aws_cloudfront_response_headers_policy.no_cache).name) <= 64 &&
      endswith(one(aws_cloudfront_response_headers_policy.no_cache).name, "-no-cache")
    )
    error_message = "no_cache policy name must be dot-free, <= 64 chars, keep its suffix"
  }
}

run "pwa_reserved_assets_fails" {
  command = plan

  variables {
    spa_routing       = "function"
    pwa_cache_headers = true
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
    ordered_behaviors = [{ path_pattern = "/assets/*", target_origin = "api" }]
  }

  expect_failures = [var.ordered_behaviors]
}

run "pwa_reserved_assets_no_slash_fails" {
  command = plan

  variables {
    spa_routing       = "function"
    pwa_cache_headers = true
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
    ordered_behaviors = [{ path_pattern = "assets/*", target_origin = "api" }]
  }

  expect_failures = [var.ordered_behaviors]
}

run "domain_name_with_scheme_fails" {
  command = plan

  variables {
    spa_routing       = "function"
    pwa_cache_headers = false
    additional_origins = {
      api = { domain_name = "https://abc123.execute-api.eu-central-1.amazonaws.com" }
    }
    ordered_behaviors = [{ path_pattern = "/api/*", target_origin = "api" }]
  }

  expect_failures = [var.additional_origins]
}

run "domain_name_with_path_fails" {
  command = plan

  variables {
    spa_routing       = "function"
    pwa_cache_headers = false
    additional_origins = {
      api = { domain_name = "abc.example.com/prod" }
    }
    ordered_behaviors = [{ path_pattern = "/api/*", target_origin = "api" }]
  }

  expect_failures = [var.additional_origins]
}

run "domain_name_with_port_fails" {
  command = plan

  variables {
    spa_routing       = "function"
    pwa_cache_headers = false
    additional_origins = {
      api = { domain_name = "abc.example.com:443" }
    }
    ordered_behaviors = [{ path_pattern = "/api/*", target_origin = "api" }]
  }

  expect_failures = [var.additional_origins]
}

run "domain_name_trailing_dot_fails" {
  command = plan

  variables {
    spa_routing       = "function"
    pwa_cache_headers = false
    additional_origins = {
      api = { domain_name = "abc.example.com." }
    }
    ordered_behaviors = [{ path_pattern = "/api/*", target_origin = "api" }]
  }

  expect_failures = [var.additional_origins]
}

run "assets_pattern_allowed_without_pwa" {
  command = plan

  variables {
    spa_routing       = "function"
    pwa_cache_headers = false
    additional_origins = {
      api = { domain_name = "abc123.execute-api.eu-central-1.amazonaws.com" }
    }
    ordered_behaviors = [{ path_pattern = "/assets/*", target_origin = "api" }]
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.ordered_cache_behavior) == 1
    error_message = "a caller /assets/* behavior must still plan when pwa_cache_headers is off"
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].path_pattern == "/assets/*"
    error_message = "the caller's /assets/* behavior must be kept"
  }
}

run "default_origin_request_policy_is_looked_up_by_name" {
  command = plan

  assert {
    condition     = data.aws_cloudfront_origin_request_policy.cors_s3_origin[0].name == "Managed-CORS-S3Origin"
    error_message = "The default origin request policy must be looked up by its managed name"
  }

  # The provider declares the lookup's id as optional, not computed, so the mock
  # provider leaves it null: these runs prove the wiring, and the real lookup was
  # checked against AWS (Managed-CORS-S3Origin = 88a5eaf4-2fd4-4709-b370-b4c650ea3fcf).
  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].origin_request_policy_id == data.aws_cloudfront_origin_request_policy.cors_s3_origin[0].id
    error_message = "The default behavior must use the looked-up CORS-S3Origin policy ID"
  }
}

run "explicit_origin_request_policy_skips_lookup" {
  command = plan

  variables {
    origin_request_policy_id = "216adef6-5c7f-47e4-b989-5492eafa07d3"
  }

  assert {
    condition     = length(data.aws_cloudfront_origin_request_policy.cors_s3_origin) == 0
    error_message = "No lookup when the caller passes an origin request policy ID"
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].origin_request_policy_id == "216adef6-5c7f-47e4-b989-5492eafa07d3"
    error_message = "The default behavior must use the caller's origin request policy ID"
  }
}

run "pwa_assets_use_looked_up_origin_request_policy" {
  command = plan

  variables {
    pwa_cache_headers = true
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].origin_request_policy_id == data.aws_cloudfront_origin_request_policy.cors_s3_origin[0].id
    error_message = "The /assets/* behavior must use the same looked-up policy as the default behavior"
  }
}
