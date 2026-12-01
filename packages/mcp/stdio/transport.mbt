///|
priv enum StdioConnEra {
  Unpinned
  Modern(String)
  Legacy(String)
}

///|
fn make_jsonrpc_ok(id : Json, result : Json) -> Json {
  Json::object(
    Map([("jsonrpc", Json::string("2.0")), ("id", id), ("result", result)]),
  )
}

///|
fn make_jsonrpc_err(
  id : Json,
  code : Int32,
  message : String,
  data? : Json,
) -> Json {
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
fn is_subscription_gated_change_notification(msg : Json) -> Bool {
  match msg {
    Object(m) =>
      match m.get("method") {
        Some(String("notifications/tools/list_changed"))
        | Some(String("notifications/prompts/list_changed"))
        | Some(String("notifications/resources/list_changed"))
        | Some(String("notifications/resources/updated")) => true
        _ => false
      }
    _ => false
  }
}

///|
fn make_jsonrpc_from_protocol_error(
  id : Json,
  err : @ciallo_mcp.McpProtocolError,
) -> Json {
  match err {
    ProtocolError(code~, message~, data~) => {
      let wire_code = if code == @ciallo_mcp.err_resource_not_found {
        @ciallo_mcp.err_invalid_params
      } else {
        code
      }
      make_jsonrpc_err(id, wire_code, message, data?)
    }
  }
}

///|
fn enqueue_frame(outbox : @aqueue.Queue[Bytes], msg : Json) -> Unit {
  ignore(outbox.try_put(encode_jsonrpc_frame(msg)) catch { _ => false })
}

///|
/// Runs the 3-stage concurrent MCP Stdio transport over any `@io.BinaryReader` / `@io.BinaryWriter`
/// (supports `@io.memory_pipe()` for deterministic cross-target tests, as well as real stdio streams),
/// supporting both `2025-11-25` (legacy) and `2026-07-28` (modern) eras.
///
/// Architecture:
/// 1. Single Reader coroutine: bounded line framing, `-32600`/`-32700` self-recovery,
///    dual-era connection pinning (`Unpinned -> server/discover probe -> Modern | Legacy`),
///    SEP-1865 `subscriptions/listen` routing + `notifications/cancelled`, inbound client response
///    correlation (2025 bidirectional RPC), semaphore-bypassing legacy `ping`, and non-blocking
///    `max_pending` admission (`-32000`).
/// 2. Bounded Worker pool: inner `Semaphore(max_concurrency)` acquisition, per-request `TaskGroup`
///    + `ExecutionContext(schedule_fn=...)`, optional `request_timeout_ms`, silent drop on cancel.
/// 3. Single Writer coroutine: sequential exclusive writes to `writer` via `outbox`.
/// 4. ADR-012 non-shielded child-coroutine graceful drain + subscription close frames + reverse `app.stop_lifecycles()`.
pub async fn serve_io(
  server : @ciallo_mcp.McpServer,
  reader : &@io.BinaryReader,
  writer : &@io.BinaryWriter,
  options~ : StdioServerOptions = StdioServerOptions::StdioServerOptions(),
  env~ : @runtime.Env = @runtime.Env::Env(),
) -> Unit {
  match server.app() {
    Some(app) => {
      ignore(app.freeze())
      app.start_lifecycles()
    }
    None => ()
  }

  let base_headers = options.base_headers.clone()
  match options.bearer_token_env {
    Some(var_name) =>
      if !base_headers.has("authorization") {
        match env.get_var(var_name) {
          Some(tok) if !tok.is_empty() =>
            base_headers.set("authorization", "Bearer \{tok}")
          _ => ()
        }
      }
    None => ()
  }

  let outbox : @aqueue.Queue[Bytes] = @aqueue.Queue::Queue(
    kind=@aqueue.Kind::Unbounded,
  )
  let max_conc = if options.max_concurrency > 0 {
    options.max_concurrency
  } else {
    1
  }
  let max_pend = if options.max_pending > 0 { options.max_pending } else { 1 }
  let sem = @semaphore.Semaphore::Semaphore(max_conc)
  let in_flight : Map[String, @async.Task[Unit]] = Map([])
  let in_flight_count = Ref(0)
  let drain_cond = @async.Cond::Cond()
  let pending_client_requests : Map[String, @aqueue.Queue[Json]] = Map([])
  let next_server_req_id = Ref(1)
  let conn_era : Ref[StdioConnEra] = Ref(Unpinned)
  let active_stdio_subs : Map[String, (Json, @ciallo_mcp.SubscriptionFilter)] = Map([],
  )

  // On Legacy/Unpinned era, forward unsolicited notifications to stdout;
  // once pinned to Modern (2026-07-28), subscription-gated change notifications are delivered
  // exclusively via `subscriptions/listen` stamped with `_meta["io.modelcontextprotocol/subscriptionId"]`.
  server.set_notification_sink(msg => {
    match conn_era.val {
      Modern(_) =>
        if !is_subscription_gated_change_notification(msg) {
          enqueue_frame(outbox, msg)
        }
      _ => enqueue_frame(outbox, msg)
    }
  })

  // Subscribe to server event bus for 2026 `subscriptions/listen` streams over Stdio
  let bus_sub_token = server.subscribe_events(event => {
    active_stdio_subs.each((_key, entry) => {
      let (sub_id, honored) = entry
      if @ciallo_mcp.subscription_filter_accepts(honored, event) {
        enqueue_frame(
          outbox,
          @ciallo_mcp.make_subscription_event_notification(sub_id, event),
        )
      }
    })
  })

  let request_client = async fn(
    meth : String,
    params : Json?,
  ) -> Json raise @ciallo_mcp.McpProtocolError {
    let rid_num = next_server_req_id.val
    next_server_req_id.val = rid_num + 1
    let rid_str = "ciallo-srv-\{rid_num}"
    let key = "s:\{rid_str}"
    let reply_q : @aqueue.Queue[Json] = @aqueue.Queue::Queue(
      kind=@aqueue.Kind::Unbounded,
    )
    pending_client_requests[key] = reply_q
    defer pending_client_requests.remove(key)
    let req_obj : Map[String, Json] = Map([
      ("jsonrpc", Json::string("2.0")),
      ("id", Json::string(rid_str)),
      ("method", Json::string(meth)),
    ])
    match params {
      Some(p) => req_obj["params"] = p
      None => ()
    }
    let enqueued = outbox.try_put(encode_jsonrpc_frame(Json::object(req_obj))) catch {
      _ => false
    }
    if !enqueued {
      raise @ciallo_mcp.McpProtocolError::internal_error(
        "Stdio outbox closed while sending client request '\{meth}'",
      )
    }
    let reply = reply_q.get() catch {
      err =>
        raise @ciallo_mcp.McpProtocolError::internal_error(
          "Client request '\{meth}' failed: \{Repr(err)}",
        )
    }
    match reply {
      Object(m) =>
        match m.get("error") {
          Some(Object(err_obj)) => {
            let code = match err_obj.get("code") {
              Some(Number(n, ..)) => n.to_int()
              _ => @ciallo_mcp.err_internal_error
            }
            let message = match err_obj.get("message") {
              Some(String(s)) => s
              _ => "Client returned RPC error"
            }
            raise @ciallo_mcp.McpProtocolError::ProtocolError(
              code~,
              message~,
              data=err_obj.get("data"),
            )
          }
          _ =>
            match m.get("result") {
              Some(r) => r
              None => Json::object(Map([]))
            }
        }
      _ =>
        raise @ciallo_mcp.McpProtocolError::internal_error(
          "Malformed JSON-RPC response from client",
        )
    }
  }

  // Top-level ADR-012 shutdown defer: spawn NON-SHIELDED child coroutines for bounded cleanup
  // and reverse `app.stop_lifecycles()` so `with_timeout_opt` is never suppressed by `protect_from_cancel`.
  defer @async.protect_from_cancel(() => {
    server.unsubscribe_events(bus_sub_token)
    active_stdio_subs.clear()
    server.clear_notification_sink()
    pending_client_requests.each((_k, q) => q.close())
    pending_client_requests.clear()
    outbox.close()
    match server.app() {
      Some(app) =>
        @async.with_task_group(stop_group => {
          let t = stop_group.spawn(allow_failure=true, () => {
            ignore(
              @async.with_timeout_opt(options.shutdown_timeout_ms, () => {
                app.stop_lifecycles()
              }),
            )
          })
          ignore(t.wait())
        }) catch {
          _ => ()
        }
      None => ()
    }
  })

  @async.with_task_group(io_group => {
    // Stage 3: Dedicated Writer coroutine (sole owner of `writer`)
    let writer_task = io_group.spawn(allow_failure=true, () => {
      for ;; {
        let frame = outbox.get() catch { _ => break }
        writer.write(frame) catch {
          _ => break
        }
      }
    })

    // Stage 1 + 2: Reader coroutine + Bounded Worker pool
    @async.with_task_group(worker_group => {
      for ;; {
        match read_bounded_line(reader, options.max_message_bytes) {
          Eof => break
          TooLarge =>
            enqueue_frame(
              outbox,
              make_jsonrpc_err(
                Json::null(),
                @ciallo_mcp.err_invalid_request,
                "Invalid Request: message exceeds max_message_bytes (\{options.max_message_bytes})",
              ),
            )
          Line(raw_bytes) => {
            let line_str_opt : String? = Some(@utf8.decode(raw_bytes)) catch {
              _ => None
            }
            let line_str = match line_str_opt {
              Some(s) => s
              None => {
                enqueue_frame(
                  outbox,
                  make_jsonrpc_err(
                    Json::null(),
                    @ciallo_mcp.err_parse_error,
                    "Parse error: invalid UTF-8",
                  ),
                )
                continue
              }
            }
            let parsed_opt : Json? = Some(@json.parse(line_str)) catch {
              _ => None
            }
            let msg_json = match parsed_opt {
              Some(j) => j
              None => {
                enqueue_frame(
                  outbox,
                  make_jsonrpc_err(
                    Json::null(),
                    @ciallo_mcp.err_parse_error,
                    "Parse error: malformed JSON",
                  ),
                )
                continue
              }
            }
            let obj = match msg_json {
              Object(m) => m
              _ => {
                enqueue_frame(
                  outbox,
                  make_jsonrpc_err(
                    Json::null(),
                    @ciallo_mcp.err_invalid_request,
                    "Invalid Request: expected JSON object",
                  ),
                )
                continue
              }
            }

            let meth_opt : String? = match obj.get("method") {
              Some(String(s)) => Some(s)
              _ => None
            }
            let id_opt = obj.get("id")
            let params_opt : Map[String, Json]? = match obj.get("params") {
              Some(Object(p)) => Some(p)
              _ => None
            }

            // Case A: Inbound JSON-RPC Response to a server->client RPC (has id, no method)
            if meth_opt is None {
              match id_opt {
                Some(resp_id) =>
                  match conn_era.val {
                    Modern(_) => ()
                    _ =>
                      match request_id_key(resp_id) {
                        Some(key) =>
                          match pending_client_requests.get(key) {
                            Some(q) =>
                              ignore(q.try_put(msg_json) catch { _ => false })
                            None => ()
                          }
                        None => ()
                      }
                  }
                None =>
                  enqueue_frame(
                    outbox,
                    make_jsonrpc_err(
                      Json::null(),
                      @ciallo_mcp.err_invalid_request,
                      "Invalid Request: missing method",
                    ),
                  )
              }
              continue
            }

            let meth = match meth_opt {
              Some(s) => s
              None => continue
            }

            // Case B: Notification (no `id`)
            if id_opt is None {
              if meth == "notifications/cancelled" {
                match params_opt {
                  Some(p) =>
                    match p.get("requestId") {
                      Some(cancel_id) =>
                        match request_id_key(cancel_id) {
                          Some(key) => {
                            // Cancel active 2026 `subscriptions/listen` if present (silent drop per SEP-1865)
                            active_stdio_subs.remove(key)
                            match in_flight.get(key) {
                              Some(task) => task.cancel()
                              None => ()
                            }
                          }
                          None => ()
                        }
                      None => ()
                    }
                  None => ()
                }
              } else {
                // Claim-less notifications in Unpinned when legacy_mode == Reject are accepted & dropped
                if conn_era.val is Unpinned &&
                  options.legacy_mode == LegacyStdioMode::Reject &&
                  !@ciallo_mcp.has_envelope_claim(params_opt) {
                  continue
                }
                let notif_override : (@ciallo_mcp.McpEra, String)? = match
                  conn_era.val {
                  Modern(v) => Some((@ciallo_mcp.McpEra::Modern, v))
                  Legacy(v) => Some((@ciallo_mcp.McpEra::Legacy, v))
                  Unpinned => None
                }
                ignore(
                  server.handle_jsonrpc_detailed(
                    msg_json,
                    env~,
                    headers=base_headers,
                    transport=@ciallo_mcp.McpTransport::Stdio,
                    era_override?=notif_override,
                    on_notification=n => enqueue_frame(outbox, n),
                  ),
                )
              }
              continue
            }

            // Case C: Request (has `id`)
            let req_id = match id_opt {
              Some(v) => v
              None => Json::null()
            }
            let req_key = match request_id_key(req_id) {
              Some(k) => k
              None => {
                enqueue_frame(
                  outbox,
                  make_jsonrpc_err(
                    Json::null(),
                    @ciallo_mcp.err_invalid_request,
                    "Invalid Request: id must be a string or number",
                  ),
                )
                continue
              }
            }

            // Resolve era & pin connection state (matching TS SDK `serveStdio.ts`)
            let req_era_override : (@ciallo_mcp.McpEra, String) = match
              conn_era.val {
              Modern(pinned_ver) => (@ciallo_mcp.McpEra::Modern, pinned_ver)
              Legacy(pinned_leg) =>
                if @ciallo_mcp.has_envelope_claim(params_opt) {
                  enqueue_frame(
                    outbox,
                    make_jsonrpc_from_protocol_error(
                      req_id,
                      @ciallo_mcp.McpProtocolError::unsupported_protocol_version_list(
                        requested=@ciallo_mcp.envelope_claim_version(params_opt).unwrap_or(
                          "2026-07-28",
                        ),
                        supported=@ciallo_mcp.supported_protocol_versions,
                      ),
                    ),
                  )
                  continue
                } else {
                  (@ciallo_mcp.McpEra::Legacy, pinned_leg)
                }
              Unpinned =>
                if meth == "initialize" &&
                  !@ciallo_mcp.carries_valid_modern_envelope_claim(params_opt) {
                  if options.legacy_mode == LegacyStdioMode::Reject {
                    let req_ver : String? = match params_opt {
                      Some(p) =>
                        match p.get("protocolVersion") {
                          Some(String(v)) => Some(v)
                          _ => None
                        }
                      None => None
                    }
                    enqueue_frame(
                      outbox,
                      make_jsonrpc_from_protocol_error(
                        req_id,
                        @ciallo_mcp.McpProtocolError::unsupported_protocol_version_list(
                          requested?=req_ver,
                          supported=@ciallo_mcp.modern_protocol_versions,
                        ),
                      ),
                    )
                    continue
                  }
                  let def_ver = server.negotiated_protocol_version()
                  conn_era.val = Legacy(def_ver)
                  (@ciallo_mcp.McpEra::Legacy, def_ver)
                } else if @ciallo_mcp.has_envelope_claim(params_opt) {
                  let pmeta = @ciallo_mcp.extract_params_meta(params_opt).unwrap_or(
                    Map([]),
                  )
                  match @ciallo_mcp.validate_envelope_meta(pmeta) {
                    Some((bad_key, prob)) => {
                      enqueue_frame(
                        outbox,
                        make_jsonrpc_err(
                          req_id,
                          @ciallo_mcp.err_invalid_params,
                          "Invalid params: _meta['\{bad_key}'] \{prob}",
                        ),
                      )
                      continue
                    }
                    None => ()
                  }
                  let claimed = @ciallo_mcp.envelope_claim_version(params_opt).unwrap_or(
                    "",
                  )
                  if !@ciallo_mcp.is_supported_modern_version(claimed) {
                    enqueue_frame(
                      outbox,
                      make_jsonrpc_from_protocol_error(
                        req_id,
                        @ciallo_mcp.McpProtocolError::unsupported_protocol_version_list(
                          requested=claimed,
                          supported=@ciallo_mcp.modern_protocol_versions,
                        ),
                      ),
                    )
                    continue
                  }
                  // `server/discover` answers in Modern WITHOUT pinning so an `'auto'` client
                  // can still fall back to `initialize` on the same pipe if needed.
                  if meth != "server/discover" {
                    conn_era.val = Modern(claimed)
                  }
                  (@ciallo_mcp.McpEra::Modern, claimed)
                } else {
                  if options.legacy_mode == LegacyStdioMode::Reject {
                    enqueue_frame(
                      outbox,
                      make_jsonrpc_from_protocol_error(
                        req_id,
                        @ciallo_mcp.McpProtocolError::unsupported_protocol_version_list(
                          supported=@ciallo_mcp.modern_protocol_versions,
                        ),
                      ),
                    )
                    continue
                  }
                  let def_ver = server.negotiated_protocol_version()
                  conn_era.val = Legacy(def_ver)
                  (@ciallo_mcp.McpEra::Legacy, def_ver)
                }
            }

            // Fast-path `ping` on Legacy/Unpinned ONLY (`ping` is removed in 2026-07-28)
            if meth == "ping" &&
              req_era_override.0 == @ciallo_mcp.McpEra::Legacy {
              enqueue_frame(
                outbox,
                make_jsonrpc_ok(req_id, Json::object(Map([]))),
              )
              continue
            }

            // SEP-1865 `subscriptions/listen` on Modern Stdio (does NOT hold a worker semaphore slot)
            if req_era_override.0 == @ciallo_mcp.McpEra::Modern &&
              meth == "subscriptions/listen" {
              // Validate per-request envelope before opening subscription
              let pmeta_opt = @ciallo_mcp.extract_params_meta(params_opt)
              let env_err : Json? = match pmeta_opt {
                None =>
                  Some(
                    make_jsonrpc_err(
                      req_id, @ciallo_mcp.err_invalid_params, "Invalid params: missing required 2026-07-28 _meta envelope",
                    ),
                  )
                Some(pmeta) =>
                  match @ciallo_mcp.validate_envelope_meta(pmeta) {
                    Some((bad_key, prob)) =>
                      Some(
                        make_jsonrpc_err(
                          req_id,
                          @ciallo_mcp.err_invalid_params,
                          "Invalid params: _meta['\{bad_key}'] \{prob}",
                        ),
                      )
                    None => {
                      let claimed = @ciallo_mcp.envelope_claim_version(
                        params_opt,
                      ).unwrap_or("")
                      if !@ciallo_mcp.is_supported_modern_version(claimed) {
                        Some(
                          make_jsonrpc_from_protocol_error(
                            req_id,
                            @ciallo_mcp.McpProtocolError::unsupported_protocol_version_list(
                              requested=claimed,
                              supported=@ciallo_mcp.modern_protocol_versions,
                            ),
                          ),
                        )
                      } else {
                        None
                      }
                    }
                  }
              }
              match env_err {
                Some(ej) => {
                  enqueue_frame(outbox, ej)
                  continue
                }
                None => ()
              }
              let effective_max_subs = match options.max_subscriptions {
                Some(m) if m > 0 => m
                _ => server.max_subscriptions()
              }
              if active_stdio_subs.length() >= effective_max_subs {
                enqueue_frame(
                  outbox,
                  make_jsonrpc_err(
                    req_id, @ciallo_mcp.err_internal_error, "Subscription limit reached",
                  ),
                )
                continue
              }
              let filter_res : Result[
                @ciallo_mcp.SubscriptionFilter,
                @ciallo_mcp.McpProtocolError,
              ] = Ok(@ciallo_mcp.parse_subscription_filter(params_opt)) catch {
                perr => Err(perr)
              }
              let requested = match filter_res {
                Ok(f) => f
                Err(perr) => {
                  enqueue_frame(
                    outbox,
                    make_jsonrpc_from_protocol_error(req_id, perr),
                  )
                  continue
                }
              }
              let honored = @ciallo_mcp.honored_subscription_filter(
                requested,
                server.capabilities_json(),
              )
              enqueue_frame(
                outbox,
                @ciallo_mcp.make_subscription_ack(req_id, honored),
              )
              if honored.is_empty() {
                enqueue_frame(
                  outbox,
                  @ciallo_mcp.make_subscription_close_result(
                    req_id,
                    server.server_info(),
                  ),
                )
              } else {
                active_stdio_subs[req_key] = (req_id, honored)
              }
              continue
            }

            // Non-blocking admission control (`max_pending`): reject overload immediately without blocking Reader
            if in_flight_count.val >= max_pend {
              enqueue_frame(
                outbox,
                make_jsonrpc_err(
                  req_id, @ciallo_mcp.err_server_overloaded, "Server overloaded: too many pending requests",
                ),
              )
              continue
            }

            // Spawn Worker coroutine; `sem.acquire()` happens INSIDE the worker so Reader stays free
            // to read `notifications/cancelled`, `ping`, and client RPC responses!
            in_flight_count.val = in_flight_count.val + 1
            let finished = Ref(false)
            let task = worker_group.spawn(allow_failure=true, () => {
              defer {
                finished.val = true
                in_flight.remove(req_key)
                in_flight_count.val = in_flight_count.val - 1
                if in_flight_count.val == 0 {
                  drain_cond.broadcast()
                }
              }
              sem.acquire()
              defer sem.release()
              let resp_holder : Ref[Json?] = Ref(None)
              let timed_out = Ref(false)
              let run_one = async fn() {
                @async.with_task_group(bg_group => {
                  let exec_ctx = @runtime.ExecutionContext::ExecutionContext(schedule_fn=bg_fn => {
                    bg_group.spawn_bg(allow_failure=true, bg_fn)
                  })
                  let detailed = server.handle_jsonrpc_detailed(
                    msg_json,
                    env~,
                    exec_ctx~,
                    headers=base_headers,
                    transport=@ciallo_mcp.McpTransport::Stdio,
                    era_override=req_era_override,
                    on_notification=n => enqueue_frame(outbox, n),
                    request_client~,
                  )
                  if meth == "initialize" &&
                    detailed.era == @ciallo_mcp.McpEra::Legacy {
                    match detailed.response {
                      Some(Object(root)) =>
                        match root.get("result") {
                          Some(Object(r)) =>
                            match r.get("protocolVersion") {
                              Some(String(v)) => conn_era.val = Legacy(v)
                              _ => ()
                            }
                          _ => ()
                        }
                      _ => ()
                    }
                  }
                  resp_holder.val = detailed.response
                })
              }
              match options.request_timeout_ms {
                Some(ms) =>
                  match @async.with_timeout_opt(ms, run_one) {
                    Some(_) => ()
                    None => timed_out.val = true
                  }
                None => run_one()
              }
              if @async.is_being_cancelled() {
                return
              }
              if timed_out.val {
                enqueue_frame(
                  outbox,
                  make_jsonrpc_err(
                    req_id, @ciallo_mcp.err_internal_error, "Request timed out",
                  ),
                )
              } else {
                match resp_holder.val {
                  Some(resp_json) => enqueue_frame(outbox, resp_json)
                  None => ()
                }
              }
            })
            if !finished.val {
              in_flight[req_key] = task
            }
          }
        }
      }
      // On EOF, wait for in-flight workers up to shutdown_timeout_ms
      if in_flight_count.val > 0 {
        let drained = @async.with_timeout_opt(options.shutdown_timeout_ms, () => {
          while in_flight_count.val > 0 {
            drain_cond.wait()
          }
        })
        if drained is None {
          in_flight.each((_k, t) => t.cancel())
        }
      }
    }) catch {
      _ => ()
    }

    // Emit graceful close frames for any open 2026 `subscriptions/listen` streams before closing outbox
    server.unsubscribe_events(bus_sub_token)
    active_stdio_subs.each((_key, entry) => {
      let (sub_id, _honored) = entry
      enqueue_frame(
        outbox,
        @ciallo_mcp.make_subscription_close_result(sub_id, server.server_info()),
      )
    })
    active_stdio_subs.clear()

    // All workers drained -> close outbox and wait for Writer to flush every queued frame
    outbox.close()
    ignore(writer_task.wait())
  })
}
