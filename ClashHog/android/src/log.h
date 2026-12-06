#pragma once
#include <android/log.h>

#define CRH_TAG "crhelper"
#define CRH_LOGI(...) __android_log_print(ANDROID_LOG_INFO, CRH_TAG, __VA_ARGS__)
#define CRH_LOGW(...) __android_log_print(ANDROID_LOG_WARN, CRH_TAG, __VA_ARGS__)
#define CRH_LOGE(...) __android_log_print(ANDROID_LOG_ERROR, CRH_TAG, __VA_ARGS__)
