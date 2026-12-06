#!/usr/bin/env bash
set -euo pipefail

BASE_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK_DIR="$(dirname "$BASE_DIR")"
ROOTFS="$WORK_DIR/build/rootfs"
PACKAGES="$WORK_DIR/packages"
OUTPUT="$WORK_DIR/output"
ALPINE_VERSION="3.23"
ARCH="aarch64"
MIRROR="https://dl-cdn.alpinelinux.org/alpine"
HOSTNAME="${ROOTFS_HOSTNAME:-ThunderZU}"
IP_ADDRESS="${ROOTFS_IP:-192.168.10.2/24}"
NETWORK_IF="${ROOTFS_INTERFACE:-eth0}"
CONSOLE="ttyPS0"
BAUDRATE="115200"
IMAGE="thunderzu-alpine-${ARCH}.cpio.gz"

log() { printf '\n[ROOTFS] %s\n' "$*"; }
die() { echo "[ERROR] $*" >&2; exit 1; }
rc_add() {
    local service="$1" runlevel="$2"
    [[ -f "$ROOTFS/etc/init.d/$service" ]] ||
        die "OpenRC service not found: $service"
    chroot "$ROOTFS" /sbin/rc-update add "$service" "$runlevel"
}

log "Checking build environment"
[[ "$(id -u)" == 0 ]] || die "This script must run as root"
[[ "$(uname -m)" == "$ARCH" ]] || die "Expected aarch64 build environment"
[[ -n "${APK_PUBLIC_KEY:-}" ]] || die "APK_PUBLIC_KEY is not configured"
[[ -f "$BASE_DIR/packages.txt" ]] || die "packages.txt not found"
shopt -s nullglob
MPM_APKS=("$PACKAGES"/uhd-mpm-*.apk)
(( ${#MPM_APKS[@]} == 1 )) || die "Expected exactly one uhd-mpm APK"

log "Preparing root filesystem"
rm -rf -- "$ROOTFS"
mkdir -p "$ROOTFS/etc/apk/keys" "$ROOTFS"/{dev,proc,sys,run,tmp} "$OUTPUT"
chmod 1777 "$ROOTFS/tmp"
mknod -m600 "$ROOTFS/dev/console" c 5 1
mknod -m666 "$ROOTFS/dev/null" c 1 3

log "Installing Alpine official public keys"
KEY_COUNT=0
for key_dir in /etc/apk/keys /lib/apk/keys; do
    for key in "$key_dir"/*.pub; do
        cp -L "$key" "$ROOTFS/etc/apk/keys/"
        KEY_COUNT=$((KEY_COUNT + 1))
    done
done
(( KEY_COUNT > 0 )) || die "No Alpine official public keys found"

log "Installing ThunderZU public key"
PUBLIC_KEY="$ROOTFS/etc/apk/keys/thunderzu.rsa.pub"
printf '%s\n' "$APK_PUBLIC_KEY" > "$PUBLIC_KEY"
chmod 644 "$PUBLIC_KEY"
openssl pkey -pubin -in "$PUBLIC_KEY" -noout
unset APK_PUBLIC_KEY

log "Configuring Alpine repositories"
cat > "$ROOTFS/etc/apk/repositories" <<REPOS
$MIRROR/v$ALPINE_VERSION/main
$MIRROR/v$ALPINE_VERSION/community
REPOS

log "Reading packages.txt"
mapfile -t PKGS < <(
    sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
        -e '/^$/d' "$BASE_DIR/packages.txt"
)
(( ${#PKGS[@]} > 0 )) || die "Package list is empty"
printf '  %s\n' "${PKGS[@]}"

log "Verifying MPM APK"
apk --keys-dir "$ROOTFS/etc/apk/keys" verify "${MPM_APKS[0]}"

log "Installing Alpine packages"
apk --root "$ROOTFS" --arch "$ARCH" --initdb --no-cache add \
    "${PKGS[@]}" "${MPM_APKS[@]}"

log "Configuring hostname and network"
printf '%s\n' "$HOSTNAME" > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" <<HOSTS
127.0.0.1 localhost $HOSTNAME
::1 localhost
HOSTS
mkdir -p "$ROOTFS/etc/network"
cat > "$ROOTFS/etc/network/interfaces" <<NET
auto lo
iface lo inet loopback

auto $NETWORK_IF
iface $NETWORK_IF inet static
    address $IP_ADDRESS
NET

log "Configuring serial console"
test -f "$ROOTFS/etc/inittab"
sed -i '/^tty[1-6]::respawn:/s/^/#/' "$ROOTFS/etc/inittab"
sed -i "/^${CONSOLE}::/d" "$ROOTFS/etc/inittab"
printf '%s::respawn:/sbin/getty -L %s %s vt100\n' \
    "$CONSOLE" "$BAUDRATE" "$CONSOLE" >> "$ROOTFS/etc/inittab"
if [[ -f "$ROOTFS/etc/securetty" ]]; then
    grep -qxF "$CONSOLE" "$ROOTFS/etc/securetty" ||
        echo "$CONSOLE" >> "$ROOTFS/etc/securetty"
fi

log "Configuring OpenRC services"
for runlevel in sysinit boot default; do
    rm -f "$ROOTFS/etc/runlevels/$runlevel/mdev"
done
for svc in devfs procfs sysfs dmesg udev udev-trigger udev-settle; do
    rc_add "$svc" sysinit
done
for svc in hostname bootmisc sysctl networking seedrng; do
    rc_add "$svc" boot
done
rc_add udev-postmount default
rc_add syslog default
rc_add killprocs shutdown

log "Preparing initramfs"
mkdir -p "$ROOTFS"/{dev,proc,sys,run,tmp}
chmod 1777 "$ROOTFS/tmp"
[[ -c "$ROOTFS/dev/console" ]] || mknod -m600 "$ROOTFS/dev/console" c 5 1
[[ -c "$ROOTFS/dev/null" ]] || mknod -m666 "$ROOTFS/dev/null" c 1 3
ln -sfn /sbin/init "$ROOTFS/init"

if [[ -d "$BASE_DIR/overlay" ]]; then
    log "Applying rootfs overlay"
    cp -a "$BASE_DIR/overlay/." "$ROOTFS/"
fi

log "Verifying installed system"
chroot "$ROOTFS" /bin/sh -ec '
    test -x /init
    test -x /sbin/init
    test -x /sbin/openrc
    test -x /usr/bin/python3
    python3 -c "import usrp_mpm"
    apk info -e uhd-mpm
'
test -s "$PUBLIC_KEY"
chroot "$ROOTFS" /sbin/apk info -v

log "Cleaning root filesystem"
rm -rf "$ROOTFS/var/cache/apk/"* "$ROOTFS/tmp/"*

log "Generating CPIO initramfs"
(
    cd "$ROOTFS"
    find . -xdev -print0 | sort -z | cpio --null --create --format=newc | gzip -n -9
) > "$OUTPUT/$IMAGE"

gzip -t "$OUTPUT/$IMAGE"
(
    cd "$OUTPUT"
    sha256sum "$IMAGE" > SHA256SUMS
    sha256sum -c SHA256SUMS
)
log "Build complete"
du -sh "$ROOTFS"
ls -lh "$OUTPUT/"
