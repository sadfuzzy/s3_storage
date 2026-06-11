# Amazon S3 Protocol — How It Works vs. This API

## What Amazon S3 Is

Amazon Simple Storage Service (S3) is an object-storage HTTP API introduced in
2006. It is the de-facto standard for cloud blob storage. Dozens of services
implement the S3 protocol (MinIO, Cloudflare R2, DigitalOcean Spaces, Backblaze
B2, Wasabi), making it a widely portable interface.

An "object" in S3 is a named blob of arbitrary bytes stored inside a "bucket".
Objects are identified by a key (a string, typically a path-like name). S3
provides no POSIX filesystem semantics — there are no directories, no atomic
renames, no file locking.

---

## Core S3 Operations

| HTTP Method | S3 Operation | Description |
|-------------|-------------|-------------|
| `PUT /bucket/key` | PutObject | Upload an object |
| `GET /bucket/key` | GetObject | Download an object |
| `DELETE /bucket/key` | DeleteObject | Remove an object |
| `HEAD /bucket/key` | HeadObject | Metadata without body |
| `GET /bucket?list-type=2` | ListObjectsV2 | List objects in bucket |
| `POST /bucket/key?uploads` | CreateMultipartUpload | Begin large upload |

This API uses only PutObject and GetObject.

---

## AWS Signature Version 4 (SigV4)

Every S3 request must be authenticated. AWS does not use a simple API key in
a header — instead it requires a **cryptographic signature** built from the
request content, timestamp, and credentials.

### Why SigV4 exists

A plain token sent in a header (`Authorization: Bearer token`) can be replayed
by an eavesdropper. SigV4 binds the signature to:
- The exact HTTP method and URL
- All signed headers (including `x-amz-date`)
- A SHA-256 hash of the request body (`x-amz-content-sha256`)

A captured request cannot be replayed because the timestamp is embedded in the
signature and AWS rejects requests older than 15 minutes.

### SigV4 algorithm (step by step)

```
1. Build canonical request
   ─────────────────────────────────────────────
   HTTPMethod          (GET / PUT / ...)
   CanonicalURI        (URI-encoded path)
   CanonicalQueryString (sorted query params)
   CanonicalHeaders    (lowercase header:value\n for each signed header)
   SignedHeaders       (semicolon-separated lowercase header names)
   HexEncode(SHA256(body))

2. Build string to sign
   ─────────────────────────────────────────────
   "AWS4-HMAC-SHA256"
   DateTime (YYYYMMDDTHHMMSSZ)
   CredentialScope (YYYYMMDD/region/service/aws4_request)
   HexEncode(SHA256(canonical_request))

3. Derive signing key
   ─────────────────────────────────────────────
   kDate    = HMAC-SHA256("AWS4" + SecretKey, YYYYMMDD)
   kRegion  = HMAC-SHA256(kDate, region)
   kService = HMAC-SHA256(kRegion, service)     # "s3"
   kSigning = HMAC-SHA256(kService, "aws4_request")

4. Compute signature
   ─────────────────────────────────────────────
   signature = HMAC-SHA256(kSigning, string_to_sign) → hex

5. Build Authorization header
   ─────────────────────────────────────────────
   AWS4-HMAC-SHA256
     Credential=<AccessKeyId>/<scope>,
     SignedHeaders=<signed_headers>,
     Signature=<signature>
```

This project implements the full algorithm in `StorageBackends::S3#sign`
(private method, `app/services/storage_backends/s3.rb`) using only Ruby's
standard `openssl` and `digest` libraries.

---

## How This Rails API Compares to Native S3

### Similarities

| Aspect | Amazon S3 | This API |
|--------|-----------|---------|
| Object identifier | User-supplied key string | User-supplied UUID (`id`) |
| Binary transport | HTTP body (streaming) | JSON body, Base64-encoded |
| Authentication | SigV4 per-request | Static Bearer token |
| Metadata | Object tags, Content-Type, ETag | `size`, `storage_backend`, `created_at` |
| Multiple backends | Regions, storage classes | `local`, `database`, `ftp`, `s3` |
| Blob isolation | Buckets | All blobs in one namespace |

### Key differences

**1. Transport encoding**

S3 sends the raw binary bytes directly as the HTTP request/response body —
there is no encoding overhead. This API wraps binary data in JSON with
strict Base64 encoding, adding ~33 % overhead to every request and requiring
the entire payload to be held in memory while encoding/decoding.

*S3:*
```
PUT /mybucket/photo.jpg HTTP/1.1
Content-Length: 4096
<binary bytes>
```

*This API:*
```json
POST /v1/blobs
{ "id": "uuid", "data": "...<4096 bytes Base64-encoded as ~5461 chars>..." }
```

**2. Authentication model**

S3 uses per-request SigV4 signatures derived from the caller's access key pair.
Credentials can be scoped to specific buckets, objects, or operations via IAM
policies. This API uses a single shared Bearer token with no scoping — any
client with the token can read and write all blobs.

**3. Streaming**

S3 supports streaming uploads and downloads: the server starts writing to
storage before the full payload arrives, and starts sending a response before
the full object is read. This keeps memory usage constant regardless of object
size.

This API buffers the entire Base64-decoded payload in Ruby heap before writing
to the backend. A 100 MB file consumes ~133 MB of heap. Concurrent large
uploads will exhaust memory.

**4. Multipart uploads**

S3 splits large objects into parts (5 MB minimum, 5 GB maximum each, up to
10,000 parts). Each part is uploaded independently and combined server-side.
This allows resumable uploads, parallel uploads, and objects up to 5 TB.

This API has no multipart support.

**5. Lifecycle and consistency**

S3 provides strong read-after-write consistency, object versioning, lifecycle
policies (expiration, transition to Glacier), and cross-region replication.

This API provides none of these features. There is no DELETE endpoint, no
versioning, and no expiration.

**6. Presigned URLs**

S3 can generate short-lived signed URLs that allow unauthenticated access to a
specific object for a limited time. Useful for giving a browser direct access
to download a blob without proxying through the application server.

This API does not support presigned URLs. All access goes through the Rails
controller and requires a Bearer token.

---

## Why This API Uses the S3 Backend

When `STORAGE_BACKEND=s3`, this application becomes a thin proxy: it receives a
JSON/Base64 request from the client, decodes the binary, and forwards it to an
S3-compatible bucket using the native S3 protocol (SigV4-signed HTTP PUT/GET).

```
Client ──JSON/Base64──► Rails API ──SigV4 PUT──► S3 Bucket
Client ◄──JSON/Base64── Rails API ◄──binary──── S3 Bucket
```

The main reasons to use this indirection rather than letting clients talk to S3
directly:

1. **Unified API surface.** Clients use one consistent API regardless of whether
   the backend is a local disk, a database, an FTP server, or S3.
2. **Central authentication.** The S3 credentials are never exposed to clients.
3. **Metadata tracking.** Every blob is recorded in `blob_metadata`, giving a
   queryable index of what was stored, when, and where.
4. **Backend migration.** Switching from one storage backend to another requires
   only changing `STORAGE_BACKEND` — clients are unaffected.

---

## Viewing the S3 Implementation

The SigV4 signing code is in `app/services/storage_backends/s3.rb`, in the
private `sign` method (roughly 35 lines). It handles:

- `x-amz-date` header generation
- `x-amz-content-sha256` header (SHA-256 of the request body)
- Canonical request construction (sorted headers, sorted query params)
- Signing key derivation via HMAC-SHA256 chain
- `Authorization` header assembly

Zero third-party S3 libraries are used. The full signing chain is testable
in isolation via `spec/services/storage_backends/s3_spec.rb`.
