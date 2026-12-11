#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
app="${1:-$PWD/build/Fieldnote.app}"
architecture="${FIELDNOTE_ARCH:-$(uname -m)}"
cloudURL="${FIELDNOTE_CLOUD_URL:-}"
cloudClient="${FIELDNOTE_OAUTH_CLIENT_ID:-}"
if [[ -n "$cloudURL$cloudClient" && ( "$cloudURL" != https://* || -z "$cloudClient" ) ]]; then
    printf 'Set FIELDNOTE_CLOUD_URL to an HTTPS origin and FIELDNOTE_OAUTH_CLIENT_ID to its public client ID.\n' >&2
    exit 2
fi
sdk="${FIELDNOTE_SDK:-$(xcrun --sdk macosx --show-sdk-path)}"
mkdir -p build "$app/Contents/MacOS" "$app/Contents/Resources"
configuration="$PWD/build/cmark"
mkdir -p "$configuration"

cat > "$configuration/config.h" <<'HEADER'
#pragma once
#include <stdbool.h>
#define HAVE_STDBOOL_H 1
#define HAVE___BUILTIN_EXPECT 1
#define HAVE___ATTRIBUTE__ 1
#define CMARK_ATTRIBUTE(list) __attribute__(list)
#define CMARK_INLINE inline
HEADER
printf '#pragma once\n#define CMARK_GFM_EXPORT\n#define CMARK_GFM_NO_EXPORT\n#define CMARK_GFM_DEPRECATED\n' > "$configuration/cmark-gfm_export.h"
printf '#pragma once\n#define CMARK_GFM_EXTENSIONS_EXPORT\n' > "$configuration/cmark-gfm-extensions_export.h"
printf '#pragma once\n#define CMARK_GFM_VERSION ((0 << 24) | (29 << 16) | (0 << 8) | 14)\n#define CMARK_GFM_VERSION_STRING "0.29.0.gfm.14"\n' > "$configuration/cmark-gfm_version.h"

vendor="$PWD/Vendor/cmark-gfm"
includes=(-I "$configuration" -I "$vendor/src" -I "$vendor/extensions")
architectures=("$architecture")
if [[ "$architecture" == universal ]]; then
    architectures=(arm64 x86_64)
fi

for arch in "${architectures[@]}"; do
    slice="$PWD/build/$arch"
    mkdir -p "$slice"
    nativeObjects=()
    pids=()
    for source in "$vendor"/src/*.c "$vendor"/extensions/*.c; do
        [[ "${source##*/}" == main.c ]] && continue
        object="$slice/${source##*/}.o"
        xcrun clang -O2 -isysroot "$sdk" -target "$arch-apple-macos14.0" \
            "${includes[@]}" -c "$source" -o "$object" &
        nativeObjects+=("$object")
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do
        wait "$pid"
    done
    xcrun libtool -static -o "$slice/libcmark.a" "${nativeObjects[@]}"
    xcrun swiftc -O -target "$arch-apple-macos14.0" -sdk "$sdk" \
        "${includes[@]}" -import-objc-header Resources/CMark.h \
        Sources/*.swift "$slice/libcmark.a" -o "$slice/Fieldnote"
done

if [[ "$architecture" == universal ]]; then
    xcrun lipo -create build/arm64/Fieldnote build/x86_64/Fieldnote -output "$app/Contents/MacOS/Fieldnote"
else
    cp "build/$architecture/Fieldnote" "$app/Contents/MacOS/Fieldnote"
fi
cp Resources/Info.plist "$app/Contents/"
if [[ -n "$cloudURL" ]]; then
    plutil -insert FieldnoteCloudURL -string "$cloudURL" "$app/Contents/Info.plist"
    plutil -insert FieldnoteOAuthClientID -string "$cloudClient" "$app/Contents/Info.plist"
fi
cp Resources/Fieldnote.icns Resources/UpdateSigningKey.txt "$vendor/COPYING" "$app/Contents/Resources/"
codesign --force --sign "${FIELDNOTE_CODESIGN_IDENTITY:--}" "$app"
printf '\nBuilt %s\n' "$app"
