# v2.0.0: s3-static-site extra origins and SPA routing, lambda-trigger-apigw throttling (design)

Extends two modules and releases them together as **v2.0.0**, a major release because
`s3-static-site` gets breaking changes.

- `s3-static-site`:
  - additional custom HTTPS origins, each with its own path-based behavior
  - CloudFront Function associations
  - response headers policies
  - a built-in PWA cache-header switch
  - a SPA routing mode that uses no custom error responses
  - IPv6 enabled on the distribution
- `lambda-trigger-apigw`: optional stage throttling.

## Intent

The `outing` project serves a PWA and its HTTP API behind one CloudFront distribution and
one domain: `/api/*` goes to API Gateway, everything else goes to S3. Today the module
cannot do this. It has only the S3 origin. Its SPA mode is a distribution-wide custom error
response that turns every 403 into `index.html` with status 200, so a real 403 from the API
would reach the browser as a 200 HTML page. Outing also needs the PWA cache-header rule
(app shell always revalidates, content-hashed assets are immutable), which is the same in
every PWA the owner builds. Outing's API needs throttling (burst 20, rate 10 per second).

## Goals

- One distribution can front S3 (default behavior) plus any number of custom HTTPS origins,
  routed by path pattern.
- SPA deep links work without rewriting other origins' errors.
- The PWA cache-header rule is one boolean switch.
- AAAA records created by the module actually resolve.
- HTTP API stage throttling is one optional input.

## Non-goals

- Lambda function URL origins with Origin Access Control, or any origin type other than
  S3-with-OAC (default) and custom HTTPS. Nothing needs them yet.
- Lambda@Edge associations. Only CloudFront Functions.
- Caller-supplied function associations or a caller-supplied response headers policy on
  the **default** behavior. The default behavior only gets the module's built-in SPA
  function and PWA policy. Callers attach their own functions and policies to ordered
  behaviors.
