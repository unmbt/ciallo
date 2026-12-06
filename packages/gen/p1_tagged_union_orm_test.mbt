///|
test "Tagged Union ADT generates SchemaNode::union with discriminator and Eden TS/MBT discriminated unions" {
  let src =
    #|/// Domain event stream union
    #|#ciallo.schema
    #|#ciallo.serde(tag = "type")
    #|pub(all) enum DomainEvent {
    #|  /// #ciallo.rename("created")
    #|  Created(id~ : String, count~ : Int32)
    #|  /// #ciallo.rename("deleted")
    #|  Deleted(id~ : String, reason~ : String?)
    #|  Ping
    #|}
  let generated = @ciallo_gen.generate_schema_source(
    src,
    file_name="events.mbt",
  )
  assert_true(generated.contains("@schema.SchemaNode::union("))
  assert_true(generated.contains("discriminator=\"type\""))
  assert_true(
    generated.contains(
      "@schema.ObjectField::ObjectField(\"type\", @schema.SchemaNode::str_enum([\"created\"]))",
    ),
  )
  assert_true(
    generated.contains(
      "@schema.ObjectField::ObjectField(\"type\", @schema.SchemaNode::str_enum([\"deleted\"]))",
    ),
  )
  assert_true(
    generated.contains(
      "@schema.ObjectField::ObjectField(\"reason\", @schema.schema_ref_of((None : String?)), required=false)",
    ),
  )
  assert_true(generated.contains("schema_id=\"DomainEvent.Ping\""))

  // Verify default payload enum without #ciallo.serde uses MoonBit's "$tag" discriminator
  let default_src =
    #|#ciallo.schema
    #|pub(all) enum Msg {
    #|  Text(body~ : String)
    #|  Binary(Bytes)
    #|}
  let default_gen = @ciallo_gen.generate_schema_source(
    default_src,
    file_name="msg.mbt",
  )
  assert_true(default_gen.contains("discriminator=\"$tag\""))
  assert_true(
    default_gen.contains(
      "@schema.ObjectField::ObjectField(\"0\", @schema.schema_ref_of((None : Bytes?)))",
    ),
  )

  // Verify OpenAPI 3.1 oneOf + discriminator through Eden TS & Eden MBT
  let oa_str =
    #|{
    #|  "openapi": "3.1.0",
    #|  "info": { "title": "Events API", "version": "1.0.0" },
    #|  "components": {
    #|    "schemas": {
    #|      "DomainEvent": {
    #|        "oneOf": [
    #|          {
    #|            "type": "object",
    #|            "properties": {
    #|              "type": { "type": "string", "enum": ["created"] },
    #|              "id": { "type": "string" },
    #|              "count": { "type": "integer" }
    #|            },
    #|            "required": ["type", "id", "count"]
    #|          },
    #|          {
    #|            "type": "object",
    #|            "properties": {
    #|              "type": { "type": "string", "enum": ["deleted"] },
    #|              "id": { "type": "string" },
    #|              "reason": { "type": "string" }
    #|            },
    #|            "required": ["type", "id"]
    #|          },
    #|          {
    #|            "type": "object",
    #|            "properties": {
    #|              "type": { "type": "string", "enum": ["ping"] }
    #|            },
    #|            "required": ["type"]
    #|          }
    #|        ],
    #|        "discriminator": { "propertyName": "type" }
    #|      }
    #|    }
    #|  },
    #|  "paths": {
    #|    "/events": {
    #|      "post": {
    #|        "operationId": "publish_event",
    #|        "requestBody": {
    #|          "required": true,
    #|          "content": {
    #|            "application/json": {
    #|              "schema": { "$ref": "#/components/schemas/DomainEvent" }
    #|            }
    #|          }
    #|        },
    #|        "responses": {
    #|          "200": {
    #|            "description": "OK",
    #|            "content": {
    #|              "application/json": {
    #|                "schema": { "$ref": "#/components/schemas/DomainEvent" }
    #|              }
    #|            }
    #|          }
    #|        }
    #|      }
    #|    }
    #|  }
    #|}
  let oa_json = @json.parse(oa_str)

  // Eden TS emits TypeScript discriminated union
  let ts = @ciallo_gen.generate_eden_ts(oa_json)
  assert_true(ts.contains("export type DomainEvent = ("))
  assert_true(ts.contains("\"type\": \"created\";"))
  assert_true(ts.contains("\"type\": \"deleted\";"))
  assert_true(ts.contains("\"type\": \"ping\";"))
  assert_true(ts.contains("\"reason\"?: string;"))

  // Eden MBT emits MoonBit ADT enum + ToJson/FromJson
  let mbt = @ciallo_gen.generate_eden_mbt(oa_json)
  assert_true(mbt.contains("pub(all) enum DomainEvent {"))
  assert_true(mbt.contains("Created("))
  assert_true(mbt.contains("Deleted("))
  assert_true(mbt.contains("  Ping\n"))
  assert_true(mbt.contains("pub impl @json.ToJson for DomainEvent"))
  assert_true(mbt.contains("pub impl @json.FromJson for DomainEvent"))
}

