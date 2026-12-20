///|
fn[Resp : ToJson + @schema.Schema] build_typed_response(
  ctx : Context,
  dto : Resp,
  default_status : Int32,
) -> @http.Response {
  let resp_id = @schema.Schema::schema_id((None : Resp?))
  if resp_id == Some("ciallo.NoContent") {
    return @http.Response::Response(
      status=204,
      headers=@http.Headers::Headers(),
      body=@http.Body::Empty,
      normalized=true,
    )
  }
  let fast_normalized = !@schema.Schema::contains_dynamic_or_sensitive(
    (None : Resp?),
  )
  ctx.finalize_json_ast_response(
    ToJson::to_json(dto),
    default_status,
    fast_normalized,
  )
}

///|
fn[Resp : @schema.Schema] enrich_resp_options(
  _proxy : Resp?,
  options : RouteOptions,
  status : Int32?,
) -> (RouteOptions, Int32) {
  let resp_schema = @schema.Schema::schema_ref((None : Resp?))
  let is_no_content = @schema.Schema::schema_id((None : Resp?)) ==
    Some("ciallo.NoContent")
  let eff_status = match status {
    Some(s) => s
    None =>
      match options.status {
        Some(s) => s
        None => if is_no_content { 204 } else { 200 }
      }
  }
  let resp_kind = if is_no_content {
    @openapi.ResponseKind::Empty
  } else {
    @openapi.ResponseKind::Json(resp_schema)
  }
  let enriched : RouteOptions = {
    ..options,
    status: Some(eff_status),
    response_schema: Some(resp_schema),
    response_kind: Some(resp_kind),
  }
  (enriched, eff_status)
}

///|
pub fn[Resp : ToJson + @schema.Schema] App::get_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> Resp,
) -> App raise AppBuildError {
  let (enriched, eff_status) = enrich_resp_options(
    (None : Resp?),
    options,
    status,
  )
  self.route(@http.Method::Get, path, options=enriched, ctx => {
    let dto = handler(ctx)
    build_typed_response(ctx, dto, eff_status)
  })
}

///|
fn[Req : FromJson + @schema.Schema, Resp : ToJson + @schema.Schema] App::body_typed_route(
  self : App,
  meth : @http.Method,
  path : StringView,
  status : Int32?,
  options : RouteOptions,
  handler : async (Context, Req) -> Resp,
) -> App raise AppBuildError {
  let (enriched_resp, eff_status) = enrich_resp_options(
    (None : Resp?),
    options,
    status,
  )
  let is_no_content_req = @schema.Schema::schema_id((None : Req?)) ==
    Some("ciallo.NoContent")
  let enriched : RouteOptions = if is_no_content_req {
    { ..enriched_resp, body_schema: None, }
  } else {
    let req_schema = @schema.Schema::schema_ref((None : Req?))
    { ..enriched_resp, body_schema: Some(req_schema), }
  }
  self.route(meth, path, options=enriched, ctx => {
    let req_body : Req = if is_no_content_req {
      @json.from_json(Json::null()) catch {
        _ =>
          raise HttpError::InternalError(
            "failed to decode NoContent request sentinel",
            loc=None,
          )
      }
    } else {
      ctx.json_as()
    }
    let dto = handler(ctx, req_body)
    build_typed_response(ctx, dto, eff_status)
  })
}

///|
pub fn[Req : FromJson + @schema.Schema, Resp : ToJson + @schema.Schema] App::post_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> Resp,
) -> App raise AppBuildError {
  self.body_typed_route(@http.Method::Post, path, status, options, handler)
}

///|
pub fn[Req : FromJson + @schema.Schema, Resp : ToJson + @schema.Schema] App::put_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> Resp,
) -> App raise AppBuildError {
  self.body_typed_route(@http.Method::Put, path, status, options, handler)
}

///|
pub fn[Req : FromJson + @schema.Schema, Resp : ToJson + @schema.Schema] App::patch_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> Resp,
) -> App raise AppBuildError {
  self.body_typed_route(@http.Method::Patch, path, status, options, handler)
}

///|
pub fn[Resp : ToJson + @schema.Schema] App::delete_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> Resp,
) -> App raise AppBuildError {
  let (enriched, eff_status) = enrich_resp_options(
    (None : Resp?),
    options,
    status,
  )
  self.route(@http.Method::Delete, path, options=enriched, ctx => {
    let dto = handler(ctx)
    build_typed_response(ctx, dto, eff_status)
  })
}

