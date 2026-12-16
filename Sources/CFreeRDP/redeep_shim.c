/*
 * Redeep — C shim around FreeRDP.
 *
 * Implements the RDP session lifecycle (connect, run, disconnect) and the
 * callbacks FreeRDP invokes. Rendering and UI are owned by Swift.
 */

#include "redeep_shim.h"

#include <string.h>
#include <stdlib.h>
#include <signal.h>

#include <freerdp/client.h>
#include <freerdp/client/cmdline.h>
#include <freerdp/client/disp.h>
#include <freerdp/client/cliprdr.h>
#include <freerdp/freerdp.h>
#include <freerdp/event.h>
#include <freerdp/gdi/gdi.h>
#include <freerdp/gdi/gfx.h>
#include <freerdp/graphics.h>
#include <freerdp/input.h>
#include <freerdp/codec/color.h>
#include <freerdp/client/channels.h>
#include <freerdp/channels/channels.h>

#include <winpr/crt.h>
#include <winpr/synch.h>
#include <winpr/platform.h>
#include <winpr/input.h>
#include <winpr/assert.h>
#include <winpr/sysinfo.h>

#define TAG FREERDP_TAG("Redeep")

/* --------------------------------------------------------------------------- */
/* Session                                                                      */
/* --------------------------------------------------------------------------- */

struct redeep_session
{
    rdpClientContext context;   /**< must be the first member */
    freerdp*         instance;

    redeep_config_t  config;
    redeep_callbacks_t callbacks;
    void*            callback_ctx;

    HANDLE stop_event;

    /* deep-copied strings used for auth */
    char* username_copy;
    char* password_copy;
    char* domain_copy;

    /* framebuffer bookkeeping (written by EndPaint, read by Swift) */
    volatile int32_t  dirty_x;
    volatile int32_t  dirty_y;
    volatile uint32_t dirty_w;
    volatile uint32_t dirty_h;
    volatile BOOL     has_dirty_rect;

    /* Pending resize (set by the FreeRDP thread, consumed by the main thread) */
    volatile uint32_t pending_resize_width;
    volatile uint32_t pending_resize_height;
    volatile BOOL     has_pending_resize;

    /* Display Control channel — the host's dynamic-resize support. */
    DispClientContext* disp;
    volatile BOOL           resize_supported;

    /* Clipboard channel — the cliprdr channel interface (set when the
       server opens it) and the local clipboard text advertised to the host. */
    CliprdrClientContext* cliprdr;
    volatile BOOL         clipboard_channel_open;
    CRITICAL_SECTION      clipboard_lock;
    char*                 local_clipboard_text;    /* UTF-8, owned by the session */
    uint32_t              local_clipboard_text_size;
    uint32_t              clipboard_requested_format_id; /* format we asked the server for */
};

static redeep_session_t* REDEEP_FROM_INSTANCE(freerdp* instance)
{
    return (redeep_session_t*)instance->context;
}

static redeep_session_t* REDEEP_FROM_CONTEXT(rdpContext* context)
{
    return (redeep_session_t*)context;
}

/* --------------------------------------------------------------------------- */
/* Small helpers                                                                */
/* --------------------------------------------------------------------------- */

static char* dup_str(const char* s)
{
    if (!s)
        return nullptr;
    size_t len = strlen(s) + 1;
    char* out = (char*)malloc(len);
    if (out)
        memcpy(out, s, len);
    return out;
}

static void notify_state(redeep_session_t* session, int32_t state)
{
    if (session && session->callbacks.on_state_change && session->callback_ctx)
        session->callbacks.on_state_change(session->callback_ctx, state);
}

/* Report why freerdp_connect failed. elapsed_ms is how long the attempt took. */
static void notify_connect_error(redeep_session_t* session, UINT64 elapsed_ms)
{
    if (!session || !session->callbacks.on_connect_error || !session->callback_ctx)
        return;

    rdpContext* context = &session->context.context;
    const UINT32 code = freerdp_get_last_error(context);
    const UINT32 timeout_ms =
        context->settings ? freerdp_settings_get_uint32(context->settings, FreeRDP_TcpConnectTimeout)
                          : 0;

    /* A TCP connect that waited out its timeout and one the host refused (or
       that could not be routed) both end as CONNECT_FAILED or
       CONNECT_TRANSPORT_FAILED. Only the timeout takes the full time; allow
       a little slack for the timer. */
    const bool connect_class = (code == FREERDP_ERROR_CONNECT_FAILED) ||
                               (code == FREERDP_ERROR_CONNECT_TRANSPORT_FAILED);
    const bool timed_out = connect_class && timeout_ms > 0 && elapsed_ms + 250 >= timeout_ms;

    session->callbacks.on_connect_error(session->callback_ctx, code, timed_out, timeout_ms,
                                        freerdp_get_last_error_name(code),
                                        freerdp_get_last_error_string(code));
}

static void notify_logon_error(redeep_session_t* session, uint32_t data, uint32_t type)
{
    if (session && session->callbacks.on_logon_error && session->callback_ctx)
        session->callbacks.on_logon_error(session->callback_ctx, data, type);
}

/* --------------------------------------------------------------------------- */
/* Pointer (remote cursor)                                                      */
/* --------------------------------------------------------------------------- */

typedef struct
{
    rdpPointer pointer;
} redeepPointer;

static BOOL redeep_pointer_new(rdpContext* context, rdpPointer* pointer)
{
    if (!context || !pointer || !context->gdi)
        return FALSE;

    const size_t size = 4 * pointer->width * pointer->height; /* RGBA32 */
    BYTE* data = winpr_aligned_malloc(size, 16);
    if (!data)
        return FALSE;

    if (!freerdp_image_copy_from_pointer_data(
            data, PIXEL_FORMAT_RGBA32, 0, 0, 0, pointer->width, pointer->height,
            pointer->xorMaskData, pointer->lengthXorMask, pointer->andMaskData,
            pointer->lengthAndMask, pointer->xorBpp, &context->gdi->palette))
    {
        winpr_aligned_free(data);
        return FALSE;
    }

    redeep_session_t* session = REDEEP_FROM_CONTEXT(context);
    if (session && session->callbacks.on_pointer_set && session->callback_ctx)
        session->callbacks.on_pointer_set(session->callback_ctx, data,
                                           pointer->width, pointer->height,
                                           (int32_t)pointer->xPos, (int32_t)pointer->yPos);

    winpr_aligned_free(data);
    return TRUE;
}

