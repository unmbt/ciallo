///|
test "multi-file ORM preload inherits cross-file tenant and soft_delete and snapshot merges tables" {
  let file_a =
    #|#orm.table(name="orgs", tenant="org_id", soft_delete="deleted_at")
    #|pub(all) struct Org {
    #|  /// #orm.pk(auto_increment=false)
    #|  id : String
    #|  name : String
    #|  /// #orm.has_many(target=Member, fk="org_id")
    #|}
  let file_b =
    #|#orm.table(name="org_members", tenant="org_id", soft_delete="archived_at")
    #|pub(all) struct Member {
    #|  /// #orm.pk(auto_increment=true)
    #|  id : Int64
    #|  org_id : String
    #|  /// #orm.col(default="0")
    #|  role_level : Int32
    #|  /// #orm.belongs_to(target=Org, fk="org_id")
    #|}
  let gen = @ciallo_gen.generate_orm_sources([
    ("org.mbt", file_a),
    ("member.mbt", file_b),
    ("ignored_wbtest.mbt", "#orm.bogus\npub struct Bad { x : Int }"),
  ])
  // Cross-file has_many preload must inherit Member's real table_name, tenant_col, and soft_delete_col
  assert_true(gen.contains("from_table=\"org_members\""))
  assert_true(gen.contains("soft_delete_col=\"archived_at\""))
  // Cross-file belongs_to preload must inherit Org's real table_name, tenant_col, and soft_delete_col
  assert_true(gen.contains("MemberQueries::preload_org"))
  assert_true(gen.contains("soft_delete_col=\"deleted_at\""))
  // Default column becomes optional in insert_member and omits column when None
  assert_true(gen.contains("role_level? : Int32"))
  assert_true(gen.contains("match role_level"))
  // Soft delete delegates to DeleteAst(soft_delete_col=...) when deleted_at is None
  assert_true(gen.contains("soft_delete_col=\"deleted_at\","))
  assert_true(gen.contains("self.exec.exec_delete_ast(ast, loc)"))

  let snap = @ciallo_gen.extract_orm_snapshot_from_files([
    ("org.mbt", file_a),
    ("member.mbt", file_b),
  ])
  assert_eq(snap.tables.length(), 2)
}

///|
test "strict directive spelling and unknown parameter errors across schema, orm, and wire" {
  // Unknown #ciallo field directive
  let bad_schema_dir =
    #|#ciallo.schema
    #|pub(all) struct Bad1 {
    #|  #ciallo.min_len(3)
    #|  name : String
    #|}
  let got_bad_dir = try {
    ignore(@ciallo_gen.generate_schema_source(bad_schema_dir))
    false
  } catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) =>
      message.contains("min_len")
    _ => false
  }
  assert_true(got_bad_dir)

  // Unknown #ciallo.string param
  let bad_schema_param =
    #|#ciallo.schema
    #|pub(all) struct Bad2 {
    #|  #ciallo.string(min_length=3)
    #|  name : String
    #|}
  let got_bad_param = try {
    ignore(@ciallo_gen.generate_schema_source(bad_schema_param))
    false
  } catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) =>
      message.contains("min_length")
    _ => false
  }
  assert_true(got_bad_param)

  // Unknown #orm directive & param
  let bad_orm =
    #|#orm.table(name="t", soft_delet="deleted_at")
    #|pub(all) struct T {
    #|  /// #orm.pk(auto_increment=true)
    #|  id : Int64
    #|}
  let got_bad_orm = try {
    ignore(@ciallo_gen.generate_orm_source(bad_orm))
    false
  } catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) =>
      message.contains("soft_delet")
    _ => false
  }
  assert_true(got_bad_orm)

  // Unknown #wire directive
  let bad_wire =
    #|#wire.provider
    #|pub fn make_x() -> X { ... }
  let got_bad_wire = try {
    ignore(@ciallo_gen.generate_wire_source([("w.mbt", bad_wire)]))
    false
  } catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) =>
      message.contains("#wire.provider")
    _ => false
  }
  assert_true(got_bad_wire)

  // Trailing comment with parens and non-BMP emoji in #ciallo.string/#ciallo.desc must parse cleanly
  let comment_and_emoji =
    #|#ciallo.schema
    #|pub(all) struct Note {
    #|  #ciallo.string(min_len=3, desc="🚀 rocket") // e.g. (abc)
    #|  title : String
    #|}
  let gen_note = @ciallo_gen.generate_schema_source(comment_and_emoji)
  assert_true(gen_note.contains("min_len=3"))

  // Unterminated string ending in escaped quote in #orm.col must fail
  let bad_escape_orm =
    #|#orm.table(name="t")
    #|pub(all) struct BadEsc {
    #|  /// #orm.pk(auto_increment=true)
    #|  id : Int64
    #|  /// #orm.col(default="abc\")
    #|  label : String
    #|}
  let got_unterm = try {
    ignore(@ciallo_gen.generate_orm_source(bad_escape_orm))
    false
  } catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) =>
      message.contains("unterminated string literal")
    _ => false
  }
  assert_true(got_unterm)

  // Field-level directive on unit enum variant must fail instead of being silently discarded
  let bad_unit_variant =
    #|#ciallo.schema
    #|pub(all) enum Kind {
    #|  /// #ciallo.string(min_len=1)
    #|  Empty
    #|}
  let got_bad_unit = try {
    ignore(@ciallo_gen.generate_schema_source(bad_unit_variant))
    false
  } catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) =>
      message.contains("unit enum variant")
    _ => false
  }
  assert_true(got_bad_unit)
}

