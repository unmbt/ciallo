///|
const BLOB_STREAM_CHUNK_SIZE : Int32 = 65536

///|
/// Errors raised by `BlobStore` implementations and key/content-type validators.
#non_exhaustive
#derive(Eq, Debug)
pub(all) suberror BlobError {
  InvalidKey(String)
  TooLarge(Int64)
  UnsupportedMime(String)
  StorageFailure(String)
}

///|
/// Stored binary blob payload along with its MIME `content_type`.
#derive(Eq, Debug)
pub(all) struct BlobObject {
  content_type : String
  data : Bytes
}

///|
pub fn BlobObject::BlobObject(
  content_type~ : String = "application/octet-stream",
  data~ : Bytes,
) -> BlobObject {
  { content_type, data, }
}

///|
/// Metadata describing a stored blob object without loading its payload bytes.
#derive(Eq, Debug)
pub(all) struct BlobMeta {
  content_type : String
  size : Int64
  etag : String?
  last_modified_ms : Int64?
}

///|
pub fn BlobMeta::BlobMeta(
  content_type~ : String = "application/octet-stream",
  size~ : Int64 = 0L,
  etag? : String,
  last_modified_ms? : Int64,
) -> BlobMeta {
  { content_type, size, etag, last_modified_ms, }
}

///|
/// Platform-neutral writable blob/attachment storage abstraction.
///
/// `head`, `put_stream`, and `get_stream` provide default implementations over `put`/`get`
/// so existing `BlobStore` implementations remain 100% source-compatible while native FS,
/// Node/Bun FS, Memory, R2, and S3 stores override them with bounded 64KiB streaming I/O.
pub(open) trait BlobStore {
  async fn put(Self, key~ : String, content_type~ : String, data~ : Bytes) -> Unit raise BlobError
  async fn get(Self, key~ : String) -> BlobObject? raise BlobError
  async fn delete(Self, key~ : String) -> Unit raise BlobError
  async fn head(Self, key~ : String) -> BlobMeta? raise BlobError = _
  async fn put_stream(
    Self,
    key~ : String,
    content_type~ : String,
    content_length? : Int64,
    stream~ : @http.ByteStream,
  ) -> BlobMeta raise BlobError = _
  async fn get_stream(Self, key~ : String, range? : @http.ByteRange) -> (
    BlobMeta,
    @http.ByteStream,
  )? raise BlobError = _
}

///|
fn clamp_range_bounds(
  total_size : Int64,
  range : @http.ByteRange?,
) -> (Int64, Int64) {
  if total_size <= 0L {
    return (0L, 0L)
  }
  match range {
    None => (0L, total_size)
    Some(r) => {
      if r.start < 0L || r.start >= total_size || r.end < r.start {
        return (0L, 0L)
      }
      let end_incl = if r.end >= total_size { total_size - 1L } else { r.end }
      (r.start, end_incl - r.start + 1L)
    }
  }
}

///|
fn bytes_to_chunked_stream(
  data : Bytes,
  range? : @http.ByteRange,
  chunk_size~ : Int32 = BLOB_STREAM_CHUNK_SIZE,
) -> @http.ByteStream {
  let eff_chunk = if chunk_size < 1 {
    BLOB_STREAM_CHUNK_SIZE
  } else {
    chunk_size
  }
  let total = data.length().to_int64()
  let (start64, len64) = clamp_range_bounds(total, range)
  let start = start64.to_int()
  let end_excl = (start64 + len64).to_int()
  let pos : Ref[Int32] = { val: start, }
  let cancelled : Ref[Bool] = { val: false, }
  @http.ByteStream::ByteStream(
    next_chunk=() => {
      if cancelled.val || pos.val >= end_excl {
        return None
      }
      let rem = end_excl - pos.val
      let take = if rem > eff_chunk { eff_chunk } else { rem }
      let chunk = data[pos.val:pos.val + take].to_owned()
      pos.val = pos.val + take
      Some(chunk)
    },
    cancel=_ => {
      cancelled.val = true
      pos.val = end_excl
    },
  )
}

