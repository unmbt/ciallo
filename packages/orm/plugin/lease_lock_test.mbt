///|
fn init {
  let seq : Ref[Int32] = { val: 1, }
  @id.set_wasm_entropy_source(() => {
    let s = seq.val
    seq.val = s + 1
    Bytes::makei(44, i => ((i * 31 + s * 17 + 7) & 0xFF).to_byte())
  })
}

///|
priv suberror SqlLockBoom {
  Boom
}

///|
fn as_text(v : @orm_schema.SqlValue) -> String {
  match v {
    @orm_schema.SqlValue::Text(s) => s
    _ => ""
  }
}

///|
fn as_i64(v : @orm_schema.SqlValue) -> Int64 {
  match v {
    @orm_schema.SqlValue::Int64(n) => n
    _ => 0L
  }
}

///|
fn make_mock_sql_lock(
  dialect : @dialect.DialectKind,
) -> (&@runtime.DistributedLock, (Int64) -> Unit, @driver.MemoryMockDriver) {
  let clock = @runtime.FixedClock::FixedClock(start_micros=50_000_000_000L)
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(dialect~)
  let rows : Map[String, (String, Int64)] = Map([])
  mock.set_exec_handler((sql, params, _tables) => {
    if sql.has_prefix("CREATE TABLE") {
      @driver.ExecResult::ExecResult(rows_affected=0L)
    } else if sql.has_prefix("INSERT INTO") {
      let k = as_text(params[0])
      let token = as_text(params[1])
      let exp = as_i64(params[2])
      let now_ms = as_i64(params[3])
      match rows.get(k) {
        None => {
          rows[k] = (token, exp)
          @driver.ExecResult::ExecResult(rows_affected=1L)
        }
        Some((_, cur_exp)) =>
          if cur_exp <= now_ms {
            rows[k] = (token, exp)
            @driver.ExecResult::ExecResult(rows_affected=1L)
          } else {
            @driver.ExecResult::ExecResult(rows_affected=0L)
          }
      }
    } else if sql.has_prefix("UPDATE") {
      let new_exp = as_i64(params[0])
      let k = as_text(params[1])
      let token = as_text(params[2])
      let now_ms = as_i64(params[3])
      match rows.get(k) {
        Some((cur_tok, cur_exp)) if cur_tok == token && cur_exp > now_ms => {
          rows[k] = (cur_tok, new_exp)
          @driver.ExecResult::ExecResult(rows_affected=1L)
        }
        _ => @driver.ExecResult::ExecResult(rows_affected=0L)
      }
    } else if sql.has_prefix("DELETE FROM") {
      let k = as_text(params[0])
      let token = as_text(params[1])
      let now_ms = as_i64(params[2])
      match rows.get(k) {
        Some((cur_tok, cur_exp)) if cur_tok == token && cur_exp > now_ms => {
          rows.remove(k)
          @driver.ExecResult::ExecResult(rows_affected=1L)
        }
        _ => @driver.ExecResult::ExecResult(rows_affected=0L)
      }
    } else {
      @driver.ExecResult::ExecResult(rows_affected=0L)
    }
  })
  mock.set_query_handler((sql, params, _tables) => {
    if sql.has_prefix("SELECT") {
      let k = as_text(params[0])
      let token = as_text(params[1])
      let now_ms = as_i64(params[2])
      match rows.get(k) {
        Some((cur_tok, cur_exp)) if cur_tok == token && cur_exp > now_ms =>
          [
            @orm_schema.SqlRow::SqlRow(columns=["owner_token"], values=[
              @orm_schema.SqlValue::Text(cur_tok),
            ]),
          ]
        _ => []
      }
    } else {
      []
    }
  })
  let db = @query.Db::Db(
    mock,
    // Verify SqlLeaseLock safely bypasses application hooks (TenantHook / SoftDeleteHook / BlockAttackHook)
    hooks=[
      @query.SoftDeleteHook::SoftDeleteHook() as &@query.QueryHook,
      @query.TenantHook::TenantHook() as &@query.QueryHook,
      @query.BlockAttackHook::BlockAttackHook() as &@query.QueryHook,
    ],
  )
  let lock = @orm_plugin.SqlLeaseLock::SqlLeaseLock(
    db,
    key_prefix="sql:",
    clock~,
  )
  (lock as &@runtime.DistributedLock, ms => clock.advance(ms * 1000L), mock)
}

