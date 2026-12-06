///|
/// JavaScript target bridge for PostgreSQL (`pg`, `@neondatabase/serverless`, and Cloudflare Hyperdrive)
/// plus default socket connector fallback.

///|
async fn open_default_pg_transport(
  config : PgConfig,
) -> &PgTransport raise @codec.DataError {
  @async.pause()
  raise @codec.DataError::ConnectionFailed(
    "raw TCP PostgreSQL transport is unavailable on JS target for \{config.host}:\{config.port}; use JsPgDriver::JsPgDriver(...) with pg / Neon / Hyperdrive or PgDriver::with_connector",
  )
}

///|
async fn send_default_cancel_request(
  _config : PgConfig,
  _process_id : Int32,
  _secret_key : Int32,
) -> Unit {
  @async.pause()
}

///|
pub fn default_pg_connector() -> PgConnector {
  PgConnector::PgConnector(
    open=open_default_pg_transport,
    cancel=send_default_cancel_request,
  )
}

///|
/// External JavaScript PostgreSQL client or pool handle (`pg.Pool`, `pg.Client`, Neon `Pool`/`Client`).
#external
pub type JsPgClient

///|
extern "js" fn js_pg_query(
  client : JsPgClient,
  sql : String,
  params_json : String,
) -> @js_async.Promise[String] =
  #| (client, sql, paramsJson) => {
  #|   const decodeParams = (raw) => {
  #|     const arr = JSON.parse(raw);
  #|     return arr.map((p) => {
  #|       if (p === null || p.t === "null") return null;
  #|       if (p.t === "bool") return !!p.v;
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
  #|   const normalizeCell = (v, oid) => {
  #|     if (v === null || v === undefined) return { t: "null" };
  #|     if (oid === 16) {
  #|       if (typeof v === "string") {
  #|         const s = v.toLowerCase();
  #|         return { t: "bool", v: s === "t" || s === "true" || s === "1" };
  #|       }
  #|       return { t: "bool", v: !!v };
  #|     }
  #|     if (oid === 20) return { t: "i64", v: String(v) };
  #|     if (oid === 21 || oid === 23) return { t: "i32", v: Number(v) | 0 };
  #|     if (oid === 700 || oid === 701) return { t: "f64", v: Number(v) };
  #|     if (oid === 114 || oid === 3802) {
  #|       if (typeof v === "string") {
  #|         try { return { t: "json", v: JSON.parse(v) }; } catch (_) { return { t: "text", v }; }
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
  #|       let res;
  #|       try {
  #|         res = await client.query({ text: sql, values: args, rowMode: "array" });
  #|       } catch (cfgErr) {
  #|         if (cfgErr instanceof TypeError && !cfgErr.code) {
  #|           res = await client.query(sql, args);
  #|         } else {
  #|           throw cfgErr;
  #|         }
  #|       }
  #|       if (Array.isArray(res)) {
  #|         res = res.length > 0 ? res[res.length - 1] : null;
  #|       }
  #|       const rawFields = Array.isArray(res?.fields) ? res.fields : null;
  #|       const fieldNames = rawFields ? rawFields.map((f) => String(f.name)) : null;
  #|       const fieldOids = rawFields ? rawFields.map((f) => (typeof f.dataTypeID === "number" ? f.dataTypeID : 0)) : null;
  #|       const rows = Array.isArray(res?.rows) ? res.rows.map((r) => {
  #|         if (Array.isArray(r)) {
  #|           const vals = r.map((v, idx) => normalizeCell(v, fieldOids ? fieldOids[idx] : 0));
  #|           return { cols: fieldNames || vals.map((_, i) => String(i)), vals };
  #|         }
  #|         const cols = fieldNames || Object.keys(r || {});
  #|         const vals = cols.map((c, idx) => normalizeCell(r[c], fieldOids ? fieldOids[idx] : 0));
  #|         return { cols, vals };
  #|       }) : [];
  #|       return JSON.stringify({
  #|         ok: true,
  #|         fields: fieldNames || [],
  #|         command: typeof res?.command === "string" ? res.command : "",
  #|         rowCount: typeof res?.rowCount === "number" ? res.rowCount : rows.length,
  #|         rows,
  #|       });
  #|     } catch (e) {
  #|       return JSON.stringify({
  #|         ok: false,
  #|         code: String(e?.code ?? "PG_JS_ERROR"),
  #|         constraint: e?.constraint ? String(e.constraint) : "",
  #|         detail: e?.detail ? String(e.detail) : "",
  #|         message: String(e?.message ?? e),
  #|       });
  #|     }
  #|   })();
  #| }

