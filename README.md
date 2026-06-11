# Moyasar Simple Drive

A production-ready, Dockerized Rails API for binary object storage with four
pluggable backends: **local filesystem**, **PostgreSQL**, **FTP**, and
**S3-compatible** (no AWS SDK — pure `net/http` + manual SigV4 signing).

---

## Table of Contents

1. [API Reference](#api-reference)
2. [Architecture](#architecture)
3. [System Requirements](#system-requirements)
4. [Quick Start](#quick-start)
5. [Configuration Reference](#configuration-reference)
6. [Storage Backends](#storage-backends)
   - [Local Filesystem](#local-filesystem)
   - [PostgreSQL (Database)](#postgresql-database)
   - [FTP](#ftp)
   - [S3-Compatible (AWS / MinIO)](#s3-compatible-aws--minio)
7. [Adding a New Storage Backend](#adding-a-new-storage-backend)
8. [Client Examples](#client-examples)
9. [Deployment](#deployment)
10. [Running Tests](#running-tests)
11. [Monitoring & Health](#monitoring--health)
12. [Known Limitations & Weak Points](#known-limitations--weak-points)
13. [Awareness Points](#awareness-points)

---

## API Reference

Full OpenAPI 3.0 spec: [`docs/openapi.yaml`](docs/openapi.yaml)

View interactively with Swagger UI:
```bash
docker run -p 8080:8080 \
  -e SWAGGER_JSON=/spec/openapi.yaml \
  -v $(pwd)/docs:/spec \
  swaggerapi/swagger-ui
# Open http://localhost:8080
```

### Endpoints Summary

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `POST` | `/v1/blobs` | Bearer | Upload a binary blob (JSON + Base64) |
| `GET` | `/v1/blobs/:id` | Bearer | Retrieve a blob by UUID |
| `GET` | `/up` | None | Liveness probe |

**Authentication:** all `/v1/` endpoints require:
```
Authorization: Bearer <API_TOKEN>
```
Verified with `ActiveSupport::SecurityUtils.secure_compare` to prevent timing attacks.

**Payload format:** JSON body with `id` (UUID v7, client-generated) and `data`
(strict Base64, no line breaks):
```json
{ "id": "019eb884-4e72-7043-92ac-9953071bce69", "data": "aGVsbG8gd29ybGQ=" }
```

---

## Architecture

```
Client
  │  POST /v1/blobs {id, data(base64)}
  │  GET  /v1/blobs/:id
  ▼
ApplicationController  ──── Bearer token check ────►  401 Unauthorized
  │
V1::BlobsController
  │  decode Base64 → binary
  │  validate UUID format
  ▼
BlobService
  │  DB-first transaction:
  │    1. BlobMetadata.create!(id, size, storage_backend, created_at)
  │    2. backend.upload(id, binary_data)
  │
  ├── StorageBackends::Local     → File.binwrite  (sharded path)
  ├── StorageBackends::Database  → DatabaseStorageBlob (PostgreSQL bytea)
  ├── StorageBackends::Ftp       → Net::FTP STOR/RETR
  └── StorageBackends::S3        → Net::HTTP PUT/GET + manual SigV4
```

**Strategy Pattern:** `StorageBackends::Resolver` maps `STORAGE_BACKEND` env var
to the correct backend class at runtime. Adding a new backend requires only a
new file implementing `upload(id, binary)` and `download(id)`.

**DB-first safety:** `BlobMetadata` is written inside a transaction *before*
the backend upload. If the upload raises, the transaction rolls back and no
orphaned metadata exists. Note: external storage (S3, FTP, local) cannot be
rolled back by a DB transaction — if `upload` succeeds but an unrelated error
occurs before the transaction commits, the uploaded bytes become orphaned.

---

## System Requirements

### Runtime
| Dependency | Minimum | Recommended |
|------------|---------|-------------|
| Ruby | 3.3.0 | 3.3.4 |
| Rails | 7.2 | 7.2.3.1 |
| PostgreSQL | 14 | 16 |
| Docker | 24 | 26+ |
| Docker Compose | v2 | v2.20+ |

### Development
```
rbenv (or rvm)    # Ruby version manager
bundler >= 2.5    # Gem manager
```

### Optional (backend-specific)
- **FTP:** Any pure-ftpd compatible server (included in docker-compose as `stilliard/pure-ftpd`)
- **S3:** AWS account, or MinIO for local testing (included in docker-compose)
- **Local:** Writable directory; NFS/shared volume for multi-instance deployments

---

## Quick Start

### 1. Clone and configure

```bash
git clone <repo>
cd moyasar_storage
cp .env.example .env
```

Edit `.env` — generate real secrets:
```bash
# Generate API_TOKEN
openssl rand -hex 32

# Generate SECRET_KEY_BASE (must be >= 64 chars)
bundle exec rails secret

# Set DB credentials
DB_USER=postgres
DB_PASSWORD=$(openssl rand -hex 16)
```

### 2. Start the stack

```bash
docker compose up -d
```

This starts:
- `app` — Rails API on `http://127.0.0.1:3000`
- `db` — PostgreSQL 16 on port 5433 (internal)
- `minio` — S3-compatible storage at `http://127.0.0.1:9000` (console: 9001)
- `ftpd` — pure-ftpd at `127.0.0.1:21`

### 3. Run migrations

```bash
docker compose exec app bundle exec rails db:migrate
```

### 4. Test liveness

```bash
curl http://127.0.0.1:3000/up
# → 200 OK

TOKEN=$(grep ^API_TOKEN .env | cut -d= -f2)
UUID=$(docker compose exec app bundle exec rails runner 'puts UuidV7.generate' 2>/dev/null | tr -d '\r')
DATA=$(echo -n "hello world" | base64)

# Upload
curl -s -X POST http://127.0.0.1:3000/v1/blobs \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d "{\"id\":\"$UUID\",\"data\":\"$DATA\"}" | jq .

# Retrieve
curl -s http://127.0.0.1:3000/v1/blobs/$UUID \
  -H "Authorization: Bearer $TOKEN" | jq .
```

---

## Configuration Reference

All configuration is via environment variables. Copy `.env.example` to `.env`.

### Required for all backends

| Variable | Example | Description |
|----------|---------|-------------|
| `API_TOKEN` | `$(openssl rand -hex 32)` | Shared Bearer token — change in production |
| `SECRET_KEY_BASE` | `$(rails secret)` | Rails secret (>= 64 chars) |
| `DATABASE_URL` | `postgres://user:pass@db:5432/dbname` | PostgreSQL connection string |
| `STORAGE_BACKEND` | `local` \| `database` \| `ftp` \| `s3` | Active storage strategy |

### Local filesystem

| Variable | Default | Description |
|----------|---------|-------------|
| `LOCAL_STORAGE_PATH` | `/tmp/moyasar_storage` | Base directory for blob files |

### FTP

| Variable | Example | Description |
|----------|---------|-------------|
| `FTP_HOST` | `ftpd` | FTP server hostname |
| `FTP_PORT` | `21` | FTP port |
| `FTP_USER` | `ftpuser` | FTP username |
| `FTP_PASSWORD` | `changeme` | FTP password |
| `FTP_PATH` | `/uploads` | Remote working directory |

### S3-compatible

| Variable | Example | Description |
|----------|---------|-------------|
| `S3_BUCKET` | `moyasar-blobs` | Bucket name |
| `S3_REGION` | `us-east-1` | Region |
| `S3_ENDPOINT` | `http://minio:9000` | Override endpoint (MinIO, DigitalOcean Spaces, etc.) |
| `S3_ACCESS_KEY_ID` | `AKIAEXAMPLE` | Access key ID |
| `S3_SECRET_ACCESS_KEY` | `wJalrX...` | Secret access key |

Omit `S3_ENDPOINT` for real AWS S3 (defaults to `https://s3.<region>.amazonaws.com`).

---

## Storage Backends

### Local Filesystem

Files are stored under `LOCAL_STORAGE_PATH` using a two-level sharding scheme
to avoid directory inode exhaustion:

```
$LOCAL_STORAGE_PATH/
  01/9e/019eb884-4e72-7043-92ac-9953071bce69.bin
  ab/cd/abcdef12-3456-7890-abcd-ef1234567890.bin
```

**Setup:**
```bash
# On the host or inside the container:
mkdir -p /data/moyasar_storage
chmod 755 /data/moyasar_storage
```

Set `LOCAL_STORAGE_PATH=/data/moyasar_storage` in `.env`.

**Multi-instance note:** The local backend is not suitable for horizontally
scaled deployments unless the path points to a shared network filesystem (NFS,
GlusterFS, EFS). Each app instance must see the same directory.

---

### PostgreSQL (Database)

Binary data is stored as `bytea` in the `database_storage_blobs` table. No
extra setup required — the migration creates the table. Use for small blobs
(< 1 MB) or when you want transactional consistency without external services.

```bash
# Check storage usage
docker compose exec db psql -U postgres -d moyasar_storage_production \
  -c "SELECT pg_size_pretty(pg_total_relation_size('database_storage_blobs'));"
```

**Warning:** PostgreSQL is not designed for large binary files. Large `bytea`
columns bloat WAL logs and make backups slow.

---

### FTP

Uses Ruby's standard `net/ftp`. The connection is opened and closed per
request (no persistent connection pool).

**Using the bundled pure-ftpd container:**
```bash
# Start the FTP service
docker compose up -d ftpd

# Verify (from host)
ftp -n 127.0.0.1 <<EOF
user ftpuser ftppass
ls
bye
EOF
```

**Connecting to an external FTP server:**
Set the `FTP_*` environment variables in `.env`:
```
FTP_HOST=ftp.mycompany.com
FTP_PORT=21
FTP_USER=myuser
FTP_PASSWORD=mypass
FTP_PATH=/storage/blobs
```

**Remote directory must exist** before starting the app:
```bash
# Create the remote directory (run once)
ftp -n $FTP_HOST <<EOF
user $FTP_USER $FTP_PASSWORD
mkdir /storage/blobs
bye
EOF
```

**FTP security note:** Plain FTP sends credentials in cleartext. For
production, use FTPS (FTP over TLS) or SFTP (SSH). The current implementation
uses plain FTP — upgrade to `Net::FTP` with `ssl: true` for production use.

---

### S3-Compatible (AWS / MinIO)

**AWS S3:**
1. Create a bucket: `aws s3 mb s3://moyasar-blobs --region us-east-1`
2. Create an IAM user with `s3:PutObject` and `s3:GetObject` on `arn:aws:s3:::moyasar-blobs/*`
3. Generate access keys and set `S3_*` env vars
4. Leave `S3_ENDPOINT` unset (auto-resolves to AWS)

**MinIO (local development):**

MinIO is included in `docker-compose.yml`. Create the bucket on first start:
```bash
docker compose up -d minio

# Install MinIO client
brew install minio/stable/mc          # macOS
# or: docker run minio/mc ...        # Docker

mc alias set local http://127.0.0.1:9000 minioadmin <MINIO_ROOT_PASSWORD>
mc mb local/moyasar-blobs
mc policy set download local/moyasar-blobs  # optional: public read
```

Then set in `.env`:
```
STORAGE_BACKEND=s3
S3_BUCKET=moyasar-blobs
S3_REGION=us-east-1
S3_ENDPOINT=http://minio:9000       # use service name inside Docker network
S3_ACCESS_KEY_ID=minioadmin
S3_SECRET_ACCESS_KEY=<MINIO_ROOT_PASSWORD from .env>
```

**DigitalOcean Spaces / Cloudflare R2 / Backblaze B2:**
All are S3-compatible. Set `S3_ENDPOINT` to the provider's endpoint URL.

---

## Adding a New Storage Backend

1. Create `app/services/storage_backends/my_backend.rb`:

```ruby
module StorageBackends
  class MyBackend < Base
    def initialize(
      option: ENV.fetch('MY_OPTION')
    )
      @option = option
    end

    def upload(id, binary_data)
      validate_id!(id)   # inherited from Base — prevents injection attacks
      # ... store binary_data ...
    end

    def download(id)
      validate_id!(id)
      # ... retrieve and return binary_data.b ...
    end
  end
end
```

2. Register it in `app/services/storage_backends/resolver.rb`:

```ruby
REGISTRY = {
  # ... existing entries ...
  'my_backend' => 'StorageBackends::MyBackend',
}.freeze
```

3. Add the key to `BlobMetadata::VALID_BACKENDS` in `app/models/blob_metadata.rb`.

4. Write specs in `spec/services/storage_backends/my_backend_spec.rb` and
   add a roundtrip test to `spec/requests/v1/blobs_multi_backend_spec.rb`.

---

## Client Examples

### curl

```bash
TOKEN="your-api-token"
BASE="http://127.0.0.1:3000"

# Generate a UUID v7 client-side (requires uuidgen or similar)
ID=$(uuidgen | tr '[:upper:]' '[:lower:]')

# Upload a file
DATA=$(base64 -i myfile.bin | tr -d '\n')
curl -s -X POST "$BASE/v1/blobs" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d "{\"id\":\"$ID\",\"data\":\"$DATA\"}" | jq .

# Download and decode
curl -s "$BASE/v1/blobs/$ID" \
  -H "Authorization: Bearer $TOKEN" \
  | jq -r '.data' | base64 --decode > retrieved.bin
```

### Ruby client

```ruby
require 'net/http'
require 'json'
require 'base64'
require 'securerandom'

class MoyasarDriveClient
  def initialize(base_url:, token:)
    uri = URI.parse(base_url)
    @http  = Net::HTTP.new(uri.host, uri.port)
    @http.use_ssl = uri.scheme == 'https'
    @token = token
  end

  def upload(id:, binary_data:)
    req = Net::HTTP::Post.new('/v1/blobs', headers)
    req.body = { id: id, data: Base64.strict_encode64(binary_data) }.to_json
    response = @http.request(req)
    raise "Upload failed: #{response.code}" unless response.is_a?(Net::HTTPSuccess)
    JSON.parse(response.body)
  end

  def download(id)
    req = Net::HTTP::Get.new("/v1/blobs/#{id}", headers)
    response = @http.request(req)
    raise "Not found" if response.is_a?(Net::HTTPNotFound)
    raise "Download failed: #{response.code}" unless response.is_a?(Net::HTTPSuccess)
    body = JSON.parse(response.body)
    Base64.strict_decode64(body['data'])
  end

  private

  def headers
    { 'Authorization' => "Bearer #{@token}", 'Content-Type' => 'application/json' }
  end
end

# Usage
client = MoyasarDriveClient.new(
  base_url: 'http://localhost:3000',
  token:    ENV['API_TOKEN']
)

id   = '019eb884-4e72-7043-92ac-9953071bce69'
data = File.binread('myfile.bin')
client.upload(id: id, binary_data: data)
retrieved = client.download(id)
File.binwrite('retrieved.bin', retrieved)
```

---

## Deployment

### Production via Docker Compose

```bash
# 1. Build image
docker compose build

# 2. Set production .env (never commit this file)
cp .env.example .env
# Edit .env with real secrets

# 3. Start database first, run migrations
docker compose up -d db
docker compose run --rm app bundle exec rails db:create db:migrate

# 4. Start full stack
docker compose up -d

# 5. Verify
curl http://127.0.0.1:3000/up
```

### Environment checklist before going live

- [ ] `API_TOKEN` is a random 32-byte hex string (`openssl rand -hex 32`)
- [ ] `SECRET_KEY_BASE` is at least 64 characters (`bundle exec rails secret`)
- [ ] `DB_PASSWORD` is strong and unique
- [ ] `.env` is excluded from version control (`.gitignore` has `/.env*`)
- [ ] Ports in `docker-compose.yml` are bound to `127.0.0.1` (already done)
- [ ] A reverse proxy (nginx, Caddy) handles TLS termination in front of the app
- [ ] `RAILS_LOG_TO_STDOUT=true` is set (already in Dockerfile)
- [ ] Log aggregation is configured (forward stdout logs)
- [ ] Backups of PostgreSQL are scheduled

### Reverse proxy (nginx example)

```nginx
server {
  listen 443 ssl;
  server_name drive.example.com;
  ssl_certificate     /etc/ssl/certs/drive.crt;
  ssl_certificate_key /etc/ssl/private/drive.key;

  location / {
    proxy_pass         http://127.0.0.1:3000;
    proxy_set_header   Host $host;
    proxy_set_header   X-Real-IP $remote_addr;
    proxy_set_header   X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header   X-Forwarded-Proto https;
    proxy_read_timeout 120s;        # allow time for large uploads
    client_max_body_size 100m;      # adjust to your max blob size
  }
}
```

---

## Running Tests

```bash
# Local (requires PostgreSQL running on localhost:5433)
bundle exec rspec spec/ --format progress

# In Docker
docker compose run --rm \
  -e RAILS_ENV=test \
  -e STORAGE_BACKEND=database \
  app bundle exec rails db:test:prepare
docker compose run --rm \
  -e RAILS_ENV=test \
  app bundle exec rspec spec/
```

---

## Monitoring & Health

### Endpoints to monitor

| Probe | Endpoint | Expected | Interval |
|-------|----------|----------|----------|
| Liveness | `GET /up` | HTTP 200 | 10 s |
| Authenticated | `GET /v1/blobs/<nonexistent-uuid>` with valid token | HTTP 404 | 60 s |

### Key metrics to watch

**Application**
- HTTP 5xx error rate — target < 0.1 %
- HTTP 4xx rate (especially 401) — spike may indicate token rotation or brute force
- Request latency p95 for `POST /v1/blobs` and `GET /v1/blobs/:id`
- Memory RSS — watch for growth due to large payloads not being GC'd

**Database**
- `blob_metadata` row count and growth rate
- `database_storage_blobs` total bytea size (`pg_total_relation_size`)
- PostgreSQL connection pool saturation (`RAILS_MAX_THREADS`)
- Replication lag (if using a replica)

**Local filesystem backend**
- Disk usage of `LOCAL_STORAGE_PATH`
- Inode count (use `df -i`)

**FTP backend**
- FTP server connectivity (port 21 open)
- Passive port range reachability (30000–30009)

**S3/MinIO backend**
- Bucket exists and is accessible
- `PUT` and `GET` latency to the bucket
- MinIO disk usage (if self-hosted)

### Docker Compose health checks

The `db` service already has a `pg_isready` healthcheck. Add application-level
monitoring with an uptime tool (e.g. Uptime Kuma) pointing at `GET /up`.

---

## Known Limitations & Weak Points

### Memory / throughput
- **Entire payload loaded into RAM.** The API spec requires JSON+Base64, which
  means each request decodes ~33 % more data than the raw file size. A 50 MB
  file consumes ~67 MB of heap. Concurrent large uploads will exhaust memory.
  `GC.start` is called after each request as a hint, but Ruby's GC is not
  deterministic. **Mitigation:** enforce a maximum `Content-Length` at the
  reverse proxy layer.

### Authentication
- **Single static token.** There is no per-user authentication, token rotation,
  or token scoping. A leaked token grants full access to all blobs.
- **No rate limiting.** An attacker with a valid token can flood the API.

### Storage atomicity
- **External backends are not transactional.** If `BlobMetadata` is committed
  but the S3/FTP/local upload subsequently fails due to a network error, the
  metadata row exists with no backing data. Retrieval will succeed at the DB
  layer but fail when the backend is called. **Mitigation:** add a `status`
  column to `blob_metadata` and a background reconciliation job.

### FTP backend
- **Plain FTP sends credentials in cleartext.** Not suitable for production
  without FTPS (TLS) or tunneling over SSH.
- **No connection pooling.** Each upload/download opens and closes a TCP
  connection. High concurrency will exhaust FTP server connection limits.

### S3 backend
- **New HTTP connection per request.** `Net::HTTP.start` is called fresh for
  each upload/download. No keep-alive pooling.
- **SigV4 clock skew.** AWS rejects requests where the `x-amz-date` differs
  from server time by more than 15 minutes. Ensure the host clock is NTP-synced.

### Local backend
- **Not horizontally scalable** unless using a shared filesystem.
- **No atomic writes.** A partial write (crash mid-upload) leaves a truncated
  file. The metadata row will exist but the file will be corrupt.

### Database backend
- **PostgreSQL is not an object store.** Large `bytea` values bloat WAL,
  slow backups, and degrade vacuum performance. Recommended only for blobs
  under 1 MB.

### ID generation
- **UUID v7 uses a process-local monotonic counter.** Multiple Rails processes
  (Puma workers, replicas) each maintain their own counter independently.
  While collision probability is negligible, IDs from different processes
  interleaved in the same millisecond will not be perfectly time-ordered
  globally.

### No lifecycle management
- **No deletion endpoint.** There is no `DELETE /v1/blobs/:id`. Blobs accumulate
  indefinitely.
- **No expiration.** No TTL or cleanup mechanism.
- **No deduplication.** Identical content uploaded with different IDs is stored
  twice.

---

## Awareness Points

1. **UUID is client-generated.** Clients must generate a valid UUID v7 before
   calling `POST /v1/blobs`. The server validates format but does not generate
   IDs. Duplicate IDs will cause a DB constraint error (unique index on `id`).

2. **Base64 must be strict.** Use `Base64.strict_encode64` (no newlines).
   Standard Base64 with MIME line breaks is rejected with HTTP 400.

3. **Backend selection is global.** `STORAGE_BACKEND` applies to all new
   uploads. Existing blobs are retrieved from whichever backend was active at
   upload time — this is stored in `blob_metadata.storage_backend`.

4. **Switching backends mid-operation.** You can change `STORAGE_BACKEND`
   between deployments. Old blobs remain retrievable because their backend is
   recorded in `blob_metadata`. However, if you decommission an old backend
   (e.g. delete the FTP server), old blobs stored there become unretrievable.

5. **MinIO vs AWS.** When using MinIO locally, set `S3_ENDPOINT` to the
   MinIO service URL. The signing algorithm is identical (SigV4). The bucket
   must exist before the first upload.

6. **Docker port binding.** All external ports in `docker-compose.yml` are
   bound to `127.0.0.1` only. The app is not reachable from outside the host
   without a reverse proxy — this is intentional.

7. **secrets in .env.** The `.env` file is gitignored. If it is lost, the
   `SECRET_KEY_BASE` must be regenerated and all existing Rails signed cookies/
   sessions become invalid (not relevant for this API-only app, but worth noting).
