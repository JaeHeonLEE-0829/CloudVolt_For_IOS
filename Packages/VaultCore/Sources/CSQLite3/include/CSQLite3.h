#ifndef CSQLITE3_H
#define CSQLITE3_H

/*
 * Minimal SQLite3 C API declarations used by VaultCore.
 *
 * Why not #include <sqlite3.h> or GRDB.swift?
 * - The full sqlite3.h header needs libsqlite3-dev on Linux, which is not
 *   always present in the development VM, while the runtime library
 *   (libsqlite3.so.0 / Apple SDK libsqlite3) always is.
 * - GRDB.swift would add an SPM network fetch and a large dependency graph
 *   to a Tier 1 package that must stay light for the File Provider
 *   extension memory budget, and its Linux support is less certain.
 * Declaring only the stable, documented subset we call keeps the build
 * reproducible on Linux and Apple platforms with no external dependency.
 * All declarations below match the public SQLite C API ABI.
 */

#ifdef __cplusplus
extern "C" {
#endif

typedef struct sqlite3 sqlite3;
typedef struct sqlite3_stmt sqlite3_stmt;
typedef long long sqlite3_int64;

#define CV_SQLITE_OK 0
#define CV_SQLITE_ROW 100
#define CV_SQLITE_DONE 101
#define CV_SQLITE_OPEN_READWRITE 0x00000002
#define CV_SQLITE_OPEN_CREATE 0x00000004
#define CV_SQLITE_OPEN_FULLMUTEX 0x00010000

int sqlite3_open_v2(const char *filename, sqlite3 **db, int flags, const char *vfs);
int sqlite3_close_v2(sqlite3 *db);
int sqlite3_exec(
    sqlite3 *db,
    const char *sql,
    int (*callback)(void *, int, char **, char **),
    void *arg,
    char **errmsg
);
void sqlite3_free(void *ptr);
const char *sqlite3_errmsg(sqlite3 *db);
int sqlite3_extended_errcode(sqlite3 *db);
const char *sqlite3_libversion(void);
int sqlite3_compileoption_used(const char *option);

int sqlite3_prepare_v2(sqlite3 *db, const char *sql, int nbyte, sqlite3_stmt **stmt, const char **tail);
int sqlite3_step(sqlite3_stmt *stmt);
int sqlite3_reset(sqlite3_stmt *stmt);
int sqlite3_clear_bindings(sqlite3_stmt *stmt);
int sqlite3_finalize(sqlite3_stmt *stmt);
int sqlite3_bind_int64(sqlite3_stmt *stmt, int index, sqlite3_int64 value);
int sqlite3_bind_double(sqlite3_stmt *stmt, int index, double value);
int sqlite3_bind_null(sqlite3_stmt *stmt, int index);
int sqlite3_column_count(sqlite3_stmt *stmt);
int sqlite3_column_type(sqlite3_stmt *stmt, int index);
sqlite3_int64 sqlite3_column_int64(sqlite3_stmt *stmt, int index);
double sqlite3_column_double(sqlite3_stmt *stmt, int index);
const unsigned char *sqlite3_column_text(sqlite3_stmt *stmt, int index);
int sqlite3_column_bytes(sqlite3_stmt *stmt, int index);

/* Helpers that hide SQLITE_TRANSIENT ((void (*)(void *))-1) from Swift. */
int cv_sqlite_bind_text_transient(sqlite3_stmt *stmt, int index, const char *text, int byte_count);
const char *cv_sqlite_column_text(sqlite3_stmt *stmt, int index);

#ifdef __cplusplus
}
#endif

#endif /* CSQLITE3_H */
