import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createD1Shim, applyMigrationsToD1Shim } from "../dist/index.js";

test("createD1Shim enforces 100 bind-parameter limit matching Cloudflare D1", async () => {
  const d1 = createD1Shim();
  try {
    const placeholders = Array.from({ length: 101 }, () => "?").join(", ");
    const params = Array.from({ length: 101 }, (_, i) => i);
    assert.throws(
      () => d1.prepare(`SELECT ${placeholders}`).bind(...params),
      /D1_MAX_BIND_PARAMS_EXCEEDED/,
    );

    // 100 parameters must succeed
    const ph100 = Array.from({ length: 100 }, () => "?").join(", ");
    const p100 = Array.from({ length: 100 }, (_, i) => i + 1);
    const res = await d1.prepare(`SELECT 1 WHERE 1 IN (${ph100})`).bind(...p100).first();
    assert.deepEqual(res, { "1": 1 });
  } finally {
    d1.close();
  }
});

test("createD1Shim supports raw({ columnNames: true }), booleans, blobs, and immutable bind()", async () => {
  const d1 = createD1Shim();
  try {
    await d1.exec("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, active INTEGER, payload BLOB);");

    const baseStmt = d1.prepare("INSERT INTO items (name, active, payload) VALUES (?, ?, ?)");
    const r1 = await baseStmt.bind("alpha", true, new Uint8Array([1, 2, 3])).run();
    const r2 = await baseStmt.bind("beta", false, new Uint8Array([4, 5])).run();
    assert.equal(r1.meta.changes, 1);
    assert.equal(r2.meta.changes, 1);

    const raw = await d1
      .prepare("SELECT id, name, active, payload FROM items ORDER BY id ASC")
      .raw({ columnNames: true });
    assert.deepEqual(raw[0], ["id", "name", "active", "payload"]);
    assert.equal(raw.length, 3);
    assert.equal(raw[1][1], "alpha");
    assert.equal(raw[1][2], 1);
    assert.deepEqual(new Uint8Array(raw[1][3]), new Uint8Array([1, 2, 3]));
    assert.equal(raw[2][1], "beta");
    assert.equal(raw[2][2], 0);

    // undefined bind must fail closed
    assert.throws(() => baseStmt.bind("gamma", undefined, null), /D1_TYPE_ERROR/);
  } finally {
    d1.close();
  }
});

test("createD1Shim batch() commits atomically and rolls back completely on statement error", async () => {
  const d1 = createD1Shim();
  try {
    await d1.exec("CREATE TABLE accounts (id INTEGER PRIMARY KEY, name TEXT UNIQUE NOT NULL);");

    // Successful atomic batch
    const okResults = await d1.batch([
      d1.prepare("INSERT INTO accounts (id, name) VALUES (?, ?)").bind(1, "alice"),
      d1.prepare("INSERT INTO accounts (id, name) VALUES (?, ?)").bind(2, "bob"),
    ]);
    assert.equal(okResults.length, 2);
    assert.equal(okResults[0].meta.changes, 1);
    assert.equal(okResults[1].meta.changes, 1);

    // Failing batch (second statement violates UNIQUE constraint) must roll back first statement
    await assert.rejects(
      () =>
        d1.batch([
          d1.prepare("INSERT INTO accounts (id, name) VALUES (?, ?)").bind(3, "charlie"),
          d1.prepare("INSERT INTO accounts (id, name) VALUES (?, ?)").bind(4, "alice"),
        ]),
      /UNIQUE/i,
    );

    const all = await d1.prepare("SELECT id, name FROM accounts ORDER BY id").all();
    assert.deepEqual(all.results, [
      { id: 1, name: "alice" },
      { id: 2, name: "bob" },
    ]);
  } finally {
    d1.close();
  }
});

test("applyMigrationsToD1Shim loads directory migrations in sorted order and skips .down.sql", async () => {
  const dir = mkdtempSync(join(tmpdir(), "ciallo-d1-mig-"));
  const d1 = createD1Shim();
  try {
    writeFileSync(
      join(dir, "0001_init.sql"),
      "CREATE TABLE users (id INTEGER PRIMARY KEY, email TEXT NOT NULL);\n",
    );
    writeFileSync(
      join(dir, "0002_tasks.up.sql"),
      "CREATE TABLE tasks (id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id));\n",
    );
    writeFileSync(join(dir, "0002_tasks.down.sql"), "DROP TABLE tasks;\n");

    const applied = await applyMigrationsToD1Shim(d1, dir);
    assert.deepEqual(applied, ["0001_init.sql", "0002_tasks.up.sql"]);

    await d1.prepare("INSERT INTO users (id, email) VALUES (?, ?)").bind(1, "a@b.test").run();
    await d1.prepare("INSERT INTO tasks (id, user_id) VALUES (?, ?)").bind(10, 1).run();
    const count = await d1.prepare("SELECT COUNT(*) AS c FROM tasks").first("c");
    assert.equal(count, 1);

    // Also test inline SQL array overload
    const inlineApplied = await applyMigrationsToD1Shim(d1, [
      { name: "seed", sql: "INSERT INTO users (id, email) VALUES (2, 'b@b.test');" },
    ]);
    assert.deepEqual(inlineApplied, ["seed"]);
    const userCount = await d1.prepare("SELECT COUNT(*) AS c FROM users").first("c");
    assert.equal(userCount, 2);
  } finally {
    d1.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test("createD1Shim preserves >53-bit BigInt, SQLCommenter queries, RETURNING meta, and per-instance batch isolation", async () => {
  const d1 = createD1Shim();
  const d2 = createD1Shim();
  try {
    await d1.exec("CREATE TABLE events (id INTEGER PRIMARY KEY, snowflake INTEGER NOT NULL);");
    const bigId = 9007199254740993n;
    const ret = await d1
      .prepare("INSERT INTO events (id, snowflake) VALUES (?, ?) RETURNING id, snowflake")
      .bind(1, bigId)
      .run();
    assert.equal(ret.results.length, 1);
    assert.equal(ret.results[0].id, 1);
    assert.equal(ret.results[0].snowflake, bigId);
    assert.equal(ret.meta.changes, 1);
    assert.equal(ret.meta.changed_db, true);

    const commented = await d1
      .prepare("/*traceparent='00-abc-def-01'*/ SELECT id, snowflake FROM events")
      .all();
    assert.equal(commented.results.length, 1);
    assert.equal(commented.results[0].snowflake, bigId);

    const raw = await d1
      .prepare("SELECT id, snowflake FROM events")
      .raw({ columnNames: true });
    assert.deepEqual(raw[0], ["id", "snowflake"]);
    assert.equal(raw[1][0], 1);
    assert.equal(raw[1][1], bigId);

    // Cross-instance statement must be rejected by batch()
    await assert.rejects(
      () => d1.batch([d2.prepare("SELECT 1")]),
      /D1_BATCH_ERROR/,
    );
  } finally {
    d1.close();
    d2.close();
  }
});
