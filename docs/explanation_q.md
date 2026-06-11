# Principal Engineer Review Questions — Moyasar Simple Drive

Questions covering design decisions, Ruby/Rails depth, and architectural
trade-offs. Answers should reference specific files and line numbers.

---

## Strategy Pattern & Architecture

**Q1.** `StorageBackends::Resolver` uses `class_name.constantize.new` to
instantiate backends. What are the risks of `constantize` with user-supplied
input in a Rails application, and why is it safe here?

**Q2.** `BlobService` accepts `backend:`, `backend_name:`, and `resolver:` as
constructor arguments. Why are all three injected rather than reading
`ENV['STORAGE_BACKEND']` inside the methods? What does this enable in tests
that would be difficult otherwise?

**Q3.** `StorageBackends::Base` defines `upload` and `download` as methods that
raise `NotImplementedError` rather than using Ruby's module system
(`include`, `extend`, abstract interfaces via `def method = raise`). What is the
practical difference between these approaches in Ruby, and when would you choose
each?

**Q4.** The task says "single interface for multiple storage backends". The
current implementation returns the raw result of `backend.download(id)` in
`BlobService#retrieve`. If you needed to add metadata to the download result
(e.g. content-type, ETag) without breaking existing backends, how would you
extend the interface cleanly?

**Q5.** Why does the `s3` backend use inline private methods for SigV4 signing
rather than a separate `AwsSigV4Signer` class, when Phase 3 of the spec
originally called for a standalone class? What YAGNI trade-off does this reflect,
and when would extracting it become justified?

---

## Ruby Internals & Memory

**Q6.** `GC.start` is called in the controller after storing and retrieving
large payloads. What does `GC.start` actually do in MRI Ruby? Is it a blocking
call? Does it guarantee the memory is freed? What would be a more effective
memory management strategy for a high-throughput binary storage API?

**Q7.** `binary_data = nil` is assigned before `GC.start`. Why is this
necessary? In what situations would Ruby's GC be unable to collect an object
even after `GC.start` is called?

**Q8.** `DatabaseStorageBlob` uses `default_scope { select(column_names -
['binary_data']) }`. What are the known pitfalls of `default_scope` in Rails,
and why is it appropriate here despite those pitfalls? How does `pick(:binary_data)`
bypass the default_scope?

**Q9.** The `UuidV7` module uses a `Mutex` for the monotonic counter. Puma
runs multiple threads. What happens to the UUID counter across Puma workers
(multiple processes vs. threads)? Is there a risk of UUID collisions between
Puma workers on the same machine?

**Q10.** `StorageBackends::Local#file_path` uses `File.expand_path` on both
sides of the path traversal check rather than `File.realpath`. What is the
difference between them, and why does `File.realpath` cause false positives on
macOS that `File.expand_path` avoids?

---

## AWS SigV4 & HTTP

**Q11.** The canonical request requires query parameters to be sorted
lexicographically. The canonical headers require header values to have inner
whitespace collapsed to a single space after stripping. Why do these
normalization rules exist in AWS SigV4, and what class of attack would a
missing normalization step enable?

**Q12.** SigV4 embeds the SHA-256 hash of the request body in the
`x-amz-content-sha256` header, which is then included in the canonical request
and signed. What does this protect against that signing only the URL and
headers would not?

**Q13.** The S3 backend uses `Net::HTTP.start` (which opens a new TCP
connection) on every upload and download. What is the performance cost of this,
and how would you add connection reuse without introducing thread-safety issues
in a multi-threaded Puma environment?

**Q14.** `x-amz-date` is read from `Time.now.utc` inside the `sign` method.
AWS rejects requests where the date differs from the server's clock by more
than 15 minutes. What monitoring would you add to detect clock skew issues
before they cause S3 request failures in production?

---

## Database & ActiveRecord

**Q15.** `blob_metadata` is created inside `ActiveRecord::Base.transaction`
before `backend.upload`. Explain why this is DB-first rather than upload-first.
What data integrity guarantee does this provide, and what gap remains for
external (non-DB) backends?

**Q16.** The `blob_metadata.storage_backend` column is VARCHAR(20) with a
model-level `inclusion` validator. What happens if you change the active backend
from `local` to `database` mid-deployment, then roll back to `local`? Are any
records left in an inconsistent state?

