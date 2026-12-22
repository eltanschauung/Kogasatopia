#!/bin/bash
set -eu
base=$(cd "$(dirname "$0")" && pwd)
sdk=${SDK_ROOT:-$HOME/sourcemod_extensions}
mkdir -p "$base/build"
cd "$base/build"
CC=clang CXX=clang++ python3 ../src/configure.py --targets=x86 --sdks=tf2 --enable-optimize --hl2sdk-root "$sdk/hl2sdk-root" --hl2sdk-manifest-path "$sdk/sourcemod/hl2sdk-manifests" --sm-path "$sdk/sourcemod" --mms-path "$HOME/metamod-source"
~/.local/bin/ambuild -j 2
