///|
/// Opaque Cloudflare Workers Service Binding / Static Assets (`env.ASSETS`) fetcher object
/// exposing a Web standard `fetch(request) => Promise<Response>` method.
#external
pub type JsFetcher

///|
#external
priv type JsAny

///|
fn[T] unsafe_cast_js_any(v : JsAny) -> T = "%identity"

///|
extern "js" fn js_env_has(env : JsEnv, key : String) -> Bool =
  #| (env, key) => {
  #|   if (env == null || (typeof env !== "object" && typeof env !== "function")) return false;
  #|   if (key in Object.prototype && !Object.prototype.hasOwnProperty.call(env, key)) return false;
  #|   const v = env[key];
  #|   return v !== undefined && v !== null;
  #| }

///|
extern "js" fn js_env_has_var(env : JsEnv, key : String) -> Bool =
  #| (env, key) => {
  #|   if (env == null || (typeof env !== "object" && typeof env !== "function")) return false;
  #|   if (key in Object.prototype && !Object.prototype.hasOwnProperty.call(env, key)) return false;
  #|   return typeof env[key] === "string";
  #| }

///|
extern "js" fn js_env_get_var_unchecked(env : JsEnv, key : String) -> String =
  #| (env, key) => env[key]

///|
extern "js" fn js_env_has_fetcher(env : JsEnv, key : String) -> Bool =
  #| (env, key) => {
  #|   if (env == null || (typeof env !== "object" && typeof env !== "function")) return false;
  #|   if (key in Object.prototype && !Object.prototype.hasOwnProperty.call(env, key)) return false;
  #|   const v = env[key];
  #|   return Boolean(v && typeof v === "object" && typeof v.fetch === "function");
  #| }

///|
extern "js" fn js_env_get_fetcher_unchecked(
  env : JsEnv,
  key : String,
) -> JsFetcher =
  #| (env, key) => env[key]

///|
extern "js" fn js_env_get_raw_unchecked(env : JsEnv, key : String) -> JsAny =
  #| (env, key) => env[key]

///|
extern "js" fn js_fetcher_fetch(
  fetcher : JsFetcher,
  origin : String,
  normalized_path : String,
  meth : String,
  headers_flat : FixedArray[String],
  signal : @js_async.AbortSignal,
) -> @js_async.Promise[JsResponse] =
  #| (fetcher, origin, normalizedPath, method, headersFlat, signal) => {
  #|   const encodedPath = normalizedPath
  #|     .split("/")
  #|     .map((seg) => encodeURIComponent(seg))
  #|     .join("/");
  #|   const headers = new Headers();
  #|   for (let i = 0; i + 1 < headersFlat.length; i += 2) {
  #|     headers.append(headersFlat[i], headersFlat[i + 1]);
  #|   }
  #|   const req = new Request(origin + encodedPath, { method, headers, signal });
  #|   return Promise.resolve(fetcher.fetch(req));
  #| }

///|
extern "js" fn js_asset_resp_headers_flat(
  resp : JsResponse,
) -> FixedArray[String] =
  #| (resp) => {
  #|   const out = [];
  #|   const hasGetSetCookie = resp.headers && typeof resp.headers.getSetCookie === "function";
  #|   if (resp.headers && typeof resp.headers.forEach === "function") {
  #|     resp.headers.forEach((v, k) => {
  #|       if (hasGetSetCookie && String(k).toLowerCase() === "set-cookie") return;
  #|       out.push(String(k), String(v));
  #|     });
  #|   }
  #|   return out;
  #| }

///|
extern "js" fn js_asset_resp_set_cookies(
  resp : JsResponse,
) -> FixedArray[String] =
  #| (resp) => {
  #|   if (resp.headers && typeof resp.headers.getSetCookie === "function") {
  #|     return resp.headers.getSetCookie().map(String);
  #|   }
  #|   return [];
  #| }

///|
extern "js" fn js_cancel_resp_body(resp : JsResponse) -> Unit =
  #| (resp) => {
  #|   try {
  #|     if (resp && resp.body && typeof resp.body.cancel === "function") {
  #|       resp.body.cancel().catch(() => {});
  #|     }
  #|   } catch (_) {}
  #| }

