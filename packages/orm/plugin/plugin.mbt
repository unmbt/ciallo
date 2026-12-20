///|
/// 强类型数据库依赖注入键（供 CapabilityBundle 挂载并在 Handler 中 ctx.require(@orm_plugin.db_key) 获取）
pub let db_key : @runtime.ContextKey[@query.Db] = @runtime.ContextKey::ContextKey(
  "ciallo.orm.db",
  missing_status=500,
)

///|
/// 将 DataError 映射为标准 RFC 9457 (application/problem+json) HTTP 响应
pub fn map_data_error(
  err : @codec.DataError,
  trace_id? : String,
  instance? : String,
) -> @http.Response {
  let http_err = match err {
    @codec.DataError::NotFound(..) =>
      @core.HttpError::NotFound(err.summary(), loc=None)
    @codec.DataError::UniqueViolation(..) =>
      @core.HttpError::Custom(
        status=409,
        code="CONFLICT",
        message=err.summary(),
        extensions=None,
        loc=None,
      )
    @codec.DataError::OptimisticLockConflict(..) =>
      @core.HttpError::Custom(
        status=409,
        code="OPTIMISTIC_LOCK_CONFLICT",
        message=err.summary(),
        extensions=None,
        loc=None,
      )
    @codec.DataError::ForeignKeyViolation(..)
    | @codec.DataError::ConstraintViolation(..)
    | @codec.DataError::QueryRejected(_) =>
      @core.HttpError::BadRequest(err.summary(), loc=None)
    @codec.DataError::DecodeFailed(..) =>
      @core.HttpError::BadRequest(err.summary(), loc=None)
    @codec.DataError::AuthFailed(_) =>
      @core.HttpError::Unauthorized(err.summary(), loc=None)
    @codec.DataError::Timeout(..)
    | @codec.DataError::PoolExhausted(..)
    | @codec.DataError::ConnectionFailed(_) =>
      @core.HttpError::Custom(
        status=503,
        code="SERVICE_UNAVAILABLE",
        message=err.summary(),
        extensions=None,
        loc=None,
      )
    _ => @core.HttpError::InternalError(err.summary(), loc=None)
  }
  http_err.to_response(trace_id?, instance?)
}

///|
/// 开箱即用的 on_error 映射器，可直接注册到 app.on_error(data_error_mapper)
pub async fn data_error_mapper(
  ctx : @core.Context,
  err : Error,
) -> @http.Response? {
  @async.pause()
  let maybe_data : @codec.DataError? = match err {
    @codec.DataError::NotFound(entity~, detail~) =>
      Some(@codec.DataError::NotFound(entity~, detail~))
    @codec.DataError::UniqueViolation(constraint~, detail~) =>
      Some(@codec.DataError::UniqueViolation(constraint~, detail~))
    @codec.DataError::OptimisticLockConflict(entity~, expected_version~) =>
      Some(@codec.DataError::OptimisticLockConflict(entity~, expected_version~))
    @codec.DataError::ForeignKeyViolation(constraint~, detail~) =>
      Some(@codec.DataError::ForeignKeyViolation(constraint~, detail~))
    @codec.DataError::ConstraintViolation(constraint~, detail~) =>
      Some(@codec.DataError::ConstraintViolation(constraint~, detail~))
    @codec.DataError::QueryRejected(m) =>
      Some(@codec.DataError::QueryRejected(m))
    @codec.DataError::DecodeFailed(field~, message~) =>
      Some(@codec.DataError::DecodeFailed(field~, message~))
    @codec.DataError::AuthFailed(m) => Some(@codec.DataError::AuthFailed(m))
    @codec.DataError::Timeout(op~, elapsed_ms~) =>
      Some(@codec.DataError::Timeout(op~, elapsed_ms~))
    @codec.DataError::PoolExhausted(timeout_ms~) =>
      Some(@codec.DataError::PoolExhausted(timeout_ms~))
    @codec.DataError::ConnectionFailed(m) =>
      Some(@codec.DataError::ConnectionFailed(m))
    @codec.DataError::ProtocolError(m) =>
      Some(@codec.DataError::ProtocolError(m))
    @codec.DataError::TxAlreadyClosed => Some(@codec.DataError::TxAlreadyClosed)
    @codec.DataError::BackendError(code~, message~) =>
      Some(@codec.DataError::BackendError(code~, message~))
    _ => None
  }
  match maybe_data {
    Some(data_err) =>
      Some(
        map_data_error(
          data_err,
          trace_id=ctx.trace_id(),
          instance=ctx.request().url.path,
        ),
      )
    None => None
  }
}

