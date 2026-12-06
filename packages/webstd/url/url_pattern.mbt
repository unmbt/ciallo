///|
#derive(Debug, Eq)
pub(all) struct UrlPatternGroup {
  input : String
  groups : Map[String, String]
}

///|
#derive(Debug, Eq)
pub(all) struct UrlPatternResult {
  protocol : UrlPatternGroup
  hostname : UrlPatternGroup
  pathname : UrlPatternGroup
}

///|
#derive(Debug, Eq)
priv enum CompiledPatternSegment {
  Literal(String)
  Param(String)
  Wildcard(String)
}

///|
#derive(Debug, Eq)
priv struct CompiledComponent {
  catch_all : Bool
  segments : Array[CompiledPatternSegment]
}

///|
fn compile_component_pattern(
  pattern : String,
  sep : Char,
  lowercase_literals~ : Bool = false,
) -> CompiledComponent {
  if pattern == "*" {
    return { catch_all: true, segments: [], }
  }
  let sep_str = sep.to_string()
  let segments : Array[CompiledPatternSegment] = []
  let mut anon_idx = 0
  for part in pattern.split(sep_str) {
    let p = part.to_owned()
    if p == "*" {
      segments.push(Wildcard(anon_idx.to_string()))
      anon_idx = anon_idx + 1
    } else if p.has_prefix("*") && p.length() > 1 {
      segments.push(Wildcard(p[1:].to_owned()))
    } else if p.has_prefix(":") && p.length() > 1 {
      segments.push(Param(p[1:].to_owned()))
    } else {
      segments.push(Literal(if lowercase_literals { p.to_lower() } else { p }))
    }
  }
  { catch_all: false, segments, }
}

///|
#derive(Debug, Eq)
pub struct UrlPattern {
  protocol : String?
  hostname : String?
  port : String?
  pathname : String?
  priv compiled_protocol : CompiledComponent?
  priv compiled_hostname : CompiledComponent?
  priv compiled_port : CompiledComponent?
  priv compiled_pathname : CompiledComponent?
}

///|
pub fn UrlPattern::UrlPattern(
  protocol? : String,
  hostname? : String,
  port? : String,
  pathname? : String,
) -> UrlPattern {
  {
    protocol,
    hostname,
    port,
    pathname,
    compiled_protocol: protocol.map(p => compile_component_pattern(p, '.')),
    compiled_hostname: hostname.map(p => {
      compile_component_pattern(p, '.', lowercase_literals=true)
    }),
    compiled_port: port.map(p => compile_component_pattern(p, '.')),
    compiled_pathname: pathname.map(p => compile_component_pattern(p, '/')),
  }
}

///|
fn match_compiled_segments(
  compiled : CompiledComponent,
  value : String,
  sep : Char,
) -> Map[String, String]? {
  if compiled.catch_all {
    let m : Map[String, String] = Map([])
    m["0"] = value
    return Some(m)
  }
  let p_segs = compiled.segments
  let p_len = p_segs.length()
  let sep_cu = sep.to_int().to_uint16()
  let v_len = value.length()
  let groups : Map[String, String] = Map([])
  let mut pi = 0
  let mut v_pos = 0
  let mut has_more_v = true
  while pi < p_len {
    match p_segs[pi] {
      Wildcard(name) => {
        if !has_more_v {
          groups[name] = ""
        } else {
          groups[name] = value[v_pos:v_len].to_owned()
        }
        pi = pi + 1
        has_more_v = false
        v_pos = v_len
        break
      }
      Param(name) => {
        if !has_more_v {
          return None
        }
        let mut end = v_pos
        while end < v_len && value.code_unit_at(end) != sep_cu {
          end += 1
        }
        groups[name] = value[v_pos:end].to_owned()
        if end < v_len {
          v_pos = end + 1
        } else {
          has_more_v = false
          v_pos = v_len
        }
        pi = pi + 1
      }
      Literal(expected) => {
        if !has_more_v {
          return None
        }
        let mut end = v_pos
        while end < v_len && value.code_unit_at(end) != sep_cu {
          end += 1
        }
        if value[v_pos:end] != expected[:] {
          return None
        }
        if end < v_len {
          v_pos = end + 1
        } else {
          has_more_v = false
          v_pos = v_len
        }
        pi = pi + 1
      }
    }
  }
  if pi != p_len || has_more_v {
    return None
  }
  Some(groups)
}

///|
fn match_compiled_component(
  compiled : CompiledComponent?,
  value : String,
  sep : Char,
) -> UrlPatternGroup? {
  match compiled {
    None => Some({ input: value, groups: Map([]), })
    Some(comp) =>
      match match_compiled_segments(comp, value, sep) {
        Some(groups) => Some({ input: value, groups, })
        None => None
      }
  }
}

///|
pub fn UrlPattern::exec_url(self : UrlPattern, url : Url) -> UrlPatternResult? {
  let protocol = match
    match_compiled_component(self.compiled_protocol, url.scheme, '.') {
    Some(g) => g
    None => return None
  }
  let hostname = match
    match_compiled_component(
      self.compiled_hostname,
      url.hostname().to_lower(),
      '.',
    ) {
    Some(g) => g
    None => return None
  }
  match self.port {
    Some(p) => {
      let def = default_port_for_scheme(url.scheme)
      let url_port = url.port()
      if !def.is_empty() && p == def {
        if !url_port.is_empty() {
          return None
        }
      } else {
        match match_compiled_component(self.compiled_port, url_port, '.') {
          Some(_) => ()
          None => return None
        }
      }
    }
    None => ()
  }
  let pathname = match
    match_compiled_component(self.compiled_pathname, url.path, '/') {
    Some(g) => g
    None => return None
  }
  Some({ protocol, hostname, pathname, })
}

///|
pub fn UrlPattern::exec(
  self : UrlPattern,
  input : StringView,
) -> UrlPatternResult? {
  let url = Url::parse(input) catch { _ => return None }
  self.exec_url(url)
}

///|
pub fn UrlPattern::test_url(self : UrlPattern, input : StringView) -> Bool {
  self.exec(input) is Some(_)
}
