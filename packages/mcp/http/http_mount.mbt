///|
pub using @mcp_protocol {
  type HttpResponseMode,
  type LegacyHttpMode,
  type McpHttpOptions,
}

///|
using @mcp_protocol {
  type McpEra,
  type McpProtocolError,
  type McpTransport,
  carries_valid_modern_envelope_claim,
  envelope_claim_version,
  err_internal_error,
  err_invalid_params,
  err_invalid_request,
  err_parse_error,
  err_resource_not_found,
  err_server_overloaded,
  extract_params_meta,
  has_envelope_claim,
  honored_subscription_filter,
  is_json_content_type_header,
  is_modern_protocol_version,
  is_supported_legacy_version,
  is_supported_modern_version,
  make_subscription_ack,
  make_subscription_close_result,
  make_subscription_event_notification,
  meta_key_client_capabilities,
  meta_key_protocol_version,
  modern_protocol_versions,
  parse_subscription_filter,
  strip_http_ows,
  subscription_filter_accepts,
  supported_protocol_versions,
  validate_envelope_meta,
  validate_host_header,
  validate_mcp_param_headers_compiled,
  validate_origin_header,
  validate_standard_headers_2026,
}

///|
using @ciallo_mcp {type McpDispatchResult, type McpServer}

///|
fn jsonrpc_err(id : Json, code : Int32, message : String, data? : Json) -> Json {
  let err_obj : Map[String, Json] = Map([
    ("code", Json::number(code.to_double())),
    ("message", Json::string(message)),
  ])
  match data {
    Some(d) => err_obj["data"] = d
    None => ()
  }
  Json::object(
    Map([
      ("jsonrpc", Json::string("2.0")),
      ("id", id),
      ("error", Json::object(err_obj)),
    ]),
  )
}

///|
fn jsonrpc_from_protocol_error(id : Json, err : McpProtocolError) -> Json {
  match err {
    ProtocolError(code~, message~, data~) => {
      let wire_code = if code == err_resource_not_found {
        err_invalid_params
      } else {
        code
      }
      jsonrpc_err(id, wire_code, message, data?)
    }
    McpProtocolError::.. =>
      jsonrpc_err(id, err_internal_error, "Protocol error")
  }
}

///|
fn is_valid_jsonrpc_id(v : Json) -> Bool {
  match v {
    String(_) => true
    Number(n, ..) =>
      if n.is_nan() ||
        n.is_inf() ||
        n >= 9223372036854775808.0 ||
        n < -9223372036854775808.0 ||
        n.abs() > 9007199254740991.0 {
        false
      } else {
        n.to_int64().to_double() == n
      }
    _ => false
  }
}

///|
fn is_jsonrpc_request_msg(v : Json) -> Bool {
  match v {
    Object(m) =>
      m.get("jsonrpc") == Some(Json::string("2.0")) &&
      (match m.get("method") {
        Some(String(_)) => true
        _ => false
      }) &&
      (match m.get("id") {
        Some(id) => is_valid_jsonrpc_id(id)
        None => false
      })
    _ => false
  }
}

///|
fn is_jsonrpc_notification_msg(v : Json) -> Bool {
  match v {
    Object(m) =>
      m.get("jsonrpc") == Some(Json::string("2.0")) &&
      (match m.get("method") {
        Some(String(_)) => true
        _ => false
      }) &&
      m.get("id") is None
    _ => false
  }
}

///|
fn is_jsonrpc_response_msg(v : Json) -> Bool {
  match v {
    Object(m) =>
      m.get("jsonrpc") == Some(Json::string("2.0")) &&
      m.get("method") is None &&
      m.contains("id") &&
      (m.contains("result") || m.contains("error"))
    _ => false
  }
}

///|
/// Echoes the request's `id` when `body` is a single JSON-RPC request with a string/number id,
/// or `Json::null()` otherwise (matching `createMcpHandler.ts` `echoableRequestId`).
fn echoable_request_id(body : Json) -> Json {
  match body {
    Object(m) =>
      match (m.get("method"), m.get("id")) {
        (Some(String(_)), Some(id)) if is_valid_jsonrpc_id(id) => id
        _ => Json::null()
      }
    _ => Json::null()
  }
}

///|
fn jsonrpc_http_error_response(
  http_status : Int32,
  code : Int32,
  message : String,
  data? : Json,
  id~ : Json = Json::null(),
) -> @whttp.Response {
  let headers = @whttp.Headers::Headers()
  if http_status == 405 {
    headers.set("allow", "POST")
  }
  @whttp.Response::json(
    jsonrpc_err(id, code, message, data?),
    status=http_status,
    headers~,
  )
}

///|
fn protocol_error_http_response(
  http_status : Int32,
  err : McpProtocolError,
  id~ : Json = Json::null(),
) -> @whttp.Response {
  @whttp.Response::json(
    jsonrpc_from_protocol_error(id, err),
    status=http_status,
  )
}

///|
priv enum LegacyRouteReason {
  Initialize
  NoClaim
  Notification
  Batch
  ResponseMsg
}

///|
priv enum InboundHttpOutcome {
  ModernRequest(message~ : Json, claimed_version~ : String)
  ModernNotification(message~ : Json, claimed_version~ : String)
  Legacy(reason~ : LegacyRouteReason, requested_version~ : String?)
  Reject(http_status~ : Int32, err~ : McpProtocolError, id~ : Json)
}

///|
fn extract_msg_params(msg : Json) -> Map[String, Json]? {
  match msg {
    Object(m) =>
      match m.get("params") {
        Some(Object(p)) => Some(p)
        _ => None
      }
    _ => None
  }
}

