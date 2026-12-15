///|
/// JavaScript target dual-mode MySQL transport & driver:
/// 1. Default zero-npm Node.js / Bun TCP+STARTTLS transport via dynamic `import("node:net")` / `import("node:tls")`
///    running the pure MoonBit MySQL wire protocol without polluting Cloudflare Workers static bundles.
/// 2. Optional `JsMysqlDriver` bridge wrapping npm `mysql2/promise` Pool/Connection or Cloudflare Hyperdrive.

///|
#external
priv type JsMysqlSocket

///|
extern "js" fn js_mysql_tcp_connect(
  host : String,
  port : Int32,
  timeout_ms : Int32,
) -> @js_async.Promise[JsMysqlSocket] =
  #| async (host, port, timeoutMs) => {
  #|   const netMod = await import("node:net");
  #|   const net = netMod.default || netMod;
  #|   const chunks = [];
  #|   const waiters = [];
  #|   let closed = false;
  #|   let lastErr = null;
  #|   let tlsActive = false;
  #|   const wake = () => {
  #|     while (waiters.length > 0 && (chunks.length > 0 || closed || lastErr)) {
  #|       const w = waiters.shift();
  #|       if (chunks.length > 0) w.resolve(chunks.shift());
  #|       else if (lastErr) w.reject(lastErr);
  #|       else w.resolve(null);
  #|     }
  #|   };
  #|   let activeSock = null;
  #|   const attachListeners = (s) => {
  #|     const onData = (buf) => {
  #|       const u8 = buf instanceof Uint8Array
  #|         ? new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength)
  #|         : new TextEncoder().encode(String(buf));
  #|       chunks.push(u8);
  #|       wake();
  #|     };
  #|     const onError = (err) => { lastErr = err; wake(); };
  #|     const onClose = () => { closed = true; wake(); };
  #|     s.on("data", onData);
  #|     s.on("error", onError);
  #|     s.on("close", onClose);
  #|     s.on("end", onClose);
  #|     return () => {
  #|       s.off("data", onData);
  #|       s.off("error", onError);
  #|       s.off("close", onClose);
  #|       s.off("end", onClose);
  #|     };
  #|   };
  #|   let detach = null;
  #|   const rawSock = await new Promise((resolve, reject) => {
  #|     let settled = false;
  #|     const s = net.createConnection({ host, port });
  #|     let timer = null;
  #|     if (timeoutMs > 0) {
  #|       timer = setTimeout(() => {
  #|         if (!settled) {
  #|           settled = true;
  #|           try { s.destroy(); } catch (_) {}
  #|           reject(new Error(`MySQL TCP connect timed out after ${timeoutMs}ms`));
  #|         }
  #|       }, timeoutMs);
  #|     }
  #|     const clearT = () => { if (timer !== null) { clearTimeout(timer); timer = null; } };
  #|     s.once("connect", () => {
  #|       if (!settled) { settled = true; clearT(); resolve(s); }
  #|     });
  #|     s.once("error", (err) => {
  #|       if (!settled) { settled = true; clearT(); reject(err); }
  #|     });
  #|   });
  #|   activeSock = rawSock;
  #|   detach = attachListeners(rawSock);
  #|   return {
  #|     write(bytes) {
  #|       return new Promise((resolve, reject) => {
  #|         if (closed) { reject(new Error("MySQL JS socket closed")); return; }
  #|         activeSock.write(bytes, (err) => (err ? reject(err) : resolve()));
  #|       });
  #|     },
  #|     read() {
  #|       if (chunks.length > 0) return Promise.resolve(chunks.shift());
  #|       if (lastErr) return Promise.reject(lastErr);
  #|       if (closed) return Promise.resolve(null);
  #|       return new Promise((resolve, reject) => waiters.push({ resolve, reject }));
  #|     },
  #|     async upgradeTls(servername) {
  #|       if (tlsActive) return;
  #|       const tlsMod = await import("node:tls");
  #|       const tls = tlsMod.default || tlsMod;
  #|       if (detach) { detach(); detach = null; }
  #|       const tlsOpts = { socket: activeSock };
  #|       if (servername && typeof net.isIP === "function" && net.isIP(servername) === 0) {
  #|         tlsOpts.servername = servername;
  #|       }
  #|       await new Promise((resolve, reject) => {
  #|         let settled = false;
  #|         let timer = null;
  #|         const ts = tls.connect(tlsOpts);
  #|         const clearT = () => { if (timer !== null) { clearTimeout(timer); timer = null; } };
  #|         const onError = (err) => {
  #|           if (!settled) {
  #|             settled = true;
  #|             clearT();
  #|             try { ts.destroy(); } catch (_) {}
  #|             reject(err);
  #|           }
  #|         };
  #|         const onClose = () => {
  #|           if (!settled) {
  #|             settled = true;
  #|             clearT();
  #|             reject(new Error("MySQL TLS handshake closed before completion"));
  #|           }
  #|         };
  #|         if (timeoutMs > 0) {
  #|           timer = setTimeout(() => {
  #|             if (!settled) {
  #|               settled = true;
  #|               try { ts.destroy(); } catch (_) {}
  #|               reject(new Error(`MySQL TLS handshake timed out after ${timeoutMs}ms`));
  #|             }
  #|           }, timeoutMs);
  #|         }
  #|         ts.once("secureConnect", () => {
  #|           if (!settled) {
  #|             settled = true;
  #|             clearT();
  #|             ts.off("error", onError);
  #|             ts.off("close", onClose);
  #|             ts.off("end", onClose);
  #|             tlsActive = true;
  #|             activeSock = ts;
  #|             detach = attachListeners(ts);
  #|             resolve();
  #|           }
  #|         });
  #|         ts.once("error", onError);
  #|         ts.once("close", onClose);
  #|         ts.once("end", onClose);
  #|       });
  #|     },
  #|     isTls() { return tlsActive; },
  #|     close() {
  #|       closed = true;
  #|       try { activeSock.destroy(); } catch (_) {}
  #|       wake();
  #|     },
  #|   };
  #| }

