/* SQLITE_TRANSIENT, C'de -1'in fonksiyon işaretçisine çevrilmesiyle tanımlı.
 * Zig bu adresi aarch64'te hizasız bulup reddettiği için değeri C'de üretiyoruz. */
#include "sqlite3.h"

sqlite3_destructor_type repeto_sqlite_transient(void)
{
    return SQLITE_TRANSIENT;
}
