#!/usr/bin/env bash
set -euo pipefail

FLUTTER_VERSION="3.22.3"
BUILD_TMP="${TMPDIR:-/tmp}"
FLUTTER_ROOT="$BUILD_TMP/flutter-$FLUTTER_VERSION"
FLUTTER_ARCHIVE="$BUILD_TMP/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz"

if [[ ! -x "$FLUTTER_ROOT/bin/flutter" ]]; then
  curl --fail --location --retry 3 --silent --show-error \
    "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" \
    --output "$FLUTTER_ARCHIVE"
  mkdir -p "$FLUTTER_ROOT"
  tar -xf "$FLUTTER_ARCHIVE" --strip-components=1 -C "$FLUTTER_ROOT"
  rm -f "$FLUTTER_ARCHIVE"
fi

export PATH="$FLUTTER_ROOT/bin:$PATH"
export CI=true

# Vercel extracts the SDK under /tmp with ownership that differs from the build
# user. Mark this SDK checkout safe so Flutter's Git version checks can run.
git config --global --add safe.directory "$FLUTTER_ROOT"

flutter config --no-analytics --enable-web
flutter precache --web

cd budget
flutter pub get
flutter build web --release --web-renderer canvaskit --no-tree-shake-icons