///|
extern "js" fn js_mysql_sock_write(
  sock : JsMysqlSocket,
  payload : Bytes,
) -> @js_async.Promise[Unit] =
  #| (sock, payload) => sock.write(payload)

///|
extern "js" fn js_mysql_sock_read(
  sock : JsMysqlSocket,
) -> @js_async.Promise[Bytes?] =
  #| (sock) => sock.read()

///|
extern "js" fn js_mysql_sock_upgrade_tls(
  sock : JsMysqlSocket,
  host : String,
) -> @js_async.Promise[Unit] =
  #| (sock, host) => sock.upgradeTls(host)

///|
extern "js" fn js_mysql_sock_is_tls(sock : JsMysqlSocket) -> Bool =
  #| (sock) => sock.isTls()

///|
extern "js" fn js_mysql_sock_close(sock : JsMysqlSocket) -> Unit =
  #| (sock) => sock.close()

///|
priv struct JsTcpMysqlTransport {
  sock : JsMysqlSocket
}

///|
impl MysqlTransport for JsTcpMysqlTransport with fn write_all(self, payload) -> Unit raise @codec.DataError {
  js_mysql_sock_write(self.sock, payload).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "JS MySQL TCP write failed: \{err}",
      )
  }
}

///|
impl MysqlTransport for JsTcpMysqlTransport with fn read_chunk(self) -> Bytes? raise @codec.DataError {
  js_mysql_sock_read(self.sock).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "JS MySQL TCP read failed: \{err}",
      )
  }
}

///|
impl MysqlTransport for JsTcpMysqlTransport with fn upgrade_tls(self, host) -> Unit raise @codec.DataError {
  js_mysql_sock_upgrade_tls(self.sock, host).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "JS MySQL TLS upgrade failed for \{host}: \{err}",
      )
  }
}

