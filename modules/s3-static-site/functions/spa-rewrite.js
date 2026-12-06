// Rewrites client-side routes to the index document so the SPA router can handle
// them. Requests whose last segment has a dot (sw.js, hashed assets, manifest) are
// real files and must reach S3 untouched. No template literals: Terraform would
// try to interpolate them.
function handler(event) {
  var request = event.request;
  var segments = request.uri.split("/");
  var last = segments[segments.length - 1];

  if (last.indexOf(".") === -1) {
    request.uri = "/${index_document}";
  }

  return request;
}
