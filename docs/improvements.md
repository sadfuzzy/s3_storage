# Production Improvements

Areas where the current implementation is intentionally minimal ("keep it simple")
and what a production system would do differently.

---

## 1. Sharding & Storage Layout

### Current

Two-level directory sharding for the local backend only:
```
$LOCAL_STORAGE_PATH/hex[0..1]/hex[2..3]/uuid.bin
# 65,536 buckets → ~152 files/dir at 10M blobs
```

### Improvements

**Deeper sharding for very large datasets**

At 100M+ blobs, even 65,536 buckets give ~1,500 files per directory.
Add a third level:
```
hex[0..1]/hex[2..3]/hex[4..5]/uuid.bin
# 16,777,216 buckets → ~6 files/dir at 100M blobs
```

**Content-addressable storage (CAS)**

Store blobs keyed by SHA-256 of content, not by client UUID:
```
$BASE/ab/cd/ef/abcdef123...sha256hash
```
Benefits:
- Automatic deduplication — identical files stored once
- Integrity verification on read (re-hash and compare)
- Immutable storage — SHA-256 of content never changes

The UUID mapping table maps `client_id → content_hash` allowing
multiple logical IDs to point to the same physical blob.

**S3 bucket-per-region layout**

Single bucket serving all regions has high latency for geographically
distributed clients. Partition by region:
```
EU users  → s3-eu.moyasar.com   (eu-west-1 bucket)
US users  → s3-us.moyasar.com   (us-east-1 bucket)
APAC users → s3-ap.moyasar.com  (ap-southeast-1 bucket)
```

Store `storage_region` alongside `storage_backend` in `blob_metadata`.
`BlobService#retrieve` selects the regional endpoint from metadata.

---

## 2. Region-Based & Multi-Region Storage

### Current

Single `S3_ENDPOINT` env var — one region, one bucket.

### Improvements

**Active-active multi-region**

Upload to the nearest region, replicate asynchronously to others:
1. Client uploads → primary region (low latency write)
2. Background job replicates to secondary regions
3. Download resolves to nearest region with the blob

Requires:
- `blob_metadata.storage_region` column
- Replication status tracking (`replicated_regions: jsonb`)
- Region-aware DNS (Route 53 latency routing, Cloudflare)

**Cross-region replication for S3**

Enable S3 Cross-Region Replication (CRR) at the AWS level — zero application
code change. Adds ~15 min propagation lag. Sufficient for disaster recovery,
not for active-active low-latency reads.

**Tiered storage**

Hot tier (frequent access) → S3 Standard  
Warm tier (infrequent access, 30+ days) → S3 Standard-IA (40% cheaper)  
Cold tier (archive, 90+ days) → S3 Glacier (80% cheaper)

Implement with an S3 Lifecycle Policy (zero app code change) or with an
explicit `tier_transition` background job that calls `CopyObject` with a new
`StorageClass`.

---

## 3. Reverse Proxy Setup

### Current

Rails app bound to `127.0.0.1:3000`. No TLS, no rate limiting, no request
buffering.

### Improvements

**nginx in front of Puma**

```nginx
upstream rails_app {
  server 127.0.0.1:3000;
  keepalive 32;               # persistent connections to Puma
}

server {
  listen 443 ssl http2;
  server_name drive.example.com;

  ssl_certificate     /etc/ssl/certs/drive.crt;
  ssl_certificate_key /etc/ssl/private/drive.key;
  ssl_protocols       TLSv1.2 TLSv1.3;
  ssl_ciphers         ECDHE-ECDSA-AES128-GCM-SHA256:...;

  # Buffer full request body before passing to Rails
  # Prevents slow-upload attacks from holding a Puma thread
  client_body_buffer_size 10m;
  client_max_body_size    100m;

  # Rate limiting: 10 req/s per IP, burst 20
  limit_req_zone $binary_remote_addr zone=api:10m rate=10r/s;
  limit_req      zone=api burst=20 nodelay;

  location /v1/ {
    proxy_pass         http://rails_app;
    proxy_http_version 1.1;
    proxy_set_header   Connection "";          # enable keepalive to upstream
    proxy_set_header   Host $host;
    proxy_set_header   X-Real-IP $remote_addr;
    proxy_set_header   X-Forwarded-Proto https;
    proxy_read_timeout 120s;
  }

  location /up {
    proxy_pass http://rails_app;
    access_log off;            # suppress health check noise from logs
  }
}
```

