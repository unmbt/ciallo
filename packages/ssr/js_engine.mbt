///|
/// Opaque JS WinterTC Fetch handler: either a function `(req, env, ctx) => Response | Promise<Response>`
/// or a module object `{ fetch(req, env, ctx): Response | Promise<Response> }`.
#external
pub type JsFetchHandler

///|
#external
priv type JsNativeResponse

///|
extern "js" fn js_make_empty_response(
  status : Int32,
  headers_flat : FixedArray[String],
) -> JsNativeResponse =
  #| (status, headersFlat) => {
  #|   const h = new Headers();
  #|   for (let i = 0; i + 1 < headersFlat.length; i += 2) {
  #|     h.append(headersFlat[i], headersFlat[i + 1]);
  #|   }
  #|   return new Response(null, { status, headers: h });
  #| }

///|
extern "js" fn js_make_bytes_response(
  status : Int32,
  headers_flat : FixedArray[String],
  bytes : Bytes,
) -> JsNativeResponse =
  #| (status, headersFlat, bytes) => {
  #|   const h = new Headers();
  #|   for (let i = 0; i + 1 < headersFlat.length; i += 2) {
  #|     h.append(headersFlat[i], headersFlat[i + 1]);
  #|   }
  #|   return new Response(bytes, { status, headers: h });
  #| }

