///|
/// JavaScript SQLite connection auto-detecting Bun (`bun:sqlite`) or Node.js 22.5+ (`node:sqlite`).

///|
#external
priv type JsSqliteHandle

///|
extern "js" fn js_sqlite_open(
  path : String,
  read_only : Bool,
  wal_mode : Bool,
  synchronous : String,
  foreign_keys : Bool,
  busy_timeout_ms : Int32,
) -> @js_async.Promise[JsSqliteHandle] =
  #| async (path, readOnly, walMode, synchronous, foreignKeys, busyTimeoutMs) => {
  #|   const isMemory = !path || path === ":memory:";
  #|   const applyPragmas = (execFn) => {
  #|     if (busyTimeoutMs > 0) execFn(`PRAGMA busy_timeout = ${busyTimeoutMs};`);
  #|     if (foreignKeys) execFn("PRAGMA foreign_keys = ON;");
  #|     if (!readOnly && !isMemory) {
  #|       if (walMode) execFn("PRAGMA journal_mode = WAL;");
  #|       if (synchronous) execFn(`PRAGMA synchronous = ${synchronous};`);
  #|     }
  #|   };
  #|   // 1. Bun runtime (bun:sqlite)
  #|   if (typeof globalThis.Bun !== "undefined") {
  #|     const bunSqlite = await import("bun:sqlite");
  #|     const Database = bunSqlite.Database || bunSqlite.default;
  #|     const db = new Database(path, {
  #|       readonly: readOnly && !isMemory,
  #|       create: !readOnly || isMemory,
  #|       safeIntegers: true,
  #|     });
  #|     try {
  #|       applyPragmas((sql) => db.exec(sql));
  #|     } catch (e) {
  #|       try { db.close(); } catch (_) {}
  #|       throw e;
  #|     }
  #|     return { kind: "bun", db, closed: false };
  #|   }
  #|   // 2. Node.js 22.5+ built-in node:sqlite (DatabaseSync)
  #|   const nodeSqlite = await import("node:sqlite");
  #|   const DatabaseSync = nodeSqlite.DatabaseSync;
  #|   const db = new DatabaseSync(path, {
  #|     readOnly: readOnly && !isMemory,
  #|     readBigInts: true,
  #|   });
  #|   try {
  #|     applyPragmas((sql) => db.exec(sql));
  #|   } catch (e) {
  #|     try { db.close(); } catch (_) {}
  #|     throw e;
  #|   }
  #|   return { kind: "node", db, closed: false };
  #| }

///|
extern "js" fn js_sqlite_query(
  handle : JsSqliteHandle,
  sql : String,
  params_json : String,
) -> String =
  #| (handle, sql, paramsJson) => {
  #|   if (!handle || handle.closed) {
  #|     return JSON.stringify({ ok: false, code: 21, error: "sqlite connection is closed" });
  #|   }
  #|   const decodeParams = (raw) => {
  #|     const arr = JSON.parse(raw);
  #|     return arr.map((p) => {
  #|       if (p === null || p.t === "null") return null;
  #|       if (p.t === "bool") return p.v ? 1 : 0;
  #|       if (p.t === "i32" || p.t === "f64") return p.v;
  #|       if (p.t === "i64") {
  #|         const bi = BigInt(p.v);
  #|         if (bi >= -9007199254740991n && bi <= 9007199254740991n) return Number(bi);
  #|         return bi;
  #|       }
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
  #|   const encodeVal = (v) => {
  #|     if (v === null || v === undefined) return { t: "null" };
  #|     if (typeof v === "bigint") return { t: "i64", v: v.toString() };
  #|     if (typeof v === "number") return { t: "f64", v };
  #|     if (v instanceof Uint8Array) {
  #|       let bin = "";
  #|       for (let i = 0; i < v.length; i++) bin += String.fromCharCode(v[i]);
  #|       return { t: "bytes", v: btoa(bin) };
  #|     }
  #|     return { t: "text", v: String(v) };
  #|   };
  #|   try {
  #|     const args = decodeParams(paramsJson);
  #|     const stmt = handle.db.prepare(sql);
  #|     if (handle.kind === "node" && typeof stmt.setReadBigInts === "function") {
  #|       stmt.setReadBigInts(true);
  #|     }
  #|     const rawRows = stmt.all(...args);
  #|     const rows = [];
  #|     for (const r of rawRows) {
  #|       const cols = Object.keys(r);
  #|       const vals = cols.map((c) => encodeVal(r[c]));
  #|       rows.push({ cols, vals });
  #|     }
  #|     return JSON.stringify({ ok: true, rows });
  #|   } catch (e) {
  #|     const code = Number(e?.errcode ?? e?.errno ?? 1);
  #|     return JSON.stringify({ ok: false, code: Number.isFinite(code) ? code : 1, error: String(e?.message ?? e) });
  #|   }
  #| }

