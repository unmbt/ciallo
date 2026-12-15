///|
test "TASK-01: struct #ciallo.serde(rename_all=\"camelCase\") and field #ciallo.rename generate matching Schema/ToJson/FromJson" {
  let src =
    #|/// Admin user query
    #|#ciallo.schema
    #|#ciallo.serde(rename_all="camelCase")
    #|#derive(Debug, Eq)
    #|pub(all) struct UserPageQuery {
    #|  page_num : Int32
    #|  page_size : Int32
    #|  dept_id : Int64?
    #|  h5_url : String?
    #|  keep_alive : Bool
    #|  /// #ciallo.rename("xCustomFlag")
    #|  internal_flag : String
    #|  bio : @schema.Nullable[String]?
    #|  #ciallo.sensitive
    #|  password_hash : String
    #|}
    #|
    #|#ciallo.schema
    #|#ciallo.serde(rename_all="camelCase")
    #|#derive(Debug, Eq)
    #|pub(all) struct PageResult[T] {
    #|  page_num : Int32
    #|  page_size : Int32
    #|  total_count : Int64
    #|  records : Array[T]
    #|}
    #|
    #|#ciallo.schema
    #|#ciallo.serde(rename_all="camelCase")
    #|#derive(Debug, Eq)
    #|pub(all) struct MenuTreeResp {
    #|  menu_id : Int64
    #|  parent_id : Int64
    #|  keep_alive : Bool
    #|  children : Array[MenuTreeResp]
    #|}
  let out = @ciallo_gen.generate_schema_source(src, file_name="admin_dto.mbt")
  // Wire names in Schema
  assert_true(out.contains("ObjectField(\"pageNum\","))
  assert_true(out.contains("ObjectField(\"pageSize\","))
  assert_true(out.contains("ObjectField(\"deptId\","))
  assert_true(out.contains("ObjectField(\"h5Url\","))
  assert_true(out.contains("ObjectField(\"keepAlive\","))
  assert_true(out.contains("ObjectField(\"xCustomFlag\","))
  assert_true(out.contains("ObjectField(\"bio\","))
  // Sensitive field omitted from schema_node, triggers contains_dynamic_or_sensitive = true
  assert_false(out.contains("ObjectField(\"passwordHash\","))
  assert_true(
    out.contains("contains_dynamic_or_sensitive(_proxy) -> Bool {\n  true\n}"),
  )
  // Matching ToJson/FromJson + pub extend generated for UserPageQuery
  assert_true(out.contains("pub impl ToJson for UserPageQuery with fn to_json"))
  assert_true(out.contains("pub extend UserPageQuery with ToJson::{to_json}"))
  assert_true(
    out.contains("pub impl FromJson for UserPageQuery with fn from_json"),
  )
  assert_true(out.contains("__m[\"pageNum\"] = ToJson::to_json(self.page_num)"))
  assert_true(
    out.contains("__m[\"xCustomFlag\"] = ToJson::to_json(self.internal_flag)"),
  )
  assert_true(out.contains("path.add_key(\"pageNum\")"))
  assert_true(out.contains("missing required field 'xCustomFlag'"))
  // Optional Nullable preserves missing vs explicit null
  assert_true(
    out.contains(
      "match __m.get(\"bio\") {\n        None => None\n        Some(raw) => Some(FromJson::from_json(raw, path.add_key(\"bio\")))",
    ),
  )
  // Generic PageResult[T]
  assert_true(
    out.contains(
      "pub impl[T : ToJson] ToJson for PageResult[T] with fn to_json",
    ),
  )
  assert_true(out.contains("pub extend PageResult with ToJson::{to_json}"))
  assert_true(
    out.contains(
      "pub impl[T : FromJson] FromJson for PageResult[T] with fn from_json",
    ),
  )
  assert_true(out.contains("ObjectField(\"totalCount\","))
  // Self-referential MenuTreeResp has cycle guard and custom serde
  assert_true(out.contains("_ciallo_visiting_MenuTreeResp"))
  assert_true(out.contains("ObjectField(\"menuId\","))
  assert_true(out.contains("ObjectField(\"parentId\","))
  assert_true(out.contains("pub impl ToJson for MenuTreeResp"))
  assert_true(out.contains("pub impl FromJson for MenuTreeResp"))
}

