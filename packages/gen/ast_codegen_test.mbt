///|
test "AST schema_gen handles nested generics, trailing commas, multi-line attrs, UInt32/UInt64, Nullable constraints, and doc descriptions" {
  let src =
    #|/// Account payload model
    #|#ciallo.schema
    #|#derive(Debug, Eq, ToJson, FromJson)
    #|pub(all) struct AccountReq {
    #|  /// Primary user bio
    #|  #ciallo.string(
    #|    min_len=1,
    #|    max_len=200,
    #|  )
    #|  bio : @schema.Nullable[String]
    #|  /// Arbitrary metadata map
    #|  meta : Map[String, Array[Int32]]
    #|  #ciallo.int(min=1, max=100)
    #|  retries : UInt32
    #|  #ciallo.int(min=0)
    #|  quota : UInt64
    #|  #ciallo.sensitive
    #|  password_hash : String
    #|}
  let out = @ciallo_gen.generate_schema_source(src, file_name="account.mbt")
  assert_true(
    out.contains(
      "@schema.SchemaNode::nullable(@schema.SchemaNode::string(min_len=1, max_len=200",
    ),
  )
  assert_true(out.contains("description=\"Primary user bio\""))
  assert_true(
    out.contains(
      "@schema.field_of(\"tags\", (None : Map[String, Array[Int32]]?))",
    ) ||
    out.contains("(None : Map[String, Array[Int32]]?)"),
  )
  assert_true(out.contains("@schema.SchemaNode::integer(min=1L, max=100L"))
  assert_true(out.contains("format=\"uint32\""))
  assert_true(out.contains("format=\"uint64\""))
  assert_false(out.contains("\"password_hash\""))
  assert_true(
    out.contains("contains_dynamic_or_sensitive(_proxy) -> Bool {\n  true\n}"),
  )

  // Int32 with only min=1 must preserve max=2147483647L and format="int32"
  let page_src =
    #|#ciallo.schema
    #|#derive(Debug, Eq)
    #|pub(all) struct PageParams {
    #|  /// #ciallo.int(min=1)
    #|  page_num : Int32?
    #|}
  let page_out = @ciallo_gen.generate_schema_source(
    page_src,
    file_name="page.mbt",
  )
  assert_true(page_out.contains("min=1L, max=2147483647L"))
  assert_true(page_out.contains("format=\"int32\""))
}

///|
test "AST wire_gen handles multi-line generic signatures and trailing commas" {
  let src =
    #|#ciallo.provider
    #|pub async fn provide_cache(
    #|  cfg : Map[String, Array[String]],
    #|) -> CachePool {
    #|  CachePool::connect(cfg)
    #|}
  let out = @ciallo_gen.generate_wire_source([("cache.mbt", src)])
  assert_true(out.contains("pub async fn wire_container("))
  assert_true(out.contains("cfg~ : Map[String, Array[String]]"))
  assert_true(
    out.contains("let dep_cache_pool : CachePool = provide_cache(cfg)"),
  )
}

///|
test "eden_mbt emits strongly-typed DTOs, EdenApiError, EdenStream, and percent-encoded paths; eden_ts handles CRLF, hyphens, and AbortSignal" {
  let oa_str =
    #|{
    #|  "openapi": "3.1.0",
    #|  "info": { "title": "Orders", "version": "1.0.0" },
    #|  "components": {
    #|    "schemas": {
    #|      "OrderStatus": { "type": "string", "enum": ["Pending", "Paid"] },
    #|      "OrderDto": {
    #|        "type": "object",
    #|        "properties": {
    #|          "id": { "type": "string", "format": "int64" },
    #|          "payload": { "type": "string", "format": "byte" },
    #|          "note": { "anyOf": [{ "type": "string" }, { "type": "null" }] },
    #|          "status": { "$ref": "#/components/schemas/OrderStatus" }
    #|        },
    #|        "required": ["id", "status"]
    #|      }
    #|    }
    #|  },
    #|  "paths": {
    #|    "/orders/{order-id}": {
    #|      "get": {
    #|        "operationId": "get-order-by-id",
    #|        "parameters": [
    #|          { "name": "order-id", "in": "path", "required": true, "schema": { "type": "string" } },
    #|          { "name": "x-trace-id", "in": "query", "required": false, "schema": { "type": "string" } }
    #|        ],
    #|        "responses": {
    #|          "200": {
    #|            "description": "OK",
    #|            "content": { "application/json": { "schema": { "$ref": "#/components/schemas/OrderDto" } } }
    #|          }
    #|        }
    #|      }
    #|    },
    #|    "/orders/feed": {
    #|      "get": {
    #|        "operationId": "stream_orders_ndjson",
    #|        "responses": {
    #|          "200": {
    #|            "description": "OK",
    #|            "content": { "application/x-ndjson": { "schema": { "$ref": "#/components/schemas/OrderDto" } } }
    #|          }
    #|        }
    #|      }
    #|    }
    #|  }
    #|}
  let oa = @json.parse(oa_str)
  let mbt = @ciallo_gen.generate_eden_mbt(oa)
  assert_true(mbt.contains("pub(all) suberror EdenApiError"))
  assert_true(mbt.contains("Problem(@core.ProblemDetails)"))
  assert_true(mbt.contains("pub struct EdenStream[T]"))
  assert_true(mbt.contains("pub(all) enum OrderStatus"))
  assert_true(mbt.contains("pub(all) struct OrderDto"))
  assert_true(mbt.contains("payload : @schema.Base64Bytes?"))
  assert_true(mbt.contains("note : @schema.Nullable[String]?"))
  assert_true(mbt.contains("@url.percent_encode(order_id)"))
  assert_true(mbt.contains("@url.encode_query_component("))
  assert_true(mbt.contains("-> OrderDto raise EdenApiError"))
  assert_true(mbt.contains("-> EdenStream[OrderDto] raise EdenApiError"))

  let ts = @ciallo_gen.generate_eden_ts(oa)
  assert_true(ts.contains("/\\r?\\n\\r?\\n/"))
  assert_true(ts.contains("signal?: AbortSignal"))
  assert_true(ts.contains("orderId: string"))
  assert_true(ts.contains("xTraceId?: string"))
  assert_true(ts.contains("\"x-trace-id\": input?.query?.xTraceId"))
  assert_true(ts.contains("async getOrderById("))
}

