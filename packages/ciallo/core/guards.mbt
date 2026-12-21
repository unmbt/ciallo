///|
/// Builds an `EarlyHook` guard that checks whether `key` is present on the request
/// (`ctx.get(key)`, which resolves request locals, `app.provide` providers, and `Env`
/// bindings in that order, matching `ctx.require(key)`) and short-circuits with the
/// `ContextKey`'s declared `missing_status` and `missing_detail` RFC 9457 ProblemDetails
/// when absent. Pass `local_only=true` to inspect only request-scoped locals
/// (`ctx.get_local(key)`), preventing `app.provide` or `Env` bindings from satisfying
/// the guard. Optionally applies a `Cache-Control` response header on both pass-through
/// and rejected responses (e.g. `"no-store"`).
pub fn[T] require_key_guard(
  key : @runtime.ContextKey[T],
  cache_control? : String,
  local_only~ : Bool = false,
) -> EarlyHook {
  ctx => {
    match cache_control {
      Some(cc) if !cc.is_empty() => ctx.set_header("cache-control", cc)
      _ => ()
    }
    let present = if local_only {
      ctx.get_local(key) is Some(_)
    } else {
      ctx.get(key) is Some(_)
    }
    if present {
      None
    } else {
      let detail = match key.missing_detail() {
        Some(d) => d
        None => "missing required context value '\{key.name()}'"
      }
      let err = match key.missing_status() {
        400 => HttpError::BadRequest(detail, loc=None)
        401 => HttpError::Unauthorized(detail, loc=None)
        403 => HttpError::Forbidden(detail, loc=None)
        404 => HttpError::NotFound(detail, loc=None)
        429 => HttpError::TooManyRequests(detail, loc=None)
        status =>
          HttpError::Custom(
            status~,
            code="MISSING_CONTEXT",
            message=detail,
            extensions=None,
            loc=None,
          )
      }
      let resp = err.to_response(
        trace_id=ctx.trace_id(),
        instance=ctx.request().url.path,
      )
      match cache_control {
        Some(cc) if !cc.is_empty() => {
          let headers = resp.headers.clone()
          headers.set("cache-control", cc)
          Some({ ..resp, headers, })
        }
        _ => Some(resp)
      }
    }
  }
}
