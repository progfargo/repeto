/* Small helpers for LVGL fields that Zig can't access.
 * lv_font_t contains bit fields, so it is translated to Zig as an opaque
 * type; we set its fallback field here. */
#include "lvgl.h"

/* Fallback font for characters missing from the TTF font (LV_SYMBOL_* icons) */
void repeto_font_set_fallback(lv_font_t * font, const lv_font_t * fallback)
{
    font->fallback = fallback;
}

/* Is the object a text area? (to show/hide the phone keyboard) */
bool repeto_is_textarea(const lv_obj_t * obj)
{
    return obj != NULL && lv_obj_check_type(obj, &lv_textarea_class);
}