///|
/// Registers a typed `DELETE` route accepting an optional JSON body (`Req?`), exporting
/// `requestBody.required = false` to OpenAPI 3.1 while still validating the body at Stage 3
/// before `before_handle` hooks run.
pub fn[Req : FromJson + @schema.Schema, Resp : ToJson + @schema.Schema] App::delete_typed_opt_body(
  self : App,
  path : StringView,
  status? : Int32,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req?) -> Resp,
) -> App raise AppBuildError {
  let (resp_enriched, eff_status) = enrich_resp_options(
    (None : Resp?),
    options,
    status,
  )
  let enriched : RouteOptions = {
    ..resp_enriched,
    body_schema: Some(@schema.Schema::schema_ref((None : Req?))),
    request_body: Some(
      @openapi.RequestBodySpec::Json(
        schema=@schema.Schema::schema_ref((None : Req?)),
        required=false,
      ),
    ),
  }
  self.route(@http.Method::Delete, path, options=enriched, ctx => {
    let req_opt : Req? = ctx.json_as_opt()
    let dto = handler(ctx, req_opt)
    build_typed_response(ctx, dto, eff_status)
  })
}

///|
fn[Req : FromJson + @schema.Schema] App::body_no_content_route(
  self : App,
  meth : @http.Method,
  path : StringView,
  options : RouteOptions,
  handler : async (Context, Req) -> Unit,
) -> App raise AppBuildError {
  let is_no_content_req = @schema.Schema::schema_id((None : Req?)) ==
    Some("ciallo.NoContent")
  let enriched : RouteOptions = {
    ..options,
    status: Some(204),
    body_schema: if is_no_content_req {
      None
    } else {
      Some(@schema.Schema::schema_ref((None : Req?)))
    },
    response_schema: None,
    response_kind: Some(@openapi.ResponseKind::Empty),
  }
  self.route(meth, path, options=enriched, ctx => {
    let req_body : Req = if is_no_content_req {
      @json.from_json(Json::null()) catch {
        _ =>
          raise HttpError::InternalError(
            "failed to decode NoContent request sentinel",
            loc=None,
          )
      }
    } else {
      ctx.json_as()
    }
    handler(ctx, req_body)
    ctx.no_content()
  })
}

///|
fn App::unit_no_content_route(
  self : App,
  meth : @http.Method,
  path : StringView,
  options : RouteOptions,
  handler : async (Context) -> Unit,
) -> App raise AppBuildError {
  let enriched : RouteOptions = {
    ..options,
    status: Some(204),
    body_schema: None,
    response_schema: None,
    response_kind: Some(@openapi.ResponseKind::Empty),
  }
  self.route(meth, path, options=enriched, ctx => {
    handler(ctx)
    ctx.no_content()
  })
}

///|
/// Registers a typed `POST` route with a required JSON body returning `204 No Content`
/// with `ResponseKind::Empty` and automatically exporting `Req`'s schema to OpenAPI.
pub fn[Req : FromJson + @schema.Schema] App::post_no_content_typed(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> Unit,
) -> App raise AppBuildError {
  self.body_no_content_route(@http.Method::Post, path, options, handler)
}

///|
/// Registers a typed `PUT` route with a required JSON body returning `204 No Content`
/// with `ResponseKind::Empty` and automatically exporting `Req`'s schema to OpenAPI.
pub fn[Req : FromJson + @schema.Schema] App::put_no_content_typed(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> Unit,
) -> App raise AppBuildError {
  self.body_no_content_route(@http.Method::Put, path, options, handler)
}

///|
/// Registers a typed `PATCH` route with a required JSON body returning `204 No Content`
/// with `ResponseKind::Empty` and automatically exporting `Req`'s schema to OpenAPI.
pub fn[Req : FromJson + @schema.Schema] App::patch_no_content_typed(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> Unit,
) -> App raise AppBuildError {
  self.body_no_content_route(@http.Method::Patch, path, options, handler)
}

///|
/// Registers a bodyless `POST` route returning `204 No Content` with `ResponseKind::Empty`.
pub fn App::post_no_content(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> Unit,
) -> App raise AppBuildError {
  self.unit_no_content_route(@http.Method::Post, path, options, handler)
}

///|
/// Registers a bodyless `PUT` route returning `204 No Content` with `ResponseKind::Empty`.
pub fn App::put_no_content(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> Unit,
) -> App raise AppBuildError {
  self.unit_no_content_route(@http.Method::Put, path, options, handler)
}

///|
/// Registers a bodyless `PATCH` route returning `204 No Content` with `ResponseKind::Empty`.
pub fn App::patch_no_content(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> Unit,
) -> App raise AppBuildError {
  self.unit_no_content_route(@http.Method::Patch, path, options, handler)
}

