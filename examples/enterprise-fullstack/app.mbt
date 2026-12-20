///|
pub let db_key : @ciallo.ContextKey[@orm_query.Db] = @ciallo.ContextKey::ContextKey(
  "enterprise.db",
  missing_status=500,
)

///|
pub impl @orm_schema.FromRow for ProjectRecord with fn from_row(row) -> ProjectRecord raise @codec.DataError {
  {
    id: row.decode_by_name("id"),
    name: row.decode_by_name("name"),
    owner: row.decode_by_name("owner"),
    internal_audit_token: row.decode_by_name("internal_audit_token"),
  }
}

///|
pub async fn init_schema(db : @orm_query.Db) -> Unit raise @codec.DataError {
  ignore(
    @orm_query.raw_exec(
      db, "CREATE TABLE IF NOT EXISTS projects (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, owner TEXT NOT NULL, internal_audit_token TEXT NOT NULL)",
    ),
  )
}

///|
pub fn api_info() -> @ciallo.OpenApiInfo {
  @ciallo.OpenApiInfo::OpenApiInfo(
    title="Ciallo Enterprise Fullstack Reference API",
    version="1.0.0",
    description="Flagship reference combining #ciallo.schema, SQLite WAL ORM, Session+CSRF, Actuator, OTel, WebSocket, MCP, and SSR",
  )
}

///|
priv struct StaticShellSsrEngine {}

///|
impl @ssr.SsrEngine for StaticShellSsrEngine with fn engine_name(_self) -> String {
  "enterprise-shell-ssr"
}

///|
impl @ssr.SsrEngine for StaticShellSsrEngine with fn render(
  _self,
  req : @http.Request,
  _ctx : @ssr.SsrRenderContext,
) -> @http.Response raise @ssr.SsrError {
  let html = "<!doctype html><html><body><main data-app=\"enterprise\" data-path=\"\{req.url.path}\"><h1>Ciallo Enterprise Fullstack</h1></main></body></html>"
  let hdrs = @http.Headers::Headers()
  hdrs.set("content-type", "text/html; charset=utf-8")
  @http.Response::Response(
    status=200,
    headers=hdrs,
    body=@http.Body::Text(html),
  )
}

///|
pub fn build_api_subapp(
  db : @orm_query.Db,
) -> @ciallo.App raise @ciallo.AppBuildError {
  let api = @ciallo.App::App()
    .provide(db_key, db)
    .on_around(scope=@ciallo.Scope::Global, (ctx, next) => {
      let resp = next(ctx)
      let h = resp.headers.clone()
      h.set("x-around-pipeline", "active")
      { ..resp, headers: h, }
    })

  ignore(
    api.get_typed(
      "/projects",
      ctx => {
        let conn = ctx.state(db_key)
        let rows : Array[ProjectRecord] = conn.find_all(
          @orm_ast.SelectAst::SelectAst(from_table="projects"),
        )
        ProjectListResp::{ projects: rows, }
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="listProjects",
        summary="List all projects (sensitive internal_audit_token automatically stripped)",
        tags=["projects"],
      ),
    ),
  )

  ignore(
    api.post_typed(
      "/projects",
      status=201,
      (ctx, req : CreateProjectReq) => {
        let conn = ctx.state(db_key)
        let created : Array[ProjectRecord] = conn.transaction(tx => {
          tx.insert_returning(
            @orm_ast.InsertAst::InsertAst(
              table="projects",
              columns=["name", "owner", "internal_audit_token"],
              values=[
                [
                  @orm_schema.SqlValue::Text(req.name),
                  @orm_schema.SqlValue::Text(req.owner),
                  @orm_schema.SqlValue::Text("secret-audit-token-never-expose"),
                ],
              ],
              returning=["id", "name", "owner", "internal_audit_token"],
            ),
          )
        })
        if created.is_empty() {
          raise @ciallo.HttpError::internal("failed to create project")
        }
        created[0]
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="createProject",
        summary="Create a project inside an ORM transaction with RETURNING",
        tags=["projects"],
      ),
    ),
  )

  api
}

///|
pub fn build_enterprise_app(
  db : @orm_query.Db,
  session_secret~ : Bytes = b"0123456789abcdef0123456789abcdef",
  otel_transport~ : &@ciallo.HttpClient = @ciallo.MockHttpClient::MockHttpClient(_req => {
      @http.Response::empty(status=200)
    },
  ),
  clock~ : &@ciallo.Clock = @ciallo.SystemClock::SystemClock(),
) -> @ciallo.App raise @ciallo.AppBuildError {
  let api_v1 = build_api_subapp(db)
  let otel_exporter = @otel.OtlpBatchExporter::OtlpBatchExporter(
    resource=@otel.ResourceInfo::ResourceInfo(
      service_name="ciallo-enterprise-ref",
    ),
    http_client=otel_transport,
  )
  let session_opts = @security.SessionOptions::SessionOptions(
    keys=[@config.Secret::Secret(session_secret)],
    cookie_options=@http.CookieOptions::CookieOptions(
      path="/",
      http_only=true,
      secure=true,
      same_site=@http.SameSite::Lax,
    ),
  )

  let app = @ciallo.App::App(clock~)
    .use_bundle(@actuator.ActuatorBundle::ActuatorBundle())
    .use_bundle(@otel.OtelBundle::OtelBundle(exporter=otel_exporter, clock~))
    .use_bundle(@security.SessionBundle::SessionBundle(options=session_opts))
    .mount("/api/v1", api_v1)

  ignore(
    app.post(
      "/auth/login",
      ctx => {
        let sess = ctx.require(@security.session_key)
        sess.set("user", "alice")
        let sid = sess.regenerate()
        ctx.json_response(
          ToJson::to_json(SessionLoginResp::{
            authenticated: true,
            session_id: sid,
          }),
        )
      },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="loginSession",
        summary="Establish encrypted session cookie",
        tags=["auth"],
        response_schema=@schema.schema_ref_of((None : SessionLoginResp?)),
      ),
    ),
  )

  ignore(
    app.ws("/ws/events", (_ctx, peer) => {
      for ;; {
        match peer.recv() {
          Some(@http.WsMessage::Text(msg)) =>
            peer.send(@http.WsMessage::Text("event:\{msg}"))
          Some(_) => ()
          None => break
        }
      }
    }),
  )

  // Expose typed API routes as MCP tools on /mcp
  let mcp_server = @mcp.McpServer::from_app(app, info=api_info())
  ignore(
    @mcp_http.mount_http(
      mcp_server,
      app,
      path="/mcp",
      options=@mcp_http.McpHttpOptions::McpHttpOptions(allow_any_origin=true),
    ),
  )

  app.use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine=StaticShellSsrEngine::{ },
      options=@ssr.SsrOptions::SsrOptions(route_rules=[
        @ssr.SsrRouteRule::dynamic("/"),
      ]),
    ),
  )
}