///|
async fn run_sql_lock_contract(
  lock : &@runtime.DistributedLock,
  advance_ms : (Int64) -> Unit,
) -> Unit {
  let bad = try lock.try_acquire(key="k", ttl_ms=-1L) catch {
    @runtime.RuntimeError::IoFailure(_) => true
    _ => false
  } noraise {
    _ => false
  }
  assert_true(bad)

  let l1 = lock.try_acquire(key="k", ttl_ms=2_000L).unwrap()
  assert_eq(l1.key(), "sql:k")
  assert_true(lock.try_acquire(key="k", ttl_ms=2_000L) is None)

  advance_ms(1_000L)
  assert_true(l1.extend_ttl(ttl_ms=5_000L))
  advance_ms(2_000L)
  assert_true(lock.try_acquire(key="k", ttl_ms=2_000L) is None)

  advance_ms(4_000L)
  let l2 = lock.try_acquire(key="k", ttl_ms=5_000L).unwrap()
  assert_eq(l1.extend_ttl(ttl_ms=5_000L), false)
  assert_eq(l1.release(), false)
  assert_true(lock.try_acquire(key="k", ttl_ms=2_000L) is None)
  assert_eq(l2.release(), true)
  assert_eq(l2.release(), false)

  let l3 = lock.try_acquire(key="exp", ttl_ms=500L).unwrap()
  advance_ms(600L)
  assert_eq(l3.extend_ttl(ttl_ms=1_000L), false)
  assert_eq(l3.release(), false)

  let threw = try {
    let _ : Unit? = @runtime.with_distributed_lock(
      lock,
      key="err",
      ttl_ms=5_000L,
      _ => raise SqlLockBoom::Boom,
    )
    false
  } catch {
    SqlLockBoom::Boom => true
    _ => false
  }
  assert_true(threw)
  assert_true(lock.try_acquire(key="err", ttl_ms=1_000L).unwrap().release())

  let entered = @async.Cond::Cond()
  let inside : Ref[Bool] = { val: false, }
  @async.with_task_group(tg => {
    let h = tg.spawn(allow_failure=true, () => {
      ignore(
        @runtime.with_distributed_lock(lock, key="cancel", ttl_ms=5_000L, _ => {
          inside.val = true
          entered.broadcast()
          @async.sleep(10_000)
        }),
      )
    })
    while !inside.val {
      entered.wait()
    }
    h.cancel()
    h.wait() catch {
      _ => ()
    }
  })
  assert_true(lock.try_acquire(key="cancel", ttl_ms=1_000L).unwrap().release())
}

///|
async test "TASK-13: SqlLeaseLock DDL and invalid table validation" {
  let pg_db = @query.Db::Db(
    @driver.MemoryMockDriver::MemoryMockDriver(
      dialect=@dialect.DialectKind::Postgres,
    ),
  )
  let pg_lock = @orm_plugin.SqlLeaseLock::SqlLeaseLock(pg_db, table="my_locks")
  let pg_ddl = pg_lock.create_table_sql()
  assert_true(pg_ddl.contains("\"my_locks\""))
  assert_true(pg_ddl.contains("BIGINT NOT NULL"))

  let my_db = @query.Db::Db(
    @driver.MemoryMockDriver::MemoryMockDriver(
      dialect=@dialect.DialectKind::MySql,
    ),
  )
  let my_lock = @orm_plugin.SqlLeaseLock::SqlLeaseLock(my_db, table="my_locks")
  let my_ddl = my_lock.create_table_sql()
  assert_true(my_ddl.contains("`my_locks`"))
  assert_true(my_ddl.contains("VARCHAR(255) PRIMARY KEY"))

  let sq_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Sqlite,
  )
  sq_mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=0L))
  let sq_lock = @orm_plugin.SqlLeaseLock::SqlLeaseLock(@query.Db::Db(sq_mock))
  sq_lock.ensure_table()
  assert_true(sq_mock.recorded_queries()[0].sql.contains("INTEGER NOT NULL"))

  let bad_lock = @orm_plugin.SqlLeaseLock::SqlLeaseLock(
    pg_db,
    table="locks; DROP TABLE users",
  )
  let rejected = try ignore(bad_lock.create_table_sql()) catch {
    @runtime.RuntimeError::IoFailure(_) => true
    _ => false
  } noraise {
    _ => false
  }
  assert_true(rejected)
}

///|
async test "TASK-13: SqlLeaseLock satisfies DistributedLock contract across PG, MySQL, and SQLite" {
  let (pg, pg_adv, pg_mock) = make_mock_sql_lock(@dialect.DialectKind::Postgres)
  run_sql_lock_contract(pg, pg_adv)
  assert_true(pg_mock.recorded_queries()[0].sql.contains("ON CONFLICT"))

  let (my, my_adv, my_mock) = make_mock_sql_lock(@dialect.DialectKind::MySql)
  run_sql_lock_contract(my, my_adv)
  assert_true(
    my_mock.recorded_queries()[0].sql.contains("ON DUPLICATE KEY UPDATE"),
  )

  let (sq, sq_adv, sq_mock) = make_mock_sql_lock(@dialect.DialectKind::Sqlite)
  run_sql_lock_contract(sq, sq_adv)
  assert_true(sq_mock.recorded_queries()[0].sql.contains("ON CONFLICT"))
}
