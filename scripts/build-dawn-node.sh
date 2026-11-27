#!/usr/bin/env bash
# Builds the patched dawn.node that renders WebGPU straight into OpenXR
# swapchain images (third_party/dawn/patches).
#
# Everything lands in the gitignored out/: out/toolchain (CMake, Go; nothing
# is installed system-wide), out/dawn-src (Dawn at third_party/dawn/COMMIT plus
# its dependencies), out/dawn-build. The result is this package's dawn.node
# (@kirknock/node-openxr-dawn) next to package.json, with Dawn's license as
# LICENSE.dawn.
#
# Usage: scripts/build-dawn-node.sh   (or npm run build) [--fetch-only] [--no-patch-reset]
# DAWN_JOBS sets the compile parallelism (default 4: a Dawn translation unit
# can take over 1 GB under gcc). CMAKE_C_COMPILER_LAUNCHER and
# CMAKE_CXX_COMPILER_LAUNCHER (e.g. ccache) are honoured by CMake itself.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/out"
PACKAGE="$ROOT"
TOOLCHAIN="$OUT/toolchain"
SRC="$OUT/dawn-src"
BUILD="$OUT/dawn-build"
COMMIT="$(cat "$ROOT/third_party/dawn/COMMIT")"
JOBS="${DAWN_JOBS:-4}"

CMAKE_VERSION=4.4.5
CMAKE_SHA256=ed85135c5a5135b45e50423cb406dea04ca3338da0b8ef3c9ede963559680be0
GO_VERSION=1.27.3
GO_SHA256=65efbc80fdc1fa2cd2631cad5b481777a68e8725f34e89f50fc6ac714e379b40

FETCH_ONLY=0
RESET_PATCH=1
for arg in "$@"; do
  case "$arg" in
    --fetch-only) FETCH_ONLY=1 ;;
    --no-patch-reset) RESET_PATCH=0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

mkdir -p "$TOOLCHAIN"

download() {
  curl -fsSL --retry 8 --retry-all-errors --retry-delay 3 -C - -o "$1" "$2"
}

fetch_cmake() {
  local dir="$TOOLCHAIN/cmake-$CMAKE_VERSION-linux-x86_64"
  [ -x "$dir/bin/cmake" ] && return
  local archive="cmake-$CMAKE_VERSION-linux-x86_64.tar.gz"
  download "$TOOLCHAIN/$archive" "https://cmake.org/files/v${CMAKE_VERSION%.*}/$archive"
  echo "$CMAKE_SHA256  $TOOLCHAIN/$archive" | sha256sum -c -
  tar -xzf "$TOOLCHAIN/$archive" -C "$TOOLCHAIN"
  rm "$TOOLCHAIN/$archive"
}

fetch_go() {
  [ -x "$TOOLCHAIN/go/bin/go" ] && return
  local archive="go$GO_VERSION.linux-amd64.tar.gz"
  download "$TOOLCHAIN/$archive" "https://go.dev/dl/$archive"
  echo "$GO_SHA256  $TOOLCHAIN/$archive" | sha256sum -c -
  tar -xzf "$TOOLCHAIN/$archive" -C "$TOOLCHAIN"
  rm "$TOOLCHAIN/$archive"
}

