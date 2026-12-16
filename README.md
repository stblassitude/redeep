# Redeep

A native macOS RDP client written in Swift, built on top of
[FreeRDP](https://github.com/FreeRDP/FreeRDP) (the open-source RDP implementation).

Redeep is a proof-of-concept, locally-built client: it connects to a remote
Windows (or other RDP) desktop over the network, renders the session into an
`NSView`, and forwards mouse and keyboard input back to the server.

## Features

- Swift / SwiftUI app (macOS 14+)
- Connections window: a list of saved connections (name, hostname, port,
  credentials, desktop size), persisted in the app's preferences, with the
  passwords in the login keychain — connect, add, edit and remove entries. The optional name is shown as the window title and
  falls back to the hostname when left empty
- Per-connection session window: each connection opens its own resizable window
  titled with the connection name, at the requested desktop size (1:1 — scaled
  down to fit the screen). Double-clicking an entry in the list opens (or
  brings to the front) its session window; closing the window disconnects the
  session. Window scaling behaves differently depending on the host:
  - Hosts that support dynamic framebuffer resize (via the display-control
    channel): changing the window size resizes the framebuffer accordingly —
    the window is free-form (no aspect-ratio lock) and the framebuffer matches
    the content area at 100% scale.
  - Other hosts: the framebuffer keeps scaling to the window — the content area
    keeps the desktop's aspect ratio. The Window menu gains "Reset Scale to
    100%" (grows/shrinks the window to 100% scale, only when that fits the
    screen) and "Increase Scale" / "Decrease Scale" (±10%).
  - The window supports the system fullscreen toggle (⌃⌘F) — going fullscreen is
    just a window resize, so it behaves like any other resize (host-driven
    framebuffer resize or aspect-ratio scaling, depending on the host).
- Software GDI rendering with the rdpgfx graphics pipeline
- Mouse: move, left/right/middle button, scroll wheel (vertical + horizontal)
- Keyboard: full scancode mapping (macOS key codes → RDP scancodes), modifier tracking.
  Ctrl+Alt+Del works via Fn-Control-Option-Delete (Fn is not exposed to macOS apps, so
  Fn-Delete yields the extended Delete key the host expects)
- Remote cursor rendering
- Desktop resize handling
- Clipboard redirection (text): the local pasteboard is advertised to the host and
  the host's clipboard text is written back to the local pasteboard — both
  directions, both via the cliprdr channel
- Server certificates: a certificate FreeRDP cannot verify is shown for the
  user to trust (always or once) or reject, with a stronger warning when it
  has changed. Per connection, "Automatically accept any server certificate
  (insecure)" skips the check. Trusted certificates are stored in
  `~/Library/Application Support/com.stblassitude.redeep/FreeRDP`
- Optional admin session (`mstsc /admin`)
- Help window (Help → Redeep Help, ⌘?): an overview and a page on the
  connection settings (also reached from the ? button in the connection
  dialog), HTML pages in `Resources/Help` shown with WebKit. The packaged app
  also carries them as an Apple Help Book, so Tips and the Help menu's search
  find them
- Auto-logon with stored credentials
- About window (Redeep menu → About Redeep): app version, a link to the GitHub
  repository, and the version of the linked FreeRDP library
- Updates: Help → Check for Updates… looks for a newer GitHub release, and the
  app checks in the background at launch (at most once a day; it stays silent
  unless an update is available). An update is downloaded, verified against the
  release's `SHA256SUMS`, its bundle identifier, version and code signature (the
  same Developer ID team when the running app is team-signed), then swapped in
  place and relaunched. If the app's folder is not writable, the new app is
  saved in Downloads and shown in the Finder instead

## Not supported and known limitations

Redeep implements the desktop, input and text clipboard. These RDP features are
not supported (the corresponding FreeRDP channels are not built, see
`scripts/build-freerdp.sh`):

- **Audio**: no sound output (rdpsnd) and no microphone input (audin).
- **Device redirection**: no drives/folders, printers, smart cards, serial or
  parallel ports (rdpdr), no USB devices (urbdrc), no cameras (rdpecam).
- **Clipboard beyond text**: no files or images.
- **Multiple monitors**: one window, one display.
- **RemoteApp** (rail): no seamless remote application windows.
- **Video**: no H.264/AVC codecs (built without FFmpeg) and no video
  redirection or geometry tracking.
