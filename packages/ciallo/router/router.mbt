///|
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror RouteConflict {
  DuplicateRoute(meth~ : @http.Method, path~ : String)
  AmbiguousParam(path~ : String, existing~ : String, incoming~ : String)
  InvalidPattern(pattern~ : String, reason~ : String)
}

///|
#derive(Debug, Eq)
pub(all) struct RouteParams {
  values : Array[(String, String)]
}

///|
pub fn RouteParams::RouteParams(
  values~ : Array[(String, String)] = [],
) -> RouteParams {
  { values: values.copy(), }
}

///|
pub fn RouteParams::get(self : RouteParams, name : StringView) -> String? {
  for pair in self.values {
    if pair.0[:] == name {
      return Some(pair.1)
    }
  }
  None
}

///|
pub fn RouteParams::entries(self : RouteParams) -> Array[(String, String)] {
  self.values.copy()
}

///|
#derive(Debug, Eq)
pub(all) struct RouteMatch[T] {
  value : T
  params : RouteParams
  pattern : String
}

///|
/// Compressed character-level Radix node for static segment lookup (splits shared prefixes like "users" / "user-groups")
/// Children are kept sorted ascending by `first_cu` for O(log K) dispatch when fanout > 4.
priv struct StaticRadixNode[V] {
  mut value : V?
  children : Array[StaticRadixEdge[V]]
}

///|
priv struct StaticRadixEdge[V] {
  first_cu : UInt16
  mut prefix : String
  node : StaticRadixNode[V]
}

///|
fn[V] StaticRadixNode::new() -> StaticRadixNode[V] {
  { value: None, children: [], }
}

///|
fn[V] insert_edge_sorted(
  children : Array[StaticRadixEdge[V]],
  edge : StaticRadixEdge[V],
) -> Unit {
  let target = edge.first_cu
  let mut idx = children.length()
  for i in 0..<children.length() {
    if children[i].first_cu > target {
      idx = i
      break
    }
  }
  children.insert(idx, edge)
}

///|
fn[V] find_edge_by_first_cu(
  children : Array[StaticRadixEdge[V]],
  cu : UInt16,
) -> StaticRadixEdge[V]? {
  let len = children.length()
  if len <= 4 {
    for i in 0..<len {
      let edge = children[i]
      if edge.first_cu == cu {
        return Some(edge)
      }
      if edge.first_cu > cu {
        return None
      }
    }
    None
  } else {
    let mut lo = 0
    let mut hi = len - 1
    while lo <= hi {
      let mid = lo + (hi - lo) / 2
      let edge = children[mid]
      if edge.first_cu == cu {
        return Some(edge)
      } else if edge.first_cu < cu {
        lo = mid + 1
      } else {
        hi = mid - 1
      }
    }
    None
  }
}

///|
fn common_prefix_len(a : String, b : String) -> Int32 {
  let min_len = if a.length() < b.length() { a.length() } else { b.length() }
  let mut i = 0
  while i < min_len && a.code_unit_at(i) == b.code_unit_at(i) {
    i = i + 1
  }
  i
}

///|
fn[V] StaticRadixNode::get_or_insert(
  self : StaticRadixNode[V],
  key : String,
  make_default : () -> V,
) -> V {
  let mut cur = self
  let mut rem = key
  for ;; {
    if rem.is_empty() {
      match cur.value {
        Some(v) => return v
        None => {
          let v = make_default()
          cur.value = Some(v)
          return v
        }
      }
    }
    let first = rem.code_unit_at(0)
    match find_edge_by_first_cu(cur.children, first) {
      None => {
        let leaf : StaticRadixNode[V] = StaticRadixNode::new()
        let v = make_default()
        leaf.value = Some(v)
        insert_edge_sorted(cur.children, {
          first_cu: first,
          prefix: rem,
          node: leaf,
        })
        return v
      }
      Some(edge) => {
        let lcp = common_prefix_len(edge.prefix, rem)
        if lcp == edge.prefix.length() {
          rem = rem[lcp:].to_owned()
          cur = edge.node
        } else {
          // Split edge.prefix at lcp; edge.first_cu stays unchanged
          let shared = edge.prefix[:lcp].to_owned()
          let old_suffix = edge.prefix[lcp:].to_owned()
          let new_suffix = rem[lcp:].to_owned()
          let moved_old : StaticRadixNode[V] = {
            value: edge.node.value,
            children: edge.node.children.copy(),
          }
          edge.prefix = shared
          edge.node.value = None
          edge.node.children.clear()
          insert_edge_sorted(edge.node.children, {
            first_cu: old_suffix.code_unit_at(0),
            prefix: old_suffix,
            node: moved_old,
          })
          if new_suffix.is_empty() {
            let v = make_default()
            edge.node.value = Some(v)
            return v
          } else {
            let new_leaf : StaticRadixNode[V] = StaticRadixNode::new()
            let v = make_default()
            new_leaf.value = Some(v)
            insert_edge_sorted(edge.node.children, {
              first_cu: new_suffix.code_unit_at(0),
              prefix: new_suffix,
              node: new_leaf,
            })
            return v
          }
        }
      }
    }
  }
}