///|
extern "js" fn js_invoke_esm_handler(
  handler : JsFetchHandler,
  url : String,
  meth : String,
  headers_flat : FixedArray[String],
  has_body : Bool,
  body_bytes : Bytes,
  signal : @js_async.AbortSignal,
  loopback_fn : (String, String, FixedArray[String], Bool, Bytes) -> @js_async.Promise[
    JsNativeResponse,
  ],
  wait_until_fn : (@js_async.Promise[Unit]) -> Unit,
  patch_global_fetch : Bool,
) -> @js_async.Promise[JsNativeResponse] =
  #| async (handler, url, method, headersFlat, hasBody, bodyBytes, signal, loopbackFn, waitUntilFn, patchGlobalFetch) => {
  #|   const fn = typeof handler === "function"
  #|     ? handler
  #|     : (handler && typeof handler.fetch === "function" ? handler.fetch : null);
  #|   if (!fn) {
  #|     throw new TypeError("JsNativeModuleEngine: handler must be a function or { fetch } module");
  #|   }
  #|   const h = new Headers();
  #|   for (let i = 0; i + 1 < headersFlat.length; i += 2) {
  #|     h.append(headersFlat[i], headersFlat[i + 1]);
  #|   }
  #|   const init = { method, headers: h, signal };
  #|   if (hasBody && method !== "GET" && method !== "HEAD") {
  #|     init.body = bodyBytes;
  #|   }
  #|   const req = new Request(url, init);
  #|   const loopbackFetch = async (input, reqInit) => {
  #|     let subReq;
  #|     if (input instanceof Request) {
  #|       subReq = reqInit !== undefined ? new Request(input, reqInit) : input;
  #|     } else if (typeof input === "string" && input.startsWith("/") && !input.startsWith("//") && !input.startsWith("/\\")) {
  #|       subReq = new Request("http://ciallo.internal" + input, reqInit);
  #|     } else {
  #|       subReq = new Request(input, reqInit);
  #|     }
  #|     const subHeaders = [];
  #|     subReq.headers.forEach((v, k) => { subHeaders.push(String(k), String(v)); });
  #|     let subHasBody = false;
  #|     let subBytes = new Uint8Array(0);
  #|     if (subReq.body != null && subReq.method !== "GET" && subReq.method !== "HEAD") {
  #|       subHasBody = true;
  #|       subBytes = new Uint8Array(await subReq.arrayBuffer());
  #|     }
  #|     const alsForLb = globalThis.__cialloLoopbackAls;
  #|     if (alsForLb && typeof alsForLb.exit === "function") {
  #|       const callerStore = alsForLb.getStore();
  #|       return await new Promise((resolve, reject) => {
  #|         const restoreCaller = (cb) => {
  #|           if (callerStore !== undefined) {
  #|             return alsForLb.run(callerStore, cb);
  #|           }
  #|           return alsForLb.exit(cb);
  #|         };
  #|         alsForLb.exit(() => {
  #|           Promise.resolve()
  #|             .then(() => loopbackFn(subReq.url, subReq.method, subHeaders, subHasBody, subBytes))
  #|             .then(
  #|               (val) => restoreCaller(() => resolve(val)),
  #|               (err) => restoreCaller(() => reject(err)),
  #|             );
  #|         });
  #|       });
  #|     }
  #|     return await loopbackFn(subReq.url, subReq.method, subHeaders, subHasBody, subBytes);
  #|   };
  #|   let loopbackAls = null;
  #|   if (patchGlobalFetch) {
  #|     if (globalThis.__cialloLoopbackAls) {
  #|       loopbackAls = globalThis.__cialloLoopbackAls;
  #|     } else {
  #|       if (!globalThis.__cialloLoopbackAlsPromise) {
  #|         globalThis.__cialloLoopbackAlsPromise = (async () => {
  #|           try {
  #|             let ALS = typeof globalThis.AsyncLocalStorage === "function"
  #|               ? globalThis.AsyncLocalStorage
  #|               : null;
  #|             if (!ALS) {
  #|               const mod = await import("node:async_hooks");
  #|               if (mod && typeof mod.AsyncLocalStorage === "function") {
  #|                 ALS = mod.AsyncLocalStorage;
  #|                 if (globalThis.AsyncLocalStorage === undefined) {
  #|                   globalThis.AsyncLocalStorage = ALS;
  #|                 }
  #|               }
  #|             }
  #|             if (ALS) {
  #|               if (!globalThis.__cialloLoopbackAls) {
  #|                 globalThis.__cialloLoopbackAls = new ALS();
  #|               }
  #|               return globalThis.__cialloLoopbackAls;
  #|             }
  #|           } catch (_) {}
  #|           return null;
  #|         })();
  #|       }
  #|       loopbackAls = await globalThis.__cialloLoopbackAlsPromise;
  #|     }
  #|     if (loopbackAls && typeof globalThis.fetch === "function" && !globalThis.fetch.__cialloFetchWrapper) {
  #|       const origFetch = globalThis.fetch;
  #|       const isLoopbackTarget = (input) => {
  #|         let rawUrl = "";
  #|         if (typeof input === "string") {
  #|           rawUrl = input;
  #|         } else if (input instanceof URL) {
  #|           rawUrl = input.href;
  #|         } else if (input instanceof Request) {
  #|           rawUrl = input.url;
  #|         } else {
  #|           return false;
  #|         }
  #|         if (!rawUrl) return false;
  #|         if (rawUrl.startsWith("/")) {
  #|           return !rawUrl.startsWith("//") && !rawUrl.startsWith("/\\");
  #|         }
  #|         if (/^https?:\/\//i.test(rawUrl)) {
  #|           try {
  #|             const parsed = new URL(rawUrl);
  #|             return parsed.host.toLowerCase() === "ciallo.internal";
  #|           } catch (_) {
  #|             return false;
  #|           }
  #|         }
  #|         return false;
  #|       };
  #|       const wrappedFetch = function cialloFetch(input, reqInit) {
  #|         const als = globalThis.__cialloLoopbackAls;
  #|         const lb = als ? als.getStore() : undefined;
  #|         if (lb && isLoopbackTarget(input)) {
  #|           return lb(input, reqInit);
  #|         }
  #|         return Reflect.apply(origFetch, globalThis, arguments);
  #|       };
  #|       wrappedFetch.__cialloFetchWrapper = true;
  #|       globalThis.fetch = wrappedFetch;
  #|       globalThis.__cialloFetchPatched = true;
  #|     }
  #|   }
  #|   const env = { fetch: loopbackFetch, CIALLO_LOOPBACK: { fetch: loopbackFetch } };
  #|   const ctx = {
  #|     waitUntil(promise) {
  #|       waitUntilFn(Promise.resolve(promise).then(() => undefined));
  #|     },
  #|     passThroughOnException() {},
  #|   };
  #|   const resp = loopbackAls
  #|     ? await new Promise((resolve, reject) => {
  #|         const outerStore = loopbackAls.getStore();
  #|         const restoreOuter = (cb) => {
  #|           if (outerStore !== undefined) {
  #|             return loopbackAls.run(outerStore, cb);
  #|           }
  #|           if (typeof loopbackAls.exit === "function") {
  #|             return loopbackAls.exit(cb);
  #|           }
  #|           return cb();
  #|         };
  #|         loopbackAls.run(loopbackFetch, () => {
  #|           Promise.resolve()
  #|             .then(() => fn.call(handler, req, env, ctx))
  #|             .then(
  #|               (val) => restoreOuter(() => resolve(val)),
  #|               (err) => restoreOuter(() => reject(err)),
  #|             );
  #|         });
  #|       })
  #|     : await (
  #|         globalThis.__cialloLoopbackAls && typeof globalThis.__cialloLoopbackAls.exit === "function"
  #|           ? globalThis.__cialloLoopbackAls.exit(() => fn.call(handler, req, env, ctx))
  #|           : fn.call(handler, req, env, ctx)
  #|       );
  #|   if (!(resp instanceof Response)) {
  #|     throw new TypeError("JsNativeModuleEngine: ESM handler did not return a Web Response");
  #|   }
  #|   if (
  #|     loopbackAls &&
  #|     resp.body != null &&
  #|     typeof resp.body.getReader === "function" &&
  #|     !(resp.status === 204 || resp.status === 304 || (resp.status >= 100 && resp.status < 200))
  #|   ) {
  #|     let rawReader = null;
  #|     const getReader = () => {
  #|       if (!rawReader) rawReader = resp.body.getReader();
  #|       return rawReader;
  #|     };
  #|     const runWithLb = (op) => new Promise((resolve, reject) => {
  #|       const outer = loopbackAls.getStore();
  #|       const restore = (cb) => {
  #|         if (outer !== undefined) return loopbackAls.run(outer, cb);
  #|         if (typeof loopbackAls.exit === "function") return loopbackAls.exit(cb);
  #|         return cb();
  #|       };
  #|       loopbackAls.run(loopbackFetch, () => {
  #|         Promise.resolve()
  #|           .then(op)
  #|           .then(
  #|             (val) => restore(() => resolve(val)),
  #|             (err) => restore(() => reject(err)),
  #|           );
  #|       });
  #|     });
  #|     const wrappedBody = new ReadableStream({
  #|       async pull(controller) {
  #|         const { done, value } = await runWithLb(() => getReader().read());
  #|         if (done) {
  #|           controller.close();
  #|         } else {
  #|           controller.enqueue(value);
  #|         }
  #|       },
  #|       async cancel(reason) {
  #|         await runWithLb(() => (rawReader ? rawReader.cancel(reason) : resp.body.cancel(reason)));
  #|       },
  #|     });
  #|     if (!globalThis.__cialloWrappedBodies) {
  #|       globalThis.__cialloWrappedBodies = new WeakMap();
  #|     }
  #|     globalThis.__cialloWrappedBodies.set(resp, wrappedBody);
  #|   }
  #|   return resp;
  #| }

