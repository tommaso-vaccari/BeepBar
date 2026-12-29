#ifndef BEEPBAR_CWINHTTP_H
#define BEEPBAR_CWINHTTP_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct beepbar_http_cancel beepbar_http_cancel;
typedef int (*beepbar_http_headers_callback)(void *context, uint32_t status, const char *content_type,
                                             const char *location, const char *content_range,
                                             const char *retry_after, const char *date, int64_t content_length);
typedef int (*beepbar_http_chunk_callback)(void *context, const uint8_t *bytes, uint32_t length);

/* A cancellation object is single-use. Signal may run concurrently with perform;
   destroy only after perform has returned and signal can no longer run. */
beepbar_http_cancel *beepbar_http_cancel_create(void);
void beepbar_http_cancel_signal(beepbar_http_cancel *cancel);
void beepbar_http_cancel_destroy(beepbar_http_cancel *cancel);

/* UTF-8 URL, method, and CRLF-separated headers. The caller owns all inputs until
   return. Body length is limited to UINT32_MAX. Callbacks run synchronously on
   this worker thread, never on WinHTTP's callback threads. Header strings and
   chunks are borrowed only until callback return. content_type, location, content_range,
   retry_after and date are NULL when missing; content_length is -1 when missing. A nonzero callback return aborts.
   Returns zero or a Windows error code. Cancellation returns ERROR_CANCELLED;
   a callback rejection returns ERROR_OPERATION_ABORTED.
   No callback occurs after return. */
uint32_t beepbar_http_perform(const char *url, const char *method, const char *headers,
                              const uint8_t *body, uint32_t body_length, uint32_t timeout_ms,
                              beepbar_http_cancel *cancel, void *context,
                              beepbar_http_headers_callback on_headers,
                              beepbar_http_chunk_callback on_chunk);
#ifdef __cplusplus
}
#endif
#endif
