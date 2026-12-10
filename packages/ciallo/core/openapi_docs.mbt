///|
/// Configuration for `OpenApiDocsBundle` (mounts OpenAPI 3.1 JSON spec & Scalar UI routes).
#derive(Debug, Eq)
pub(all) struct OpenApiDocsOptions {
  info : @openapi.OpenApiInfo
  spec_path : String
  docs_path : String
  title : String?
  script_url : String?
  enabled : Bool
}

///|
pub fn OpenApiDocsOptions::OpenApiDocsOptions(
  info~ : @openapi.OpenApiInfo,
  spec_path~ : String = "/openapi.json",
  docs_path~ : String = "/docs",
  title? : String,
  script_url? : String,
  enabled~ : Bool = true,
) -> OpenApiDocsOptions {
  { info, spec_path, docs_path, title, script_url, enabled, }
}

///|
/// CapabilityBundle that mounts `GET <spec_path>` (OpenAPI 3.1 JSON) and `GET <docs_path>`
/// (Scalar interactive UI), both hidden from the generated OpenAPI specification.
///
/// The OpenAPI document is lazily generated and cached per `App` instance on the first request
/// to `<spec_path>` from the frozen `App`, so `OpenApiDocsBundle` can be registered before or
/// after business routes and `app.mount(...)` sub-apps without missing any operations or
/// leaking cached documents across apps.
pub struct OpenApiDocsBundle {
  priv options : OpenApiDocsOptions
  priv name : String
  priv seed : String?
}

///|
pub fn OpenApiDocsBundle::OpenApiDocsBundle(
  options~ : OpenApiDocsOptions,
  name~ : String = "ciallo-openapi-docs",
  seed? : String,
) -> OpenApiDocsBundle {
  { options, name, seed, }
}

///|
fn validate_static_docs_path(
  label : String,
  raw : String,
) -> String raise AppBuildError {
  if raw.trim().is_empty() {
    raise AppBuildError::InvalidPattern(
      pattern=raw,
      reason="OpenApiDocsOptions.\{label} must not be empty",
      loc=None,
    )
  }
  for ch in raw {
    let code = ch.to_int()
    if ch == ':' ||
      ch == '*' ||
      ch == '?' ||
      ch == '#' ||
      ch == ' ' ||
      ch == '\t' ||
      code < 32 ||
      code == 127 {
      raise AppBuildError::InvalidPattern(
        pattern=raw,
        reason="OpenApiDocsOptions.\{label} must be a static route path without dynamic params, wildcards, query strings, fragments, or whitespace",
        loc=None,
      )
    }
  }
  join_prefix("", raw)
}

///|
fn compute_route_prefix(route_pattern : String, leaf_path : String) -> String {
  if leaf_path == "/" {
    return if route_pattern == "/" { "" } else { route_pattern }
  }
  if route_pattern == leaf_path {
    ""
  } else if route_pattern.has_suffix(leaf_path) {
    let prefix = route_pattern[:route_pattern.length() - leaf_path.length()].to_owned()
    if prefix == "/" {
      ""
    } else {
      prefix
    }
  } else {
    ""
  }
}

///|
pub impl CapabilityBundle for OpenApiDocsBundle with fn meta(self) -> PluginMeta {
  let effective_seed = if self.options.enabled {
    self.seed
  } else {
    match self.seed {
      Some(s) => Some("\{s}:disabled")
      None => Some("disabled")
    }
  }
  PluginMeta::PluginMeta(name=self.name, seed?=effective_seed)
}

///|
pub impl CapabilityBundle for OpenApiDocsBundle with fn install(self, app) -> Unit raise AppBuildError {
  if !self.options.enabled {
    return
  }
  let spec_path = validate_static_docs_path("spec_path", self.options.spec_path)
  let docs_path = validate_static_docs_path("docs_path", self.options.docs_path)
  let info = self.options.info
  let cached_specs : Array[(App, Bytes)] = []
  let cached_html : Array[(String, Bytes)] = []
  let effective_title = match self.options.title {
    Some(t) => t
    None => info.title
  }
  let script_url_opt = self.options.script_url
  let hidden_opts = RouteOptions::RouteOptions(hide_from_openapi=true)

  ignore(
    app.get(spec_path, options=hidden_opts, ctx => {
      let mut found : Bytes? = None
      for pair in cached_specs {
        if physical_equal(pair.0, ctx.app) {
          found = Some(pair.1)
          break
        }
      }
      let body_bytes = match found {
        Some(cached) => cached
        None => {
          let doc = ctx.app.openapi_document(info) catch {
            AppBuildError::DuplicateOperationId(operation_id~, routes~) =>
              raise HttpError::InternalError(
                "OpenAPI duplicate operationId '\{operation_id}' between \{routes.0} and \{routes.1}",
                loc=None,
              )
            AppBuildError::InvalidPattern(reason~, ..) =>
              raise HttpError::InternalError(
                "OpenAPI document generation failed: \{reason}",
                loc=None,
              )
            _ =>
              raise HttpError::InternalError(
                "OpenAPI document generation failed",
                loc=None,
              )
          }
          let encoded = @utf8.encode(doc.to_json().stringify())
          cached_specs.push((ctx.app, encoded))
          encoded
        }
      }
      let headers = @http.Headers::Headers()
      headers.set("content-type", "application/json; charset=utf-8")
      @http.Response::Response(
        status=200,
        headers~,
        body=@http.Body::Bytes(body_bytes),
      )
    }),
  )

  ignore(
    app.get(docs_path, options=hidden_opts, ctx => {
      let route_prefix = compute_route_prefix(
        ctx.route_pattern().unwrap_or(docs_path),
        docs_path,
      )
      let full_prefix = join_prefix(ctx.mount_prefix(), route_prefix)
      let effective_spec_url = if full_prefix == "/" {
        spec_path
      } else {
        join_prefix(full_prefix, spec_path)
      }
      let mut found : Bytes? = None
      for pair in cached_html {
        if pair.0 == effective_spec_url {
          found = Some(pair.1)
          break
        }
      }
      let html_bytes = match found {
        Some(b) => b
        None => {
          let html = match script_url_opt {
            Some(script_url) =>
              @openapi.scalar_html(
                title=effective_title,
                spec_url=effective_spec_url,
                script_url~,
              )
            None =>
              @openapi.scalar_html(
                title=effective_title,
                spec_url=effective_spec_url,
              )
          }
          let encoded = @utf8.encode(html)
          cached_html.push((effective_spec_url, encoded))
          encoded
        }
      }
      let headers = @http.Headers::Headers()
      headers.set("content-type", "text/html; charset=utf-8")
      @http.Response::Response(
        status=200,
        headers~,
        body=@http.Body::Bytes(html_bytes),
      )
    }),
  )
}
