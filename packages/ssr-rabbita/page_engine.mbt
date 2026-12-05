///|
/// HTML document shell options for `RabbitaPageEngine` and `render_page_html`.
pub(all) struct RabbitaDocumentOptions {
  lang : String
  title : String
  charset : String
  viewport : String
  mount_id : String
  state_element_id : String
  head : Array[@html.Html]
  scripts : Array[@html.Html]
  stylesheets : Array[String]
  include_doctype : Bool
  inject_warren_client : Bool
}

///|
pub fn RabbitaDocumentOptions::RabbitaDocumentOptions(
  lang~ : String = "en",
  title~ : String = "",
  charset~ : String = "utf-8",
  viewport~ : String = "width=device-width, initial-scale=1.0",
  mount_id~ : String = "app",
  state_element_id~ : String = default_state_element_id,
  head~ : Array[@html.Html] = [],
  scripts~ : Array[@html.Html] = [],
  stylesheets~ : Array[String] = [],
  include_doctype~ : Bool = true,
  inject_warren_client~ : Bool = true,
) -> RabbitaDocumentOptions {
  {
    lang,
    title,
    charset,
    viewport,
    mount_id,
    state_element_id,
    head: head.copy(),
    scripts: scripts.copy(),
    stylesheets: stylesheets.copy(),
    include_doctype,
    inject_warren_client,
  }
}

///|
fn RabbitaDocumentOptions::clone_options(
  self : RabbitaDocumentOptions,
) -> RabbitaDocumentOptions {
  {
    ..self,
    head: self.head.copy(),
    scripts: self.scripts.copy(),
    stylesheets: self.stylesheets.copy(),
  }
}

///|
/// Outcome returned by a `RabbitaPageEngine` loader registered via `route_outcome`.
#non_exhaustive
pub(all) enum PageOutcome[Props] {
  Render(
    props~ : Props,
    status~ : Int32,
    title~ : String?,
    head~ : Array[@html.Html],
    headers~ : @http.Headers?,
    cookies~ : Array[@http.Cookie],
    hydrate~ : Bool,
  )
  Redirect(location~ : String, status~ : Int32)
  Raw(@http.Response)
}

///|
pub fn[Props] PageOutcome::render(
  props : Props,
  status~ : Int32 = 200,
  title? : String,
  head~ : Array[@html.Html] = [],
  headers? : @http.Headers,
  cookies~ : Array[@http.Cookie] = [],
  hydrate~ : Bool = true,
) -> PageOutcome[Props] {
  PageOutcome::Render(
    props~,
    status~,
    title~,
    head=head.copy(),
    headers~,
    cookies=cookies.copy(),
    hydrate~,
  )
}

///|
pub fn[Props] PageOutcome::redirect(
  location : String,
  status~ : Int32 = 302,
) -> PageOutcome[Props] {
  PageOutcome::Redirect(location~, status~)
}

///|
pub fn[Props] PageOutcome::raw(resp : @http.Response) -> PageOutcome[Props] {
  PageOutcome::Raw(resp)
}

