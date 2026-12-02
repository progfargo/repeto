package repeat.on.time;

import android.content.Intent;
import android.net.Uri;
import android.provider.Browser;

import org.libsdl.app.SDLActivity;

/**
 * Uygulamanın Android girişi. SDL'in kendi dosyalarını değiştirmemek için
 * Android'e özgü ihtiyaçlar bu sınıfa eklenir; SDL güncellenince bu dosya
 * olduğu gibi kalır. C tarafı (src/android_helpers.c) buradaki statik
 * metotları JNI ile çağırır.
 */
public class RepetoActivity extends SDLActivity {

    /**
     * Linki tarayıcıda açar. SDL_OpenURL her linki ayrı bir görevde
     * (FLAG_ACTIVITY_MULTIPLE_TASK | NEW_DOCUMENT) açtığı için her seferinde
     * yeni bir tarayıcı penceresi oluşuyordu. Burada açık tarayıcı kullanılır;
     * EXTRA_APPLICATION_ID'yi destekleyen tarayıcılar bu uygulamadan gelen
     * linkleri aynı sekmede açar.
     */
    public static boolean openUrl(String url) {
        try {
            Intent i = new Intent(Intent.ACTION_VIEW, Uri.parse(url));
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            i.putExtra(Browser.EXTRA_APPLICATION_ID, getContext().getPackageName());
            getContext().startActivity(i);
            return true;
        } catch (Exception ex) {
            return false;
        }
    }
}
