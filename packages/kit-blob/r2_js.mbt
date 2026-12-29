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
#external
priv type JsR2StreamGetResult

///|
#external
priv type JsR2StreamReader

///|
#external
priv type JsR2StreamChunk

///|
extern "js" fn js_r2_get_stream(
  bucket : JsR2Bucket,
  key : String,
  has_range : Bool,
  range_offset : Double,
  range_length : Double,
) -> @js_async.Promise[JsR2StreamGetResult] =
  #| async (bucket, key, hasRange, rangeOffset, rangeLength) => {
  #|   const opts = hasRange
  #|     ? { range: { offset: rangeOffset, length: rangeLength } }
  #|     : undefined;
  #|   const obj = opts ? await bucket.get(key, opts) : await bucket.get(key);
  #|   if (!obj) {
  #|     return { found: false, streaming: false, contentType: "", size: 0, etag: "", uploadedMs: -1, reader: null, data: new Uint8Array(0) };
  #|   }
  #|   const ct = String(obj.httpMetadata?.contentType || "").trim() || "application/octet-stream";
  #|   const etag = typeof obj.httpEtag === "string" ? obj.httpEtag : (typeof obj.etag === "string" ? obj.etag : "");
  #|   const uploadedMs = obj.uploaded instanceof Date ? Math.trunc(obj.uploaded.getTime()) : -1;
  #|   if (obj.body && typeof obj.body.getReader === "function") {
  #|     const size = typeof obj.size === "number" && obj.size >= 0 ? obj.size : 0;
  #|     return {
  #|       found: true,
  #|       streaming: true,
  #|       contentType: ct,
  #|       size,
  #|       etag,
  #|       uploadedMs,
  #|       reader: obj.body.getReader(),
  #|       data: new Uint8Array(0),
  #|     };
  #|   }
  #|   const buf = await obj.arrayBuffer();
  #|   const data = new Uint8Array(buf);
  #|   const size = typeof obj.size === "number" && obj.size >= 0 ? obj.size : data.byteLength;
  #|   return {
  #|     found: true,
  #|     streaming: false,
  #|     contentType: ct,
  #|     size,
  #|     etag,
  #|     uploadedMs,
  #|     reader: null,
  #|     data,
  #|   };
  #| }

///|
extern "js" fn js_r2_sget_found(res : JsR2StreamGetResult) -> Bool =
  #| (res) => Boolean(res && res.found)

///|
extern "js" fn js_r2_sget_streaming(res : JsR2StreamGetResult) -> Bool =
  #| (res) => Boolean(res && res.streaming)

///|
extern "js" fn js_r2_sget_ct(res : JsR2StreamGetResult) -> String =
  #| (res) => String(res?.contentType || "application/octet-stream")

///|
extern "js" fn js_r2_sget_size(res : JsR2StreamGetResult) -> Double =
  #| (res) => Number(res?.size || 0)

///|
extern "js" fn js_r2_sget_etag(res : JsR2StreamGetResult) -> String =
  #| (res) => String(res?.etag || "")

///|
extern "js" fn js_r2_sget_uploaded_ms(res : JsR2StreamGetResult) -> Double =
  #| (res) => typeof res?.uploadedMs === "number" ? res.uploadedMs : -1

///|
extern "js" fn js_r2_sget_reader(res : JsR2StreamGetResult) -> JsR2StreamReader =
  #| (res) => res.reader

///|
extern "js" fn js_r2_sget_data(res : JsR2StreamGetResult) -> Bytes =
  #| (res) => res?.data instanceof Uint8Array ? res.data : new Uint8Array(0)

///|
extern "js" fn js_r2_reader_read(
  reader : JsR2StreamReader,
) -> @js_async.Promise[JsR2StreamChunk] =
  #| async (reader) => {
  #|   const res = await reader.read();
  #|   if (!res || res.done) return { done: true, data: new Uint8Array(0) };
  #|   const v = res.value instanceof Uint8Array ? res.value : new Uint8Array(res.value);
  #|   return { done: false, data: v };
  #| }

///|
extern "js" fn js_r2_chunk_done(chunk : JsR2StreamChunk) -> Bool =
  #| (c) => !c || Boolean(c.done)