///|
fn dialect_label(kind : @dialect.DialectKind) -> String {
  match kind {
    @dialect.DialectKind::Postgres => "postgres"
    @dialect.DialectKind::MySql => "mysql"
    @dialect.DialectKind::Sqlite => "sqlite"
  }
}

///|
/// Built-in readiness `HealthCheck` executing `SELECT 1` against a `@query.Db`,
/// recording the SQL dialect and elapsed duration in microseconds.
pub struct SqlHealthCheck {
  priv name : String
  priv db : @query.Db
}

///|
pub fn SqlHealthCheck::SqlHealthCheck(
  db : @query.Db,
  name~ : String = "ciallo-orm",
) -> SqlHealthCheck {
  { name, db, }
}

///|
pub impl @runtime.HealthCheck for SqlHealthCheck with fn check_name(self) -> String {
  self.name
}

///|
pub impl @runtime.HealthCheck for SqlHealthCheck with fn check(self) -> @runtime.HealthStatus {
  let dialect = dialect_label(self.db.dialect())
  let start = @async.now()
  let res : Result[Array[@orm_schema.SqlRow], @codec.DataError] = Ok(
    @query.raw_query(self.db, "SELECT 1"),
  ) catch {
    err => Err(err)
  }
  let elapsed = (@async.now() - start) * 1000L
  match res {
    Ok(_) =>
      {
        name: self.name,
        ok: true,
        detail: Some("SELECT 1 ok (\{dialect})"),
        elapsed_micros: elapsed,
      }
    Err(e) =>
      {
        name: self.name,
        ok: false,
        detail: Some("\{dialect}: \{e.summary()}"),
        elapsed_micros: elapsed,
      }
  }
}

///|
priv struct OrmLifecycle {
  name : String
  db : @query.Db?
  on_close : (async () -> Unit)?
}

///|
impl @runtime.Lifecycle for OrmLifecycle with fn lifecycle_name(self) -> String {
  self.name
}

///|
impl @runtime.Lifecycle for OrmLifecycle with fn on_start(_self) -> Unit {
  @async.pause()
}

///|
impl @runtime.Lifecycle for OrmLifecycle with fn run_background(self) -> Unit {
  match self.db {
    Some(d) => d.run_background()
    None => ()
  }
}

///|
impl @runtime.Lifecycle for OrmLifecycle with fn on_stop(self) -> Unit {
  @async.pause()
  match self.on_close {
    Some(cb) => cb()
    None => ()
  }
}

///|
/// Dual-mode ORM capability bundle supporting both:
/// - Singleton `Db` mode (Native SQLite / Postgres / Node / Bun): registers `app.provide(db_key, db)`,
///   `SELECT 1` readiness `HealthCheck`, `Lifecycle` background/close hooks, `data_error_mapper`,
///   and per-request `traceparent`/`route`/`actor_id` `QueryContext` enrichment before the handler.
/// - Per-request `Env`-bound `Db` mode (Cloudflare Workers D1): omits singleton provider/health/lifecycle,
///   registers `data_error_mapper`, seeds the Env binding into request locals during Stage 2, and enriches
///   the effective per-request `Db` (including route-level local overrides) with `traceparent`/`route`/`actor_id`.
pub struct OrmBundle {
  priv name : String
  priv seed : String?
  priv db : @query.Db?
  priv on_close : (async () -> Unit)?
  priv actor_id_extractor : ((@core.Context) -> String?)?
}

///|
pub fn OrmBundle::OrmBundle(
  db? : @query.Db,
  name~ : String = "ciallo-orm",
  seed? : String,
  on_close? : async () -> Unit,
  actor_id_extractor? : (@core.Context) -> String?,
) -> OrmBundle {
  { name, seed, db, on_close, actor_id_extractor, }
}

///|
pub impl @core.CapabilityBundle for OrmBundle with fn meta(self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name=self.name, seed?=self.seed)
}