///|
/// Classifies a parsed JSON POST body + standard headers per official MCP 2026-07-28
/// `classifyInboundRequest` (body-primary era classification, batch element-wise rules,
/// `initialize` precedence, and header/body cross-checks).
fn classify_inbound_http_post(
  body : Json,
  headers : @whttp.Headers,
) -> InboundHttpOutcome {
  let header_ver = headers.get("mcp-protocol-version").map(strip_http_ows)
  let header_meth = headers.get("mcp-method").map(strip_http_ows)
  let header_names_modern = match header_ver {
    Some(hv) => is_modern_protocol_version(hv)
    None => false
  }
  let echo_id = echoable_request_id(body)

  // 1. JSON-RPC Batch array: element-wise classification
  match body {
    Array(items) => {
      if items.is_empty() {
        return Reject(
          http_status=400,
          err=McpProtocolError::ProtocolError(
            code=err_invalid_request,
            message="Bad Request: empty JSON-RPC batch",
            data=None,
          ),
          id=Json::null(),
        )
      }
      for item in items {
        let p = extract_msg_params(item)
        if has_envelope_claim(p) {
          return Reject(
            http_status=400,
            err=McpProtocolError::ProtocolError(
              code=err_invalid_request,
              message="Bad Request: JSON-RPC batches may not contain requests for protocol revision 2026-07-28 or later",
              data=None,
            ),
            id=Json::null(),
          )
        }
        if !(is_jsonrpc_request_msg(item) ||
          is_jsonrpc_notification_msg(item) ||
          is_jsonrpc_response_msg(item)) {
          return Reject(
            http_status=400,
            err=McpProtocolError::ProtocolError(
              code=err_invalid_request,
              message="Bad Request: JSON-RPC batch contains an invalid message",
              data=None,
            ),
            id=Json::null(),
          )
        }
      }
      return Legacy(
        reason=LegacyRouteReason::Batch,
        requested_version=header_ver,
      )
    }
    _ => ()
  }

  // 2. Posted JSON-RPC response (2025 session traffic)
  if is_jsonrpc_response_msg(body) {
    return Legacy(
      reason=LegacyRouteReason::ResponseMsg,
      requested_version=header_ver,
    )
  }

  // 3. Single JSON-RPC Request
  if is_jsonrpc_request_msg(body) {
    let meth = match body {
      Object(m) =>
        match m.get("method") {
          Some(String(s)) => s
          _ => ""
        }
      _ => ""
    }
    let params_opt = extract_msg_params(body)

    // `initialize` is legacy handshake by definition unless carrying a valid modern envelope claim
    if meth == "initialize" && !carries_valid_modern_envelope_claim(params_opt) {
      if header_names_modern {
        let hv = header_ver.unwrap_or("")
        return Reject(
          http_status=400,
          err=McpProtocolError::header_mismatch(
            "an initialize request (legacy handshake) was sent with a modern MCP-Protocol-Version header",
            header=hv,
            body="initialize",
          ),
          id=echo_id,
        )
      }
      let req_ver : String? = match params_opt {
        Some(p) =>
          match p.get("protocolVersion") {
            Some(String(v)) => Some(v)
            _ => None
          }
        None => None
      }
      return Legacy(
        reason=LegacyRouteReason::Initialize,
        requested_version=req_ver,
      )
    }

    if has_envelope_claim(params_opt) {
      let meta = extract_params_meta(params_opt).unwrap_or(Map([]))
      match validate_envelope_meta(meta) {
        Some((bad_key, prob)) =>
          return Reject(
            http_status=400,
            err=McpProtocolError::invalid_params(
              "Invalid _meta envelope for protocol revision 2026-07-28: \{bad_key}: \{prob}",
              data=Json::object(
                Map([
                  (
                    "envelope",
                    Json::object(
                      Map([
                        ("key", Json::string(bad_key)),
                        ("problem", Json::string(prob)),
                      ]),
                    ),
                  ),
                ]),
              ),
            ),
            id=echo_id,
          )
        None => ()
      }
      let claimed = envelope_claim_version(params_opt).unwrap_or("")
      match header_ver {
        Some(hv) if hv != claimed =>
          return Reject(
            http_status=400,
            err=McpProtocolError::header_mismatch(
              "the body envelope names protocol version \{claimed} but the MCP-Protocol-Version header names \{hv}",
              header=hv,
              body=claimed,
            ),
            id=echo_id,
          )
        _ => ()
      }
      match header_meth {
        Some(hm) if hm != meth =>
          return Reject(
            http_status=400,
            err=McpProtocolError::header_mismatch(
              "the body names method \{meth} but the Mcp-Method header names \{hm}",
              header=hm,
              body=meth,
            ),
            id=echo_id,
          )
        _ => ()
      }
      return ModernRequest(message=body, claimed_version=claimed)
    }

    // No envelope claim: if header names modern, reject -32602 (never fall back to legacy!)
    if header_names_modern {
      let hv = header_ver.unwrap_or("")
      let missing : Array[String] = match extract_params_meta(params_opt) {
        None => ["_meta"]
        Some(m) => {
          let miss : Array[String] = []
          if !m.contains(meta_key_protocol_version) {
            miss.push(meta_key_protocol_version)
          }
          if !m.contains(meta_key_client_capabilities) {
            miss.push(meta_key_client_capabilities)
          }
          if miss.is_empty() {
            [meta_key_protocol_version]
          } else {
            miss
          }
        }
      }
      let missing_joined = missing.join(", ")
      return Reject(
        http_status=400,
        err=McpProtocolError::invalid_params(
          "Invalid params: the MCP-Protocol-Version header names protocol revision \{hv}, but the request is missing the required per-request envelope key(s): \{missing_joined}",
          data=Json::object(
            Map([
              (
                "envelope",
                Json::object(
                  Map([
                    ("missing", Json::array(missing.map(k => Json::string(k)))),
                  ]),
                ),
              ),
            ]),
          ),
        ),
        id=echo_id,
      )
    }

    return Legacy(
      reason=LegacyRouteReason::NoClaim,
      requested_version=header_ver,
    )
  }

  // 4. Single JSON-RPC Notification
  if is_jsonrpc_notification_msg(body) {
    let meth = match body {
      Object(m) =>
        match m.get("method") {
          Some(String(s)) => s
          _ => ""
        }
      _ => ""
    }
    let params_opt = extract_msg_params(body)
    if has_envelope_claim(params_opt) {
      let claimed = match envelope_claim_version(params_opt) {
        Some(v) if !v.is_empty() => v
        _ =>
          return Reject(
            http_status=400,
            err=McpProtocolError::invalid_params(
              "Invalid _meta envelope for protocol revision 2026-07-28: \{meta_key_protocol_version}: expected a protocol version string",
              data=Json::object(
                Map([
                  (
                    "envelope",
                    Json::object(
                      Map([
                        ("key", Json::string(meta_key_protocol_version)),
                        (
                          "problem",
                          Json::string("expected a protocol version string"),
                        ),
                      ]),
                    ),
                  ),
                ]),
              ),
            ),
            id=Json::null(),
          )
      }
      match header_ver {
        Some(hv) if hv != claimed =>
          return Reject(
            http_status=400,
            err=McpProtocolError::header_mismatch(
              "the notification envelope names protocol version \{claimed} but the MCP-Protocol-Version header names \{hv}",
              header=hv,
              body=claimed,
            ),
            id=Json::null(),
          )
        _ => ()
      }
      if is_modern_protocol_version(claimed) {
        match header_meth {
          Some(hm) if hm != meth =>
            return Reject(
              http_status=400,
              err=McpProtocolError::header_mismatch(
                "the notification body names method \{meth} but the Mcp-Method header names \{hm}",
                header=hm,
                body=meth,
              ),
              id=Json::null(),
            )
          _ => ()
        }
      }
      return ModernNotification(message=body, claimed_version=claimed)
    }
    if header_names_modern {
      let hv = header_ver.unwrap_or("")
      match header_meth {
        Some(hm) if hm != meth =>
          return Reject(
            http_status=400,
            err=McpProtocolError::header_mismatch(
              "the notification body names method \{meth} but the Mcp-Method header names \{hm}",
              header=hm,
              body=meth,
            ),
            id=Json::null(),
          )
        _ => ()
      }
      return ModernNotification(message=body, claimed_version=hv)
    }
    return Legacy(
      reason=LegacyRouteReason::Notification,
      requested_version=header_ver,
    )
  }

  // 5. Invalid JSON-RPC body
  Reject(
    http_status=400,
    err=McpProtocolError::ProtocolError(
      code=err_invalid_request,
      message="Bad Request: the request body is not a valid JSON-RPC message",
      data=None,
    ),
    id=Json::null(),
  )
}

