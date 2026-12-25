#!/bin/bash
# Reuse the SDK and linker flags from an isolated copy of the real x86 build.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -R src build.sh "$work/"
mkdir "$work/tests"
cp tests/voice.cpp "$work/tests/"
cd "$work"
bash build.sh >build.log 2>&1 || { tail -40 build.log >&2; exit 1; }
cd build/source_micspam.ext.2.tf2/linux-x86
read -ra compile <<<"$(grep -m1 'clang++ -m32.*-c .*src/extension.cpp' ../../../build.log | cut -d' ' -f2- | sed 's/ -MD .*//')"
read -ra link <<<"$(grep -m1 'clang++ -m32 extension.o' ../../../build.log | cut -d' ' -f2- | sed 's/extension.o/test.o/;s/-shared -o .*/-o check/')"
"${compile[@]}" -w -c ../../../tests/voice.cpp -o test.o
"${link[@]}"
export LD_LIBRARY_PATH="${TF2_BIN:-$HOME/Steam/steamapps/common/Team Fortress 2 Dedicated Server/bin}"
./check
