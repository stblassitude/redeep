#!/bin/bash
# Compile the String Catalog next to the `swift build` executable, so that
# `swift run` shows the translations. Run it again after changing
# Resources/Localization/Localizable.xcstrings, and after cleaning .build.
#
# Arguments are passed to `swift build`, e.g. `-c release`.
#
# Then run in a language of your choice:
#   swift run Redeep -AppleLanguages '(de)'
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

BIN_PATH="$(swift build "$@" --show-bin-path)"
mkdir -p "$BIN_PATH"

echo "==> Compiling translations into $BIN_PATH"
xcrun xcstringstool compile "$REPO_ROOT/Resources/Localization/Localizable.xcstrings" \
  --output-directory "$BIN_PATH"
# As in the packaged app: English is the source language and gets no file of
# its own, but an en.lproj folder marks it as a localization, so English
# users are not served the first translation macOS happens to find.
mkdir -p "$BIN_PATH/en.lproj"
