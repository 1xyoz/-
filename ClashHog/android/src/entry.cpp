#include <jni.h>

#include <string>

#include "bot.h"
#include "error_codes.h"
#include "default_config.h"
#include "log.h"

namespace {

JavaVM* g_vm = nullptr;
jclass g_overlay = nullptr;

std::string ToStd(JNIEnv* env, jstring s) {
    if (!s) return {};
    const char* c = env->GetStringUTFChars(s, nullptr);
    std::string out = c ? c : "";
    if (c) env->ReleaseStringUTFChars(s, c);
    return out;
}

}  // namespace

extern "C" JNIEXPORT jint JNI_OnLoad(JavaVM* vm, void*) {
    g_vm = vm;
    JNIEnv* env = nullptr;
    if (vm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
    // Cache the class here: FindClass from our own native thread would use the system class loader.
    jclass local = env->FindClass("com/crhelper/Overlay");
    if (!local) {
        env->ExceptionClear();
        CRH_LOGE("com/crhelper/Overlay not found");
        return JNI_VERSION_1_6;
    }
    g_overlay = static_cast<jclass>(env->NewGlobalRef(local));
    env->DeleteLocalRef(local);
    return JNI_VERSION_1_6;
}

extern "C" JNIEXPORT void JNICALL Java_com_crhelper_Overlay_nativeStart(JNIEnv* env, jclass, jstring cfgPath, jint w,
                                                                        jint h) {
    if (!g_overlay) return;
    crh::android::Bot::Instance().Start(g_vm, g_overlay, ToStd(env, cfgPath), w, h);
}

extern "C" JNIEXPORT void JNICALL Java_com_crhelper_Overlay_nativeSetAutoFarm(JNIEnv*, jclass, jboolean on) {
    crh::android::Bot::Instance().SetAutoFarm(on == JNI_TRUE);
}

extern "C" JNIEXPORT void JNICALL Java_com_crhelper_Overlay_nativeReloadConfig(JNIEnv*, jclass) {
    crh::android::Bot::Instance().RequestReload();
}

extern "C" JNIEXPORT jstring JNICALL Java_com_crhelper_Overlay_nativeDefaultConfig(JNIEnv* env, jclass) {
    return env->NewStringUTF(crh::android::kDefaultConfig);
}

extern "C" JNIEXPORT jstring JNICALL Java_com_crhelper_Overlay_nativeErrorHelp(JNIEnv* env, jclass) {
    return env->NewStringUTF(crh::android::kErrorHelp);
}
