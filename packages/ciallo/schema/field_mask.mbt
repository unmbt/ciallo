///|
/// 稀疏字段掩码（支持逗号分隔与点分嵌套路径，如 "id,name,profile.avatar"）
/// 内部使用按键排序的紧凑数组，支持 `StringView` 零分配二分查表。
#derive(Debug, Eq)
pub struct FieldMask {
  priv entries : Array[(String, FieldMask)]
}

///|
const MAX_FIELD_MASK_DEPTH : Int32 = 32

///|
pub fn FieldMask::empty() -> FieldMask {
  { entries: [], }
}

///|
pub fn FieldMask::is_empty(self : FieldMask) -> Bool {
  self.entries.is_empty()
}

///|
fn find_entry_index(
  entries : Array[(String, FieldMask)],
  field : StringView,
) -> Int32 {
  let len = entries.length()
  if len <= 8 {
    for i in 0..<len {
      if entries[i].0[:] == field {
        return i
      }
    }
    return -1
  }
  let mut lo = 0
  let mut hi = len - 1
  while lo <= hi {
    let mid = lo + (hi - lo) / 2
    let cmp = entries[mid].0[:].compare(field)
    if cmp == 0 {
      return mid
    } else if cmp < 0 {
      lo = mid + 1
    } else {
      hi = mid - 1
    }
  }
  -1
}