///|
async fn read_stream_bounded(
  stream : @http.ByteStream,
  max_bytes : Int64?,
  content_length : Int64?,
) -> Bytes raise BlobError {
  match content_length {
    Some(len) if len < 0L => {
      (stream.cancel)("negative content_length")
      raise BlobError::StorageFailure("content_length must not be negative")
    }
    Some(len) =>
      match max_bytes {
        Some(limit) if limit < 0L || len > limit => {
          (stream.cancel)("payload too large")
          raise BlobError::TooLarge(len)
        }
        _ => ()
      }
    None => ()
  }
  let buf : Array[Byte] = []
  let mut total : Int64 = 0L
  for ;; {
    let chunk_opt = (stream.next_chunk)() catch {
      err => {
        (stream.cancel)("stream read error")
        raise BlobError::StorageFailure("failed reading upload stream: \{err}")
      }
    }
    match chunk_opt {
      None => break
      Some(chunk) => {
        if chunk.is_empty() {
          continue
        }
        total += chunk.length().to_int64()
        match max_bytes {
          Some(limit) if limit < 0L || total > limit => {
            (stream.cancel)("payload too large")
            raise BlobError::TooLarge(total)
          }
          _ => ()
        }
        for i in 0..<chunk.length() {
          buf.push(chunk[i])
        }
      }
    }
  }
  Bytes::from_array(buf)
}

///|
impl BlobStore with fn head(self, key~ : String) -> BlobMeta? raise BlobError {
  match self.get(key~) {
    Some(obj) =>
      Some(
        BlobMeta::BlobMeta(
          content_type=obj.content_type,
          size=obj.data.length().to_int64(),
        ),
      )
    None => None
  }
}

///|
impl BlobStore with fn put_stream(
  self,
  key~ : String,
  content_type~ : String,
  content_length? : Int64,
  stream~ : @http.ByteStream,
) -> BlobMeta raise BlobError {
  validate_blob_key(key)
  let ct = normalize_content_type(content_type)
  let data = read_stream_bounded(stream, None, content_length)
  self.put(key~, content_type=ct, data~)
  BlobMeta::BlobMeta(
    content_type=ct,
    size=data.length().to_int64(),
    etag="\"\{@crypto.sha256_hex(data[:])}\"",
  )
}

///|
impl BlobStore with fn get_stream(self, key~ : String, range? : @http.ByteRange) -> (
  BlobMeta,
  @http.ByteStream,
)? raise BlobError {
  match self.get(key~) {
    Some(obj) => {
      let meta = BlobMeta::BlobMeta(
        content_type=obj.content_type,
        size=obj.data.length().to_int64(),
        etag="\"\{@crypto.sha256_hex(obj.data[:])}\"",
      )
      Some((meta, bytes_to_chunked_stream(obj.data, range?)))
    }
    None => None
  }
}

///|
/// Strongly-typed DI / per-request `Env` context key for `&BlobStore`.
pub let blob_store_key : @runtime.ContextKey[&BlobStore] = @runtime.ContextKey::ContextKey(
  "ciallo.blob.store",
  missing_status=503,
  missing_detail="BlobStore is not configured",
)

///|
fn is_windows_reserved_device_name(seg : StringView) -> Bool {
  let s = seg.to_owned()
  let base = match s.find(".") {
    Some(idx) => s[:idx].to_owned().to_lower()
    None => s.to_lower()
  }
  match base {
    "con"
    | "prn"
    | "aux"
    | "nul"
    | "com1"
    | "com2"
    | "com3"
    | "com4"
    | "com5"
    | "com6"
    | "com7"
    | "com8"
    | "com9"
    | "lpt1"
    | "lpt2"
    | "lpt3"
    | "lpt4"
    | "lpt5"
    | "lpt6"
    | "lpt7"
    | "lpt8"
    | "lpt9" => true
    _ => false
  }
}

