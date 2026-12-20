///|
#external
priv type MockCustomBinding

///|
extern "js" fn js_make_test_env() -> @ciallo_js.JsEnv =
  #| () => ({
  #|   APP_ENV: "production",
  #|   EMPTY_STR: "",
  #|   NUM_VAL: 42,
  #|   NULL_VAL: null,
  #|   CUSTOM_OBJ: { tag: "r2-like" },
  #|   ASSETS: {
  #|     async fetch() {
  #|       return new Response("ok");
  #|     },
  #|   },
  #| })

///|
extern "js" fn js_read_custom_tag(b : MockCustomBinding) -> String =
  #| (b) => String(b?.tag ?? "")

///|
async test "TASK-04: JsEnv has/get_var/copy_vars/get_fetcher/get_binding_raw" {
  let js_env = js_make_test_env()

  // 1. JsEnv::has ignores missing/null/prototype keys
  assert_true(js_env.has("APP_ENV"))
  assert_true(js_env.has("EMPTY_STR"))
  assert_true(js_env.has("NUM_VAL"))
  assert_false(js_env.has("NULL_VAL"))
  assert_false(js_env.has("MISSING"))
  assert_false(js_env.has("toString"))
  assert_false(js_env.has("constructor"))

  // 2. JsEnv::get_var only returns JS string values
  assert_eq(js_env.get_var("APP_ENV"), Some("production"))
  assert_eq(js_env.get_var("EMPTY_STR"), Some(""))
  assert_eq(js_env.get_var("NUM_VAL"), None)
  assert_eq(js_env.get_var("ASSETS"), None)
  assert_eq(js_env.get_var("MISSING"), None)

  // 3. JsEnv::copy_vars copies only existing string keys into EnvBuilder
  let env = js_env
    .copy_vars(@runtime.EnvBuilder::EnvBuilder(), [
      "APP_ENV", "EMPTY_STR", "NUM_VAL", "MISSING",
    ])
    .build()
  assert_eq(env.get_var("APP_ENV"), Some("production"))
  assert_eq(env.get_var("EMPTY_STR"), Some(""))
  assert_eq(env.get_var("NUM_VAL"), None)
  assert_eq(env.get_var("MISSING"), None)

  // 4. JsEnv::get_binding_raw extracts custom external bindings cleanly
  let custom : MockCustomBinding? = js_env.get_binding_raw("CUSTOM_OBJ")
  match custom {
    Some(b) => assert_eq(js_read_custom_tag(b), "r2-like")
    None => fail("expected CUSTOM_OBJ binding")
  }
  let missing_custom : MockCustomBinding? = js_env.get_binding_raw("NULL_VAL")
  assert_true(missing_custom is None)

  // 5. JsEnv::get_fetcher recognizes fetch-capable bindings only
  assert_true(js_env.get_fetcher("APP_ENV") is None)
  assert_true(js_env.get_fetcher("CUSTOM_OBJ") is None)
  assert_true(js_env.get_fetcher("ASSETS") is Some(_))
}
