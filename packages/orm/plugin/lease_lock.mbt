///|
fn map_orm_to_runtime_err(err : @codec.DataError) -> @runtime.RuntimeError {
  match err {
    @codec.DataError::Timeout(..) | @codec.DataError::PoolExhausted(..) =>
      @runtime.RuntimeError::Timeout(err.summary())
    @codec.DataError::ConnectionFailed(_) =>
      @runtime.RuntimeError::Unavailable(err.summary())
    _ => @runtime.RuntimeError::IoFailure(err.summary())
  }
}

///|
fn validate_sql_ident(name : String) -> Unit raise @runtime.RuntimeError {
  if name.is_empty() {
    raise @runtime.RuntimeError::IoFailure(
      "SqlLeaseLock table name must not be empty",
    )
  }
  for ch in name {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_'
    if !ok {
      raise @runtime.RuntimeError::IoFailure(
        "SqlLeaseLock table name contains invalid character: \{name}",
      )
    }
  }
}

///|
fn quote_ident(dialect : @dialect.DialectKind, name : String) -> String {
  match dialect {
    @dialect.DialectKind::MySql => "`\{name}`"
    @dialect.DialectKind::Postgres | @dialect.DialectKind::Sqlite =>
      "\"\{name}\""
  }
}

///|
/// Distributed lock implementation backed by a SQL lease table across PostgreSQL,
/// MySQL (5.7/8.0), and SQLite (ADR-027).
///
/// Uses `raw_exec` / `raw_query` intentionally so application-level `QueryHook`s
/// (`SoftDeleteHook`, `TenantHook`, `AuditHook`) never rewrite internal lease table rows.
pub struct SqlLeaseLock {
  priv db : @query.Db
  priv table : String
  priv key_prefix : String
  priv clock : &@runtime.Clock
  priv id_gen : @id.UuidV7Generator
  priv instance_id : String
  priv mut seq : Int64
}

///|
pub fn SqlLeaseLock::SqlLeaseLock(
  db : @query.Db,
  table~ : String = "ciallo_distributed_locks",
  key_prefix~ : String = "",
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
  seed? : UInt64,
) -> SqlLeaseLock {
  let id_gen = @id.UuidV7Generator::UuidV7Generator(
    now_ms=() => clock.now_ms(),
    seed?,
  )
  let instance_id = id_gen.next().to_string()
  { db, table, key_prefix, clock, id_gen, instance_id, seq: 0L, }
}

///|
fn SqlLeaseLock::scoped_key(self : SqlLeaseLock, key : StringView) -> String {
  if self.key_prefix.is_empty() {
    key.to_owned()
  } else {
    "\{self.key_prefix}\{key}"
  }
}

///|
fn SqlLeaseLock::next_owner_token(self : SqlLeaseLock) -> String {
  self.seq += 1L
  let nonce = self.id_gen.next().to_string()
  "\{self.instance_id}:\{self.seq}:\{nonce}"
}

///|
/// Returns the dialect-specific `CREATE TABLE IF NOT EXISTS` DDL for the lease table.
pub fn SqlLeaseLock::create_table_sql(
  self : SqlLeaseLock,
) -> String raise @runtime.RuntimeError {
  validate_sql_ident(self.table)
  let d = self.db.dialect()
  let tbl = quote_ident(d, self.table)
  let k = quote_ident(d, "lock_key")
  let o = quote_ident(d, "owner_token")
  let e = quote_ident(d, "expires_at_ms")
  match d {
    @dialect.DialectKind::Postgres =>
      "CREATE TABLE IF NOT EXISTS \{tbl} (\{k} TEXT PRIMARY KEY, \{o} TEXT NOT NULL, \{e} BIGINT NOT NULL)"
    @dialect.DialectKind::MySql =>
      "CREATE TABLE IF NOT EXISTS \{tbl} (\{k} VARCHAR(255) PRIMARY KEY, \{o} VARCHAR(255) NOT NULL, \{e} BIGINT NOT NULL)"
    @dialect.DialectKind::Sqlite =>
      "CREATE TABLE IF NOT EXISTS \{tbl} (\{k} TEXT PRIMARY KEY, \{o} TEXT NOT NULL, \{e} INTEGER NOT NULL)"
  }
}