///|
/// Registers a bodyless `DELETE` route returning `204 No Content` with `ResponseKind::Empty`.
pub fn App::delete_no_content(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> Unit,
) -> App raise AppBuildError {
  self.unit_no_content_route(@http.Method::Delete, path, options, handler)
}

///|
/// Registers a `DELETE` route returning `204 No Content` with an optional typed JSON body (`Req?`),
/// exporting `requestBody.required = false` to OpenAPI 3.1 while validating present bodies at Stage 3.
pub fn[Req : FromJson + @schema.Schema] App::delete_no_content_opt_body(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req?) -> Unit,
) -> App raise AppBuildError {
  let enriched : RouteOptions = {
    ..options,
    status: Some(204),
    body_schema: Some(@schema.Schema::schema_ref((None : Req?))),
    request_body: Some(
      @openapi.RequestBodySpec::Json(
        schema=@schema.Schema::schema_ref((None : Req?)),
        required=false,
      ),
    ),
    response_schema: None,
    response_kind: Some(@openapi.ResponseKind::Empty),
  }
  self.route(@http.Method::Delete, path, options=enriched, ctx => {
    let req_opt : Req? = ctx.json_as_opt()
    handler(ctx, req_opt)
    ctx.no_content()
  })
}

///|
pub fn[Frame : ToJson + @schema.Schema] App::get_sse_typed(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> async () -> @http.TypedSseEvent[Frame]?,
) -> App raise AppBuildError {
  let frame_schema = @schema.Schema::schema_ref((None : Frame?))
  let needs_norm = @schema.Schema::contains_dynamic_or_sensitive(
    (None : Frame?),
  )
  let compiled_frame = if needs_norm {
    Some(@schema.CompiledSchema::compile(frame_schema))
  } else {
    None
  }
  let enriched : RouteOptions = {
    ..options,
    status: Some(200),
    response_kind: Some(
      @openapi.ResponseKind::Sse(data_schema=frame_schema, event_schemas=None),
    ),
  }
  self.route(@http.Method::Get, path, options=enriched, ctx => {
    let next_typed = handler(ctx)
    ctx.sse_events(() => {
      match next_typed() {
        Some(ev) => {
          let raw_json = ToJson::to_json(ev.data)
          let safe_json = match compiled_frame {
            Some(compiled) => compiled.normalize(raw_json)
            None => raw_json
          }
          Some(
            @http.SseEvent::SseEvent(
              data=safe_json.stringify(),
              id?=ev.id,
              event?=ev.event,
              retry_ms?=ev.retry_ms,
            ),
          )
        }
        None => None
      }
    })
  })
}

///|
pub fn[Req : FromJson + @schema.Schema, Frame : ToJson + @schema.Schema] App::post_sse_typed(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> async () -> @http.TypedSseEvent[Frame]?,
) -> App raise AppBuildError {
  let req_schema = @schema.Schema::schema_ref((None : Req?))
  let frame_schema = @schema.Schema::schema_ref((None : Frame?))
  let needs_norm = @schema.Schema::contains_dynamic_or_sensitive(
    (None : Frame?),
  )
  let compiled_frame = if needs_norm {
    Some(@schema.CompiledSchema::compile(frame_schema))
  } else {
    None
  }
  let enriched : RouteOptions = {
    ..options,
    status: Some(200),
    body_schema: Some(req_schema),
    response_kind: Some(
      @openapi.ResponseKind::Sse(data_schema=frame_schema, event_schemas=None),
    ),
  }
  self.route(@http.Method::Post, path, options=enriched, ctx => {
    let req_body : Req = ctx.json_as()
    let next_typed = handler(ctx, req_body)
    ctx.sse_events(() => {
      match next_typed() {
        Some(ev) => {
          let raw_json = ToJson::to_json(ev.data)
          let safe_json = match compiled_frame {
            Some(compiled) => compiled.normalize(raw_json)
            None => raw_json
          }
          Some(
            @http.SseEvent::SseEvent(
              data=safe_json.stringify(),
              id?=ev.id,
              event?=ev.event,
              retry_ms?=ev.retry_ms,
            ),
          )
        }
        None => None
      }
    })
  })
}

