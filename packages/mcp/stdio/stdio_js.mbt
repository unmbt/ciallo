///|
#external
priv type JsStdinHandle

///|
#external
priv type JsSignalGuard

///|
extern "js" fn js_open_stdin() -> JsStdinHandle =
  #| () => {
  #|   const stdin = globalThis.process.stdin;
  #|   let closed = false;
  #|   let ctrl = null;
  #|   const cleanup = () => {
  #|     stdin.off("data", onData);
  #|     stdin.off("end", onEnd);
  #|     stdin.off("close", onEnd);
  #|     stdin.off("error", onError);
  #|     if (typeof stdin.pause === "function") stdin.pause();
  #|   };
  #|   const finish = () => {
  #|     if (closed) return;
  #|     closed = true;
  #|     cleanup();
  #|     try { if (ctrl) ctrl.close(); } catch (_) {}
  #|   };
  #|   const onData = (chunk) => {
  #|     if (closed || !ctrl) return;
  #|     let bytes;
  #|     if (chunk instanceof Uint8Array) {
  #|       bytes = new Uint8Array(chunk);
  #|     } else {
  #|       bytes = new TextEncoder().encode(String(chunk));
  #|     }
  #|     try { ctrl.enqueue(bytes); } catch (_) { finish(); }
  #|   };
  #|   const onEnd = () => finish();
  #|   const onError = (err) => {
  #|     if (closed) return;
  #|     closed = true;
  #|     cleanup();
  #|     try { if (ctrl) ctrl.error(err); } catch (_) {}
  #|   };
  #|   const stream = new ReadableStream({
  #|     start(controller) {
  #|       ctrl = controller;
  #|       stdin.on("data", onData);
  #|       stdin.on("end", onEnd);
  #|       stdin.on("close", onEnd);
  #|       stdin.on("error", onError);
  #|       if (typeof stdin.resume === "function") stdin.resume();
  #|     },
  #|     cancel() {
  #|       finish();
  #|     },
  #|   });
  #|   return { stream, close: finish };
  #| }

///|
extern "js" fn js_stdin_stream(
  handle : JsStdinHandle,
) -> @js_async.JsReadableStream =
  #| (h) => h.stream

///|
extern "js" fn js_stdin_close(handle : JsStdinHandle) -> Unit =
  #| (h) => { try { h.close(); } catch (_) {} }

///|
extern "js" fn js_write_stdout_promise(
  bytes : Bytes,
  offset : Int32,
  len : Int32,
  signal : @js_async.AbortSignal,
) -> @js_async.Promise[Int32] =
  #| (bytes, offset, len, signal) => new Promise((resolve, reject) => {
  #|   const stdout = globalThis.process.stdout;
  #|   if (signal && signal.aborted) {
  #|     reject(new Error("stdout write aborted"));
  #|     return;
  #|   }
  #|   const slice = bytes.subarray(offset, offset + len);
  #|   let settled = false;
  #|   let writeDone = false;
  #|   let writeOk = false;
  #|   let cbDone = false;
  #|   const finish = (err) => {
  #|     if (settled) return;
  #|     settled = true;
  #|     stdout.off("error", onError);
  #|     stdout.off("drain", onDrain);
  #|     stdout.off("close", onClose);
  #|     if (signal) signal.removeEventListener("abort", onAbort);
  #|     if (err) {
  #|       reject(err);
  #|     } else {
  #|       resolve(len);
  #|     }
  #|   };
  #|   const onError = (err) => finish(err);
  #|   const onDrain = () => finish(null);
  #|   const onClose = () => finish(new Error("stdout closed"));
  #|   const onAbort = () => finish(new Error("stdout write aborted"));
  #|   stdout.once("error", onError);
  #|   stdout.once("close", onClose);
  #|   if (signal) signal.addEventListener("abort", onAbort, { once: true });
  #|   const ok = stdout.write(slice, (err) => {
  #|     if (err) {
  #|       finish(err);
  #|     } else {
  #|       cbDone = true;
  #|       if (writeDone && writeOk) finish(null);
  #|     }
  #|   });
  #|   writeOk = ok;
  #|   writeDone = true;
  #|   if (ok) {
  #|     if (cbDone) finish(null);
  #|   } else {
  #|     stdout.once("drain", onDrain);
  #|   }
  #| })

///|
extern "js" fn js_install_signal_handlers(
  on_shutdown : () -> Unit,
) -> JsSignalGuard =
  #| (on_shutdown) => {
  #|   const proc = globalThis.process;
  #|   if (!proc || typeof proc.on !== "function") return null;
  #|   const handler = () => { try { on_shutdown(); } catch (_) {} };
  #|   proc.once("SIGINT", handler);
  #|   proc.once("SIGTERM", handler);
  #|   return { proc, handler };
  #| }

///|
extern "js" fn js_remove_signal_handlers(guard_handle : JsSignalGuard) -> Unit =
  #| (g) => {
  #|   if (!g || !g.proc) return;
  #|   g.proc.off("SIGINT", g.handler);
  #|   g.proc.off("SIGTERM", g.handler);
  #| }

///|
priv struct JsStdoutWriter {
  controller : @io.BinaryWriterController
}

///|
fn JsStdoutWriter::new() -> JsStdoutWriter {
  { controller: @io.BinaryWriterController::BinaryWriterController(), }
}

///|
impl @io.BinaryWriterImpl for JsStdoutWriter with fn name(_self) -> String {
  "js-process-stdout"
}

///|
impl @io.BinaryWriterImpl for JsStdoutWriter with fn get_controller(self) -> @io.BinaryWriterController {
  self.controller
}

///|
impl @io.BinaryWriterImpl for JsStdoutWriter with fn raw_write_impl(
  _self,
  bytes,
  offset~,
  len~,
) -> Int32 {
  if len <= 0 {
    return 0
  }
  @js_async.run_promise(signal => {
    js_write_stdout_promise(bytes, offset, len, signal)
  })
}

///|
impl @io.BinaryWriterImpl for JsStdoutWriter with fn flush_partial_data(_self) -> Unit {
  ()
}

///|
impl @io.BinaryWriter for JsStdoutWriter

///|
/// Starts the MCP Stdio server bound to Node.js / Bun `process.stdin` and `process.stdout`.
/// Handles `drain` backpressure, `EPIPE`, and `SIGINT`/`SIGTERM` graceful shutdown.
pub async fn serve_stdio(
  server : @ciallo_mcp.McpServer,
  options~ : StdioServerOptions = StdioServerOptions::StdioServerOptions(),
  env? : @runtime.Env,
) -> Unit {
  let stdin_handle = js_open_stdin()
  let reader = @js_async.ReadableStream::from_js(js_stdin_stream(stdin_handle))
  let writer = JsStdoutWriter::new()
  let sig_guard : JsSignalGuard? = if options.install_signal_handlers {
    Some(js_install_signal_handlers(() => js_stdin_close(stdin_handle)))
  } else {
    None
  }
  defer {
    match sig_guard {
      Some(g) => js_remove_signal_handlers(g)
      None => ()
    }
    reader.close()
    js_stdin_close(stdin_handle)
  }
  let resolved_env = match env {
    Some(e) => e
    None => env_from_process()
  }
  serve_io(server, reader, writer, options~, env=resolved_env)
}