///|
fn encode_sse_json_frame(msg : Json) -> Bytes {
  @whttp.SseEvent::SseEvent(event="message", data=msg.stringify()).encode()
}

///|
priv enum SubStreamItem {
  Chunk(Bytes)
  End
}

///|
/// Opens an SEP-1865 HTTP SSE stream for a modern `subscriptions/listen` request
/// (matching `@modelcontextprotocol/server` `createListenRouter`).
fn serve_http_subscription(
  server : McpServer,
  id : Json,
  params_opt : Map[String, Json]?,
  protocol_version : String,
  keep_alive_ms : Int32,
) -> @whttp.Response {
  let base_headers = @whttp.Headers::Headers(entries=[
    ("mcp-protocol-version", protocol_version),
  ])
  if server.open_subscription_count() >= server.max_subscriptions() {
    return @whttp.Response::json(
      jsonrpc_err(id, err_internal_error, "Subscription limit reached"),
      status=200,
      headers=base_headers,
    )
  }
  let requested = parse_subscription_filter(params_opt) catch {
    perr =>
      return @whttp.Response::json(
        jsonrpc_from_protocol_error(id, perr),
        status=200,
        headers=base_headers,
      )
  }
  let honored = honored_subscription_filter(
    requested,
    server.capabilities_json(),
  )

  let sse_headers = @whttp.Headers::Headers(entries=[
    ("mcp-protocol-version", protocol_version),
    ("cache-control", "no-cache, no-transform"),
    ("connection", "keep-alive"),
    ("x-accel-buffering", "no"),
  ])

  let queue : @aqueue.Queue[SubStreamItem] = @aqueue.Queue::Queue(
    kind=@aqueue.Kind::Blocking(256),
  )
  // Ack-first MUST: first frame on the stream is `notifications/subscriptions/acknowledged`
  ignore(
    queue.try_put(
      SubStreamItem::Chunk(
        encode_sse_json_frame(make_subscription_ack(id, honored)),
      ),
    ) catch {
      _ => false
    },
  )

  // Nothing honored -> complete immediately with graceful close frame
  if honored.is_empty() {
    ignore(
      queue.try_put(
        SubStreamItem::Chunk(
          encode_sse_json_frame(
            make_subscription_close_result(id, server.server_info()),
          ),
        ),
      ) catch {
        _ => false
      },
    )
    ignore(queue.try_put(SubStreamItem::End) catch { _ => false })
    let finished = Ref(false)
    let stream = @whttp.ByteStream::ByteStream(
      next_chunk=() => {
        if finished.val {
          return None
        }
        let item = queue.get() catch {
          _ => {
            finished.val = true
            return None
          }
        }
        match item {
          Chunk(b) => Some(b)
          End => {
            finished.val = true
            None
          }
        }
      },
      cancel=_ => {
        finished.val = true
        queue.close(clear=true)
      },
    )
    return @whttp.Response::sse(stream, status=200, headers=sse_headers)
  }

  let closed = Ref(false)
  let bus_id = server.subscribe_events(ev => {
    if !closed.val && subscription_filter_accepts(honored, ev) {
      let notif = make_subscription_event_notification(id, ev)
      ignore(
        queue.try_put(SubStreamItem::Chunk(encode_sse_json_frame(notif))) catch {
          _ => false
        },
      )
    }
  })

  let teardown = (graceful : Bool) => {
    if closed.val {
      return
    }
    if graceful {
      let close_frame = make_subscription_close_result(id, server.server_info())
      ignore(
        queue.try_put(SubStreamItem::Chunk(encode_sse_json_frame(close_frame))) catch {
          _ => false
        },
      )
      ignore(queue.try_put(SubStreamItem::End) catch { _ => false })
    } else {
      queue.close(clear=true)
    }
    closed.val = true
    server.unsubscribe_events(bus_id)
    server.unregister_subscription_closer(bus_id)
  }
  if !server.try_register_subscription_closer(bus_id, () => teardown(true)) {
    server.unsubscribe_events(bus_id)
    return @whttp.Response::json(
      jsonrpc_err(id, err_internal_error, "Subscription limit reached"),
      status=200,
      headers=base_headers,
    )
  }

  let stream_done = Ref(false)
  let stream = @whttp.ByteStream::ByteStream(
    next_chunk=() => {
      if stream_done.val {
        return None
      }
      if keep_alive_ms > 0 {
        for ;; {
          let wait_res : Result[SubStreamItem?, Error] = Ok(
            @async.with_timeout_opt(keep_alive_ms, () => queue.get()),
          ) catch {
            err => Err(err)
          }
          match wait_res {
            Ok(Some(Chunk(chunk))) => return Some(chunk)
            Ok(Some(End)) => {
              stream_done.val = true
              return None
            }
            Ok(None) =>
              if closed.val {
                stream_done.val = true
                return None
              } else {
                return Some(@utf8.encode(": keepalive\n\n"))
              }
            Err(_) => {
              stream_done.val = true
              return None
            }
          }
        }
      } else {
        let item = queue.get() catch {
          _ => {
            stream_done.val = true
            return None
          }
        }
        match item {
          Chunk(b) => Some(b)
          End => {
            stream_done.val = true
            None
          }
        }
      }
    },
    cancel=_ => {
      stream_done.val = true
      teardown(false)
    },
  )
  @whttp.Response::sse(stream, status=200, headers=sse_headers)
}