static void redeep_pointer_free(rdpContext* context, rdpPointer* pointer)
{
    (void)context;
    (void)pointer;
}

static BOOL redeep_pointer_set(rdpContext* context, rdpPointer* pointer)
{
    (void)context;
    (void)pointer;
    return TRUE;
}

static BOOL redeep_pointer_set_null(rdpContext* context)
{
    redeep_session_t* session = REDEEP_FROM_CONTEXT(context);
    if (session && session->callbacks.on_pointer_null && session->callback_ctx)
        session->callbacks.on_pointer_null(session->callback_ctx);
    return TRUE;
}

static BOOL redeep_pointer_set_default(rdpContext* context)
{
    redeep_session_t* session = REDEEP_FROM_CONTEXT(context);
    if (session && session->callbacks.on_pointer_default && session->callback_ctx)
        session->callbacks.on_pointer_default(session->callback_ctx);
    return TRUE;
}

static BOOL redeep_pointer_set_position(rdpContext* context, UINT32 x, UINT32 y)
{
    redeep_session_t* session = REDEEP_FROM_CONTEXT(context);
    if (!session)
        return FALSE;

    if (!freerdp_settings_get_bool(context->settings, FreeRDP_GrabMouse))
        return TRUE;

    if (session->callbacks.on_pointer_position && session->callback_ctx)
        session->callbacks.on_pointer_position(session->callback_ctx, x, y);
    return TRUE;
}

static BOOL redeep_register_pointer(rdpGraphics* graphics)
{
    rdpPointer pointer = WINPR_C_ARRAY_INIT;

    if (!graphics)
        return FALSE;

    pointer.size = sizeof(redeepPointer);
    pointer.New = redeep_pointer_new;
    pointer.Free = redeep_pointer_free;
    pointer.Set = redeep_pointer_set;
    pointer.SetNull = redeep_pointer_set_null;
    pointer.SetDefault = redeep_pointer_set_default;
    pointer.SetPosition = redeep_pointer_set_position;
    graphics_register_pointer(graphics, &pointer);
    return TRUE;
}


/* --------------------------------------------------------------------------- */
/* Display update callbacks                                                     */
/* --------------------------------------------------------------------------- */

static BOOL redeep_begin_paint(rdpContext* context)
{
    rdpGdi* gdi = context ? context->gdi : nullptr;
    if (!gdi)
        return FALSE;

    if (gdi->primary && gdi->primary->hdc && gdi->primary->hdc->hwnd && gdi->primary->hdc->hwnd->invalid)
        gdi->primary->hdc->hwnd->invalid->null = TRUE;
    return TRUE;
}

static BOOL redeep_end_paint(rdpContext* context)
{
    if (!context || !context->gdi)
        return FALSE;

    rdpGdi* gdi = context->gdi;
    redeep_session_t* session = REDEEP_FROM_CONTEXT(context);

    HGDI_DC hdc = gdi->primary ? gdi->primary->hdc : nullptr;
    if (!hdc || !hdc->hwnd)
        return TRUE;

    HGDI_WND hwnd = hdc->hwnd;
    if (hwnd->invalid->null)
        return TRUE;

    HGDI_RGN invalid = hwnd->invalid;

    session->dirty_x = invalid->x;
    session->dirty_y = invalid->y;
    session->dirty_w = invalid->w;
    session->dirty_h = invalid->h;
    session->has_dirty_rect = TRUE;

    if (session->callbacks.on_display_update && session->callback_ctx)
        session->callbacks.on_display_update(session->callback_ctx,
                                              invalid->x, invalid->y,
                                              invalid->w, invalid->h);

    hwnd->ninvalid = 0;
    return TRUE;
}

static BOOL redeep_desktop_resize(rdpContext* context)
{
    if (!context)
        return FALSE;

    redeep_session_t* session = REDEEP_FROM_CONTEXT(context);
    rdpSettings* settings = context->settings;

    if (!session || !settings)
        return TRUE;

    UINT32 width = freerdp_settings_get_uint32(settings, FreeRDP_DesktopWidth);
    UINT32 height = freerdp_settings_get_uint32(settings, FreeRDP_DesktopHeight);

    /* Defer gdi_resize to the main thread: the Swift side must release the
       old bitmap context (which points into the framebuffer) BEFORE the
       framebuffer is reallocated. */
    session->pending_resize_width = width;
    session->pending_resize_height = height;
    session->has_pending_resize = TRUE;

    if (session->callbacks.on_desktop_resize && session->callback_ctx)
        session->callbacks.on_desktop_resize(session->callback_ctx, width, height);

    return TRUE;
}

/* --------------------------------------------------------------------------- */
/* Display Control (dynamic resize)                                           */
/* --------------------------------------------------------------------------- */

/* Called when the server sends the Display Control caps PDU — the host
   supports dynamic framebuffer resizing. */
static UINT redeep_disp_caps(DispClientContext* disp, UINT32 maxNumMonitors,
                             UINT32 maxMonitorAreaFactorA, UINT32 maxMonitorAreaFactorB)
{
    (void)maxNumMonitors; (void)maxMonitorAreaFactorA; (void)maxMonitorAreaFactorB;

    DispClientContext* context = disp;
    if (!context || !context->custom)
        return CHANNEL_RC_OK;

    redeep_session_t* session = (redeep_session_t*)context->custom;
    if (session && !session->resize_supported)
    {
        session->resize_supported = TRUE;
        if (session->callbacks.on_resize_supported && session->callback_ctx)
            session->callbacks.on_resize_supported(session->callback_ctx, true);
    }
    return CHANNEL_RC_OK;
}

/* --------------------------------------------------------------------------- */
/* Clipboard (cliprdr)                                                         */
/* --------------------------------------------------------------------------- */

#define REDEEP_CF_TEXT          1u
#define REDEEP_CF_OEMTEXT       7u
#define REDEEP_CF_UNICODETEXT   13u

/* Send the local clipboard advertisement (CB_FORMAT_LIST) to the host. The
   advertisement is just the set of formats we offer — the data itself is sent
   in response to the host's request. */
