///|
/// Compact runtime helpers targeted by `unmbt/ciallo-gen` `schema` codegen to keep
/// generated `*.schema.gen.mbt` files concise without introducing runtime reflection.

///|
/// Constructs an `ObjectField` referencing `schema_ref_of(T)` directly.
pub fn[T : Schema] field_of(
  name : String,
  _proxy : T?,
  required~ : Bool = true,
  description? : String,
) -> ObjectField {
  ObjectField::ObjectField(
    name,
    schema_ref_of((None : T?)),
    required~,
    description?,
  )
}

///|
/// Builds a cycle-safe lazy `SchemaNode::Ref` using `T::schema_id()` (falling back to `default_id`).
pub fn[T : Schema] lazy_schema_ref(
  default_id : String,
  _proxy : T?,
) -> SchemaNode {
  let id = Schema::schema_id((None : T?)).unwrap_or(default_id)
  SchemaNode::schema_ref(id~, build=() => Schema::schema_node((None : T?)))
}

///|
/// Executes `check` guarded by a re-entrancy flag, returning `false` on recursive cycles.
pub fn with_visiting_flag(flag : Ref[Bool], check : () -> Bool) -> Bool {
  if flag.val {
    return false
  }
  flag.val = true
  defer {
    flag.val = false
  }
  check()
}

///|
/// Executes `check` guarded by a keyed re-entrancy map (for generic types), returning `false` on cycles.
pub fn with_visiting_key(
  visiting : Map[String, Bool],
  key : String,
  check : () -> Bool,
) -> Bool {
  if visiting.contains(key) {
    return false
  }
  visiting[key] = true
  defer visiting.remove(key)
  check()
}

///|
/// Inserts `ToJson::to_json(v)` into `obj[key]` when `value` is `Some(v)`.
pub fn[T : ToJson] set_opt_json(
  obj : Map[String, Json],
  key : String,
  value : T?,
) -> Unit {
  match value {
    Some(inner) => obj[key] = ToJson::to_json(inner)
    None => ()
  }
}

///|
/// Unwraps a JSON object map or raises `JsonDecodeError` naming `type_name`.
pub fn expect_json_object(
  json : Json,
  path : @json.DecodeContext,
  type_name : String,
) -> Map[String, Json] raise @json.JsonDecodeError {
  match json {
    Object(m) => m
    _ => raise path.error("expected JSON object for \{type_name}")
  }
}

///|
/// Decodes a required field `key` from `obj`, raising `JsonDecodeError` if absent.
pub fn[T : FromJson] req_json_field(
  obj : Map[String, Json],
  key : String,
  path : @json.DecodeContext,
) -> T raise @json.JsonDecodeError {
  match obj.get(key) {
    Some(raw) => FromJson::from_json(raw, path.add_key(key))
    None => raise path.add_key(key).error("missing required field '\{key}'")
  }
}

///|
/// Decodes an optional field `key` from `obj`, treating both absent and JSON `null` as `None`.
pub fn[T : FromJson] opt_json_field(
  obj : Map[String, Json],
  key : String,
  path : @json.DecodeContext,
) -> T? raise @json.JsonDecodeError {
  match obj.get(key) {
    Some(Null) | None => None
    Some(raw) => Some(FromJson::from_json(raw, path.add_key(key)))
  }
}

///|
/// Decodes an optional tri-state `Nullable[T]?` field `key` from `obj`: absent -> `None`,
/// explicit `null` -> `Some(Null)`, value -> `Some(Value(v))`.
pub fn[T : FromJson] opt_nullable_json_field(
  obj : Map[String, Json],
  key : String,
  path : @json.DecodeContext,
) -> T? raise @json.JsonDecodeError {
  match obj.get(key) {
    None => None
    Some(raw) => Some(FromJson::from_json(raw, path.add_key(key)))
  }
}