**Key nginx benefits over bare Puma:**
- TLS termination (Puma handles only plaintext internally)
- Request buffering — nginx holds the full request body before forwarding,
  so a slow client ties up nginx's event loop (cheap) not a Puma thread (expensive)
- Rate limiting at the network edge before Ruby is involved
- Access logging, gzip compression, static file serving

**Caddy alternative**

Caddy auto-provisions Let's Encrypt TLS with zero cert management:
```
drive.example.com {
  reverse_proxy localhost:3000
  rate_limit {
    zone api 10r/s
  }
}
```

---

## 4. Latency Improvements

### Current

- JSON+Base64 encoding adds ~33% payload overhead and requires full buffering
- New TCP connection per S3 request (`Net::HTTP.start` each time)
- No CDN or edge caching
- GC.start as a hint only — no control over GC pause timing

### Improvements

**Move to `multipart/form-data` for large uploads**

JSON+Base64 is appropriate for small payloads (< 1 MB). For large files,
switch to multipart streaming:

```ruby
# Controller — streaming read, no full-body buffer
def create
  id   = params.require(:id)
  file = params.require(:file)  # ActionDispatch::Http::UploadedFile

  service.store(id: id, binary_data: file.read)
  # file.read still buffers, but ActionDispatch streams to a temp file first
  # True streaming would use Rack's env['rack.input'] directly
end
```

True zero-copy streaming pipes `rack.input` directly to S3 via chunked
`Transfer-Encoding`, never materialising the full payload in Ruby heap. This
requires a custom `StorageBackends::S3#stream_upload` method.

**S3 connection reuse**

Wrap `Net::HTTP` in a connection pool:
```ruby
require 'connection_pool'

# app/services/storage_backends/s3.rb
HTTP_POOL = ConnectionPool.new(size: 5, timeout: 5) do
  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = true
  http.start
  http
end

def upload(id, binary_data)
  HTTP_POOL.with do |http|
    req = Net::HTTP::Put.new(object_uri(id))
    # ...
    http.request(req)
  end
end
```

Eliminates TCP handshake + TLS setup per request. For high-throughput S3
usage, replace `net/http` with `faraday` + `faraday-net_http_persistent` for
keep-alive connections managed automatically.

**CDN for reads**

PUT blobs through the app → stored in S3. GET blobs via CDN (CloudFront,
Cloudflare):
- First GET → CDN misses → fetches from S3 → caches at edge
- Subsequent GETs → served from edge node (< 10 ms anywhere in the world)

Requires the GET endpoint to return `Cache-Control: public, max-age=31536000`
(blobs are immutable — safe to cache indefinitely).

**Presigned S3 URLs**

Eliminate the Rails proxy entirely for downloads:
```ruby
def show
  metadata = BlobMetadata.find(params[:id])
  if metadata.storage_backend == 's3'
    url = generate_presigned_url(metadata.id, expires_in: 300)
    return redirect_to url, allow_other_host: true
  end
  # fall through to normal retrieval for non-S3 backends
end
```

The client downloads directly from S3, bypassing Rails. Reduces bandwidth
cost, removes Rails as a bottleneck for large files. The presigned URL
contains a time-limited SigV4 signature — no API_TOKEN exposed to the client.

**Async upload acknowledgement**

Current: POST blocks until `backend.upload` completes (can be seconds for
large files or slow networks).

Alternative — accept-and-queue pattern:
1. POST validates payload, writes to a fast intermediate store (Redis,
   local disk)
2. Returns `202 Accepted` with the id immediately
3. Background job (`Sidekiq`) moves payload to final backend
4. Client polls `GET /v1/blobs/:id` — returns 202 until ready, 200 when done

