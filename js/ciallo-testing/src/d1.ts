import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { DatabaseSync, type SQLInputValue, type StatementSync } from "node:sqlite";

export interface D1Meta {
  duration: number;
  changes: number;
  last_row_id: number | bigint;
  changed_db: boolean;
  size_after: number;
  rows_read: number;
  rows_written: number;
}

export interface D1Result<T = Record<string, unknown>> {
  success: true;
  results: T[];
  meta: D1Meta;
}

export interface D1ExecResult {
  count: number;
  duration: number;
}

export interface D1RawOptions {
  columnNames?: boolean;
}

export interface D1PreparedStatement {
  bind(...values: unknown[]): D1PreparedStatement;
  first<T = Record<string, unknown>>(colName?: string): Promise<T | null>;
  all<T = Record<string, unknown>>(): Promise<D1Result<T>>;
  run<T = Record<string, unknown>>(): Promise<D1Result<T>>;
  raw<T = unknown[]>(options?: D1RawOptions): Promise<T[]>;
}

export interface D1DatabaseShim {
  prepare(sql: string): D1PreparedStatement;
  batch<T = Record<string, unknown>>(
    statements: readonly D1PreparedStatement[],
  ): Promise<Array<D1Result<T>>>;
  exec(sql: string): Promise<D1ExecResult>;
  close(): void;
  readonly rawDatabase: DatabaseSync;
}

export interface CreateD1ShimOptions {
  /** SQLite path or `":memory:"` (default: `":memory:"`). */
  filename?: string;
  /** Maximum number of bound parameters per SQL statement (default: `100`, matching Cloudflare D1). */
  maxBindParams?: number;
  /** Enforce the D1 bind parameter limit (default: `true`). */
  enforceParamLimit?: boolean;
  /** Enable SQLite foreign keys pragma (default: `true`). */
  foreignKeys?: boolean;
}

export interface MigrationEntry {
  name?: string;
  sql: string;
}

const MIN_SAFE_BIGINT = -9007199254740991n;
const MAX_SAFE_BIGINT = 9007199254740991n;

function normalizeBindParam(value: unknown, index: number): SQLInputValue {
  if (value === undefined) {
    throw new TypeError(
      `D1_TYPE_ERROR: Type 'undefined' not supported for bind parameter at index ${index}`,
    );
  }
  if (value === null) return null;
  if (typeof value === "boolean") return value ? 1 : 0;
  if (typeof value === "number" || typeof value === "bigint" || typeof value === "string") {
    return value;
  }
  if (value instanceof Uint8Array) return value;
  if (value instanceof ArrayBuffer) return new Uint8Array(value);
  if (ArrayBuffer.isView(value)) {
    return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
  }
  throw new TypeError(
    `D1_TYPE_ERROR: Unsupported bind parameter type '${typeof value}' at index ${index}`,
  );
}

function normalizeOutputCell(value: unknown): unknown {
  if (typeof value === "bigint") {
    if (value >= MIN_SAFE_BIGINT && value <= MAX_SAFE_BIGINT) {
      return Number(value);
    }
    return value;
  }
  return value;
}

function normalizeRowId(value: number | bigint | undefined): number | bigint {
  if (value === undefined) return 0;
  if (typeof value === "bigint") {
    if (value >= MIN_SAFE_BIGINT && value <= MAX_SAFE_BIGINT) {
      return Number(value);
    }
    return value;
  }
  return value;
}

function stripLeadingSqlComments(sql: string): string {
  let i = 0;
  const len = sql.length;
  while (i < len) {
    while (i < len && /\s/.test(sql[i]!)) i++;
    if (i + 1 < len && sql[i] === "-" && sql[i + 1] === "-") {
      i += 2;
      while (i < len && sql[i] !== "\n") i++;
      continue;
    }
    if (i + 1 < len && sql[i] === "/" && sql[i + 1] === "*") {
      const end = sql.indexOf("*/", i + 2);
      if (end < 0) return "";
      i = end + 2;
      continue;
    }
    break;
  }
  return sql.slice(i);
}

function getColumnNames(stmt: StatementSync): string[] | null {
  const maybeColumns = (stmt as unknown as { columns?: () => Array<{ name: string }> }).columns;
  if (typeof maybeColumns === "function") {
    return maybeColumns.call(stmt).map((c) => c.name);
  }
  return null;
}

function statementReturnsRows(stmt: StatementSync, sql: string): boolean {
  const cols = getColumnNames(stmt);
  if (cols !== null) return cols.length > 0;
  const clean = stripLeadingSqlComments(sql).toUpperCase();
  return (
    clean.startsWith("SELECT") ||
    clean.startsWith("WITH") ||
    clean.startsWith("PRAGMA") ||
    clean.startsWith("EXPLAIN") ||
    /\bRETURNING\b/i.test(clean)
  );
}

