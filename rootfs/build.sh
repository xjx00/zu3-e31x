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
HOST_APK_TAG="${HOST_APK_TAG:-}"

IMAGE="thunderzu-alpine-${ARCH}.cpio.gz"

MPM_APK_NAME=uhd-mpm-4.11.0.0-r3.apk
HOST_APK_NAME=uhd-host-4.11.0.0-r0.apk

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

# Select the newest published release containing the requested APK.
latest_release() {
    local prefix="$1" name="$2"

    gh api --paginate "repos/$GITHUB_REPOSITORY/releases" \
        --jq ".[] | select(.draft == false and .prerelease == false and (.tag_name | startswith(\"$prefix\")) and any(.assets[]; .name == \"$name\")) | .tag_name" \
        | sed -n '1p'
}

if [[ -z "$APK_TAG" ]]; then
    APK_TAG="$(latest_release build- "$MPM_APK_NAME")"
fi

: "${APK_TAG:?No matching MPM APK release; build MPM first}"

if [[ -z "$HOST_APK_TAG" ]]; then
    HOST_APK_TAG="$(latest_release host- "$HOST_APK_NAME")"
fi

: "${HOST_APK_TAG:?No matching UHD Host APK release; build UHD Host first}"

# Download MPM APK.
echo "[BUILD] MPM APK release: $APK_TAG"

gh release download "$APK_TAG" \
    --repo "$GITHUB_REPOSITORY" \
    --pattern "$MPM_APK_NAME" \
    --dir "$APK_DIR"

# Download UHD Host APK.
echo "[BUILD] UHD Host APK release: $HOST_APK_TAG"

gh release download "$HOST_APK_TAG" \
    --repo "$GITHUB_REPOSITORY" \
    --pattern "$HOST_APK_NAME" \
    --dir "$APK_DIR"

unset GH_TOKEN GITHUB_TOKEN

MPM_APK="$APK_DIR/$MPM_APK_NAME"
HOST_APK="$APK_DIR/$HOST_APK_NAME"

test -f "$MPM_APK"
test -f "$HOST_APK"

# Download compatible pyroute2.
wget -q -O "$APK_DIR/$PYROUTE2_APK" "$PYROUTE2_URL"

# Download and verify the upstream RootFS builder.
wget -q -O "$MAKE_ROOTFS" \
    "https://raw.githubusercontent.com/alpinelinux/alpine-make-rootfs/v${MAKE_ROOTFS_VERSION}/alpine-make-rootfs"

printf '%s  %s\n' \
    2b21327244d2d63082dd4780e22549221e298206 \
    "$MAKE_ROOTFS" | sha1sum -c

chmod +x "$MAKE_ROOTFS"

# Verify APK signatures using trusted keys.
install -d -m755 /etc/apk/keys

printf '%s\n' "$APK_PUBLIC_KEY" \
    > /etc/apk/keys/thunderzu.rsa.pub

chmod 644 /etc/apk/keys/thunderzu.rsa.pub

unset APK_PUBLIC_KEY

apk verify "$MPM_APK"
apk verify "$HOST_APK"
apk verify "$APK_DIR/$PYROUTE2_APK"

# Bootstrap Alpine.
"$MAKE_ROOTFS" \
    --branch "v${ALPINE_VERSION}" \
    --mirror-uri https://dl-cdn.alpinelinux.org/alpine \
    --keys-dir /etc/apk/keys \
    --packages "$PACKAGES" \
    "$ROOTFS"

# Install MPM, Host and pinned pyroute2 in one transaction.
install -D -m644 \
    /etc/apk/keys/thunderzu.rsa.pub \
    "$ROOTFS/etc/apk/keys/thunderzu.rsa.pub"

apk --root "$ROOTFS" --no-cache add \
    "$APK_DIR/$PYROUTE2_APK" \
    "$MPM_APK" \
    "$HOST_APK"

# Apply static configuration and run board-specific setup.
cp -a --no-preserve=ownership \
    "$BASE_DIR/files/." "$ROOTFS/"

bash "$BASE_DIR/configure.sh" "$ROOTFS"

# Verify UHD Host installation without accessing board hardware.
chroot "$ROOTFS" uhd_config_info --version

chroot "$ROOTFS" python3 -c \
    'import uhd; print("[BUILD] UHD Python API PASS")'

chroot "$ROOTFS" test -x /usr/bin/benchmark_rate

# Clean temporary files.
rm -rf \
    "$ROOTFS/var/cache/apk/"* \
    "$ROOTFS/tmp/"*

# Set the minimum boot time for systems without RTC.
touch "$ROOTFS/etc/build-time"

latest_mtime="$(
    find "$ROOTFS/etc" -printf '%T@\n' |
    sort -nr |
    sed -n '1p'
)"

latest_mtime="${latest_mtime%%.*}"
build_time="$(date +%s)"

if (( latest_mtime > build_time )); then
    build_time="$latest_mtime"
fi

printf '%s\n' "$((build_time + 1))" \
    > "$ROOTFS/etc/build-time"

# Generate Linux initramfs.
(
    cd "$ROOTFS"

    find . -xdev -print0 |
        sort -z |
        cpio --null --create --format=newc |
        gzip -n -9
) > "$OUTPUT/$IMAGE"

# Generate and verify checksum.
(
    cd "$OUTPUT"

    gzip -t "$IMAGE"
    sha256sum "$IMAGE" > SHA256SUMS
    sha256sum -c SHA256SUMS
)

echo '[BUILD] Complete'
ls -lh "$OUTPUT/"