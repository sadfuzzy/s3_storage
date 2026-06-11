# Technical Solutions — Moyasar Simple Drive

This document maps every requirement in the original task (`tech_task.md`)
to the concrete solution implemented, including design decisions, trade-offs,
and additions made beyond the minimum spec.

---

## 1. Dockerized Rails API

**Requirement:** Dockerized Ruby on Rails application.

**Solution:** Multi-stage Dockerfile using `ruby:3.3-slim-bookworm` as the base
image. A dedicated `build` stage installs gems and pre-compiles bootsnap; the
final stage copies only the compiled bundle — no build tools ship to
production.

`docker-compose.yml` orchestrates four services:
- `app` — Rails API (port 3000, bound to `127.0.0.1` only)
- `db` — PostgreSQL 16 Alpine
- `minio` — S3-compatible local storage for integration testing
- `ftpd` — `stilliard/pure-ftpd` for FTP integration testing

All external ports are bound to `127.0.0.1` so the stack is not accessible
from outside the host without an explicit reverse proxy. A `.env` file holds
all secrets; `.env.example` documents required variables. `.env*` is gitignored.

**Files:** `Dockerfile`, `docker-compose.yml`, `.dockerignore`, `.env.example`

---

## 2. POST /v1/blobs — Storing a Blob

**Requirement:** `POST /v1/blobs` accepts `{ id, data }` JSON. `data` is
strict Base64. Invalid Base64 must be rejected.

**Solution:**

```ruby
# app/controllers/v1/blobs_controller.rb
binary_data = Base64.strict_decode64(data)
rescue ArgumentError
  return render json: { error: 'invalid Base64 encoding' }, status: :bad_request
```

`Base64.strict_decode64` (stdlib) rejects any non-strict encoding (MIME
padding, line breaks, illegal characters) by raising `ArgumentError`. The
rescue clause converts this to a 400 response with a descriptive message.

**UUID validation** is applied before decode to prevent injection attacks
across all four storage backends:

```ruby
unless id.is_a?(String) && id.match?(StorageBackends::Base::UUID_RE)
  return render json: { error: 'invalid id format' }, status: :bad_request
end
```

The UUID regex is defined once in `StorageBackends::Base` and reused in the
controller and in each backend's `validate_id!` method — DRY, single source
of truth.

**Memory management:** After `service.store` completes, the decoded binary is
explicitly nilied and `GC.start` is called. This is a hint (not a guarantee)
to Ruby's GC to collect the large heap allocation before the next request
arrives. This is necessary because JSON+Base64 payloads occupy ~1.33× the
raw file size in memory and the GC might not collect between requests under
load.

**Files:** `app/controllers/v1/blobs_controller.rb`

---

## 3. GET /v1/blobs/:id — Retrieving a Blob

**Requirement:** `GET /v1/blobs/:id` returns `{ id, data, size, created_at }`.
Size in bytes, `created_at` in UTC ISO 8601.

**Solution:**

```ruby
result  = service.retrieve(id: params[:id])
encoded = Base64.strict_encode64(result[:data])
size       = result[:size]
created_at = result[:created_at]
result     = nil   # release binary before render
GC.start

render json: { id: params[:id], data: encoded, size: size,
               created_at: created_at.iso8601 }
```

`size` is stored in `blob_metadata` at upload time (computed from
`binary_data.bytesize`), so retrieval does not need to re-measure the
payload. `created_at.iso8601` formats the ActiveRecord timestamp as a
UTC string matching the spec's example format.

`rescue ActiveRecord::RecordNotFound` renders 404 for unknown IDs.

**Files:** `app/controllers/v1/blobs_controller.rb`

---

## 4. Storage Strategy Pattern

**Requirement:** Configurable backend: S3, Database, Local FS, FTP. Single
unified interface.

**Solution:** Strategy Pattern with dependency injection.

```
StorageBackends::Base        ← abstract interface (upload/download/validate_id!)
  ├── StorageBackends::Local
  ├── StorageBackends::Database
  ├── StorageBackends::Ftp
  └── StorageBackends::S3

StorageBackends::Resolver    ← maps ENV['STORAGE_BACKEND'] to class instance
BlobService                  ← orchestrates metadata + backend, injected at runtime
```

`StorageBackends::Base` defines `upload(id, binary_data)` and `download(id)`
raising `NotImplementedError` — explicit contract enforcement. It also provides
the shared `validate_id!` helper (UUID format + injection guard) that all
backends call.

`StorageBackends::Resolver` is a pure module with a `REGISTRY` constant:

```ruby
REGISTRY = {
  'local'    => 'StorageBackends::Local',
  'database' => 'StorageBackends::Database',
  'ftp'      => 'StorageBackends::Ftp',
  's3'       => 'StorageBackends::S3',
}.freeze
```

`constantize.new` instantiates the class lazily. Adding a new backend requires
one new file, one registry entry, and one `VALID_BACKENDS` addition — no other
code changes.

`BlobService` takes the backend as a constructor argument (dependency
injection), making it independently testable with doubles. The controller
injects `StorageBackends::Resolver.call` as the default — runtime backend
selection without conditional logic in the controller.

**Files:**
- `app/services/storage_backends/base.rb`
- `app/services/storage_backends/resolver.rb`
- `app/services/blob_service.rb`
- `app/services/storage_backends/{local,database,ftp,s3}.rb`

---

## 5. Amazon S3 Backend — No S3 Library

**Requirement:** Explore the S3 protocol. Use only an HTTP client. S3 libraries
are forbidden.

**Solution:** `StorageBackends::S3` uses `net/http` (stdlib) for HTTP and
implements the full **AWS Signature Version 4** algorithm manually using
`openssl` and `digest` (both stdlib).

The private `sign` method:
1. Builds the canonical request (sorted headers, sorted query string, SHA-256
   body hash).
2. Builds the string to sign (algorithm, timestamp, credential scope, canonical
   request hash).
3. Derives the signing key via a four-step HMAC-SHA256 chain:
   `HMAC("AWS4"+secret, date) → region → service → "aws4_request"`.
4. Computes `HMAC-SHA256(signing_key, string_to_sign)` as the hex signature.
5. Assembles the `Authorization` header.

This approach works with AWS S3, MinIO, Cloudflare R2, DigitalOcean Spaces,
and any other SigV4-compatible endpoint by setting `S3_ENDPOINT`.

**Why inline (not a separate class):** The signing logic is used exclusively
by `StorageBackends::S3`. Extracting it to a separate `AwsSigV4Signer` class
would add indirection without benefit (YAGNI). If multiple backends needed
signing in the future, extraction would be the right call.

**Files:** `app/services/storage_backends/s3.rb`

---

## 6. Database Backend

**Requirement:** Separate table for blob data. Not the same table used for
tracking.

**Solution:** Two tables:

- `blob_metadata` — tracking table: `id`, `size`, `storage_backend`,
  `created_at`. Contains metadata for blobs regardless of backend.
- `database_storage_blobs` — storage table: `id`, `blob_id` (FK →
  `blob_metadata.id`), `binary_data` (PostgreSQL `bytea`).

`DatabaseStorageBlob` has a `default_scope` that excludes `binary_data` from
all standard `SELECT` queries. This prevents multi-megabyte payloads from
accidentally loading into memory on incidental ActiveRecord queries. The backend
reads binary data with explicit `.pick(:binary_data)` — a `pluck`-based method
that overrides the default scope and executes `SELECT binary_data WHERE ...`.

```ruby
# StorageBackends::Database
def download(id)
  raw = DatabaseStorageBlob.where(blob_id: id).pick(:binary_data)
  raise ActiveRecord::RecordNotFound, "..." if raw.nil?
  raw.b  # force BINARY encoding
end
```

**Files:**
- `db/migrate/..._create_blob_metadata.rb`
- `db/migrate/..._create_database_storage_blobs.rb`
- `app/models/blob_metadata.rb`
- `app/models/database_storage_blob.rb`
- `app/services/storage_backends/database.rb`

---

## 7. Local Filesystem Backend

**Requirement:** Store files in a configurable directory path.

**Solution:** `StorageBackends::Local` reads `ENV['LOCAL_STORAGE_PATH']`. Files
are stored using a two-level directory sharding scheme:

```
$LOCAL_STORAGE_PATH/hex[0..1]/hex[2..3]/uuid.bin
# e.g.  /storage/01/9e/019eb884-4e72-7043-92ac-9953071bce69.bin
```

Sharding prevents directory inode exhaustion. A flat directory containing
millions of files degrades filesystem performance on most filesystems (ext4,
XFS). With two levels of 256 subdirectories each (65,536 buckets), each
directory holds ~15 files at 1 million total blobs.

`FileUtils.mkdir_p` creates parent directories on first write — no manual
setup required beyond setting the env var.

**Security:** `validate_id!` rejects non-UUID strings before path construction.
An additional `File.expand_path` check verifies the computed path stays within
`LOCAL_STORAGE_PATH`, defending against hypothetical path traversal even if
`validate_id!` were bypassed:

```ruby
base_expanded = File.expand_path(@base_path)
unless File.expand_path(candidate).start_with?("#{base_expanded}#{File::SEPARATOR}")
  raise ArgumentError, "path traversal detected"
end
```

`File.realpath` was intentionally avoided here because macOS symlinks `/tmp` →
`/private/tmp`, causing false positives. `File.expand_path` is used on both
sides for consistency.

**Files:** `app/services/storage_backends/local.rb`

---

## 8. FTP Backend

**Requirement:** Store files on an FTP server using any FTP library.

**Solution:** Uses Ruby's standard `net/ftp` library. Connection lifecycle:

```ruby
def connect
  Net::FTP.open(@host, port: @port) do |ftp|
    ftp.passive = true
    ftp.login(@username, @password)
    yield ftp
  end
end
```

The block pattern ensures the connection is always closed — no connection
leaks regardless of exceptions. `passive = true` is required for most NAT and
firewall configurations (the server initiates the data channel rather than
the client).

Upload uses `storbinary` with a `StringIO` wrapper; download uses `retrbinary`
with a block accumulator into a binary-encoded buffer.

**Why no connection pooling:** The task says "keep it simple". An FTP
connection pool adds significant complexity (thread safety, idle timeout,
reconnection on error). Given that FTP is not designed for high concurrency,
a per-request connection is appropriate for the stated scope.

**Security:** `validate_id!` prevents CRLF injection into FTP control channel
commands (`STOR #{id}.bin`, `RETR #{id}.bin`). A malicious ID containing `\r\n`
could inject arbitrary FTP commands; UUID validation prevents this at the base
class level.

**Files:** `app/services/storage_backends/ftp.rb`

---

## 9. Blob Tracking Table

**Requirement:** At least one table to track uploaded blobs. Only metadata —
not actual data.

**Solution:** `blob_metadata` table:

| Column | Type | Notes |
|--------|------|-------|
| `id` | VARCHAR(36) PK | UUID v7, client-supplied |
| `size` | BIGINT | Unencoded byte size, computed at upload |
| `storage_backend` | VARCHAR(20) | Which backend stored this blob |
| `created_at` | DATETIME | Set at creation, no `updated_at` (append-only) |

`storage_backend` column is critical: it allows `BlobService#retrieve` to
re-hydrate the correct backend for any blob, even after changing the
`STORAGE_BACKEND` env var. You can migrate backends between deployments without
losing access to historical blobs.

Indexes on `created_at` and `storage_backend` support operational queries
(e.g. "show all blobs stored in FTP").

The table intentionally has no `updated_at` column — blobs are immutable
once stored (no update or overwrite endpoint). This is reflected in the model
with no `t.timestamps` call in the migration.

**Files:** `app/models/blob_metadata.rb`, migration

---

## 10. UUIDv7 Primary Keys

**Requirement:** `id` is client-supplied. The task hints UUIDv7 is preferred
because "it is an incremental unique and properly indexed key".

**Solution:** Custom `UuidV7` module in `lib/uuid_v7.rb` with no external gem.

UUIDv7 structure:
- Bits 0–47: Unix millisecond timestamp
- Bits 48–51: Version `7`
- Bits 52–63: Monotonic sequence counter (within same millisecond)
- Bits 64–65: RFC 4122 variant bits
- Bits 66–127: Random

The **monotonic counter** (`@seq`) is process-local state protected by a
`Mutex`. Within the same millisecond, each successive call increments the
counter. This guarantees time-ordering even for high-frequency generation on
a single process.

**Why not a gem:** `uuid7` and `uuidtools` gems exist, but the task specifically
called out exploration and learning the underlying structure. A custom
implementation demonstrates understanding of the algorithm and eliminates an
external dependency.

**Why UUIDv7 over UUIDv4 for primary keys:**
- UUIDv4 is random — inserts hit random B-tree pages, causing fragmentation
  and cache misses at scale.
- UUIDv7 is time-ordered — new rows always append to the rightmost B-tree
  leaf, matching the behavior of auto-incrementing integers while remaining
  globally unique without a sequence.

**Files:** `lib/uuid_v7.rb`, `app/models/concerns/uuid_v7_primary_key.rb`,
`app/models/application_record.rb`

---

## 11. Bearer Token Authentication

**Requirement:** All requests authenticated with Bearer token. Keep it simple.

**Solution:** `before_action :authenticate!` in `ApplicationController`:

```ruby
def authenticate!
  token = request.headers['Authorization'].to_s.delete_prefix('Bearer ').strip
  return if token.present? &&
            ActiveSupport::SecurityUtils.secure_compare(token, ENV.fetch('API_TOKEN'))
  render json: { error: 'Unauthorized' }, status: :unauthorized
end
```