///|
pub fn[Item : ToJson + @schema.Schema] App::get_ndjson_typed(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> async () -> Item?,
) -> App raise AppBuildError {
  let item_schema = @schema.Schema::schema_ref((None : Item?))
  let needs_norm = @schema.Schema::contains_dynamic_or_sensitive((None : Item?))
  let compiled_item = if needs_norm {
    Some(@schema.CompiledSchema::compile(item_schema))
  } else {
    None
  }
  let enriched : RouteOptions = {
    ..options,
    status: Some(200),
    response_kind: Some(@openapi.ResponseKind::Ndjson(item_schema~)),
  }
  self.route(@http.Method::Get, path, options=enriched, ctx => {
    let next_item = handler(ctx)
    ctx.ndjson(() => {
      match next_item() {
        Some(item) => {
          let raw_json = ToJson::to_json(item)
          match compiled_item {
            Some(compiled) => Some(compiled.normalize(raw_json))
            None => Some(raw_json)
          }
        }
        None => None
      }
    })
  })
}

///|
pub fn[Req : FromJson + @schema.Schema, Item : ToJson + @schema.Schema] App::post_ndjson_typed(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> async () -> Item?,
) -> App raise AppBuildError {
  let req_schema = @schema.Schema::schema_ref((None : Req?))
  let item_schema = @schema.Schema::schema_ref((None : Item?))
  let needs_norm = @schema.Schema::contains_dynamic_or_sensitive((None : Item?))
  let compiled_item = if needs_norm {
    Some(@schema.CompiledSchema::compile(item_schema))
  } else {
    None
  }
  let enriched : RouteOptions = {
    ..options,
    status: Some(200),
    body_schema: Some(req_schema),
    response_kind: Some(@openapi.ResponseKind::Ndjson(item_schema~)),
  }
  self.route(@http.Method::Post, path, options=enriched, ctx => {
    let req_body : Req = ctx.json_as()
    let next_item = handler(ctx, req_body)
    ctx.ndjson(() => {
      match next_item() {
        Some(item) => {
          let raw_json = ToJson::to_json(item)
          match compiled_item {
            Some(compiled) => Some(compiled.normalize(raw_json))
            None => Some(raw_json)
          }
        }
        None => None
      }
    })
  })
}

///|
fn App::collect_openapi_operations(
  self : App,
  prefix : String,
  ops : Array[@openapi.OperationSpec],
) -> Unit {
  for entry in self.routes {
    let opt = entry.options
    if opt.hide_from_openapi {
      continue
    }
    let full_path = if prefix.is_empty() {
      entry.path
    } else {
      join_prefix(prefix, entry.path)
    }
    let responses : Array[@openapi.ResponseSpec] = []
    let status = match opt.status {
      Some(s) => s
      None =>
        match opt.response_kind {
          Some(@openapi.ResponseKind::Empty) => 204
          _ => 200
        }
    }
    let kind = match opt.response_kind {
      Some(k) => k
      None =>
        match opt.response_schema {
          Some(s) => @openapi.ResponseKind::Json(s)
          None => @openapi.ResponseKind::Json(@schema.SchemaNode::Any)
        }
    }
    let desc = @http.status_reason(status)
    responses.push(
      @openapi.ResponseSpec::ResponseSpec(
        status~,
        description=if desc.is_empty() { "Success" } else { desc },
        kind~,
      ),
    )
    for err_resp in opt.error_responses {
      responses.push(err_resp)
    }
    ops.push(
      @openapi.OperationSpec::OperationSpec(
        meth=entry.meth,
        path=full_path,
        operation_id?=opt.operation_id,
        summary?=opt.summary,
        description?=opt.description,
        tags=opt.tags,
        deprecated=opt.deprecated,
        params_schema?=opt.params_schema,
        query_schema?=opt.query_schema,
        body_schema?=opt.body_schema,
        request_body?=opt.request_body,
        responses~,
        security=opt.security,
      ),
    )
  }
  for m in self.mounts {
    let child_prefix = if prefix.is_empty() {
      m.prefix
    } else {
      join_prefix(prefix, m.prefix)
    }
    m.child.collect_openapi_operations(child_prefix, ops)
  }
}

///|
pub fn App::openapi_document(
  self : App,
  info : @openapi.OpenApiInfo,
) -> @openapi.OpenApiDocument raise AppBuildError {
  let ops : Array[@openapi.OperationSpec] = []
  self.collect_openapi_operations("", ops)
  @openapi.build_document(info, ops) catch {
    @openapi.OpenApiError::DuplicateOperationId(
      operation_id~,
      first_route~,
      second_route~,
    ) =>
      raise AppBuildError::DuplicateOperationId(
        operation_id~,
        routes=(first_route, second_route),
      )
    @openapi.OpenApiError::.. as error => raise AppBuildError::OpenApi(error~)
  }
}
