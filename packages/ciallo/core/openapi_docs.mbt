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
/// The OpenAPI document is pre-built, validated, and cached on each `App` during `App::freeze()`
/// (failing fast on duplicate `operationId` or invalid patterns without holding strong reference
/// cycles in bundle closures), so `OpenApiDocsBundle` can be registered before or after business
/// routes and `app.mount(...)` sub-apps without missing any operations or leaking cached documents.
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
  let spec_cache_key = "openapi_spec:\{alloc_hook_id()}:\{spec_path}"
  let html_cache_prefix = "openapi_html:\{alloc_hook_id()}:"
  app.register_openapi_spec(spec_cache_key, info)
  let effective_title = match self.options.title {
    Some(t) => t
    None => info.title
  }
  let script_url_opt = self.options.script_url
  let hidden_opts = RouteOptions::RouteOptions(hide_from_openapi=true)

  ignore(
    app.get(spec_path, options=hidden_opts, ctx => {
      let body_bytes = match ctx.app.get_cached_openapi_spec(spec_cache_key) {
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
            AppBuildError::OpenApi(error~) =>
              raise HttpError::InternalError(
                "OpenAPI document generation failed: \{Repr(error)}",
                loc=None,
              )
            _ =>
              raise HttpError::InternalError(
                "OpenAPI document generation failed",
                loc=None,
              )
          }
          @utf8.encode(doc.to_json().stringify())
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
      let html_bytes = ctx.app.get_or_insert_openapi_html(
        "\{html_cache_prefix}\{effective_spec_url}",
        () => {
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
          @utf8.encode(html)
        },
      )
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
