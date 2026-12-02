#!/bin/sh
# Builds the server for the image's platform (TARGETARCH) into /out, with the
# Zig version from build.zig.zon. Nightly builds of Zig only stay on
# ziglang.org until the next one, so Zig comes from the community mirrors,
# checked against Zig's signing key.
set -eu

version=$(sed -n 's/^[[:space:]]*\.minimum_zig_version = "\(.*\)",.*/\1/p' build.zig.zon)
zig=/opt/zig/$version/zig

if [ ! -x "$zig" ]; then
    file="zig-$(uname -m)-linux-$version.tar.xz"
    key=RWSGOq2NVecA2UPNdBUZykf1CCb147pkmdtYxgb3Ti+JO/wCYvhbAb/U
    mirrors="$(curl -fsS https://ziglang.org/download/community-mirrors.txt | shuf) https://ziglang.org/builds"
    for mirror in $mirrors; do
        echo "Fetching $file from $mirror"
        curl -fsSL -m 300 -o /tmp/zig.tar.xz "$mirror/$file?source=zigilant" || continue
        curl -fsSL -m 30 -o /tmp/zig.tar.xz.minisig "$mirror/$file.minisig?source=zigilant" || continue
        # The trusted comment names the file (tab-separated), so a mirror
        # can't hand out another signed build instead.
        if minisign -V -P "$key" -m /tmp/zig.tar.xz -x /tmp/zig.tar.xz.minisig |
            grep -qF "$(printf 'file:%s\t' "$file")"; then
            # Unpacked next to it and renamed, so a cancelled build never
            # leaves half a Zig behind.
            rm -rf "/opt/zig/$version.part"
            mkdir -p "/opt/zig/$version.part"
            tar -xJf /tmp/zig.tar.xz -C "/opt/zig/$version.part" --strip-components=1
            rm -rf "/opt/zig/$version"
            mv "/opt/zig/$version.part" "/opt/zig/$version"
            break
        fi
        echo "Signature check failed for $mirror"
    done
    rm -f /tmp/zig.tar.xz /tmp/zig.tar.xz.minisig
    [ -x "$zig" ] || { echo "Could not get Zig $version from any mirror" >&2; exit 1; }
fi

case "$TARGETARCH" in
    amd64) target=x86_64-linux-musl ;;
    arm64) target=aarch64-linux-musl ;;
    *) echo "Unsupported platform: $TARGETARCH" >&2; exit 1 ;;
esac
"$zig" build -Dtarget="$target" -Doptimize=ReleaseSafe -Dstrip=true -p /out
