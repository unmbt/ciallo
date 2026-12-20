///|
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror SsrError {
  EngineUnavailable(String)
  RenderTimeout(timeout_ms~ : Int32)
  MemoryLimitExceeded(limit_bytes~ : Int64)
  ScriptException(message~ : String, stack~ : String?)
  LoopbackDepthExceeded(max_depth~ : Int32)
  UpstreamFailure(String)
}

///|
#non_exhaustive
#derive(Debug, Eq)
pub(all) enum SsrRenderMode {
  /// 构建期或启动期静态预渲染缓存
  Prerender
  /// Stale-While-Revalidate：KvStore 缓存 + SingleFlight 防击穿 + wait_until 有界超时后台刷新
  Swr(ttl_secs~ : Int32, stale_while_revalidate_secs~ : Int32)
  /// 实时动态 SSR（支持流式 Body::Stream 与个性化 Cookie）
  Dynamic
  /// 纯客户端渲染壳直出（从 AssetSource 读取指定 HTML 资产如 "/index.html"）
  Spa(shell_asset~ : String)
}

///|
#derive(Debug, Eq)
pub(all) struct SsrRouteRule {
  pattern : @url.UrlPattern
  mode : SsrRenderMode
  cache_vary_headers : Array[String]
}

///|
pub fn SsrRouteRule::SsrRouteRule(
  pathname~ : String,
  mode~ : SsrRenderMode,
  cache_vary_headers~ : Array[String] = [],
) -> SsrRouteRule {
  {
    pattern: @url.UrlPattern::UrlPattern(pathname~),
    mode,
    cache_vary_headers: cache_vary_headers.copy(),
  }
}

///|
pub fn SsrRouteRule::prerender(pathname : String) -> SsrRouteRule {
  SsrRouteRule::SsrRouteRule(pathname~, mode=SsrRenderMode::Prerender)
}

///|
pub fn SsrRouteRule::swr(
  pathname : String,
  ttl_secs~ : Int32,
  stale_while_revalidate_secs~ : Int32 = 300,
  cache_vary_headers~ : Array[String] = [],
) -> SsrRouteRule {
  SsrRouteRule::SsrRouteRule(
    pathname~,
    mode=SsrRenderMode::Swr(ttl_secs~, stale_while_revalidate_secs~),
    cache_vary_headers~,
  )
}

///|
pub fn SsrRouteRule::dynamic(pathname : String) -> SsrRouteRule {
  SsrRouteRule::SsrRouteRule(pathname~, mode=SsrRenderMode::Dynamic)
}

///|
pub fn SsrRouteRule::spa(
  pathname : String,
  shell_asset~ : String = "/index.html",
) -> SsrRouteRule {
  SsrRouteRule::SsrRouteRule(pathname~, mode=SsrRenderMode::Spa(shell_asset~))
}

///|
/// 传递给具象 SSR 引擎的进程内渲染上下文
pub struct SsrRenderContext {
  app_ctx : @core.Context
  /// 进程内零网络开销 API 内调入口（自动透传 Cookie / Authorization / W3C 子 Span 并校验递归深度）
  loopback_fetch : async (@http.Request) -> @http.Response raise SsrError
}

///|
/// 跨三端统一的 SSR 渲染引擎抽象（rabbita / quickjs / js-native / dev-proxy 均实现此 Trait）
pub(open) trait SsrEngine {
  fn engine_name(Self) -> String
  async fn render(Self, req : @http.Request, ctx : SsrRenderContext) -> @http.Response raise SsrError
}

///|
pub(all) struct SsrOptions {
  api_prefixes : Array[String]
  static_options : @static.StaticOptions
  route_rules : Array[SsrRouteRule]
  default_mode : SsrRenderMode
  max_loopback_depth : Int32
  render_timeout_ms : Int32
  swr_revalidate_timeout_ms : Int32
  cache_key_prefix : String
  persist_isr_index : Bool
}