///|
fn make_sse_response_for_messages(
  notifications : Array[Json],
  terminal : Json,
  resp_headers : @whttp.Headers,
) -> @whttp.Response {
  let events : Array[@whttp.SseEvent] = []
  for n in notifications {
    events.push(@whttp.SseEvent::SseEvent(event="message", data=n.stringify()))
  }
  events.push(
    @whttp.SseEvent::SseEvent(event="message", data=terminal.stringify()),
  )
  let h = resp_headers.clone()
  h.set("cache-control", "no-cache, no-transform")
  h.set("x-accel-buffering", "no")
  let idx = Ref(0)
  @whttp.Response::sse_events(
    () => {
      if idx.val < events.length() {
        let ev = events[idx.val]
        idx.val = idx.val + 1
        Some(ev)
      } else {
        None
      }
    },
    headers=h,
  )
}

///|
priv enum AutoFirstOutcome {
  UpgradedToSse
  CompletedJson(McpDispatchResult)
}

///|
fn extract_init_negotiated_ver(resp_opt : Json?, fallback : String) -> String {
  match resp_opt {
    Some(Object(root)) =>
      match root.get("result") {
        Some(Object(res)) =>
          match res.get("protocolVersion") {
            Some(String(v)) => v
            _ => fallback
          }
        _ => fallback
      }
    _ => fallback
  }
}