///|
test "orm_gen emits New<Entity>, insert_many_*, upsert_*, upsert_many_*, and list_*_composite_cursor" {
  let src =
    #|#orm.table(name="items")
    #|pub(all) struct Item {
    #|  /// #orm.pk(auto_increment=true)
    #|  id : Int64
    #|  /// #orm.col(unique=true)
    #|  sku : String
    #|  price : Int32
    #|}
  let gen = @ciallo_gen.generate_orm_source(src, file_name="items.mbt")
  assert_true(gen.contains("pub(all) struct NewItem {"))
  assert_true(gen.contains("ItemQueries::insert_many_item"))
  assert_true(gen.contains("ItemQueries::upsert_item"))
  assert_true(gen.contains("ItemQueries::upsert_many_item"))
  assert_true(gen.contains("ItemQueries::list_item_composite_cursor"))
  assert_true(gen.contains("@query.insert_many_exec("))
  assert_true(gen.contains("@query.find_composite_cursor_page_exec("))
}

///|
test "review regressions: schema_gen tag collision, eden_mbt keyword/digit/shadowing/$ref/ctor dedup, eden_ts empty oneOf & leading digit" {
  // 1. schema_gen rejects payload field colliding with discriminator tag field
  let colliding_src =
    #|#ciallo.schema
    #|#ciallo.serde(tag = "kind")
    #|pub(all) enum BadUnion {
    #|  Event(kind~ : String, id~ : Int32)
    #|}
  let collision_res = Some(
    @ciallo_gen.generate_schema_source(colliding_src, file_name="bad.mbt"),
  ) catch {
    _ => None
  }
  assert_true(collision_res is None)

  // 2. eden_mbt resolves $ref variants, escapes keywords & leading digits, deduplicates ctors, and avoids local var shadowing (obj/map/path/v)
  let oa_edge_str =
    #|{
    #|  "openapi": "3.1.0",
    #|  "info": { "title": "Edge API", "version": "1.0.0" },
    #|  "components": {
    #|    "schemas": {
    #|      "404Error": {
    #|        "type": "object",
    #|        "properties": { "code": { "type": "string" } },
    #|        "required": ["code"]
    #|      },
    #|      "EmptyUnion": { "oneOf": [] },
    #|      "RefVariantA": {
    #|        "type": "object",
    #|        "properties": {
    #|          "type": { "type": "string", "const": "user_created" },
    #|          "obj": { "type": "string" },
    #|          "map": { "type": "string" },
    #|          "path": { "type": "string" },
    #|          "v": { "type": "string" },
    #|          "0": { "type": "string" },
    #|          "pub": { "type": "string" },
    #|          "return": { "type": "string" }
    #|        },
    #|        "required": ["type", "obj", "map", "path", "0", "pub", "return"]
    #|      },
    #|      "EdgeEvent": {
    #|        "oneOf": [
    #|          { "$ref": "#/components/schemas/RefVariantA" },
    #|          {
    #|            "type": "object",
    #|            "properties": {
    #|              "type": { "type": "string", "const": "user-created" }
    #|            },
    #|            "required": ["type"]
    #|          }
    #|        ],
    #|        "discriminator": { "propertyName": "type" }
    #|      }
    #|    }
    #|  },
    #|  "paths": {}
    #|}
  let oa_edge = @json.parse(oa_edge_str)
  let mbt = @ciallo_gen.generate_eden_mbt(oa_edge)
  assert_true(mbt.contains("pub(all) struct T404Error {"))
  assert_true(mbt.contains("pub(all) enum EdgeEvent {"))
  assert_true(mbt.contains("UserCreated("))
  assert_true(mbt.contains("  UserCreated2\n"))
  assert_true(mbt.contains("arg_0~ : String"))
  assert_true(mbt.contains("pub_~ : String"))
  assert_true(mbt.contains("return_~ : String"))
  assert_true(mbt.contains("let __obj : Map[String, Json]"))
  assert_true(mbt.contains("guard __json is Object(__map)"))

  // 3. eden_ts handles empty oneOf -> never and leading-digit type names -> T404Error
  let ts = @ciallo_gen.generate_eden_ts(oa_edge)
  assert_true(ts.contains("export type T404Error = "))
  assert_true(ts.contains("export type EmptyUnion = never;"))

  // 4. orm_gen handles auto-increment-only entity without emitting unused `NewSeq` or `item` warnings
  let auto_only_src =
    #|#orm.table(name="seq")
    #|pub(all) struct Seq {
    #|  /// #orm.pk(auto_increment=true)
    #|  id : Int64
    #|}
  let seq_gen = @ciallo_gen.generate_orm_source(
    auto_only_src,
    file_name="seq.mbt",
  )
  assert_false(seq_gen.contains("struct NewSeq"))
  assert_false(seq_gen.contains("insert_many_seq"))
  assert_false(seq_gen.contains("upsert_seq"))

  // 5. eden_mbt handles chained $ref, non-colliding ctor dedup (foo, foo2, foo_), noraise keyword, and optional null
  let oa_chain_str =
    #|{
    #|  "openapi": "3.1.0",
    #|  "info": { "title": "Chain API", "version": "1.0.0" },
    #|  "components": {
    #|    "schemas": {
    #|      "LeafVariant": {
    #|        "type": "object",
    #|        "properties": {
    #|          "type": { "type": "string", "const": "foo" },
    #|          "noraise": { "type": "string" }
    #|        },
    #|        "required": ["type"]
    #|      },
    #|      "AliasVariant": { "$ref": "#/components/schemas/LeafVariant" },
    #|      "ChainUnion": {
    #|        "oneOf": [
    #|          { "$ref": "#/components/schemas/AliasVariant" },
    #|          {
    #|            "type": "object",
    #|            "properties": { "type": { "type": "string", "const": "foo2" } },
    #|            "required": ["type"]
    #|          },
    #|          {
    #|            "type": "object",
    #|            "properties": { "type": { "type": "string", "const": "foo_" } },
    #|            "required": ["type"]
    #|          }
    #|        ],
    #|        "discriminator": { "propertyName": "type" }
    #|      }
    #|    }
    #|  },
    #|  "paths": {}
    #|}
  let chain_mbt = @ciallo_gen.generate_eden_mbt(@json.parse(oa_chain_str))
  assert_true(chain_mbt.contains("pub(all) enum ChainUnion {"))
  assert_true(chain_mbt.contains("Foo(noraise_~ : String?)"))
  assert_true(chain_mbt.contains("  Foo2\n"))
  assert_true(chain_mbt.contains("  Foo3\n"))
  assert_true(chain_mbt.contains("Some(Null) | None => None"))
}

