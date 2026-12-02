/* LVGL ayarları. Burada olmayan her ayar lv_conf_internal.h'deki varsayılanı alır. */
#ifndef LV_CONF_H
#define LV_CONF_H

#define LV_COLOR_FORMAT_DEFAULT LV_COLOR_FORMAT_XRGB8888

/* Bellek, string ve sprintf için C kütüphanesi kullanılır */
#define LV_USE_STDLIB_MALLOC LV_STDLIB_CLIB
#define LV_USE_STDLIB_STRING LV_STDLIB_CLIB
#define LV_USE_STDLIB_SPRINTF LV_STDLIB_CLIB

/* TTF fontu çalışırken yüklemek için (Türkçe karakterler) */
#define LV_USE_TINY_TTF 1

#define LV_USE_LOG 1
#define LV_LOG_LEVEL LV_LOG_LEVEL_WARN
#define LV_LOG_PRINTF 1

#define LV_BUILD_EXAMPLES 0


#endif