///|
pub fn SsrOptions::SsrOptions(
  api_prefixes~ : Array[String] = [
    "/api", "/_mcp", "/openapi.json", "/docs", "/healthz", "/metrics",
  ],
  static_options~ : @static.StaticOptions = @static.StaticOptions::StaticOptions(
    index_file=None,
    immutable_prefixes=["/_rabbita/", "/_nuxt/", "/_next/static/", "/assets/"],
  ),
  route_rules~ : Array[SsrRouteRule] = [],
  default_mode~ : SsrRenderMode = SsrRenderMode::Dynamic,
  max_loopback_depth~ : Int32 = 4,
  render_timeout_ms~ : Int32 = 5000,
  swr_revalidate_timeout_ms~ : Int32 = 3000,
  cache_key_prefix~ : String = "ciallo:ssr:v1:",
  persist_isr_index~ : Bool = false,
) -> SsrOptions {
  {
    api_prefixes: api_prefixes.copy(),
    static_options,
    route_rules: route_rules.copy(),
    default_mode,
    max_loopback_depth: if max_loopback_depth < 0 {
      0
    } else {
      max_loopback_depth
    },
    render_timeout_ms: if render_timeout_ms < 0 {
      0
    } else {
      render_timeout_ms
    },
    swr_revalidate_timeout_ms: if swr_revalidate_timeout_ms < 0 {
      0
    } else {
      swr_revalidate_timeout_ms
    },
    cache_key_prefix,
    persist_isr_index,
  }
}

///|

///|
/// Per-request static asset source binding key (e.g. Cloudflare Workers `env.ASSETS`
/// wrapped in `@cf.CfAssetsSource` from `unmbt/ciallo-static/cf`) used when `SsrBundle` has no static `assets`.
pub let asset_source_key : @runtime.ContextKey[&@static.AssetSource] = @runtime.ContextKey::ContextKey(
  "ciallo.ssr.asset_source",
  missing_status=404,
)

///|
pub struct SsrBundle {
  engine : &SsrEngine
  assets : &@static.AssetSource?
  kv : &@runtime.KvStore?
  lifecycle : &@runtime.Lifecycle?
  health_check : &@runtime.HealthCheck?
  options : SsrOptions
  priv single_flight : @data.SingleFlight[SwrOutcome]
  priv prerender_mem : BoundedPrerenderCache
  priv isr : IsrIndexState
}

///|
pub fn SsrBundle::SsrBundle(
  engine~ : &SsrEngine,
  assets? : &@static.AssetSource,
  kv? : &@runtime.KvStore,
  lifecycle? : &@runtime.Lifecycle,
  health_check? : &@runtime.HealthCheck,
  options~ : SsrOptions = SsrOptions::SsrOptions(),
) -> SsrBundle {
  {
    engine,
    assets,
    kv,
    lifecycle,
    health_check,
    options,
    single_flight: @data.SingleFlight::SingleFlight(),
    prerender_mem: BoundedPrerenderCache::new(),
    isr: IsrIndexState::new(),
  }
}