static void redeep_clipboard_send_advertisement(redeep_session_t* session)
{
    if (!session || !session->cliprdr || !session->clipboard_channel_open)
        return;

    BOOL has_text = FALSE;
    EnterCriticalSection(&session->clipboard_lock);
    has_text = session->local_clipboard_text && session->local_clipboard_text_size > 0;
    LeaveCriticalSection(&session->clipboard_lock);

    CLIPRDR_FORMAT formats[1] = WINPR_C_ARRAY_INIT;
    CLIPRDR_FORMAT_LIST formatList = WINPR_C_ARRAY_INIT;
    formatList.common.msgType = CB_FORMAT_LIST;
    formatList.common.msgFlags = 0;
    formatList.common.dataLen = 0;

    if (has_text)
    {
        formats[0].formatId = REDEEP_CF_UNICODETEXT;
        formats[0].formatName = nullptr;
        formatList.numFormats = 1;
        formatList.formats = formats;
    }

    (void)session->cliprdr->ClientFormatList(session->cliprdr, &formatList);
}

/* Ask the host for the data of the given format. */
static void redeep_clipboard_request_data(redeep_session_t* session, uint32_t formatId)
{
    if (!session || !session->cliprdr || !session->clipboard_channel_open)
        return;

    session->clipboard_requested_format_id = formatId;

    CLIPRDR_FORMAT_DATA_REQUEST request = WINPR_C_ARRAY_INIT;
    request.common.msgType = CB_FORMAT_DATA_REQUEST;
    request.common.msgFlags = 0;
    request.requestedFormatId = formatId;

    (void)session->cliprdr->ClientFormatDataRequest(session->cliprdr, &request);
}

static UINT redeep_clipboard_monitor_ready(CliprdrClientContext* cliprdr,
                                           const CLIPRDR_MONITOR_READY* monitorReady)
{
    (void)monitorReady;
    if (!cliprdr)
        return CHANNEL_RC_OK;

    redeep_session_t* session = (redeep_session_t*)cliprdr->custom;
    if (!session)
        return CHANNEL_RC_OK;

    /* Advertise capabilities: version 2, no flags (standard formats only — no
       long format names, no file clip). */
    CLIPRDR_GENERAL_CAPABILITY_SET generalCapabilitySet = WINPR_C_ARRAY_INIT;
    CLIPRDR_CAPABILITIES capabilities = WINPR_C_ARRAY_INIT;
    capabilities.cCapabilitiesSets = 1;
    capabilities.capabilitySets = (CLIPRDR_CAPABILITY_SET*)&generalCapabilitySet;
    generalCapabilitySet.capabilitySetType = CB_CAPSTYPE_GENERAL;
    generalCapabilitySet.capabilitySetLength = 12;
    generalCapabilitySet.version = CB_CAPS_VERSION_2;
    generalCapabilitySet.generalFlags = 0;

    (void)cliprdr->ClientCapabilities(cliprdr, &capabilities);
    redeep_clipboard_send_advertisement(session);
    return CHANNEL_RC_OK;
}

static UINT redeep_clipboard_server_capabilities(CliprdrClientContext* cliprdr,
                                                 const CLIPRDR_CAPABILITIES* capabilities)
{
    (void)cliprdr; (void)capabilities;
    return CHANNEL_RC_OK;
}

static UINT redeep_clipboard_server_format_list(CliprdrClientContext* cliprdr,
                                                const CLIPRDR_FORMAT_LIST* formatList)
{
    if (!cliprdr)
        return CHANNEL_RC_OK;

    redeep_session_t* session = (redeep_session_t*)cliprdr->custom;
    if (!session)
        return CHANNEL_RC_OK;

    /* Acknowledge the server's list. */
    CLIPRDR_FORMAT_LIST_RESPONSE response = WINPR_C_ARRAY_INIT;
    response.common.msgType = CB_FORMAT_LIST_RESPONSE;
    response.common.msgFlags = CB_RESPONSE_OK;
    response.common.dataLen = 0;
    (void)cliprdr->ClientFormatListResponse(cliprdr, &response);

    if (!formatList || formatList->numFormats == 0)
    {
        /* The server cleared its clipboard. */
        if (session->callbacks.on_clipboard_cleared && session->callback_ctx)
            session->callbacks.on_clipboard_cleared(session->callback_ctx);
        return CHANNEL_RC_OK;
    }

    /* Prefer CF_UNICODETEXT, then CF_TEXT, then CF_OEMTEXT. */
    uint32_t best = 0;
    uint32_t fallback = 0;
    for (uint32_t i = 0; i < formatList->numFormats; i++)
    {
        const uint32_t id = formatList->formats[i].formatId;
        if (id == REDEEP_CF_UNICODETEXT)
        {
            best = REDEEP_CF_UNICODETEXT;
            break;
        }
        if (id == REDEEP_CF_TEXT || id == REDEEP_CF_OEMTEXT)
            fallback = id;
    }
    if (best == 0)
        best = fallback;

    if (best == 0)
        return CHANNEL_RC_OK;

    redeep_clipboard_request_data(session, best);
    return CHANNEL_RC_OK;
}

static UINT redeep_clipboard_server_format_list_response(CliprdrClientContext* cliprdr,
                                                         const CLIPRDR_FORMAT_LIST_RESPONSE* formatListResponse)
{
    (void)cliprdr; (void)formatListResponse;
    return CHANNEL_RC_OK;
}

static UINT redeep_clipboard_server_lock_clipboard_data(CliprdrClientContext* cliprdr,
                                                        const CLIPRDR_LOCK_CLIPBOARD_DATA* lockClipboardData)
{
    (void)cliprdr; (void)lockClipboardData;
    return CHANNEL_RC_OK;
}

static UINT redeep_clipboard_server_unlock_clipboard_data(CliprdrClientContext* cliprdr,
                                                          const CLIPRDR_UNLOCK_CLIPBOARD_DATA* unlockClipboardData)
{
    (void)cliprdr; (void)unlockClipboardData;
    return CHANNEL_RC_OK;
}

static UINT redeep_clipboard_server_file_contents_request(CliprdrClientContext* cliprdr,
                                                          const CLIPRDR_FILE_CONTENTS_REQUEST* fileContentsRequest)
{
    (void)cliprdr; (void)fileContentsRequest;
    return CHANNEL_RC_OK;
}

