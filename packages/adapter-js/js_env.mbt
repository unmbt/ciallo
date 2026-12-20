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