**Q17.** The `database_storage_blobs.binary_data` column is PostgreSQL `bytea`.
At what file size does storing binary data in `bytea` become a problem for
PostgreSQL? What are the specific failure modes (WAL bloat, TOAST, vacuum
performance, backup size), and what would you use instead for a production
object-storage product?

**Q18.** `BlobMetadata` has `created_at` but no `updated_at`. The migration
uses `t.datetime :created_at, null: false` without `t.timestamps`. How does
Rails normally handle `updated_at` if the column does not exist, and why is
it correct to omit it here?

---

## Testing

**Q19.** The FTP integration tests in `blobs_multi_backend_spec.rb` use an
in-memory Ruby hash (`ftp_store`) as a fake FTP "server". This is a test
double, not a real FTP server. What class of bug would this double miss that a
real FTP server (like the `stilliard/pure-ftpd` in docker-compose) would catch?
Under what circumstances would you switch to running real infrastructure in CI?

**Q20.** `spec/rails_helper.rb` uses `before(:each, type: :request)` and
`after(:each, type: :request)` hooks to manage `ENV` values. Multi-backend
tests override these values in their own `before` blocks. Explain the RSpec
hook execution order that makes this work correctly. What would break if the
multi-backend tests used `around` hooks instead of `before`/`after`?

**Q21.** `DatabaseStorageBlob.unscoped` is used in the database backend spec:
`change(DatabaseStorageBlob.unscoped, :count)`. Why is `.unscoped` necessary
here, and what would happen to the count assertion if the default_scope were
not bypassed?

**Q22.** The `BlobService` spec uses `instance_double(StorageBackends::Base)`
for the backend double and `class_double(StorageBackends::Resolver)` for the
resolver double. What is the difference between `instance_double` and
`class_double`, and why is the resolver correctly represented by `class_double`
rather than `instance_double`?

---

## Security

**Q23.** `validate_id!` in `StorageBackends::Base` protects against path
traversal and FTP command injection by enforcing UUID format. What would happen
if a future backend stored blobs in a key-value store (e.g. Redis) and used
`id` directly as the key? Would `validate_id!` be sufficient protection, or
would you need additional sanitization?

**Q24.** The API uses a single static Bearer token in `ENV['API_TOKEN']`.
Describe two production-grade authentication schemes you would use instead if
this API were exposed to multiple tenants, and explain the trade-offs of each
relative to the current approach.

**Q25.** `ActiveSupport::SecurityUtils.secure_compare` prevents timing attacks
on the token check. However, if `API_TOKEN` is not set in the environment,
`ENV.fetch('API_TOKEN')` raises `KeyError` before any comparison happens.
Is this a security concern? What information does a raised `KeyError` leak to
an attacker, and how would you handle it?

---

## Operational & Scalability

**Q26.** The `local` backend stores files on the filesystem of the Rails app
container. What happens to stored files when `docker compose down -v` is run
(volumes removed)? How is the `docker-compose.yml` configured to prevent this,
and what additional safeguard would you add?

**Q27.** `blob_metadata.storage_backend` allows retrieving a blob from whichever
backend stored it, even if the current `STORAGE_BACKEND` env var has changed.
If you decommission the FTP server (shut it down permanently), what happens to
blobs stored there, and what tooling would you build to migrate them to a new
backend without downtime?

**Q28.** The S3 backend does not retry on transient HTTP errors (5xx from S3,
network timeouts). Where in the current architecture would you add retry logic
with exponential back-off, and how would you avoid retrying the DB `create!`
when only the upload step fails?

**Q29.** This application is API-only (`config.api_only = true`). Puma is
configured with the default thread and worker settings. For a production
deployment handling primarily large binary uploads (50–100 MB each), would you
increase or decrease the number of Puma workers and threads? Justify your answer
considering Ruby's GIL, memory per worker, and I/O-bound vs. CPU-bound work.

**Q30.** The `UuidV7` module's monotonic counter resets with a new random start
value each time a new millisecond begins (`@seq = SecureRandom.random_number(0x0FF)`).
Why does it start at a random value within the range rather than at 0, and how
does this affect the theoretical maximum throughput of UUID generation (in
UUIDs per millisecond) before collisions become possible?
