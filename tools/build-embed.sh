#!/usr/bin/env bash
# Builds dist/tailscale-nx-embed-<version>.tar.gz: the engine for a homebrew
# app to link (Equinox), so the app's build needs no Rust. It holds
# lib/libtsnx_embed.a (the Rust core, native/driver, native/runtime and
# native/vsock for the Switch), their headers and the licences.
# Runs in the tsnx-build image after `make rust-switch` (see `make embed-lib`).
# The same commit gives the same package: the clock floor and the file times
# are the commit's time, so the app can pin its SHA-256.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${DEVKITPRO:=/opt/devkitpro}"
git() { command git -c safe.directory="$PWD" "$@"; }
TSNX_BUILD_UNIX=$(git log -1 --format=%ct)
version=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
name=tailscale-nx-embed-$version
out=target/embed
# Staged off the source mount, which can give every file an exec bit.
pkg=$(mktemp -d)/$name
rust_lib=target/switch/aarch64-nintendo-switch-freestanding/release/libtsnx_ffi.a
bin=$DEVKITPRO/devkitA64/bin

rm -rf "$out"
mkdir -p "$out/obj" "$pkg/lib" "$pkg/include" dist

flags=(-march=armv8-a+crc+crypto -mtune=cortex-a57 -mtp=soft -fPIE -O2 -g -Wall -ffunction-sections -fdata-sections
       -D__SWITCH__ -DTSNX_BUILD_UNIX="$TSNX_BUILD_UNIX"
       -I"$DEVKITPRO/libnx/include" -I"$DEVKITPRO/portlibs/switch/include"
       -Icrates/tsnx-ffi/include -Inative/driver -Inative/runtime -Inative/vsock)
for src in native/driver/*.c; do
    "$bin/aarch64-none-elf-gcc" "${flags[@]}" -c "$src" -o "$out/obj/$(basename "$src" .c).o"
done
# Without Runtime::Start (POSIX files): the app sets up the engine and driver
# and hands them to Runtime::Adopt, as the sysmodule does.
for src in native/runtime/runtime.cpp native/vsock/vsock.cpp; do
    "$bin/aarch64-none-elf-g++" "${flags[@]}" -DTSNX_NO_STDIO -std=gnu++17 -fno-rtti -c "$src" -o "$out/obj/$(basename "$src" .cpp).o"
done

{
    echo "create $pkg/lib/libtsnx_embed.a"
    echo "addlib $rust_lib"
    for o in "$out"/obj/*.o; do echo "addmod $o"; done
    echo save
    echo end
} | "$bin/aarch64-none-elf-ar" -M
# ar -M stamps the members with the time; -D rewrites them as zero.
"$bin/aarch64-none-elf-objcopy" -D "$pkg/lib/libtsnx_embed.a"

cp crates/tsnx-ffi/include/tsnx.h native/driver/*.h native/runtime/runtime.hpp native/vsock/vsock.hpp "$pkg/include/"
cp LICENSE "$pkg/LICENSE-GPL-2.0"
cp crates/LICENSE "$pkg/LICENSE-BSD-3-Clause"
cp THIRD_PARTY_NOTICES.md "$pkg/"
cat > "$pkg/README.md" <<EOF
# tailscale-nx embed $version

The tailscale-nx engine as one static library for a Switch homebrew app.

- \`lib/libtsnx_embed.a\`: the Rust core (crates/, BSD-3-Clause) and the C/C++
  driver, runtime and socket layer (native/, GPL-2.0-or-later).
- \`include/\`: their headers.

The app provides \`tsnx_platform_random\` and \`tsnx_platform_panic\`, links
with libnx, and starts the engine with \`tsnx::Runtime::Adopt\` (compile with
\`TSNX_NO_STDIO\` defined: \`Runtime::Start\` is not in the library). Built from $(git rev-parse --short HEAD) of
https://github.com/eqnx-emu/tailscale-nx, a fork of
https://github.com/UnderwaterOverground/tailscale-nx. See THIRD_PARTY_NOTICES.md.
EOF

find "$pkg" -type f -exec chmod 644 {} +
tar -C "$(dirname "$pkg")" --sort=name --owner=0 --group=0 --numeric-owner --mtime="@$TSNX_BUILD_UNIX" -cf - "$name" | gzip -n > "dist/$name.tar.gz"
(cd dist && sha256sum "$name.tar.gz" > "$name.tar.gz.sha256")
echo "built dist/$name.tar.gz"
cat "dist/$name.tar.gz.sha256"
