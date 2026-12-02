/* Android-specific work: calls static methods of the Java-side
 * RepetoActivity via JNI (android/app/src/main/java/repeat/on/time). */
#include <jni.h>
#include <stdbool.h>
#include <SDL3/SDL.h>
#include <SDL3/SDL_system.h>

/* Opens the link via RepetoActivity.openUrl. Returns false on failure. */
bool repeto_android_open_url(const char * url)
{
    JNIEnv * env = (JNIEnv *)SDL_GetAndroidJNIEnv();
    jobject activity = (jobject)SDL_GetAndroidActivity();
    if(env == NULL || activity == NULL) return false;

    bool ok = false;
    /* FindClass can't find app classes on the SDL thread;
     * get the class from the activity object instead. */
    jclass cls = (*env)->GetObjectClass(env, activity);
    jmethodID mid = (*env)->GetStaticMethodID(env, cls, "openUrl", "(Ljava/lang/String;)Z");
    if(mid != NULL) {
        jstring s = (*env)->NewStringUTF(env, url);
        if(s != NULL) {
            ok = (*env)->CallStaticBooleanMethod(env, cls, mid, s);
            (*env)->DeleteLocalRef(env, s);
        }
    }
    if((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        ok = false;
    }
    (*env)->DeleteLocalRef(env, cls);
    (*env)->DeleteLocalRef(env, activity);
    return ok;
}

/* src/main.zig */
extern int repeto_next_reminder(const char * path, bool any_hour, long long * id, char * text,
                                size_t text_cap, char * url, size_t url_cap);

/* ReminderReceiver.nextReminder: the next reminder as "id\0text\0link" bytes
 * (UTF-8; the Java side splits them), or null if none. The text is not passed
 * to NewStringUTF: it expects "modified UTF-8" and fails on emoji. */
JNIEXPORT jbyteArray JNICALL Java_repeat_on_time_ReminderReceiver_nextReminder(JNIEnv * env, jclass cls,
                                                                              jstring jpath, jboolean any_hour)
{
    (void)cls;
    static char text[2048];
    static char url[4096];
    long long id = 0;
    const char * path = (*env)->GetStringUTFChars(env, jpath, NULL);
    if(path == NULL) return NULL;
    int r = repeto_next_reminder(path, any_hour, &id, text, sizeof(text), url, sizeof(url));
    (*env)->ReleaseStringUTFChars(env, jpath, path);
    if(r != 1) return NULL;

    char id_str[24];
    int id_len = SDL_snprintf(id_str, sizeof(id_str), "%lld", id);
    size_t text_len = SDL_strlen(text);
    size_t url_len = SDL_strlen(url);
    jsize total = (jsize)(id_len + 1 + text_len + 1 + url_len);
    jbyteArray out = (*env)->NewByteArray(env, total);
    if(out == NULL) return NULL;
    jsize pos = 0;
    const jbyte zero = 0;
    (*env)->SetByteArrayRegion(env, out, pos, id_len, (const jbyte *)id_str);
    pos += id_len;
    (*env)->SetByteArrayRegion(env, out, pos++, 1, &zero);
    (*env)->SetByteArrayRegion(env, out, pos, (jsize)text_len, (const jbyte *)text);
    pos += (jsize)text_len;
    (*env)->SetByteArrayRegion(env, out, pos++, 1, &zero);
    (*env)->SetByteArrayRegion(env, out, pos, (jsize)url_len, (const jbyte *)url);
    return out;
}