static UINT redeep_clipboard_server_file_contents_response(CliprdrClientContext* cliprdr,
                                                           const CLIPRDR_FILE_CONTENTS_RESPONSE* fileContentsResponse)
{
    (void)cliprdr; (void)fileContentsResponse;
    return CHANNEL_RC_OK;
}

static UINT redeep_clipboard_server_format_data_request(CliprdrClientContext* cliprdr,
                                                        const CLIPRDR_FORMAT_DATA_REQUEST* formatDataRequest)
{
    if (!cliprdr)
        return CHANNEL_RC_OK;

    redeep_session_t* session = (redeep_session_t*)cliprdr->custom;
    if (!session)
        return CHANNEL_RC_OK;

    const uint32_t requested = formatDataRequest ? formatDataRequest->requestedFormatId : 0;

    /* The local clipboard is advertised as CF_UNICODETEXT (UTF-16LE). */
    const char* text = nullptr;
    uint32_t text_size = 0;
    EnterCriticalSection(&session->clipboard_lock);
    text = session->local_clipboard_text;
    text_size = session->local_clipboard_text_size;
    LeaveCriticalSection(&session->clipboard_lock);

    CLIPRDR_FORMAT_DATA_RESPONSE response = WINPR_C_ARRAY_INIT;
    response.common.msgFlags = CB_RESPONSE_FAIL;
    response.common.dataLen = 0;
    response.requestedFormatData = nullptr;

    if (text && text_size > 0 && requested == REDEEP_CF_UNICODETEXT)
    {
        size_t wide_char_count = 0;
        WCHAR* wide = ConvertUtf8NToWCharAlloc(text, text_size, &wide_char_count);
        if (wide)
        {
            /* UTF-16LE, terminated — the standard CF_UNICODETEXT convention. */
            response.common.msgFlags = CB_RESPONSE_OK;
            response.common.dataLen = (uint32_t)((wide_char_count + 1) * sizeof(WCHAR));
            response.requestedFormatData = (const BYTE*)wide;

            (void)cliprdr->ClientFormatDataResponse(cliprdr, &response);
            free(wide);
            return CHANNEL_RC_OK;
        }
    }

    (void)cliprdr->ClientFormatDataResponse(cliprdr, &response);
    return CHANNEL_RC_OK;
}

static UINT redeep_clipboard_server_format_data_response(CliprdrClientContext* cliprdr,
                                                         const CLIPRDR_FORMAT_DATA_RESPONSE* formatDataResponse)
{
    if (!cliprdr)
        return CHANNEL_RC_OK;

    redeep_session_t* session = (redeep_session_t*)cliprdr->custom;
    if (!session || !formatDataResponse)
        return CHANNEL_RC_OK;

    if (formatDataResponse->common.msgFlags & CB_RESPONSE_FAIL)
        return CHANNEL_RC_OK;

    const uint32_t size = formatDataResponse->common.dataLen;
    if (size == 0 || !formatDataResponse->requestedFormatData)
        return CHANNEL_RC_OK;

    /* The data pointer is valid only during this call — the Swift side copies it. */
    if (session->callbacks.on_clipboard_received && session->callback_ctx)
    {
        session->callbacks.on_clipboard_received(session->callback_ctx,
                                                 session->clipboard_requested_format_id,
                                                 formatDataResponse->requestedFormatData,
                                                 size);
    }
    return CHANNEL_RC_OK;
}

/* --------------------------------------------------------------------------- */
/* Channel handlers                                                             */
/* --------------------------------------------------------------------------- */

static void redeep_on_channel_connected(void* context, const ChannelConnectedEventArgs* e)
{
    if (!e)
        return;

    redeep_session_t* session = REDEEP_FROM_CONTEXT((rdpContext*)context);

    if (session && strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0)
    {
        DispClientContext* disp = (DispClientContext*)e->pInterface;
        if (disp)
        {
            session->disp = disp;
            disp->custom = session;
            disp->DisplayControlCaps = redeep_disp_caps;
        }
    }

    if (session && strcmp(e->name, CLIPRDR_CHANNEL_NAME) == 0)
    {
        CliprdrClientContext* cliprdr = (CliprdrClientContext*)e->pInterface;
        if (cliprdr)
        {
            session->cliprdr = cliprdr;
            session->clipboard_channel_open = TRUE;
            cliprdr->custom = session;
            cliprdr->MonitorReady = redeep_clipboard_monitor_ready;
            cliprdr->ServerCapabilities = redeep_clipboard_server_capabilities;
            cliprdr->ServerFormatList = redeep_clipboard_server_format_list;
            cliprdr->ServerFormatListResponse = redeep_clipboard_server_format_list_response;
            cliprdr->ServerLockClipboardData = redeep_clipboard_server_lock_clipboard_data;
            cliprdr->ServerUnlockClipboardData = redeep_clipboard_server_unlock_clipboard_data;
            cliprdr->ServerFormatDataRequest = redeep_clipboard_server_format_data_request;
            cliprdr->ServerFormatDataResponse = redeep_clipboard_server_format_data_response;
            cliprdr->ServerFileContentsRequest = redeep_clipboard_server_file_contents_request;
            cliprdr->ServerFileContentsResponse = redeep_clipboard_server_file_contents_response;
        }
    }

    /* Default: init the graphics pipeline and handle any client-common
       channel logic (e.g. rdpgfx). */
    freerdp_client_OnChannelConnectedEventHandler(context, e);
}

static void redeep_on_channel_disconnected(void* context, const ChannelDisconnectedEventArgs* e)
{
    if (!e)
        return;

    redeep_session_t* session = REDEEP_FROM_CONTEXT((rdpContext*)context);

    if (session && strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0)
    {
        DispClientContext* disp = (DispClientContext*)e->pInterface;
        if (disp)
            disp->custom = nullptr;
        session->disp = nullptr;
        if (session->resize_supported)
        {
            session->resize_supported = FALSE;
            if (session->callbacks.on_resize_supported && session->callback_ctx)
                session->callbacks.on_resize_supported(session->callback_ctx, false);
        }
    }

    if (session && strcmp(e->name, CLIPRDR_CHANNEL_NAME) == 0)
    {
        CliprdrClientContext* cliprdr = (CliprdrClientContext*)e->pInterface;
        if (cliprdr)
            cliprdr->custom = nullptr;
        session->cliprdr = nullptr;
        session->clipboard_channel_open = FALSE;
    }

    freerdp_client_OnChannelDisconnectedEventHandler(context, e);
}