///|
test "OAS 3.1 safe generic schema_id, NewtypeStruct constraints, variant constraints, JsonCol, and version_col" {
  let schema_src =
    #|#ciallo.schema
    #|#ciallo.string(min_len=3, max_len=32)
    #|pub struct Username(String)
    #|
    #|#ciallo.schema
    #|pub(all) struct Envelope[T] {
    #|  data : T
    #|}
    #|
    #|#ciallo.schema
    #|#ciallo.serde(tag="kind")
    #|pub(all) enum Msg {
    #|  /// #ciallo.string(min_len=1)
    #|  Text(body~ : String)
    #|}
  let gen_s = @ciallo_gen.generate_schema_source(schema_src)
  // NewtypeStruct preserves string constraints
  assert_true(gen_s.contains("min_len=3"))
  assert_true(gen_s.contains("max_len=32"))
  // Generic schema_id uses OAS-safe separator (no < or >)
  assert_false(gen_s.contains("Envelope<"))
  assert_true(gen_s.contains("Envelope__\\{suffix}"))
  // Enum variant payload preserves constraint
  assert_true(gen_s.contains("min_len=1"))

  // Multi-file duplicate schema_id rejected
  let dup_err = try {
    ignore(
      @ciallo_gen.generate_schema_sources([
        ("a.mbt", "#ciallo.schema\npub(all) struct Dup {\n  x : Int32\n}"),
        ("b.mbt", "#ciallo.schema\npub(all) struct Dup {\n  y : Int32\n}"),
      ]),
    )
    false
  } catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) =>
      message.contains("duplicate #ciallo.schema id 'Dup'")
    _ => false
  }
  assert_true(dup_err)

  // ORM JsonCol -> JSONB, Snowflake -> BIGINT, version_col -> expected_version?
  let orm_src =
    #|#orm.table(name="docs", version="version")
    #|pub(all) struct Doc {
    #|  /// #orm.pk(auto_increment=false)
    #|  id : @id.Snowflake
    #|  meta : @orm_schema.JsonCol[String]
    #|  version : Int64
    #|}
  let snap = @ciallo_gen.extract_orm_snapshot(orm_src)
  assert_eq(snap.tables[0].columns[0].sql_type, "BIGINT")
  assert_eq(snap.tables[0].columns[1].sql_type, "JSONB")
  let gen_o = @ciallo_gen.generate_orm_source(orm_src)
  assert_true(gen_o.contains("expected_version? : Int64"))
  assert_true(gen_o.contains("version_col=\"version\""))
}

///|
test "wire_gen distinct same-type params, raising constructors, optional params, and eden_ts stream cleanup" {
  let wire_src =
    #|#ciallo.provider
    #|pub fn make_cfg(host~ : String, user~ : String, timeout_ms~ : Int32 = 5000) -> AppCfg raise Error { ... }
    #|
    #|#ciallo.provider
    #|pub fn make_app(cfg : AppCfg) -> MyApp { ... }
  let gen_w = @ciallo_gen.generate_wire_source([
    ("di.mbt", wire_src),
    ("di_wbtest.mbt", "#ciallo.provider\npub fn bad() -> MyApp { ... }"),
  ])
  // Both host and user String inputs must be preserved (NOT collapsed by type!)
  assert_true(
    gen_w.contains("host~ : String, user~ : String, timeout_ms? : Int32"),
  )
  assert_true(gen_w.contains("make_cfg("))
  assert_true(gen_w.contains("host=host"))
  assert_true(gen_w.contains("user=user"))
  assert_true(gen_w.contains("timeout_ms?=timeout_ms"))
  // Raising provider makes wire_container raising
  assert_true(gen_w.contains("-> WiredContainer raise {"))

  // Conflicting same-name different-type external params must fail
  let bad_wire =
    #|#ciallo.provider
    #|pub fn make_a(cfg~ : DbCfg) -> A { ... }
    #|
    #|#ciallo.provider
    #|pub fn make_b(cfg~ : CacheCfg) -> B { ... }
  let conflict = try {
    ignore(@ciallo_gen.generate_wire_source([("c.mbt", bad_wire)]))
    false
  } catch {
    @ciallo_gen.GenError::InvalidSource(message~, ..) =>
      message.contains("conflict")
    _ => false
  }
  assert_true(conflict)

  // Eden TS stream cleanup & null query skipping
  let oa = @json.parse(
    "{\"openapi\":\"3.1.0\",\"info\":{\"title\":\"t\",\"version\":\"1\"},\"paths\":{\"/x\":{\"get\":{\"operationId\":\"getX\",\"responses\":{\"200\":{\"description\":\"ok\"}}}}}}",
  )
  let ts = @ciallo_gen.generate_eden_ts(oa)
  assert_true(ts.contains("await reader.cancel().catch(() => {})"))
  assert_true(ts.contains("reader.releaseLock()"))
  assert_true(ts.contains("buf += decoder.decode()"))
  assert_true(ts.contains("if (v === undefined || v === null) continue"))
}