///|
/// Creates the lease table if it does not already exist.
pub async fn SqlLeaseLock::ensure_table(
  self : SqlLeaseLock,
) -> Unit raise @runtime.RuntimeError {
  let ddl = self.create_table_sql()
  ignore(
    @query.raw_exec(self.db, ddl) catch {
      err => raise map_orm_to_runtime_err(err)
    },
  )
}

///|
pub struct SqlLeaseLockLease {
  priv db : @query.Db
  priv table : String
  priv clock : &@runtime.Clock
  priv key : String
  priv owner_token : String
  priv mut released : Bool
}

///|
pub impl @runtime.DistributedLockLease for SqlLeaseLockLease with fn key(self) -> String {
  self.key
}

///|
pub impl @runtime.DistributedLockLease for SqlLeaseLockLease with fn owner_token(
  self,
) -> String {
  self.owner_token
}

///|
pub impl @runtime.DistributedLockLease for SqlLeaseLockLease with fn is_released(
  self,
) -> Bool {
  self.released
}

///|
pub impl @runtime.DistributedLockLease for SqlLeaseLockLease with fn extend_ttl(
  self,
  ttl_ms~,
) -> Bool raise @runtime.RuntimeError {
  if ttl_ms <= 0L {
    raise @runtime.RuntimeError::IoFailure(
      "SqlLeaseLock ttl_ms must be positive",
    )
  }
  if self.released {
    return false
  }
  validate_sql_ident(self.table)
  let d = self.db.dialect()
  let tbl = quote_ident(d, self.table)
  let k = quote_ident(d, "lock_key")
  let o = quote_ident(d, "owner_token")
  let e = quote_ident(d, "expires_at_ms")
  let now_ms = self.clock.now_ms()
  let new_expires_at_ms = now_ms + ttl_ms
  let sql = "UPDATE \{tbl} SET \{e} = :new_expires_at_ms WHERE \{k} = :lock_key AND \{o} = :owner_token AND \{e} > :now_ms"
  let res = @query.raw_exec(self.db, sql, params=[
    ("new_expires_at_ms", @orm_schema.SqlValue::Int64(new_expires_at_ms)),
    ("lock_key", @orm_schema.SqlValue::Text(self.key)),
    ("owner_token", @orm_schema.SqlValue::Text(self.owner_token)),
    ("now_ms", @orm_schema.SqlValue::Int64(now_ms)),
  ]) catch {
    err => raise map_orm_to_runtime_err(err)
  }
  res.rows_affected > 0L
}

///|
pub impl @runtime.DistributedLockLease for SqlLeaseLockLease with fn release(
  self,
) -> Bool raise @runtime.RuntimeError {
  if self.released {
    return false
  }
  validate_sql_ident(self.table)
  let d = self.db.dialect()
  let tbl = quote_ident(d, self.table)
  let k = quote_ident(d, "lock_key")
  let o = quote_ident(d, "owner_token")
  let e = quote_ident(d, "expires_at_ms")
  let now_ms = self.clock.now_ms()
  let sql = "DELETE FROM \{tbl} WHERE \{k} = :lock_key AND \{o} = :owner_token AND \{e} > :now_ms"
  let res = @query.raw_exec(self.db, sql, params=[
    ("lock_key", @orm_schema.SqlValue::Text(self.key)),
    ("owner_token", @orm_schema.SqlValue::Text(self.owner_token)),
    ("now_ms", @orm_schema.SqlValue::Int64(now_ms)),
  ]) catch {
    err => raise map_orm_to_runtime_err(err)
  }
  self.released = true
  res.rows_affected > 0L
}