/* --------------------------------------------------------------------------- */
/* Authentication / certificate / retry                                         */
/* --------------------------------------------------------------------------- */

static BOOL redeep_authenticate_ex(freerdp* instance, char** username, char** password,
                                    char** domain, rdp_auth_reason reason)
{
    (void)reason;

    if (!instance || !instance->context || !username || !password || !domain)
        return FALSE;

    redeep_session_t* session = REDEEP_FROM_INSTANCE(instance);
    if (!session)
        return FALSE;

    if (session->callbacks.on_auth_request && session->callback_ctx)
    {
        if (!session->callbacks.on_auth_request(session->callback_ctx))
            return FALSE;
    }

    free(*username);
    free(*password);
    free(*domain);

    *username = dup_str(session->username_copy);
    *password = dup_str(session->password_copy);
    *domain = dup_str(session->domain_copy);

    if (!*username || !*password)
    {
        free(*username);
        free(*password);
        free(*domain);
        *username = nullptr;
        *password = nullptr;
        *domain = nullptr;
        return FALSE;
    }

    return TRUE;
}

/* Shared by the new- and changed-certificate callbacks. With "automatically
   accept any server certificate" set, every certificate is accepted and
   stored; otherwise the app asks the user. Without an app callback the
   certificate is rejected. */
static DWORD redeep_verify_certificate(freerdp* instance, const char* host, UINT16 port,
                                       const char* common_name, const char* subject,
                                       const char* issuer, const char* fingerprint,
                                       const char* old_subject, const char* old_issuer,
                                       const char* old_fingerprint, DWORD flags)
{
    if (!instance)
        return 0;

    redeep_session_t* session = REDEEP_FROM_INSTANCE(instance);
    if (!session)
        return 0;

    if (session->config.accept_all_certificates)
        return 1;

    if (session->callbacks.on_certificate_verify && session->callback_ctx)
    {
        return session->callbacks.on_certificate_verify(
            session->callback_ctx, host, port, common_name, subject, issuer, fingerprint,
            old_subject, old_issuer, old_fingerprint, flags);
    }

    return 0;
}

static DWORD redeep_verify_certificate_ex(freerdp* instance, const char* host, UINT16 port,
                                          const char* common_name, const char* subject,
                                          const char* issuer, const char* fingerprint,
                                          DWORD flags)
{
    return redeep_verify_certificate(instance, host, port, common_name, subject, issuer,
                                     fingerprint, NULL, NULL, NULL, flags);
}

static DWORD redeep_verify_changed_certificate_ex(freerdp* instance, const char* host,
                                                  UINT16 port, const char* common_name,
                                                  const char* subject, const char* issuer,
                                                  const char* fingerprint,
                                                  const char* old_subject, const char* old_issuer,
                                                  const char* old_fingerprint, DWORD flags)
{
    return redeep_verify_certificate(instance, host, port, common_name, subject, issuer,
                                     fingerprint, old_subject, old_issuer, old_fingerprint,
                                     flags | VERIFY_CERT_FLAG_CHANGED);
}

static SSIZE_T redeep_retry_dialog(freerdp* instance, const char* what, size_t current,
                                   void* userarg)
{
    (void)instance; (void)what; (void)current; (void)userarg;
    return -1;
}

static int redeep_logon_error_info(freerdp* instance, UINT32 data, UINT32 type)
{
    redeep_session_t* session = REDEEP_FROM_INSTANCE(instance);
    if (session)
        notify_logon_error(session, data, type);
    return 0;
}


/* --------------------------------------------------------------------------- */
/* Pre / Post connect                                                           */
/* --------------------------------------------------------------------------- */

static BOOL redeep_pre_connect(freerdp* instance)
{
    if (!instance || !instance->context)
        return FALSE;

    rdpSettings* settings = instance->context->settings;
    rdpUpdate* update = instance->context->update;

    if (!settings || !update)
        return FALSE;

    update->BeginPaint = redeep_begin_paint;
    update->EndPaint = redeep_end_paint;
    update->DesktopResize = redeep_desktop_resize;

    if (!freerdp_settings_get_string(settings, FreeRDP_ServerHostname))
        return FALSE;

    if (!freerdp_settings_set_uint32(settings, FreeRDP_OsMajorType, OSMAJORTYPE_MACINTOSH))
        return FALSE;
    if (!freerdp_settings_set_uint32(settings, FreeRDP_OsMinorType, OSMINORTYPE_MACINTOSH))
        return FALSE;

    if (PubSub_SubscribeChannelConnected(instance->context->pubSub,
                                        redeep_on_channel_connected) != CHANNEL_RC_OK)
    {
        WLog_ERR(TAG, "Could not subscribe to ChannelConnected event");
        return FALSE;
    }
    if (PubSub_SubscribeChannelDisconnected(instance->context->pubSub,
                                            redeep_on_channel_disconnected) != CHANNEL_RC_OK)
    {
        WLog_ERR(TAG, "Could not subscribe to ChannelDisconnected event");
        return FALSE;
    }

    if (!freerdp_client_load_addins(instance->context->channels, settings))
    {
        WLog_ERR(TAG, "Failed to load addins");
        return FALSE;
    }

    return TRUE;
}

static BOOL redeep_post_connect(freerdp* instance)
{
    if (!instance || !instance->context)
        return FALSE;

    if (!gdi_init(instance, PIXEL_FORMAT_XRGB32))
        return FALSE;

    if (!redeep_register_pointer(instance->context->graphics))
        return FALSE;

    return TRUE;
}

static void redeep_post_disconnect(freerdp* instance)
{
    if (!instance || !instance->context)
        return;

    PubSub_UnsubscribeChannelConnected(instance->context->pubSub,
                                       redeep_on_channel_connected);
    PubSub_UnsubscribeChannelDisconnected(instance->context->pubSub,
                                          redeep_on_channel_disconnected);

    gdi_free(instance);
}

/* --------------------------------------------------------------------------- */
/* Client entry points                                                          */
/* --------------------------------------------------------------------------- */

