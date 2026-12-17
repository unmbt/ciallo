///|
/// Cloudflare Workers R2Bucket native JS binding handle.
#external
pub type JsR2Bucket

///|
#external
priv type RawJsEnv

///|
#external
priv type JsR2GetResult

///|
#external
priv type JsR2HeadResult

///|
fn[E] as_raw_js_env(env : E) -> RawJsEnv = "%identity"

///|
extern "js" fn js_env_has_r2(env : RawJsEnv, key : String) -> Bool =
  #| (env, key) => {
  #|   if (env == null || (typeof env !== "object" && typeof env !== "function")) return false;
  #|   if (key in Object.prototype && !Object.prototype.hasOwnProperty.call(env, key)) return false;
  #|   const b = env[key];
  #|   return Boolean(
  #|     b &&
  #|     typeof b === "object" &&
  #|     typeof b.put === "function" &&
  #|     typeof b.get === "function" &&
  #|     typeof b.delete === "function"
  #|   );
  #| }

///|
extern "js" fn js_env_get_r2_unchecked(
  env : RawJsEnv,
  key : String,
) -> JsR2Bucket =
  #| (env, key) => env[key]

///|
/// Extracts a Cloudflare `JsR2Bucket` binding from an arbitrary host JS `env` object
/// (such as `@ciallo_js.JsEnv`) without requiring a module dependency on `unmbt/ciallo-js`.
pub fn[E] JsR2Bucket::from_env(env : E, key~ : String = "BLOBS") -> JsR2Bucket? {
  let raw = as_raw_js_env(env)
  if js_env_has_r2(raw, key) {
    Some(js_env_get_r2_unchecked(raw, key))
  } else {
    None
  }
}

///|
extern "js" fn js_r2_put(
  bucket : JsR2Bucket,
  key : String,
  content_type : String,
  data : Bytes,
) -> @js_async.Promise[Unit] =
  #| async (bucket, key, contentType, data) => {
  #|   await bucket.put(key, data, { httpMetadata: { contentType } });
  #| }

///|
extern "js" fn js_r2_get(
  bucket : JsR2Bucket,
  key : String,
) -> @js_async.Promise[JsR2GetResult] =
  #| async (bucket, key) => {
  #|   const obj = await bucket.get(key);
  #|   if (!obj) return { found: false, contentType: "", data: new Uint8Array(0) };
  #|   const buf = await obj.arrayBuffer();
  #|   const ct = String(obj.httpMetadata?.contentType || "").trim() || "application/octet-stream";
  #|   return {
  #|     found: true,
  #|     contentType: ct,
  #|     data: new Uint8Array(buf),
  #|   };
  #| }

///|
extern "js" fn js_r2_head(
  bucket : JsR2Bucket,
  key : String,
) -> @js_async.Promise[JsR2HeadResult] =
  #| async (bucket, key) => {
  #|   const obj = typeof bucket.head === "function" ? await bucket.head(key) : await bucket.get(key);
  #|   if (!obj) return { found: false, contentType: "", size: 0, etag: "", uploadedMs: -1 };
  #|   const ct = String(obj.httpMetadata?.contentType || "").trim() || "application/octet-stream";
  #|   let size = typeof obj.size === "number" ? obj.size : -1;
  #|   if (size < 0 && typeof obj.arrayBuffer === "function") {
  #|     const buf = await obj.arrayBuffer();
  #|     size = buf.byteLength;
  #|   }
  #|   const etag = typeof obj.httpEtag === "string" ? obj.httpEtag : (typeof obj.etag === "string" ? obj.etag : "");
  #|   const uploadedMs = obj.uploaded instanceof Date ? Math.trunc(obj.uploaded.getTime()) : -1;
  #|   return { found: true, contentType: ct, size: size < 0 ? 0 : size, etag, uploadedMs };
  #| }

///|
extern "js" fn js_r2_head_found(res : JsR2HeadResult) -> Bool =
  #| (res) => Boolean(res && res.found)

///|
extern "js" fn js_r2_head_ct(res : JsR2HeadResult) -> String =
  #| (res) => String(res?.contentType || "application/octet-stream")

///|
extern "js" fn js_r2_head_size(res : JsR2HeadResult) -> Double =
  #| (res) => Number(res?.size || 0)

///|
extern "js" fn js_r2_head_etag(res : JsR2HeadResult) -> String =
  #| (res) => String(res?.etag || "")

///|
extern "js" fn js_r2_head_uploaded_ms(res : JsR2HeadResult) -> Double =
  #| (res) => typeof res?.uploadedMs === "number" ? res.uploadedMs : -1

///|
extern "js" fn js_r2_get_found(res : JsR2GetResult) -> Bool =
  #| (res) => Boolean(res && res.found)

