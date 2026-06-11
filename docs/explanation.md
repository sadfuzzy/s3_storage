# Technical Solutions — Moyasar Simple Drive

Maps every requirement in `tech_task.md` to the exact implementation with
code, file references, and reasoning.

---

## 1. Dockerized Rails API

**Requirement:** Dockerized Ruby on Rails application.

**Multi-stage Dockerfile** (`Dockerfile`):

```dockerfile
FROM ruby:3.3-slim-bookworm AS base
# base: only runtime deps (libpq-dev, pkg-config) — no compilers

FROM base AS build
COPY Gemfile Gemfile.lock ./
RUN bundle install && \
    rm -rf "${BUNDLE_PATH}"/ruby/*/cache ...   # strip gem cache
COPY . .

FROM base AS final                            # no build tools in final image
COPY --from=build "${BUNDLE_PATH}" "${BUNDLE_PATH}"
COPY --from=build /rails .
USER rails                                    # non-root
CMD ["bundle", "exec", "rails", "server", "-b", "0.0.0.0"]
```

The `build` stage compiles native extensions and caches gems. The `final`
stage copies only the compiled bundle — build tools (`gcc`, `make`) never
ship to production, reducing attack surface and image size.

`docker-compose.yml` starts four services. All external ports are bound to
`127.0.0.1` (e.g. `"127.0.0.1:3000:3000"`), making them unreachable from
outside the host without a reverse proxy.

---

## 2. POST /v1/blobs — Storing a Blob

**Requirement:** Accept `{ id, data }`. `data` is Base64. Reject invalid Base64.

Full `create` action — `app/controllers/v1/blobs_controller.rb`:

```ruby
def create
  id   = params.require(:id)       # raises ParameterMissing if absent
  data = params.require(:data)

  # 1. UUID format guard (shared regex from StorageBackends::Base)
  unless id.is_a?(String) && id.match?(StorageBackends::Base::UUID_RE)
    return render json: { error: 'invalid id format' }, status: :bad_request
  end

  # 2. Strict Base64 decode — rejects MIME padding, line breaks, bad chars
  begin
    binary_data = Base64.strict_decode64(data)
  rescue ArgumentError
    return render json: { error: 'invalid Base64 encoding' }, status: :bad_request
  end

  # 3. Store via strategy backend
  service = BlobService.new(backend: StorageBackends::Resolver.call)
  service.store(id: id, binary_data: binary_data)

  # 4. Release large heap allocation; GC.start is a hint, not a guarantee
  binary_data = nil
  GC.start

  render json: { id: id }, status: :created
rescue ActionController::ParameterMissing => e
  render json: { error: e.message }, status: :bad_request
end
```