fetch_dawn() {
  if [ ! -d "$SRC/.git" ]; then
    mkdir -p "$SRC"
    git -C "$SRC" init -q
    git -C "$SRC" remote add origin https://dawn.googlesource.com/dawn
  fi
  if [ "$(git -C "$SRC" rev-parse -q --verify HEAD || true)" != "$COMMIT" ]; then
    git -C "$SRC" fetch -q --depth 1 origin "$COMMIT"
    git -C "$SRC" checkout -q FETCH_HEAD
  fi
  python3 "$SRC/tools/fetch_dawn_dependencies.py" --directory "$SRC"
  # dawn.node's own dependencies: gated on gclient's dawn_node condition in
  # DEPS, which fetch_dawn_dependencies.py does not cover. Revisions come from DEPS.
  local dep url rev target
  for dep in node-api-headers node-addon-api gpuweb; do
    url="$(python3 - "$SRC/DEPS" "$dep" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
match = re.search(r"'third_party/%s': \{\s*'url': '\{chromium_git\}([^']+)'" % re.escape(sys.argv[2]), text)
print(match.group(1))
PY
)"
    rev="${url##*@}"
    url="https://chromium.googlesource.com${url%@*}"
    target="$SRC/third_party/$dep"
    if [ "$(git -C "$target" rev-parse -q --verify HEAD 2>/dev/null || true)" != "$rev" ] || [ ! -e "$target/.git" ]; then
      rm -rf "$target"
      git init -q "$target"
      git -C "$target" fetch -q --depth 1 "$url" "$rev"
      git -C "$target" checkout -q FETCH_HEAD
    fi
  done
}

apply_patches() {
  [ "$RESET_PATCH" = 1 ] || return 0
  git -C "$SRC" reset -q --hard HEAD
  git -C "$SRC" clean -fdq -- src include
  local patch
  for patch in "$ROOT"/third_party/dawn/patches/*.patch; do
    git -C "$SRC" apply --whitespace=nowarn "$patch"
  done
}

fetch_cmake
fetch_go
fetch_dawn
[ "$FETCH_ONLY" = 1 ] && { echo "fetched: $SRC"; exit 0; }
apply_patches

export PATH="$TOOLCHAIN/cmake-$CMAKE_VERSION-linux-x86_64/bin:$TOOLCHAIN/go/bin:$PATH"
export GOPATH="$TOOLCHAIN/gopath" GOCACHE="$TOOLCHAIN/gocache" GOFLAGS=-mod=mod GOTOOLCHAIN=local

# A build tree configured under another path (a moved or renamed checkout)
# keeps that path in its cache, which CMake refuses: configure afresh.
if [[ -f "$BUILD/CMakeCache.txt" ]] && ! grep -q "^CMAKE_CACHEFILE_DIR:INTERNAL=$BUILD$" "$BUILD/CMakeCache.txt"; then
  rm -rf "$BUILD/CMakeCache.txt" "$BUILD/CMakeFiles"
fi
cmake -S "$SRC" -B "$BUILD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  "-DCMAKE_SHARED_LINKER_FLAGS=-Wl,--version-script=$ROOT/third_party/dawn/dawn-node.map" \
  -DDAWN_BUILD_NODE_BINDINGS=ON \
  -DDAWN_ENABLE_PIC=ON \
  -DDAWN_ENABLE_VULKAN=ON \
  -DDAWN_ENABLE_DESKTOP_GL=OFF \
  -DDAWN_ENABLE_OPENGLES=OFF \
  -DDAWN_ENABLE_NULL=OFF \
  -DDAWN_USE_X11=OFF \
  -DDAWN_USE_WAYLAND=OFF \
  -DDAWN_BUILD_SAMPLES=OFF \
  -DDAWN_BUILD_TESTS=OFF \
  -DDAWN_BUILD_PROTOBUF=OFF \
  -DDAWN_SUPPORTS_CXX_MODULES=OFF \
  -DTINT_BUILD_TESTS=OFF \
  -DTINT_BUILD_CMD_TOOLS=OFF \
  -DTINT_BUILD_SPV_READER=ON \
  -DTINT_BUILD_WGSL_READER=ON \
  -DTINT_BUILD_WGSL_WRITER=ON
ninja -C "$BUILD" -j "$JOBS" dawn.node
cp "$BUILD/dawn.node" "$PACKAGE/dawn.node"
cp "$SRC/LICENSE" "$PACKAGE/LICENSE.dawn"
echo "built: $PACKAGE/dawn.node (Dawn $COMMIT + $(ls "$ROOT"/third_party/dawn/patches/*.patch | wc -l) patch(es))"
