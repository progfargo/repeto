package repeat.on.time;

import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.net.Uri;
import android.os.Build;
import android.provider.Browser;
import android.util.Log;

import java.nio.charset.StandardCharsets;

/**
 * Reminder: runs every 10 minutes. If a memo is due for review today and has
 * not been reminded of or reviewed on Today yet, it posts a notification for
 * it and the memo is marked as reminded. This spreads the reminders over the
 * day. No notifications at night (22:00-09:00).
 *
 * The memo is picked and its link resolved by the app's own Zig code
 * (libmain.so, repeto_next_reminder in src/main.zig). The receiver runs in a
 * separate process (AndroidManifest.xml, android:process): SQLite is built
 * single-threaded, so the database must not get a second connection inside
 * the app's process while the app is open. SQLite locks across processes.
 */
public class ReminderReceiver extends BroadcastReceiver {

    private static final String TAG = "repeto";
    private static final long INTERVAL_MS = 10 * 60 * 1000;
    private static final String CHANNEL = "reviews";

    /**
     * "memoId\0text\0link" (UTF-8), or null when there is nothing to remind.
     * anyHour skips the daytime window (test copy). src/android_helpers.c
     */
    private static native byte[] nextReminder(String dbPath, boolean anyHour);

    private static boolean loaded = false;

    /** The debuggable test copy (debug build): checks every minute, at any hour. */
    private static boolean isTestCopy(Context ctx) {
        return (ctx.getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0;
    }

    /** Sets the next check (replacing a pending one). */
    public static void schedule(Context ctx) {
        long delayMs = isTestCopy(ctx) ? 60 * 1000 : INTERVAL_MS;
        AlarmManager am = (AlarmManager) ctx.getSystemService(Context.ALARM_SERVICE);
        if (am == null) return;
        Intent i = new Intent(ctx, ReminderReceiver.class);
        PendingIntent pi = PendingIntent.getBroadcast(ctx, 0, i,
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
        // Exact alarms need a permission; a few minutes of drift is fine.
        am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, System.currentTimeMillis() + delayMs, pi);
    }

    @Override
    public void onReceive(Context ctx, Intent intent) {
        schedule(ctx);
        NotificationManager nm = (NotificationManager) ctx.getSystemService(Context.NOTIFICATION_SERVICE);
        // If notifications cannot be shown, do not mark a memo as reminded.
        if (nm == null || !nm.areNotificationsEnabled()) return;
        try {
            if (!loaded) {
                System.loadLibrary("SDL3");
                System.loadLibrary("main");
                loaded = true;
            }
            byte[] r = nextReminder(ctx.getFilesDir().getAbsolutePath() + "/repeto.db", isTestCopy(ctx));
            if (r == null) return;
            String[] parts = new String(r, StandardCharsets.UTF_8).split("\0", -1);
            if (parts.length != 3) return;
            notify(ctx, nm, Long.parseLong(parts[0]), parts[1], parts[2]);
        } catch (Throwable t) {
            Log.e(TAG, "reminder", t);
        }
    }

    private static void notify(Context ctx, NotificationManager nm, long memoId, String text, String url) {
        Notification.Builder b;
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(new NotificationChannel(CHANNEL, "Reviews",
                    NotificationManager.IMPORTANCE_DEFAULT));
            b = new Notification.Builder(ctx, CHANNEL);
        } else {
            b = new Notification.Builder(ctx);
        }
        // Memo with a link: tapping the notification opens it. Otherwise the app opens.
        Intent open;
        if (!url.isEmpty()) {
            open = new Intent(Intent.ACTION_VIEW, Uri.parse(url));
            open.putExtra(Browser.EXTRA_APPLICATION_ID, ctx.getPackageName());
        } else {
            open = new Intent(ctx, RepetoActivity.class);
        }
        open.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        PendingIntent pi = PendingIntent.getActivity(ctx, (int) memoId, open,
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
        b.setSmallIcon(org.libsdl.app.R.drawable.ic_notification)
                .setContentTitle("Time to review")
                .setContentText(text)
                .setStyle(new Notification.BigTextStyle().bigText(text))
                .setContentIntent(pi)
                .setAutoCancel(true); // goes away when tapped
        nm.notify((int) memoId, b.build());
    }
}