///|
impl MysqlTransport for JsTcpMysqlTransport with fn is_tls(self) -> Bool {
  js_mysql_sock_is_tls(self.sock)
}

///|
impl MysqlTransport for JsTcpMysqlTransport with fn close(self) -> Unit {
  defer js_mysql_sock_close(self.sock)
  @async.pause()
}

///|
async fn open_default_mysql_transport(
  config : MysqlConfig,
) -> &MysqlTransport raise @codec.DataError {
  let sock = js_mysql_tcp_connect(
    config.host,
    config.port,
    config.connect_timeout_ms,
  ).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "failed to connect JS MySQL \{config.host}:\{config.port}: \{err}",
      )
  }
  let t : JsTcpMysqlTransport = { sock, }
  t as &MysqlTransport
}

///|
pub fn default_mysql_connector() -> MysqlConnector {
  MysqlConnector::MysqlConnector(open=open_default_mysql_transport)
}

///|
/// External JavaScript MySQL2 client/pool handle (`mysql2/promise` Pool or Connection).
#external
pub type JsMysqlClient

///|
extern "js" fn js_mysql2_execute(
  client : JsMysqlClient,
  sql : String,
  params_json : String,
) -> @js_async.Promise[String] =
  #| (client, sql, paramsJson) => {
  #|   const decodeParams = (raw) => {
  #|     const arr = JSON.parse(raw);
  #|     return arr.map((p) => {
  #|       if (p === null || p.t === "null") return null;
  #|       if (p.t === "bool") return p.v ? 1 : 0;
  #|       if (p.t === "i32" || p.t === "f64") return p.v;
  #|       if (p.t === "i64") return String(p.v);
  #|       if (p.t === "text" || p.t === "json") return p.v;
  #|       if (p.t === "bytes") {
  #|         const bin = atob(p.v);
  #|         const u8 = new Uint8Array(bin.length);
  #|         for (let i = 0; i < bin.length; i++) u8[i] = bin.charCodeAt(i);
  #|         return u8;
  #|       }
  #|       return p.v;
  #|     });
  #|   };
  #|   const rawJsonStrings =
  #|     client?.config?.typeCast === false ||
  #|     client?.pool?.config?.connectionConfig?.typeCast === false;
  #|   const utf8Decoder = typeof TextDecoder === "function" ? new TextDecoder("utf-8") : null;
  #|   const decodeUtf8 = (u8) => {
  #|     if (utf8Decoder) return utf8Decoder.decode(u8);
  #|     if (typeof Buffer !== "undefined") return Buffer.from(u8.buffer, u8.byteOffset, u8.byteLength).toString("utf8");
  #|     let s = "";
  #|     for (let i = 0; i < u8.length; i++) s += String.fromCharCode(u8[i]);
  #|     return s;
  #|   };
  #|   const normalizeCell = (v, field) => {
  #|     if (v === null || v === undefined) return { t: "null" };
  #|     const colType = field ? (field.columnType ?? field.type) : undefined;
  #|     if (colType === 245) {
  #|       if (v instanceof Uint8Array) {
  #|         const raw = decodeUtf8(v);
  #|         try { return { t: "json", v: JSON.parse(raw) }; } catch (_) { return { t: "json", v: raw }; }
  #|       }
  #|       if (rawJsonStrings && typeof v === "string") {
  #|         try { return { t: "json", v: JSON.parse(v) }; } catch (_) { return { t: "json", v }; }
  #|       }
  #|       return { t: "json", v };
  #|     }
  #|     if (typeof v === "boolean") return { t: "bool", v };
  #|     if (typeof v === "bigint") return { t: "i64", v: v.toString() };
  #|     if (typeof v === "number") {
  #|       if (Number.isInteger(v) && v >= -2147483648 && v <= 2147483647) {
  #|         return { t: "i32", v };
  #|       }
  #|       if (Number.isInteger(v) && Number.isSafeInteger(v)) {
  #|         return { t: "i64", v: String(v) };
  #|       }
  #|       return { t: "f64", v };
  #|     }
  #|     if (v instanceof Uint8Array) {
  #|       let bin = "";
  #|       for (let i = 0; i < v.length; i++) bin += String.fromCharCode(v[i]);
  #|       return { t: "bytes", v: btoa(bin) };
  #|     }
  #|     if (typeof v === "string") return { t: "text", v };
  #|     if (v instanceof Date) return { t: "text", v: v.toISOString() };
  #|     return { t: "json", v };
  #|   };
  #|   return (async () => {
  #|     try {
  #|       const args = decodeParams(paramsJson);
  #|       const fn = args.length > 0 && typeof client.execute === "function"
  #|         ? client.execute.bind(client)
  #|         : client.query.bind(client);
  #|       const res = await fn(sql, args);
  #|       const result = Array.isArray(res) ? res[0] : res;
  #|       const fields = Array.isArray(res) && Array.isArray(res[1]) ? res[1] : null;
  #|       const fieldNames = fields ? fields.map((f) => String(f.name)) : null;
  #|       if (Array.isArray(result)) {
  #|         const rows = result.map((r) => {
  #|           if (Array.isArray(r)) {
  #|             const cols = fieldNames || r.map((_, i) => String(i));
  #|             const vals = r.map((v, i) => normalizeCell(v, fields ? fields[i] : null));
  #|             return { cols, vals };
  #|           }
  #|           const cols = fieldNames || Object.keys(r || {});
  #|           const vals = cols.map((c, i) => normalizeCell(r[c], fields ? fields[i] : null));
  #|           return { cols, vals };
  #|         });
  #|         return JSON.stringify({
  #|           ok: true,
  #|           affectedRows: rows.length,
  #|           insertId: null,
  #|           rows,
  #|         });
  #|       }
  #|       const affected = typeof result?.affectedRows === "number" ? result.affectedRows : 0;
  #|       const insertId = result?.insertId !== undefined && result?.insertId !== null && Number(result.insertId) > 0
  #|         ? String(result.insertId)
  #|         : null;
  #|       return JSON.stringify({
  #|         ok: true,
  #|         affectedRows: affected,
  #|         insertId,
  #|         rows: [],
  #|       });
  #|     } catch (e) {
  #|       return JSON.stringify({
  #|         ok: false,
  #|         errno: typeof e?.errno === "number" ? e.errno : 0,
  #|         sqlState: typeof e?.sqlState === "string" ? e.sqlState : "HY000",
  #|         code: String(e?.code ?? "MYSQL_JS_ERROR"),
  #|         message: String(e?.message ?? e),
  #|       });
  #|     }
  #|   })();
  #| }