///|
extern "js" fn js_pg_connect_tx_client(
  pool : JsPgClient,
) -> @js_async.Promise[JsPgClient] =
  #| async (pool) => {
  #|   if (!pool || typeof pool.connect !== "function") return pool;
  #|   // Detect standalone pg.Client vs pg.Pool: pg.Pool exposes totalCount (number),
  #|   // whereas pg.Client has _connected/_connecting/connection and no totalCount.
  #|   const isStandaloneClient =
  #|     typeof pool.totalCount !== "number" &&
  #|     (pool._connected === true ||
  #|       pool._connecting === true ||
  #|       (pool.connection !== null && typeof pool.connection === "object"));
  #|   if (isStandaloneClient) return pool;
  #|   const c = await pool.connect();
  #|   return c && typeof c.query === "function" ? c : pool;
  #| }

///|
extern "js" fn js_pg_release_tx_client(
  pool : JsPgClient,
  client : JsPgClient,
  destroy : Bool,
) -> Unit =
  #| (pool, client, destroy) => {
  #|   if (client && client !== pool && typeof client.release === "function") {
  #|     try { client.release(destroy ? true : undefined); } catch (_) {}
  #|   }
  #| }

///|
fn encode_js_params(params : Array[@orm_schema.SqlValue]) -> String {
  let items : Array[Json] = []
  for p in params {
    let obj : Map[String, Json] = Map([])
    match p {
      @orm_schema.SqlValue::Null => obj["t"] = Json::string("null")
      @orm_schema.SqlValue::Bool(b) => {
        obj["t"] = Json::string("bool")
        obj["v"] = Json::boolean(b)
      }
      @orm_schema.SqlValue::Int32(n) => {
        obj["t"] = Json::string("i32")
        obj["v"] = Json::number(n.to_double())
      }
      @orm_schema.SqlValue::Int64(n) => {
        obj["t"] = Json::string("i64")
        obj["v"] = Json::string(n.to_string())
      }
      @orm_schema.SqlValue::Double(d) => {
        obj["t"] = Json::string("f64")
        obj["v"] = Json::number(d)
      }
      @orm_schema.SqlValue::Text(s) => {
        obj["t"] = Json::string("text")
        obj["v"] = Json::string(s)
      }
      @orm_schema.SqlValue::Bytes(b) => {
        obj["t"] = Json::string("bytes")
        obj["v"] = Json::string(@base64.encode(b[:]))
      }
      @orm_schema.SqlValue::Json(j) => {
        obj["t"] = Json::string("json")
        obj["v"] = Json::string(j.stringify())
      }
    }
    items.push(Json::object(obj))
  }
  Json::array(items).stringify()
}

///|
fn decode_js_cell(j : Json) -> @orm_schema.SqlValue {
  match j {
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
            _ => @orm_schema.SqlValue::Int32(0)
          }
        Some(String("i64")) =>
          match m.get("v") {
            Some(String(s)) =>
              @orm_schema.SqlValue::Int64(
                @string.parse_int64(s) catch {
                  _ => 0L
                },
              )
            Some(Number(n, ..)) => @orm_schema.SqlValue::Int64(n.to_int64())
            _ => @orm_schema.SqlValue::Int64(0L)
          }
        Some(String("f64")) =>
          match m.get("v") {
            Some(Number(n, ..)) => @orm_schema.SqlValue::Double(n)
            _ => @orm_schema.SqlValue::Double(0.0)
          }
        Some(String("text")) =>
          match m.get("v") {
            Some(String(s)) => @orm_schema.SqlValue::Text(s)
            _ => @orm_schema.SqlValue::Text("")
          }
        Some(String("bytes")) =>
          match m.get("v") {
            Some(String(b64)) => {
              let b = @base64.decode(b64[:]) catch { _ => b"" }
              @orm_schema.SqlValue::Bytes(b)
            }
            _ => @orm_schema.SqlValue::Bytes(b"")
          }
        Some(String("json")) =>
          match m.get("v") {
            Some(v) => @orm_schema.SqlValue::Json(v)
            None => @orm_schema.SqlValue::Null
          }
        _ => @orm_schema.SqlValue::Json(j)
      }
    _ => @orm_schema.SqlValue::Null
  }
}