///|
pub impl @runtime.DistributedLock for SqlLeaseLock with fn try_acquire(
  self,
  key~,
  ttl_ms~,
) -> &@runtime.DistributedLockLease? raise @runtime.RuntimeError {
  if ttl_ms <= 0L {
    raise @runtime.RuntimeError::IoFailure(
      "SqlLeaseLock ttl_ms must be positive",
    )
  }
  validate_sql_ident(self.table)
  let d = self.db.dialect()
  let tbl = quote_ident(d, self.table)
  let k = quote_ident(d, "lock_key")
  let o = quote_ident(d, "owner_token")
  let e = quote_ident(d, "expires_at_ms")
  let full_key = self.scoped_key(key)
  let token = self.next_owner_token()
  let now_ms = self.clock.now_ms()
  let expires_at_ms = now_ms + ttl_ms
  let acquired = match d {
    @dialect.DialectKind::Postgres | @dialect.DialectKind::Sqlite => {
      let sql = "INSERT INTO \{tbl} (\{k}, \{o}, \{e}) VALUES (:lock_key, :owner_token, :expires_at_ms) ON CONFLICT (\{k}) DO UPDATE SET \{o} = EXCLUDED.\{o}, \{e} = EXCLUDED.\{e} WHERE \{tbl}.\{e} <= :now_ms"
      let res = @query.raw_exec(self.db, sql, params=[
        ("lock_key", @orm_schema.SqlValue::Text(full_key)),
        ("owner_token", @orm_schema.SqlValue::Text(token)),
        ("expires_at_ms", @orm_schema.SqlValue::Int64(expires_at_ms)),
        ("now_ms", @orm_schema.SqlValue::Int64(now_ms)),
      ]) catch {
        err => raise map_orm_to_runtime_err(err)
      }
      res.rows_affected > 0L
    }
    @dialect.DialectKind::MySql => {
      // MySQL evaluates SET assignments left-to-right, so `owner_token` is replaced
      // iff the prior `expires_at_ms <= now_ms`, followed by `expires_at_ms`.
      // Avoids deprecated MySQL 8.0 `VALUES()` function and verifies ownership via SELECT
      // to stay immune to `CLIENT_FOUND_ROWS` `rows_affected` ambiguity.
      let upsert_sql = "INSERT INTO \{tbl} (\{k}, \{o}, \{e}) VALUES (:lock_key, :owner_token, :expires_at_ms) ON DUPLICATE KEY UPDATE \{o} = IF(\{e} <= :now_ms_1, :owner_token_upd, \{o}), \{e} = IF(\{e} <= :now_ms_2, :expires_at_ms_upd, \{e})"
      ignore(
        @query.raw_exec(self.db, upsert_sql, params=[
          ("lock_key", @orm_schema.SqlValue::Text(full_key)),
          ("owner_token", @orm_schema.SqlValue::Text(token)),
          ("expires_at_ms", @orm_schema.SqlValue::Int64(expires_at_ms)),
          ("now_ms_1", @orm_schema.SqlValue::Int64(now_ms)),
          ("owner_token_upd", @orm_schema.SqlValue::Text(token)),
          ("now_ms_2", @orm_schema.SqlValue::Int64(now_ms)),
          ("expires_at_ms_upd", @orm_schema.SqlValue::Int64(expires_at_ms)),
        ]) catch {
          err => raise map_orm_to_runtime_err(err)
        },
      )
      let check_sql = "SELECT \{o} FROM \{tbl} WHERE \{k} = :lock_key AND \{o} = :owner_token AND \{e} > :now_ms"
      let rows : Array[@orm_schema.SqlRow] = @query.raw_query(
        self.db,
        check_sql,
        params=[
          ("lock_key", @orm_schema.SqlValue::Text(full_key)),
          ("owner_token", @orm_schema.SqlValue::Text(token)),
          ("now_ms", @orm_schema.SqlValue::Int64(now_ms)),
        ],
      ) catch {
        err => raise map_orm_to_runtime_err(err)
      }
      !rows.is_empty()
    }
  }
  if acquired {
    let lease : SqlLeaseLockLease = {
      db: self.db,
      table: self.table,
      clock: self.clock,
      key: full_key,
      owner_token: token,
      released: false,
    }
    Some(lease as &@runtime.DistributedLockLease)
  } else {
    None
  }
}

///|
pub extend SqlLeaseLock with @runtime.DistributedLock::{try_acquire}

///|
pub extend SqlLeaseLockLease with @runtime.DistributedLockLease::{
  key,
  owner_token,
  is_released,
  extend_ttl,
  release,
}
