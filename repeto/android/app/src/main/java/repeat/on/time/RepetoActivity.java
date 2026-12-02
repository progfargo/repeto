package repeat.on.time;

import android.Manifest;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.provider.Browser;

import org.libsdl.app.SDLActivity;

/**
 * The app's Android entry point. SDL's own files are left untouched: anything
 * Android-specific goes into this class, so it stays as it is when SDL is
 * updated. The C side (src/android_helpers.c) calls the static methods here
 * through JNI.
 */
public class RepetoActivity extends SDLActivity {

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        // Review reminders (ReminderReceiver) need the notification permission on Android 13+.
        if (Build.VERSION.SDK_INT >= 33
                && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[] { Manifest.permission.POST_NOTIFICATIONS }, 1);
        }
        ReminderReceiver.schedule(this);
    }

    /**
     * Opens a link in the browser. SDL_OpenURL opens every link in a separate
     * task (FLAG_ACTIVITY_MULTIPLE_TASK | NEW_DOCUMENT), which made a new
     * browser window each time. This uses the open browser instead; browsers
     * that support EXTRA_APPLICATION_ID open links from this app in the same tab.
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