///|
test "TASK-01: PascalCase, kebab-case, standalone field #ciallo.rename, diagnostics, and backwards compat" {
  let strategies_src =
    #|#ciallo.schema
    #|#ciallo.serde(rename_all="PascalCase")
    #|pub(all) struct PascalDto {
    #|  user_id : Int64
    #|}
    #|
    #|#ciallo.schema
    #|#ciallo.serde(rename_all="kebab-case")
    #|pub(all) struct KebabDto {
    #|  trace_id : String
    #|}
    #|
    #|#ciallo.schema
    #|pub(all) struct FieldRenameOnly {
    #|  #ciallo.rename("user_name")
    #|  username : String
    #|}
    #|
    #|#ciallo.schema
    #|#derive(Debug, Eq, ToJson, FromJson)
    #|pub(all) struct LegacyDto {
    #|  page_num : Int32
    #|}
  let out = @ciallo_gen.generate_schema_source(
    strategies_src,
    file_name="strat.mbt",
  )
  assert_true(out.contains("ObjectField(\"UserId\","))
  assert_true(out.contains("ObjectField(\"trace-id\","))
  assert_true(out.contains("ObjectField(\"user_name\","))
  assert_true(out.contains("pub impl ToJson for FieldRenameOnly"))
  // LegacyDto without rename_all/rename must NOT generate ToJson/FromJson
  assert_true(out.contains("ObjectField(\"page_num\","))
  assert_false(out.contains("pub impl ToJson for LegacyDto"))
  assert_false(out.contains("pub impl FromJson for LegacyDto"))

  // Conflict with #derive(ToJson, FromJson) must be rejected
  let conflict_src =
    #|#ciallo.schema
    #|#ciallo.serde(rename_all="camelCase")
    #|#derive(Debug, ToJson, FromJson)
    #|pub(all) struct BadConflict {
    #|  user_id : Int64
    #|}
  let mut got_conflict = false
  ignore(@ciallo_gen.generate_schema_source(conflict_src, file_name="bad.mbt")) catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) => {
      assert_true(message.contains("remove #derive(ToJson, FromJson)"))
      got_conflict = true
    }
    _ => fail("expected InvalidSource for derive conflict")
  }
  assert_true(got_conflict)

  // Duplicate wire field name must be rejected
  let dup_src =
    #|#ciallo.schema
    #|#ciallo.serde(rename_all="camelCase")
    #|pub(all) struct BadDup {
    #|  user_id : Int64
    #|  #ciallo.rename("userId")
    #|  account_id : Int64
    #|}
  let mut got_dup = false
  ignore(@ciallo_gen.generate_schema_source(dup_src, file_name="dup.mbt")) catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) => {
      assert_true(message.contains("duplicate JSON wire field name 'userId'"))
      got_dup = true
    }
    _ => fail("expected InvalidSource for duplicate wire field")
  }
  assert_true(got_dup)

  // Invalid rename_all strategy must be rejected
  let bad_strat =
    #|#ciallo.schema
    #|#ciallo.serde(rename_all="SCREAMING")
    #|pub(all) struct BadStrat {
    #|  user_id : Int64
    #|}
  let mut got_bad_strat = false
  ignore(@ciallo_gen.generate_schema_source(bad_strat, file_name="s.mbt")) catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) => {
      assert_true(message.contains("invalid rename_all strategy"))
      got_bad_strat = true
    }
    _ => fail("expected InvalidSource for invalid rename_all")
  }
  assert_true(got_bad_strat)
}

///|
test "TASK-02: Eden TS emits CialloOperations, tag namespaces, auth/filter/timeout/meta, onError and shouldRetry" {
  let spec : Json = {
    "openapi": "3.1.0",
    "info": { "title": "Admin API", "version": "1.0.0" },
    "components": {
      "schemas": {
        "UserItem": {
          "type": "object",
          "properties": {
            "id": { "type": "string", "format": "int64" },
            "userName": { "type": "string" },
          },
          "required": ["id", "userName"],
        },
      },
    },
    "paths": {
      "/api/v1/system/users": {
        "get": {
          "operationId": "system_user_page",
          "tags": ["system-user"],
          "parameters": [
            {
              "name": "pageNum",
              "in": "query",
              "required": false,
              "schema": { "type": "integer" },
            },
          ],
          "responses": {
            "200": {
              "description": "OK",
              "content": {
                "application/json": {
                  "schema": {
                    "type": "array",
                    "items": { "$ref": "#/components/schemas/UserItem" },
                  },
                },
              },
            },
          },
        },
      },
      "/api/v1/system/users/{id}": {
        "delete": {
          "operationId": "delete_user",
          "tags": ["system-user"],
          "parameters": [
            {
              "name": "id",
              "in": "path",
              "required": true,
              "schema": { "type": "string" },
            },
          ],
          "responses": { "204": { "description": "No Content" } },
        },
      },
      "/api/v1/auth": {
        "get": {
          "operationId": "auth",
          "tags": ["auth"],
          "responses": { "204": { "description": "No Content" } },
        },
      },
    },
  }
  let ts = @ciallo_gen.generate_eden_ts(spec, with_runtime=true)
  // Named operation types
  assert_true(ts.contains("export interface CialloOperations {"))
  assert_true(
    ts.contains("export type OpParams<K extends keyof CialloOperations>"),
  )
  assert_true(
    ts.contains("export type OpQuery<K extends keyof CialloOperations>"),
  )
  assert_true(
    ts.contains("export type OpBody<K extends keyof CialloOperations>"),
  )
  assert_true(
    ts.contains("export type OpResponse<K extends keyof CialloOperations>"),
  )
  assert_true(
    ts.contains("export type CialloClient = ReturnType<typeof createClient>;"),
  )
  // Hooks, meta, timeoutMs, auth token, query filtering
  assert_true(ts.contains("meta?: Record<string, unknown>;"))
  assert_true(ts.contains("timeoutMs?: number;"))
  assert_true(ts.contains("export interface ErrorContext {"))
  assert_true(ts.contains("export type ErrorHook ="))
  assert_true(ts.contains("export type RetryHook ="))
  assert_true(ts.contains("getAuthToken?:"))
  assert_true(ts.contains("authHeaderName?: string;"))
  assert_true(ts.contains("filterQueryValue?:"))
  assert_true(ts.contains("onError?: ErrorHook;"))
  assert_true(ts.contains("shouldRetry?: RetryHook;"))
  assert_true(ts.contains("maxRetries?: number;"))
  // Tag namespace grouping + prefix stripping + collision isolation (`auth` op collides with `auth` tag)
  assert_true(ts.contains("const tags = {"))
  assert_true(
    ts.contains(
      "systemUser: {\n      page: ops.systemUserPage,\n      deleteUser: ops.deleteUser,\n    },",
    ),
  )
  assert_true(ts.contains("    systemUser: tags.systemUser,"))
  assert_true(ts.contains("      systemUser: safeTags.systemUser,"))
  // Colliding tag `auth` stays isolated inside `tags.auth`, NOT overwriting root `auth` method
  assert_true(ts.contains("    auth: {\n      auth: ops.auth,\n    },"))
  assert_false(ts.contains("    auth: tags.auth,"))
}
