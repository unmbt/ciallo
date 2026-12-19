///|
test "R5 TASK-10: priv struct with #ciallo.schema emits package-private impl and extend" {
  let src =
    #|#ciallo.schema
    #|#ciallo.serde(rename_all="camelCase")
    #|priv struct RawConfig {
    #|  #ciallo.string(min_len=1)
    #|  db_url : String
    #|  port : Int32?
    #|}
    #|
    #|#ciallo.schema
    #|pub struct PublicDto {
    #|  id : Int32
    #|}
  let generated = @ciallo_gen.generate_schema_source(src, file_name="cfg.mbt")
  // Private struct must NOT emit `pub impl` or `pub extend`
  assert_true(generated.contains("\nimpl @schema.Schema for RawConfig with fn"))
  assert_false(generated.contains("pub impl @schema.Schema for RawConfig"))
  assert_true(generated.contains("\nimpl ToJson for RawConfig with fn"))
  assert_false(generated.contains("pub impl ToJson for RawConfig"))
  assert_true(generated.contains("\nextend RawConfig with ToJson::{to_json}"))
  assert_false(generated.contains("pub extend RawConfig"))
  assert_true(generated.contains("\nimpl FromJson for RawConfig with fn"))
  assert_false(generated.contains("pub impl FromJson for RawConfig"))
  // Public struct still emits `pub impl`
  assert_true(
    generated.contains("pub impl @schema.Schema for PublicDto with fn"),
  )
}

///|
test "R5 TASK-14: eden TS client emits onUnauthorized and suppresses onError by default" {
  let spec_str =
    #|{
    #|  "openapi": "3.1.0",
    #|  "info": { "title": "AuthDemo", "version": "1.0.0" },
    #|  "paths": {
    #|    "/me": {
    #|      "get": {
    #|        "operationId": "getMe",
    #|        "responses": {
    #|          "200": {
    #|            "description": "OK",
    #|            "content": { "application/json": { "schema": { "type": "object", "properties": { "id": { "type": "string" } }, "required": ["id"] } } }
    #|          }
    #|        }
    #|      },
    #|      "delete": {
    #|        "operationId": "deleteMe",
    #|        "requestBody": {
    #|          "required": false,
    #|          "content": {
    #|            "application/json": {
    #|              "schema": { "type": "object", "properties": { "reason": { "type": "string" } } }
    #|            }
    #|          }
    #|        },
    #|        "responses": { "204": { "description": "No Content" } }
    #|      }
    #|    }
    #|  }
    #|}
  let parsed = @json.parse(spec_str)
  let ts = @ciallo_gen.generate_eden_ts(parsed, with_runtime=true)
  assert_true(ts.contains("handled?: boolean;"))
  assert_true(ts.contains("onUnauthorized?: ErrorHook;"))
  assert_true(ts.contains("suppressOnErrorWhenUnauthorized?: boolean;"))
  assert_true(ts.contains("resp.status === 401 && options.onUnauthorized"))
  assert_true(ts.contains("if (options.onError && !errCtx.handled)"))
  assert_true(ts.contains("deleteMe(input?: { body?:"))
  assert_true(ts.contains("input?.body"))
}