///|
extern "js" fn js_r2_chunk_data(chunk : JsR2StreamChunk) -> Bytes =
  #| (c) => c?.data instanceof Uint8Array ? c.data : new Uint8Array(0)

///|
extern "js" fn js_r2_reader_cancel(
  reader : JsR2StreamReader,
  reason : String,
) -> Unit =
  #| (reader, reason) => {
  #|   try {
  #|     const p = reader.cancel(reason);
  #|     if (p && typeof p.catch === "function") p.catch(() => {});
  #|   } catch (_) {}
  #| }

///|
/// Cloudflare R2-backed `BlobStore` implementation (`--target js`).
///
/// Streaming semantics:
/// - `get_stream` streams directly from `R2ObjectBody.body` (`ReadableStream`) with native
///   R2 `{ range: { offset, length } }` pushdown and `ByteStream::with_cleanup` reader cancellation
///   (falling back to `arrayBuffer()` chunking only when a mock/host omits `obj.body`).
/// - `put_stream` buffers up to `max_bytes` via `read_stream_bounded` before calling `bucket.put`,
///   because Cloudflare R2 `bucket.put()` requires a known byte length (`Uint8Array` or `FixedLengthStream`).
struct R2BlobStore {
  bucket : JsR2Bucket
  max_bytes : Int64?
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
  let (has_range, range_offset, range_length, invalid_empty_range) = match
    range {
    None => (false, 0.0, 0.0, false)
    Some(r) =>
      if r.start < 0L || r.end < r.start {
        (false, 0.0, 0.0, true)
      } else {
        (true, r.start.to_double(), (r.end - r.start + 1L).to_double(), false)
      }
  }
  let res = js_r2_get_stream(
    self.bucket,
    key,
    has_range,
    range_offset,
    range_length,
  ).wait() catch {
    err => raise BlobError::StorageFailure("r2 get_stream failed: \{err}")
  }
  if !js_r2_sget_found(res) {
    return None
  }
  let ct = sanitize_read_content_type(js_r2_sget_ct(res))
  let size = js_r2_sget_size(res).to_int64()
  let etag_raw = js_r2_sget_etag(res)
  let uploaded_ms = js_r2_sget_uploaded_ms(res)
  let last_modified_ms : Int64? = if uploaded_ms < 0.0 {
    None
  } else {
    Some(uploaded_ms.to_int64())
  }
  if js_r2_sget_streaming(res) {
    let reader = js_r2_sget_reader(res)
    let etag : String? = if etag_raw.is_empty() { None } else { Some(etag_raw) }
    let meta = BlobMeta::BlobMeta(
      content_type=ct,
      size~,
      etag?,
      last_modified_ms?,
    )
    let out_of_bounds = invalid_empty_range ||
      (match range {
        Some(r) => size <= 0L || r.start >= size
        None => false
      })
    if out_of_bounds {
      js_r2_reader_cancel(reader, "empty_range")
      return Some((meta, @http.ByteStream::from_chunks([])))
    }
    let cancel_reason : Ref[String] = { val: "eof", }
    let raw_stream = @http.ByteStream::ByteStream(
      next_chunk=() => {
        for ;; {
          let chunk = js_r2_reader_read(reader).wait() catch {
            err =>
              raise @http.StreamError::StreamReadError(
                "r2 stream read failed: \{err}",
              )
          }
          if js_r2_chunk_done(chunk) {
            return None
          }
          let bytes = js_r2_chunk_data(chunk)
          if !bytes.is_empty() {
            return Some(bytes)
          }
        }
      },
      cancel=reason => cancel_reason.val = reason,
    )
    let stream = raw_stream.with_cleanup(() => {
      js_r2_reader_cancel(reader, cancel_reason.val)
    })
    Some((meta, stream))
  } else {
    let data = js_r2_sget_data(res)
    let etag = if etag_raw.is_empty() {
      "\"\{@crypto.sha256_hex(data[:])}\""
    } else {
      etag_raw
    }
    let meta = BlobMeta::BlobMeta(
      content_type=ct,
      size=data.length().to_int64(),
      etag~,
      last_modified_ms?,
    )
    Some((meta, bytes_to_chunked_stream(data, range?)))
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