- Per-route throttling on the HTTP API. Only stage-wide default route settings.
- Backward compatibility for `s3-static-site` callers: this is v2.0.0 (see "Breaking
  changes").

## Anti-goals

- A plan for an existing `s3-static-site` caller that replaces the distribution, the
  bucket or the DNS records. The v2 upgrade must be in-place updates only.
- A `lambda-trigger-apigw` caller who doesn't set `throttling` seeing any plan diff.
- API responses from an additional origin being rewritten into `index.html`.
- An error response for a hashed asset reaching the browser with a long-lived cache
  header.

## Approaches

1. **Extend both modules in place with typed inputs and module-supplied defaults (chosen).**
   Callers pass a few fields per origin and behavior. The module fills in the API Gateway
   defaults (no caching, no viewer `Host` header, HTTPS only) and validates the input.
2. **A new CloudFront module for sites with several origins.** Rejected: it would copy the
   S3 bucket, OAC, bucket policy and domain setup that `s3-static-site` already owns.
3. **Pass-through inputs typed `any`, copied into raw `origin` and
   `ordered_cache_behavior` blocks.** Rejected: callers lose validation and the API Gateway
   defaults, which are the module's value.

For SPA routing, a viewer-request **CloudFront Function** was chosen. It is cheaper and
faster than Lambda@Edge, and needs no IAM role in `us-east-1`. S3 website-endpoint routing
rules were rejected because they need a public bucket and drop OAC.

The owner picked approach 1.

## Breaking changes (s3-static-site, v2.0.0)

| Change | Before | After | Caller action |
|---|---|---|---|
| `spa_mode` removed | `spa_mode = true \| false` | `spa_routing = "error_response" \| "function" \| "none"`, default `"error_response"` | `spa_mode = false` → `spa_routing = "none"`. `spa_mode = true` or unset → nothing (or `"function"` to opt in) |
| `error_document` removed | declared, never wired into any resource | gone | delete the argument |
| `is_ipv6_enabled` added, default `true` | IPv6 off: the provider sends `false` when unset, so the module's AAAA records resolved to no address | IPv6 on | none. Plan shows an in-place update of the distribution |

`lambda-trigger-apigw` has no breaking change: its new input is optional and defaults to
`null`.

## s3-static-site design

### Origins

- **Default origin**: the existing S3 bucket with OAC. Unchanged, still the target of the
  default cache behavior.
- **`additional_origins`**, a new variable:

  ```hcl
  variable "additional_origins" {
    type = map(object({
      domain_name = string               # e.g. "abc123.execute-api.eu-central-1.amazonaws.com"
      origin_path = optional(string, "") # e.g. "/prod" for a named API stage
    }))
    default = {}
  }
  ```

  Each entry becomes one `origin` block with `origin_id = <map key>` and a
  `custom_origin_config` with fixed values. They are not configurable: nothing needs other
  values.

  | Setting | Value | Why |
  |---|---|---|
  | `origin_protocol_policy` | `https-only` | API Gateway and modern origins serve HTTPS only |
  | `http_port` | `80` | required by the provider, unused with `https-only` |
  | `https_port` | `443` | |
  | `origin_ssl_protocols` | `["TLSv1.2"]` | |
  | `origin_read_timeout` | `30` | an HTTP API stops at 30 s anyway |

  Validation: no key may equal `var.site_name`, because the S3 origin uses the bucket id
  (`site_name`) as its `origin_id`. Origin ids must be unique.

### Ordered behaviors

A new variable `ordered_behaviors`, a list kept in the given order:

```hcl
variable "ordered_behaviors" {
  type = list(object({
    path_pattern               = string # e.g. "/api/*"
    target_origin              = string # a key of additional_origins
    allowed_methods            = optional(list(string), ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"])
    cache_policy_id            = optional(string, "4135ea2d-6df8-44a3-9df3-4b5a84be39ad") # CachingDisabled
    origin_request_policy_id   = optional(string, "b689b0a8-53d0-40ab-baf2-68738e2966ac") # AllViewerExceptHostHeader
    viewer_protocol_policy     = optional(string, "redirect-to-https")
    response_headers_policy_id = optional(string)
    function_associations = optional(list(object({
      event_type   = string # "viewer-request" | "viewer-response"
      function_arn = string
    })), [])
  }))
  default = []
}
```

- Each entry becomes one `ordered_cache_behavior`, in list order, with
  `cached_methods = ["GET", "HEAD"]` and `compress = true`.
- The defaults suit an API Gateway origin. `AllViewerExceptHostHeader` is required there:
  API Gateway rejects requests whose `Host` header is the distribution's domain. AWS
  recommends it for API Gateway origins.
- Validations:
  - `target_origin` must be a key of `additional_origins`. A precondition on the
    distribution checks this because it spans two variables. Routing an ordered behavior
    to S3 is not supported: the default behavior already covers S3.
  - `event_type` must be `viewer-request` or `viewer-response`, at most one of each per
    behavior. That is a CloudFront limit.
  - `viewer_protocol_policy` must be `allow-all`, `https-only` or `redirect-to-https`.

### SPA routing

`spa_routing` (string, default `"error_response"`, validated to the three values):

- **`"error_response"`**: today's behavior. One `custom_error_response` maps 403 to
  `/${var.index_document}` with status 200 and `error_caching_min_ttl = 0`.
- **`"function"`**: the module creates an `aws_cloudfront_function` (`runtime =
  "cloudfront-js-2.0"`, `publish = true`) and associates it as `viewer-request` on the
  **default behavior only**. The function rewrites the request URI to
  `/${var.index_document}` when the last path segment contains no `.`, so `/trips/42`
  serves `index.html` and `/assets/app.3f9a.js` or `/sw.js` are fetched as-is. The
  `index_document` value is interpolated into the function code. No custom error response
  is created. A missing file then returns S3's real 403.
- **`"none"`**: neither.

**Precondition**: `spa_routing = "error_response"` combined with a non-empty
`additional_origins` fails the plan, with a message telling the caller to use
`"function"` or `"none"`. A custom error response applies to the whole distribution, so
it would rewrite the additional origins' errors too. Because `"error_response"` is the
default, a caller who adds an origin must pick a routing mode explicitly. That is
intended.

### PWA cache headers

`pwa_cache_headers` (bool, default `false`). When `true`, it applies the owner's
CloudFront PWA rule:

- An `aws_cloudfront_response_headers_policy` "no-cache" with one custom header,
  `Cache-Control: no-cache`, `override = true`, attached to the **default behavior**. Every
  stable-named app-shell file (`index.html`, `sw.js`, `registerSW.js`, `*.webmanifest`,
  `workbox-*.js`) is served by the default behavior, so it always revalidates. No
  separate `/sw.js` behavior is needed.
- An `aws_cloudfront_function` "immutable" (`cloudfront-js-2.0`, `publish = true`),
  associated as **`viewer-response`**. It sets
  `Cache-Control: public, max-age=31536000, immutable` only when the response status is
  2xx. Other responses pass through unchanged.
  - Why a function and not a response headers policy: AWS documents that a policy's
    custom headers are added "to every response that it returns to viewers"
    ([Understand response headers policies](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/understanding-response-headers-policies.html)),
    errors included.
  - What that would break: during a deploy, a browser can fetch the new `index.html`
    (`no-cache`) before its hashed asset is uploaded. S3's 403 would then carry the
    one-year `immutable` header. The browser would keep that error for a year under a URL
    that never changes.
  - The owner chose the function over documenting an upload order. It costs one function
    invocation per asset request.
- An `/assets/*` ordered behavior targeting the **S3 origin**, appended **after** all of
  `ordered_behaviors`, with that function as its only association. It also uses the
  default behavior's `cache_policy_id`, `origin_request_policy_id`, methods (`GET`,
  `HEAD`, `OPTIONS`) and `redirect-to-https`, and no response headers policy. No
  viewer-request function is needed: asset paths have extensions.
  - Why last: the patterns don't overlap, so precedence doesn't matter.
  - The provider matches `ordered_cache_behavior` blocks by position, so appending keeps
    caller-defined behaviors stable in the plan.

