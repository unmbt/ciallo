///|
test "eden_mbt generates strong DTOs for allOf, untagged oneOf/anyOf, and multipart/urlencoded request bodies" {
  let spec : Json = {
    "openapi": "3.1.0",
    "info": { "title": "Wave D Eden API", "version": "1.0.0" },
    "components": {
      "schemas": {
        "BaseEntity": {
          "type": "object",
          "properties": { "id": { "type": "string" } },
          "required": ["id"],
        },
        "AuditedUser": {
          "allOf": [
            { "$ref": "#/components/schemas/BaseEntity" },
            {
              "type": "object",
              "properties": {
                "name": { "type": "string" },
                "nickname": { "type": "string" },
              },
              "required": ["name"],
            },
          ],
        },
        "Cat": {
          "type": "object",
          "properties": { "meow": { "type": "boolean" } },
          "required": ["meow"],
        },
        "Dog": {
          "type": "object",
          "properties": { "bark": { "type": "integer" } },
          "required": ["bark"],
        },
        "Pet": {
          "oneOf": [
            { "$ref": "#/components/schemas/Cat" },
            { "$ref": "#/components/schemas/Dog" },
          ],
        },
        "FlexibleId": {
          "anyOf": [
            { "type": "string" },
            { "type": "integer" },
            { "type": "null" },
          ],
        },
      },
    },
    "paths": {
      "/pets": {
        "post": {
          "operationId": "adopt_pet",
          "requestBody": {
            "required": true,
            "content": {
              "application/json": {
                "schema": { "$ref": "#/components/schemas/Pet" },
              },
            },
          },
          "responses": {
            "200": {
              "description": "OK",
              "content": {
                "application/json": {
                  "schema": { "$ref": "#/components/schemas/AuditedUser" },
                },
              },
            },
          },
        },
      },
      "/upload": {
        "post": {
          "operationId": "upload_avatar",
          "requestBody": {
            "required": true,
            "content": {
              "multipart/form-data": { "schema": { "type": "object" } },
            },
          },
          "responses": { "204": { "description": "No Content" } },
        },
      },
      "/oauth/token": {
        "post": {
          "operationId": "exchange_token",
          "requestBody": {
            "required": true,
            "content": {
              "application/x-www-form-urlencoded": {
                "schema": { "type": "object" },
              },
            },
          },
          "responses": {
            "200": {
              "description": "OK",
              "content": {
                "application/json": {
                  "schema": { "$ref": "#/components/schemas/FlexibleId" },
                },
              },
            },
          },
        },
      },
    },
  }
  let mbt = @ciallo_gen.generate_eden_mbt(spec)

  // allOf flattens $ref + inline object into a strong struct (not `pub type AuditedUser = Json`)
  assert_true(mbt.contains("pub(all) struct AuditedUser {"))
  assert_true(mbt.contains("  id : String"))
  assert_true(mbt.contains("  name : String"))
  assert_true(mbt.contains("  nickname : String?"))
  assert_false(mbt.contains("pub type AuditedUser = Json"))

  // Untagged oneOf generates strong enum with ToJson + extend + FromJson
  assert_true(mbt.contains("pub(all) enum Pet {"))
  assert_true(mbt.contains("  Cat(Cat)"))
  assert_true(mbt.contains("  Dog(Dog)"))
  assert_true(mbt.contains("pub impl @json.ToJson for Pet with fn to_json"))
  assert_true(mbt.contains("pub extend Pet with @json.ToJson::{to_json}"))
  assert_true(mbt.contains("pub impl @json.FromJson for Pet with fn from_json"))

  // Multi-branch anyOf (3 branches incl. null) generates strong enum with Null variant
  assert_true(mbt.contains("pub(all) enum FlexibleId {"))
  assert_true(mbt.contains("  StringVal(String)"))
  assert_true(mbt.contains("  IntVal(Int32)"))
  assert_true(mbt.contains("  Null"))
  assert_true(mbt.contains("if __json is Null {"))

  // multipart/form-data generates @http.FormData param and encode_multipart()
  assert_true(mbt.contains("pub async fn EdenClient::upload_avatar("))
  assert_true(mbt.contains("body~ : @http.FormData"))
  assert_true(
    mbt.contains("let (__ct, __body_bytes) = body.encode_multipart()"),
  )
  assert_true(mbt.contains("__req_headers.set(\"content-type\", __ct)"))
  assert_true(mbt.contains("body=@http.Body::Bytes(__body_bytes)"))

  // application/x-www-form-urlencoded generates @http.FormData param and encode_urlencoded()
  assert_true(mbt.contains("pub async fn EdenClient::exchange_token("))
  assert_true(
    mbt.contains(
      "__req_headers.set(\"content-type\", \"application/x-www-form-urlencoded\")",
    ),
  )
  assert_true(mbt.contains("body=@http.Body::Text(body.encode_urlencoded())"))
  // Non-streaming spec must NOT emit unconstructed EdenStream[T] (--deny-warn clean)
  assert_false(mbt.contains("pub struct EdenStream[T]"))

  // Catch-all Json variant in untagged oneOf must be decoded LAST (after concrete StringVal)
  let union_order_spec : Json = {
    "openapi": "3.1.0",
    "info": { "title": "Union Order", "version": "1.0.0" },
    "components": {
      "schemas": {
        "ObjOrStr": { "oneOf": [{ "type": "object" }, { "type": "string" }] },
      },
    },
    "paths": {},
  }
  let union_mbt = @ciallo_gen.generate_eden_mbt(union_order_spec)
  let str_pos = union_mbt.find("return StringVal(__v)").unwrap()
  let json_pos = union_mbt.find("return Variant1(__v)").unwrap()
  assert_true(str_pos < json_pos)
}