static BOOL redeep_client_new(freerdp* instance, rdpContext* context)
{
    (void)context;

    if (!instance)
        return FALSE;

    redeep_session_t* session = REDEEP_FROM_INSTANCE(instance);
    if (!session)
        return FALSE;

    session->instance = instance;

    instance->PreConnect = redeep_pre_connect;
    instance->PostConnect = redeep_post_connect;
    instance->PostDisconnect = redeep_post_disconnect;
    instance->AuthenticateEx = redeep_authenticate_ex;
    instance->VerifyCertificateEx = redeep_verify_certificate_ex;
    instance->VerifyChangedCertificateEx = redeep_verify_changed_certificate_ex;
    instance->RetryDialog = redeep_retry_dialog;
    instance->LogonErrorInfo = redeep_logon_error_info;

    return TRUE;
}

static void redeep_client_free(freerdp* instance, rdpContext* context)
{
    (void)context;

    if (!instance)
        return;

    redeep_session_t* session = REDEEP_FROM_INSTANCE(instance);
    if (!session)
        return;

    if (session->stop_event)
    {
        (void)CloseHandle(session->stop_event);
        session->stop_event = nullptr;
    }
}

static int redeep_rdp_client_entry(RDP_CLIENT_ENTRY_POINTS* pEntryPoints)
{
    WINPR_ASSERT(pEntryPoints);

    memset(pEntryPoints, 0, sizeof(RDP_CLIENT_ENTRY_POINTS));
    pEntryPoints->Version = RDP_CLIENT_INTERFACE_VERSION;
    pEntryPoints->Size = sizeof(RDP_CLIENT_ENTRY_POINTS_V1);
    pEntryPoints->GlobalInit = nullptr;
    pEntryPoints->GlobalUninit = nullptr;
    pEntryPoints->ContextSize = sizeof(redeep_session_t);
    pEntryPoints->ClientNew = redeep_client_new;
    pEntryPoints->ClientFree = redeep_client_free;
    pEntryPoints->ClientStart = nullptr;
    pEntryPoints->ClientStop = nullptr;
    return 0;
}


/* --------------------------------------------------------------------------- */
/* Session lifecycle                                                            */
/* --------------------------------------------------------------------------- */

redeep_session_t* redeep_session_create(const redeep_config_t* config)
{
    if (!config || !config->hostname || strlen(config->hostname) == 0)
        return nullptr;

    signal(SIGPIPE, SIG_IGN);

    RDP_CLIENT_ENTRY_POINTS entryPoints = WINPR_C_ARRAY_INIT;
    if (redeep_rdp_client_entry(&entryPoints) != 0)
        return nullptr;

    rdpContext* context = freerdp_client_context_new(&entryPoints);
    if (!context)
        return nullptr;

    redeep_session_t* session = (redeep_session_t*)context;
    session->config = *config;
    /* Only valid during this call (the caller frees it): used below, never kept. */
    session->config.config_path = nullptr;
    session->username_copy = dup_str(config->username);
    session->password_copy = dup_str(config->password);
    session->domain_copy = dup_str(config->domain);

    session->stop_event = CreateEvent(nullptr, TRUE, FALSE, nullptr);
    if (!session->stop_event)
    {
        freerdp_client_context_free(context);
        return nullptr;
    }

    InitializeCriticalSection(&session->clipboard_lock);
    session->local_clipboard_text = nullptr;
    session->local_clipboard_text_size = 0;
    session->clipboard_requested_format_id = 0;
    session->cliprdr = nullptr;
    session->clipboard_channel_open = FALSE;

    freerdp* instance = context->instance;
    if (!instance)
    {
        DeleteCriticalSection(&session->clipboard_lock);
        freerdp_client_context_free(context);
        return nullptr;
    }
    session->instance = instance;

    rdpSettings* settings = context->settings;
    if (!settings)
    {
        DeleteCriticalSection(&session->clipboard_lock);
        freerdp_client_context_free(context);
        return nullptr;
    }

    uint16_t port = config->port ? config->port : 3389;
    uint32_t width = config->desktop_width >= 64 ? config->desktop_width : 1280;
    uint32_t height = config->desktop_height >= 64 ? config->desktop_height : 800;
    uint32_t depth = config->color_depth ? config->color_depth : 32;

    /* Where FreeRDP keeps its data: server/ and certs/ (certificate store) and
       licenses/. Read at connect time, so setting it here covers all three. */
    if (config->config_path &&
        !freerdp_settings_set_string(settings, FreeRDP_ConfigPath, config->config_path))
        goto fail;

    if (!freerdp_settings_set_string(settings, FreeRDP_ServerHostname, config->hostname))
        goto fail;
    if (!freerdp_settings_set_uint32(settings, FreeRDP_ServerPort, port))
        goto fail;
    if (!freerdp_settings_set_uint32(settings, FreeRDP_DesktopWidth, width))
        goto fail;
    if (!freerdp_settings_set_uint32(settings, FreeRDP_DesktopHeight, height))
        goto fail;
    if (!freerdp_settings_set_uint32(settings, FreeRDP_ColorDepth, depth))
        goto fail;

    if (config->username && strlen(config->username) > 0)
        if (!freerdp_settings_set_string(settings, FreeRDP_Username, config->username))
            goto fail;
    if (config->password && strlen(config->password) > 0)
        if (!freerdp_settings_set_string(settings, FreeRDP_Password, config->password))
            goto fail;
    if (config->domain && strlen(config->domain) > 0)
        if (!freerdp_settings_set_string(settings, FreeRDP_Domain, config->domain))
            goto fail;

    bool hasCredentials = (config->username && strlen(config->username) > 0 &&
                           config->password && strlen(config->password) > 0);
    if (!freerdp_settings_set_bool(settings, FreeRDP_AutoLogonEnabled,
                                   config->auto_logon && hasCredentials))
        goto fail;

    if (!freerdp_settings_set_bool(settings, FreeRDP_GrabMouse, config->grab_mouse))
        goto fail;

    if (!freerdp_settings_set_bool(settings, FreeRDP_SoftwareGdi, config->software_gdi))
        goto fail;

    if (!freerdp_settings_set_bool(settings, FreeRDP_SupportGraphicsPipeline, TRUE))
        goto fail;

    if (!freerdp_settings_set_bool(settings, FreeRDP_SupportDisplayControl, TRUE))
        goto fail;

    /* Allow the host to signal dynamic framebuffer resizing via the display
       control channel. */
    if (!freerdp_settings_set_bool(settings, FreeRDP_DynamicResolutionUpdate, TRUE))
        goto fail;

    if (config->fullscreen)
    {
        if (!freerdp_settings_set_bool(settings, FreeRDP_Fullscreen, TRUE))
            goto fail;
    }

    /* Request session ID 0 in the cluster data (mstsc /admin). Since Server
       2008 this yields an administrative session exempt from RDS licensing,
       not the physical console. */
    if (config->admin_session)
    {
        if (!freerdp_settings_set_bool(settings, FreeRDP_ConsoleSession, TRUE))
            goto fail;
    }

    /* Clipboard redirection: the cliprdr channel is linked and enabled by
       default. The Swift side owns the pasteboard; the shim advertises the
       local text and delivers the host's clipboard text back to the app. */
    if (!freerdp_settings_set_bool(settings, FreeRDP_RedirectClipboard, TRUE))
        goto fail;

    /* The heartbeat/network-auto-detect/multitransport features require the
       rdpdr channel (disabled in our minimal build). Disable them so the
       addin loader doesn't try to load rdpdr. */
    if (!freerdp_settings_set_bool(settings, FreeRDP_SupportHeartbeatPdu, FALSE))
        goto fail;
    if (!freerdp_settings_set_bool(settings, FreeRDP_NetworkAutoDetect, FALSE))
        goto fail;
    if (!freerdp_settings_set_bool(settings, FreeRDP_SupportMultitransport, FALSE))
        goto fail;

    return session;

fail:
    {
        char* username = session->username_copy;
        char* password = session->password_copy;
        char* domain = session->domain_copy;
        char* clipboard_text = session->local_clipboard_text;
        DeleteCriticalSection(&session->clipboard_lock);
        free(clipboard_text);
        freerdp_client_context_free(context);
        free(username);
        free(password);
        free(domain);
    }
    return nullptr;
}