///|
/// Returns `true` if `key` is bound on `JsEnv` to a non-null, non-undefined value
/// (ignoring inherited `Object.prototype` properties unless defined as own properties).
pub fn JsEnv::has(self : JsEnv, key : String) -> Bool {
  js_env_has(self, key)
}

///|
/// Reads a string environment variable from `JsEnv`. Returns `None` when the key is
/// missing or its JS value is not a string (`typeof env[key] === "string"`).
pub fn JsEnv::get_var(self : JsEnv, key : String) -> String? {
  if js_env_has_var(self, key) {
    Some(js_env_get_var_unchecked(self, key))
  } else {
    None
  }
}

///|
/// Copies all present string environment variables listed in `keys` from `JsEnv`
/// into `builder`, returning `builder` for fluent chaining.
pub fn JsEnv::copy_vars(
  self : JsEnv,
  builder : @runtime.EnvBuilder,
  keys : Array[String],
) -> @runtime.EnvBuilder {
  for k in keys {
    match self.get_var(k) {
      Some(v) => ignore(builder.set_var(k[:], v[:]))
      None => ()
    }
  }
  builder
}

///|
/// Reads a Cloudflare Workers Fetcher binding (e.g. `env.ASSETS` or a Service Binding)
/// from `JsEnv`, verifying `typeof binding.fetch === "function"`.
pub fn JsEnv::get_fetcher(self : JsEnv, key : String) -> JsFetcher? {
  if js_env_has_fetcher(self, key) {
    Some(js_env_get_fetcher_unchecked(self, key))
  } else {
    None
  }
}

///|
/// Extracts an arbitrary opaque JS binding (`#external` type `T`, e.g. R2/KV/DO/AI)
/// from `JsEnv` without writing boilerplate `extern "js"` glue in application code.
/// Callers must ensure `T` matches the actual JS binding type at `key`.
pub fn[T] JsEnv::get_binding_raw(self : JsEnv, key : String) -> T? {
  if js_env_has(self, key) {
    Some(unsafe_cast_js_any(js_env_get_raw_unchecked(self, key)))
  } else {
    None
  }
}

///|
/// `@static.AssetSource` adapter backed by a Cloudflare Workers `[assets]` `JsFetcher`
/// (`env.ASSETS`). Proxies static asset lookups via `fetcher.fetch(req)` and returns
/// `None` on `404` so `SsrBundle` seamlessly falls through to SSR rendering.
pub struct CfAssetsSource {
  fetcher : JsFetcher
}

///|
pub fn CfAssetsSource::CfAssetsSource(fetcher : JsFetcher) -> CfAssetsSource {
  { fetcher, }
}

///|
/// Extracts `env.ASSETS` (or custom `key`) from `JsEnv` and wraps it as a `CfAssetsSource`.
pub fn CfAssetsSource::from_js_env(
  env : JsEnv,
  key~ : String = "ASSETS",
) -> CfAssetsSource? {
  match env.get_fetcher(key) {
    Some(fetcher) => Some(CfAssetsSource::CfAssetsSource(fetcher))
    None => None
  }
}

///|
fn is_excluded_asset_request_header(name : String) -> Bool {
  match name.to_lower() {
    "host"
    | "content-length"
    | "transfer-encoding"
    | "connection"
    | "keep-alive"
    | "upgrade"
    | "cookie"
    | "authorization" => true
    _ => false
  }
}

///|
fn is_hop_by_hop_asset_response_header(name : String) -> Bool {
  match name.to_lower() {
    "transfer-encoding"
    | "connection"
    | "keep-alive"
    | "upgrade"
    | "te"
    | "proxy-connection" => true
    _ => false
  }
}

