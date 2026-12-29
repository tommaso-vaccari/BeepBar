#include "CWinHTTP.h"
#include <windows.h>
#include <errno.h>
#include <winhttp.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

/* Windows 8.1+ value, for SDK headers that predate it. */
#ifndef WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY
#define WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY 4
#endif

struct beepbar_http_cancel { HANDLE event; };
typedef struct {
    HANDLE completed;
    HANDLE closed;
    DWORD result;
    DWORD count;
} request_state;

beepbar_http_cancel *beepbar_http_cancel_create(void) {
    beepbar_http_cancel *cancel = calloc(1, sizeof(*cancel));
    if (!cancel) return NULL;
    cancel->event = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!cancel->event) { free(cancel); return NULL; }
    return cancel;
}
void beepbar_http_cancel_signal(beepbar_http_cancel *cancel) { if (cancel) SetEvent(cancel->event); }
void beepbar_http_cancel_destroy(beepbar_http_cancel *cancel) {
    if (cancel) { CloseHandle(cancel->event); free(cancel); }
}

/* WinHTTP callbacks never call user code. The worker waits for completion before
   starting another operation; HANDLE_CLOSING is the final use of this state. */
static void CALLBACK status_callback(HINTERNET request, DWORD_PTR context, DWORD status, LPVOID info, DWORD size) {
    (void)request;
    request_state *state = (request_state *)context;
    if (!state) return;
    switch (status) {
    case WINHTTP_CALLBACK_STATUS_SENDREQUEST_COMPLETE:
    case WINHTTP_CALLBACK_STATUS_HEADERS_AVAILABLE:
        state->result = ERROR_SUCCESS;
        SetEvent(state->completed);
        break;
    case WINHTTP_CALLBACK_STATUS_READ_COMPLETE:
        state->result = ERROR_SUCCESS;
        state->count = size;
        SetEvent(state->completed);
        break;
    case WINHTTP_CALLBACK_STATUS_REQUEST_ERROR:
        state->result = info && size >= sizeof(WINHTTP_ASYNC_RESULT)
            ? ((WINHTTP_ASYNC_RESULT *)info)->dwError : ERROR_GEN_FAILURE;
        SetEvent(state->completed);
        break;
    case WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING:
        SetEvent(state->closed);
        break;
    default: break;
    }
}

static wchar_t *wide(const char *s) {
    if (!s) return NULL;
    int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, -1, NULL, 0);
    if (!count) return NULL;
    wchar_t *result = malloc((size_t)count * sizeof(wchar_t));
    if (!result) return NULL;
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, -1, result, count)) { free(result); return NULL; }
    return result;
}
static char *utf8(const wchar_t *s) {
    int count = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, s, -1, NULL, 0, NULL, NULL);
    if (!count) return NULL;
    char *result = malloc((size_t)count);
    if (!result) return NULL;
    if (!WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, s, -1, result, count, NULL, NULL)) { free(result); return NULL; }
    return result;
}
static wchar_t *copy_part(const wchar_t *s, DWORD length) {
    wchar_t *result = malloc(((size_t)length + 1) * sizeof(wchar_t));
    if (!result) return NULL;
    memcpy(result, s, (size_t)length * sizeof(wchar_t));
    result[length] = L'\0';
    return result;
}

/* Fixed header cap avoids trusting a server-controlled allocation size. */
static DWORD header(HINTERNET request, DWORD field, wchar_t **out) {
    DWORD size = 0;
    *out = NULL;
    if (WinHttpQueryHeaders(request, field, WINHTTP_HEADER_NAME_BY_INDEX, NULL, &size, WINHTTP_NO_HEADER_INDEX)) return ERROR_INVALID_DATA;
    DWORD error = GetLastError();
    if (error == ERROR_WINHTTP_HEADER_NOT_FOUND) return ERROR_SUCCESS;
    if (error != ERROR_INSUFFICIENT_BUFFER || size > 32768 || size < sizeof(wchar_t)) return ERROR_INVALID_DATA;
    wchar_t *value = malloc(size);
    if (!value) return ERROR_NOT_ENOUGH_MEMORY;
    if (!WinHttpQueryHeaders(request, field, WINHTTP_HEADER_NAME_BY_INDEX, value, &size, WINHTTP_NO_HEADER_INDEX)) {
        error = GetLastError(); free(value); return error;
    }
    *out = value;
    return ERROR_SUCCESS;
}

static DWORD await_result(request_state *state, beepbar_http_cancel *cancel, DWORD timeout_ms) {
    HANDLE events[2] = { cancel->event, state->completed };
    DWORD result = WaitForMultipleObjects(2, events, FALSE, timeout_ms);
    if (result == WAIT_OBJECT_0) return ERROR_CANCELLED;
    if (result == WAIT_OBJECT_0 + 1) return state->result;
    return result == WAIT_TIMEOUT ? ERROR_TIMEOUT : GetLastError();
}

