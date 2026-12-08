<!-- Edited by CLAUDE -->

# s3-static-site

Creates a static website hosting stack: private S3 bucket, CloudFront distribution with Origin Access Control, and optional custom domain with Route53. Supports SPA routing out of the box.

## Usage

```hcl
module "website" {
  source = "../../modules/s3-static-site"

  site_name = "my-app-website"

  tags = {
    Team = "frontend"
  }
}
```

After applying, upload your site content:

```bash
aws s3 sync ./dist s3://my-app-website
```

## Architecture

```
Client → CloudFront (HTTPS) → Origin Access Control → S3 (private)
                ↑
         Route53 A/AAAA-record (optional)
```

- The S3 bucket has **all public access blocked**. Content is served exclusively through CloudFront.
- **Origin Access Control (OAC)** is the modern, AWS-recommended method for securing S3 origins (replaces legacy OAI).
- The bucket policy only allows `s3:GetObject` from the specific CloudFront distribution.

## Inputs

### Required

| Name | Type | Description |
|------|------|-------------|
| `site_name` | `string` | Name for the static site. Used as the S3 bucket name and CloudFront OAC name. Must be globally unique (S3 bucket naming rules). |

### Optional: Content

| Name | Type | Default | Description |
|------|------|---------|-------------|
| `index_document` | `string` | `"index.html"` | The default document served at the root path. Also used as the SPA fallback page. |
| `spa_routing` | `string` | `"error_response"` | How client-side routes reach the index document. `"error_response"` maps 403 errors (missing S3 keys) to the index document with HTTP 200, distribution-wide. `"function"` rewrites extensionless paths on the default behavior with a CloudFront Function and keeps real 403s. `"none"` does neither, for multi-page sites. |
| `pwa_cache_headers` | `bool` | `false` | PWA cache rule. The default behavior (app shell: `index.html`, `sw.js`, manifest) gets `Cache-Control: no-cache` so it always revalidates. `/assets/*` (content-hashed files) gets a one-year `immutable` header, added by a CloudFront Function on successful responses only, so a transient S3 403 is never cached for a year. The path pattern `/assets/*` is reserved when this is `true`: `ordered_behaviors` must not contain it (leading `/` optional). Caller behaviors are evaluated before the module's own `/assets/*` behavior, so a broader pattern that matches `/assets/...` paths (for example `/*`) takes precedence and those assets lose the immutable header. |

### Optional: CloudFront

| Name | Type | Default | Description |
|------|------|---------|-------------|
| `cache_policy_id` | `string` | `"658327ea-f89d-4fab-a63d-7e88639e58f6"` | CloudFront cache policy ID. Defaults to the AWS managed **CachingOptimized** policy (gzip/brotli compression, query string forwarding). Other common managed policies: `"4135ea2d-6df8-44a3-9df3-4b5a84be39ad"` (CachingDisabled), `"b2884449-e4de-46a7-ac36-70bc7f1ddd6d"` (CachingOptimizedForUncompressedObjects). |
| `origin_request_policy_id` | `string` | `null` | CloudFront origin request policy ID for the default and `/assets/*` behaviors. When `null`, the module looks up the AWS managed **CORS-S3Origin** policy by its name, `Managed-CORS-S3Origin` (ID `88a5eaf4-2fd4-4709-b370-b4c650ea3fcf`), so no hard-coded ID can be mistyped. That policy forwards the `Origin`, `Access-Control-Request-Headers` and `Access-Control-Request-Method` headers to S3, which is needed for cross-origin requests (fonts, API calls from subdomains). Other common managed policies: `"216adef6-5c7f-47e4-b989-5492eafa07d3"` (AllViewer). |
| `is_ipv6_enabled` | `bool` | `true` | Enable IPv6 on the distribution. When `false`, the AAAA alias record is not created either. |
| `price_class` | `string` | `"PriceClass_100"` | CloudFront price class determining which edge locations are used. Possible values: `"PriceClass_100"` (US, Canada, Europe — cheapest), `"PriceClass_200"` (adds Asia, Middle East, Africa), `"PriceClass_All"` (all edge locations globally — most expensive). |

### Optional: Additional origins

