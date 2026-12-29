///|
/// Opaque Cloudflare Workers `KVNamespace` binding handle exposing Web standard
/// `get(key, "text")`, `put(key, value, options?)`, and `delete(key)` methods.
#external
pub type JsKvNamespace

///|
#external
priv type JsKvGetResult

///|
extern "js" fn js_env_has_kv(env : JsEnv, key : String) -> Bool =
  #| (env, key) => {
  #|   if (env == null || (typeof env !== "object" && typeof env !== "function")) return false;
  #|   if (key in Object.prototype && !Object.prototype.hasOwnProperty.call(env, key)) return false;
  #|   const v = env[key];
  #|   return Boolean(
  #|     v &&
  #|     typeof v === "object" &&
  #|     typeof v.get === "function" &&
  #|     typeof v.put === "function" &&
  #|     typeof v.delete === "function"
  #|   );
  #| }

///|
extern "js" fn js_env_get_kv_unchecked(
  env : JsEnv,
  key : String,
) -> JsKvNamespace =
  #| (env, key) => env[key]

///|
extern "js" fn js_kv_get(
  ns : JsKvNamespace,
  key : String,
) -> @js_async.Promise[JsKvGetResult] =
  #| async (ns, key) => {
  #|   const v = await ns.get(key, "text");
  #|   if (v === null || v === undefined) {
  #|     return { found: false, value: "" };
  #|   }
  #|   return { found: true, value: String(v) };
  #| }

///|
extern "js" fn js_kv_get_found(res : JsKvGetResult) -> Bool =
  #| (res) => Boolean(res && res.found)

///|
extern "js" fn js_kv_get_value(res : JsKvGetResult) -> String =
  #| (res) => String(res?.value ?? "")

///|
extern "js" fn js_kv_put(
  ns : JsKvNamespace,
  key : String,
  value : String,
  has_ttl : Bool,
  ttl_sec : Int32,
) -> @js_async.Promise[Unit] =
  #| async (ns, key, value, hasTtl, ttlSec) => {
  #|   if (hasTtl) {
  #|     const eff = ttlSec < 60 ? 60 : ttlSec;
  #|     await ns.put(key, value, { expirationTtl: eff });
  #|   } else {
  #|     await ns.put(key, value);
  #|   }
  #| }

///|
extern "js" fn js_kv_delete(
  ns : JsKvNamespace,
  key : String,
) -> @js_async.Promise[Unit] =
  #| async (ns, key) => {
  #|   await ns.delete(key);
  #| }

///|
/// Cloudflare Workers `KVNamespace` adapter implementing `@runtime.KvStore`.
///
/// Notes:
/// - Positive `ttl_sec` values below `60` are clamped to `60` seconds to comply with
///   Cloudflare KV's minimum `expirationTtl` requirement; `ttl_sec <= 0` deletes the key.
/// - Cloudflare KV is eventually consistent and does not provide atomic compare-and-swap;
///   `KvStore::supports_atomic_cas` remains `false`, preventing unsafe distributed locks.
struct CfKvStore {
  ns : JsKvNamespace
}

///|
pub fn CfKvStore::CfKvStore(ns : JsKvNamespace) -> CfKvStore {
  { ns, }
}

///|
/// Extracts a Cloudflare `KVNamespace` binding from `JsEnv` and wraps it as `CfKvStore`.
/// Rejects missing, null, non-KV, and inherited `Object.prototype` keys.
pub fn CfKvStore::from_env(env : JsEnv, key~ : String = "KV") -> CfKvStore? {
  if js_env_has_kv(env, key) {
    Some({ ns: js_env_get_kv_unchecked(env, key), })
  } else {
    None
  }
}

///|
/// Reads a Cloudflare Workers `KVNamespace` binding from `JsEnv` and wraps it as `CfKvStore`.
pub fn JsEnv::get_kv(self : JsEnv, key : String) -> CfKvStore? {
  CfKvStore::from_env(self, key~)
}

///|
pub impl @runtime.KvStore for CfKvStore with fn get(
  self : CfKvStore,
  key : StringView,
) -> String? raise @runtime.RuntimeError {
  let res = js_kv_get(self.ns, key.to_owned()).wait() catch {
    err =>
      raise @runtime.RuntimeError::IoFailure(
        "CF KV get failed: \{err.to_string()}",
      )
  }
  if js_kv_get_found(res) {
    Some(js_kv_get_value(res))
  } else {
    None
  }
}

///|
pub impl @runtime.KvStore for CfKvStore with fn put(
  self : CfKvStore,
  key : StringView,
  value : StringView,
  ttl_sec? : Int32,
) -> Unit raise @runtime.RuntimeError {
  match ttl_sec {
    Some(sec) if sec <= 0 => {
      js_kv_delete(self.ns, key.to_owned()).wait() catch {
        err =>
          raise @runtime.RuntimeError::IoFailure(
            "CF KV delete (ttl<=0) failed: \{err.to_string()}",
          )
      }
      return
    }
    Some(sec) =>
      js_kv_put(self.ns, key.to_owned(), value.to_owned(), true, sec).wait() catch {
        err =>
          raise @runtime.RuntimeError::IoFailure(
            "CF KV put failed: \{err.to_string()}",
          )
      }
    None =>
      js_kv_put(self.ns, key.to_owned(), value.to_owned(), false, 0).wait() catch {
        err =>
          raise @runtime.RuntimeError::IoFailure(
            "CF KV put failed: \{err.to_string()}",
          )
      }
  }
}

///|
pub impl @runtime.KvStore for CfKvStore with fn delete(
  self : CfKvStore,
  key : StringView,
) -> Unit raise @runtime.RuntimeError {
  js_kv_delete(self.ns, key.to_owned()).wait() catch {
    err =>
      raise @runtime.RuntimeError::IoFailure(
        "CF KV delete failed: \{err.to_string()}",
      )
  }
}