///|
/// Synchronously renders typed `props` and a shared `@html.Html` view into a full HTML5 document
/// with HTML-safe JSON hydration state and optional Warren dev client script injection.
pub fn[Props : ToJson] render_page_html(
  props : Props,
  view : (Props) -> @html.Html,
  document~ : RabbitaDocumentOptions = RabbitaDocumentOptions::RabbitaDocumentOptions(),
  title? : String,
  extra_head~ : Array[@html.Html] = [],
  hydrate~ : Bool = true,
  warren? : WarrenConfig,
) -> String {
  let head_nodes : Array[@html.Html] = []
  if !document.charset.is_empty() {
    head_nodes.push(@html.meta(charset=document.charset))
  }
  if !document.viewport.is_empty() {
    head_nodes.push(@html.meta(name="viewport", content=document.viewport))
  }
  let effective_title = match title {
    Some(t) => t
    None => document.title
  }
  if !effective_title.is_empty() {
    head_nodes.push(@html.title(effective_title))
  }
  for href in document.stylesheets {
    if !href.is_empty() {
      head_nodes.push(@html.link(rel="stylesheet", href~))
    }
  }
  for node in document.head {
    head_nodes.push(node)
  }
  for node in extra_head {
    head_nodes.push(node)
  }
  if hydrate {
    let escaped = serialize_hydration_state(props)
    head_nodes.push(
      hydration_state_script(escaped, element_id=document.state_element_id),
    )
  }
  if document.inject_warren_client {
    match warren {
      Some(w) =>
        match w.client_script() {
          Some(script_node) => head_nodes.push(script_node)
          None => ()
        }
      None => ()
    }
  }

  let body_nodes : Array[@html.Html] = []
  let rendered_view = view(props)
  if !document.mount_id.is_empty() {
    body_nodes.push(@html.div(id=document.mount_id, rendered_view))
  } else {
    body_nodes.push(rendered_view)
  }
  for script_node in document.scripts {
    body_nodes.push(script_node)
  }

  let lang_opt : String? = if document.lang.is_empty() {
    None
  } else {
    Some(document.lang)
  }
  let doc_html = @html.html(lang?=lang_opt, [
    @html.head(head_nodes),
    @html.body(body_nodes),
  ]).render_to_string()
  if document.include_doctype {
    "<!DOCTYPE html>\{doc_html}"
  } else {
    doc_html
  }
}

///|
/// Maps errors thrown by loaders/factories to `@ssr.SsrError`.
/// Preserves existing `SsrError` variants verbatim and maps unknown internal errors
/// to `ScriptException` so `SsrBundle` converts them into `HttpError::InternalError`
/// (which redacts internal details in production `debug=false`).
fn as_ssr_error(err : Error, context : String) -> @ssr.SsrError {
  match err {
    @ssr.SsrError::EngineUnavailable(m) => @ssr.SsrError::EngineUnavailable(m)
    @ssr.SsrError::RenderTimeout(timeout_ms~) =>
      @ssr.SsrError::RenderTimeout(timeout_ms~)
    @ssr.SsrError::MemoryLimitExceeded(limit_bytes~) =>
      @ssr.SsrError::MemoryLimitExceeded(limit_bytes~)
    @ssr.SsrError::ScriptException(message~, stack~) =>
      @ssr.SsrError::ScriptException(message~, stack~)
    @ssr.SsrError::LoopbackDepthExceeded(max_depth~) =>
      @ssr.SsrError::LoopbackDepthExceeded(max_depth~)
    @ssr.SsrError::UpstreamFailure(m) => @ssr.SsrError::UpstreamFailure(m)
    other =>
      @ssr.SsrError::ScriptException(message="\{context}: \{other}", stack=None)
  }
}

///|
fn html_response(
  html : String,
  status~ : Int32 = 200,
  headers? : @http.Headers,
  cookies~ : Array[@http.Cookie] = [],
) -> @http.Response {
  let h = match headers {
    Some(existing) => existing.clone()
    None => @http.Headers::Headers()
  }
  if !h.has("content-type") {
    h.set("content-type", "text/html; charset=utf-8")
  }
  @http.Response::Response(
    status~,
    headers=h,
    cookies=cookies.copy(),
    body=@http.Body::Text(html),
  )
}

///|
/// Normalizes a request pathname (collapsing `//`, `.`, and non-root trailing `/`)
/// without decoding `%2F` so segment boundaries are preserved for `UrlPattern` matching.
/// Returns `None` if the path contains `..` traversal segments (matching `SsrBundle` / `ciallo-static`).
fn normalize_route_path(raw_path : String) -> String? {
  let segs : Array[String] = []
  for part in raw_path.split("/") {
    let s = part.to_owned()
    if s.is_empty() || s == "." {
      continue
    }
    if s == ".." {
      return None
    }
    segs.push(s)
  }
  if segs.is_empty() {
    Some("/")
  } else {
    Some("/" + segs.join("/"))
  }
}

