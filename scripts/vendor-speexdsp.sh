#!/bin/zsh
# SpeexDSP's echo canceller into app/Sources/CSpeex: the tag and commit from ears.lock.json → speexdsp, only the files the
# ears use (MDF, the preprocessor, KISS FFT), compiled as part of the app — nothing loaded at run time.
#   scripts/vendor-speexdsp.sh
set -euo pipefail
REPO="${0:A:h:h}"
TAG=$(/usr/bin/python3 -c "import json; print(json.load(open('$REPO/ears.lock.json'))['speexdsp']['version'])")
COMMIT=$(/usr/bin/python3 -c "import json; print(json.load(open('$REPO/ears.lock.json'))['speexdsp']['commit'])")
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
git clone -q --depth 1 --branch "$TAG" https://github.com/xiph/speexdsp.git "$TMP/speexdsp"
[[ $(git -C "$TMP/speexdsp" rev-parse HEAD) == "$COMMIT" ]] || { print "не тот коммит у $TAG"; exit 1; }
T="$REPO/app/Sources/CSpeex"
mkdir -p "$T/src" "$T/include/speex"
L="$TMP/speexdsp/libspeexdsp"
cp "$L"/{mdf.c,preprocess.c,filterbank.c,fftwrap.c,kiss_fft.c,kiss_fftr.c,arch.h,fftwrap.h,filterbank.h,pseudofloat.h,math_approx.h,os_support.h,_kiss_fft_guts.h,kiss_fft.h,kiss_fftr.h,fixed_generic.h} "$T/src/"
cp "$TMP/speexdsp/include/speex"/{speex_echo.h,speex_preprocess.h,speexdsp_types.h} "$T/include/speex/"
cp "$TMP/speexdsp/COPYING" "$T/COPYING"
# The configure-generated types header, for this platform.
cat > "$T/include/speex/speexdsp_config_types.h" <<'H'
#ifndef __SPEEX_TYPES_H__
#define __SPEEX_TYPES_H__

#include <stdint.h>

typedef int16_t spx_int16_t;
typedef uint16_t spx_uint16_t;
typedef int32_t spx_int32_t;
typedef uint32_t spx_uint32_t;

#endif
H
print "SpeexDSP $TAG → $T"
