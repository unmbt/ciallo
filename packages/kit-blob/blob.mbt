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
/// Platform-neutral writable blob/attachment storage abstraction.
pub(open) trait BlobStore {
  async fn put(Self, key~ : String, content_type~ : String, data~ : Bytes) -> Unit raise BlobError
  async fn get(Self, key~ : String) -> BlobObject? raise BlobError
  async fn delete(Self, key~ : String) -> Unit raise BlobError
}

///|
/// Strongly-typed DI / per-request `Env` context key for `&BlobStore`.
pub let blob_store_key : @runtime.ContextKey[&BlobStore] = @runtime.ContextKey::new(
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
  priv items : Map[String, BlobObject]
  priv max_bytes : Int64?
}

///|
pub fn MemoryBlobStore::MemoryBlobStore(max_bytes? : Int64) -> MemoryBlobStore {
  { items: Map([]), max_bytes, }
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
  self.items[key] = { content_type: ct, data, }
}

///|
pub impl BlobStore for MemoryBlobStore with fn get(self, key~ : String) -> BlobObject? raise BlobError {
  validate_blob_key(key)
  match self.items.get(key) {
    Some(obj) =>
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
  let singleton_opt = self.store
  ignore(
    app.on_before_handle(scope=@core.Scope::Global, ctx => {
      match ctx.get(blob_store_key) {
        Some(_) => ()
        None =>
          match ctx.get_state(blob_store_key) {
            Some(s) => ctx.set(blob_store_key, s)
            None =>
              match singleton_opt {
                Some(s) => ctx.set(blob_store_key, s)
                None => ()
              }
          }
      }
      None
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