///|
/// Executes an MCP request with real-time concurrent SSE upgrade when `exec_ctx.has_scheduler()`
/// is active (fast-path JSON when no mid-call notifications are emitted; immediate SSE stream
/// upgrade on the first mid-call notification with `: keepalive\n\n` heartbeats), falling back
/// to deterministic buffered execution when invoked without a background scheduler.
async fn dispatch_with_live_sse_or_json(
  server : McpServer,
  payload : Json,
  meth : String,
  era_override : (McpEra, String),
  allow_sse : Bool,
  allow_json : Bool,
  keep_alive_ms : Int32,
  env : @runtime.Env,
  exec_ctx : @runtime.ExecutionContext,
  fwd_headers : @whttp.Headers,
) -> @whttp.Response {
  let effective_version = era_override.1
  if allow_sse && exec_ctx.has_scheduler() {
    let sse_q : @aqueue.Queue[SubStreamItem] = @aqueue.Queue::Queue(
      kind=@aqueue.Kind::Blocking(256),
    )
    let first_signal : @aqueue.Queue[AutoFirstOutcome] = @aqueue.Queue::Queue(
      kind=@aqueue.Kind::Blocking(2),
    )
    // Never commit 200 text/event-stream before pre-dispatch gates run; wait for either
    // the first mid-call notification (after gates pass) or terminal `CompletedJson(res)`.
    let upgraded = Ref(false)
    let signaled = Ref(false)
    let cancel_bg : Ref[(() -> Unit)?] = Ref(None)
    let cancelled_early = Ref(false)
    let mut handed_off_to_sse = false
    let mut completed_json = false
    defer (if !handed_off_to_sse && !completed_json {
      cancelled_early.val = true
      match cancel_bg.val {
        Some(f) => f()
        None => ()
      }
      sse_q.close(clear=true)
    })
    exec_ctx.wait_until(() => {
      defer {
        if !signaled.val {
          first_signal.close()
        }
        if upgraded.val {
          ignore(sse_q.try_put(SubStreamItem::End) catch { _ => false })
        }
        sse_q.close()
      }
      @async.with_task_group(bg_group => {
        let task = bg_group.spawn(allow_failure=true, () => {
          let res = server.handle_jsonrpc_detailed(
            payload,
            env~,
            exec_ctx~,
            headers=fwd_headers,
            transport=McpTransport::StreamableHttp,
            era_override~,
            session=server.new_session(),
            on_notification=n => {
              if !upgraded.val {
                upgraded.val = true
                if !signaled.val {
                  signaled.val = true
                  ignore(
                    first_signal.try_put(UpgradedToSse) catch {
                      _ => false
                    },
                  )
                }
              }
              ignore(
                sse_q.try_put(SubStreamItem::Chunk(encode_sse_json_frame(n))) catch {
                  _ => false
                },
              )
            },
          )
          if upgraded.val {
            match res.response {
              Some(rj) =>
                sse_q.put(SubStreamItem::Chunk(encode_sse_json_frame(rj))) catch {
                  _ => ()
                }
              None => ()
            }
            sse_q.put(SubStreamItem::End) catch {
              _ => ()
            }
          } else if !signaled.val {
            signaled.val = true
            first_signal.put(CompletedJson(res)) catch {
              _ => ()
            }
          }
        })
        cancel_bg.val = Some(() => task.cancel())
        if cancelled_early.val {
          task.cancel()
        }
        ignore(task.wait())
      }) catch {
        _ => ()
      }
    })

    let outcome = first_signal.get() catch {
      _ =>
        return jsonrpc_http_error_response(
          500, err_internal_error, "Internal error: MCP execution aborted",
        )
    }
    match outcome {
      CompletedJson(res) => {
        completed_json = true
        let out_ver = if meth == "initialize" && res.era == McpEra::Legacy {
          extract_init_negotiated_ver(res.response, res.protocol_version)
        } else {
          res.protocol_version
        }
        let resp_headers = @whttp.Headers::Headers(entries=[
          ("mcp-protocol-version", out_ver),
        ])
        for h in res.http_headers {
          resp_headers.append(h.0, h.1)
        }
        match res.response {
          None => @whttp.Response::empty(status=202, headers=resp_headers)
          Some(rj) =>
            if res.http_status != 200 {
              @whttp.Response::json(
                rj,
                status=res.http_status,
                headers=resp_headers,
              )
            } else if allow_sse && !allow_json {
              make_sse_response_for_messages([], rj, resp_headers)
            } else {
              @whttp.Response::json(rj, status=200, headers=resp_headers)
            }
        }
      }
      UpgradedToSse => {
        let sse_headers = @whttp.Headers::Headers(entries=[
          ("mcp-protocol-version", effective_version),
          ("cache-control", "no-cache, no-transform"),
          ("connection", "keep-alive"),
          ("x-accel-buffering", "no"),
        ])
        let done = Ref(false)
        let stream = @whttp.ByteStream::ByteStream(
          next_chunk=() => {
            if done.val {
              return None
            }
            if keep_alive_ms > 0 {
              let item_opt = @async.with_timeout_opt(keep_alive_ms, () => {
                sse_q.get()
              }) catch {
                _ => {
                  done.val = true
                  return None
                }
              }
              match item_opt {
                None => Some(b": keepalive\n\n")
                Some(SubStreamItem::Chunk(b)) => Some(b)
                Some(SubStreamItem::End) => {
                  done.val = true
                  None
                }
              }
            } else {
              let item = sse_q.get() catch {
                _ => {
                  done.val = true
                  return None
                }
              }
              match item {
                SubStreamItem::Chunk(b) => Some(b)
                SubStreamItem::End => {
                  done.val = true
                  None
                }
              }
            }
          },
          cancel=_ => {
            done.val = true
            cancelled_early.val = true
            match cancel_bg.val {
              Some(f) => f()
              None => ()
            }
            sse_q.close(clear=true)
          },
        )
        handed_off_to_sse = true
        @whttp.Response::sse(stream, status=200, headers=sse_headers)
      }
    }
  } else {
    let emitted_notifications : Array[Json] = []
    let detailed = if allow_sse {
      server.handle_jsonrpc_detailed(
        payload,
        env~,
        exec_ctx~,
        headers=fwd_headers,
        transport=McpTransport::StreamableHttp,
        era_override~,
        session=server.new_session(),
        on_notification=n => emitted_notifications.push(n),
      )
    } else {
      server.handle_jsonrpc_detailed(
        payload,
        env~,
        exec_ctx~,
        headers=fwd_headers,
        transport=McpTransport::StreamableHttp,
        era_override~,
        session=server.new_session(),
      )
    }
    let out_ver = if meth == "initialize" && detailed.era == McpEra::Legacy {
      extract_init_negotiated_ver(detailed.response, detailed.protocol_version)
    } else {
      detailed.protocol_version
    }
    let resp_headers = @whttp.Headers::Headers(entries=[
      ("mcp-protocol-version", out_ver),
    ])
    for h in detailed.http_headers {
      resp_headers.append(h.0, h.1)
    }
    match detailed.response {
      None => @whttp.Response::empty(status=202, headers=resp_headers)
      Some(resp_json) =>
        if detailed.http_status != 200 {
          @whttp.Response::json(
            resp_json,
            status=detailed.http_status,
            headers=resp_headers,
          )
        } else if allow_sse &&
          (!emitted_notifications.is_empty() || !allow_json) {
          make_sse_response_for_messages(
            emitted_notifications, resp_json, resp_headers,
          )
        } else {
          @whttp.Response::json(resp_json, status=200, headers=resp_headers)
        }
    }
  }
}

///|
fn extract_host_hostname(raw_host : String) -> String {
  let trimmed = raw_host.trim().to_lower().to_owned()
  if trimmed.has_prefix("[") {
    match trimmed.find("]") {
      Some(end) => trimmed[:end + 1].to_owned()
      None => trimmed
    }
  } else {
    match trimmed.find(":") {
      Some(colon) => trimmed[:colon].to_owned()
      None => trimmed
    }
  }
}

