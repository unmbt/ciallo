#include "sqlite3.h"
#include <moonbit.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  sqlite3 *db;
} CialloSqliteDb;

typedef struct {
  sqlite3_stmt *stmt;
} CialloSqliteStmt;

static void ciallo_sqlite_db_finalize(void *ptr) {
  CialloSqliteDb *holder = (CialloSqliteDb *)ptr;
  if (holder && holder->db) {
    sqlite3_close_v2(holder->db);
    holder->db = NULL;
  }
}

static void ciallo_sqlite_stmt_finalize(void *ptr) {
  CialloSqliteStmt *holder = (CialloSqliteStmt *)ptr;
  if (holder && holder->stmt) {
    sqlite3_finalize(holder->stmt);
    holder->stmt = NULL;
  }
}

static char *bytes_to_cstr(moonbit_bytes_t b) {
  int32_t len = Moonbit_array_length(b);
  char *buf = (char *)malloc((size_t)len + 1);
  if (!buf) return NULL;
  if (len > 0) memcpy(buf, b, (size_t)len);
  buf[len] = '\0';
  return buf;
}

static moonbit_bytes_t cstr_to_bytes(const char *s, int32_t len) {
  if (!s || len <= 0) {
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t out = moonbit_make_bytes(len, 0);
  memcpy(out, s, (size_t)len);
  return out;
}

MOONBIT_FFI_EXPORT
CialloSqliteDb *ciallo_sqlite_open(moonbit_bytes_t path_utf8, int32_t flags, int32_t *out_rc) {
  CialloSqliteDb *holder = (CialloSqliteDb *)moonbit_make_external_object(
      ciallo_sqlite_db_finalize, sizeof(CialloSqliteDb));
  holder->db = NULL;
  char *path = bytes_to_cstr(path_utf8);
  if (!path) {
    *out_rc = SQLITE_NOMEM;
    return holder;
  }
  sqlite3 *db = NULL;
  int rc = sqlite3_open_v2(path, &db, flags, NULL);
  free(path);
  if (db) {
    sqlite3_extended_result_codes(db, 1);
  }
  if (rc != SQLITE_OK) {
    *out_rc = db ? sqlite3_extended_errcode(db) : rc;
    if (db) sqlite3_close_v2(db);
    return holder;
  }
  holder->db = db;
  *out_rc = SQLITE_OK;
  return holder;
}

MOONBIT_FFI_EXPORT
void ciallo_sqlite_close(CialloSqliteDb *holder) {
  if (holder && holder->db) {
    sqlite3_close_v2(holder->db);
    holder->db = NULL;
  }
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_is_open(CialloSqliteDb *holder) {
  return (holder && holder->db) ? 1 : 0;
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_exec_simple(CialloSqliteDb *holder, moonbit_bytes_t sql_utf8) {
  if (!holder || !holder->db) return SQLITE_MISUSE;
  char *sql = bytes_to_cstr(sql_utf8);
  if (!sql) return SQLITE_NOMEM;
  int rc = sqlite3_exec(holder->db, sql, NULL, NULL, NULL);
  free(sql);
  return rc == SQLITE_OK ? SQLITE_OK : sqlite3_extended_errcode(holder->db);
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_extended_errcode(CialloSqliteDb *holder) {
  if (!holder || !holder->db) return SQLITE_MISUSE;
  return sqlite3_extended_errcode(holder->db);
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t ciallo_sqlite_errmsg(CialloSqliteDb *holder) {
  if (!holder || !holder->db) {
    const char *msg = "sqlite database handle is closed";
    return cstr_to_bytes(msg, (int32_t)strlen(msg));
  }
  const char *msg = sqlite3_errmsg(holder->db);
  if (!msg) return moonbit_make_bytes(0, 0);
  return cstr_to_bytes(msg, (int32_t)strlen(msg));
}

MOONBIT_FFI_EXPORT
int64_t ciallo_sqlite_changes(CialloSqliteDb *holder) {
  if (!holder || !holder->db) return 0;
  return (int64_t)sqlite3_changes64(holder->db);
}

MOONBIT_FFI_EXPORT
int64_t ciallo_sqlite_last_insert_rowid(CialloSqliteDb *holder) {
  if (!holder || !holder->db) return 0;
  return (int64_t)sqlite3_last_insert_rowid(holder->db);
}

MOONBIT_FFI_EXPORT
CialloSqliteStmt *ciallo_sqlite_prepare(CialloSqliteDb *holder, moonbit_bytes_t sql_utf8, int32_t *out_rc) {
  CialloSqliteStmt *sh = (CialloSqliteStmt *)moonbit_make_external_object(
      ciallo_sqlite_stmt_finalize, sizeof(CialloSqliteStmt));
  sh->stmt = NULL;
  if (!holder || !holder->db) {
    *out_rc = SQLITE_MISUSE;
    return sh;
  }
  int32_t len = Moonbit_array_length(sql_utf8);
  sqlite3_stmt *stmt = NULL;
  int rc = sqlite3_prepare_v2(holder->db, (const char *)sql_utf8, len, &stmt, NULL);
  if (rc != SQLITE_OK) {
    *out_rc = sqlite3_extended_errcode(holder->db);
    if (stmt) sqlite3_finalize(stmt);
    return sh;
  }
  sh->stmt = stmt;
  *out_rc = SQLITE_OK;
  return sh;
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_stmt_is_null(CialloSqliteStmt *sh) {
  return (sh && sh->stmt) ? 0 : 1;
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_stmt_readonly(CialloSqliteStmt *sh) {
  if (!sh || !sh->stmt) return 1;
  return sqlite3_stmt_readonly(sh->stmt) ? 1 : 0;
}

MOONBIT_FFI_EXPORT
void ciallo_sqlite_finalize(CialloSqliteStmt *sh) {
  if (sh && sh->stmt) {
    sqlite3_finalize(sh->stmt);
    sh->stmt = NULL;
  }
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_reset(CialloSqliteStmt *sh) {
  if (!sh || !sh->stmt) return SQLITE_MISUSE;
  return sqlite3_reset(sh->stmt);
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_reset_and_clear(CialloSqliteStmt *sh) {
  if (!sh || !sh->stmt) return SQLITE_MISUSE;
  int rc1 = sqlite3_reset(sh->stmt);
  int rc2 = sqlite3_clear_bindings(sh->stmt);
  return rc1 != SQLITE_OK ? rc1 : rc2;
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_bind_null(CialloSqliteStmt *sh, int32_t idx) {
  if (!sh || !sh->stmt) return SQLITE_MISUSE;
  return sqlite3_bind_null(sh->stmt, idx);
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_bind_int64(CialloSqliteStmt *sh, int32_t idx, int64_t v) {
  if (!sh || !sh->stmt) return SQLITE_MISUSE;
  return sqlite3_bind_int64(sh->stmt, idx, (sqlite3_int64)v);
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_bind_double(CialloSqliteStmt *sh, int32_t idx, double v) {
  if (!sh || !sh->stmt) return SQLITE_MISUSE;
  return sqlite3_bind_double(sh->stmt, idx, v);
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_bind_text(CialloSqliteStmt *sh, int32_t idx, moonbit_bytes_t b) {
  if (!sh || !sh->stmt) return SQLITE_MISUSE;
  int32_t len = Moonbit_array_length(b);
  return sqlite3_bind_text(sh->stmt, idx, (const char *)b, len, SQLITE_TRANSIENT);
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_bind_blob(CialloSqliteStmt *sh, int32_t idx, moonbit_bytes_t b) {
  if (!sh || !sh->stmt) return SQLITE_MISUSE;
  int32_t len = Moonbit_array_length(b);
  return sqlite3_bind_blob(sh->stmt, idx, (const void *)b, len, SQLITE_TRANSIENT);
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_step(CialloSqliteStmt *sh) {
  if (!sh || !sh->stmt) return SQLITE_MISUSE;
  return sqlite3_step(sh->stmt);
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_column_count(CialloSqliteStmt *sh) {
  if (!sh || !sh->stmt) return 0;
  return sqlite3_column_count(sh->stmt);
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t ciallo_sqlite_column_name(CialloSqliteStmt *sh, int32_t col) {
  if (!sh || !sh->stmt) return moonbit_make_bytes(0, 0);
  const char *name = sqlite3_column_name(sh->stmt, col);
  if (!name) return moonbit_make_bytes(0, 0);
  return cstr_to_bytes(name, (int32_t)strlen(name));
}

MOONBIT_FFI_EXPORT
int32_t ciallo_sqlite_column_type(CialloSqliteStmt *sh, int32_t col) {
  if (!sh || !sh->stmt) return SQLITE_NULL;
  return sqlite3_column_type(sh->stmt, col);
}

MOONBIT_FFI_EXPORT
int64_t ciallo_sqlite_column_int64(CialloSqliteStmt *sh, int32_t col) {
  if (!sh || !sh->stmt) return 0;
  return (int64_t)sqlite3_column_int64(sh->stmt, col);
}

MOONBIT_FFI_EXPORT
double ciallo_sqlite_column_double(CialloSqliteStmt *sh, int32_t col) {
  if (!sh || !sh->stmt) return 0.0;
  return sqlite3_column_double(sh->stmt, col);
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t ciallo_sqlite_column_bytes(CialloSqliteStmt *sh, int32_t col) {
  if (!sh || !sh->stmt) return moonbit_make_bytes(0, 0);
  const void *ptr = sqlite3_column_blob(sh->stmt, col);
  int32_t len = sqlite3_column_bytes(sh->stmt, col);
  if (!ptr || len <= 0) return moonbit_make_bytes(0, 0);
  moonbit_bytes_t out = moonbit_make_bytes(len, 0);
  memcpy(out, ptr, (size_t)len);
  return out;
}
