#!/bin/zsh
# Build tools/smolv_decode (SMOL-V -> SPIR-V; Unity stores Vulkan shader stages as SMOL-V) from SMOL-V
# pinned to the commit the shader tools were written against (MIT / public domain, by Aras Pranckevicius).
set -euo pipefail
T="${0:A:h}"; P="${T:h}"; S="$P/build/src/smolv"
COMMIT=6303e979b59153ee7007fd14e06d3fed8687b64c
[[ -x "$T/smolv_decode" ]] && exit 0
mkdir -p "$S"
fetch() {  # file sha256
  [[ -f "$S/$1" ]] || curl -sSfL -o "$S/$1" "https://raw.githubusercontent.com/aras-p/smol-v/$COMMIT/source/$1"
  echo "$2  $S/$1" | shasum -a 256 -c - >/dev/null || { echo "CHECKSUM MISMATCH: $S/$1"; exit 1; }
}
fetch smolv.h   a4ef18392b5fed85844dec70c8fffe23b69ade92c8bea13e2986c97ad8872ca1
fetch smolv.cpp 9943033373b9d0f8d411477010f874c1f39efc73067aa2beacc78ed186e017e2
xcrun clang++ -std=c++17 -O2 -I"$S" "$T/smolv_decode.cpp" "$S/smolv.cpp" -o "$T/smolv_decode"
echo "built $T/smolv_decode"