///|
extern "js" fn js_sqlite_exec(
  handle : JsSqliteHandle,
  sql : String,
  params_json : String,
) -> String =
  #| (handle, sql, paramsJson) => {
  #|   if (!handle || handle.closed) {
  #|     return JSON.stringify({ ok: false, code: 21, error: "sqlite connection is closed" });
  #|   }
  #|   const decodeParams = (raw) => {
  #|     const arr = JSON.parse(raw);
  #|     return arr.map((p) => {
  #|       if (p === null || p.t === "null") return null;
  #|       if (p.t === "bool") return p.v ? 1 : 0;
  #|       if (p.t === "i32" || p.t === "f64") return p.v;
  #|       if (p.t === "i64") {
  #|         const bi = BigInt(p.v);
  #|         if (bi >= -9007199254740991n && bi <= 9007199254740991n) return Number(bi);
  #|         return bi;
  #|       }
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
  #|   try {
  #|     const args = decodeParams(paramsJson);
  #|     const stmt = handle.db.prepare(sql);
  #|     const res = stmt.run(...args);
  #|     const changes = res?.changes ?? 0;
  #|     const lastId = res?.lastInsertRowid ?? 0;
  #|     return JSON.stringify({
  #|       ok: true,
  #|       changes: typeof changes === "bigint" ? changes.toString() : String(changes),
  #|       last_id: typeof lastId === "bigint" ? lastId.toString() : String(lastId),
  #|     });
  #|   } catch (e) {
  #|     const code = Number(e?.errcode ?? e?.errno ?? 1);
  #|     return JSON.stringify({ ok: false, code: Number.isFinite(code) ? code : 1, error: String(e?.message ?? e) });
  #|   }
  #| }

///|
extern "js" fn js_sqlite_close(handle : JsSqliteHandle) -> Unit =
  #| (handle) => {
  #|   if (handle && !handle.closed) {
  #|     handle.closed = true;
  #|     try { handle.db.close(); } catch (_) {}
  #|   }
  #| }

///|
extern "js" fn js_sqlite_is_open(handle : JsSqliteHandle) -> Bool =
  #| (handle) => !!(handle && !handle.closed)

///|
priv struct SqliteConn {
  handle : JsSqliteHandle
  mut closed : Bool
}

///|
fn encode_js_sqlite_params(params : Array[@orm_schema.SqlValue]) -> String {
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
fn decode_js_sqlite_val(j : Json) -> @orm_schema.SqlValue {
  match j {
    Object(m) =>
      match m.get("t") {
        Some(String("null")) => @orm_schema.SqlValue::Null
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
        Some(String("bytes")) =>
          match m.get("v") {
            Some(String(b64)) =>
              @orm_schema.SqlValue::Bytes(
                @base64.decode(b64[:]) catch {
                  _ => b""
                },
              )
            _ => @orm_schema.SqlValue::Bytes(b"")
          }
        Some(String("text")) =>
          match m.get("v") {
            Some(String(s)) => @orm_schema.SqlValue::Text(s)
            _ => @orm_schema.SqlValue::Text("")
          }
        _ => @orm_schema.SqlValue::Null
      }
    _ => @orm_schema.SqlValue::Null
  }
}

///|
async fn open_sqlite_conn(
  config : SqliteConfig,
  read_only : Bool,
) -> SqliteConn raise @codec.DataError {
  let handle = js_sqlite_open(
    config.path,
    read_only,
    config.wal_mode,
    config.synchronous,
    config.foreign_keys,
    config.busy_timeout_ms,
  ).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "failed to open JS SQLite database '\{config.path}': \{err}",
      )
  }
  { handle, closed: false, }
}

///|
async fn SqliteConn::query_rows(
  self : SqliteConn,
  sql : String,
  params : Array[@orm_schema.SqlValue],
) -> Array[@orm_schema.SqlRow] raise @codec.DataError {
  @async.pause()
  let raw = js_sqlite_query(self.handle, sql, encode_js_sqlite_params(params))
  let parsed = @json.parse(raw) catch {
    err =>
      raise @codec.DataError::ProtocolError("invalid JS SQLite JSON: \{err}")
  }
  match parsed {
    Object(map) => {
      if map.get("ok") != Some(Json::boolean(true)) {
        let code = match map.get("code") {
          Some(Number(n, ..)) => n.to_int()
          _ => 1
        }
        let msg = match map.get("error") {
          Some(String(s)) => s
          _ => "unknown SQLite query error"
        }
        raise map_sqlite_error(code, msg)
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
                      vals.push(decode_js_sqlite_val(v))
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
      out
    }
    _ =>
      raise @codec.DataError::ProtocolError("expected JSON object from SQLite")
  }
}

///|
async fn SqliteConn::execute(
  self : SqliteConn,
  sql : String,
  params : Array[@orm_schema.SqlValue],
) -> @driver.ExecResult raise @codec.DataError {
  @async.pause()
  let raw = js_sqlite_exec(self.handle, sql, encode_js_sqlite_params(params))
  let parsed = @json.parse(raw) catch {
    err =>
      raise @codec.DataError::ProtocolError("invalid JS SQLite JSON: \{err}")
  }
  match parsed {
    Object(map) => {
      if map.get("ok") != Some(Json::boolean(true)) {
        let code = match map.get("code") {
          Some(Number(n, ..)) => n.to_int()
          _ => 1
        }
        let msg = match map.get("error") {
          Some(String(s)) => s
          _ => "unknown SQLite exec error"
        }
        raise map_sqlite_error(code, msg)
      }
      let changes = match map.get("changes") {
        Some(String(s)) => @string.parse_int64(s) catch { _ => 0L }
        _ => 0L
      }
      let last_id = match map.get("last_id") {
        Some(String(s)) => @string.parse_int64(s) catch { _ => 0L }
        _ => 0L
      }
      @driver.ExecResult::ExecResult(
        rows_affected=changes,
        last_insert_id?=if last_id > 0L { Some(last_id) } else { None },
      )
    }
    _ =>
      raise @codec.DataError::ProtocolError("expected JSON object from SQLite")
  }
}

///|
fn SqliteConn::is_healthy(self : SqliteConn) -> Bool {
  !self.closed && js_sqlite_is_open(self.handle)
}

///|
fn SqliteConn::close(self : SqliteConn) -> Unit {
  if !self.closed {
    self.closed = true
    js_sqlite_close(self.handle)
  }
}