///|
extern "js" fn js_resp_status(resp : JsNativeResponse) -> Int32 =
  #| (resp) => resp.status | 0

///|
extern "js" fn js_resp_headers_flat(
  resp : JsNativeResponse,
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
extern "js" fn js_resp_set_cookies(
  resp : JsNativeResponse,
) -> FixedArray[String] =
  #| (resp) => {
  #|   if (resp.headers && typeof resp.headers.getSetCookie === "function") {
  #|     return resp.headers.getSetCookie().map(String);
  #|   }
  #|   return [];
  #| }

///|
extern "js" fn js_resp_has_body(resp : JsNativeResponse) -> Bool =
  #| (resp) => resp.body != null

///|
extern "js" fn js_resp_body_stream(
  resp : JsNativeResponse,
) -> @js_async.JsReadableStream =
  #| (resp) => (globalThis.__cialloWrappedBodies && globalThis.__cialloWrappedBodies.get(resp)) || resp.body

///|
fn flatten_headers(headers : @http.Headers) -> FixedArray[String] {
  let pairs : Array[String] = []
  for pair in headers.entries() {
    pairs.push(pair.0)
    pairs.push(pair.1)
  }
  FixedArray::from_array(pairs)
}

///|
async fn webstd_resp_to_js_native(resp : @http.Response) -> JsNativeResponse {
  let pairs : Array[String] = []
  for pair in resp.headers.entries() {
    pairs.push(pair.0)
    pairs.push(pair.1)
  }
  for c in resp.cookies {
    let line = c.to_set_cookie_header()
    if !line.is_empty() {
      pairs.push("set-cookie")
      pairs.push(line)
    }
  }
  let flat = FixedArray::from_array(pairs)
  if resp.status == 204 ||
    resp.status == 304 ||
    (resp.status >= 100 && resp.status < 200) {
    return js_make_empty_response(resp.status, flat)
  }
  match resp.body {
    @http.Body::Empty => js_make_empty_response(resp.status, flat)
    @http.Body::Bytes(b) => js_make_bytes_response(resp.status, flat, b)
    @http.Body::Text(s) =>
      js_make_bytes_response(resp.status, flat, @utf8.encode(s))
    @http.Body::Stream(_) => {
      let bytes = resp.body.read_all_bytes()
      js_make_bytes_response(resp.status, flat, bytes)
    }
  }
}

///|
/// Native JS/Edge SSR engine directly invoking a host V8/Bun/CF Workers ESM WinterTC `fetch` handler
/// with zero JSON serialization overhead and `FixedArray`/`Bytes` FFI boundaries.
pub struct JsNativeModuleEngine {
  priv handler : JsFetchHandler
  priv patch_global_fetch : Bool
}

///|
pub fn JsNativeModuleEngine::from_esm_handler(
  handler : JsFetchHandler,
  patch_global_fetch~ : Bool = true,
) -> JsNativeModuleEngine {
  { handler, patch_global_fetch, }
}

///|
pub impl SsrEngine for JsNativeModuleEngine with fn engine_name(_self) -> String {
  "js-native-module"
}

///|
pub impl SsrEngine for JsNativeModuleEngine with fn render(self, req, ctx) -> @http.Response raise SsrError {
  let req_url = if req.url.host.is_empty() {
    let p = if req.url.path.has_prefix("/") {
      req.url.path
    } else {
      "/\{req.url.path}"
    }
    if req.url.raw_query.is_empty() {
      "http://ciallo.internal\{p}"
    } else {
      "http://ciallo.internal\{p}?\{req.url.raw_query}"
    }
  } else {
    req.url.to_string()
  }
  let headers_flat = flatten_headers(req.headers)
  let (has_body, body_bytes) : (Bool, Bytes) = match req.body {
    @http.Body::Empty => (false, b"")
    @http.Body::Bytes(b) => (true, b)
    @http.Body::Text(s) => (true, @utf8.encode(s))
    @http.Body::Stream(_) => {
      let collected = req.body.read_all_bytes() catch {
        err =>
          raise SsrError::UpstreamFailure(
            "failed reading SSR request body: \{err}",
          )
      }
      (true, collected)
    }
  }
  let loopback_err : Ref[SsrError?] = { val: None, }
  let loopback_fn = (
    sub_url : String,
    sub_meth : String,
    sub_headers_flat : FixedArray[String],
    sub_has_body : Bool,
    sub_body_bytes : Bytes,
  ) => {
    @js_async.Promise::from_async(() => {
      let sh = @http.Headers::Headers()
      let mut i = 0
      while i + 1 < sub_headers_flat.length() {
        sh.append(sub_headers_flat[i], sub_headers_flat[i + 1])
        i += 2
      }
      let meth = @http.Method::parse(sub_meth)
      let body : @http.Body = if sub_has_body {
        @http.Body::Bytes(sub_body_bytes)
      } else {
        @http.Body::Empty
      }
      let sub_req = @http.Request::Request(
        meth~,
        url=sub_url,
        headers=sh,
        body~,
      )
      let resp_res : Result[@http.Response, SsrError] = Ok(
        (ctx.loopback_fetch)(sub_req),
      ) catch {
        err => Err(err)
      }
      let resp = match resp_res {
        Ok(r) => r
        Err(e) => {
          match e {
            SsrError::LoopbackDepthExceeded(_) => loopback_err.val = Some(e)
            _ => if loopback_err.val is None { loopback_err.val = Some(e) }
          }
          raise e
        }
      }
      webstd_resp_to_js_native(resp)
    })
  }
  let wait_until_fn = (p : @js_async.Promise[Unit]) => {
    ctx.app_ctx.exec_ctx().wait_until(() => p.wait() catch { _ => () })
  }
  let abort_controller = @js_async.AbortController::AbortController()
  let completed = Ref(false)
  defer (if !completed.val { abort_controller.abort() })
  let js_resp = js_invoke_esm_handler(
    self.handler,
    req_url,
    req.meth.as_str(),
    headers_flat,
    has_body,
    body_bytes,
    abort_controller.signal(),
    loopback_fn,
    wait_until_fn,
    self.patch_global_fetch,
  ).wait(abort_controller~) catch {
    err =>
      match loopback_err.val {
        Some(ssr_err) => raise ssr_err
        None =>
          raise SsrError::ScriptException(
            message="JS ESM SSR handler failed: \{err}",
            stack=None,
          )
      }
  }
  let status = js_resp_status(js_resp)
  let resp_flat = js_resp_headers_flat(js_resp)
  let resp_headers = @http.Headers::Headers()
  let mut i = 0
  while i + 1 < resp_flat.length() {
    resp_headers.append(resp_flat[i], resp_flat[i + 1])
    i += 2
  }
  let cookies : Array[@http.Cookie] = []
  for raw_cookie in js_resp_set_cookies(js_resp) {
    match @http.Cookie::parse_set_cookie(raw_cookie[:]) {
      Some(c) => cookies.push(c)
      None => resp_headers.append("set-cookie", raw_cookie)
    }
  }
  completed.val = true
  let body : @http.Body = if status == 204 ||
    status == 304 ||
    (status >= 100 && status < 200) ||
    !js_resp_has_body(js_resp) {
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
  @http.Response::Response(status~, headers=resp_headers, cookies~, body~)
}
