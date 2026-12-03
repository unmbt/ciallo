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
    @ciallo_mcp.McpProtocolError::.. =>
      make_jsonrpc_err(id, @ciallo_mcp.err_internal_error, "Protocol error")
  }
}

///|
fn enqueue_frame(outbox : @aqueue.Queue[Bytes], msg : Json) -> Unit {
  ignore(outbox.try_put(encode_jsonrpc_frame(msg)) catch { _ => false })
}

///|
/// Reliable async enqueue for terminal JSON-RPC responses and subscription close frames,
/// applying backpressure when the bounded outbox is full so terminal frames are never silently dropped.
async fn send_frame_reliable(outbox : @aqueue.Queue[Bytes], msg : Json) -> Unit {
  outbox.put(encode_jsonrpc_frame(msg)) catch {
    _ => ()
  }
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
    kind=@aqueue.Kind::Blocking(512),
  )
  let max_conc = if options.max_concurrency > 0 {
    options.max_concurrency
  } else {
    1
  }
  let max_pend = if options.max_pending > 0 { options.max_pending } else { 1 }
  let sem = @semaphore.Semaphore::Semaphore(max_conc)
  let in_flight : Map[String, (Int32, () -> Unit)] = Map([])
  let next_worker_slot = Ref(1)
  let in_flight_count = Ref(0)
  let drain_cond = @async.Cond::Cond()
  let shutting_down = Ref(false)
  let shutdown_cond = @async.Cond::Cond()
  let pending_client_requests : Map[String, @aqueue.Queue[Json]] = Map([])
  let next_server_req_id = Ref(1)
  let conn_era : Ref[StdioConnEra] = Ref(Unpinned)
  let active_stdio_subs : Map[String, (Json, @ciallo_mcp.SubscriptionFilter)] = Map([],
  )

  // Isolate per-connection session state (subscribed URIs, log level, notification sink,
  // negotiated protocol version) so concurrent Stdio / HTTP connections never collide.
  let session = server.new_session()
  session.set_notification_sink(msg => {
    match conn_era.val {
      Modern(_) =>
        if !is_subscription_gated_change_notification(msg) {
          enqueue_frame(outbox, msg)
        }
      _ => enqueue_frame(outbox, msg)
    }
  })
  let session_token = server.register_session(session)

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
    let deadline_ms = @async.now() +
      options.client_request_timeout_ms.to_int64()
    let send_rem = (deadline_ms - @async.now()).to_int()
    if send_rem <= 0 {
      raise @ciallo_mcp.McpProtocolError::internal_error(
        "Client request '\{meth}' timed out after \{options.client_request_timeout_ms}ms",
      )
    }
    let sent = @async.with_timeout_opt(send_rem, () => {
      outbox.put(encode_jsonrpc_frame(Json::object(req_obj))) catch {
        _ => return false
      }
      true
    }) catch {
      err =>
        raise @ciallo_mcp.McpProtocolError::internal_error(
          "Failed enqueueing client request '\{meth}': \{Repr(err)}",
        )
    }
    match sent {
      Some(true) => ()
      Some(false) =>
        raise @ciallo_mcp.McpProtocolError::internal_error(
          "Stdio outbox closed while sending client request '\{meth}'",
        )
      None =>
        raise @ciallo_mcp.McpProtocolError::internal_error(
          "Timed out enqueueing client request '\{meth}' after \{options.client_request_timeout_ms}ms",
        )
    }
    let recv_rem = (deadline_ms - @async.now()).to_int()
    if recv_rem <= 0 {
      raise @ciallo_mcp.McpProtocolError::internal_error(
        "Client request '\{meth}' timed out after \{options.client_request_timeout_ms}ms",
      )
    }
    let reply_opt = @async.with_timeout_opt(recv_rem, () => reply_q.get()) catch {
      err =>
        raise @ciallo_mcp.McpProtocolError::internal_error(
          "Client request '\{meth}' failed: \{Repr(err)}",
        )
    }
    let reply = match reply_opt {
      Some(r) => r
      None =>
        raise @ciallo_mcp.McpProtocolError::internal_error(
          "Client request '\{meth}' timed out after \{options.client_request_timeout_ms}ms",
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
    server.unregister_session(session_token)
    session.clear_notification_sink()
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
    let reader_task_cancel : Ref[(() -> Unit)?] = Ref(None)
    let writer_done = Ref(false)
    let writer_cond = @async.Cond::Cond()
    // Stage 3: Dedicated Writer coroutine (sole owner of `writer`).
    // Protected from outer cancellation so queued responses & close frames flush cleanly
    // on SIGINT/SIGTERM up to `shutdown_timeout_ms`.
    ignore(
      io_group.spawn(allow_failure=true, () => {
        @async.protect_from_cancel(() => {
          defer {
            writer_done.val = true
            writer_cond.broadcast()
          }
          @async.with_task_group(w_group => {
            let wt = w_group.spawn(allow_failure=true, () => {
              for ;; {
                let frame = outbox.get() catch { _ => break }
                writer.write(frame) catch {
                  _ => {
                    // Broken stdout pipe: signal reader to stop promptly
                    match reader_task_cancel.val {
                      Some(f) => f()
                      None => ()
                    }
                    break
                  }
                }
              }
            })
            w_group.spawn_bg(no_wait=true, allow_failure=true, () => {
              while !shutting_down.val {
                shutdown_cond.wait()
              }
              // Wait up to 2x shutdown_timeout_ms (clamped to avoid Int32 overflow)
              let flush_budget = if options.shutdown_timeout_ms > 500_000_000 {
                1_000_000_000
              } else if options.shutdown_timeout_ms > 0 {
                options.shutdown_timeout_ms * 2
              } else {
                1000
              }
              @async.sleep(flush_budget)
              wt.cancel()
            })
            ignore(wt.wait())
          }) catch {
            _ => ()
          }
        })
      }),
    )

    // Emit graceful close frames for any open 2026 `subscriptions/listen` streams and flush outbox
    // in a `defer @async.protect_from_cancel` so BOTH EOF and sticky SIGINT/SIGTERM cancellation
    // drain active workers first, then emit close frames and wait for Writer via `writer_cond`
    // (never `writer_task.wait()`, which raises `WaitedTaskAlreadyCancelled` under group cancellation).
    defer @async.protect_from_cancel(() => {
      server.unsubscribe_events(bus_sub_token)
      let subs_to_close : Array[Json] = []
      active_stdio_subs.each((_key, entry) => subs_to_close.push(entry.0))
      active_stdio_subs.clear()
      for sub_id in subs_to_close {
        send_frame_reliable(
          outbox,
          @ciallo_mcp.make_subscription_close_result(
            sub_id,
            server.server_info(),
          ),
        )
      }
      outbox.close()
      while !writer_done.val {
        writer_cond.wait()
      }
    })

    // Stage 1 + 2: Reader coroutine + Bounded Worker pool
    @async.with_task_group(worker_group => {
      defer {
        shutting_down.val = true
        shutdown_cond.broadcast()
        // Immediately wake any legacy server->client RPC blocked on stdin
        pending_client_requests.each((_k, q) => q.close())
        pending_client_requests.clear()
      }
      let reader_task = worker_group.spawn(allow_failure=true, () => {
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
              if obj.get("jsonrpc") != Some(Json::string("2.0")) {
                enqueue_frame(
                  outbox,
                  make_jsonrpc_err(
                    obj.get("id").unwrap_or(Json::null()),
                    @ciallo_mcp.err_invalid_request,
                    "Invalid Request: jsonrpc must be \"2.0\"",
                  ),
                )
                continue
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
                                Some((_, cancel_fn)) => cancel_fn()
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
                      session~,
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
                    match @ciallo_mcp.envelope_claim_version(params_opt) {
                      Some(claimed_v) =>
                        enqueue_frame(
                          outbox,
                          make_jsonrpc_from_protocol_error(
                            req_id,
                            @ciallo_mcp.McpProtocolError::unsupported_protocol_version_list(
                              requested=claimed_v,
                              supported=@ciallo_mcp.supported_protocol_versions,
                            ),
                          ),
                        )
                      None =>
                        enqueue_frame(
                          outbox,
                          make_jsonrpc_err(
                            req_id, @ciallo_mcp.err_invalid_params, "Invalid params: _meta[\"io.modelcontextprotocol/protocolVersion\"] must be a string",
                          ),
                        )
                    }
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
              let my_slot = next_worker_slot.val
              next_worker_slot.val = my_slot + 1
              in_flight_count.val = in_flight_count.val + 1
              let finished = Ref(false)
              let explicitly_cancelled = Ref(false)
              let cancel_work_ref : Ref[(() -> Unit)?] = Ref(None)
              let task = worker_group.spawn(allow_failure=true, () => {
                defer {
                  finished.val = true
                  match in_flight.get(req_key) {
                    Some((sid, _)) if sid == my_slot =>
                      in_flight.remove(req_key)
                    _ => ()
                  }
                  in_flight_count.val = in_flight_count.val - 1
                  if in_flight_count.val == 0 {
                    drain_cond.broadcast()
                  }
                }
                sem.acquire()
                defer sem.release()
                if explicitly_cancelled.val || @async.is_being_cancelled() {
                  return
                }
                // ADR-012 / ADR-014: shield active in-flight work from outer SIGINT/SIGTERM
                // while running the actual handler in a NON-SHIELDED child coroutine so
                // `request_timeout_ms`, `notifications/cancelled`, and `shutdown_timeout_ms`
                // all operate deterministically.
                @async.protect_from_cancel(() => {
                  let resp_holder : Ref[Json?] = Ref(None)
                  let timed_out = Ref(false)
                  let work_aborted = Ref(false)
                  @async.with_task_group(w_group => {
                    let work_task = w_group.spawn(allow_failure=true, () => {
                      let run_one = async fn() {
                        @async.with_task_group(bg_group => {
                          let exec_ctx = @runtime.ExecutionContext::ExecutionContext(schedule_fn=bg_fn => {
                              bg_group.spawn_bg(allow_failure=true, bg_fn)
                            },
                          )
                          let detailed = server.handle_jsonrpc_detailed(
                            msg_json,
                            env~,
                            exec_ctx~,
                            headers=base_headers,
                            transport=@ciallo_mcp.McpTransport::Stdio,
                            era_override=req_era_override,
                            session~,
                            on_notification=n => {
                              match conn_era.val {
                                Modern(_) =>
                                  if !is_subscription_gated_change_notification(
                                      n,
                                    ) {
                                    enqueue_frame(outbox, n)
                                  }
                                _ => enqueue_frame(outbox, n)
                              }
                            },
                            request_client~,
                          )
                          if meth == "initialize" &&
                            detailed.era == @ciallo_mcp.McpEra::Legacy {
                            match detailed.response {
                              Some(Object(root)) =>
                                match root.get("result") {
                                  Some(Object(r)) =>
                                    match r.get("protocolVersion") {
                                      Some(String(v)) =>
                                        conn_era.val = Legacy(v)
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
                        work_aborted.val = true
                      }
                    })
                    cancel_work_ref.val = Some(() => work_task.cancel())
                    if explicitly_cancelled.val {
                      work_task.cancel()
                    }
                    w_group.spawn_bg(no_wait=true, allow_failure=true, () => {
                      while !shutting_down.val {
                        shutdown_cond.wait()
                      }
                      @async.sleep(options.shutdown_timeout_ms)
                      work_aborted.val = true
                      work_task.cancel()
                    })
                    work_task.wait() catch {
                      _ => work_aborted.val = true
                    }
                  }) catch {
                    _ => work_aborted.val = true
                  }
                  if explicitly_cancelled.val || work_aborted.val {
                    return
                  }
                  if timed_out.val {
                    send_frame_reliable(
                      outbox,
                      make_jsonrpc_err(
                        req_id, @ciallo_mcp.err_internal_error, "Request timed out",
                      ),
                    )
                  } else {
                    match resp_holder.val {
                      Some(resp_json) => send_frame_reliable(outbox, resp_json)
                      None => ()
                    }
                  }
                })
              })
              if !finished.val {
                in_flight[req_key] = (
                  my_slot,
                  () => {
                    explicitly_cancelled.val = true
                    match cancel_work_ref.val {
                      Some(f) => f()
                      None => task.cancel()
                    }
                  },
                )
              }
            }
          }
        }
      })
      reader_task_cancel.val = Some(() => reader_task.cancel())
      ignore(reader_task.wait())
      // Reader finished (EOF or broken stdout): mark shutdown and wait for in-flight workers up to shutdown_timeout_ms
      shutting_down.val = true
      shutdown_cond.broadcast()
      pending_client_requests.each((_k, q) => q.close())
      pending_client_requests.clear()
      if in_flight_count.val > 0 {
        let drained = @async.with_timeout_opt(options.shutdown_timeout_ms, () => {
          while in_flight_count.val > 0 {
            drain_cond.wait()
          }
        })
        if drained is None {
          in_flight.each((_k, entry) => (entry.1)())
        }
      }
    })
  })
}