///|
pub impl @static.AssetSource for CfAssetsSource with fn load_asset(
  self,
  normalized_path,
) -> @static.EmbeddedAsset? {
  let empty_headers : FixedArray[String] = FixedArray::from_array([])
  let abort_controller = @js_async.AbortController::AbortController()
  let completed = Ref(false)
  defer (if !completed.val { abort_controller.abort() })
  let js_resp = js_fetcher_fetch(
    self.fetcher,
    "http://ciallo.internal",
    normalized_path,
    "GET",
    empty_headers,
    abort_controller.signal(),
  ).wait(abort_controller~) catch {
    _ => return None
  }
  let body_consumed = Ref(false)
  defer (if !body_consumed.val { js_cancel_resp_body(js_resp) })
  let status = js_resp_status(js_resp)
  if status != 200 {
    return None
  }
  let resp_flat = js_asset_resp_headers_flat(js_resp)
  let resp_headers = @http.Headers::Headers()
  let mut i = 0
  while i + 1 < resp_flat.length() {
    if !is_hop_by_hop_asset_response_header(resp_flat[i]) {
      resp_headers.append(resp_flat[i], resp_flat[i + 1])
    }
    i += 2
  }
  let bytes = if js_resp_has_body(js_resp) {
    let b = js_resp_array_buffer_bytes(js_resp).wait(abort_controller~) catch {
      _ => return None
    }
    body_consumed.val = true
    b
  } else {
    body_consumed.val = true
    b""
  }
  completed.val = true
  let content_type = resp_headers.get("content-type")
  let etag = resp_headers.get("etag")
  let cache_control = resp_headers.get("cache-control")
  Some(
    @static.EmbeddedAsset::EmbeddedAsset(
      path=normalized_path,
      bytes~,
      content_type?,
      etag?,
      cache_control?,
    ),
  )
}

///|
pub impl @static.AssetSource for CfAssetsSource with fn serve_asset(
  self,
  req,
  normalized_path,
  default_cache_control~,
  immutable_prefixes~,
  precompressed~,
) -> @http.Response? {
  ignore(precompressed)
  if req.meth != @http.Method::Get && req.meth != @http.Method::Head {
    return None
  }
  let origin = if !req.url.scheme.is_empty() && !req.url.host.is_empty() {
    "\{req.url.scheme}://\{req.url.host}"
  } else {
    "http://ciallo.internal"
  }
  let pairs : Array[String] = []
  for pair in req.headers.entries() {
    if !is_excluded_asset_request_header(pair.0) {
      pairs.push(pair.0)
      pairs.push(pair.1)
    }
  }
  let headers_flat = FixedArray::from_array(pairs)
  let abort_controller = @js_async.AbortController::AbortController()
  let completed = Ref(false)
  defer (if !completed.val { abort_controller.abort() })
  let js_resp = js_fetcher_fetch(
    self.fetcher,
    origin,
    normalized_path,
    req.meth.as_str(),
    headers_flat,
    abort_controller.signal(),
  ).wait(abort_controller~) catch {
    _ => return None
  }
  let status = js_resp_status(js_resp)
  if status == 404 {
    js_cancel_resp_body(js_resp)
    return None
  }
  let resp_flat = js_asset_resp_headers_flat(js_resp)
  let resp_headers = @http.Headers::Headers()
  let mut i = 0
  while i + 1 < resp_flat.length() {
    if !is_hop_by_hop_asset_response_header(resp_flat[i]) {
      resp_headers.append(resp_flat[i], resp_flat[i + 1])
    }
    i += 2
  }
  let cookies : Array[@http.Cookie] = []
  for raw_cookie in js_asset_resp_set_cookies(js_resp) {
    match @http.Cookie::parse_set_cookie(raw_cookie[:]) {
      Some(c) => cookies.push(c)
      None => resp_headers.append("set-cookie", raw_cookie)
    }
  }
  if !resp_headers.has("cache-control") {
    if @static.is_immutable_asset_path(normalized_path[:], immutable_prefixes) {
      resp_headers.set("cache-control", "public, max-age=31536000, immutable")
    } else {
      match default_cache_control {
        Some(cc) => resp_headers.set("cache-control", cc)
        None => ()
      }
    }
  }
  let is_null_body = (status >= 100 && status < 200) ||
    status == 204 ||
    status == 205 ||
    status == 304 ||
    req.meth == @http.Method::Head ||
    !js_resp_has_body(js_resp)
  completed.val = true
  let body : @http.Body = if is_null_body {
    js_cancel_resp_body(js_resp)
    @http.Body::Empty
  } else {
    let reader = @js_async.ReadableStream::from_js(js_resp_body_stream(js_resp))
    @http.Body::Stream(
      @http.ByteStream::ByteStream(next_chunk=() => reader.read(), cancel=_ => {
        abort_controller.abort()
        reader.close()
      }),
    )
  }
  Some(@http.Response::Response(status~, headers=resp_headers, cookies~, body~))
}