void redeep_session_free(redeep_session_t* session)
{
    if (!session)
        return;

    /* Steal the copies before the context is freed — after
       freerdp_client_context_free() the session memory is invalid. */
    char* username = session->username_copy;
    char* password = session->password_copy;
    char* domain = session->domain_copy;
    char* clipboard_text = session->local_clipboard_text;

    DeleteCriticalSection(&session->clipboard_lock);

    freerdp_client_context_free(&session->context.context);

    free(username);
    free(password);
    free(domain);
    free(clipboard_text);
}

void redeep_session_set_callbacks(redeep_session_t* session,
                                  const redeep_callbacks_t* callbacks, void* ctx)
{
    if (!session)
        return;

    memset(&session->callbacks, 0, sizeof(session->callbacks));
    if (callbacks)
        session->callbacks = *callbacks;
    session->callback_ctx = ctx;
}


/* --------------------------------------------------------------------------- */
/* Run loop                                                                     */
/* --------------------------------------------------------------------------- */

int redeep_session_start(redeep_session_t* session)
{
    if (!session)
        return -1;

    freerdp* instance = session->instance;
    if (!instance)
        return -1;

    notify_state(session, REDEEP_STATE_CONNECTING);

    /* A stop requested before the run loop started (e.g. Cancel clicked while
       connecting) — bail out immediately instead of connecting. */
    if (session->stop_event &&
        WaitForSingleObject(session->stop_event, 0) == WAIT_OBJECT_0)
    {
        notify_state(session, REDEEP_STATE_FAILED);
        return -1;
    }

    const UINT64 connect_started = GetTickCount64();
    if (!freerdp_connect(instance))
    {
        notify_connect_error(session, GetTickCount64() - connect_started);
        notify_state(session, REDEEP_STATE_FAILED);
        return -1;
    }

    notify_state(session, REDEEP_STATE_CONNECTED);

    HANDLE events[16] = WINPR_C_ARRAY_INIT;

    while (!freerdp_shall_disconnect_context(instance->context))
    {
        DWORD nCount = freerdp_get_event_handles(instance->context, events, 16);
        if (nCount == 0)
            break;

        events[nCount++] = session->stop_event;

        DWORD status = WaitForMultipleObjects(nCount, events, FALSE, INFINITE);

        if (status == WAIT_FAILED)
            break;

        if (status == WAIT_OBJECT_0 + nCount - 1)
            break; /* stop requested */

        if (!freerdp_check_event_handles(instance->context))
            break;
    }

    notify_state(session, REDEEP_STATE_DISCONNECTED);

    (void)freerdp_disconnect(instance);
    return 0;
}

void redeep_session_stop(redeep_session_t* session)
{
    if (!session)
        return;

    /* Abort an in-progress connection so stop() takes effect even while
       freerdp_connect is blocked on the network. */
    freerdp_abort_connect_context(&session->context.context);

    if (session->stop_event)
        (void)SetEvent(session->stop_event);
}

/* --------------------------------------------------------------------------- */
/* Input                                                                        */
/* --------------------------------------------------------------------------- */

void redeep_session_send_mouse_event(redeep_session_t* session, uint16_t flags,
                                     uint16_t x, uint16_t y)
{
    if (!session || !session->instance || !session->instance->context)
        return;

    rdpInput* input = session->instance->context->input;
    if (!input)
        return;

    (void)freerdp_input_send_mouse_event(input, flags, x, y);
}

void redeep_session_send_keyboard_event(redeep_session_t* session, uint16_t flags,
                                        uint16_t mac_keycode)
{
    if (!session || !session->instance || !session->instance->context)
        return;

    rdpInput* input = session->instance->context->input;
    if (!input)
        return;

    /* Map macOS key code → virtual key code → RDP scancode. */
    DWORD vkcode = GetVirtualKeyCodeFromKeycode((DWORD)mac_keycode, WINPR_KEYCODE_TYPE_APPLE);
    DWORD scancode = GetVirtualScanCodeFromVirtualKeyCode(vkcode, WINPR_KBD_TYPE_IBM_ENHANCED);

    uint16_t keyFlags = flags;
    if (scancode & KBDEXT)
        keyFlags |= KBD_FLAGS_EXTENDED;

    (void)freerdp_input_send_keyboard_event(input, keyFlags, (uint8_t)(scancode & 0xFF));
}