function isWriteStatement(sql: string): boolean {
  const clean = stripLeadingSqlComments(sql).toUpperCase();
  return (
    clean.startsWith("INSERT") ||
    clean.startsWith("UPDATE") ||
    clean.startsWith("DELETE") ||
    clean.startsWith("REPLACE") ||
    (clean.startsWith("WITH") && /\b(INSERT|UPDATE|DELETE|REPLACE)\b/.test(clean))
  );
}

function toPlainRow(row: unknown): Record<string, unknown> {
  if (row && typeof row === "object") {
    const out: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(row as Record<string, unknown>)) {
      out[k] = normalizeOutputCell(v);
    }
    return out;
  }
  return {};
}

/**
 * Creates an in-process Cloudflare Workers `D1Database` test shim backed by
 * Node.js 22.5+ built-in `node:sqlite` (`DatabaseSync`).
 *
 * Enforces D1's 100 bind-parameter limit, preserves out-of-safe-range 64-bit integers
 * as `BigInt` (compatible with `unmbt/ciallo-driver-d1`), supports `raw({ columnNames: true })`,
 * and executes `batch(...)` atomically inside a SQLite `BEGIN IMMEDIATE ... COMMIT` transaction.
 */
export function createD1Shim(options: CreateD1ShimOptions = {}): D1DatabaseShim {
  const filename = options.filename ?? ":memory:";
  const maxBindParams = options.maxBindParams ?? 100;
  const enforceParamLimit = options.enforceParamLimit ?? true;
  const db = new DatabaseSync(filename, { readBigInts: true });
  if (options.foreignKeys !== false) {
    db.exec("PRAGMA foreign_keys = ON;");
  }

  // Per-instance symbol prevents statements from another D1DatabaseShim from sneaking into batch().
  const internalExecSymbol = Symbol("ciallo.d1.internalExec");

  interface InternalPreparedStatement extends D1PreparedStatement {
    [internalExecSymbol]: () => D1Result<Record<string, unknown>>;
  }

  function readWriteMeta(): { changes: number; lastRowId: number | bigint } {
    const row = db
      .prepare("SELECT changes() AS changes, last_insert_rowid() AS last_row_id")
      .get() as Record<string, unknown> | undefined;
    const changes = Number(row?.changes ?? 0);
    const lastRowId = normalizeRowId(row?.last_row_id as number | bigint | undefined);
    return { changes, lastRowId };
  }

  function validateParamCount(params: readonly unknown[]): void {
    if (enforceParamLimit && params.length > maxBindParams) {
      throw new Error(
        `D1_MAX_BIND_PARAMS_EXCEEDED: too many SQL variables (${params.length} > max ${maxBindParams} bind parameters)`,
      );
    }
  }

  function makeStatement(
    sql: string,
    boundParams: readonly SQLInputValue[],
  ): InternalPreparedStatement {
    const execAutoSync = (): D1Result<Record<string, unknown>> => {
      const t0 = performance.now();
      const stmt = db.prepare(sql);
      if (statementReturnsRows(stmt, sql)) {
        const rawRows = stmt.all(...boundParams);
        const results = rawRows.map(toPlainRow);
        const writeMeta = isWriteStatement(sql)
          ? readWriteMeta()
          : { changes: 0, lastRowId: 0 as number | bigint };
        return {
          success: true,
          results,
          meta: {
            duration: performance.now() - t0,
            changes: writeMeta.changes,
            last_row_id: writeMeta.lastRowId,
            changed_db: writeMeta.changes > 0,
            size_after: 0,
            rows_read: results.length,
            rows_written: writeMeta.changes,
          },
        };
      }
      const info = stmt.run(...boundParams);
      const changes = Number(info.changes ?? 0);
      return {
        success: true,
        results: [],
        meta: {
          duration: performance.now() - t0,
          changes,
          last_row_id: normalizeRowId(info.lastInsertRowid),
          changed_db: changes > 0,
          size_after: 0,
          rows_read: 0,
          rows_written: changes,
        },
      };
    };

    const statement: InternalPreparedStatement = {
      bind(...values: unknown[]): D1PreparedStatement {
        validateParamCount(values);
        const normalized = values.map((v, i) => normalizeBindParam(v, i));
        return makeStatement(sql, normalized);
      },

      async first<T = Record<string, unknown>>(colName?: string): Promise<T | null> {
        const stmt = db.prepare(sql);
        const row = stmt.get(...boundParams);
        if (row === undefined || row === null) return null;
        const plain = toPlainRow(row);
        if (colName !== undefined) {
          if (!(colName in plain)) {
            throw new Error(`D1_COLUMN_NOTFOUND: Column '${colName}' not found`);
          }
          return (plain[colName] ?? null) as T | null;
        }
        return plain as T;
      },

      async all<T = Record<string, unknown>>(): Promise<D1Result<T>> {
        return execAutoSync() as D1Result<T>;
      },

      async run<T = Record<string, unknown>>(): Promise<D1Result<T>> {
        return execAutoSync() as D1Result<T>;
      },

      async raw<T = unknown[]>(rawOptions?: D1RawOptions): Promise<T[]> {
        const stmt = db.prepare(sql);
        const includeColumnNames = Boolean(rawOptions?.columnNames);
        const maybeSetArrays = (
          stmt as unknown as { setReturnArrays?: (enabled: boolean) => void }
        ).setReturnArrays;

        let cols = getColumnNames(stmt);
        let rows: unknown[][];

        if (typeof maybeSetArrays === "function") {
          maybeSetArrays.call(stmt, true);
          try {
            const rawArr = stmt.all(...boundParams) as unknown as unknown[][];
            rows = rawArr.map((r) => r.map(normalizeOutputCell));
          } finally {
            maybeSetArrays.call(stmt, false);
          }
        } else {
          const objs = stmt.all(...boundParams) as Array<Record<string, unknown>>;
          if (cols === null) {
            cols = objs.length > 0 && objs[0] ? Object.keys(objs[0]) : [];
          }
          rows = objs.map((obj) => cols!.map((c) => normalizeOutputCell(obj[c])));
        }

        if (includeColumnNames) {
          if (cols && cols.length > 0) {
            return [cols, ...rows] as T[];
          }
          return rows as T[];
        }
        return rows as T[];
      },

      [internalExecSymbol]: execAutoSync,
    };

    return statement;
  }

  return {
    prepare(sql: string): D1PreparedStatement {
      return makeStatement(sql, []);
    },

    async batch<T = Record<string, unknown>>(
      statements: readonly D1PreparedStatement[],
    ): Promise<Array<D1Result<T>>> {
      if (statements.length === 0) return [];
      const results: Array<D1Result<T>> = [];
      let inTx = false;
      try {
        db.exec("BEGIN IMMEDIATE;");
        inTx = true;
        for (const stmt of statements) {
          const internal = stmt as Partial<InternalPreparedStatement>;
          if (typeof internal[internalExecSymbol] !== "function") {
            throw new TypeError(
              "D1_BATCH_ERROR: batch() expects statements created by this D1DatabaseShim",
            );
          }
          results.push(internal[internalExecSymbol]() as D1Result<T>);
        }
        db.exec("COMMIT;");
        inTx = false;
        return results;
      } catch (err) {
        if (inTx) {
          try {
            db.exec("ROLLBACK;");
          } catch {
            // Preserve original statement error
          }
        }
        throw err;
      }
    },

    async exec(sql: string): Promise<D1ExecResult> {
      const t0 = performance.now();
      db.exec(sql);
      const count = sql
        .split(";")
        .map((s) => s.trim())
        .filter((s) => s.length > 0).length;
      return {
        count,
        duration: performance.now() - t0,
      };
    },

    close(): void {
      db.close();
    },

    get rawDatabase(): DatabaseSync {
      return db;
    },
  };
}

