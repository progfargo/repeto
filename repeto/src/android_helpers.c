/* Android'e özgü işler: Java tarafındaki RepetoActivity'nin statik
 * metotlarını JNI ile çağırır (android/app/src/main/java/repeat/on/time). */
#include <jni.h>
#include <stdbool.h>
#include <SDL3/SDL.h>
#include <SDL3/SDL_system.h>

/* Linki RepetoActivity.openUrl ile açar. Başarısızsa false döner. */
bool repeto_android_open_url(const char * url)
{
    JNIEnv * env = (JNIEnv *)SDL_GetAndroidJNIEnv();
    jobject activity = (jobject)SDL_GetAndroidActivity();
    if(env == NULL || activity == NULL) return false;

    bool ok = false;
    /* FindClass, SDL iş parçacığında uygulama sınıflarını bulamaz;
     * sınıf etkinlik nesnesinden alınır. */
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
