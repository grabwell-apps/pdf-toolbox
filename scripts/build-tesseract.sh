#!/bin/bash
# Builds the OCR engine for languages Vision can't read: Tesseract (Apache-2.0) on Leptonica (BSD-2-Clause), and the
# JBIG2 encoder for scanned pages, jbig2enc (Apache-2.0) with our own C glue in scripts/ctesseract, as
# static libraries with nothing else linked in (no image libraries, no curl, no libarchive, no OpenMP). The result
# is Vendor/CTesseract.xcframework (not in git); the app finds it at build time and shows Tesseract languages only
# when it is there. Pictures go to Tesseract as raw pixels, so Leptonica needs none of its image formats.
#
# Heavy: about 10–20 minutes at -j 2. Run it through scripts/gated.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

LEPT_VERSION=1.87.0
TESS_VERSION=5.5.3
LEPT_URL="https://github.com/DanBloomberg/leptonica/releases/download/$LEPT_VERSION/leptonica-$LEPT_VERSION.tar.gz"
TESS_URL="https://github.com/tesseract-ocr/tesseract/archive/refs/tags/$TESS_VERSION.tar.gz"
JBIG2_VERSION=0.32
JBIG2_URL="https://github.com/agl/jbig2enc/archive/refs/tags/$JBIG2_VERSION.tar.gz"
# Checksums of the source archives (pinned from the first download on 31 Dec 2026).
LEPT_SHA256="${LEPT_SHA256:-c73363397f96eb1295602bf44d708a994ad42046c791bf03ea0505d829bdb6a7}"
TESS_SHA256="${TESS_SHA256:-9218e62793116d42a9f6d14cd9348518b27f382096eea3d0f2d1a24616bb5884}"
JBIG2_SHA256="${JBIG2_SHA256:-5b3b1c48617e5b1608f916a78038ea867a2c9eb20c2ff34a78a48a243f655c2a}"

WORK=/tmp/gpdf-tesseract
SRC="$WORK/src"; BUILD="$WORK/build"; PREFIX="$WORK/prefix"
JOBS="${JOBS:-2}"
rm -rf "$WORK"; mkdir -p "$SRC" "$BUILD" "$PREFIX"

fetch() {   # url, file, expected sha (may be empty)
  curl -fsSL --retry 3 -o "$SRC/$2" "$1"
  local got; got=$(shasum -a 256 "$SRC/$2" | cut -d' ' -f1)
  if [ -n "$3" ] && [ "$got" != "$3" ]; then echo "Checksum mismatch for $2: $got" >&2; exit 1; fi
  echo "$2 sha256 $got"
}
fetch "$LEPT_URL" lept.tar.gz "$LEPT_SHA256"
fetch "$TESS_URL" tess.tar.gz "$TESS_SHA256"
fetch "$JBIG2_URL" jbig2.tar.gz "$JBIG2_SHA256"
tar -xzf "$SRC/lept.tar.gz" -C "$SRC"
tar -xzf "$SRC/tess.tar.gz" -C "$SRC"
tar -xzf "$SRC/jbig2.tar.gz" -C "$SRC"

COMMON=(-DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
        -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_PREFIX_PATH="$PREFIX"
        -DCMAKE_FIND_FRAMEWORK=NEVER "-DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew;/usr/local")

cmake -S "$SRC/leptonica-$LEPT_VERSION" -B "$BUILD/lept" "${COMMON[@]}" \
  -DENABLE_ZLIB=OFF -DENABLE_PNG=OFF -DENABLE_GIF=OFF -DENABLE_JPEG=OFF -DENABLE_TIFF=OFF -DENABLE_WEBP=OFF \
  -DENABLE_OPENJPEG=OFF -DBUILD_PROG=OFF -DSW_BUILD=OFF >/dev/null
nice -n 10 cmake --build "$BUILD/lept" -j "$JOBS" >/dev/null
cmake --install "$BUILD/lept" >/dev/null

