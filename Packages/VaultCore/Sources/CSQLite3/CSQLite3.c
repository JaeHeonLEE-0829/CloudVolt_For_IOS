#include "CSQLite3.h"

/* SQLITE_TRANSIENT tells SQLite to copy the bound text. */
typedef void (*cv_sqlite_destructor)(void *);
#define CV_SQLITE_TRANSIENT ((cv_sqlite_destructor) - 1)

int sqlite3_bind_text(
    sqlite3_stmt *stmt,
    int index,
    const char *text,
    int byte_count,
    cv_sqlite_destructor destructor
);

int cv_sqlite_bind_text_transient(sqlite3_stmt *stmt, int index, const char *text, int byte_count) {
    return sqlite3_bind_text(stmt, index, text, byte_count, CV_SQLITE_TRANSIENT);
}

const char *cv_sqlite_column_text(sqlite3_stmt *stmt, int index) {
    return (const char *)sqlite3_column_text(stmt, index);
}