///|
fn[V] StaticRadixNode::find_slice(
  self : StaticRadixNode[V],
  path : StringView,
  seg_start : Int32,
  seg_end : Int32,
) -> V? {
  let mut cur = self
  let mut pos = seg_start
  while pos < seg_end {
    let cu = path.code_unit_at(pos)
    match find_edge_by_first_cu(cur.children, cu) {
      None => return None
      Some(edge) => {
        let plen = edge.prefix.length()
        if pos + plen > seg_end {
          return None
        }
        let mut i = 1
        while i < plen {
          if path.code_unit_at(pos + i) != edge.prefix.code_unit_at(i) {
            return None
          }
          i = i + 1
        }
        pos = pos + plen
        cur = edge.node
      }
    }
  }
  cur.value
}

///|
const STD_METHOD_COUNT : Int32 = 9

///|
let std_methods : FixedArray[@http.Method] = [
  @http.Method::Get,
  @http.Method::Post,
  @http.Method::Put,
  @http.Method::Delete,
  @http.Method::Patch,
  @http.Method::Head,
  @http.Method::Options,
  @http.Method::Connect,
  @http.Method::Trace,
]

///|
fn std_method_slot(meth : @http.Method) -> Int32 {
  match meth {
    @http.Method::Get => 0
    @http.Method::Post => 1
    @http.Method::Put => 2
    @http.Method::Delete => 3
    @http.Method::Patch => 4
    @http.Method::Head => 5
    @http.Method::Options => 6
    @http.Method::Connect => 7
    @http.Method::Trace => 8
    @http.Method::Custom(_) => -1
  }
}

///|
priv struct RouteEntry[T] {
  value : T
  pattern : String
}

///|
priv struct RouteNode[T] {
  mut std_handlers : FixedArray[RouteEntry[T]?]?
  mut method_mask : UInt32
  mut custom_handlers : Array[(String, RouteEntry[T])]?
  static_children : StaticRadixNode[RouteNode[T]]
  mut param_child : (String, RouteNode[T])?
  mut wildcard_child : (String, RouteNode[T])?
}

///|
fn[T] RouteNode::new() -> RouteNode[T] {
  {
    std_handlers: None,
    method_mask: 0U,
    custom_handlers: None,
    static_children: StaticRadixNode::new(),
    param_child: None,
    wildcard_child: None,
  }
}

///|
/// Radix/Trie 路由表（不透明类型，分段匹配完成后再对单段参数做 RFC 3986 解码以防 %2F 穿越）
pub struct Router[T] {
  priv root : RouteNode[T]
  priv registered : Array[(@http.Method, String)]
}

///|
pub fn[T] Router::Router() -> Router[T] {
  { root: RouteNode::new(), registered: [], }
}

///|
fn normalize_path(path : StringView) -> String {
  let s = path.to_owned()
  if s.length() <= 1 {
    return s
  }
  let mut end = s.length()
  while end > 1 && s.code_unit_at(end - 1) == '/' {
    end = end - 1
  }
  s[:end].to_owned()
}