uint32_t beepbar_http_perform(const char *url, const char *method, const char *headers,
                              const uint8_t *body, uint32_t body_length, uint32_t timeout_ms,
                              beepbar_http_cancel *cancel, void *context,
                              beepbar_http_headers_callback on_headers, beepbar_http_chunk_callback on_chunk) {
    DWORD error = ERROR_INVALID_PARAMETER;
    wchar_t *url_w = NULL, *method_w = NULL, *headers_w = NULL, *host = NULL, *path = NULL;
    wchar_t *type_w = NULL, *length_w = NULL, *encoding_w = NULL, *location_w = NULL, *range_w = NULL, *retry_w = NULL, *date_w = NULL;
    char *type = NULL, *location = NULL, *range = NULL, *retry = NULL, *date = NULL;
    HINTERNET session = NULL, connection = NULL, request = NULL;
    int armed = 0;
    request_state state = {0};
    uint8_t buffer[16384];
    if (!url || !method || !cancel || !on_headers || !on_chunk || !timeout_ms || (body_length && !body)) return error;
    if (WaitForSingleObject(cancel->event, 0) == WAIT_OBJECT_0) return ERROR_CANCELLED;
    url_w = wide(url); method_w = wide(method); headers_w = headers ? wide(headers) : NULL;
    if (!url_w || !method_w || (headers && !headers_w)) { error = ERROR_INVALID_PARAMETER; goto cleanup; }
    URL_COMPONENTSW components = {0};
    components.dwStructSize = sizeof(components);
    components.dwSchemeLength = components.dwHostNameLength = components.dwUrlPathLength = components.dwExtraInfoLength = (DWORD)-1;
    components.dwUserNameLength = components.dwPasswordLength = (DWORD)-1;
    if (!WinHttpCrackUrl(url_w, 0, 0, &components) ||
        (components.nScheme != INTERNET_SCHEME_HTTP && components.nScheme != INTERNET_SCHEME_HTTPS) ||
        !components.dwHostNameLength || components.dwUserNameLength || components.dwPasswordLength) { error = ERROR_INVALID_PARAMETER; goto cleanup; }
    host = copy_part(components.lpszHostName, components.dwHostNameLength);
    size_t path_len = (size_t)components.dwUrlPathLength + components.dwExtraInfoLength;
    path = malloc((path_len + 2) * sizeof(wchar_t));
    if (!host || !path) { error = ERROR_NOT_ENOUGH_MEMORY; goto cleanup; }
    if (components.dwUrlPathLength) memcpy(path, components.lpszUrlPath, components.dwUrlPathLength * sizeof(wchar_t));
    else { path[0] = L'/'; path_len++; }
    if (components.dwExtraInfoLength) memcpy(path + path_len - components.dwExtraInfoLength, components.lpszExtraInfo, components.dwExtraInfoLength * sizeof(wchar_t));
    path[path_len] = 0;
    if (wcschr(path, L'#')) { error = ERROR_INVALID_PARAMETER; goto cleanup; }
    state.completed = CreateEventW(NULL, FALSE, FALSE, NULL);
    state.closed = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!state.completed || !state.closed) { error = GetLastError(); goto cleanup; }
    // AUTOMATIC_PROXY follows the proxy and PAC script set in Windows Settings, as URLSession
    // follows the system proxy on macOS. DEFAULT_PROXY would read only the netsh WinHTTP proxy.
    session = WinHttpOpen(L"Beepbar/1", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, WINHTTP_FLAG_ASYNC);
    if (!session) { error = GetLastError(); goto cleanup; }
    // WinHTTP's own defaults (30 s receive) would end a transfer before the caller's limit,
    // which is what macOS applies, so every phase uses the caller's timeout.
    if (!WinHttpSetTimeouts(session, (int)timeout_ms, (int)timeout_ms, (int)timeout_ms, (int)timeout_ms)) {
        error = GetLastError(); goto cleanup;
    }
    connection = WinHttpConnect(session, host, components.nPort, 0);
    if (!connection) { error = GetLastError(); goto cleanup; }
    request = WinHttpOpenRequest(connection, method_w, path, NULL, WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES,
                                 components.nScheme == INTERNET_SCHEME_HTTPS ? WINHTTP_FLAG_SECURE : 0);
    if (!request) { error = GetLastError(); goto cleanup; }
    DWORD disable = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_AUTHENTICATION;
    DWORD_PTR state_ptr = (DWORD_PTR)&state;
    if (!WinHttpSetOption(request, WINHTTP_OPTION_DISABLE_FEATURE, &disable, sizeof(disable)) ||
        !WinHttpSetOption(request, WINHTTP_OPTION_CONTEXT_VALUE, &state_ptr, sizeof(state_ptr)) ||
        !WinHttpAddRequestHeaders(request, L"Accept-Encoding: identity\r\n", (DWORD)-1, WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE)) {
        error = GetLastError(); goto cleanup;
    }
    if (WinHttpSetStatusCallback(request, status_callback,
        WINHTTP_CALLBACK_FLAG_SENDREQUEST_COMPLETE | WINHTTP_CALLBACK_FLAG_HEADERS_AVAILABLE | WINHTTP_CALLBACK_FLAG_READ_COMPLETE |
        WINHTTP_CALLBACK_FLAG_REQUEST_ERROR | WINHTTP_CALLBACK_FLAG_HANDLES, 0) == WINHTTP_INVALID_STATUS_CALLBACK) {
        error = GetLastError(); goto cleanup;
    }
    armed = 1;
    if (!WinHttpSendRequest(request, headers_w ? headers_w : WINHTTP_NO_ADDITIONAL_HEADERS, headers_w ? (DWORD)-1 : 0,
                            body_length ? (LPVOID)body : WINHTTP_NO_REQUEST_DATA, body_length, body_length, state_ptr)) { error = GetLastError(); goto cleanup; }
    error = await_result(&state, cancel, timeout_ms);
    if (error) goto cleanup;
    if (!WinHttpReceiveResponse(request, NULL)) { error = GetLastError(); goto cleanup; }
    error = await_result(&state, cancel, timeout_ms);
    if (error) goto cleanup;
    DWORD status_code = 0, size = sizeof(status_code);
    if (!WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, WINHTTP_HEADER_NAME_BY_INDEX, &status_code, &size, WINHTTP_NO_HEADER_INDEX)) { error = GetLastError(); goto cleanup; }
    if ((error = header(request, WINHTTP_QUERY_CONTENT_TYPE, &type_w)) ||
        (error = header(request, WINHTTP_QUERY_CONTENT_LENGTH, &length_w)) ||
        (error = header(request, WINHTTP_QUERY_LOCATION, &location_w)) ||
        (error = header(request, WINHTTP_QUERY_CONTENT_RANGE, &range_w)) ||
        (error = header(request, WINHTTP_QUERY_RETRY_AFTER, &retry_w)) ||
        (error = header(request, WINHTTP_QUERY_DATE, &date_w)) ||
        (error = header(request, WINHTTP_QUERY_CONTENT_ENCODING, &encoding_w))) goto cleanup;
    if (encoding_w && _wcsicmp(encoding_w, L"identity") != 0) { error = ERROR_NOT_SUPPORTED; goto cleanup; }
    int64_t length = -1;
    if (length_w) {
        wchar_t *end = NULL;
        if (!*length_w || *length_w < L'0' || *length_w > L'9') { error = ERROR_INVALID_DATA; goto cleanup; }
        errno = 0;
        long long parsed = wcstoll(length_w, &end, 10);
        if (errno || *end || parsed < 0) { error = ERROR_INVALID_DATA; goto cleanup; }
        length = (int64_t)parsed;
    }
    if (type_w && !(type = utf8(type_w))) { error = ERROR_INVALID_DATA; goto cleanup; }
    if (location_w && !(location = utf8(location_w))) { error = ERROR_INVALID_DATA; goto cleanup; }
    if (range_w && !(range = utf8(range_w))) { error = ERROR_INVALID_DATA; goto cleanup; }
    if (retry_w && !(retry = utf8(retry_w))) { error = ERROR_INVALID_DATA; goto cleanup; }
    if (date_w && !(date = utf8(date_w))) { error = ERROR_INVALID_DATA; goto cleanup; }
    if (WaitForSingleObject(cancel->event, 0) == WAIT_OBJECT_0) { error = ERROR_CANCELLED; goto cleanup; }
    if (on_headers(context, status_code, type, location, range, retry, date, length)) { error = ERROR_OPERATION_ABORTED; goto cleanup; }
    for (;;) {
        if (WaitForSingleObject(cancel->event, 0) == WAIT_OBJECT_0) { error = ERROR_CANCELLED; goto cleanup; }
        if (!WinHttpReadData(request, buffer, sizeof(buffer), NULL)) { error = GetLastError(); goto cleanup; }
        error = await_result(&state, cancel, timeout_ms);
        if (error) goto cleanup;
        if (!state.count) break;
        if (on_chunk(context, buffer, state.count)) { error = ERROR_OPERATION_ABORTED; goto cleanup; }
    }
    error = ERROR_SUCCESS;
cleanup:
    if (request) {
        WinHttpCloseHandle(request);
        if (armed) WaitForSingleObject(state.closed, INFINITE);
    }
    if (connection) WinHttpCloseHandle(connection);
    if (session) WinHttpCloseHandle(session);
    if (state.completed) CloseHandle(state.completed);
    if (state.closed) CloseHandle(state.closed);
    free(url_w); free(method_w); free(headers_w); free(host); free(path);
    free(type_w); free(length_w); free(encoding_w); free(location_w); free(range_w); free(retry_w); free(date_w);
    free(type); free(location); free(range); free(retry); free(date);
    return error;
}
