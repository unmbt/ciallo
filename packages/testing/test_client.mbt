///|
priv struct JarCookie {
  name : String
  value : String
  domain : String?
  host_only : Bool
  path : String
  secure : Bool
}

///|
pub struct TestClient {
  priv app : @core.App
  priv env : @runtime.Env
  priv cookies : Array[JarCookie]
  priv mut bearer : String?
}

///|
pub fn TestClient::TestClient(
  app : @core.App,
  env~ : @runtime.Env = @runtime.Env::Env(),
) -> TestClient {
  { app, env, cookies: [], bearer: None, }
}

///|
pub fn TestClient::with_bearer(
  self : TestClient,
  token : StringView,
) -> TestClient {
  self.bearer = Some(token.to_owned())
  self
}

///|
pub fn TestClient::clear_cookies(self : TestClient) -> Unit {
  self.cookies.clear()
}

///|
fn cookie_path_matches(req_path : String, cookie_path : String) -> Bool {
  if cookie_path.is_empty() || cookie_path == "/" {
    return true
  }
  if req_path == cookie_path {
    return true
  }
  if req_path.has_prefix(cookie_path) {
    if cookie_path.has_suffix("/") {
      return true
    }
    return req_path.length() > cookie_path.length() &&
      req_path.code_unit_at(cookie_path.length()) == '/'
  }
  false
}

///|
fn normalize_cookie_host(raw_host : String) -> String {
  let lower = raw_host.to_lower()
  if lower.has_prefix("[") {
    match lower.find("]") {
      Some(end_idx) => lower[:end_idx + 1].to_owned()
      None => lower
    }
  } else {
    match lower.find(":") {
      Some(idx) => lower[:idx].to_owned()
      None => lower
    }
  }
}

///|
fn cookie_domain_matches(
  req_host : String,
  cookie_domain : String?,
  host_only : Bool,
) -> Bool {
  match cookie_domain {
    None => true
    Some(raw_dom) => {
      if req_host.is_empty() {
        return false
      }
      let norm_host = normalize_cookie_host(req_host)
      let mut dom = raw_dom.to_lower()
      if dom.has_prefix(".") {
        dom = dom[1:].to_owned()
      }
      if dom.is_empty() {
        return true
      }
      if norm_host == dom {
        return true
      }
      if host_only {
        return false
      }
      norm_host.has_suffix(".\{dom}")
    }
  }
}

///|
fn TestClient::apply_cookie_update(
  self : TestClient,
  cookie : @http.Cookie,
  req_host : String,
) -> Unit {
  let expired = match cookie.max_age {
    Some(age) => age <= 0L
    None => false
  }
  let target_path = cookie.path.unwrap_or("/")
  let (target_domain, host_only) = match cookie.domain {
    Some(d) => {
      let lower = d.to_lower()
      let stripped = if lower.has_prefix(".") {
        lower[1:].to_owned()
      } else {
        lower
      }
      (Some(stripped), false)
    }
    None =>
      if req_host.is_empty() {
        (None, true)
      } else {
        (Some(normalize_cookie_host(req_host)), true)
      }
  }
  // Remove existing cookie with same (name, domain, host_only, path)
  let mut idx = 0
  while idx < self.cookies.length() {
    let existing = self.cookies[idx]
    if existing.name == cookie.name &&
      existing.path == target_path &&
      existing.domain == target_domain &&
      existing.host_only == host_only {
      ignore(self.cookies.remove(idx))
    } else {
      idx += 1
    }
  }
  if !expired {
    self.cookies.push({
      name: cookie.name,
      value: cookie.value,
      domain: target_domain,
      host_only,
      path: target_path,
      secure: cookie.secure,
    })
  }
}

///|
fn TestClient::collect_matching_cookies(
  self : TestClient,
  req : @http.Request,
) -> String? {
  let scheme = req.url.scheme.to_lower()
  let is_insecure = scheme == "http" || scheme == "ws"
  let req_path = if req.url.path.is_empty() { "/" } else { req.url.path }
  let matched : Array[JarCookie] = []
  for c in self.cookies {
    if c.secure && is_insecure {
      continue
    }
    if !cookie_path_matches(req_path, c.path) {
      continue
    }
    if !cookie_domain_matches(req.url.host, c.domain, c.host_only) {
      continue
    }
    matched.push(c)
  }
  if matched.is_empty() {
    return None
  }
  // RFC 6265 §5.4: longer paths ordered first
  matched.sort_by((a, b) => b.path.length() - a.path.length())
  let parts : Array[String] = Array(capacity=matched.length())
  for c in matched {
    parts.push("\{c.name}=\{c.value}")
  }
  Some(parts.join("; "))
}