///|
fn split_segments(norm : String) -> Array[String] {
  if norm == "/" || norm.is_empty() {
    return []
  }
  let trimmed = if norm.has_prefix("/") { norm[1:].to_owned() } else { norm }
  let segs : Array[String] = []
  for part in trimmed.split("/") {
    segs.push(part.to_owned())
  }
  segs
}

///|
pub fn[T] Router::add(
  self : Router[T],
  meth : @http.Method,
  pattern : StringView,
  value : T,
) -> Unit raise RouteConflict {
  let raw = pattern.to_owned()
  if raw.is_empty() || !raw.has_prefix("/") {
    raise RouteConflict::InvalidPattern(
      pattern=raw,
      reason="route pattern must start with '/'",
    )
  }
  let norm = normalize_path(raw)
  let segs = split_segments(norm)
  let mut cur = self.root
  for i in 0..<segs.length() {
    let seg = segs[i]
    if seg.is_empty() {
      raise RouteConflict::InvalidPattern(
        pattern=raw,
        reason="empty path segment '//' is not allowed",
      )
    }
    if seg.has_prefix(":") {
      let pname = seg[1:].to_owned()
      if pname.is_empty() {
        raise RouteConflict::InvalidPattern(
          pattern=raw,
          reason="parameter name after ':' cannot be empty",
        )
      }
      match cur.param_child {
        Some((existing, child)) =>
          if existing != pname {
            raise RouteConflict::AmbiguousParam(
              path=norm,
              existing~,
              incoming=pname,
            )
          } else {
            cur = child
          }
        None => {
          let child : RouteNode[T] = RouteNode::new()
          cur.param_child = Some((pname, child))
          cur = child
        }
      }
    } else if seg.has_prefix("*") {
      if i != segs.length() - 1 {
        raise RouteConflict::InvalidPattern(
          pattern=raw,
          reason="wildcard segment must be the final segment",
        )
      }
      let wname = seg[1:].to_owned()
      let effective_name = if wname.is_empty() { "*" } else { wname }
      match cur.wildcard_child {
        Some((existing, child)) =>
          if existing != effective_name {
            raise RouteConflict::AmbiguousParam(
              path=norm,
              existing~,
              incoming=effective_name,
            )
          } else {
            cur = child
          }
        None => {
          let child : RouteNode[T] = RouteNode::new()
          cur.wildcard_child = Some((effective_name, child))
          cur = child
        }
      }
    } else {
      cur = cur.static_children.get_or_insert(seg, () => RouteNode::new())
    }
  }
  let entry : RouteEntry[T] = { value, pattern: norm, }
  let slot = std_method_slot(meth)
  if slot >= 0 {
    let bit = 1U << slot
    if (cur.method_mask & bit) != 0U {
      raise RouteConflict::DuplicateRoute(meth~, path=norm)
    }
    let arr = match cur.std_handlers {
      Some(existing) => existing
      None => {
        let fresh : FixedArray[RouteEntry[T]?] = FixedArray::make(
          STD_METHOD_COUNT,
          None,
        )
        cur.std_handlers = Some(fresh)
        fresh
      }
    }
    arr[slot] = Some(entry)
    cur.method_mask = cur.method_mask | bit
  } else {
    let custom_name = match meth {
      @http.Method::Custom(s) => s
      _ => meth.as_str()
    }
    match cur.custom_handlers {
      Some(list) => {
        for pair in list {
          if pair.0 == custom_name {
            raise RouteConflict::DuplicateRoute(meth~, path=norm)
          }
        }
        list.push((custom_name, entry))
      }
      None => cur.custom_handlers = Some([(custom_name, entry)])
    }
  }
  self.registered.push((meth, norm))
}

///|
fn[T] lookup_handler(
  node : RouteNode[T],
  meth : @http.Method,
) -> RouteEntry[T]? {
  let slot = std_method_slot(meth)
  if slot >= 0 {
    let bit = 1U << slot
    if (node.method_mask & bit) != 0U {
      match node.std_handlers {
        Some(arr) => return arr[slot]
        None => ()
      }
    }
    if slot == 5 && (node.method_mask & 1U) != 0U {
      // HEAD falls back to GET (slot 0) via single fixed-array index
      match node.std_handlers {
        Some(arr) => return arr[0]
        None => ()
      }
    }
    None
  } else {
    match (meth, node.custom_handlers) {
      (@http.Method::Custom(name), Some(list)) => {
        for pair in list {
          if pair.0 == name {
            return Some(pair.1)
          }
        }
        None
      }
      _ => None
    }
  }
}

