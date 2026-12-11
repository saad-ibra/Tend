#include "tend_ai_common.h"

#if defined(__APPLE__)
#include <mach/mach.h>
#elif defined(__linux__) || defined(__ANDROID__)
#include <cstdio>
#include <cstring>
#include <cstdlib>
#endif

extern "C" {

TEND_EXPORT int64_t tend_get_process_rss_bytes(void) {
#if defined(__APPLE__)
    mach_task_basic_info_data_t info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        return (int64_t)info.resident_size;
    }
    return -1;
#elif defined(__linux__) || defined(__ANDROID__)
    FILE * f = fopen("/proc/self/status", "r");
    if (!f) return -1;
    char line[256];
    int64_t rss_kb = -1;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "VmRSS:", 6) == 0) {
            rss_kb = strtoll(line + 6, nullptr, 10);
            break;
        }
    }
    fclose(f);
    return rss_kb > 0 ? rss_kb * 1024 : -1;
#else
    return -1;
#endif
}

TEND_EXPORT int64_t tend_get_process_hwm_bytes(void) {
#if defined(__APPLE__)
    mach_task_basic_info_data_t info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        return (int64_t)info.resident_size_max;
    }
    return -1;
#elif defined(__linux__) || defined(__ANDROID__)
    FILE * f = fopen("/proc/self/status", "r");
    if (!f) return -1;
    char line[256];
    int64_t hwm_kb = -1;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "VmHWM:", 6) == 0) {
            hwm_kb = strtoll(line + 6, nullptr, 10);
            break;
        }
    }
    fclose(f);
    return hwm_kb > 0 ? hwm_kb * 1024 : -1;
#else
    return -1;
#endif
}

}
