///|
extern "js" fn js_make_kv_test_env() -> @ciallo_js.JsEnv =
  #| () => {
  #|   const map = new Map();
  #|   const ttls = new Map();
  #|   const kv = {
  #|     __ttls: ttls,
  #|     async get(key, _type) {
  #|       if (key === "__boom__") throw new Error("kv read failure");
  #|       return map.has(key) ? map.get(key) : null;
  #|     },
  #|     async put(key, value, opts) {
  #|       if (key === "__boom__") throw new Error("kv write failure");
  #|       map.set(key, String(value));
  #|       if (opts && typeof opts.expirationTtl === "number") {
  #|         ttls.set(key, opts.expirationTtl);
  #|       } else {
  #|         ttls.delete(key);
  #|       }
  #|     },
  #|     async delete(key) {
  #|       map.delete(key);
  #|       ttls.delete(key);
  #|     },
  #|   };
  #|   return {
  #|     KV: kv,
  #|     RATE_LIMIT_KV: kv,
  #|     NOT_KV: { get() {} },
  #|     STR_VAR: "hello",
  #|   };
  #| }

///|
extern "js" fn js_read_recorded_ttl(
  env : @ciallo_js.JsEnv,
  key : String,
) -> Int32 =
  #| (env, key) => {
  #|   const v = env.KV.__ttls.get(key);
  #|   return typeof v === "number" ? (v | 0) : -1;
  #| }

///|
async test "CfKvStore from_env/get_kv extraction, prototype safety, roundtrip, TTL clamping, and non-atomic CAS" {
  let js_env = js_make_kv_test_env()

  // Missing, partial, scalar, and prototype keys rejected
  assert_true(js_env.get_kv("MISSING") is None)
  assert_true(js_env.get_kv("NOT_KV") is None)
  assert_true(js_env.get_kv("STR_VAR") is None)
  assert_true(js_env.get_kv("toString") is None)
  assert_true(@ciallo_js.CfKvStore::from_env(js_env, key="MISSING") is None)

  let kv_store = match js_env.get_kv("RATE_LIMIT_KV") {
    Some(s) => s
    None => fail("expected CfKvStore for RATE_LIMIT_KV")
  }
  assert_true(@ciallo_js.CfKvStore::from_env(js_env) is Some(_))

  let store : &@runtime.KvStore = kv_store
  assert_false(store.supports_atomic_cas())

  // Basic get/put/delete + empty string and NUL sentinel-like string preserved faithfully
  assert_eq(store.get("missing"), None)
  store.put("greeting", "ciallo")
  assert_eq(store.get("greeting"), Some("ciallo"))
  assert_eq(js_read_recorded_ttl(js_env, "greeting"), -1)

  store.put("empty", "")
  assert_eq(store.get("empty"), Some(""))

  store.put("sentinel", "\u{0000}__NULL__")
  assert_eq(store.get("sentinel"), Some("\u{0000}__NULL__"))

  // TTL clamping (< 60s -> 60s, >= 60s preserved, <= 0 deletes)
  store.put("short_ttl", "v1", ttl_sec=15)
  assert_eq(js_read_recorded_ttl(js_env, "short_ttl"), 60)
  store.put("long_ttl", "v2", ttl_sec=180)
  assert_eq(js_read_recorded_ttl(js_env, "long_ttl"), 180)
  store.put("long_ttl", "v3", ttl_sec=0)
  assert_eq(store.get("long_ttl"), None)

  store.delete("greeting")
  assert_eq(store.get("greeting"), None)

  // Host rejection maps to RuntimeError::IoFailure
  let got_err = try {
    ignore(store.get("__boom__"))
    false
  } catch {
    @runtime.RuntimeError::IoFailure(msg) => msg.contains("kv read failure")
    _ => false
  }
  assert_true(got_err)
}
