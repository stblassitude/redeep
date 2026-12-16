/*
 * Redeep — C shim around FreeRDP.
 *
 * This header is the single entry point between Swift and the statically
 * linked FreeRDP libraries. All FreeRDP/WinPR types are hidden behind
 * opaque handles and value-type structs.
 */
#ifndef REDEEP_SHIM_H
#define REDEEP_SHIM_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct redeep_session redeep_session_t;

/* ------------------------------------------------------------------ */
/* Configuration                                                       */
/* ------------------------------------------------------------------ */

typedef struct {
    const char* hostname;   /**< RDP server hostname (required) */
    uint16_t    port;       /**< RDP server port (default 3389) */
    const char* username;   /**< logon username (may be NULL) */
    const char* password;   /**< logon password (may be NULL) */
    const char* domain;     /**< logon domain (may be NULL) */
    uint32_t    desktop_width;  /**< requested desktop width (default 1280) */
    uint32_t    desktop_height; /**< requested desktop height (default 800) */
    uint32_t    color_depth;    /**< 32, 24, 16 (default 32) */
    bool        auto_logon;     /**< auto-logon when credentials are set */
    bool        grab_mouse;     /**< grab mouse cursor during session */
    bool        software_gdi;   /**< use software GDI rendering (default true) */
    bool        accept_all_certificates; /**< accept any server certificate */
    bool        fullscreen;     /**< fullscreen mode */
    bool        admin_session;  /**< request the console/admin session (mstsc /admin) */
    const char* config_path;    /**< FreeRDP data directory: stored certificates, licenses
                                     (NULL = FreeRDP's default, ~/.config/freerdp) */
} redeep_config_t;

/* ------------------------------------------------------------------ */
/* Callbacks                                                           */
/* ------------------------------------------------------------------ */

typedef enum {
    REDEEP_STATE_CONNECTING  = 0,
    REDEEP_STATE_AUTHENTICATING = 1,
    REDEEP_STATE_CONNECTED   = 2,
    REDEEP_STATE_DISCONNECTED = 3,
    REDEEP_STATE_FAILED      = 4
} redeep_connection_state_t;

typedef struct {
    /* Dirty-rect notification from the FreeRDP (graphics) thread.
       Swift should mark the view needs-display. */
    void (*on_display_update)(void* ctx, int32_t x, int32_t y, int32_t w, int32_t h);

    /* Desktop resized — Swift should re-create its bitmap context/view. */
    void (*on_desktop_resize)(void* ctx, uint32_t width, uint32_t height);

    /* Remote cursor set / null / default / position. */
    void (*on_pointer_set)(void* ctx, const uint8_t* rgba, uint32_t width, uint32_t height,
                           int32_t hotspot_x, int32_t hotspot_y);
    void (*on_pointer_null)(void* ctx);
    void (*on_pointer_default)(void* ctx);
    void (*on_pointer_position)(void* ctx, uint32_t x, uint32_t y);

    /* Authentication — called when credentials are missing/rejected. */
    bool (*on_auth_request)(void* ctx);

    /* Certificate verification — called on the session thread when FreeRDP
       cannot verify the server's certificate itself (not signed by a trusted
       CA and not stored before), or when it differs from the stored one. For
       a changed certificate the old_* arguments describe the stored one;
       otherwise they are NULL. flags are FreeRDP's VERIFY_CERT_FLAG_* bits.
       Blocks the connection until it returns. Return 1 to accept and store,
       2 to accept for this session only, 0 to reject. */
    uint32_t (*on_certificate_verify)(void* ctx, const char* host, uint16_t port,
                                      const char* common_name, const char* subject,
                                      const char* issuer, const char* fingerprint,
                                      const char* old_subject, const char* old_issuer,
                                      const char* old_fingerprint, uint32_t flags);

    /* Connection state transitions. */
    void (*on_state_change)(void* ctx, int32_t state);

    /* Logon failure — called on authentication errors. */
    void (*on_logon_error)(void* ctx, uint32_t data, uint32_t type);

    /* Host resize support changed: called when the server signals that it
       supports dynamic framebuffer resizing (true), and again when the
       display-control channel disconnects (false). */
    void (*on_resize_supported)(void* ctx, bool supported);

    /* Clipboard: the server sent text data. format_id is the RDP format id
       (e.g. CF_UNICODETEXT); data is raw format data in that format — decode it
       on the app side. */
    void (*on_clipboard_received)(void* ctx, uint32_t format_id, const uint8_t* data, uint32_t size);

    /* Clipboard: the server cleared its clipboard (an empty format list). */
    void (*on_clipboard_cleared)(void* ctx);

    /* The connection attempt failed. Called before the FAILED state change.
       code: FreeRDP's last error (freerdp_get_last_error, class << 16 | type).
       timed_out: the TCP connect ran into its timeout — FreeRDP reports a
       timeout and a refused or unreachable host with the same code, so the
       shim tells them apart by how long the attempt took.
       timeout_ms: the TCP connect timeout in effect.
       name, description: FreeRDP's name and text for the code (may be NULL). */
    void (*on_connect_error)(void* ctx, uint32_t code, bool timed_out, uint32_t timeout_ms,
                             const char* name, const char* description);
} redeep_callbacks_t;