Reduces P99 POST latency from seconds to milliseconds.

---

## 5. Maintainability

### Current

- `STORAGE_BACKEND` env var is the only backend selector — no multi-backend
  routing
- No migration path between backends
- Single global `API_TOKEN` — no per-client tokens
- No structured logging
- No metrics

### Improvements

**Structured logging**

Replace Rails default text logs with JSON:
```ruby
# config/initializers/logging.rb
Rails.application.configure do
  config.log_formatter = proc do |severity, time, _, msg|
    { level: severity, time: time.iso8601(3), message: msg,
      request_id: Current.request_id }.to_json + "\n"
  end
end
```

Enables log aggregation (Datadog, Grafana Loki, Splunk) with filtering by
`blob_id`, `backend`, `status`, `duration_ms`.

**Per-request metrics via StatsD/Prometheus**

```ruby
# app/controllers/v1/blobs_controller.rb
def create
  start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  # ...
ensure
  duration = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) * 1000
  StatsD.measure('blob.store.duration_ms', duration, tags: ["backend:#{backend_name}"])
  StatsD.increment('blob.store.count', tags: ["status:#{response.status}"])
end
```

**Blob migration tooling**

When decommissioning a backend (e.g. migrating from `database` to `s3`):
```ruby
# lib/tasks/migrate_backend.rake
task migrate_backend: :environment do |_, args|
  source = args[:from]    # "database"
  target = args[:to]      # "s3"

  BlobMetadata.where(storage_backend: source).find_each do |meta|
    binary = StorageBackends::Resolver.call(source).download(meta.id)
    StorageBackends::Resolver.call(target).upload(meta.id, binary)
    meta.update!(storage_backend: target)
    binary = nil  # release heap
  end
end
```

**Per-client API tokens**

Replace single `API_TOKEN` with a `api_tokens` table:
```sql
CREATE TABLE api_tokens (
  id         VARCHAR(36) PRIMARY KEY,
  token_hash VARCHAR(64) NOT NULL UNIQUE,  -- SHA-256 of actual token
  client_id  VARCHAR(100),
  created_at TIMESTAMP,
  expires_at TIMESTAMP,
  revoked_at TIMESTAMP
);
```

`authenticate!` hashes the incoming token and looks it up:
```ruby
token_hash = Digest::SHA256.hexdigest(raw_token)
record = ApiToken.active.find_by(token_hash: token_hash)
```

Enables token rotation, per-client revocation, and audit trails without
changing the wire protocol.

**Blob status column**

Add `status: enum` to `blob_metadata` to track async states:
```ruby
# migration
add_column :blob_metadata, :status, :string, default: 'pending', null: false
add_index  :blob_metadata, :status

# model
enum status: { pending: 'pending', stored: 'stored', failed: 'failed' }
```

- `pending` → metadata row exists, upload not yet confirmed
- `stored` → upload succeeded
- `failed` → upload failed (orphan protection)

GET returns 404 for `pending` and `failed` blobs, 200 for `stored`.
Background reconciliation job marks orphaned `pending` rows as `failed`
after a timeout.

**Read replicas for metadata queries**

`BlobMetadata.find(id)` in `retrieve` always hits the primary PostgreSQL.
For read-heavy workloads, route read queries to a replica:
```ruby
# config/database.yml
production:
  primary:
    url: <%= ENV['DATABASE_URL'] %>
  replica:
    url: <%= ENV['DATABASE_REPLICA_URL'] %>
    replica: true

# model
class BlobMetadata < ApplicationRecord
  connects_to database: { writing: :primary, reading: :replica }
end
```

**Rate limiting at the app layer**

Use `rack-attack` for per-token rate limiting:
```ruby
# config/initializers/rack_attack.rb
Rack::Attack.throttle('api_token', limit: 100, period: 60) do |req|
  req.get_header('HTTP_AUTHORIZATION')
end

Rack::Attack.throttle('blobs/ip', limit: 20, period: 60) do |req|
  req.ip if req.path.start_with?('/v1/blobs')
end
```
