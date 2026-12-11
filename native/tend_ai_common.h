#ifndef TEND_AI_COMMON_H
#define TEND_AI_COMMON_H

#include <stdint.h>

#if defined(_WIN32)
  #define TEND_EXPORT __declspec(dllexport)
#else
  #define TEND_EXPORT __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

TEND_EXPORT int64_t tend_get_process_rss_bytes(void);
TEND_EXPORT int64_t tend_get_process_hwm_bytes(void);

#ifdef __cplusplus
}
#endif

#endif // TEND_AI_COMMON_H