///|
extern "js" fn js_mysql2_get_conn(
  pool : JsMysqlClient,
) -> @js_async.Promise[JsMysqlClient] =
  #| async (pool) => {
  #|   if (pool && typeof pool.getConnection === "function") {
  #|     return await pool.getConnection();
  #|   }
  #|   return pool;
  #| }

///|
extern "js" fn js_mysql2_release_conn(
  pool : JsMysqlClient,
  conn : JsMysqlClient,
  destroy : Bool,
) -> Unit =
  #| (pool, conn, destroy) => {
  #|   if (conn && conn !== pool) {
  #|     try {
  #|       if (destroy && typeof conn.destroy === "function") conn.destroy();
  #|       else if (typeof conn.release === "function") conn.release();
  #|     } catch (_) {}
  #|   }
  #| }

///|
fn encode_js_mysql_params(params : Array[@orm_schema.SqlValue]) -> String {
  let items : Array[Json] = []
  for p in params {
    let obj : Map[String, Json] = Map([])
    match p {
      @orm_schema.SqlValue::Null => obj["t"] = Json::string("null")
      @orm_schema.SqlValue::Bool(v) => {
        obj["t"] = Json::string("bool")
        obj["v"] = Json::boolean(v)
      }
      @orm_schema.SqlValue::Int32(v) => {
        obj["t"] = Json::string("i32")
        obj["v"] = Json::number(v.to_double())
      }
      @orm_schema.SqlValue::Int64(v) => {
        obj["t"] = Json::string("i64")
        obj["v"] = Json::string(v.to_string())
      }
      @orm_schema.SqlValue::Double(v) => {
        obj["t"] = Json::string("f64")
        obj["v"] = Json::number(v)
      }
      @orm_schema.SqlValue::Text(s) => {
        obj["t"] = Json::string("text")
        obj["v"] = Json::string(s)
      }
      @orm_schema.SqlValue::Json(j) => {
        obj["t"] = Json::string("json")
        obj["v"] = Json::string(j.stringify())
      }
      @orm_schema.SqlValue::Bytes(b) => {
        obj["t"] = Json::string("bytes")
        obj["v"] = Json::string(@base64.encode(b[:]))
      }
    }
    items.push(Json::object(obj))
  }
  Json::array(items).stringify()
}