///|
fn normalize_prefix(raw : String) -> String {
  let mut p = raw.trim().to_owned()
  if p.is_empty() {
    return ""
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
fn path_matches_prefix(path : String, prefix : String) -> Bool {
  let norm_pref = normalize_prefix(prefix)
  if norm_pref.is_empty() {
    return false
  }
  if norm_pref == "/" {
    return true
  }
  path == norm_pref || path.has_prefix("\{norm_pref}/")
}

///|
fn is_api_path(raw_path : String, prefixes : Array[String]) -> Bool {
  let norm_opt = @static.safe_normalize_path(raw_path[:])
  for pref in prefixes {
    if path_matches_prefix(raw_path, pref) {
      return true
    }
    match norm_opt {
      Some(norm) => if path_matches_prefix(norm, pref) { return true }
      None => ()
    }
  }
  false
}

///|
fn match_route_rule(
  url : @url.Url,
  options : SsrOptions,
) -> (SsrRenderMode, Array[String]) {
  for rule in options.route_rules {
    if rule.pattern.exec_url(url) is Some(_) {
      return (rule.mode, rule.cache_vary_headers)
    }
  }
  (options.default_mode, [])
}

///|
fn ssr_error_to_http_error(err : SsrError) -> @core.HttpError {
  match err {
    SsrError::LoopbackDepthExceeded(max_depth~) =>
      @core.HttpError::Custom(
        status=508,
        code="LOOPBACK_DEPTH_EXCEEDED",
        message="SSR loopback recursion depth exceeded (max \{max_depth})",
        extensions=Some(
          Map([("max_depth", Json::number(max_depth.to_double()))]),
        ),
        loc=None,
      )
    SsrError::RenderTimeout(timeout_ms~) =>
      @core.HttpError::Custom(
        status=504,
        code="SSR_RENDER_TIMEOUT",
        message="SSR render timed out after \{timeout_ms}ms",
        extensions=Some(
          Map([("timeout_ms", Json::number(timeout_ms.to_double()))]),
        ),
        loc=None,
      )
    SsrError::MemoryLimitExceeded(limit_bytes~) =>
      @core.HttpError::Custom(
        status=503,
        code="SSR_MEMORY_LIMIT_EXCEEDED",
        message="SSR engine memory limit exceeded (\{limit_bytes} bytes)",
        extensions=None,
        loc=None,
      )
    SsrError::EngineUnavailable(msg) =>
      @core.HttpError::Custom(
        status=503,
        code="SSR_ENGINE_UNAVAILABLE",
        message=msg,
        extensions=None,
        loc=None,
      )
    SsrError::UpstreamFailure(msg) =>
      @core.HttpError::Custom(
        status=502,
        code="SSR_UPSTREAM_FAILURE",
        message=msg,
        extensions=None,
        loc=None,
      )
    SsrError::ScriptException(message~, stack~) => {
      let detail = match stack {
        Some(s) if !s.is_empty() => "\{message}\n\{s}"
        _ => message
      }
      @core.HttpError::InternalError(detail, loc=None)
    }
    SsrError::.. =>
      @core.HttpError::InternalError("SSR rendering failed", loc=None)
  }
}

///|
fn as_ssr_error(err : Error) -> SsrError {
  match err {
    SsrError::EngineUnavailable(m) => SsrError::EngineUnavailable(m)
    SsrError::RenderTimeout(timeout_ms~) => SsrError::RenderTimeout(timeout_ms~)
    SsrError::MemoryLimitExceeded(limit_bytes~) =>
      SsrError::MemoryLimitExceeded(limit_bytes~)
    SsrError::ScriptException(message~, stack~) =>
      SsrError::ScriptException(message~, stack~)
    SsrError::LoopbackDepthExceeded(max_depth~) =>
      SsrError::LoopbackDepthExceeded(max_depth~)
    SsrError::UpstreamFailure(m) => SsrError::UpstreamFailure(m)
    other => SsrError::UpstreamFailure("SSR error: \{other}")
  }
}

///|
async fn render_with_timeout(
  engine : &SsrEngine,
  req : @http.Request,
  ssr_ctx : SsrRenderContext,
  timeout_ms : Int32,
) -> @http.Response raise SsrError {
  if timeout_ms <= 0 {
    return engine.render(req, ssr_ctx)
  }
  let res = @async.with_timeout_opt(timeout_ms, () => {
    engine.render(req, ssr_ctx)
  }) catch {
    err => raise as_ssr_error(err)
  }
  match res {
    Some(resp) => resp
    None => raise SsrError::RenderTimeout(timeout_ms~)
  }
}

///|
async fn SsrBundle::serve_spa_shell(
  self : SsrBundle,
  ctx : @core.Context,
  req : @http.Request,
  shell_asset : String,
) -> @http.Response {
  if req.meth != @http.Method::Get && req.meth != @http.Method::Head {
    raise @core.HttpError::method_not_allowed([
      @http.Method::Get,
      @http.Method::Head,
    ])
  }
  let source = match self.assets {
    Some(s) => s
    None =>
      match ctx.get(asset_source_key) {
        Some(s) => s
        None =>
          raise @core.HttpError::not_found(
            "SPA shell asset '\{shell_asset}' unavailable: no AssetSource configured",
          )
      }
  }
  let norm = match @static.safe_normalize_path(shell_asset[:]) {
    Some(p) => p
    None =>
      raise @core.HttpError::bad_request(
        "invalid SPA shell asset path: \{shell_asset}",
      )
  }
  match source.load_asset(norm) {
    Some(asset) =>
      @static.serve_embedded_asset(
        req,
        asset,
        default_cache_control=Some("no-cache"),
        immutable_prefixes=self.options.static_options.immutable_prefixes,
        precompressed=self.options.static_options.precompressed,
      )
    None =>
      raise @core.HttpError::not_found("SPA shell asset not found: \{norm}")
  }
}

///|
async fn SsrBundle::handle_fallback(
  self : SsrBundle,
  ctx : @core.Context,
) -> @http.Response {
  let req = ctx.request()
  let norm_path = match @static.safe_normalize_path(req.url.path[:]) {
    Some(p) => p
    None =>
      raise @core.HttpError::bad_request(
        "invalid request path: \{req.url.path}",
      )
  }
  if is_api_path(norm_path, self.options.api_prefixes) {
    raise @core.HttpError::not_found(
      "route not found: \{req.meth.as_str()} \{norm_path}",
    )
  }
  let norm_url : @url.Url = { ..req.url, path: norm_path, }
  let (mode, vary_headers) = match_route_rule(norm_url, self.options)
  match mode {
    SsrRenderMode::Spa(shell_asset~) =>
      self.serve_spa_shell(ctx, req, shell_asset)
    SsrRenderMode::Dynamic => {
      let (ssr_ctx, loopback_cookies) = build_render_context(
        ctx,
        req,
        self.options.max_loopback_depth,
      )
      let resp = render_with_timeout(
        self.engine,
        req,
        ssr_ctx,
        self.options.render_timeout_ms,
      ) catch {
        err => raise ssr_error_to_http_error(err)
      }
      merge_loopback_cookies(resp, loopback_cookies)
    }
    SsrRenderMode::Prerender =>
      self.handle_prerender(ctx, req, norm_path, vary_headers) catch {
        err => raise ssr_error_to_http_error(err)
      }
    SsrRenderMode::Swr(ttl_secs~, stale_while_revalidate_secs~) =>
      self.handle_swr(
        ctx, req, norm_path, ttl_secs, stale_while_revalidate_secs, vary_headers,
      ) catch {
        err => raise ssr_error_to_http_error(err)
      }
    SsrRenderMode::.. => {
      let (ssr_ctx, loopback_cookies) = build_render_context(
        ctx,
        req,
        self.options.max_loopback_depth,
      )
      let resp = render_with_timeout(
        self.engine,
        req,
        ssr_ctx,
        self.options.render_timeout_ms,
      ) catch {
        err => raise ssr_error_to_http_error(err)
      }
      merge_loopback_cookies(resp, loopback_cookies)
    }
  }
}

///|
pub impl @core.CapabilityBundle for SsrBundle with fn meta(self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(
    name="ciallo-ssr",
    seed=self.engine.engine_name(),
  )
}

///|
pub impl @core.CapabilityBundle for SsrBundle with fn install(self, app) -> Unit raise @core.AppBuildError {
  let static_opts = self.options.static_options
  let api_prefixes = self.options.api_prefixes
  match self.assets {
    Some(source) =>
      ignore(
        app.on_request(ctx => {
          let req = ctx.request()
          if is_api_path(req.url.path, api_prefixes) {
            return None
          }
          @static.serve_static_request(req, source, options=static_opts)
        }),
      )
    None =>
      ignore(
        app.on_request(ctx => {
          match ctx.get(asset_source_key) {
            Some(source) => {
              let req = ctx.request()
              if is_api_path(req.url.path, api_prefixes) {
                return None
              }
              @static.serve_static_request(req, source, options=static_opts)
            }
            None => None
          }
        }),
      )
  }
  match self.lifecycle {
    Some(lc) => ignore(app.register_lifecycle(lc))
    None => ()
  }
  match self.health_check {
    Some(hc) => ignore(app.register_health_check(hc))
    None => ()
  }
  ignore(app.fallback(ctx => self.handle_fallback(ctx)))
}
