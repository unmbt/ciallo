///|
fn deep_merge_json(base : Json, over : Json) -> Json {
  match (base, over) {
    (Object(b_map), Object(o_map)) => {
      let out : Map[String, Json] = Map([])
      b_map.each((k, v) => out[k] = v)
      o_map.each((k, v) => {
        match out.get(k) {
          Some(existing) => out[k] = deep_merge_json(existing, v)
          None => out[k] = v
        }
      })
      Json::object(out)
    }
    (_, v) => v
  }
}

///|
priv enum EnvMask {
  Leaf(Bool)
  Obj(Map[String, EnvMask])
}

///|
fn env_mask_for_json(val : Json, is_env : Bool) -> EnvMask {
  match val {
    Object(map) => {
      let out : Map[String, EnvMask] = Map([])
      map.each((k, v) => out[k] = env_mask_for_json(v, is_env))
      EnvMask::Obj(out)
    }
    _ => EnvMask::Leaf(is_env)
  }
}

///|
fn merge_env_mask(base : EnvMask, over : EnvMask) -> EnvMask {
  match (base, over) {
    (Obj(b_map), Obj(o_map)) => {
      let out : Map[String, EnvMask] = Map([])
      b_map.each((k, v) => out[k] = v)
      o_map.each((k, v) => {
        match out.get(k) {
          Some(existing) => out[k] = merge_env_mask(existing, v)
          None => out[k] = v
        }
      })
      EnvMask::Obj(out)
    }
    (_, v) => v
  }
}

///|
fn env_mask_flag(mask : EnvMask) -> Bool {
  match mask {
    Leaf(b) => b
    Obj(_) => false
  }
}

///|
fn env_mask_child(mask : EnvMask, key : String) -> EnvMask {
  match mask {
    Obj(map) => map.get(key).unwrap_or(EnvMask::Leaf(false))
    Leaf(b) => EnvMask::Leaf(b)
  }
}

///|
fn resolve_schema(node : @schema.SchemaNode) -> @schema.SchemaNode {
  match node {
    @schema.SchemaNode::Ref(r) => r.resolve()
    other => other
  }
}

///|
fn split_csv_strings(s : String) -> Array[Json] {
  let out : Array[Json] = []
  for part in s.split(",") {
    let trimmed = part.trim().to_owned()
    if !trimmed.is_empty() {
      out.push(Json::string(trimmed))
    }
  }
  out
}

///|
fn coerce_env_json(
  val : Json,
  node : @schema.SchemaNode,
  mask : EnvMask,
) -> Json {
  let resolved = resolve_schema(node)
  let from_env = env_mask_flag(mask)
  match (val, resolved) {
    (String(s), @schema.SchemaNode::Boolean(..)) => {
      let lower = s.trim().to_lower()
      if lower == "true" || lower == "1" {
        Json::boolean(true)
      } else if lower == "false" || lower == "0" {
        Json::boolean(false)
      } else {
        val
      }
    }
    (String(s), @schema.SchemaNode::Integer(..)) => {
      let parsed = @string.parse_int64(s.trim()) catch { _ => return val }
      Json::number(parsed.to_double())
    }
    (String(s), @schema.SchemaNode::Number(..)) => {
      let parsed = @string.parse_double(s.trim()) catch { _ => return val }
      Json::number(parsed)
    }
    (String(s), @schema.SchemaNode::Array(items=item_schema, ..)) if from_env =>
      match resolve_schema(item_schema) {
        @schema.SchemaNode::String(..) => Json::array(split_csv_strings(s))
        _ => val
      }
    (Number(n, ..), @schema.SchemaNode::Int64String(..)) =>
      Json::string(n.to_int64().to_string())
    (Object(map), @schema.SchemaNode::Object(fields~, ..)) => {
      let out : Map[String, Json] = Map([])
      map.each((k, v) => out[k] = v)
      for field in fields {
        match out.get(field.name) {
          Some(v) => {
            let child_mask = env_mask_child(mask, field.name)
            let is_blank_env = env_mask_flag(child_mask) &&
              v is String(s) &&
              s.trim().is_empty()
            if is_blank_env && !field.required {
              out.remove(field.name)
            } else if is_blank_env &&
              resolve_schema(field.schema) is @schema.SchemaNode::Nullable(_) {
              out[field.name] = Json::null()
            } else {
              out[field.name] = coerce_env_json(v, field.schema, child_mask)
            }
          }
          None => ()
        }
      }
      Json::object(out)
    }
    (Array(items), @schema.SchemaNode::Array(items=item_schema, ..)) =>
      Json::array(
        items.map(it => {
          coerce_env_json(it, item_schema, EnvMask::Leaf(from_env))
        }),
      )
    (Null, @schema.SchemaNode::Nullable(_)) => Json::null()
    (v, @schema.SchemaNode::Nullable(inner)) =>
      if from_env && v is String(s) && s.trim().is_empty() {
        Json::null()
      } else {
        coerce_env_json(v, inner, mask)
      }
    _ => val
  }
}