///|
fn decode_js_mysql_cell(
  cell : Json,
) -> @orm_schema.SqlValue raise @codec.DataError {
  match cell {
    Object(m) =>
      match m.get("t") {
        Some(String("null")) => @orm_schema.SqlValue::Null
        Some(String("bool")) =>
          match m.get("v") {
            Some(True) => @orm_schema.SqlValue::Bool(true)
            _ => @orm_schema.SqlValue::Bool(false)
          }
        Some(String("i32")) =>
          match m.get("v") {
            Some(Number(n, ..)) => @orm_schema.SqlValue::Int32(n.to_int())
            _ => @orm_schema.SqlValue::Null
          }
        Some(String("i64")) =>
          match m.get("v") {
            Some(String(s)) =>
              match (Some(@string.parse_int64(s)) catch { _ => None }) {
                Some(v) => @orm_schema.SqlValue::Int64(v)
                None => @orm_schema.SqlValue::Text(s)
              }
            Some(Number(n, ..)) => @orm_schema.SqlValue::Int64(n.to_int64())
            _ => @orm_schema.SqlValue::Null
          }
        Some(String("f64")) =>
          match m.get("v") {
            Some(Number(n, ..)) => @orm_schema.SqlValue::Double(n)
            _ => @orm_schema.SqlValue::Null
          }
        Some(String("text")) =>
          match m.get("v") {
            Some(String(s)) => @orm_schema.SqlValue::Text(s)
            _ => @orm_schema.SqlValue::Null
          }
        Some(String("json")) =>
          match m.get("v") {
            Some(v) => @orm_schema.SqlValue::Json(v)
            None => @orm_schema.SqlValue::Null
          }
        Some(String("bytes")) =>
          match m.get("v") {
            Some(String(b64)) => {
              let decoded = @base64.decode(b64) catch {
                _ =>
                  raise @codec.DataError::ProtocolError(
                    "invalid base64 payload from JS mysql2 driver",
                  )
              }
              @orm_schema.SqlValue::Bytes(decoded)
            }
            _ => @orm_schema.SqlValue::Bytes(b"")
          }
        _ => @orm_schema.SqlValue::Null
      }
    _ => @orm_schema.SqlValue::Null
  }
}