///|
test "GEN-02, GEN-03, GEN-04: recursive cycle guard, custom enum ToJson/FromJson, and composite PK CRUD" {
  // GEN-02: Recursive & mutually recursive structs emit cycle guards in contains_dynamic_or_sensitive
  let rec_src =
    #|#ciallo.schema
    #|pub(all) struct TreeNode {
    #|  id : Int32
    #|  children : Array[TreeNode]
    #|}
  let rec_gen = @ciallo_gen.generate_schema_source(
    rec_src,
    file_name="tree.mbt",
  )
  assert_true(rec_gen.contains("_ciallo_visiting_TreeNode"))
  assert_true(rec_gen.contains("if _ciallo_visiting_TreeNode.val {"))
  assert_true(
    rec_gen.contains("defer { _ciallo_visiting_TreeNode.val = false }"),
  )

  // GEN-03: Enum with #ciallo.serde(tag="type") + #ciallo.rename generates matching ToJson & FromJson,
  // including Nullable[T]? PATCH tri-state preservation and unit-only enums with tag="$tag"
  let custom_enum_src =
    #|#ciallo.schema
    #|#ciallo.serde(tag = "type")
    #|pub(all) enum AuditEvent {
    #|  /// #ciallo.rename("user_created")
    #|  UserCreated(id~ : Int32, note~ : @schema.Nullable[String]?)
    #|  Ping
    #|}
    #|
    #|#ciallo.schema
    #|#ciallo.serde(tag = "$tag")
    #|pub(all) enum UnitTaggedStatus {
    #|  Ok
    #|  Fail
    #|}
  let enum_gen = @ciallo_gen.generate_schema_source(
    custom_enum_src,
    file_name="audit.mbt",
  )
  assert_true(enum_gen.contains("pub impl ToJson for AuditEvent"))
  assert_true(enum_gen.contains("pub impl FromJson for AuditEvent"))
  assert_true(enum_gen.contains("\"type\", Json::string(\"user_created\")"))
  assert_true(enum_gen.contains("Some(String(\"user_created\")) =>"))
  // Nullable[String]? must NOT collapse Some(Null) into None
  assert_false(enum_gen.contains("Some(Null) | None => None"))
  assert_true(enum_gen.contains("pub impl ToJson for UnitTaggedStatus"))
  assert_true(enum_gen.contains("pub impl FromJson for UnitTaggedStatus"))
  // Combining #ciallo.serde(tag=...) with #derive(ToJson, FromJson) must be rejected at codegen time
  let conflict_enum_src =
    #|#ciallo.schema
    #|#ciallo.serde(tag = "type")
    #|#derive(ToJson, FromJson)
    #|pub(all) enum BadEvent {
    #|  Ping
    #|}
  try
    ignore(
      @ciallo_gen.generate_schema_source(conflict_enum_src, file_name="bad.mbt"),
    )
  catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) =>
      assert_true(message.contains("remove #derive(ToJson, FromJson)"))
    other => fail("expected InvalidSource, got \{Repr(other)}")
  } noraise {
    _ =>
      fail(
        "expected InvalidSource when #derive(ToJson, FromJson) conflicts with #ciallo.serde",
      )
  }

  // GEN-04: Composite PK generates *_by_pk requiring ALL PK columns in @ast.Expr::And([...])
  let comp_pk_src =
    #|#orm.table(name="org_members")
    #|pub(all) struct OrgMember {
    #|  /// #orm.pk
    #|  tenant_id : Int64
    #|  /// #orm.pk
    #|  user_id : Int64
    #|  role : String
    #|}
  let comp_gen = @ciallo_gen.generate_orm_source(
    comp_pk_src,
    file_name="org_member.mbt",
  )
  assert_false(comp_gen.contains("find_org_member_by_id"))
  assert_false(comp_gen.contains("update_org_member_by_id"))
  assert_false(comp_gen.contains("delete_org_member_by_id"))
  assert_true(comp_gen.contains("find_org_member_by_pk"))
  assert_true(comp_gen.contains("update_org_member_by_pk"))
  assert_true(comp_gen.contains("delete_org_member_by_pk"))
  assert_true(
    comp_gen.contains(
      "@ast.Expr::And([org_member_col_tenant_id.eq(tenant_id), org_member_col_user_id.eq(user_id)])",
    ),
  )
}