///|
fn normalize_pattern_pathname(pathname : String) -> String {
  let mut p = pathname.trim().to_owned()
  if p.is_empty() {
    return "/"
  }
  if !p.has_prefix("/") {
    p = "/\{p}"
  }
  while p.length() > 1 && p.has_suffix("/") {
    p = p[:p.length() - 1].to_owned()
  }
  p
}

///|
fn decode_captured_params(
  raw_groups : Map[String, String],
) -> Map[String, String] raise @url.UrlError {
  let decoded : Map[String, String] = Map([])
  for k, v in raw_groups {
    decoded[k] = @url.percent_decode(v)
  }
  decoded
}

///|
priv struct PageRouteEntry {
  pattern : @url.UrlPattern
  render : async (
    @http.Request,
    Map[String, String],
    @ssr.SsrRenderContext,
    RabbitaDocumentOptions,
  ) -> @http.Response raise @ssr.SsrError
}

///|
/// Cross-target (`native` + `js` + `wasm`) pure MoonBit SSR engine for Rabbita pages.
///
/// Matches normalized URL pathname patterns, percent-decodes captured `:param` segments
/// (rejecting `%00` / malformed percent-encoding with `400 Bad Request`), executes typed
/// async loaders (with `loopback_fetch` or direct ORM/Redis access), synchronously renders
/// shared `@html.Html` views, embeds HTML-safe JSON hydration state, and injects Warren
/// dev hot-reload scripts.
pub struct RabbitaPageEngine {
  priv document : RabbitaDocumentOptions
  priv routes : Array[PageRouteEntry]
  priv not_found_handler : (async (@http.Request, @ssr.SsrRenderContext) -> @http.Response raise Error)?
}

///|
pub fn RabbitaPageEngine::RabbitaPageEngine(
  document~ : RabbitaDocumentOptions = RabbitaDocumentOptions::RabbitaDocumentOptions(),
) -> RabbitaPageEngine {
  { document: document.clone_options(), routes: [], not_found_handler: None, }
}

///|
/// Registers a typed Rabbita page route using a `UrlPattern` pathname (for example `"/"`,
/// `"/posts/:id"`, `"/docs/*"`).
pub fn[Props : ToJson] RabbitaPageEngine::route(
  self : RabbitaPageEngine,
  pathname~ : String,
  loader~ : async (@http.Request, Map[String, String], @ssr.SsrRenderContext) -> Props raise Error,
  view~ : (Props) -> @html.Html,
  title? : String,
  title_fn? : (Props) -> String,
  head~ : Array[@html.Html] = [],
  head_fn? : (Props) -> Array[@html.Html],
  status~ : Int32 = 200,
  hydrate~ : Bool = true,
) -> RabbitaPageEngine {
  let static_head = head.copy()
  let norm_pattern = normalize_pattern_pathname(pathname)
  let entry : PageRouteEntry = {
    pattern: @url.UrlPattern::UrlPattern(pathname=norm_pattern),
    render: async fn(
      req,
      params,
      ctx,
      doc_opts,
    ) -> @http.Response raise @ssr.SsrError {
      let props = loader(req, params, ctx) catch {
        err => raise as_ssr_error(err, "Rabbita page loader failed")
      }
      let effective_title : String? = match title_fn {
        Some(f) => Some(f(props))
        None => title
      }
      let extra_head = static_head.copy()
      match head_fn {
        Some(f) =>
          for node in f(props) {
            extra_head.push(node)
          }
        None => ()
      }
      let warren = WarrenConfig::from_env(ctx.app_ctx.env())
      let html = render_page_html(
        props,
        view,
        document=doc_opts,
        title?=effective_title,
        extra_head~,
        hydrate~,
        warren~,
      )
      html_response(html, status~)
    },
  }
  let routes = self.routes.copy()
  routes.push(entry)
  { ..self, routes, }
}