///|
async fn run_js_mysql2(
  client : JsMysqlClient,
  sql : String,
  params : Array[@orm_schema.SqlValue],
) -> (Array[@orm_schema.SqlRow], @driver.ExecResult) raise @codec.DataError {
  let raw = js_mysql2_execute(client, sql, encode_js_mysql_params(params)).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "JS mysql2 execution failed: \{err}",
      )
  }
  let parsed = @json.parse(raw) catch {
    err =>
      raise @codec.DataError::ProtocolError(
        "invalid JS mysql2 JSON envelope: \{err}",
      )
  }
  guard parsed is Object(root) else {
    raise @codec.DataError::ProtocolError("expected object from JS mysql2")
  }
  if !(root.get("ok") is Some(True)) {
    let errno : UInt32 = match root.get("errno") {
      Some(Number(n, ..)) => n.to_int().reinterpret_as_uint()
      _ => 0U
    }
    let sql_state = match root.get("sqlState") {
      Some(String(s)) => s
      _ => "HY000"
    }
    let message = match root.get("message") {
      Some(String(s)) => s
      _ => "MySQL JS error"
    }
    if errno > 0U {
      raise @proto.map_mysql_error({ error_code: errno, sql_state, message, })
    }
    let code = match root.get("code") {
      Some(String(s)) => s
      _ => "MYSQL_JS_ERROR"
    }
    raise @codec.DataError::BackendError(code~, message~)
  }
  let rows : Array[@orm_schema.SqlRow] = []
  match root.get("rows") {
    Some(Array(raw_rows)) =>
      for r in raw_rows {
        match r {
          Object(rm) => {
            let cols : Array[String] = []
            match rm.get("cols") {
              Some(Array(cs)) =>
                for c in cs {
                  match c {
                    String(name) => cols.push(name)
                    _ => ()
                  }
                }
              _ => ()
            }
            let vals : Array[@orm_schema.SqlValue] = []
            match rm.get("vals") {
              Some(Array(vs)) =>
                for v in vs {
                  vals.push(decode_js_mysql_cell(v))
                }
              _ => ()
            }
            rows.push(@orm_schema.SqlRow::SqlRow(columns=cols, values=vals))
          }
          _ => ()
        }
      }
    _ => ()
  }
  let affected = match root.get("affectedRows") {
    Some(Number(n, ..)) => n.to_int64()
    _ => rows.length().to_int64()
  }
  let last_insert_id : Int64? = match root.get("insertId") {
    Some(String(s)) => Some(@string.parse_int64(s)) catch { _ => None }
    _ => None
  }
  (
    rows,
    @driver.ExecResult::ExecResult(rows_affected=affected, last_insert_id?),
  )
}

///|
/// JavaScript `SqlDriver` bridge for npm `mysql2/promise` Pool/Connection or Cloudflare Hyperdrive.
pub struct JsMysqlDriver {
  priv client : JsMysqlClient
}

///|
pub fn JsMysqlDriver::JsMysqlDriver(client : JsMysqlClient) -> JsMysqlDriver {
  { client, }
}

///|
priv struct JsMysqlTx {
  pool : JsMysqlClient
  conn : JsMysqlClient
  mut closed : Bool
}

///|
impl @driver.SqlTx for JsMysqlTx with fn dialect(_self) -> @dialect.DialectKind {
  @dialect.DialectKind::MySql
}

///|
impl @driver.SqlTx for JsMysqlTx with fn query_rows(self, sql, params) -> Array[
  @orm_schema.SqlRow,
] raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let (rows, _) = run_js_mysql2(self.conn, sql, params)
  rows
}

///|
impl @driver.SqlTx for JsMysqlTx with fn execute(self, sql, params) -> @driver.ExecResult raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let (_, res) = run_js_mysql2(self.conn, sql, params)
  res
}

///|
impl @driver.SqlTx for JsMysqlTx with fn savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let safe = validate_mysql_ident(name)
  ignore(run_js_mysql2(self.conn, "SAVEPOINT `\{safe}`", []))
}

///|
impl @driver.SqlTx for JsMysqlTx with fn release_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let safe = validate_mysql_ident(name)
  ignore(run_js_mysql2(self.conn, "RELEASE SAVEPOINT `\{safe}`", []))
}

///|
impl @driver.SqlTx for JsMysqlTx with fn rollback_to_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let safe = validate_mysql_ident(name)
  ignore(run_js_mysql2(self.conn, "ROLLBACK TO SAVEPOINT `\{safe}`", []))
}

///|
impl @driver.SqlTx for JsMysqlTx with fn commit(self) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.closed = true
  let mut failed = false
  defer js_mysql2_release_conn(self.pool, self.conn, failed)
  errdefer {
    failed = true
  }
  ignore(run_js_mysql2(self.conn, "COMMIT", []))
}

