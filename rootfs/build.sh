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
HOSTNAME="${ROOTFS_HOSTNAME:-ThunderZU}"
IP_ADDRESS="${ROOTFS_IP:-192.168.10.2/24}"
NETWORK_IF="${ROOTFS_INTERFACE:-eth0}"
CONSOLE=ttyPS0
BAUDRATE=115200
IMAGE="thunderzu-alpine-${ARCH}.cpio.gz"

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
    bash
"

[[ $(id -u) == 0 && $(uname -m) == "$ARCH" ]]
[[ -n ${APK_PUBLIC_KEY:-} ]]
mkdir -p "$BUILD" "$OUTPUT"
rm -rf "$ROOTFS" "$APK_DIR"
mkdir -p "$APK_DIR"

# Download the selected MPM APK release.
if [[ -z "$APK_TAG" ]]; then
    APK_TAG="$(gh api --paginate "repos/$GITHUB_REPOSITORY/releases" \
        --jq '.[] | select(.draft == false and .prerelease == false and (.tag_name | startswith("build-"))) | .tag_name' \
        | sed -n '1p')"
fi
test -n "$APK_TAG"
echo "[BUILD] MPM APK release: $APK_TAG"
gh release download "$APK_TAG" --repo "$GITHUB_REPOSITORY" \
    --pattern 'uhd-mpm-*.apk' --dir "$APK_DIR"
unset GH_TOKEN GITHUB_TOKEN
shopt -s nullglob
MPM_APKS=("$APK_DIR"/uhd-mpm-*.apk)
(( ${#MPM_APKS[@]} == 1 )) || { echo 'Expected exactly one MPM APK' >&2; exit 1; }

# Download Alpine's upstream rootfs builder on every run.
wget -q -O "$MAKE_ROOTFS" \
    "https://raw.githubusercontent.com/alpinelinux/alpine-make-rootfs/v${MAKE_ROOTFS_VERSION}/alpine-make-rootfs"
printf '%s  %s\n' 2b21327244d2d63082dd4780e22549221e298206 "$MAKE_ROOTFS" | sha1sum -c
chmod +x "$MAKE_ROOTFS"

# Trust the configured public key, not a key downloaded with the APK.
install -d -m755 /etc/apk/keys
printf '%s\n' "$APK_PUBLIC_KEY" > /etc/apk/keys/thunderzu.rsa.pub
chmod 644 /etc/apk/keys/thunderzu.rsa.pub
unset APK_PUBLIC_KEY
apk verify "${MPM_APKS[0]}"

# Bootstrap the system using the official tool and the native ARM64 apk.
"$MAKE_ROOTFS" \
    --branch "v${ALPINE_VERSION}" \
    --mirror-uri https://dl-cdn.alpinelinux.org/alpine \
    --keys-dir /etc/apk/keys \
    --packages "$PACKAGES" \
    "$ROOTFS"

# Install the signed custom APK; its runtime dependencies are resolved by apk.
install -D -m644 /etc/apk/keys/thunderzu.rsa.pub "$ROOTFS/etc/apk/keys/thunderzu.rsa.pub"
apk --root "$ROOTFS" --no-cache add "${MPM_APKS[0]}"

# Board configuration.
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

# Enable the same OpenRC services as the previous build script.
rc_add() { chroot "$ROOTFS" /sbin/rc-update add "$1" "$2"; }
for level in sysinit boot default; do
    rm -f "$ROOTFS/etc/runlevels/$level/mdev"
done
for service in devfs procfs sysfs dmesg udev udev-trigger udev-settle; do
    rc_add "$service" sysinit
done
for service in hostname bootmisc sysctl networking seedrng; do
    rc_add "$service" boot
done
rc_add udev-postmount default
rc_add syslog default
rc_add killprocs shutdown

# alpine-make-rootfs removes /dev entries during cleanup. Recreate afterward.
mkdir -p "$ROOTFS"/{dev,proc,sys,run,tmp}
chmod 1777 "$ROOTFS/tmp"
[[ -c "$ROOTFS/dev/console" ]] || mknod -m600 "$ROOTFS/dev/console" c 5 1
[[ -c "$ROOTFS/dev/null" ]] || mknod -m666 "$ROOTFS/dev/null" c 1 3
ln -sfn /sbin/init "$ROOTFS/init"

if [[ -d "$BASE_DIR/overlay" ]]; then
    cp -a "$BASE_DIR/overlay/." "$ROOTFS/"
fi

# ThunderZU development console: normal getty/login with an empty root password.
# Apply after overlay so the console and account settings are consistent.
sed -i '/^[[:space:]]*tty[1-6]::respawn:/s/^/# /' "$ROOTFS/etc/inittab"
sed -i "/^${CONSOLE}:/d" "$ROOTFS/etc/inittab"
printf '%s::respawn:/sbin/getty -L %s %s vt100\n' \
    "$CONSOLE" "$BAUDRATE" "$CONSOLE" >> "$ROOTFS/etc/inittab"

if [[ -f "$ROOTFS/etc/securetty" ]]; then
    grep -qxF "$CONSOLE" "$ROOTFS/etc/securetty" ||
        printf '%s\n' "$CONSOLE" >> "$ROOTFS/etc/securetty"
fi

# Remove the root password hash (do not merely unlock the account).
chroot "$ROOTFS" passwd -d root

# Embedded kernel: drivers are built in; no RTC is exposed to userspace.
# Keep eudev and the other OpenRC services unchanged.
for level in "$ROOTFS"/etc/runlevels/*; do
    [[ -d "$level" ]] || continue
    for service in modules hwdrivers hwclock swclock; do
        rm -f "$level/$service"
    done
done
: > "$ROOTFS/etc/modules"

# The current kernel does not expose this BPF sysctl.
for file in "$ROOTFS/etc/sysctl.conf" \
    "$ROOTFS"/etc/sysctl.d/*.conf \
    "$ROOTFS"/usr/lib/sysctl.d/*.conf; do
    [[ -f "$file" ]] || continue
    sed -i '/^[[:space:]]*kernel\.unprivileged_bpf_disabled[[:space:]]*=/s/^/# /' "$file"
done

# Verify the installed package and the custom module (without opening hardware).
chroot "$ROOTFS" /bin/sh -ec '
    test -x /init
    test -x /sbin/openrc
    test -x /bin/sh
    grep -Fxq "ttyPS0::respawn:/sbin/getty -L 115200 ttyPS0 vt100" /etc/inittab
    grep -q "^root::" /etc/shadow
    apk info -e uhd-mpm
    python3 -c "import usrp_mpm; from usrp_mpm.periph_manager.e31x import e31x; assert e31x.description.startswith(\"ThunderZU\")"
'
rm -rf "$ROOTFS/var/cache/apk/"* "$ROOTFS/tmp/"*

# Build a Linux initramfs rather than a container tarball.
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