cmake -S "$SRC/tesseract-$TESS_VERSION" -B "$BUILD/tess" "${COMMON[@]}" \
  -DBUILD_TRAINING_TOOLS=OFF -DBUILD_TESTS=OFF -DDISABLE_ARCHIVE=ON -DDISABLE_CURL=ON -DDISABLE_TIFF=ON \
  -DOPENMP_BUILD=OFF -DGRAPHICS_DISABLED=ON -DENABLE_LTO=OFF -DINSTALL_CONFIGS=OFF \
  -DLeptonica_DIR="$PREFIX/lib/cmake/leptonica" >/dev/null
nice -n 10 cmake --build "$BUILD/tess" -j "$JOBS" >/dev/null
cmake --install "$BUILD/tess" >/dev/null

# jbig2enc has no install step we need: compile its encoder files and our glue straight into objects.
JB="$SRC/jbig2enc-$JBIG2_VERSION/src"; JBO="$BUILD/jbig2"; mkdir -p "$JBO"
for f in "$JB"/jbig2enc.cc "$JB"/jbig2arith.cc "$JB"/jbig2sym.cc "$JB"/jbig2comparator.cc "$ROOT/scripts/ctesseract/gpdf_jbig2.cc"; do
  nice -n 10 clang++ -c -O2 -std=c++17 -arch arm64 -mmacosx-version-min=14.0 -DVERSION="\"$JBIG2_VERSION\"" \
    -I"$PREFIX/include" -I"$PREFIX/include/leptonica" -I"$JB" -o "$JBO/$(basename "$f" .cc).o" "$f"
done
libtool -static -o "$BUILD/libjbig2.a" "$JBO"/*.o

# One static library and a module for Swift.
STAGE="$WORK/stage"; mkdir -p "$STAGE/include/tesseract"
libtool -static -o "$STAGE/libCTesseract.a" "$PREFIX"/lib/libtesseract*.a "$PREFIX"/lib/libleptonica*.a "$BUILD/libjbig2.a" 2>/dev/null
cp "$PREFIX/include/tesseract/capi.h" "$PREFIX/include/tesseract/export.h" "$STAGE/include/tesseract/"
cp "$ROOT/scripts/ctesseract/gpdf_jbig2.h" "$STAGE/include/"
cat > "$STAGE/include/CTesseract.h" <<'EOF'
#include "tesseract/capi.h"
#include "gpdf_jbig2.h"
EOF
cat > "$STAGE/include/module.modulemap" <<'EOF'
module CTesseract {
    header "CTesseract.h"
    link "c++"
    export *
}
EOF
mkdir -p "$ROOT/Vendor"
rm -rf "$ROOT/Vendor/CTesseract.xcframework"
xcodebuild -create-xcframework -library "$STAGE/libCTesseract.a" -headers "$STAGE/include" \
  -output "$ROOT/Vendor/CTesseract.xcframework" >/dev/null
{
  echo "Tesseract $TESS_VERSION (Apache-2.0) — https://github.com/tesseract-ocr/tesseract"
  echo "Leptonica $LEPT_VERSION (BSD-2-Clause) — http://www.leptonica.org"
  echo "jbig2enc $JBIG2_VERSION (Apache-2.0) — https://github.com/agl/jbig2enc"
} > "$ROOT/Vendor/CTesseract.versions.txt"
cp "$SRC/tesseract-$TESS_VERSION/LICENSE" "$ROOT/Vendor/LICENSE-tesseract.txt"
cp "$SRC/jbig2enc-$JBIG2_VERSION/COPYING" "$ROOT/Vendor/LICENSE-jbig2enc.txt"
cp "$SRC/leptonica-$LEPT_VERSION/leptonica-license.txt" "$ROOT/Vendor/LICENSE-leptonica.txt" 2>/dev/null \
  || cp "$SRC/leptonica-$LEPT_VERSION/LICENSE" "$ROOT/Vendor/LICENSE-leptonica.txt" 2>/dev/null || true
ls -l "$STAGE/libCTesseract.a"
rm -rf "$WORK"
touch "$ROOT/Package.swift"   # SwiftPM re-reads the manifest and picks the engine up
echo "Built Vendor/CTesseract.xcframework"