///|
fn FieldMask::get_or_insert_child(self : FieldMask, seg : String) -> FieldMask {
  let len = self.entries.length()
  let mut lo = 0
  let mut hi = len
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    let cmp = self.entries[mid].0[:].compare(seg[:])
    if cmp == 0 {
      return self.entries[mid].1
    } else if cmp < 0 {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  let created = FieldMask::empty()
  self.entries.insert(lo, (seg, created))
  created
}

///|
fn insert_path(
  mask : FieldMask,
  parts : Array[String],
  idx : Int32,
  depth_left : Int32,
) -> Unit {
  if idx >= parts.length() || depth_left <= 0 {
    return
  }
  let seg = parts[idx]
  if seg.is_empty() {
    return
  }
  let child = mask.get_or_insert_child(seg)
  if idx + 1 < parts.length() {
    insert_path(child, parts, idx + 1, depth_left - 1)
  }
}

///|
fn insert_group_into(
  mask : FieldMask,
  raw : StringView,
  depth_left : Int32,
) -> Unit {
  if depth_left <= 0 {
    return
  }
  let len = raw.length()
  let mut i = 0
  let mut depth = 0
  let mut seg_start = 0
  let process_token = (tok : StringView) => {
    let trimmed = tok.trim()
    if trimmed.is_empty() {
      return
    }
    // Check for parenthesized nested sub-mask: e.g. "items(id,name)" or "a.b(x,y)"
    let mut open_idx = -1
    let mut close_idx = -1
    let mut malformed = false
    let mut d = 0
    for k in 0..<trimmed.length() {
      let c = trimmed.code_unit_at(k)
      if c == '(' {
        if close_idx != -1 {
          malformed = true
          break
        }
        if d == 0 && open_idx == -1 {
          open_idx = k
        }
        d += 1
      } else if c == ')' {
        d -= 1
        if d < 0 {
          malformed = true
          break
        }
        if d == 0 && open_idx != -1 {
          close_idx = k
        }
      }
    }
    if !malformed && d == 0 && open_idx > 0 && close_idx == trimmed.length() - 1 {
      let prefix = trimmed[:open_idx].trim()
      let inner = trimmed[open_idx + 1:close_idx]
      let parts : Array[String] = []
      for seg in prefix.split(".") {
        let s = seg.trim().to_owned()
        if !s.is_empty() {
          parts.push(s)
        }
      }
      if !parts.is_empty() {
        let mut target = mask
        let mut rem_depth = depth_left
        for part in parts {
          if rem_depth <= 0 {
            return
          }
          target = target.get_or_insert_child(part)
          rem_depth -= 1
        }
        insert_group_into(target, inner, rem_depth)
      }
    } else if !malformed && open_idx == -1 && close_idx == -1 {
      let parts : Array[String] = []
      for seg in trimmed.split(".") {
        let s = seg.trim().to_owned()
        if !s.is_empty() {
          parts.push(s)
        }
      }
      if !parts.is_empty() {
        insert_path(mask, parts, 0, depth_left)
      }
    }
  }
  while i < len {
    let c = raw.code_unit_at(i)
    if c == '(' {
      depth += 1
    } else if c == ')' {
      if depth > 0 {
        depth -= 1
      }
    } else if c == ',' && depth == 0 {
      process_token(raw[seg_start:i])
      seg_start = i + 1
    }
    i += 1
  }
  if seg_start <= len {
    process_token(raw[seg_start:len])
  }
}

///|
/// 从查询参数解析稀疏字段掩码（支持逗号分隔、点分嵌套与括号分组，如 "id,name,profile.avatar" 或 "total,items(id,name)"）
pub fn FieldMask::parse(raw : StringView) -> FieldMask {
  let mask = FieldMask::empty()
  insert_group_into(mask, raw, MAX_FIELD_MASK_DEPTH)
  mask
}

///|
pub fn FieldMask::contains(self : FieldMask, field : StringView) -> Bool {
  find_entry_index(self.entries, field) >= 0
}

///|
pub fn FieldMask::sub_mask(self : FieldMask, field : StringView) -> FieldMask? {
  let idx = find_entry_index(self.entries, field)
  if idx >= 0 {
    Some(self.entries[idx].1)
  } else {
    None
  }
}

///|
fn is_pagination_envelope(
  schema_id : String?,
  fields : Array[ObjectField],
) -> Bool {
  match schema_id {
    Some(id) if id.has_prefix("ciallo.Page<") ||
      id.has_prefix("ciallo.CursorPage<") => return true
    _ => ()
  }
  // Also recognize Page[T] / CursorPage[T] when inner T has no schema_id
  let mut has_items_array = false
  let mut has_total = false
  let mut has_page = false
  let mut has_page_size = false
  let mut has_next_cursor = false
  let mut has_has_more = false
  for f in fields {
    match f.name {
      "items" =>
        match f.schema {
          Array(..) => has_items_array = true
          Ref(r) =>
            match r.resolve() {
              Array(..) => has_items_array = true
              _ => ()
            }
          _ => ()
        }
      "total" => has_total = true
      "page" => has_page = true
      "page_size" => has_page_size = true
      "next_cursor" => has_next_cursor = true
      "has_more" => has_has_more = true
      _ => return false
    }
  }
  if !has_items_array {
    return false
  }
  (fields.length() == 4 && has_total && has_page && has_page_size) ||
  (fields.length() == 3 && has_next_cursor && has_has_more)
}

///|
fn mask_targets_only_envelope_fields(
  mask : FieldMask,
  fields : Array[ObjectField],
) -> Bool {
  for entry in mask.entries {
    let k = entry.0
    let mut found = false
    for f in fields {
      if f.name == k {
        found = true
        break
      }
    }
    if !found {
      return false
    }
  }
  true
}

///|
/// 安全稀疏字段投影：严格求 `FieldMask ∩ response_schema` 交集，绝不透出未在 Schema 声明的敏感字段；
/// 对 `Page[T]` / `CursorPage[T]` 分页包装器，若未显式指定 `items` 路径且请求了元素字段，则自动保留分页元数据并将掩码下推至 `items` 元素。
pub fn project_json(
  value : Json,
  schema : SchemaNode,
  mask : FieldMask,
) -> Json {
  if mask.is_empty() {
    return normalize_json(value, schema)
  }
  match schema {
    Ref(r) => project_json(value, r.resolve(), mask)
    Nullable(inner) =>
      match value {
        Null => Json::null()
        other => project_json(other, inner, mask)
      }
    Array(items~, ..) =>
      match value {
        Array(arr) => Json::array(arr.map(el => project_json(el, items, mask)))
        other => other
      }
    Object(fields~, schema_id~, ..) =>
      match value {
        Object(map) => {
          let out : Map[String, Json] = Map([])
          if is_pagination_envelope(schema_id, fields) &&
            !mask.contains("items") &&
            !mask_targets_only_envelope_fields(mask, fields) {
            for f in fields {
              match map.get(f.name) {
                Some(v) =>
                  if f.name == "items" {
                    out[f.name] = project_json(v, f.schema, mask)
                  } else {
                    out[f.name] = normalize_json(v, f.schema)
                  }
                None => ()
              }
            }
            return Json::object(out)
          }
          // 仅遍历 response_schema 显式声明的白名单字段，彻底拦截任何未声明敏感键
          for f in fields {
            match mask.sub_mask(f.name) {
              Some(child_mask) =>
                match map.get(f.name) {
                  Some(v) =>
                    if child_mask.is_empty() {
                      out[f.name] = normalize_json(v, f.schema)
                    } else {
                      out[f.name] = project_json(v, f.schema, child_mask)
                    }
                  None => ()
                }
              None => ()
            }
          }
          Json::object(out)
        }
        other => other
      }
    Record(value=val_schema, ..) =>
      match value {
        Object(map) => {
          let out : Map[String, Json] = Map([])
          map.each((k, v) => {
            match mask.sub_mask(k) {
              Some(child_mask) =>
                if child_mask.is_empty() {
                  out[k] = normalize_json(v, val_schema)
                } else {
                  out[k] = project_json(v, val_schema, child_mask)
                }
              None => ()
            }
          })
          Json::object(out)
        }
        other => other
      }
    Union(variants~, discriminator~, ..) =>
      match
        select_union_variant_for_normalization(value, variants, discriminator) {
        Some(selected) => project_json(value, selected, mask)
        None => normalize_json(value, schema)
      }
    OneOf(variants~, ..) =>
      match select_union_variant_for_normalization(value, variants, None) {
        Some(selected) => project_json(value, selected, mask)
        None => normalize_json(value, schema)
      }
    AllOf(schemas~, ..) =>
      match value {
        Object(map) => {
          let out : Map[String, Json] = Map([])
          project_all_of_members(map, schemas, mask, out, 0)
          Json::object(out)
        }
        other => other
      }
    _ => normalize_json(value, schema)
  }
}

///|
fn project_all_of_members(
  map : Map[String, Json],
  schemas : Array[SchemaNode],
  mask : FieldMask,
  out : Map[String, Json],
  depth : Int32,
) -> Unit {
  if depth > 32 {
    return
  }
  for sub_schema in schemas {
    match sub_schema {
      Ref(r) => project_all_of_members(map, [r.resolve()], mask, out, depth + 1)
      AllOf(schemas=nested, ..) =>
        project_all_of_members(map, nested, mask, out, depth + 1)
      SchemaNode::Object(fields~, ..) =>
        for f in fields {
          if mask.contains(f.name) {
            match map.get(f.name) {
              Some(v) =>
                match mask.sub_mask(f.name) {
                  Some(sub) => out[f.name] = project_json(v, f.schema, sub)
                  None => out[f.name] = normalize_json(v, f.schema)
                }
              None => ()
            }
          }
        }
      _ => ()
    }
  }
}

///|
/// 分页包装器感知的稀疏字段投影（`project_json` 的方法形式别名）
pub fn FieldMask::project_envelope_aware(
  self : FieldMask,
  value : Json,
  schema : SchemaNode,
) -> Json {
  project_json(value, schema, self)
}