///|
test "AST orm_gen emits full CRUD, soft+hard delete, pagination, custom PK/FK/table relations, and fn-attached #orm.sql" {
  let src =
    #|#orm.entity(name="accounts", soft_delete="deleted_at", tenant="org_id")
    #|#orm.index(name="idx_accounts_email", columns="email", unique=true)
    #|pub(all) struct Account {
    #|  /// #orm.pk(auto_increment=false)
    #|  id : Uuid
    #|  email : String
    #|  /// #orm.has_many(target=Invoice, fk="account_id", table="billing_invoices")
    #|}
    #|
    #|#orm.entity(name="billing_invoices")
    #|pub(all) struct Invoice {
    #|  /// #orm.pk(auto_increment=true)
    #|  id : Int64
    #|  /// #orm.fk(ref_table="accounts", ref_col="id", on_delete="CASCADE")
    #|  /// #orm.belongs_to(target=Account, fk="account_id", table="accounts")
    #|  account_id : Uuid
    #|  total_cents : Int32
    #|}
    #|
    #|#orm.sql("SELECT * FROM billing_invoices WHERE account_id = :acc_id AND total_cents >= :min_cents")
    #|pub async fn find_large_invoices(acc_id : Uuid, min_cents : Int32) -> Array[Invoice] {
    #|  ...
    #|}
  let gen = @ciallo_gen.generate_orm_source(src, file_name="billing.mbt")
  assert_true(gen.contains("AccountQueries::find_account_by_id"))
  assert_true(gen.contains("id : Uuid"))
  assert_true(gen.contains("AccountQueries::delete_account_by_id"))
  assert_true(gen.contains("AccountQueries::hard_delete_account_by_id"))
  assert_true(gen.contains("AccountQueries::list_account_page"))
  assert_true(gen.contains("AccountQueries::list_account_cursor"))
  assert_true(gen.contains("AccountQueries::preload_invoices"))
  assert_true(gen.contains("parent_ids : Array[Uuid]"))
  assert_true(gen.contains("from_table=\"billing_invoices\""))
  assert_true(gen.contains("InvoiceQueries::preload_account"))
  assert_true(gen.contains("fk_ids : Array[Uuid]"))
  assert_true(gen.contains("from_table=\"accounts\""))
  assert_true(
    gen.contains("pub async fn[E : @driver.SqlExecutor] find_large_invoices("),
  )
  assert_true(gen.contains("acc_id~ : Uuid, min_cents~ : Int32"))

  let snap = @ciallo_gen.extract_orm_snapshot(src, file_name="billing.mbt")
  assert_eq(snap.tables.length(), 2)
  assert_eq(snap.tables[0].indexes.length(), 1)
  assert_eq(snap.tables[1].foreign_keys.length(), 1)
}

///|
test "AST codegen preserves regex parens, Nullable[Array[T]], labelled DI args, and valid Eden query strings" {
  let schema_src =
    #|#ciallo.schema
    #|pub(all) struct FilterDto {
    #|  #ciallo.string(pattern="^(\\d+)$")
    #|  code : String
    #|  #ciallo.array(min_items=1)
    #|  tags : @schema.Nullable[Array[String]]
    #|}
  let schema_out = @ciallo_gen.generate_schema_source(
    schema_src,
    file_name="filter.mbt",
  )
  assert_true(schema_out.contains("pattern=\"^(\\\\d+)$\""))
  assert_true(
    schema_out.contains(
      "@schema.SchemaNode::nullable(@schema.SchemaNode::array(",
    ),
  )

  let wire_src =
    #|#ciallo.provider
    #|pub fn make_db() -> DbPool { ... }
    #|
    #|#ciallo.provider
    #|pub fn make_svc(db~ : DbPool, name : String) -> UserService { ... }
  let wire_out = @ciallo_gen.generate_wire_source([("wire.mbt", wire_src)])
  assert_true(wire_out.contains("make_svc(db=dep_db_pool, name)"))

  let oa =
    #|{
    #|  "openapi": "3.1.0",
    #|  "paths": {
    #|    "/items": {
    #|      "get": {
    #|        "operationId": "listItems",
    #|        "parameters": [
    #|          { "name": "q", "in": "query", "required": true, "schema": { "type": "string" } },
    #|          { "name": "tag", "in": "query", "required": false, "schema": { "type": "string" } }
    #|        ],
    #|        "responses": {
    #|          "200": { "content": { "application/json": { "schema": { "type": "string" } } } }
    #|        }
    #|      }
    #|    }
    #|  }
    #|}
  let eden_out = @ciallo_gen.generate_eden_mbt(@json.parse(oa))
  assert_true(eden_out.contains("let __qs = __qs_parts.join(\"&\")"))
  assert_false(eden_out.contains("__qs_parts.join(\"&\\\")"))
}
