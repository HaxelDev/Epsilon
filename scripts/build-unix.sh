#!/usr/bin/env bash
# Build the native Epsilon compiler/VM on the current Unix host.
set -euo pipefail
stage=false
if [[ "${1:-}" == "--stage" ]]; then stage=true; shift; fi
if [[ $# != 0 ]]; then echo "Usage: $0 [--stage]" >&2; exit 1; fi
cd "$(dirname "$0")/.."
case "$(uname -s)" in
  Linux) platform=linux; os_define=linux ;;
  Darwin) platform=macos; os_define=mac ;;
  *) echo "Use your existing build-cpp.hxml on Windows." >&2; exit 1 ;;
esac
case "$(uname -m)" in
  x86_64|amd64) arch=x64; arch_define=HXCPP_M64 ;;
  arm64|aarch64) arch=arm64; arch_define=HXCPP_ARM64 ;;
  *) echo "Unsupported CPU: $(uname -m)" >&2; exit 1 ;;
esac
for cmd in haxe haxelib; do
  command -v "$cmd" >/dev/null || { echo "Install Haxe and hxcpp first." >&2; exit 1; }
done
haxelib path hxcpp >/dev/null || { echo "Run haxelib install hxcpp first." >&2; exit 1; }
if [[ ! -d std ]]; then
  echo "Run this script from the full Epsilon source repository (std/ is missing)." >&2; exit 1
fi
# Prefer libffi discovered via pkg-config when provided. macOS SDKs may
# expose libffi directly (ffi/ffi.h) without pkg-config.
if command -v pkg-config >/dev/null && pkg-config --exists libffi; then
  include_dir="$(pkg-config --variable=includedir libffi)"
  lib_dir="$(pkg-config --variable=libdir libffi)"
  # Some distributions put the headers in an architecture-specific directory.
  for flag in $(pkg-config --cflags-only-I libffi); do
    include_dir="${flag#-I}:${include_dir}"
  done
  export CPATH="${include_dir}${CPATH:+:$CPATH}"
  export LIBRARY_PATH="${lib_dir}${LIBRARY_PATH:+:$LIBRARY_PATH}"
elif [[ "$platform" == linux ]]; then
  echo "Install pkg-config and libffi-dev (or libffi-devel) first." >&2; exit 1
fi
out="bin/$platform-$arch"
haxe -cp src -main Epsilon -cpp "$out" -D "$os_define" -D "$arch_define"
test -f "$out/Epsilon"
chmod 755 "$out/Epsilon"
if [[ "$platform" == macos ]]; then
  # Ad-hoc signing for local development; release distribution requires
  # the appropriate Developer ID/notarization process.
  codesign --force --sign - "$out/Epsilon"
fi
mkdir -p "$out/std"
cp -R std/. "$out/std/"
info="$("$out/Epsilon" platform)"
printf '%s\n' "$info"
if ! grep -Fxq "Target: $platform-$arch" <<<"$info"; then
  echo "The toolchain produced an unexpected CPU target." >&2; exit 1
fi
if $stage; then
  mkdir -p "runtimes/$platform-$arch"
  install -m 755 "$out/Epsilon" "runtimes/$platform-$arch/Epsilon"
  printf 'Template: runtimes/%s-%s/Epsilon\n' "$platform" "$arch"
fi
printf 'Compiler: %s/%s/Epsilon\n' "$(pwd)" "$out"
