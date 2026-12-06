# v2.1.0: catch three misconfigurations at plan time (design)

A minor release that closes three gaps the v2.0.0 review found. In each case a
misconfiguration passes `terraform plan` and only fails at apply, or fails silently.
Callers with a correct configuration see no plan change.

## Intent

v2.0.0 lets `s3-static-site` front an API Gateway origin (`outing`'s setup). Three cases
still slip through:

1. With `pwa_cache_headers = true` the module owns `/assets/*`, but a caller behavior on
   the same pattern passes plan and then fails at apply. CloudFront requires unique path
   patterns.
2. `additional_origins[*].domain_name` must be a bare host. The natural input,
   `lambda-trigger-apigw`'s `api_endpoint`, is a URL (`https://…`), so passing it as-is
   only fails at apply.
3. To wire the two modules, callers strip `https://` from `api_endpoint` themselves. For
   a named stage, they must also know to set `origin_path = "/<stage>"`, and nothing tells
   them.

## Goals

- Cases 1 and 2 fail at plan time, with a message that names the input and the fix.
- `lambda-trigger-apigw` exposes the values a CloudFront origin needs, so callers do no
  string handling across the module boundary.

## Non-goals

- Detecting every caller pattern that can shadow `/assets/*`. CloudFront wildcard
  precedence can't be checked reliably at plan time, for example `*.js` listed earlier.
  It is documented instead (see below).
- Any change to `lambda-trigger-apigw`'s inputs or resources.

## Anti-goals

- Any plan diff, or any new error, for a caller whose v2.0.0 configuration is valid.
  Outputs and validations only. Every rejected input would have failed at apply anyway.

## Approaches

1. **Variable validations in `s3-static-site` and plain outputs in
   `lambda-trigger-apigw` (chosen).** The module already checks `target_origin` in the
   `ordered_behaviors` validation, which references another variable (allowed from
   Terraform 1.9; modules require >= 1.10). The new checks sit next to it.
2. **Preconditions on `aws_cloudfront_distribution.this`.** Rejected: this would split
   input checks between two places for no gain. Preconditions are kept for checks about
   the resulting resource.
3. **Accept a URL in `domain_name` and strip the scheme inside the module.** Rejected: it
   hides a wrong input instead of rejecting it, and the new outputs make the right input
   easy to pass.

The owner asked for fixes 1 to 3 as proposed.

## Design

### 1. `/assets/*` is reserved when `pwa_cache_headers = true` (s3-static-site)

- A new validation on `var.ordered_behaviors` rejects any entry whose `path_pattern`,
  after removing one leading `/`, equals `assets/*`, but only when
  `var.pwa_cache_headers` is `true`. CloudFront treats the leading `/` as implied, so
  `/assets/*` and `assets/*` are the same pattern.
  - The message names `ordered_behaviors`, `/assets/*` and `pwa_cache_headers`.
  - It tells the caller to drop the entry or turn `pwa_cache_headers` off.
- With `pwa_cache_headers = false`, a caller `/assets/*` behavior stays allowed. Nothing
  changes there.
- The `ordered_behaviors` description adds:
  - with `pwa_cache_headers = true`, `/assets/*` is reserved
  - caller behaviors are evaluated before it, so a broader pattern that matches
    `/assets/...` paths takes precedence and those assets lose the immutable header
- The comment above the module's `/assets/*` behavior in `cloudfront.tf` currently says
  the asset paths never overlap the caller's patterns. Change it to say the exact pattern
  is rejected by validation, and that broader patterns are documented in the variable
  description.

### 2. `additional_origins[*].domain_name` is a bare host name (s3-static-site)

- A new validation on `var.additional_origins` requires each `domain_name` to match
  `^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$`. That is letters, digits, `.` and `-`, not
  starting or ending with `.` or `-`. This rejects a scheme (`https://…`), a path (`/…`),
  a port (`:443`) and a trailing slash.
- The message names `domain_name`, gives an example host, and points to
  `lambda-trigger-apigw`'s `api_domain_name` output.
- A value that is unknown at plan time (for example a module output) is not checked
  until it is known. That is standard Terraform behavior, and accepted.

### 3. CloudFront-ready outputs (lambda-trigger-apigw)

Two new outputs in `modules/lambda-trigger-apigw/outputs.tf`:

| Output | Value | Purpose |
|---|---|---|
| `api_domain_name` | `aws_apigatewayv2_api.this.api_endpoint` without its leading `https://` (`trimprefix`) | `domain_name` of a CloudFront origin |
| `stage_path` | `""` when `var.stage_name == "$default"`, otherwise `"/${var.stage_name}"` | `origin_path` of a CloudFront origin |

The output descriptions say that these address the default `execute-api` endpoint, so
`disable_execute_api_endpoint` must be `false` for CloudFront to reach it.

### Example

`examples/static-site-with-api/main.tf` wires `domain_name = module.api.api_domain_name`
and `origin_path = module.api.stage_path`, replacing the `replace(..., "https://", "")`
expression.

## Testing

- `s3-static-site` (`tests/main.tftest.hcl`, offline with `mock_provider`):
  - `/assets/*` with `pwa_cache_headers = true` → `expect_failures = [var.ordered_behaviors]`
  - `assets/*` with `pwa_cache_headers = true` → same
  - `/assets/*` with `pwa_cache_headers = false` → plan succeeds, behavior rendered
  - `domain_name = "https://abc123.execute-api.eu-central-1.amazonaws.com"` →
    `expect_failures = [var.additional_origins]`
  - a `domain_name` with a path (`abc.example.com/prod`) and one with a port
    (`abc.example.com:443`) → same
  - all existing runs still pass. Their fixtures use bare hosts.
- `lambda-trigger-apigw` (a new `tests/outputs.tftest.hcl`, mocked, `command = apply`
  with `override_resource` giving `api_endpoint = "https://abc123.execute-api.eu-central-1.amazonaws.com"`):
  - default stage → `api_domain_name == "abc123.execute-api.eu-central-1.amazonaws.com"`
    and `stage_path == ""`
  - `stage_name = "prod"` → `stage_path == "/prod"`
- Plus the existing checks: `terraform fmt -check -recursive`, `validate` on both
  modules and both static-site examples, both `terraform test` suites, and the Node
  function tests.

## Documentation

- `modules/s3-static-site/README.md`: the reserved `/assets/*`, the shadowing note and
  the `domain_name` rule. The `/api/*` usage example uses the new outputs.
- `modules/lambda-trigger-apigw/README.md`: the two outputs. The usage `ref` becomes
  `v2.1.0`.
- `docs/superpowers/specs/2026-05-03-s3-static-site-design.md` and
  `docs/superpowers/specs/2026-05-03-lambda-trigger-apigw-design.md`: describe the
  current state.

## Release

After the build is merged on `main`, tag `v2.1.0` (lightweight, as before). Pushing is
the owner's action.

## Left to the builder

- Exact wording of the validation messages and output descriptions, within the rules
  above.
- Whether the `assets/*` comparison uses `trimprefix` or a regex.