///|
test "wire_gen preserves optional params, detects field collisions, and collects Lifecycle/HealthCheck helpers" {
  let src =
    #|pub struct DbPool {}
    #|pub impl @runtime.Lifecycle for DbPool with fn lifecycle_name(_self) -> String { "db" }
    #|pub impl @runtime.HealthCheck for DbPool with fn check_name(_self) -> String { "db" }
    #|
    #|pub struct Cache {}
    #|pub struct Worker {}
    #|
    #|#ciallo.provider
    #|pub fn provide_db(dsn~ : String, max_conns? : Int32) -> DbPool { ... }
    #|
    #|#ciallo.provider(lifecycle=true, health_check=true)
    #|pub fn provide_worker(db : DbPool, cache? : Cache) -> Worker { ... }
  let wired = @ciallo_gen.generate_wire_source([("app_di.mbt", src)])
  let expected =
    #|// Code generated by ciallo-gen wire. DO NOT EDIT.
    #|
    #|///|
    #|pub(all) struct WiredContainer {
    #|  db_pool : DbPool
    #|  worker : Worker
    #|}
    #|
    #|///|
    #|pub fn WiredContainer::lifecycles(
    #|  self : WiredContainer,
    #|) -> Array[&@runtime.Lifecycle] {
    #|  let out : Array[&@runtime.Lifecycle] = []
    #|  out.push(self.db_pool)
    #|  out.push(self.worker)
    #|  out
    #|}
    #|
    #|///|
    #|pub fn WiredContainer::health_checks(
    #|  self : WiredContainer,
    #|) -> Array[&@runtime.HealthCheck] {
    #|  let out : Array[&@runtime.HealthCheck] = []
    #|  out.push(self.db_pool)
    #|  out.push(self.worker)
    #|  out
    #|}
    #|
    #|///|
    #|pub fn wire_container(dsn~ : String, max_conns? : Int32, cache? : Cache) -> WiredContainer {
    #|  let dep_db_pool : DbPool = provide_db(dsn=dsn, max_conns?=max_conns)
    #|  let dep_worker : Worker = provide_worker(dep_db_pool, cache?=cache)
    #|  {
    #|    db_pool: dep_db_pool,
    #|    worker: dep_worker,
    #|  }
    #|}
    #|
  assert_eq(wired, expected)

  // Normalized WiredContainer field name collision must raise InvalidSource with file and line
  let collision_src =
    #|#ciallo.provider
    #|pub fn make_first() -> UserId { ... }
    #|
    #|#ciallo.provider
    #|pub fn make_second() -> User_Id { ... }
  try @ciallo_gen.generate_wire_source([("collide.mbt", collision_src)]) catch {
    @ciallo_gen.GenError::InvalidSource(file~, line~, message~) => {
      assert_eq(file, "collide.mbt")
      assert_eq(line, 4)
      assert_true(message.contains("user_id"))
      assert_true(message.contains("collision"))
    }
    other =>
      fail("expected InvalidSource on field collision, got \{Repr(other)}")
  } noraise {
    _ => fail("expected InvalidSource on field collision")
  }

  // Adversarial wire_gen cases:
  // 1) Local non-@runtime `trait Lifecycle` must NOT be collected
  // 2) Explicit `#ciallo.provider(lifecycle=false)` must opt out even with `impl @runtime.Lifecycle`
  // 3) Generic `impl[T] @runtime.Lifecycle for Box[T]` must be collected for `Box[String]`
  // 4) External param named `dep_local_thing` must NOT be shadowed by local var
  let adv_src =
    #|pub(open) trait Lifecycle { fn stop(Self) -> Unit }
    #|pub struct LocalThing {}
    #|pub impl Lifecycle for LocalThing with fn stop(_self) -> Unit { () }
    #|
    #|pub struct OptOutDb {}
    #|pub impl @runtime.Lifecycle for OptOutDb with fn lifecycle_name(_self) -> String { "optout" }
    #|
    #|pub struct Box[T] { val : T }
    #|pub impl[T] @runtime.Lifecycle for Box[T] with fn lifecycle_name(_self) -> String { "box" }
    #|
    #|#ciallo.provider
    #|pub fn provide_local(dep_local_thing~ : String) -> LocalThing { ... }
    #|
    #|#ciallo.provider(lifecycle=false)
    #|pub fn provide_optout() -> OptOutDb { ... }
    #|
    #|#ciallo.provider
    #|pub fn provide_box(local : LocalThing) -> Box[String] { ... }
  let adv_wired = @ciallo_gen.generate_wire_source([("adv.mbt", adv_src)])
  assert_false(adv_wired.contains("out.push(self.local_thing)"))
  assert_false(adv_wired.contains("out.push(self.opt_out_db)"))
  assert_true(adv_wired.contains("out.push(self.box_string)"))
  assert_true(adv_wired.contains("let _dep_local_thing : LocalThing ="))
}