void redeep_session_send_modifier_event(redeep_session_t* session, uint8_t scancode, bool down)
{
    if (!session || !session->instance || !session->instance->context)
        return;

    rdpInput* input = session->instance->context->input;
    if (!input)
        return;

    uint16_t keyFlags = down ? KBD_FLAGS_DOWN : KBD_FLAGS_RELEASE;
    (void)freerdp_input_send_keyboard_event(input, keyFlags, scancode);
}

void redeep_session_release_keys(redeep_session_t* session)
{
    if (!session || !session->instance || !session->instance->context)
        return;

    rdpInput* input = session->instance->context->input;
    if (!input)
        return;

    /* Release the modifiers the usual way. */
    (void)freerdp_input_send_keyboard_event(input, KBD_FLAGS_RELEASE, RDP_SCANCODE_LSHIFT);
    (void)freerdp_input_send_keyboard_event(input, KBD_FLAGS_RELEASE, RDP_SCANCODE_LCONTROL);
    (void)freerdp_input_send_keyboard_event(input, KBD_FLAGS_RELEASE, RDP_SCANCODE_LMENU);
    (void)freerdp_input_send_keyboard_event(input, KBD_FLAGS_RELEASE, RDP_SCANCODE_LWIN);
}

/* --------------------------------------------------------------------------- */
/* Framebuffer                                                                  */
/* --------------------------------------------------------------------------- */

bool redeep_session_get_framebuffer(redeep_session_t* session, const uint8_t** buffer,
                                    uint32_t* stride, uint32_t* width, uint32_t* height,
                                    uint32_t* bytes_per_pixel)
{
    if (!session || !session->instance || !session->instance->context)
        return FALSE;

    rdpGdi* gdi = session->instance->context->gdi;
    if (!gdi || !gdi->primary_buffer)
        return FALSE;

    if (buffer)
        *buffer = gdi->primary_buffer;
    if (stride)
        *stride = gdi->stride;
    if (width)
        *width = (uint32_t)gdi->width;
    if (height)
        *height = (uint32_t)gdi->height;
    if (bytes_per_pixel)
        *bytes_per_pixel = FreeRDPGetBytesPerPixel(gdi->dstFormat);

    return TRUE;
}

bool redeep_session_get_dirty_rect(redeep_session_t* session, int32_t* x, int32_t* y,
                                   uint32_t* w, uint32_t* h)
{
    if (!session || !session->has_dirty_rect)
        return FALSE;

    if (x) *x = session->dirty_x;
    if (y) *y = session->dirty_y;
    if (w) *w = session->dirty_w;
    if (h) *h = session->dirty_h;

    session->has_dirty_rect = FALSE;
    return TRUE;
}

bool redeep_session_resize(redeep_session_t* session, uint32_t width, uint32_t height)
{
    if (!session || !session->instance || !session->instance->context)
        return FALSE;

    rdpSettings* settings = session->instance->context->settings;
    rdpGdi* gdi = session->instance->context->gdi;
    if (!settings || !gdi)
        return FALSE;

    if (!freerdp_settings_set_uint32(settings, FreeRDP_DesktopWidth, width))
        return FALSE;
    if (!freerdp_settings_set_uint32(settings, FreeRDP_DesktopHeight, height))
        return FALSE;

    if (!gdi_resize(gdi, width, height))
        return FALSE;

    session->has_pending_resize = FALSE;

    return TRUE;
}


bool redeep_session_resize_to(redeep_session_t* session, uint32_t width, uint32_t height)
{
    if (!session || !session->instance || !session->instance->context)
        return FALSE;

    /* Client-initiated resize is only meaningful when the host supports it. */
    DispClientContext* disp = session->disp;
    if (!disp || !session->resize_supported || !disp->SendMonitorLayout)
        return FALSE;

    if (width < 2 || height < 2)
        return FALSE;

    rdpSettings* settings = session->instance->context->settings;

    DISPLAY_CONTROL_MONITOR_LAYOUT layout = WINPR_C_ARRAY_INIT;
    layout.Flags = DISPLAY_CONTROL_MONITOR_PRIMARY;
    layout.Left = 0;
    layout.Top = 0;
    layout.Width = width;
    layout.Height = height;
    layout.Orientation = freerdp_settings_get_uint16(settings, FreeRDP_DesktopOrientation);
    layout.DesktopScaleFactor = freerdp_settings_get_uint32(settings, FreeRDP_DesktopScaleFactor);
    layout.DeviceScaleFactor = freerdp_settings_get_uint32(settings, FreeRDP_DeviceScaleFactor);

    /* The server responds with a desktop-resize event, delivered via the
       on_desktop_resize callback — the framebuffer is resized there. */
    UINT rc = disp->SendMonitorLayout(disp, 1, &layout);
    return rc == CHANNEL_RC_OK;
}


/* --------------------------------------------------------------------------- */
/* Clipboard                                                                    */
/* --------------------------------------------------------------------------- */

void redeep_session_set_clipboard_text(redeep_session_t* session, const char* text, uint32_t size)
{
    if (!session)
        return;

    char* new_text = nullptr;
    if (text && size > 0)
    {
        new_text = (char*)malloc(size);
        if (new_text)
            memcpy(new_text, text, size);
    }

    EnterCriticalSection(&session->clipboard_lock);
    free(session->local_clipboard_text);
    session->local_clipboard_text = new_text;
    session->local_clipboard_text_size = new_text ? size : 0;
    LeaveCriticalSection(&session->clipboard_lock);

    redeep_clipboard_send_advertisement(session);
}

void redeep_session_clear_clipboard(redeep_session_t* session)
{
    if (!session)
        return;

    EnterCriticalSection(&session->clipboard_lock);
    free(session->local_clipboard_text);
    session->local_clipboard_text = nullptr;
    session->local_clipboard_text_size = 0;
    LeaveCriticalSection(&session->clipboard_lock);

    redeep_clipboard_send_advertisement(session);
}


const char* redeep_freerdp_version(void)
{
    return freerdp_get_version_string();
}

const char* redeep_freerdp_build_revision(void)
{
    return freerdp_get_build_revision();
}