- **Touch and pen input** (rdpei), advanced input (ainput), location.
- **Remote Assistance** (remdesk, encomsp).
- **Connection options**: no RD Gateway settings, no Microsoft Entra ID (AAD)
  sign-in, no UDP multitransport — direct TCP connections only.
- **No interactive auth prompt.** Credentials are taken from the saved connection.
  If the server rejects them, the connection fails; expired passwords cannot
  be changed.
- macOS system/app-level shortcuts (e.g. Cmd+C, Cmd+Q, Cmd+Tab) are intercepted locally and are not forwarded. Only plain modifier+key combinations are forwarded — Ctrl+Alt+Del works via Fn-Control-Option-Delete.
- The connection runs on a single background thread; there is no reconnect/retry UI.

## Requirements

- macOS 27+ on Apple Silicon (the vendored homebrew dependencies — OpenSSL,
  jansson, uriparser — are built against the current SDK)
- Xcode command line tools (or full Xcode)
- CMake ≥ 3.13 (via Homebrew)
- pkg-config and OpenSSL, jansson, uriparser (via Homebrew)
  ```sh
  brew install openssl@4 jansson uriparser
  ```

## Build

```sh
# 1. Build FreeRDP (static) into vendor/ — takes a few minutes the first time
scripts/build-freerdp.sh

# 2. Build the Swift package
swift build

# 3. Run
swift run
```

The vendored FreeRDP artifacts (`vendor/`) are **gitignored** — they are built
by `scripts/build-freerdp.sh`. The script clones the FreeRDP release pinned in
`FREERDP_VERSION` (Renovate proposes updates), configures it with a
minimal channel set (rdpgfx, disp, cliprdr, drdynvc), and copies the static
libraries and headers into `vendor/`. The dynamic dependencies (OpenSSL,
jansson, uriparser) are vendored as dylibs and bundled into the app.

## Package a distributable app

```sh
scripts/package-app.sh
open Redeep.app
```

This builds a release binary, assembles `Redeep.app` (executable + vendored
dylibs in `Contents/Frameworks/` + Info.plist + app icon), fixes the rpath,
and ad-hoc codesigns the bundle.

The app icon is generated from `Resources/redeep.svg` — after editing the SVG,
regenerate `Resources/AppIcon.icns` with `scripts/make-icon.sh`
(requires `brew install librsvg`).

## Architecture

```
┌──────────────────────────────────────────────────────────┐
│  SwiftUI app (Redeep)                                     │
│  ConnectionsWindow → ConnectionsView                      │
│    (list, add/edit sheet, delete)                         │
│  SessionWindow  → SessionView                             │
│    (RDPView per connection)                               │
│  ConnectionsStore — saved connections (UserDefaults)      │
└──────────────┬───────────────────────────────────────────┘
               │
┌──────────────▼───────────────────────────────────────────┐
│  RedeepCore (Swift)                                      │
│  RDPSession ── owns lifecycle, callbacks, worker thread   │
│  RDPView    ── NSView: rendering + input forwarding       │
│  CallbackBox ── C function-pointer trampolines            │
└──────────────┬───────────────────────────────────────────┘
               │  C ABI (redeep_shim.h)
┌──────────────▼───────────────────────────────────────────┐
│  CFreeRDP (C shim)                                       │
│  redeep_shim.c — FreeRDP client context, run loop         │
└──────────────┬───────────────────────────────────────────┘
               │  static libs
┌──────────────▼───────────────────────────────────────────┐
│  FreeRDP 3.34 + WinPR (static, minimal channels)         │
└──────────────────────────────────────────────────────────┘
```

### Threading model

- The SwiftUI main thread owns the window and the `RDPView`.
- The RDP connection loop runs on a background thread (`redeep-rdp-worker`).
- Callbacks from FreeRDP (dirty rect, cursor, resize) are delivered on that
  thread; the shim forwards them to the main thread via `DispatchQueue.main.async`.

### Rendering

The FreeRDP primary buffer is a `XRGB32` framebuffer. The `RDPView` wraps it in a
`CGBitmapContext` and draws it (aspect-fit) in `draw(_:)`. On desktop resize,
the context is recreated.

## Testing

```sh
swift test
```

The tests exercise the config model and session lifecycle (creation/destruction
with an unroutable hostname — no live server required).

## License

Redeep is released under the Apache License 2.0 (same as FreeRDP). FreeRDP and
WinPR are © their respective authors; see `vendor/` for their license texts.