`ActiveSupport::SecurityUtils.secure_compare` performs a constant-time string
comparison. A naive `token == ENV['API_TOKEN']` comparison returns early on the
first mismatched character, leaking information about the token via timing
analysis. `secure_compare` always compares all bytes.

Token is stored in `ENV['API_TOKEN']` (set from `.env`) — no token table,
no JWT, no OAuth. The task says "keep it simple". A static shared secret is
appropriate for the described scope.

**Files:** `app/controllers/application_controller.rb`

---

## 12. Transactional Safety (DB-first)

**Not explicitly required, but critical for correctness.**

`BlobService#store` uses a DB-first transaction pattern:

```ruby
ActiveRecord::Base.transaction do
  BlobMetadata.create!(...)   # 1. DB record first
  @backend.upload(...)        # 2. External storage second
end
```

**Why DB-first, not upload-first:**
- If upload succeeds but `create!` fails: orphaned data in external storage,
  no metadata row (client gets 500, data is silently stored but unreachable).
- If `create!` fails (e.g. duplicate ID, validation error): upload never runs
  (no external I/O wasted). Transaction rolls back cleanly.
- If upload fails after `create!`: transaction rolls back the metadata record.
  The DB is consistent (no dangling metadata). The upload failure is returned
  to the client.

**Known gap:** External storage (S3, FTP, local) cannot participate in the DB
transaction. If the Rails process crashes between `create!` and `upload`, the
metadata row is rolled back. But if `upload` succeeds and then a network error
prevents the response being written, the data is stored externally with no
metadata row. A `status` field and background reconciliation job would address
this in production.

**Files:** `app/services/blob_service.rb`

---

## 13. Security Hardening (Beyond Spec)

Several security improvements were added that the spec did not require:

### UUID validation on all backends
`StorageBackends::Base#validate_id!` is called at the start of every
`upload` and `download` in all four backends. This prevents:
- **Path traversal** in the local backend (`../../../etc/passwd`)
- **FTP command injection** via CRLF in the id string
- **S3 URL manipulation** via arbitrary strings in the object key

### Port binding
All `docker-compose.yml` ports are `127.0.0.1:host:container` — not exposed
to the network without a reverse proxy.

### Secrets in `.env`
Secrets are never committed to git. `.env*` (except `.env.example`) is
gitignored. `SECRET_KEY_BASE` and `API_TOKEN` are required in the environment
— the app fails loudly on startup if they are missing.

### Timing-safe token comparison
`ActiveSupport::SecurityUtils.secure_compare` prevents timing attacks on the
Bearer token.

---

## 14. Testing Strategy

**Requirement:** RSpec integration and unit tests.

**Solution:** Three layers of tests, totalling 93 examples.

### Layer 1: Unit tests
- `spec/lib/uuid_v7_spec.rb` — UUID format, timestamp embedding, ordering,
  uniqueness (1000 calls)
- `spec/models/blob_metadata_spec.rb` — validations, column types, UUID PK
- `spec/models/database_storage_blob_spec.rb` — binary isolation (default_scope
  excludes binary_data), explicit pick works

### Layer 2: Service unit tests with doubles
- `spec/services/storage_backends/{base,local,database,ftp,s3}_spec.rb` —
  each backend tested in isolation. Local uses `Dir.mktmpdir`. FTP uses
  `instance_double(Net::FTP)`. S3 uses WebMock HTTP stubs.
- `spec/services/blob_service_spec.rb` — transaction rollback on upload failure,
  transaction rollback on metadata validation failure, retrieve uses stored
  backend name (not current env).
- `spec/services/storage_backends/resolver_spec.rb` — all four keys resolve,
  unknown key raises, case-insensitive, nil input rejected.

### Layer 3: Request (integration) tests
- `spec/requests/v1/blobs_spec.rb` — full HTTP cycle with database backend:
  valid upload, retrieve roundtrip, Base64 errors, UUID format errors, missing
  params, 401 on missing/wrong/non-Bearer token.
- `spec/requests/v1/blobs_multi_backend_spec.rb` — full HTTP POST→GET roundtrip
  for local, FTP, and S3 backends. FTP uses a Ruby hash as an in-memory FTP
  "server". S3 uses WebMock's `to_return` block to capture PUT bodies and serve
  them on GET.

**Test isolation:** `rails_helper.rb` saves and restores `STORAGE_BACKEND` and
`API_TOKEN` around every request spec via `before/after` hooks. Each
`describe` block's `before` runs after the shared hook, allowing per-backend
ENV overrides without test pollution.