///|
async fn run_js_pg_query_with_command(
  client : JsPgClient,
  sql : String,
  params : Array[@orm_schema.SqlValue],
) -> (Array[@orm_schema.SqlRow], Int64, String) raise @codec.DataError {
  let raw = js_pg_query(client, sql, encode_js_params(params)).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed("JS PG query rejected: \{err}")
  }
  let parsed = @json.parse(raw) catch {
    err =>
      raise @codec.DataError::ProtocolError(
        "invalid JS PG JSON response: \{err}",
      )
  }
  match parsed {
    Object(map) => {
      if map.get("ok") != Some(Json::boolean(true)) {
        let code = match map.get("code") {
          Some(String(s)) => s
          _ => "PG_JS_ERROR"
        }
        let message = match map.get("message") {
          Some(String(s)) => s
          _ => "unknown JS PG error"
        }
        let constraint = match map.get("constraint") {
          Some(String(s)) if !s.is_empty() => Some(s)
          _ => None
        }
        let detail = match map.get("detail") {
          Some(String(s)) if !s.is_empty() => Some(s)
          _ => None
        }
        raise @proto.map_pg_error({
          severity: "ERROR",
          code,
          message,
          detail,
          constraint,
          table: None,
        })
      }
      let command : String = match map.get("command") {
        Some(String(s)) => s
        _ => ""
      }
      let row_count : Int64 = match map.get("rowCount") {
        Some(Number(n, ..)) => n.to_int64()
        _ => 0L
      }
      let out : Array[@orm_schema.SqlRow] = []
      let mut shared_index : @orm_schema.ColumnIndex? = None
      match map.get("rows") {
        Some(Array(rows)) =>
          for r in rows {
            match r {
              Object(rm) => {
                let col_index = match shared_index {
                  Some(ci) => ci
                  None => {
                    let cols : Array[String] = []
                    match rm.get("cols") {
                      Some(Array(cs)) =>
                        for c in cs {
                          match c {
                            String(name) => cols.push(name)
                            _ => cols.push("")
                          }
                        }
                      _ => ()
                    }
                    let ci = @orm_schema.ColumnIndex::ColumnIndex(cols)
                    shared_index = Some(ci)
                    ci
                  }
                }
                let vals : Array[@orm_schema.SqlValue] = []
                match rm.get("vals") {
                  Some(Array(vs)) =>
                    for v in vs {
                      vals.push(decode_js_cell(v))
                    }
                  _ => ()
                }
                out.push(@orm_schema.SqlRow::with_index(col_index, vals))
              }
              _ => ()
            }
          }
        _ => ()
      }
      (out, row_count, command)
    }
    _ =>
      raise @codec.DataError::ProtocolError("expected JSON object from JS PG")
  }
}

///|
async fn run_js_pg_query(
  client : JsPgClient,
  sql : String,
  params : Array[@orm_schema.SqlValue],
) -> (Array[@orm_schema.SqlRow], Int64) raise @codec.DataError {
  let (rows, count, _) = run_js_pg_query_with_command(client, sql, params)
  (rows, count)
}

///|
/// JavaScript PostgreSQL `SqlDriver` bridging `pg`, `@neondatabase/serverless`, and Hyperdrive.
pub struct JsPgDriver {
  priv client : JsPgClient
}

///|
pub fn JsPgDriver::JsPgDriver(client : JsPgClient) -> JsPgDriver {
  { client, }
}

///|
priv struct JsPgTx {
  pool : JsPgClient
  client : JsPgClient
  mut closed : Bool
}

///|
impl @driver.SqlTx for JsPgTx with fn dialect(_self) -> @dialect.DialectKind {
  @dialect.DialectKind::Postgres
}

///|
impl @driver.SqlTx for JsPgTx with fn query_rows(self, sql, params) -> Array[
  @orm_schema.SqlRow,
] raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let (rows, _) = run_js_pg_query(self.client, sql, params)
  rows
}

///|
impl @driver.SqlTx for JsPgTx with fn execute(self, sql, params) -> @driver.ExecResult raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let (_, count) = run_js_pg_query(self.client, sql, params)
  @driver.ExecResult::ExecResult(rows_affected=count)
}