///|
extern "js" fn js_r2_get_content_type(res : JsR2GetResult) -> String =
  #| (res) => String(res?.contentType || "application/octet-stream")

///|
extern "js" fn js_r2_get_data(res : JsR2GetResult) -> Bytes =
  #| (res) => res?.data instanceof Uint8Array ? res.data : new Uint8Array(0)

///|
extern "js" fn js_r2_delete(
  bucket : JsR2Bucket,
  key : String,
) -> @js_async.Promise[Unit] =
  #| async (bucket, key) => {
  #|   await bucket.delete(key);
  #| }

///|
/// Cloudflare R2-backed `BlobStore` implementation (`--target js`).
pub struct R2BlobStore {
  priv bucket : JsR2Bucket
  priv max_bytes : Int64?
}

///|
pub fn R2BlobStore::R2BlobStore(
  bucket : JsR2Bucket,
  max_bytes? : Int64,
) -> R2BlobStore {
  { bucket, max_bytes, }
}

///|
/// Extracts an R2 binding from an arbitrary host JS `env` object and wraps it as `R2BlobStore`.
pub fn[E] R2BlobStore::from_js_env(
  env : E,
  key~ : String = "BLOBS",
  max_bytes? : Int64,
) -> R2BlobStore? {
  match JsR2Bucket::from_env(env, key~) {
    Some(bucket) => Some(R2BlobStore::R2BlobStore(bucket, max_bytes?))
    None => None
  }
}

///|
pub impl BlobStore for R2BlobStore with fn put(
  self,
  key~ : String,
  content_type~ : String,
  data~ : Bytes,
) -> Unit raise BlobError {
  validate_blob_key(key)
  let ct = normalize_content_type(content_type)
  check_blob_size(data, self.max_bytes)
  js_r2_put(self.bucket, key, ct, data).wait() catch {
    err => raise BlobError::StorageFailure("r2 put failed: \{err}")
  }
}

///|
pub impl BlobStore for R2BlobStore with fn get(self, key~ : String) -> BlobObject? raise BlobError {
  validate_blob_key(key)
  let res = js_r2_get(self.bucket, key).wait() catch {
    err => raise BlobError::StorageFailure("r2 get failed: \{err}")
  }
  if !js_r2_get_found(res) {
    return None
  }
  Some({
    content_type: sanitize_read_content_type(js_r2_get_content_type(res)),
    data: js_r2_get_data(res),
  })
}

///|
pub impl BlobStore for R2BlobStore with fn delete(self, key~ : String) -> Unit raise BlobError {
  validate_blob_key(key)
  js_r2_delete(self.bucket, key).wait() catch {
    err => raise BlobError::StorageFailure("r2 delete failed: \{err}")
  }
}

///|
pub impl BlobStore for R2BlobStore with fn head(self, key~ : String) -> BlobMeta? raise BlobError {
  validate_blob_key(key)
  let res = js_r2_head(self.bucket, key).wait() catch {
    err => raise BlobError::StorageFailure("r2 head failed: \{err}")
  }
  if !js_r2_head_found(res) {
    return None
  }
  let etag_raw = js_r2_head_etag(res)
  let etag = if etag_raw.is_empty() { None } else { Some(etag_raw) }
  let uploaded_ms = js_r2_head_uploaded_ms(res)
  let last_modified_ms = if uploaded_ms < 0.0 {
    None
  } else {
    Some(uploaded_ms.to_int64())
  }
  Some({
    content_type: sanitize_read_content_type(js_r2_head_ct(res)),
    size: js_r2_head_size(res).to_int64(),
    etag,
    last_modified_ms,
  })
}

///|
pub impl BlobStore for R2BlobStore with fn put_stream(
  self,
  key~ : String,
  content_type~ : String,
  content_length? : Int64,
  stream~ : @http.ByteStream,
) -> BlobMeta raise BlobError {
  validate_blob_key(key)
  let ct = normalize_content_type(content_type)
  let data = read_stream_bounded(stream, self.max_bytes, content_length)
  js_r2_put(self.bucket, key, ct, data).wait() catch {
    err => raise BlobError::StorageFailure("r2 put_stream failed: \{err}")
  }
  BlobMeta::BlobMeta(
    content_type=ct,
    size=data.length().to_int64(),
    etag="\"\{@crypto.sha256_hex(data[:])}\"",
  )
}

///|
pub impl BlobStore for R2BlobStore with fn get_stream(
  self,
  key~ : String,
  range? : @http.ByteRange,
) -> (BlobMeta, @http.ByteStream)? raise BlobError {
  validate_blob_key(key)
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
pub extend R2BlobStore with BlobStore::{
  put,
  get,
  delete,
  head,
  put_stream,
  get_stream,
}
