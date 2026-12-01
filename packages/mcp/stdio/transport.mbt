///|
fn make_jsonrpc_ok(id : Json, result : Json) -> Json {
  Json::object(
    Map([("jsonrpc", Json::string("2.0")), ("id", id), ("result", result)]),
  )
}

///|
fn make_jsonrpc_err(id : Json, code : Int32, message : String) -> Json {
  Json::object(
    Map([
      ("jsonrpc", Json::string("2.0")),
      ("id", id),
      (
        "error",
        Json::object(
          Map([
            ("code", Json::number(code.to_double())),
            ("message", Json::string(message)),
          ]),
        ),
      ),
    ]),
  )
}

///|
fn enqueue_frame(outbox : @aqueue.Queue[Bytes], msg : Json) -> Unit {
  ignore(outbox.try_put(encode_jsonrpc_frame(msg)) catch { _ => false })
}

///|
/// Runs the 3-stage concurrent MCP Stdio transport over any `@io.BinaryReader` / `@io.BinaryWriter`
/// (supports `@io.memory_pipe()` for deterministic cross-target tests, as well as real stdio streams).
///
/// Architecture:
/// 1. Single Reader coroutine: bounded line framing, `-32600`/`-32700` self-recovery,
///    inbound client response correlation (bidirectional RPC), immediate `notifications/cancelled`
///    cancellation, semaphore-bypassing `ping`, and non-blocking `max_pending` admission (`-32000`).
/// 2. Bounded Worker pool: inner `Semaphore(max_concurrency)` acquisition, per-request `TaskGroup`
///    + `ExecutionContext(schedule_fn=...)`, optional `request_timeout_ms`, silent drop on cancel.
/// 3. Single Writer coroutine: sequential exclusive writes to `writer` via `outbox`.
/// 4. ADR-012 non-shielded child-coroutine graceful drain + reverse `app.stop_lifecycles()`.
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

  server.set_notification_sink(msg => enqueue_frame(outbox, msg))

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

            // Case A: Inbound JSON-RPC Response to a server->client RPC (has id, no method)
            if meth_opt is None {
              match id_opt {
                Some(resp_id) =>
                  match request_id_key(resp_id) {
                    Some(key) =>
                      match pending_client_requests.get(key) {
                        Some(q) =>
                          ignore(q.try_put(msg_json) catch { _ => false })
                        None => ()
                      }
                    None => ()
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
                match obj.get("params") {
                  Some(Object(p)) =>
                    match p.get("requestId") {
                      Some(cancel_id) =>
                        match request_id_key(cancel_id) {
                          Some(key) =>
                            match in_flight.get(key) {
                              Some(task) => task.cancel()
                              None => ()
                            }
                          None => ()
                        }
                      None => ()
                    }
                  _ => ()
                }
              } else {
                // Other notifications (e.g. notifications/initialized) run promptly
                ignore(
                  server.handle_jsonrpc(
                    msg_json,
                    env~,
                    headers=base_headers,
                    transport=@ciallo_mcp.McpTransport::Stdio,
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

            // Fast-path `ping`: bypasses worker semaphore so liveness checks stay responsive under saturation
            if meth == "ping" {
              enqueue_frame(
                outbox,
                make_jsonrpc_ok(req_id, Json::object(Map([]))),
              )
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
                  resp_holder.val = server.handle_jsonrpc(
                    msg_json,
                    env~,
                    exec_ctx~,
                    headers=base_headers,
                    transport=@ciallo_mcp.McpTransport::Stdio,
                    on_notification=n => enqueue_frame(outbox, n),
                    request_client~,
                  )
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

    // All workers drained -> close outbox and wait for Writer to flush every queued frame
    outbox.close()
    ignore(writer_task.wait())
  })
}
