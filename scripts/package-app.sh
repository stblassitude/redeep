#!/bin/bash
# Package Redeep into a distributable .app bundle.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

APP_NAME="Redeep"
APP_BUNDLE="$REPO_ROOT/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
FRAMEWORKS_DIR="$CONTENTS/Frameworks"

# 0. Version -------------------------------------------------------------------
#    Prefer REDEEP_VERSION (set by the release workflow from the Git tag),
#    then the most recent annotated/lightweight tag, then the value currently
#    in scripts/Info.plist (local builds without tags).
VERSION="${REDEEP_VERSION:-$(git -C "$REPO_ROOT" describe --tags --abbrev=0 --match 'v*' 2>/dev/null || true)}"
VERSION="${VERSION#v}"
if [ -z "$VERSION" ]; then
  VERSION="$(plutil -extract CFBundleShortVersionString raw "$REPO_ROOT/scripts/Info.plist" 2>/dev/null || echo "0.0.0")"
fi
echo "==> Version: $VERSION"

# 1. Build (release) -----------------------------------------------------------
echo "==> Building $APP_NAME (release)"
swift build -c release

EXECUTABLE="$REPO_ROOT/.build/release/$APP_NAME"

# 2. Create the bundle layout --------------------------------------------------
echo "==> Assembling $APP_BUNDLE"
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR"

cp "$EXECUTABLE" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

# 3. Vendor the dynamic dependencies -------------------------------------------
#    (liburiparser, libssl, libcrypto, libjansson)
for dylib in liburiparser.1.dylib libssl.4.dylib libcrypto.4.dylib libjansson.4.dylib; do
  if [ -f "$REPO_ROOT/vendor/lib/$dylib" ]; then
    cp "$REPO_ROOT/vendor/lib/$dylib" "$FRAMEWORKS_DIR/"
  else
    echo "WARNING: $dylib not found in vendor/lib — run scripts/build-freerdp.sh"
  fi
done

# 4. Info.plist and icon ---------------------------------------------------------
cp "$REPO_ROOT/scripts/Info.plist" "$CONTENTS/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$CONTENTS/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$CONTENTS/Info.plist"
mkdir -p "$CONTENTS/Resources"
cp "$REPO_ROOT/Resources/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"

# 4a. Translations of the menus and windows: compile the String Catalog into
#     one <language>.lproj/Localizable.strings per language.
echo "==> Compiling translations"
xcrun xcstringstool compile "$REPO_ROOT/Resources/Localization/Localizable.xcstrings" \
  --output-directory "$CONTENTS/Resources"
# English is the catalog's source language and gets no file of its own; an
# en.lproj folder still marks it as a localization of the app, so English
# users are not served the first translation macOS happens to find.
mkdir -p "$CONTENTS/Resources/en.lproj"

# 4b. Help: the pages in Resources/Help, packaged as an Apple Help Book, so
#     Tips and the Help menu's search find them. The app's own Help window
#     shows the same pages, from the help book. The book is versioned like
#     the app; its indexes (anchors for Tips, Core Spotlight for search) are
#     generated here, not committed. Each language has its own .lproj folder,
#     with its own indexes and its own book title (the page's AppleTitle);
#     the stylesheet is shared.
echo "==> Building the help book"
HELP_BOOK="$CONTENTS/Resources/Redeep.help"
HELP_RESOURCES="$HELP_BOOK/Contents/Resources"
mkdir -p "$HELP_RESOURCES"
cp "$REPO_ROOT/scripts/HelpBook-Info.plist" "$HELP_BOOK/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$HELP_BOOK/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$HELP_BOOK/Contents/Info.plist"
cp -R "$REPO_ROOT/Resources/Help/" "$HELP_RESOURCES/"
for lproj in "$HELP_RESOURCES"/*.lproj; do
  lang="$(basename "$lproj" .lproj)"
  title="$(sed -n 's/.*<meta name="AppleTitle" content="\([^"]*\)".*/\1/p' "$lproj/index.html")"
  printf '"HPDBookTitle" = "%s";\n' "${title:-Redeep Help}" > "$lproj/InfoPlist.strings"
  hiutil -I lsm -Caf "$lproj/Redeep.helpindex" "$lproj"
  hiutil -I corespotlight -Caf "$lproj/Redeep.cshelpindex" -l "$lang" "$lproj"
done

# 5. Fix rpaths -----------------------------------------------------------------
#    Point the executable at its own Frameworks directory.
install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_DIR/$APP_NAME" 2>/dev/null || true
# Rewrite absolute install names (e.g. /opt/homebrew/...) to the bundled copies
# in Contents/Frameworks, so the app does not depend on the build machine.
otool -L "$MACOS_DIR/$APP_NAME" | tail -n +2 | awk '{print $1}' | while read -r lib; do
  base="$(basename "$lib")"
  if [ -f "$FRAMEWORKS_DIR/$base" ]; then
    install_name_tool -change "$lib" "@rpath/$base" "$MACOS_DIR/$APP_NAME"
  fi
done
# Make sure the vendored dylibs are located from inside the bundle.
# The dylibs copied from Homebrew also declare absolute dependencies on each
# other (e.g. libssl -> /opt/homebrew/.../libcrypto.4.dylib). Those must be
# rewritten too, otherwise dyld loads the build machine's Homebrew copy —
# which fails library validation (different Team ID) on hardened-runtime
# builds and is simply missing on machines without Homebrew.
for dylib in "$FRAMEWORKS_DIR"/*.dylib; do
  [ -f "$dylib" ] || continue
  chmod u+w "$dylib"
  install_name_tool -id "@rpath/$(basename "$dylib")" "$dylib"
  otool -L "$dylib" | tail -n +2 | awk '{print $1}' | while read -r dep; do
    base="$(basename "$dep")"
    if [ -f "$FRAMEWORKS_DIR/$base" ]; then
      install_name_tool -change "$dep" "@loader_path/$base" "$dylib"
    fi
  done
done

# Sanity check: no binary in the bundle may still reference absolute
# build-machine paths (/opt/homebrew, /usr/local, ...).
for bin in "$MACOS_DIR/$APP_NAME" "$FRAMEWORKS_DIR"/*.dylib; do
  [ -f "$bin" ] || continue
  if otool -L "$bin" | awk '{print $1}' | grep -Eq '^/(opt/homebrew|usr/local)/'; then
    echo "ERROR: $bin still references an absolute Homebrew path:" >&2
    otool -L "$bin" | grep -E '^[[:space:]]*/(opt/homebrew|usr/local)/' >&2
    exit 1
  fi
done

# 6. Ad-hoc codesign (so the bundle opens without Gatekeeper warnings) ---------
echo "==> Ad-hoc codesigning"
codesign --force --deep --sign - "$APP_BUNDLE" 2>/dev/null || echo "(codesign skipped)"

echo "==> Done: $APP_BUNDLE"
echo "    Run with: open '$APP_BUNDLE'"