///|
fn check_origin_and_host(
  req_headers : @whttp.Headers,
  options : McpHttpOptions,
) -> @whttp.Response? {
  match options.allowed_hosts {
    Some(hosts) =>
      match validate_host_header(req_headers.get("host"), hosts) {
        Some(msg) =>
          return Some(
            jsonrpc_http_error_response(403, err_server_overloaded, msg),
          )
        None => ()
      }
    None => ()
  }
  match options.allowed_origins {
    Some(origins) =>
      match req_headers.get("origin") {
        Some(raw_origin) if raw_origin.trim().is_empty() =>
          return Some(
            jsonrpc_http_error_response(
              403, err_server_overloaded, "Invalid Origin header: empty",
            ),
          )
        origin_opt =>
          match validate_origin_header(origin_opt, origins) {
            Some(msg) =>
              return Some(
                jsonrpc_http_error_response(403, err_server_overloaded, msg),
              )
            None => ()
          }
      }
    None =>
      if !options.allow_any_origin {
        match req_headers.get("origin") {
          Some(raw_origin) => {
            if raw_origin.trim().is_empty() {
              return Some(
                jsonrpc_http_error_response(
                  403, err_server_overloaded, "Invalid Origin header: empty",
                ),
              )
            }
            // Default fail-closed DNS-rebinding defense:
            // When `allowed_origins` is omitted and `allow_any_origin=false`:
            // - If `allowed_hosts` is also omitted, ONLY loopback origins are permitted
            //   (never trust an unvalidated attacker-controlled `Host` header!).
            // - If `allowed_hosts` was explicitly configured (and `Host` already passed
            //   `validate_host_header` above), allow origins matching that validated `Host`
            //   (or loopback when `Host` is loopback).
            let default_allowed : Array[String] = match options.allowed_hosts {
              Some(configured_hosts) =>
                match req_headers.get("host") {
                  Some(h) if !h.trim().is_empty() => {
                    let host_name = extract_host_hostname(h)
                    if host_name == "localhost" ||
                      host_name == "127.0.0.1" ||
                      host_name == "[::1]" {
                      @mcp_protocol.localhost_allowed_origins()
                    } else {
                      [host_name]
                    }
                  }
                  _ => configured_hosts
                }
              None => @mcp_protocol.localhost_allowed_origins()
            }
            match validate_origin_header(Some(raw_origin), default_allowed) {
              Some(msg) =>
                return Some(
                  jsonrpc_http_error_response(403, err_server_overloaded, msg),
                )
              None => ()
            }
          }
          None => ()
        }
      }
  }
  None
}

///|
/// Mounts this MCP server onto an HTTP `App` as a full dual-era (`2026-07-28` + `2025-11-25`)
/// Streamable HTTP endpoint (default `/mcp`, matching `@modelcontextprotocol/server` `createMcpHandler`).
///
/// - Enforces `POST`-only (`GET`/`DELETE` answer `405` + `Allow: POST`), `Content-Type: application/json` (`415`),
///   bounded body size (`413`), optional Origin/Host validation (`403`), and full SEP-2243 standard & `Mcp-Param-*`
///   header cross-checks (`400` / `-32020`).
/// - Serves SEP-1865 `subscriptions/listen` over live SSE streams with ack-first, capability narrowing,
///   keepalive, capacity guarding, and graceful shutdown (`close_subscriptions()`).
/// - Supports both `LegacyHttpMode::Stateless` (default 2025-11-25 fallback) and `LegacyHttpMode::Reject`
///   (modern-only strict).
fn method_not_allowed_mcp_response(
  req_headers : @whttp.Headers,
  options : McpHttpOptions,
) -> @whttp.Response {
  match check_origin_and_host(req_headers, options) {
    Some(rej) => rej
    None => {
      let resp_headers = @whttp.Headers::Headers(entries=[("allow", "POST")])
      let body = Json::object(
        Map([
          ("jsonrpc", Json::string("2.0")),
          (
            "error",
            Json::object(
              Map([
                ("code", Json::number(err_server_overloaded.to_double())),
                ("message", Json::string("Method not allowed.")),
              ]),
            ),
          ),
          ("id", Json::null()),
        ]),
      )
      @whttp.Response::json(body, status=405, headers=resp_headers)
    }
  }
}