///|
/// Registers a typed Rabbita page route whose loader returns `PageOutcome[Props]`
/// for dynamic status codes, redirects, custom response headers/cookies, or raw responses.
pub fn[Props : ToJson] RabbitaPageEngine::route_outcome(
  self : RabbitaPageEngine,
  pathname~ : String,
  loader~ : async (@http.Request, Map[String, String], @ssr.SsrRenderContext) -> PageOutcome[
    Props,
  ] raise Error,
  view~ : (Props) -> @html.Html,
) -> RabbitaPageEngine {
  let norm_pattern = normalize_pattern_pathname(pathname)
  let entry : PageRouteEntry = {
    pattern: @url.UrlPattern::UrlPattern(pathname=norm_pattern),
    render: async fn(
      req,
      params,
      ctx,
      doc_opts,
    ) -> @http.Response raise @ssr.SsrError {
      let outcome = loader(req, params, ctx) catch {
        err => raise as_ssr_error(err, "Rabbita page loader failed")
      }
      match outcome {
        PageOutcome::Render(
          props~,
          status~,
          title~,
          head~,
          headers~,
          cookies~,
          hydrate~,
        ) => {
          let warren = WarrenConfig::from_env(ctx.app_ctx.env())
          let html = render_page_html(
            props,
            view,
            document=doc_opts,
            title?,
            extra_head=head,
            hydrate~,
            warren~,
          )
          html_response(html, status~, headers?, cookies~)
        }
        PageOutcome::Redirect(location~, status~) =>
          @http.Response::redirect(location, status~)
        PageOutcome::Raw(resp) => resp
      }
    },
  }
  let routes = self.routes.copy()
  routes.push(entry)
  { ..self, routes, }
}

///|
/// Registers a custom HTML not-found handler invoked when no page route matches the request URL.
pub fn RabbitaPageEngine::not_found(
  self : RabbitaPageEngine,
  handler : async (@http.Request, @ssr.SsrRenderContext) -> @http.Response raise Error,
) -> RabbitaPageEngine {
  { ..self, not_found_handler: Some(handler), }
}

///|
pub impl @ssr.SsrEngine for RabbitaPageEngine with fn engine_name(_self) -> String {
  "rabbita-page"
}

///|
pub impl @ssr.SsrEngine for RabbitaPageEngine with fn render(self, req, ctx) -> @http.Response raise @ssr.SsrError {
  let norm_path = match normalize_route_path(req.url.path) {
    Some(p) => p
    None => {
      let html = render_page_html(
        Json::null(),
        _ => @html.h1("400 Bad Request"),
        document=self.document,
        title="400 Bad Request",
        hydrate=false,
      )
      return html_response(html, status=400)
    }
  }
  let match_url : @url.Url = { ..req.url, path: norm_path, }
  for route in self.routes {
    match route.pattern.exec_url(match_url) {
      Some(matched) => {
        let params = decode_captured_params(matched.pathname.groups) catch {
          _ => {
            let html = render_page_html(
              Json::null(),
              _ => @html.h1("400 Bad Request"),
              document=self.document,
              title="400 Bad Request",
              hydrate=false,
            )
            return html_response(html, status=400)
          }
        }
        return (route.render)(req, params, ctx, self.document)
      }
      None => ()
    }
  }
  match self.not_found_handler {
    Some(handler) =>
      handler(req, ctx) catch {
        err => raise as_ssr_error(err, "Rabbita not_found handler failed")
      }
    None => {
      let warren = WarrenConfig::from_env(ctx.app_ctx.env())
      let html = render_page_html(
        Json::null(),
        _ => @html.h1("404 Not Found"),
        document=self.document,
        title="404 Not Found",
        hydrate=false,
        warren~,
      )
      html_response(html, status=404)
    }
  }
}

///|
pub extend RabbitaPageEngine with @ssr.SsrEngine::{engine_name, render}