///|
pub impl @core.CapabilityBundle for OrmBundle with fn install(self, app) -> Unit raise @core.AppBuildError {
  ignore(app.on_error(scope=@core.Scope::Global, data_error_mapper))
  match self.db {
    Some(singleton_db) => {
      ignore(app.provide(db_key, singleton_db))
      ignore(
        app.register_health_check(
          SqlHealthCheck::SqlHealthCheck(singleton_db, name=self.name)
          as &@runtime.HealthCheck,
        ),
      )
      ignore(
        app.register_lifecycle(
          (
            {
              name: self.name,
              db: Some(singleton_db),
              on_close: self.on_close,
            } : OrmLifecycle)
          as &@runtime.Lifecycle,
        ),
      )
    }
    None =>
      match self.on_close {
        Some(_) =>
          ignore(
            app.register_lifecycle(
              (
                { name: self.name, db: None, on_close: self.on_close, } :
                OrmLifecycle)
              as &@runtime.Lifecycle,
            ),
          )
        None => ()
      }
  }
  let singleton_db_opt = self.db
  let actor_extractor = self.actor_id_extractor
  // Per-request Env bindings (e.g. Cloudflare D1) must override the singleton
  // provider for the whole request, including route-level `before_handle` hooks.
  // Seed the binding into request locals during Stage 2 (before Stage 3 validation
  // and Stage 4 before_handle), while preserving any explicit request-local
  // override set by an earlier hook. `on_parse` propagates cleanly through
  // `guard_group` (including prefixless groups), unlike root-only `on_request`.
  ignore(
    app.on_parse(scope=@core.Scope::Global, ctx => {
      match ctx.get_local(db_key) {
        Some(_) => ()
        None =>
          match ctx.env().get_binding(db_key) {
            Some(d) => ctx.set(db_key, d)
            None => ()
          }
      }
    }),
  )
  // Enrich the effective per-request `Db` at the around stage (after all
  // `before_handle` hooks) so the seeded Env binding / singleton provider AND
  // explicit request-local overrides set by route hooks all receive
  // `traceparent` / `route` / `actor_id`.
  ignore(
    app.on_around(scope=@core.Scope::Global, (ctx, next) => {
      let maybe_db : @query.Db? = match ctx.get(db_key) {
        Some(d) => Some(d)
        None => singleton_db_opt
      }
      match maybe_db {
        Some(base_db) => {
          let base_ctx = base_db.default_context()
          let actor_id = match actor_extractor {
            Some(extract) =>
              match extract(ctx) {
                Some(a) => Some(a)
                None => base_ctx.actor_id
              }
            None => base_ctx.actor_id
          }
          let req_db = base_db.with_context({
            ..base_ctx,
            traceparent: Some(ctx.trace_ctx().to_traceparent()),
            route: Some(ctx.route_pattern().unwrap_or("<unmatched>")),
            actor_id,
          })
          ctx.set(db_key, req_db)
        }
        None => ()
      }
      next(ctx)
    }),
  )
}

///|
/// 一键 ORM 能力包（单例 DB 模式）：挂载 db_key Provider + SELECT 1 就绪探针 + Lifecycle + RFC 9457 DataError 映射
pub fn bundle(
  db : @query.Db,
  name~ : String = "ciallo-orm",
  seed? : String,
  on_close? : async () -> Unit,
  actor_id_extractor? : (@core.Context) -> String?,
) -> &@core.CapabilityBundle {
  OrmBundle::OrmBundle(db~, name~, seed?, on_close?, actor_id_extractor?)
  as &@core.CapabilityBundle
}

///|
/// 一键 ORM 能力包（请求级 Env 绑定模式，适用于 Cloudflare Workers D1）：
/// 不挂载单例 Provider / 探针 / Lifecycle，仅全局注册 RFC 9457 DataError 映射、Stage 2 Env 绑定播种与 around 阶段上下文注入
pub fn bundle_per_request(
  name~ : String = "ciallo-orm",
  seed? : String,
  actor_id_extractor? : (@core.Context) -> String?,
) -> &@core.CapabilityBundle {
  OrmBundle::OrmBundle(name~, seed?, actor_id_extractor?)
  as &@core.CapabilityBundle
}