///|
/// Validates a blob key against path traversal, drive/stream colons, backslashes,
/// NUL/control bytes, leading/trailing slashes, empty/dot segments, Windows
/// trailing dot/space collisions, and Windows reserved device names.
pub fn validate_blob_key(key : String) -> Unit raise BlobError {
  if key.is_empty() || key.has_prefix("/") || key.has_suffix("/") {
    raise BlobError::InvalidKey(key)
  }
  for ch in key {
    let code = ch.to_int()
    if ch == '\\' || ch == ':' || code < 32 || code == 127 {
      raise BlobError::InvalidKey(key)
    }
  }
  if key.contains("..") {
    raise BlobError::InvalidKey(key)
  }
  for seg in key.split("/") {
    if seg.is_empty() ||
      seg == "." ||
      seg == ".." ||
      seg.has_suffix(".") ||
      seg.has_suffix(" ") ||
      is_windows_reserved_device_name(seg) {
      raise BlobError::InvalidKey(key)
    }
  }
}

///|
fn normalize_content_type(raw : String) -> String raise BlobError {
  for ch in raw {
    let code = ch.to_int()
    if ch == '\r' || ch == '\n' || code == 0 || code < 32 || code == 127 {
      raise BlobError::UnsupportedMime(raw)
    }
  }
  let trimmed = raw.trim().to_owned()
  if trimmed.is_empty() {
    "application/octet-stream"
  } else {
    trimmed
  }
}

///|
fn sanitize_read_content_type(raw : String) -> String {
  for ch in raw {
    let code = ch.to_int()
    if ch == '\r' || ch == '\n' || code < 32 || code == 127 {
      return "application/octet-stream"
    }
  }
  let trimmed = raw.trim().to_owned()
  if trimmed.is_empty() {
    "application/octet-stream"
  } else {
    trimmed
  }
}

///|
fn check_blob_size(data : Bytes, max_bytes : Int64?) -> Unit raise BlobError {
  match max_bytes {
    Some(limit) => {
      let size = data.length().to_int64()
      if limit < 0L || size > limit {
        raise BlobError::TooLarge(size)
      }
    }
    None => ()
  }
}

///|
/// Maps a `BlobError` to an RFC 9457 (`application/problem+json`) HTTP response.
pub fn map_blob_error(
  err : BlobError,
  trace_id? : String,
  instance? : String,
) -> @http.Response {
  let http_err = match err {
    BlobError::InvalidKey(key) =>
      @core.HttpError::BadRequest("Invalid blob key: \{key}", loc=None)
    BlobError::TooLarge(size) =>
      @core.HttpError::Custom(
        status=413,
        code="PAYLOAD_TOO_LARGE",
        message="Blob payload size (\{size} bytes) exceeds maximum allowed size",
        extensions=None,
        loc=None,
      )
    BlobError::UnsupportedMime(mime) =>
      @core.HttpError::UnsupportedMediaType(
        "Unsupported blob content type: \{mime}",
        loc=None,
      )
    BlobError::StorageFailure(msg) =>
      @core.HttpError::InternalError("Blob storage failure: \{msg}", loc=None)
  }
  http_err.to_response(trace_id?, instance?)
}

///|
/// Ready-to-use `on_error` mapper for `App::on_error(blob_error_mapper)`.
pub async fn blob_error_mapper(
  ctx : @core.Context,
  err : Error,
) -> @http.Response? {
  @async.pause()
  let maybe_blob : BlobError? = match err {
    BlobError::InvalidKey(k) => Some(BlobError::InvalidKey(k))
    BlobError::TooLarge(n) => Some(BlobError::TooLarge(n))
    BlobError::UnsupportedMime(m) => Some(BlobError::UnsupportedMime(m))
    BlobError::StorageFailure(s) => Some(BlobError::StorageFailure(s))
    _ => None
  }
  match maybe_blob {
    Some(blob_err) =>
      Some(
        map_blob_error(
          blob_err,
          trace_id=ctx.trace_id(),
          instance=ctx.request().url.path,
        ),
      )
    None => None
  }
}

///|
/// Cross-target in-memory `BlobStore` for unit and integration testing.
pub struct MemoryBlobStore {
  priv items : Map[String, (BlobObject, BlobMeta)]
  priv max_bytes : Int64?
  priv clock : &@runtime.Clock
}

///|
pub fn MemoryBlobStore::MemoryBlobStore(
  max_bytes? : Int64,
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
) -> MemoryBlobStore {
  { items: Map([]), max_bytes, clock, }
}