The response header affects browsers only, not CloudFront's own edge TTL. Invalidating
`/*` on each deploy stays the caller's job, as today.

### IPv6

`is_ipv6_enabled` (bool, default `true`) is set on the distribution. Before v2 it was
unset, which the provider sends as `false`. CloudFront then answers IPv6 lookups with no
address, so the module's existing AAAA alias record was useless.

### Resource names

The two CloudFront Functions and the response headers policy are named from `site_name`
(e.g. `<site>-spa-rewrite`, `<site>-immutable` and `<site>-no-cache`). Bucket names may
contain `.`, which those resource names reject, so the module replaces `.` with `-`
before using it in these names. Names are capped at 64 characters, CloudFront's limit
for these resources: truncate, but keep the suffix.

### Outputs

No outputs change. Adding `spa_function_arn` is not needed.

## lambda-trigger-apigw design

New variable:

```hcl
variable "throttling" {
  description = "Stage-wide throttling for all routes. Null (default) sets none, so only account-level limits apply. Changing it back to null later does not remove limits already applied: set higher values instead."
  type = object({
    burst_limit = number # whole requests
    rate_limit  = number # requests per second
  })
  default = null
}
```

- When set, `aws_apigatewayv2_stage.this` gets a `default_route_settings` block with
  `throttling_burst_limit` and `throttling_rate_limit`.
- When `null`, the module emits no block at all: zero plan diff for existing callers. Use a
  `dynamic` block, not a block with null attributes.
- Known trade-off, accepted: as far as we know (from memory of the provider, not checked
  against its docs), the provider shows no diff when `default_route_settings` is missing
  from the config. So a caller who sets `throttling` and later sets it back to `null`
  keeps the old limits on the stage. The zero-diff rule for existing callers wins. The
  variable description and the README say so, and tell callers to set higher values to
  loosen the limits.
- Validation: both values are greater than 0, and `burst_limit` is a whole number.
- Outing passes `{ burst_limit = 20, rate_limit = 10 }` with the existing
  `disable_execute_api_endpoint = false`, so CloudFront can use the API's default
  `execute-api` address as its origin. No custom domain is needed on the API.

## Documentation and examples

- `modules/s3-static-site/README.md`:
  - the new inputs, with the managed policy IDs and why they are the defaults
  - the precondition
  - an example with an `/api/*` origin
- `modules/lambda-trigger-apigw/README.md`: the `throttling` input. Bump the usage `ref`
  to `v2.0.0`.
- Root `README.md`: an "Upgrading to v2" section with the breaking-changes table above.
  Mention extra origins in the s3-static-site row.
- `examples/static-site/main.tf`: replace the `spa_mode` comment with `spa_routing`.
- A new example `examples/static-site-with-api/`: a site with `spa_routing = "function"`,
  `pwa_cache_headers = true` and an `/api/*` behavior to an API Gateway origin, fed by a
  `lambda-trigger-apigw` module with `throttling` and `disable_execute_api_endpoint =
  false`. Add it to the root README's examples table.
- `docs/superpowers/specs/2026-05-03-s3-static-site-design.md` and
  `docs/superpowers/specs/2026-05-03-lambda-trigger-apigw-design.md`: update to describe
  the current state, so they stay the per-module reference.

## Testing

- `terraform fmt -check -recursive` over `modules/` and `examples/`.
- `terraform validate` on both modules, on `examples/static-site/` and on the new
  `examples/static-site-with-api/`.
- Negative checks (`terraform plan` with stub inputs, or `terraform validate` where the
  check is a variable validation):
  - `spa_routing = "error_response"` + `additional_origins` fails
  - an unknown `target_origin` fails
  - an invalid `spa_routing` value fails
- Run both CloudFront Functions' code against sample events: `/trips/42` is rewritten,
  `/sw.js` is not, a 200 gets `immutable` and a 403 does not. Use `aws cloudfront
  test-function` after publishing in a sandbox account, or a local Node check of the same
  `handler` code.
- The repo has no `.tftest.hcl` suite today. Adding `terraform test` files with `mock_provider`
  for the checks above is left to the builder: optional, not required.

## Release

After the build is merged on `main`, create the tag `v2.0.0` on that commit. Lightweight
tags, as for `v1.8.x`. Pushing `main` and the tag is the owner's action.

## Left to the builder

- Exact Terraform names of the locals and the resource labels.
- Exact wording of validation and precondition messages, as long as each names the
  offending input and the fix.
- Whether the `target_origin` check is a variable validation (Terraform >= 1.9 allows
  cross-variable references, and modules require >= 1.10) or a precondition.