///|
impl @driver.SqlTx for JsPgTx with fn savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let safe = validate_pg_ident(name)
  ignore(run_js_pg_query(self.client, "SAVEPOINT \{safe}", []))
}

///|
impl @driver.SqlTx for JsPgTx with fn release_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let safe = validate_pg_ident(name)
  ignore(run_js_pg_query(self.client, "RELEASE SAVEPOINT \{safe}", []))
}

///|
impl @driver.SqlTx for JsPgTx with fn rollback_to_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let safe = validate_pg_ident(name)
  ignore(run_js_pg_query(self.client, "ROLLBACK TO SAVEPOINT \{safe}", []))
}

///|
impl @driver.SqlTx for JsPgTx with fn commit(self) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.closed = true
  let clean = Ref(false)
  defer js_pg_release_tx_client(self.pool, self.client, !clean.val)
  let (_, _, cmd) = run_js_pg_query_with_command(self.client, "COMMIT", [])
  clean.val = true
  if cmd.to_upper().has_prefix("ROLLBACK") {
    raise @codec.DataError::BackendError(
      code="25P02",
      message="PostgreSQL rolled back aborted transaction on COMMIT",
    )
  }
}

///|
impl @driver.SqlTx for JsPgTx with fn rollback(self) -> Unit raise @codec.DataError {
  if self.closed {
    return
  }
  self.closed = true
  let clean = Ref(false)
  defer js_pg_release_tx_client(self.pool, self.client, !clean.val)
  ignore(run_js_pg_query(self.client, "ROLLBACK", []))
  clean.val = true
}

///|
pub impl @driver.SqlDriver for JsPgDriver with fn dialect(_self) -> @dialect.DialectKind {
  @dialect.DialectKind::Postgres
}

///|
pub impl @driver.SqlDriver for JsPgDriver with fn query_rows(self, sql, params) -> Array[
  @orm_schema.SqlRow,
] raise @codec.DataError {
  let (rows, _) = run_js_pg_query(self.client, sql, params)
  rows
}

///|
pub impl @driver.SqlDriver for JsPgDriver with fn execute(self, sql, params) -> @driver.ExecResult raise @codec.DataError {
  let (_, count) = run_js_pg_query(self.client, sql, params)
  @driver.ExecResult::ExecResult(rows_affected=count)
}

///|
pub impl @driver.SqlDriver for JsPgDriver with fn begin_tx(self) -> &@driver.SqlTx raise @codec.DataError {
  let tx_client = js_pg_connect_tx_client(self.client).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "failed to checkout JS PG transaction client: \{err}",
      )
  }
  errdefer js_pg_release_tx_client(self.client, tx_client, true)
  ignore(run_js_pg_query(tx_client, "BEGIN", []))
  let tx : JsPgTx = { pool: self.client, client: tx_client, closed: false, }
  tx as &@driver.SqlTx
}

///|
/// DATA-02: Acquires a PostgreSQL session-level advisory lock on a dedicated
/// checked-out client from `pg.Pool` so lock and unlock always run on the exact
/// same backend session and never leak or deadlock across pooled connections.
pub impl @driver.SqlDriver for JsPgDriver with fn acquire_advisory_lock(
  self,
  lock_id,
) -> (async () -> Unit) raise @codec.DataError {
  let lock_client = js_pg_connect_tx_client(self.client).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "failed to checkout JS PG advisory lock client: \{err}",
      )
  }
  errdefer js_pg_release_tx_client(self.client, lock_client, true)
  ignore(
    run_js_pg_query(lock_client, "SELECT pg_advisory_lock($1::bigint)", [
      @orm_schema.SqlValue::Int64(lock_id),
    ]),
  )
  let released = Ref(false)
  () => {
    if released.val {
      return
    }
    released.val = true
    let unlocked = Ref(false)
    @async.protect_from_cancel(() => {
      defer js_pg_release_tx_client(self.client, lock_client, !unlocked.val)
      ignore(
        run_js_pg_query(lock_client, "SELECT pg_advisory_unlock($1::bigint)", [
          @orm_schema.SqlValue::Int64(lock_id),
        ]),
      ) catch {
        _ => return
      }
      unlocked.val = true
    }) catch {
      _ => ()
    }
  }
}