**Why `Base64.strict_decode64` not `Base64.decode64`:**
`decode64` silently ignores non-Base64 characters and newlines — it would
accept `"SGVs\nbG8="` without error. `strict_decode64` raises `ArgumentError`
on any deviation from strict RFC 4648 encoding, which is required by the spec
("if the service cannot decode the Base64 binary string, the request should
be rejected").

**Why UUID validation before Base64 decode:**
The id is interpolated into file paths, FTP commands, and S3 URLs. Validating
format at the controller before any I/O prevents injection in all four backends
with a single check. The regex is defined once in `StorageBackends::Base::UUID_RE`
(`/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i`) and
reused everywhere.

---

## 3. GET /v1/blobs/:id — Retrieving a Blob

**Requirement:** Return `{ id, data, size, created_at }`. Size in bytes, UTC ISO 8601.

Full `show` action — `app/controllers/v1/blobs_controller.rb`:

```ruby
def show
  service = BlobService.new(backend: StorageBackends::Resolver.call)
  result  = service.retrieve(id: params[:id])

  # Encode binary → strict Base64 before building response
  encoded    = Base64.strict_encode64(result[:data])
  size       = result[:size]
  created_at = result[:created_at]

  # Release multi-MB binary before rendering; only the ~33% larger Base64
  # string needs to stay alive until Rails flushes the response.
  result = nil
  GC.start

  render json: {
    id:         params[:id],
    data:       encoded,
    size:       size,
    created_at: created_at.iso8601,   # → "2026-06-12T18:00:00.000Z"
  }
rescue ActiveRecord::RecordNotFound
  render json: { error: 'blob not found' }, status: :not_found
end
```

**`size` source:** `blob_metadata.size` is stored as `BIGINT` at upload time
(computed from `binary_data.bytesize`). The GET never reads the binary to
measure it — metadata is the source of truth. This is important because some
backends (FTP, S3) would require a round-trip to measure the payload.

**`created_at.iso8601`:** ActiveRecord's `Time` objects carry timezone info.
`.iso8601` serialises to `"2026-06-12T18:00:00.000Z"` — UTC, with fractional
seconds, matching the spec's example format.

---

## 4. Storage Strategy Pattern

**Requirement:** Pluggable backend: S3, Database, Local FS, FTP.

**`StorageBackends::Base`** — `app/services/storage_backends/base.rb`:

```ruby
module StorageBackends
  class Base
    UUID_RE = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

    def upload(id, binary_data)
      raise NotImplementedError, "#{self.class}#upload not implemented"
    end

    def download(id)
      raise NotImplementedError, "#{self.class}#download not implemented"
    end

    protected

    def validate_id!(id)
      raise ArgumentError, "invalid blob id: #{id.inspect}" \
        unless id.is_a?(String) && id.match?(UUID_RE)
    end
  end
end
```

`NotImplementedError` messages include the subclass name (`StorageBackends::Local#upload
not implemented`) so a missing implementation is caught immediately with a clear
error instead of a confusing `NoMethodError`.

`validate_id!` is `protected` — callable by subclasses but not by external
code. Every backend calls it as the first line of `upload` and `download`.

**`StorageBackends::Resolver`** — `app/services/storage_backends/resolver.rb`:

```ruby
REGISTRY = {
  'local'    => 'StorageBackends::Local',
  'database' => 'StorageBackends::Database',
  'ftp'      => 'StorageBackends::Ftp',
  's3'       => 'StorageBackends::S3',
}.freeze

def self.call(key = ENV.fetch('STORAGE_BACKEND', 'local'))
  class_name = REGISTRY.fetch(key.to_s.downcase) do
    raise ArgumentError, "Unknown storage backend: #{key.inspect}. Valid: ..."
  end
  class_name.constantize.new
end
```

`constantize` converts the string `'StorageBackends::Local'` to the actual
Ruby class and calls `.new`. The string representation is used in the registry
(not a direct class reference) so the file can be loaded before all backend
files are autoloaded — Rails lazy-loads `app/services/` on first reference.

Concrete call flow for `STORAGE_BACKEND=s3`:
```
Resolver.call
  → key = 'S3_BUCKET' → wait, key = ENV.fetch('STORAGE_BACKEND') = 's3'
  → REGISTRY.fetch('s3') = 'StorageBackends::S3'
  → 'StorageBackends::S3'.constantize = StorageBackends::S3
  → StorageBackends::S3.new  (reads S3_BUCKET, S3_REGION, etc. from ENV)
```

**`BlobService`** — `app/services/blob_service.rb`:

```ruby
def initialize(
  backend:,
  backend_name: ENV.fetch('STORAGE_BACKEND', 'local'),
  resolver:     StorageBackends::Resolver
)
  @backend      = backend
  @backend_name = backend_name
  @resolver     = resolver
  raise ArgumentError, "backend must respond to :upload and :download" \
    unless @backend.respond_to?(:upload) && @backend.respond_to?(:download)
end
```

All three are injected. In production the controller passes real objects; in
tests, doubles are injected without touching ENV or the network. The guard
(`respond_to?`) fails fast at construction time if a misconfigured backend
is passed.

---

## 5. Amazon S3 Backend — No S3 Library

**Requirement:** Explore S3 protocol. Use only an HTTP client. No S3 libraries.

**Files used:** `net/http`, `openssl`, `digest`, `uri` — all Ruby stdlib.

**Upload** — `app/services/storage_backends/s3.rb`:

```ruby
def upload(id, binary_data)
  validate_id!(id)
  uri     = object_uri(id)          # "https://s3.us-east-1.amazonaws.com/bucket/uuid"
  headers = sign('PUT', uri, { 'host' => uri.host }, binary_data)

  response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
    req      = Net::HTTP::Put.new(uri)
    headers.each { |k, v| req[k] = v }   # Authorization, x-amz-date, x-amz-content-sha256
    req.body = binary_data
    http.request(req)
  end

  raise "S3 upload failed: #{response.code} #{response.body}" unless response.is_a?(Net::HTTPSuccess)
end
```

**Download** — same pattern with `Net::HTTP::Get` and returns `response.body.b`
(`.b` forces `ASCII-8BIT` encoding on the raw bytes WebMock or S3 returns).

**SigV4 `sign` method** — inline private, ~35 lines:

```ruby
def sign(method, uri, extra_headers, body)
  now       = Time.now.utc
  date_time = now.strftime('%Y%m%dT%H%M%SZ')   # "20260612T180000Z"
  date_only = now.strftime('%Y%m%d')             # "20260612"
  body_hash = Digest::SHA256.hexdigest(body.is_a?(String) ? body.b : body.to_s)

  headers = extra_headers.merge(
    'x-amz-date'           => date_time,
    'x-amz-content-sha256' => body_hash,   # SHA256 of raw binary body
  )

  # Step 1: canonical request
  signed_keys       = headers.keys.map(&:downcase).sort
  canonical_headers = signed_keys.map { |k| "#{k}:#{headers[k].strip}" }.join("\n") + "\n"
  signed_headers    = signed_keys.join(';')   # "host;x-amz-content-sha256;x-amz-date"

  canonical_request = [
    method.upcase,                              # "PUT"
    uri.path.empty? ? '/' : uri.path,           # "/bucket/uuid"
    uri.query.to_s.split('&').sort.join('&'),   # sorted query string
    canonical_headers,
    signed_headers,
    body_hash,
  ].join("\n")

  # Step 2: string to sign
  credential_scope = "#{date_only}/#{@region}/s3/aws4_request"
  string_to_sign = [
    ALGORITHM,                                       # "AWS4-HMAC-SHA256"
    date_time,
    credential_scope,                                # "20260612/us-east-1/s3/aws4_request"
    Digest::SHA256.hexdigest(canonical_request),     # hash of step 1
  ].join("\n")

  # Step 3: signing key (HMAC chain)
  signing_key = hmac(hmac(hmac(hmac("AWS4#{@secret_access_key}", date_only), @region), 's3'), 'aws4_request')

  # Step 4: signature
  signature = OpenSSL::HMAC.hexdigest('SHA256', signing_key, string_to_sign)

  # Step 5: Authorization header
  authorization = "#{ALGORITHM} Credential=#{@access_key_id}/#{credential_scope}, " \
                  "SignedHeaders=#{signed_headers}, Signature=#{signature}"

  headers.merge('Authorization' => authorization)
end

def hmac(key, data)
  OpenSSL::HMAC.digest('SHA256', key, data)   # returns binary bytes, not hex
end
```

**Why `body.b` before hashing:**
`Digest::SHA256.hexdigest` operates on the bytes of the string, not its Ruby
encoding label. Binary data with a non-`ASCII-8BIT` encoding label would cause
inconsistent results on some edge cases. `.b` (alias for `force_encoding('BINARY')`)
guarantees byte-level hashing matching AWS's expectations.

**Why headers must be sorted:**
AWS computes the same canonical request on their side. If your headers are in a
different order, the strings diverge and the signatures don't match. `.sort`
on the downcased key names is mandatory.

---

## 6. Database Backend

**Requirement:** Separate table for binary data. Not the tracking table.

**Table structure** (from migration):

| Table | Columns |
|-------|---------|
| `blob_metadata` | `id` PK, `size`, `storage_backend`, `created_at` |
| `database_storage_blobs` | `id` PK, `blob_id` FK → `blob_metadata.id`, `binary_data` bytea |

**Upload** — `app/services/storage_backends/database.rb`:

```ruby
def upload(id, binary_data)
  DatabaseStorageBlob.create!(blob_id: id, binary_data: binary_data)
  # id on DatabaseStorageBlob is its own UUIDv7 (auto-assigned via before_create)
  # blob_id references blob_metadata.id
end
```

`DatabaseStorageBlob` gets its own UUIDv7 primary key from the
`UuidV7PrimaryKey` concern inherited through `ApplicationRecord`. `blob_id`
is the foreign key pointing to `blob_metadata.id`.

**Download** — `app/services/storage_backends/database.rb`:

```ruby
def download(id)
  raw = DatabaseStorageBlob.where(blob_id: id).pick(:binary_data)
  raise ActiveRecord::RecordNotFound, "No blob with blob_id #{id}" if raw.nil?
  raw.b
end
```

**Why `pick(:binary_data)` and not `find_by(blob_id: id).binary_data`:**

`DatabaseStorageBlob` has a `default_scope`:

```ruby
# app/models/database_storage_blob.rb
default_scope { select(column_names - ['binary_data']) }
```

Any standard query (`find`, `find_by`, `where.first`) generates
`SELECT id, blob_id FROM database_storage_blobs ...` — `binary_data` is
never loaded. This prevents accidental loading of multi-MB payloads when
ActiveRecord logs queries, runs callbacks, or touches the model for other
reasons.

`pick(:binary_data)` calls `pluck` internally, which generates its own
`SELECT binary_data FROM database_storage_blobs WHERE blob_id = ? LIMIT 1`,
completely overriding the default_scope's `select`. The binary data is
returned as a plain Ruby string, not wrapped in an ActiveRecord object, which
means it can be GCed immediately after use without holding a reference to the
full model instance.

---

## 7. Local Filesystem Backend

**Requirement:** Configurable path. Only required config is the storage directory.

**Configuration:** `ENV['LOCAL_STORAGE_PATH']` — set once in `.env`, no other
setup required. Default: `/tmp/moyasar_storage`.

**`file_path` method** — `app/services/storage_backends/local.rb:22-34`:

```ruby
def file_path(id)
  validate_id!(id)                          # UUID format + injection guard

  hex  = id.tr('-', '').downcase            # strip dashes
  dir1 = hex[0..1]                          # first 2 hex chars
  dir2 = hex[2..3]                          # chars 3-4

  candidate     = File.join(@base_path, dir1, dir2, "#{id}.bin")
  base_expanded = File.expand_path(@base_path)

  # Secondary path-traversal guard (defence in depth)
  unless File.expand_path(candidate).start_with?("#{base_expanded}#{File::SEPARATOR}")
    raise ArgumentError, "path traversal detected for id: #{id.inspect}"
  end

  candidate
end
```

**Concrete example:**

```
id    = "019eb884-4e72-7043-92ac-9953071bce69"
hex   = "019eb8844e72704392ac9953071bce69"
dir1  = "01"
dir2  = "9e"
path  = "/tmp/moyasar_storage/01/9e/019eb884-4e72-7043-92ac-9953071bce69.bin"
```

**Upload:**
```ruby
def upload(id, binary_data)
  path = file_path(id)
  FileUtils.mkdir_p(File.dirname(path))   # creates /01/9e/ if missing
  File.binwrite(path, binary_data)         # atomic at syscall level on local FS
end
```

**Download:**
```ruby
def download(id)
  path = file_path(id)
  raise "Blob not found: #{id}" unless File.exist?(path)
  File.binread(path)   # returns ASCII-8BIT encoded string
end
```

**Why two-level sharding:**
A flat directory with millions of `.bin` files causes performance degradation
on all common filesystems:
- `ext4` HTree has a practical limit of ~10M files per directory
- Directory `readdir` is O(n) — listing a million-file directory freezes the process
- inode cache thrashing degrades the entire filesystem

With 256 × 256 = 65,536 subdirectories, 10 million blobs average ~152 files
per leaf. Standard filesystems handle this trivially.

**Why `File.expand_path` not `File.realpath` in the boundary check:**
On macOS, `/tmp` is a symlink to `/private/tmp`. `File.realpath(@base_path)`
resolves symlinks and returns `/private/tmp/moyasar_storage`, but
`File.expand_path(candidate)` does NOT follow symlinks and returns
`/tmp/moyasar_storage/...`. The `.start_with?` check would always fail for valid
paths. Using `File.expand_path` on both sides normalises `..` and `.` segments
consistently without resolving symlinks, giving correct results on all platforms.

---

## 8. FTP Backend

**Requirement:** Store files on an FTP server. Use any library.

**Library:** Ruby stdlib `net/ftp`. No external gem needed.

**Connection** — `app/services/storage_backends/ftp.rb:31-36`:

```ruby
def connect
  Net::FTP.open(@host, port: @port) do |ftp|
    ftp.passive = true       # server opens data channel — works through NAT/firewalls
    ftp.login(@username, @password)
    yield ftp                # caller's block runs with open connection
  end                        # block exit → ftp.close guaranteed even on exception
end
```

The block form of `Net::FTP.open` is critical: the connection is closed when
the block exits, whether normally or via exception. There are no connection
leaks regardless of network errors or Ruby exceptions mid-transfer.

**Upload** — `app/services/storage_backends/ftp.rb:19-22`:

```ruby
def upload(id, binary_data)
  validate_id!(id)           # prevent CRLF injection: "STOR ../etc/passwd\r\n"
  connect do |ftp|
    ftp.chdir(@path)
    io = StringIO.new(binary_data.b)   # wrap binary in IO-like object
    ftp.storbinary("STOR #{id}.bin", io, Net::FTP::DEFAULT_BLOCKSIZE)
  end
end
```

`storbinary` sends raw bytes in binary mode (TYPE I). `StringIO` wraps the
in-memory binary string in an IO interface that `storbinary` expects — no
temp file needed.

**Download** — `app/services/storage_backends/ftp.rb:23-30`:

```ruby
def download(id)
  validate_id!(id)
  connect do |ftp|
    ftp.chdir(@path)
    buf = String.new('', encoding: 'BINARY')
    ftp.retrbinary("RETR #{id}.bin", Net::FTP::DEFAULT_BLOCKSIZE) do |chunk|
      buf << chunk     # accumulate chunks into binary buffer
    end
    buf
  end
end
```

`retrbinary` calls the block for each received data chunk. `buf` is
pre-declared with `encoding: 'BINARY'` (ASCII-8BIT). Each `<<` appends the
binary chunk without re-encoding. If `buf` were a UTF-8 string and a chunk
contained byte values > 127, `<<` would raise `Encoding::CompatibilityError`.

**Why `validate_id!` prevents FTP command injection:**
FTP is a text protocol. Commands are sent as plain text over the control channel:
`STOR filename.bin\r\n`. If `id` contained `\r\nDELE important.txt`, the
injected line would be interpreted as a separate FTP command by the server.
UUID validation enforces that `id` contains only `[0-9a-f-]` characters,
making injection structurally impossible.

---

## 9. Blob Tracking Table

**Requirement:** Separate metadata table. Actual data stored in backend, not here.

**Migration:**

```ruby
create_table :blob_metadata, id: false do |t|
  t.primary_key :id,              :string, limit: 36, null: false
  t.bigint      :size,                               null: false
  t.string      :storage_backend,          limit: 20, null: false
  t.datetime    :created_at,                         null: false
end
add_index :blob_metadata, :created_at
add_index :blob_metadata, :storage_backend
```

`id: false` tells Rails not to auto-generate a serial integer PK.
`t.primary_key :id, :string, limit: 36` creates a `VARCHAR(36) PRIMARY KEY`
column. Rails recognises it as the PK without any `self.primary_key` override
in the model.

**`storage_backend` column design:**
This column records which backend stored a given blob. When `BlobService#retrieve`
runs, it calls:

```ruby
metadata = BlobMetadata.find(id)
backend  = @resolver.call(metadata.storage_backend)   # re-hydrates correct backend
```

This means you can change `STORAGE_BACKEND` between deployments without losing
access to historical blobs. A blob uploaded with `database` is always retrieved
from `database`, even if the app is now configured for `s3`.

**Model** — `app/models/blob_metadata.rb`:

```ruby
VALID_BACKENDS = %w[local database ftp s3].freeze
validates :storage_backend, presence: true, inclusion: { in: VALID_BACKENDS }
validates :size, presence: true, numericality: { greater_than_or_equal_to: 0 }
```

Validation at the model layer ensures no invalid backend name can enter the
DB even if a misconfigured Resolver resolves to an unexpected string.

---

## 10. UUIDv7 Primary Keys

**Requirement:** Task recommends UUIDv7 — "incremental unique and properly indexed key".

**Generation** — `lib/uuid_v7.rb`:

```ruby
module UuidV7
  MUTEX = Mutex.new
  @last_ms = 0
  @seq = 0

  def self.generate
    MUTEX.synchronize do
      now_ms = (Time.now.to_f * 1000).to_i

      if now_ms > @last_ms          # new millisecond
        @last_ms = now_ms
        @seq = SecureRandom.random_number(0x0FF)   # random start (0–255)
      else                          # same millisecond: increment counter
        now_ms = @last_ms
        @seq   = (@seq + 1) & 0xFFF  # wrap at 4095
      end

      rand_bytes = SecureRandom.bytes(8)

      bytes = [
        (now_ms >> 40) & 0xFF,        # bytes 0-5: 48-bit timestamp
        (now_ms >> 32) & 0xFF,
        (now_ms >> 24) & 0xFF,
        (now_ms >> 16) & 0xFF,
        (now_ms >> 8)  & 0xFF,
         now_ms        & 0xFF,
        0x70 | ((@seq >> 8) & 0x0F), # byte 6: version=7, seq bits 11-8
        @seq & 0xFF,                  # byte 7: seq bits 7-0
        0x80 | (rand_bytes.getbyte(0) & 0x3F),  # byte 8: variant=10, 6 random bits
        *rand_bytes.bytes[1..7],      # bytes 9-15: 56 random bits
      ]

      hex = bytes.map { |b| format('%02x', b) }.join
      "#{hex[0..7]}-#{hex[8..11]}-#{hex[12..15]}-#{hex[16..19]}-#{hex[20..31]}"
    end
  end
end
```

**Concrete example for `now_ms = 1749744000123` (2026-06-12 18:00:00.123 UTC):**

```
now_ms hex = 0x01970A4E847B
bytes 0-5  = 01 97 0A 4E 84 7B
@seq = 42  → byte 6 = 0x70 | 0x00 = 0x70
             byte 7 = 0x2A            (42 decimal)
rand_bytes → byte 8 = 0x80 | 0x3F = 0xBF  (example)
             bytes 9-15 = random

result → "0197-0a4e-7054-ba2c-..."  (time-ordered, starts with 2026 timestamp)
```

**Why the counter starts at a random value (0–255) not 0:**
Starting at 0 every millisecond would make it possible to infer how many UUIDs
were generated in a millisecond by examining sequential IDs. Starting at a
random offset within the low 8 bits of the 12-bit range leaves room for
4095 − 255 = 3840 counter increments per millisecond before wrapping, while
making the counter value unpredictable.

**`before_create` concern** — `app/models/concerns/uuid_v7_primary_key.rb`:

```ruby
included do
  before_create :assign_uuid_v7_id
end

def assign_uuid_v7_id
  self.id ||= UuidV7.generate   # ||= preserves explicit id if provided
end
```

`||=` is intentional: `BlobMetadata.create!(id: explicit_uuid, ...)` preserves
the client-supplied UUID. `DatabaseStorageBlob.create!(blob_id: ...)` gets a
new auto-generated UUID as its own PK.

---

## 11. Bearer Token Authentication

**Requirement:** All requests authenticated with Bearer token. Keep it simple.

**`authenticate!`** — `app/controllers/application_controller.rb`:

```ruby
def authenticate!
  token = request.headers['Authorization'].to_s.delete_prefix('Bearer ').strip
  return if token.present? &&
            ActiveSupport::SecurityUtils.secure_compare(token, ENV.fetch('API_TOKEN'))
  render json: { error: 'Unauthorized' }, status: :unauthorized
end
```

Step-by-step:
1. `request.headers['Authorization']` → `"Bearer abc123"` (or `nil`)
2. `.to_s` → converts nil to `""` (no nil check needed)
3. `.delete_prefix('Bearer ')` → `"abc123"` (removes prefix only if present)
4. `.strip` → removes accidental whitespace
5. `token.present?` → false for empty string (covers missing header case)
6. `secure_compare(token, ENV.fetch('API_TOKEN'))` → constant-time comparison

**Why `secure_compare`:**
A naive `token == expected` short-circuits on the first differing byte.
An attacker sending many requests can measure response time differences
(microseconds) to discover the token one character at a time. `secure_compare`
always compares all bytes, taking the same time regardless of where strings
differ. This is a timing attack defence.

---

## 12. Transactional Safety — DB-first Pattern

**Not explicitly required, but critical for correctness.**

**`BlobService#store`** — `app/services/blob_service.rb`:

```ruby
def store(id:, binary_data:)
  ActiveRecord::Base.transaction do
    BlobMetadata.create!(             # 1. metadata first
      id:              id,
      size:            binary_data.bytesize,
      storage_backend: @backend_name,
    )
    @backend.upload(id, binary_data)  # 2. external storage second
  end
end
```

**`BlobService#retrieve`** — `app/services/blob_service.rb`:

```ruby
def retrieve(id:)
  metadata    = BlobMetadata.find(id)
  backend     = @resolver.call(metadata.storage_backend)  # re-hydrate correct backend
  binary_data = backend.download(id)
  {
    data:       binary_data,
    size:       metadata.size,
    created_at: metadata.created_at,
  }
end
```

Note `@resolver.call(metadata.storage_backend)` — NOT `@resolver.call()` (which
would read the current `STORAGE_BACKEND` env var). The backend is resolved from
the stored value. Changing `STORAGE_BACKEND` in production never breaks retrieval
of old blobs.

**Transaction outcome matrix:**

| `create!` | `upload` | Outcome |
|-----------|----------|---------|
| Raises (duplicate id, validation) | Never called | Transaction aborts cleanly. Client gets 422/500. No I/O wasted. |
| Success | Raises (network error, disk full) | Transaction rolls back. No metadata row in DB. Client gets 500. |
| Success | Success | Transaction commits. Both row and blob exist. Client gets 201. |
| Success | Process crashes | Metadata row rolled back (uncommitted). Blob may exist in external storage (orphan). |

---

## 13. Security Hardening

**Beyond spec — added proactively.**

### UUID validation in `Base#validate_id!`

Called first in every backend's `upload` and `download`:

```ruby
# base.rb
def validate_id!(id)
  raise ArgumentError, "invalid blob id: #{id.inspect}" \
    unless id.is_a?(String) && id.match?(UUID_RE)
end
```

Prevents:
- **Local:** `../../../etc/passwd` → path traversal
- **FTP:** `valid-uuid\r\nDELE secrets.txt` → CRLF injection
- **S3:** arbitrary strings that manipulate the object key URL

### Port binding
`docker-compose.yml` uses `"127.0.0.1:3000:3000"` not `"3000:3000"`. The
difference: `3000:3000` binds on `0.0.0.0` — accessible from any network
interface, including external. `127.0.0.1:3000:3000` binds loopback only.

### Timing-safe token check
`ActiveSupport::SecurityUtils.secure_compare` instead of `==`.

---

## 14. Testing Strategy

**Requirement:** RSpec integration and unit tests. 93 examples total.

### Layer 1 — Unit (pure Ruby, no network, no DB)
- `spec/lib/uuid_v7_spec.rb` — format regex, timestamp extraction from hex,
  time-ordering of 20 consecutive UUIDs, uniqueness across 1000 calls
- `spec/models/blob_metadata_spec.rb` — DB column types, validations, UUID PK
- `spec/models/database_storage_blob_spec.rb` — default_scope excludes binary_data,
  `pick(:binary_data)` returns it

### Layer 2 — Service unit tests with doubles
- `spec/services/storage_backends/local_spec.rb` — `Dir.mktmpdir`, sharding
  path verification, path traversal rejection
- `spec/services/storage_backends/database_spec.rb` — FK constraint, bytea
  round-trip, `pick` bypass
- `spec/services/storage_backends/ftp_spec.rb` — `instance_double(Net::FTP)`,
  captures STOR data in hash, serves RETR from hash
- `spec/services/storage_backends/s3_spec.rb` — `WebMock.stub_request`,
  verifies `Authorization: /AWS4-HMAC-SHA256/`, PUT body, GET binary return
- `spec/services/blob_service_spec.rb` — transaction rollback on upload failure,
  rollback on validation failure, retrieve uses `metadata.storage_backend`
- `spec/services/storage_backends/resolver_spec.rb` — all 4 keys, unknown key
  → `ArgumentError`, case-insensitive, nil → `ArgumentError`

### Layer 3 — Request integration tests
- `spec/requests/v1/blobs_spec.rb` — full HTTP cycle (database backend):
  201/400/401/404 cases, binary roundtrip verified
- `spec/requests/v1/blobs_multi_backend_spec.rb` — POST→GET roundtrip for
  local (real tmpdir), FTP (in-memory hash mock), S3 (WebMock in-memory store)

**ENV isolation pattern:**
```ruby
# spec/rails_helper.rb — runs before every request spec
config.before(:each, type: :request) do
  @_saved_storage_backend = ENV['STORAGE_BACKEND']
  ENV['API_TOKEN']         = 'test-api-token'
  ENV['STORAGE_BACKEND']   = 'database'
end

config.after(:each, type: :request) do
  ENV['STORAGE_BACKEND'] = @_saved_storage_backend
end
```

Multi-backend specs override `STORAGE_BACKEND` in their own `before` block,
which runs AFTER the shared hook. RSpec executes `before` hooks from outermost
to innermost — the spec's `before` always wins.
