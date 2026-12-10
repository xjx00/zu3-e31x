#!/usr/bin/env bash
set -euo pipefail

BASE_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK_DIR="$(dirname "$BASE_DIR")"
BUILD="$WORK_DIR/build"
ROOTFS="$BUILD/rootfs"
APK_DIR="$BUILD/packages"
OUTPUT="$WORK_DIR/output"
MAKE_ROOTFS="$BUILD/alpine-make-rootfs"

ALPINE_VERSION=3.23
MAKE_ROOTFS_VERSION=0.8.1
ARCH=aarch64
GITHUB_REPOSITORY="${GITHUB_REPOSITORY:-xjx00/zu3-e31x}"
APK_TAG="${APK_TAG:-}"
IMAGE="thunderzu-alpine-${ARCH}.cpio.gz"
PYROUTE2_APK=py3-pyroute2-0.7.12-r1.apk
PYROUTE2_URL="https://dl-cdn.alpinelinux.org/alpine/v3.21/community/$ARCH/$PYROUTE2_APK"

PACKAGES="
    alpine-base
    alpine-keys
    ca-certificates
    eudev
    eudev-openrc
    udev-init-scripts
    udev-init-scripts-openrc
    iproute2
    ethtool
    iptables
    iptables-legacy
    bash
"

[[ $(id -u) == 0 && $(uname -m) == "$ARCH" ]]
: "${APK_PUBLIC_KEY:?APK_PUBLIC_KEY is required}"
mkdir -p "$BUILD" "$OUTPUT"
rm -rf "$ROOTFS" "$APK_DIR"
mkdir -p "$APK_DIR"

# Select a release with the new, pinned-dependency MPM APK.
if [[ -z "$APK_TAG" ]]; then
    APK_TAG="$(gh api --paginate "repos/$GITHUB_REPOSITORY/releases" \
        --jq '.[] | select(.draft == false and .prerelease == false and (.tag_name | startswith("build-")) and any(.assets[]; .name == "uhd-mpm-4.11.0.0-r3.apk")) | .tag_name' \
        | sed -n '1p')"
fi
: "${APK_TAG:?No release with uhd-mpm-4.11.0.0-r3.apk; build APK first}"
echo "[BUILD] MPM APK release: $APK_TAG"
gh release download "$APK_TAG" --repo "$GITHUB_REPOSITORY" \
    --pattern 'uhd-mpm-4.11.0.0-r3.apk' --dir "$APK_DIR"
unset GH_TOKEN GITHUB_TOKEN
MPM_APK="$APK_DIR/uhd-mpm-4.11.0.0-r3.apk"
test -f "$MPM_APK"
wget -q -O "$APK_DIR/$PYROUTE2_APK" "$PYROUTE2_URL"

# Download and check the upstream rootfs builder.
wget -q -O "$MAKE_ROOTFS" \
    "https://raw.githubusercontent.com/alpinelinux/alpine-make-rootfs/v${MAKE_ROOTFS_VERSION}/alpine-make-rootfs"
printf '%s  %s\n' 2b21327244d2d63082dd4780e22549221e298206 "$MAKE_ROOTFS" | sha1sum -c
chmod +x "$MAKE_ROOTFS"

# Verify both APKs using trusted keys; never allow untrusted packages.
install -d -m755 /etc/apk/keys
printf '%s\n' "$APK_PUBLIC_KEY" > /etc/apk/keys/thunderzu.rsa.pub
chmod 644 /etc/apk/keys/thunderzu.rsa.pub
unset APK_PUBLIC_KEY
apk verify "$MPM_APK"
apk verify "$APK_DIR/$PYROUTE2_APK"

"$MAKE_ROOTFS" \
    --branch "v${ALPINE_VERSION}" \
    --mirror-uri https://dl-cdn.alpinelinux.org/alpine \
    --keys-dir /etc/apk/keys \
    --packages "$PACKAGES" \
    "$ROOTFS"

install -D -m644 /etc/apk/keys/thunderzu.rsa.pub "$ROOTFS/etc/apk/keys/thunderzu.rsa.pub"
# Install both local APKs in the same transaction; other dependencies remain v3.23.
apk --root "$ROOTFS" --no-cache add "$APK_DIR/$PYROUTE2_APK" "$MPM_APK"

# OpenWrt-style static file overlay; runtime operations are isolated in configure.sh.
cp -a --no-preserve=ownership "$BASE_DIR/files/." "$ROOTFS/"
bash "$BASE_DIR/configure.sh" "$ROOTFS"
rm -rf "$ROOTFS/var/cache/apk/"* "$ROOTFS/tmp/"*

# Set the minimum boot time after writing the configuration.
touch "$ROOTFS/etc/build-time"
latest_mtime="$(find "$ROOTFS/etc" -printf '%T@\n' | sort -nr | sed -n '1p')"
latest_mtime="${latest_mtime%%.*}"
build_time="$(date +%s)"
if (( latest_mtime > build_time )); then
    build_time="$latest_mtime"
fi
printf '%s\n' "$((build_time + 1))" > "$ROOTFS/etc/build-time"

# Generate Linux initramfs and checksum.
(
    cd "$ROOTFS"
    find . -xdev -print0 | sort -z | cpio --null --create --format=newc | gzip -n -9
) > "$OUTPUT/$IMAGE"
(
    cd "$OUTPUT"
    gzip -t "$IMAGE"
    sha256sum "$IMAGE" > SHA256SUMS
    sha256sum -c SHA256SUMS
)
echo '[BUILD] Complete'
ls -lh "$OUTPUT/"