/* ------------------------------------------------------------------ */
/* Lifecycle                                                           */
/* ------------------------------------------------------------------ */

/** Create a session. Returns NULL on failure. The caller owns the session. */
redeep_session_t* redeep_session_create(const redeep_config_t* config);

/** Free a session. Safe to call with NULL. */
void redeep_session_free(redeep_session_t* session);

/** Set the Swift callbacks. ctx is passed back to every callback. */
void redeep_session_set_callbacks(redeep_session_t* session,
                                  const redeep_callbacks_t* callbacks, void* ctx);

/**
 * Start the connection loop on the CALLING thread.
 * Blocks until disconnect/error. Returns 0 on clean disconnect, non-zero on failure.
 * Must be called from a background thread (Swift owns thread lifecycle).
 */
int redeep_session_start(redeep_session_t* session);

/** Request a disconnect. Safe to call from any thread. */
void redeep_session_stop(redeep_session_t* session);

/* ------------------------------------------------------------------ */
/* Input                                                               */
/* ------------------------------------------------------------------ */

void redeep_session_send_mouse_event(redeep_session_t* session, uint16_t flags,
                                     uint16_t x, uint16_t y);

/**
 * Send a keyboard event for the given macOS virtual key code.
 * flags is KBD_FLAGS_DOWN (0x4000) or KBD_FLAGS_RELEASE (0x8000).
 * The shim maps the macOS key code to an RDP scancode internally.
 */
void redeep_session_send_keyboard_event(redeep_session_t* session, uint16_t flags,
                                        uint16_t mac_keycode);

/** Send a modifier key press/release (RDP scancode, e.g. RDP_SCANCODE_LSHIFT). */
void redeep_session_send_modifier_event(redeep_session_t* session, uint8_t scancode, bool down);

/** Release all modifier keys (called when the session ends / view loses focus). */
void redeep_session_release_keys(redeep_session_t* session);

/* ------------------------------------------------------------------ */
/* Framebuffer                                                         */
/* ------------------------------------------------------------------ */

/**
 * Fills output pointers with the current framebuffer. Returns false if the
 * session is not connected (or the buffer is unavailable).
 * The returned pointer is owned by the session; do NOT free it.
 */
bool redeep_session_get_framebuffer(redeep_session_t* session, const uint8_t** buffer,
                                    uint32_t* stride, uint32_t* width, uint32_t* height,
                                    uint32_t* bytes_per_pixel);

/** Read the dirty rect from the last EndPaint call. */
bool redeep_session_get_dirty_rect(redeep_session_t* session, int32_t* x, int32_t* y,
                                   uint32_t* w, uint32_t* h);

/* ------------------------------------------------------------------ */
/* Desktop resize                                                      */
/* ------------------------------------------------------------------ */

bool redeep_session_resize(redeep_session_t* session, uint32_t width, uint32_t height);

/**
 * Request the host to resize the desktop to the given size (client-initiated).
 *
 * Sends a Display Control monitor-layout request. The server responds with a
 * desktop-resize event, which is delivered through the on_desktop_resize
 * callback — the caller should NOT resize the framebuffer itself in response
 * to this call. Returns false when the host does not support dynamic resize
 * (or the display-control channel is unavailable).
 */
bool redeep_session_resize_to(redeep_session_t* session, uint32_t width, uint32_t height);

/* ------------------------------------------------------------------ */
/* Clipboard                                                            */
/* ------------------------------------------------------------------ */

/**
 * Set the local clipboard text (UTF-8). Called by the app when the local
 * pasteboard changes; the shim stores the text and advertises it to the host
 * (a CF_UNICODETEXT format) when the cliprdr channel is connected.
 * An empty text (size 0) clears the stored text.
 */
void redeep_session_set_clipboard_text(redeep_session_t* session, const char* text, uint32_t size);

/**
 * Clear the local clipboard text and advertise an empty clipboard to the host.
 */
void redeep_session_clear_clipboard(redeep_session_t* session);

/* ------------------------------------------------------------------ */
/* Library information                                                  */
/* ------------------------------------------------------------------ */

/** Version string of the linked FreeRDP library (e.g. "3.34.2-dev0"). */
const char* redeep_freerdp_version(void);

/** Build revision (Git commit) of the linked FreeRDP library; may be empty. */
const char* redeep_freerdp_build_revision(void);

#ifdef __cplusplus
}
#endif

#endif /* REDEEP_SHIM_H */