///|
impl @driver.SqlTx for JsMysqlTx with fn rollback(self) -> Unit raise @codec.DataError {
  if self.closed {
    return
  }
  self.closed = true
  let mut failed = false
  defer js_mysql2_release_conn(self.pool, self.conn, failed)
  errdefer {
    failed = true
  }
  ignore(run_js_mysql2(self.conn, "ROLLBACK", []))
}

///|
pub impl @driver.SqlDriver for JsMysqlDriver with fn dialect(_self) -> @dialect.DialectKind {
  @dialect.DialectKind::MySql
}

///|
pub impl @driver.SqlDriver for JsMysqlDriver with fn query_rows(
  self,
  sql,
  params,
) -> Array[@orm_schema.SqlRow] raise @codec.DataError {
  let (rows, _) = run_js_mysql2(self.client, sql, params)
  rows
}

///|
pub impl @driver.SqlDriver for JsMysqlDriver with fn execute(self, sql, params) -> @driver.ExecResult raise @codec.DataError {
  let (_, res) = run_js_mysql2(self.client, sql, params)
  res
}

///|
pub impl @driver.SqlDriver for JsMysqlDriver with fn begin_tx(self) -> &@driver.SqlTx raise @codec.DataError {
  let conn = js_mysql2_get_conn(self.client).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "JS mysql2 getConnection failed: \{err}",
      )
  }
  errdefer js_mysql2_release_conn(self.client, conn, true)
  ignore(run_js_mysql2(conn, "START TRANSACTION", []))
  let tx : JsMysqlTx = { pool: self.client, conn, closed: false, }
  tx as &@driver.SqlTx
}

///|
pub impl @driver.SqlDriver for JsMysqlDriver with fn acquire_advisory_lock(
  self,
  lock_id,
) -> (async () -> Unit) raise @codec.DataError {
  let conn = js_mysql2_get_conn(self.client).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "JS mysql2 getConnection failed: \{err}",
      )
  }
  let mut released_on_err = false
  errdefer (if !released_on_err {
    js_mysql2_release_conn(self.client, conn, true)
  })
  let lock_name = "ciallo_lock_\{lock_id}"
  let (rows, _) = run_js_mysql2(conn, "SELECT GET_LOCK(?, 30)", [
    @orm_schema.SqlValue::Text(lock_name),
  ])
  let acquired = if rows.is_empty() || rows[0].values.is_empty() {
    false
  } else {
    match rows[0].values[0] {
      @orm_schema.SqlValue::Int64(1L)
      | @orm_schema.SqlValue::Int32(1)
      | @orm_schema.SqlValue::Text("1") => true
      _ => false
    }
  }
  if !acquired {
    released_on_err = true
    js_mysql2_release_conn(self.client, conn, false)
    raise @codec.DataError::Timeout(
      op="mysql GET_LOCK(\{lock_name})",
      elapsed_ms=30_000L,
    )
  }
  let pool = self.client
  let released = Ref(false)
  () => {
    if released.val {
      return
    }
    released.val = true
    let mut destroy = true
    defer js_mysql2_release_conn(pool, conn, destroy)
    let release_ok = @async.protect_from_cancel(() => {
      try {
        let (rel_rows, _) = run_js_mysql2(conn, "SELECT RELEASE_LOCK(?)", [
          @orm_schema.SqlValue::Text(lock_name),
        ])
        if rel_rows.is_empty() || rel_rows[0].values.is_empty() {
          false
        } else {
          match rel_rows[0].values[0] {
            @orm_schema.SqlValue::Int64(1L)
            | @orm_schema.SqlValue::Int32(1)
            | @orm_schema.SqlValue::Text("1") => true
            _ => false
          }
        }
      } catch {
        _ => false
      }
    }) catch {
      _ => false
    }
    if release_ok {
      destroy = false
    }
  }
}

///|
pub extend JsMysqlDriver with @driver.SqlDriver::{
  dialect,
  query_rows,
  execute,
  begin_tx,
  acquire_advisory_lock,
  max_bind_params,
  run_background,
}