///|
/// Mounts an `McpServer` onto a `@core.App` as a production Streamable HTTP + SSE endpoint
/// supporting both MCP `2025-11-25` and `2026-07-28` eras (symmetric with `unmbt/ciallo-mcp/stdio`).
pub fn mount_http(
  server : McpServer,
  target_app : @core.App,
  path~ : String = "/mcp",
  options~ : McpHttpOptions = McpHttpOptions::McpHttpOptions(),
) -> @core.App raise @core.AppBuildError {
  ignore(server.exclude_path(path))
  target_app
  .get(path, ctx => {
    method_not_allowed_mcp_response(ctx.request().headers, options)
  })
  .delete(path, ctx => {
    method_not_allowed_mcp_response(ctx.request().headers, options)
  })
  .put(path, ctx => {
    method_not_allowed_mcp_response(ctx.request().headers, options)
  })
  .patch(path, ctx => {
    method_not_allowed_mcp_response(ctx.request().headers, options)
  })
  .route(@whttp.Method::Head, path, ctx => {
    method_not_allowed_mcp_response(ctx.request().headers, options)
  })
  .post(path, ctx => {
    let req_headers = ctx.request().headers
    match check_origin_and_host(req_headers, options) {
      Some(rej) => return rej
      None => ()
    }

    // 1. Content-Type must be application/json (HTTP 415)
    if !is_json_content_type_header(req_headers.get("content-type")) {
      return jsonrpc_http_error_response(
        415, err_server_overloaded, "Unsupported Media Type: Content-Type must be application/json",
      )
    }

    // 2. Bounded body read (HTTP 413 on limit exceeded, 400 -32700 on unreadable/malformed JSON)
    let body_text_res : Result[String, Error] = Ok(
      ctx.request().body.read_all_text(max_bytes=options.max_request_body_size),
    ) catch {
      err => Err(err)
    }
    let body_text = match body_text_res {
      Ok(t) => t
      Err(@whttp.StreamError::PayloadTooLarge(_)) =>
        return jsonrpc_http_error_response(
          413,
          err_server_overloaded,
          "Request body exceeds maximum size of \{options.max_request_body_size} bytes",
        )
      Err(_) =>
        return jsonrpc_http_error_response(
          400, err_parse_error, "Parse error: the request body could not be read",
        )
    }
    if body_text.trim().is_empty() {
      return jsonrpc_http_error_response(
        400, err_parse_error, "Parse error: the request body is not valid JSON",
      )
    }
    let payload = @json.parse(body_text) catch {
      _ =>
        return jsonrpc_http_error_response(
          400, err_parse_error, "Parse error: the request body is not valid JSON",
        )
    }

    // 3. Body-primary inbound classification
    let outcome = classify_inbound_http_post(payload, req_headers)
    let fwd_headers = req_headers.clone()
    let accept = req_headers.get("accept").unwrap_or("").to_lower()
    let accepts_sse = accept.contains("text/event-stream")
    let accepts_json = accept.contains("application/json") ||
      accept.contains("*/*") ||
      accept.is_empty()

    match outcome {
      Reject(http_status~, err~, id~) =>
        protocol_error_http_response(http_status, err, id~)
      ModernNotification(message~, claimed_version~) => {
        if !is_supported_modern_version(claimed_version) {
          return protocol_error_http_response(
            400,
            McpProtocolError::unsupported_protocol_version_list(
              requested=claimed_version,
              supported=modern_protocol_versions,
            ),
            id=Json::null(),
          )
        }
        ignore(
          server.handle_jsonrpc_detailed(
            message,
            env=ctx.env(),
            exec_ctx=ctx.exec_ctx(),
            headers=fwd_headers,
            transport=McpTransport::StreamableHttp,
            era_override=(McpEra::Modern, claimed_version),
            session=server.new_session(),
          ),
        )
        let resp_headers = @whttp.Headers::Headers(entries=[
          ("mcp-protocol-version", claimed_version),
        ])
        @whttp.Response::empty(status=202, headers=resp_headers)
      }
      ModernRequest(message~, claimed_version~) => {
        let req_id = echoable_request_id(message)
        // Gate A: supported modern protocol version
        if !is_supported_modern_version(claimed_version) {
          return protocol_error_http_response(
            400,
            McpProtocolError::unsupported_protocol_version_list(
              requested=claimed_version,
              supported=modern_protocol_versions,
            ),
            id=req_id,
          )
        }
        let meth = match message {
          Object(m) =>
            match m.get("method") {
              Some(String(s)) => s
              _ => ""
            }
          _ => ""
        }
        let params_opt = extract_msg_params(message)

        // Gate B: SEP-2243 standard headers (`MCP-Protocol-Version`, `Mcp-Method`, `Mcp-Name`)
        match
          validate_standard_headers_2026(
            meth, params_opt, claimed_version, req_headers,
          ) {
          Some(perr) =>
            return protocol_error_http_response(400, perr, id=req_id)
          None => ()
        }

        // Gate C: entry-handled `subscriptions/listen` SSE stream (SEP-1865)
        if meth == "subscriptions/listen" {
          return serve_http_subscription(
            server,
            req_id,
            params_opt,
            claimed_version,
            options.keep_alive_ms,
          )
        }

        // Gate D: SEP-2243 `Mcp-Param-*` validation for `tools/call` (uses registration-time pre-scanned cache)
        if meth == "tools/call" {
          match params_opt {
            Some(p) =>
              match p.get("name") {
                Some(String(tool_name)) =>
                  match server.tool_compiled_x_mcp_headers(tool_name) {
                    Some(compiled) if !compiled.is_empty() => {
                      let args_map : Map[String, Json] = match
                        p.get("arguments") {
                        Some(Object(a)) => a
                        _ => Map([])
                      }
                      match
                        validate_mcp_param_headers_compiled(
                          compiled, args_map, req_headers,
                        ) {
                        Some(perr) =>
                          return protocol_error_http_response(
                            400,
                            perr,
                            id=req_id,
                          )
                        None => ()
                      }
                    }
                    _ => ()
                  }
                _ => ()
              }
            None => ()
          }
        }

        // Dispatch on modern era with live concurrent SSE upgrade support
        // Per MCP 2026-07-28 (`createMcpHandler` `responseMode: 'auto'`), modern Auto mode
        // always upgrades on the first mid-call notification regardless of `Accept`.
        let allow_sse = match options.response_mode {
          HttpResponseMode::Json => false
          HttpResponseMode::Sse
          | HttpResponseMode::Auto
          | HttpResponseMode::.. => true
        }
        let allow_json = match options.response_mode {
          HttpResponseMode::Sse => false
          HttpResponseMode::Json => true
          HttpResponseMode::Auto | HttpResponseMode::.. => accepts_json
        }
        dispatch_with_live_sse_or_json(
          server,
          message,
          meth,
          (McpEra::Modern, claimed_version),
          allow_sse,
          allow_json,
          options.keep_alive_ms,
          ctx.env(),
          ctx.exec_ctx(),
          fwd_headers,
        )
      }
      Legacy(reason~, requested_version~) => {
        if options.legacy_mode == LegacyHttpMode::Reject {
          match reason {
            LegacyRouteReason::Notification =>
              return @whttp.Response::empty(status=202)
            LegacyRouteReason::Batch =>
              return jsonrpc_http_error_response(
                400, err_invalid_request, "Bad Request: JSON-RPC batches are not supported by this endpoint",
              )
            LegacyRouteReason::ResponseMsg =>
              return jsonrpc_http_error_response(
                400, err_invalid_request, "Bad Request: JSON-RPC responses cannot be posted to this endpoint",
              )
            LegacyRouteReason::Initialize | LegacyRouteReason::NoClaim =>
              return protocol_error_http_response(
                400,
                McpProtocolError::unsupported_protocol_version_list(
                  requested?=requested_version,
                  supported=modern_protocol_versions,
                ),
                id=echoable_request_id(payload),
              )
          }
        }

        let header_leg_ver = match req_headers.get("mcp-protocol-version") {
          Some(hv) => {
            let trimmed = strip_http_ows(hv)
            if trimmed.is_empty() {
              server.protocol_version()
            } else if is_supported_legacy_version(trimmed) {
              trimmed
            } else {
              return protocol_error_http_response(
                400,
                McpProtocolError::unsupported_protocol_version_list(
                  requested=trimmed,
                  supported=supported_protocol_versions,
                ),
                id=echoable_request_id(payload),
              )
            }
          }
          None => server.protocol_version()
        }

        // Legacy stateless serving
        match reason {
          LegacyRouteReason::ResponseMsg => {
            let resp_headers = @whttp.Headers::Headers(entries=[
              ("mcp-protocol-version", header_leg_ver),
            ])
            @whttp.Response::empty(status=202, headers=resp_headers)
          }
          LegacyRouteReason::Batch => {
            let items = match payload {
              Array(arr) => arr
              _ => []
            }
            if items.length() > 100 {
              return jsonrpc_http_error_response(
                400, err_invalid_request, "Bad Request: JSON-RPC batch exceeds maximum size (100)",
              )
            }
            let mut init_count = 0
            for item in items {
              match item {
                Object(m) if m.get("method") == Some(Json::string("initialize")) =>
                  init_count = init_count + 1
                _ => ()
              }
            }
            if init_count > 1 || (init_count == 1 && items.length() > 1) {
              return jsonrpc_http_error_response(
                400, err_invalid_request, "Bad Request: initialize request cannot be batched with other messages",
              )
            }
            let responses : Array[Json] = []
            let extra_headers : Array[(String, String)] = []
            let mut batch_http_status : Int32 = 200
            if items.length() <= 1 {
              if items.length() == 1 {
                let item = items[0]
                if !is_jsonrpc_response_msg(item) {
                  let res = server.handle_jsonrpc_detailed(
                    item,
                    env=ctx.env(),
                    exec_ctx=ctx.exec_ctx(),
                    headers=fwd_headers,
                    transport=McpTransport::StreamableHttp,
                    era_override=(McpEra::Legacy, header_leg_ver),
                    session=server.new_session(),
                  )
                  for h in res.http_headers {
                    extra_headers.push(h)
                  }
                  if res.http_status == 401 || res.http_status == 403 {
                    batch_http_status = res.http_status
                  }
                  match res.response {
                    Some(rj) => responses.push(rj)
                    None => ()
                  }
                }
              }
            } else {
              // Dispatch legacy JSON-RPC batch concurrently with bounded concurrency (max 16)
              // while collecting responses in exact original request order.
              let slots : FixedArray[Json?] = FixedArray::make(
                items.length(),
                None,
              )
              let statuses : FixedArray[Int32] = FixedArray::make(
                items.length(),
                200,
              )
              let hdr_slots : FixedArray[Array[(String, String)]] = FixedArray::make(
                items.length(),
                [],
              )
              let batch_sem = @async.Semaphore::Semaphore(16)
              @async.with_task_group(batch_group => {
                for i in 0..<items.length() {
                  let idx = i
                  let item = items[idx]
                  if is_jsonrpc_response_msg(item) {
                    continue
                  }
                  batch_group.spawn_bg(() => {
                    batch_sem.acquire()
                    defer batch_sem.release()
                    let res = server.handle_jsonrpc_detailed(
                      item,
                      env=ctx.env(),
                      exec_ctx=ctx.exec_ctx(),
                      headers=fwd_headers,
                      transport=McpTransport::StreamableHttp,
                      era_override=(McpEra::Legacy, header_leg_ver),
                      session=server.new_session(),
                    )
                    slots[idx] = res.response
                    statuses[idx] = res.http_status
                    hdr_slots[idx] = res.http_headers
                  })
                }
              })
              let mut auth_count : Int32 = 0
              let mut first_auth_status : Int32 = 200
              for i in 0..<slots.length() {
                for h in hdr_slots[i] {
                  extra_headers.push(h)
                }
                match slots[i] {
                  Some(rj) => {
                    responses.push(rj)
                    if statuses[i] == 401 || statuses[i] == 403 {
                      auth_count = auth_count + 1
                      if first_auth_status == 200 {
                        first_auth_status = statuses[i]
                      }
                    }
                  }
                  None => ()
                }
              }
              if auth_count > 0 && auth_count == responses.length() {
                batch_http_status = first_auth_status
              }
            }
            let resp_headers = @whttp.Headers::Headers(entries=[
              ("mcp-protocol-version", header_leg_ver),
            ])
            for h in extra_headers {
              resp_headers.set(h.0, h.1)
            }
            if responses.is_empty() {
              @whttp.Response::empty(status=202, headers=resp_headers)
            } else {
              @whttp.Response::json(
                Json::array(responses),
                status=batch_http_status,
                headers=resp_headers,
              )
            }
          }
          _ => {
            let leg_meth = match payload {
              Object(m) =>
                match m.get("method") {
                  Some(String(s)) => s
                  _ => ""
                }
              _ => ""
            }
            let leg_allow_sse = match options.response_mode {
              HttpResponseMode::Json => false
              HttpResponseMode::Sse => true
              HttpResponseMode::Auto | HttpResponseMode::.. => accepts_sse
            }
            let leg_allow_json = match options.response_mode {
              HttpResponseMode::Sse => false
              HttpResponseMode::Json => true
              HttpResponseMode::Auto | HttpResponseMode::.. => accepts_json
            }
            dispatch_with_live_sse_or_json(
              server,
              payload,
              leg_meth,
              (McpEra::Legacy, header_leg_ver),
              leg_allow_sse,
              leg_allow_json,
              options.keep_alive_ms,
              ctx.env(),
              ctx.exec_ctx(),
              fwd_headers,
            )
          }
        }
      }
    }
  })
}