/**
 * Applies SQL migrations to a `D1DatabaseShim`.
 *
 * `source` may be:
 * - A directory path containing `.sql` files (sorted lexicographically; supports both
 *   Wrangler `<version>_<name>.sql` and `<version>_<name>.up.sql`, ignoring `*.down.sql`), or
 * - An array of raw SQL strings or `{ name?, sql }` entries.
 *
 * Returns the ordered list of applied migration names.
 */
export async function applyMigrationsToD1Shim(
  d1: D1DatabaseShim,
  source: string | ReadonlyArray<string | MigrationEntry>,
): Promise<string[]> {
  const entries: Array<{ name: string; sql: string }> = [];

  if (typeof source === "string") {
    const files = readdirSync(source)
      .filter((name) => name.endsWith(".sql") && !name.endsWith(".down.sql"))
      .sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    for (const file of files) {
      entries.push({
        name: file,
        sql: readFileSync(join(source, file), "utf8"),
      });
    }
  } else {
    for (let i = 0; i < source.length; i++) {
      const item = source[i];
      if (typeof item === "string") {
        entries.push({ name: `migration_${i + 1}`, sql: item });
      } else if (item) {
        entries.push({ name: item.name ?? `migration_${i + 1}`, sql: item.sql });
      }
    }
  }

  const applied: string[] = [];
  for (const entry of entries) {
    if (entry.sql.trim().length > 0) {
      await d1.exec(entry.sql);
    }
    applied.push(entry.name);
  }
  return applied;
}