///|
pub fn MemoryBlobStore::len(self : MemoryBlobStore) -> Int32 {
  self.items.length()
}

///|
pub fn MemoryBlobStore::contains(self : MemoryBlobStore, key : String) -> Bool {
  self.items.contains(key)
}

///|
pub impl BlobStore for MemoryBlobStore with fn put(
  self,
  key~ : String,
  content_type~ : String,
  data~ : Bytes,
) -> Unit raise BlobError {
  validate_blob_key(key)
  let ct = normalize_content_type(content_type)
  check_blob_size(data, self.max_bytes)
  let meta = BlobMeta::BlobMeta(
    content_type=ct,
    size=data.length().to_int64(),
    etag="\"\{@crypto.sha256_hex(data[:])}\"",
    last_modified_ms=self.clock.now_ms(),
  )
  self.items[key] = ({ content_type: ct, data, }, meta)
}

///|
pub impl BlobStore for MemoryBlobStore with fn get(self, key~ : String) -> BlobObject? raise BlobError {
  validate_blob_key(key)
  match self.items.get(key) {
    Some((obj, _)) =>
      Some({
        content_type: sanitize_read_content_type(obj.content_type),
        data: obj.data,
      })
    None => None
  }
}

///|
pub impl BlobStore for MemoryBlobStore with fn delete(self, key~ : String) -> Unit raise BlobError {
  validate_blob_key(key)
  self.items.remove(key)
}

///|
pub impl BlobStore for MemoryBlobStore with fn head(self, key~ : String) -> BlobMeta? raise BlobError {
  validate_blob_key(key)
  match self.items.get(key) {
    Some((_, meta)) =>
      Some({
        ..meta,
        content_type: sanitize_read_content_type(meta.content_type),
      })
    None => None
  }
}

///|
pub impl BlobStore for MemoryBlobStore with fn put_stream(
  self,
  key~ : String,
  content_type~ : String,
  content_length? : Int64,
  stream~ : @http.ByteStream,
) -> BlobMeta raise BlobError {
  validate_blob_key(key)
  let ct = normalize_content_type(content_type)
  let data = read_stream_bounded(stream, self.max_bytes, content_length)
  let meta = BlobMeta::BlobMeta(
    content_type=ct,
    size=data.length().to_int64(),
    etag="\"\{@crypto.sha256_hex(data[:])}\"",
    last_modified_ms=self.clock.now_ms(),
  )
  self.items[key] = ({ content_type: ct, data, }, meta)
  meta
}

///|
pub impl BlobStore for MemoryBlobStore with fn get_stream(
  self,
  key~ : String,
  range? : @http.ByteRange,
) -> (BlobMeta, @http.ByteStream)? raise BlobError {
  validate_blob_key(key)
  match self.items.get(key) {
    Some((obj, meta)) => {
      let clean_meta : BlobMeta = {
        ..meta,
        content_type: sanitize_read_content_type(meta.content_type),
      }
      Some((clean_meta, bytes_to_chunked_stream(obj.data, range?)))
    }
    None => None
  }
}

///|
pub extend MemoryBlobStore with BlobStore::{
  put,
  get,
  delete,
  head,
  put_stream,
  get_stream,
}

///|
/// Filesystem-backed `BlobStore` (Native `@fs` / JS `node:fs/promises`; unsupported on `wasm`).
/// Stores payloads under `<root_dir>/data/<key>` and MIME metadata under `<root_dir>/meta/<key>.ct`
/// to prevent sidecar filename collisions and enforces `realpath` + symlink containment checks.
pub struct FsBlobStore {
  priv root_dir : String
  priv max_bytes : Int64?
}

///|
pub fn FsBlobStore::FsBlobStore(
  root_dir~ : String,
  max_bytes? : Int64,
) -> FsBlobStore {
  { root_dir, max_bytes, }
}

///|
pub impl BlobStore for FsBlobStore with fn put(
  self,
  key~ : String,
  content_type~ : String,
  data~ : Bytes,
) -> Unit raise BlobError {
  validate_blob_key(key)
  let ct = normalize_content_type(content_type)
  check_blob_size(data, self.max_bytes)
  fs_blob_put_impl(self.root_dir, key, ct, data)
}