///|
/// Zero-copy path normalization end index: returns -1 if path does not start with '/',
/// otherwise returns the exclusive end index after stripping trailing slashes (keeping root "/").
fn effective_path_end(path : StringView) -> Int32 {
  let len = path.length()
  if len == 0 || path.code_unit_at(0) != '/' {
    return -1
  }
  let mut end = len
  while end > 1 && path.code_unit_at(end - 1) == '/' {
    end = end - 1
  }
  end
}

///|
fn decode_wildcard_path(raw : StringView) -> String raise @url.UrlError {
  if raw.is_empty() {
    return ""
  }
  let sb = StringBuilder(capacity=raw.length())
  let len = raw.length()
  let mut pos = 0
  while pos <= len {
    let mut slash = pos
    while slash < len && raw.code_unit_at(slash) != '/' {
      slash = slash + 1
    }
    let decoded_seg = @url.percent_decode(raw[pos:slash])
    if decoded_seg.contains("/") {
      raise @url.UrlError::InvalidPercentEncoding(
        "encoded slash '%2F' is forbidden in wildcard path segment",
      )
    }
    if pos > 0 {
      sb.write_char('/')
    }
    sb.write_string(decoded_seg)
    if slash >= len {
      break
    }
    pos = slash + 1
  }
  sb.to_string()
}

///|
fn[T] match_node_cursor(
  node : RouteNode[T],
  meth : @http.Method,
  path : StringView,
  pos : Int32,
  end : Int32,
  raw_params : Ref[Array[(String, Int32, Int32, Bool)]?],
) -> RouteEntry[T]? {
  if pos > end {
    match lookup_handler(node, meth) {
      Some(entry) => return Some(entry)
      None => ()
    }
    match node.wildcard_child {
      Some((wname, child)) =>
        match lookup_handler(child, meth) {
          Some(entry) => {
            let arr = match raw_params.val {
              Some(a) => a
              None => {
                let a : Array[(String, Int32, Int32, Bool)] = []
                raw_params.val = Some(a)
                a
              }
            }
            arr.push((wname, end, end, true))
            return Some(entry)
          }
          None => ()
        }
      None => ()
    }
    return None
  }
  let mut slash = pos
  while slash < end && path.code_unit_at(slash) != '/' {
    slash = slash + 1
  }
  let next_pos = if slash < end { slash + 1 } else { end + 1 }
  // 1. Static (highest priority)
  match node.static_children.find_slice(path, pos, slash) {
    Some(child) =>
      match match_node_cursor(child, meth, path, next_pos, end, raw_params) {
        Some(res) => return Some(res)
        None => ()
      }
    None => ()
  }
  // 2. Param (middle priority; single non-empty segment)
  if slash > pos {
    match node.param_child {
      Some((pname, child)) => {
        let arr = match raw_params.val {
          Some(a) => a
          None => {
            let a : Array[(String, Int32, Int32, Bool)] = []
            raw_params.val = Some(a)
            a
          }
        }
        arr.push((pname, pos, slash, false))
        match match_node_cursor(child, meth, path, next_pos, end, raw_params) {
          Some(found) => return Some(found)
          None => ignore(arr.pop())
        }
      }
      None => ()
    }
  }
  // 3. Wildcard (lowest priority; captures remaining slice path[pos:end] without split/join)
  match node.wildcard_child {
    Some((wname, child)) =>
      match lookup_handler(child, meth) {
        Some(entry) => {
          let arr = match raw_params.val {
            Some(a) => a
            None => {
              let a : Array[(String, Int32, Int32, Bool)] = []
              raw_params.val = Some(a)
              a
            }
          }
          arr.push((wname, pos, end, true))
          return Some(entry)
        }
        None => ()
      }
    None => ()
  }
  None
}

