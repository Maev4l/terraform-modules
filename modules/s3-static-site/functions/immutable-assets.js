// Marks successful asset responses as cacheable for a year. Only 2xx responses get
// the header: during a deploy S3 can answer 403 for a hashed file that is not
// uploaded yet, and a year-long header on that error would pin it in the browser
// under a URL that never changes.
function handler(event) {
  var response = event.response;

  if (response.statusCode >= 200 && response.statusCode < 300) {
    response.headers["cache-control"] = {
      value: "public, max-age=31536000, immutable",
    };
  }

  return response;
}