///|
/// Layered configuration loader: Defaults -> TOML -> JSON -> Dotenv -> Env -> Workers Binding.
pub struct ConfigLoader {
  layers : Array[Json]
  priv layer_is_env : Array[Bool]
  priv mut first_env_layer_idx : Int32?
}

///|
pub fn ConfigLoader::ConfigLoader() -> ConfigLoader {
  { layers: [], layer_is_env: [], first_env_layer_idx: None, }
}

///|
pub fn ConfigLoader::with_defaults(
  self : ConfigLoader,
  defaults : Json,
) -> ConfigLoader {
  self.layers.push(defaults)
  self.layer_is_env.push(false)
  self
}

///|
pub fn ConfigLoader::with_json(
  self : ConfigLoader,
  json_text : StringView,
) -> ConfigLoader raise ConfigError {
  let parsed = @json.parse(json_text) catch {
    err => raise ConfigError::ParseError(source="json", message=err.to_string())
  }
  self.layers.push(parsed)
  self.layer_is_env.push(false)
  self
}

///|
pub fn ConfigLoader::with_toml(
  self : ConfigLoader,
  toml_text : StringView,
) -> ConfigLoader raise ConfigError {
  let parsed = parse_toml(toml_text)
  self.layers.push(parsed)
  self.layer_is_env.push(false)
  self
}

///|
fn env_vars_to_json(vars : Map[String, String], prefix : String) -> Json {
  let root : Map[String, Json] = Map([])
  vars.each((k, v) => {
    if !prefix.is_empty() && !k.has_prefix(prefix) {
      return
    }
    let stripped = if prefix.is_empty() {
      k
    } else {
      k[prefix.length():].to_owned()
    }
    if stripped.is_empty() {
      return
    }
    let segs : Array[String] = []
    for part in stripped.split("__") {
      let s = part.to_lower().to_owned()
      if !s.is_empty() {
        segs.push(s)
      }
    }
    insert_nested_path(root, segs, Json::string(v))
  })
  Json::object(root)
}

///|
/// Parses a `.env` payload and adds it as a configuration layer.
/// Keys matching `prefix` (e.g. `"APP_"`) are stripped, lowercased, and split on `"__"`
/// into nested objects. Process environment variables (`with_env_vars` / `with_env_lookup`)
/// and runtime bindings (`with_binding_json`) always take higher precedence than `.env`
/// entries, regardless of call order.
pub fn ConfigLoader::with_dotenv(
  self : ConfigLoader,
  dotenv_text : StringView,
  prefix~ : String = "",
) -> ConfigLoader raise ConfigError {
  let parsed = parse_dotenv(dotenv_text)
  let layer = env_vars_to_json(parsed, prefix)
  match self.first_env_layer_idx {
    Some(idx) => {
      self.layers.insert(idx, layer)
      self.layer_is_env.insert(idx, true)
      self.first_env_layer_idx = Some(idx + 1)
    }
    None => {
      self.layers.push(layer)
      self.layer_is_env.push(true)
    }
  }
  self
}

///|
/// Adds environment variables as a layer.
/// Keys matching `prefix` (e.g. `"APP_"`) are stripped, lowercased, and split on `"__"`
/// into nested objects (e.g. `APP_DB__PORT=5432` -> `{ "db": { "port": "5432" } }`).
pub fn ConfigLoader::with_env_vars(
  self : ConfigLoader,
  vars : Map[String, String],
  prefix~ : String = "",
) -> ConfigLoader {
  if self.first_env_layer_idx is None {
    self.first_env_layer_idx = Some(self.layers.length())
  }
  self.layers.push(env_vars_to_json(vars, prefix))
  self.layer_is_env.push(true)
  self
}