///|
pub fn[T] Router::match_route(
  self : Router[T],
  meth : @http.Method,
  path : StringView,
) -> RouteMatch[T]? raise @url.UrlError {
  let end = effective_path_end(path)
  if end < 0 {
    return None
  }
  let start_pos = if end <= 1 { end + 1 } else { 1 }
  let raw_params : Ref[Array[(String, Int32, Int32, Bool)]?] = { val: None, }
  match match_node_cursor(self.root, meth, path, start_pos, end, raw_params) {
    None => None
    Some(entry) => {
      let decoded_params : Array[(String, String)] = match raw_params.val {
        None => []
        Some(captured) => {
          let out : Array[(String, String)] = Array(capacity=captured.length())
          for item in captured {
            let decoded = if item.3 {
              decode_wildcard_path(path[item.1:item.2])
            } else {
              @url.percent_decode(path[item.1:item.2])
            }
            out.push((item.0, decoded))
          }
          out
        }
      }
      Some({
        value: entry.value,
        params: { values: decoded_params, },
        pattern: entry.pattern,
      })
    }
  }
}

///|
fn[T] collect_node_methods(
  node : RouteNode[T],
  std_mask : Ref[UInt32],
  custom_out : Ref[Array[String]?],
) -> Unit {
  std_mask.val = std_mask.val | node.method_mask
  match node.custom_handlers {
    None => ()
    Some(list) => {
      let arr = match custom_out.val {
        Some(a) => a
        None => {
          let a : Array[String] = []
          custom_out.val = Some(a)
          a
        }
      }
      for pair in list {
        if !arr.contains(pair.0) {
          arr.push(pair.0)
        }
      }
    }
  }
}

///|
fn[T] collect_methods_cursor(
  node : RouteNode[T],
  path : StringView,
  pos : Int32,
  end : Int32,
  std_mask : Ref[UInt32],
  custom_out : Ref[Array[String]?],
) -> Unit {
  if pos > end {
    collect_node_methods(node, std_mask, custom_out)
    match node.wildcard_child {
      Some((_, child)) => collect_node_methods(child, std_mask, custom_out)
      None => ()
    }
    return
  }
  let mut slash = pos
  while slash < end && path.code_unit_at(slash) != '/' {
    slash = slash + 1
  }
  let next_pos = if slash < end { slash + 1 } else { end + 1 }
  match node.static_children.find_slice(path, pos, slash) {
    Some(child) =>
      collect_methods_cursor(child, path, next_pos, end, std_mask, custom_out)
    None => ()
  }
  if slash > pos {
    match node.param_child {
      Some((_, child)) =>
        collect_methods_cursor(child, path, next_pos, end, std_mask, custom_out)
      None => ()
    }
  }
  match node.wildcard_child {
    Some((_, child)) => collect_node_methods(child, std_mask, custom_out)
    None => ()
  }
}

///|
pub fn[T] Router::allowed_methods(
  self : Router[T],
  path : StringView,
) -> Array[@http.Method] {
  let end = effective_path_end(path)
  if end < 0 {
    return []
  }
  let start_pos = if end <= 1 { end + 1 } else { 1 }
  let std_mask : Ref[UInt32] = { val: 0U, }
  let custom_out : Ref[Array[String]?] = { val: None, }
  collect_methods_cursor(self.root, path, start_pos, end, std_mask, custom_out)
  let mut mask = std_mask.val
  let has_custom = match custom_out.val {
    Some(arr) => !arr.is_empty()
    None => false
  }
  if mask == 0U && !has_custom {
    return []
  }
  // GET implies HEAD; any matched route implies OPTIONS
  if (mask & 1U) != 0U {
    mask = mask | (1U << 5)
  }
  mask = mask | (1U << 6)
  let out : Array[@http.Method] = []
  for i in 0..<STD_METHOD_COUNT {
    if (mask & (1U << i)) != 0U {
      out.push(std_methods[i])
    }
  }
  match custom_out.val {
    Some(customs) =>
      for name in customs {
        out.push(@http.Method::Custom(name))
      }
    None => ()
  }
  out
}

///|
pub fn[T] Router::routes(self : Router[T]) -> Array[(@http.Method, String)] {
  self.registered.copy()
}