///|
pub impl BlobStore for FsBlobStore with fn get(self, key~ : String) -> BlobObject? raise BlobError {
  validate_blob_key(key)
  fs_blob_get_impl(self.root_dir, key)
}

///|
pub impl BlobStore for FsBlobStore with fn delete(self, key~ : String) -> Unit raise BlobError {
  validate_blob_key(key)
  fs_blob_delete_impl(self.root_dir, key)
}

///|
pub impl BlobStore for FsBlobStore with fn head(self, key~ : String) -> BlobMeta? raise BlobError {
  validate_blob_key(key)
  fs_blob_head_impl(self.root_dir, key)
}

///|
pub impl BlobStore for FsBlobStore with fn put_stream(
  self,
  key~ : String,
  content_type~ : String,
  content_length? : Int64,
  stream~ : @http.ByteStream,
) -> BlobMeta raise BlobError {
  validate_blob_key(key)
  let ct = normalize_content_type(content_type)
  fs_blob_put_stream_impl(
    self.root_dir,
    key,
    ct,
    self.max_bytes,
    content_length,
    stream,
  )
}

///|
pub impl BlobStore for FsBlobStore with fn get_stream(
  self,
  key~ : String,
  range? : @http.ByteRange,
) -> (BlobMeta, @http.ByteStream)? raise BlobError {
  validate_blob_key(key)
  fs_blob_get_stream_impl(self.root_dir, key, range)
}

///|
pub extend FsBlobStore with BlobStore::{
  put,
  get,
  delete,
  head,
  put_stream,
  get_stream,
}

///|
/// Dual-mode `CapabilityBundle` supporting both singleton `&BlobStore` injection
/// and per-request `EnvBuilder::bind(blob_store_key, store)` bindings (e.g. Cloudflare R2).
pub struct BlobBundle {
  priv name : String
  priv seed : String?
  priv store : &BlobStore?
}

///|
pub fn BlobBundle::BlobBundle(
  store? : &BlobStore,
  name~ : String = "ciallo-blob",
  seed? : String,
) -> BlobBundle {
  { name, seed, store, }
}

///|
pub impl @core.CapabilityBundle for BlobBundle with fn meta(self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name=self.name, seed?=self.seed)
}

///|
pub impl @core.CapabilityBundle for BlobBundle with fn install(self, app) -> Unit raise @core.AppBuildError {
  ignore(app.on_error(scope=@core.Scope::Global, blob_error_mapper))
  match self.store {
    Some(singleton) => ignore(app.provide(blob_store_key, singleton))
    None => ()
  }
  // Per-request `Env` bindings (e.g. Cloudflare R2) must override the singleton
  // provider for the whole request, including route-level `before_handle` hooks.
  // Seed the binding into request locals during Stage 2 (before Stage 3 validation
  // and Stage 4 before_handle), while preserving any explicit request-local
  // override set by an earlier hook. `on_parse` propagates cleanly through
  // `guard_group` (including prefixless groups), unlike root-only `on_request`.
  ignore(
    app.on_parse(scope=@core.Scope::Global, ctx => {
      match ctx.get_local(blob_store_key) {
        Some(_) => ()
        None =>
          match ctx.env().get_binding(blob_store_key) {
            Some(s) => ctx.set(blob_store_key, s)
            None => ()
          }
      }
    }),
  )
}

///|
/// Convenience constructor for singleton `&BlobStore` capability bundle.
pub fn bundle(
  store : &BlobStore,
  name~ : String = "ciallo-blob",
  seed? : String,
) -> &@core.CapabilityBundle {
  BlobBundle::BlobBundle(store~, name~, seed?) as &@core.CapabilityBundle
}

///|
/// Convenience constructor for per-request `Env`-bound `&BlobStore` capability bundle (e.g. Cloudflare R2).
pub fn bundle_per_request(
  name~ : String = "ciallo-blob",
  seed? : String,
) -> &@core.CapabilityBundle {
  BlobBundle::BlobBundle(name~, seed?) as &@core.CapabilityBundle
}
