///|
test "Eden MoonBit and TypeScript SDKs preserve typed path/query params, allOf, and multipart FormData" {
  let spec : Json = {
    "openapi": "3.1.0",
    "info": { "title": "Typed Params API", "version": "1.0.0" },
    "components": {
      "schemas": {
        "Combined": {
          "allOf": [
            {
              "type": "object",
              "properties": { "id": { "type": "integer" } },
              "required": ["id"],
            },
            {
              "type": "object",
              "properties": { "label": { "type": "string" } },
              "required": ["label"],
            },
          ],
        },
      },
    },
    "paths": {
      "/orgs/{org_id}/items": {
        "get": {
          "operationId": "list_org_items",
          "parameters": [
            {
              "name": "org_id",
              "in": "path",
              "required": true,
              "schema": { "type": "integer" },
            },
            {
              "name": "limit",
              "in": "query",
              "required": false,
              "schema": { "type": "integer" },
            },
            {
              "name": "active",
              "in": "query",
              "required": true,
              "schema": { "type": "boolean" },
            },
            {
              "name": "tags",
              "in": "query",
              "required": false,
              "schema": { "type": "array", "items": { "type": "string" } },
            },
          ],
          "responses": {
            "200": {
              "description": "OK",
              "content": {
                "application/json": {
                  "schema": { "$ref": "#/components/schemas/Combined" },
                },
              },
            },
          },
        },
      },
      "/upload": {
        "post": {
          "operationId": "upload_file",
          "parameters": [
            {
              "name": "path",
              "in": "query",
              "required": false,
              "schema": { "type": "string" },
            },
          ],
          "requestBody": {
            "required": true,
            "content": {
              "multipart/form-data": { "schema": { "type": "object" } },
            },
          },
          "responses": { "204": { "description": "No Content" } },
        },
      },
    },
  }
  let mbt = @ciallo_gen.generate_eden_mbt(spec)
  assert_true(mbt.contains("org_id~ : Int32"))
  assert_true(mbt.contains("limit? : Int32"))
  assert_true(mbt.contains("active~ : Bool"))
  assert_true(mbt.contains("tags? : Array[String]"))
  assert_true(mbt.contains("org_id.to_string()"))
  assert_true(mbt.contains("active.to_string()"))
  // Internal locals use __ prefix so query param named `path` cannot shadow
  assert_true(mbt.contains("let mut __path ="))
  assert_true(mbt.contains("match path {"))
  // allOf merged DTO struct & multipart FormData body
  assert_true(mbt.contains("pub(all) struct Combined {"))
  assert_true(mbt.contains("body~ : @http.FormData"))
  assert_true(mbt.contains("body.encode_multipart()"))

  let ts = @ciallo_gen.generate_eden_ts(spec)
  assert_true(ts.contains("&"))
  assert_true(ts.contains("body: FormData"))
  assert_true(ts.contains("body instanceof FormData"))
  assert_true(ts.contains("delete headers[k]"))
}
