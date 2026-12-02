/* Zig'den erişilemeyen LVGL alanları için küçük yardımcılar.
 * lv_font_t bit alanları içerdiği için Zig'e içi görülemeyen (opaque) tür
 * olarak çevriliyor; fallback alanını burada set ediyoruz. */
#include "lvgl.h"

/* TTF fontta olmayan karakterler (LV_SYMBOL_* ikonları) için yedek font */
void repeto_font_set_fallback(lv_font_t * font, const lv_font_t * fallback)
{
    font->fallback = fallback;
}

/* Nesne bir metin kutusu mu? (telefon klavyesini açıp kapamak için) */
bool repeto_is_textarea(const lv_obj_t * obj)
{
    return obj != NULL && lv_obj_check_type(obj, &lv_textarea_class);
}