| Name | Type | Default | Description |
|------|------|---------|-------------|
| `additional_origins` | `map(object)` | `{}` | Extra HTTPS origins (for example an API Gateway endpoint), keyed by origin id. Each has `domain_name` (a bare host name: no scheme, path, port or trailing dot; with `lambda-trigger-apigw` use its `api_domain_name` output) and optional `origin_path` (empty, or starts with `/` and no trailing `/`). Connection settings are fixed: https-only, TLSv1.2, 30 s read timeout. Keys must differ from `site_name`. |
| `ordered_behaviors` | `list(object)` | `[]` | Cache behaviors routing a `path_pattern` to a `target_origin` (a key of `additional_origins`), evaluated in order. Optional fields: `allowed_methods`, `cache_policy_id`, `origin_request_policy_id`, `viewer_protocol_policy` (`redirect-to-https`), `response_headers_policy_id`, `function_associations` (`viewer-request` / `viewer-response`, one per event type). The path pattern `/assets/*` is reserved when `pwa_cache_headers = true`, and a broader pattern that matches `/assets/...` shadows the module's immutable header (see `pwa_cache_headers`). |

Defaults of `ordered_behaviors` suit an API Gateway origin:

- `cache_policy_id` = `4135ea2d-6df8-44a3-9df3-4b5a84be39ad` (managed **CachingDisabled**): API responses are dynamic and must not be cached.
- `origin_request_policy_id` = `b689b0a8-53d0-40ab-baf2-68738e2966ac` (managed **AllViewerExceptHostHeader**): forwards all viewer headers (including `Authorization`) but not `Host`, because API Gateway rejects requests whose `Host` is the CloudFront domain.
- `allowed_methods` = all seven methods, so writes reach the API.

**Precondition:** `spa_routing = "error_response"` is rejected when `additional_origins` is non-empty. The custom error response is distribution-wide and would rewrite API 403 errors (for example authorization failures) into the index page. Use `"function"` or `"none"`.

Example with an `/api/*` origin:

```hcl
module "website" {
  source = "../../modules/s3-static-site"

  site_name         = "my-app-website"
  spa_routing       = "function"
  pwa_cache_headers = true

  additional_origins = {
    api = {
      domain_name = module.api.api_domain_name
      origin_path = module.api.stage_path
    }
  }

  ordered_behaviors = [
    { path_pattern = "/api/*", target_origin = "api" },
  ]
}
```

See [`examples/static-site-with-api`](../../examples/static-site-with-api/) for the full setup.

### Optional: Custom Domain

| Name | Type | Default | Description |
|------|------|---------|-------------|
| `custom_domain` | `object` | `null` | Custom domain configuration. When `null` (default), the site is served via the CloudFront `*.cloudfront.net` domain. When provided, all fields are required. |

**`custom_domain` object fields:**

| Field | Type | Description |
|-------|------|-------------|
| `domain_name` | `string` | The custom domain name (e.g. `www.example.com`). A Route53 A-record alias is created pointing to the CloudFront distribution. |
| `hosted_zone_id` | `string` | Route53 hosted zone ID for the domain. |
| `certificate_arn` | `string` | ARN of an ACM certificate covering the domain name. **IMPORTANT: The certificate MUST be in the `us-east-1` region** — this is a CloudFront requirement regardless of where other resources are deployed. The certificate must already exist (BYO). |

### Optional: Tags

| Name | Type | Default | Description |
|------|------|---------|-------------|
| `tags` | `map(string)` | `{}` | Map of tags applied to all resources (S3 bucket, CloudFront distribution). |

## Outputs

| Name | Description |
|------|-------------|
| `bucket_name` | Name of the S3 bucket. Use this for `aws s3 sync` commands. |
| `bucket_arn` | ARN of the S3 bucket. |
| `distribution_id` | ID of the CloudFront distribution. Use this for cache invalidation: `aws cloudfront create-invalidation --distribution-id <id> --paths "/*"`. |
| `distribution_domain_name` | CloudFront domain name (`*.cloudfront.net`). |
| `site_url` | Full URL of the site. Returns `https://<custom_domain>` if configured, otherwise `https://<cloudfront_domain>`. |
