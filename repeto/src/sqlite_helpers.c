/* SQLITE_TRANSIENT is defined in C as -1 cast to a function pointer.
 * Zig rejects that address as misaligned on aarch64, so we produce the value in C. */
#include "sqlite3.h"

sqlite3_destructor_type repeto_sqlite_transient(void)
{
    return SQLITE_TRANSIENT;
}