///|
fn TestClient::prepare_request(
  self : TestClient,
  req : @http.Request,
) -> @http.Request {
  let headers = req.headers.clone()
  if !headers.has("authorization") {
    match self.bearer {
      Some(tok) => headers.set("authorization", "Bearer \{tok}")
      None => ()
    }
  }
  if !headers.has("cookie") {
    match self.collect_matching_cookies(req) {
      Some(cookie_hdr) => headers.set("cookie", cookie_hdr)
      None => ()
    }
  }
  { ..req, headers, }
}

///|
fn TestClient::capture_response_cookies(
  self : TestClient,
  resp : @http.Response,
  req_host~ : String = "",
) -> Unit {
  for c in resp.cookies {
    self.apply_cookie_update(c, req_host)
  }
  for raw_line in resp.headers.get_set_cookie() {
    match @http.Cookie::parse_set_cookie(raw_line) {
      Some(parsed) => self.apply_cookie_update(parsed, req_host)
      None => ()
    }
  }
}

///|
pub async fn TestClient::request(
  self : TestClient,
  req : @http.Request,
) -> @http.Response {
  let enriched = self.prepare_request(req)
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let resp = self.app.fetch(enriched, env=self.env, exec_ctx~)
  exec_ctx.drain_background()
  self.capture_response_cookies(resp, req_host=enriched.url.host)
  resp
}

///|
pub async fn TestClient::get(
  self : TestClient,
  path : StringView,
  headers~ : @http.Headers = @http.Headers::Headers(),
) -> @http.Response {
  let req = @http.Request::Request(meth=@http.Method::Get, url=path, headers~) catch {
    _ => abort("TestClient::get invalid path: \{path}")
  }
  self.request(req)
}

///|
pub async fn TestClient::delete(
  self : TestClient,
  path : StringView,
  headers~ : @http.Headers = @http.Headers::Headers(),
) -> @http.Response {
  let req = @http.Request::Request(
    meth=@http.Method::Delete,
    url=path,
    headers~,
  ) catch {
    _ => abort("TestClient::delete invalid path: \{path}")
  }
  self.request(req)
}

///|
pub async fn TestClient::post_json(
  self : TestClient,
  path : StringView,
  body : Json,
  headers~ : @http.Headers = @http.Headers::Headers(),
) -> @http.Response {
  let h = headers.clone()
  if !h.has("content-type") {
    h.set("content-type", "application/json")
  }
  let req = @http.Request::Request(
    meth=@http.Method::Post,
    url=path,
    headers=h,
    body=@http.Body::Text(body.stringify()),
  ) catch {
    _ => abort("TestClient::post_json invalid path: \{path}")
  }
  self.request(req)
}

///|
pub async fn TestClient::put_json(
  self : TestClient,
  path : StringView,
  body : Json,
  headers~ : @http.Headers = @http.Headers::Headers(),
) -> @http.Response {
  let h = headers.clone()
  if !h.has("content-type") {
    h.set("content-type", "application/json")
  }
  let req = @http.Request::Request(
    meth=@http.Method::Put,
    url=path,
    headers=h,
    body=@http.Body::Text(body.stringify()),
  ) catch {
    _ => abort("TestClient::put_json invalid path: \{path}")
  }
  self.request(req)
}

///|
pub async fn TestClient::patch_json(
  self : TestClient,
  path : StringView,
  body : Json,
  headers~ : @http.Headers = @http.Headers::Headers(),
) -> @http.Response {
  let h = headers.clone()
  if !h.has("content-type") {
    h.set("content-type", "application/json")
  }
  let req = @http.Request::Request(
    meth=@http.Method::Patch,
    url=path,
    headers=h,
    body=@http.Body::Text(body.stringify()),
  ) catch {
    _ => abort("TestClient::patch_json invalid path: \{path}")
  }
  self.request(req)
}

///|
/// 契约快照导出与防陈腐校验辅助器（在 moon test 中落盘 openapi.json 联动 dev_build 生成 ciallo-eden SDK；CI 传 check_only=true 防漂移）
pub async fn sync_openapi(
  app : @core.App,
  info : @openapi.OpenApiInfo,
  out_path : StringView,
  check_only~ : Bool = false,
) -> Unit {
  let doc = app.openapi_document(info)
  let rendered = doc.to_json().stringify(indent=2) + "\n"
  let path_str = out_path.to_owned()
  if check_only {
    let existing = read_file_text(path_str)
    if existing != rendered {
      fail("OpenAPI snapshot drift detected at '\{path_str}'")
    }
  } else {
    write_file_text(path_str, rendered)
  }
}