///|
/// Reads selected keys via any lookup function (e.g. `k => env.get_var(k)`).
pub fn ConfigLoader::with_env_lookup(
  self : ConfigLoader,
  keys : Array[String],
  lookup : (StringView) -> String?,
  prefix~ : String = "",
) -> ConfigLoader {
  let map : Map[String, String] = Map([])
  for k in keys {
    match lookup(k) {
      Some(v) => map[k] = v
      None => ()
    }
  }
  self.with_env_vars(map, prefix~)
}

///|
/// Adds Cloudflare Workers / runtime binding JSON as the highest-precedence layer.
pub fn ConfigLoader::with_binding_json(
  self : ConfigLoader,
  binding : Json,
) -> ConfigLoader {
  if self.first_env_layer_idx is None {
    self.first_env_layer_idx = Some(self.layers.length())
  }
  self.layers.push(binding)
  self.layer_is_env.push(false)
  self
}

///|
pub fn ConfigLoader::merged_raw(self : ConfigLoader) -> Json {
  let mut acc : Json = Json::object(Map([]))
  for layer in self.layers {
    acc = deep_merge_json(acc, layer)
  }
  acc
}

///|
fn ConfigLoader::merged_with_env_mask(self : ConfigLoader) -> (Json, EnvMask) {
  let mut acc : Json = Json::object(Map([]))
  let mut mask : EnvMask = EnvMask::Obj(Map([]))
  for i in 0..<self.layers.length() {
    let layer = self.layers[i]
    let is_env = if i < self.layer_is_env.length() {
      self.layer_is_env[i]
    } else {
      false
    }
    acc = deep_merge_json(acc, layer)
    mask = merge_env_mask(mask, env_mask_for_json(layer, is_env))
  }
  (acc, mask)
}

///|
/// Coerces environment strings according to `schema` and Fail-Fast validates.
///
/// Coercion rules:
/// - `Boolean`, `Integer`, and `Number` strings are trimmed before parsing.
/// - For `Array(String)` fields originating from `.env` or process env layers,
///   a string is split on `,`, trimmed per item, and empty items are dropped.
/// - Blank strings (`""` / whitespace-only) originating from `.env` or process env
///   layers are omitted for optional fields (`required=false`), mapped to `null`
///   for required `Nullable` fields, and preserved for required non-nullable fields
///   (so `min_len` and numeric checks continue to fail fast).
pub fn ConfigLoader::load_json(
  self : ConfigLoader,
  schema : @schema.SchemaNode,
) -> Json raise ConfigError {
  let (raw, mask) = self.merged_with_env_mask()
  let coerced = coerce_env_json(raw, schema, mask)
  let issues = @schema.validate_json(coerced, schema)
  if !issues.is_empty() {
    raise ConfigError::ValidationFailed(issues~)
  }
  coerced
}

///|
/// Fail-Fast loads, validates against `T::schema_node`, and decodes typed config `T`.
pub fn[T : FromJson + @schema.Schema] ConfigLoader::load_as(
  self : ConfigLoader,
) -> T raise ConfigError {
  let schema = @schema.schema_of((None : T?))
  let valid = self.load_json(schema)
  @json.from_json(valid) catch {
    err => raise ConfigError::DecodeFailed(err.to_string())
  }
}

///|
fn is_sensitive_config_key(key : String, extra : Array[String]) -> Bool {
  let lower = key.to_lower()
  if lower.contains("secret") ||
    lower.contains("password") ||
    lower.contains("token") ||
    lower.contains("api_key") ||
    lower.contains("apikey") ||
    lower.contains("private_key") ||
    lower.contains("credential") {
    return true
  }
  for k in extra {
    if lower == k.to_lower() {
      return true
    }
  }
  false
}

///|
/// Produces a redacted JSON config snapshot safe for `/_debug/config` diagnostics.
pub fn redact_config_json(
  json : Json,
  extra_sensitive_keys~ : Array[String] = [],
) -> Json {
  match json {
    Object(map) => {
      let out : Map[String, Json] = Map([])
      map.each((k, v) => {
        if is_sensitive_config_key(k, extra_sensitive_keys) {
          out[k] = Json::string("[REDACTED]")
        } else {
          out[k] = redact_config_json(v, extra_sensitive_keys~)
        }
      })
      Json::object(out)
    }
    Array(items) =>
      Json::array(
        items.map(it => redact_config_json(it, extra_sensitive_keys~)),
      )
    other => other
  }
}
