///|
test "codegen helpers: field_of, lazy_schema_ref, and visiting guards" {
  let f = @schema.field_of(
    "title",
    (None : String?),
    required=false,
    description="item title",
  )
  assert_eq(f.name, "title")
  assert_false(f.required)
  assert_eq(f.description, Some("item title"))
  assert_eq(f.schema, @schema.schema_ref_of((None : String?)))

  let r = @schema.lazy_schema_ref("Fallback", (None : Int32?))
  match r {
    @schema.SchemaNode::Ref(sr) => assert_eq(sr.id, "Int32")
    _ => fail("expected Ref")
  }

  let flag : Ref[Bool] = { val: false, }
  let mut saw_flag = false
  let mut inner_res = true
  let outer = @schema.with_visiting_flag(flag, () => {
    saw_flag = flag.val
    inner_res = @schema.with_visiting_flag(flag, () => true)
    true
  })
  assert_true(saw_flag)
  assert_false(inner_res)
  assert_true(outer)
  assert_false(flag.val)

  let visiting : Map[String, Bool] = Map([])
  let mut saw_key = false
  let mut k_inner_res = true
  let mut k_other_res = false
  let k_outer = @schema.with_visiting_key(visiting, "Node__Int32", () => {
    saw_key = visiting.contains("Node__Int32")
    k_inner_res = @schema.with_visiting_key(visiting, "Node__Int32", () => true)
    k_other_res = @schema.with_visiting_key(visiting, "Node__String", () => true)
    true
  })
  assert_true(saw_key)
  assert_false(k_inner_res)
  assert_true(k_other_res)
  assert_true(k_outer)
  assert_false(visiting.contains("Node__Int32"))
}

///|
#derive(Eq, Debug)
struct HelperTestDto {
  id : Int32
  label : String?
  note : @schema.Nullable[String]?
}

///|
impl ToJson for HelperTestDto with fn to_json(self) -> Json {
  let m : Map[String, Json] = Map([("id", ToJson::to_json(self.id))])
  @schema.set_opt_json(m, "label", self.label)
  @schema.set_opt_json(m, "note", self.note)
  Json::object(m)
}

///|
impl FromJson for HelperTestDto with fn from_json(json, path) -> HelperTestDto raise {
  let m = @schema.expect_json_object(json, path, "HelperTestDto")
  {
    id: @schema.req_json_field(m, "id", path),
    label: @schema.opt_json_field(m, "label", path),
    note: @schema.opt_nullable_json_field(m, "note", path),
  }
}

///|
test "codegen helpers: json encode/decode round-trip and errors" {
  let dto1 : HelperTestDto = { id: 7, label: None, note: None, }
  let j1 = ToJson::to_json(dto1)
  assert_eq(j1.stringify(), "{\"id\":7}")
  let parsed1 : HelperTestDto = @json.from_json(j1)
  assert_eq(parsed1, dto1)

  let dto2 : HelperTestDto = {
    id: 8,
    label: Some("ok"),
    note: Some(@schema.Nullable::Null),
  }
  let j2 = ToJson::to_json(dto2)
  let parsed2 : HelperTestDto = @json.from_json(j2)
  assert_eq(parsed2, dto2)

  // Explicit null on non-nullable optional becomes None
  let j3 = @json.parse("{\"id\":9,\"label\":null,\"note\":\"hi\"}")
  let parsed3 : HelperTestDto = @json.from_json(j3)
  assert_eq(parsed3, {
    id: 9,
    label: None,
    note: Some(@schema.Nullable::Value("hi")),
  })

  // Non-object error
  let non_obj_err : String = try {
    let _ : HelperTestDto = @json.from_json(@json.parse("123"))
    ""
  } catch {
    e => e.to_string()
  }
  assert_true(non_obj_err.contains("expected JSON object for HelperTestDto"))

  // Missing required field error
  let missing_err : String = try {
    let _ : HelperTestDto = @json.from_json(@json.parse("{}"))
    ""
  } catch {
    e => e.to_string()
  }
  assert_true(missing_err.contains("missing required field 'id'"))
}

///|
#derive(Eq, Debug)
struct HelperPage[T] {
  items : Array[T]
  total_count : Int64
}

///|
impl[T : FromJson] FromJson for HelperPage[T] with fn from_json(json, path) -> HelperPage[
  T,
] raise {
  let __m = @schema.expect_json_object(json, path, "HelperPage")
  HelperPage::{
    items: @schema.req_json_field(__m, "items", path),
    total_count: @schema.req_json_field(__m, "totalCount", path),
  }
}

///|
#derive(Eq, Debug)
enum HelperEvent {
  Created(id~ : Int32, note~ : @schema.Nullable[String]?)
  Ping
}

///|
impl FromJson for HelperEvent with fn from_json(json, path) -> HelperEvent raise {
  let m = @schema.expect_json_object(json, path, "HelperEvent")
  match m.get("type") {
    Some(String("created")) =>
      HelperEvent::Created(
        id=@schema.req_json_field(m, "id", path),
        note=@schema.opt_nullable_json_field(m, "note", path),
      )
    Some(String("ping")) => HelperEvent::Ping
    _ => raise path.add_key("type").error("unknown discriminator")
  }
}

///|
test "codegen helpers: generic struct and tagged enum inference" {
  let page : HelperPage[Int32] = @json.from_json(
    @json.parse("{\"items\":[1,2],\"totalCount\":\"2\"}"),
  )
  assert_eq(page, { items: [1, 2], total_count: 2L, })
  let ev : HelperEvent = @json.from_json(
    @json.parse("{\"type\":\"created\",\"id\":5,\"note\":null}"),
  )
  assert_eq(ev, HelperEvent::Created(id=5, note=Some(@schema.Nullable::Null)))
}
