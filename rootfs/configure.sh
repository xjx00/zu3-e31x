#!/usr/bin/env bash
set -euo pipefail
ROOTFS="${1:?RootFS directory required}"
shopt -s nullglob

# OpenRC: select the no-op clock provider instead of unavailable RTC.
rc_add() { chroot "$ROOTFS" /sbin/rc-update add "$1" "$2"; }
for level in "$ROOTFS"/etc/runlevels/*; do
    [[ -d "$level" ]] || continue
    for service in mdev modules hwdrivers hwclock swclock; do
        rm -f "$level/$service"
    done
done
: > "$ROOTFS/etc/modules"
for service in devfs procfs sysfs dmesg udev udev-trigger udev-settle; do
    rc_add "$service" sysinit
done
for service in hostname bootmisc sysctl networking seedrng osclock; do
    rc_add "$service" boot
done
rc_add udev-postmount default
rc_add syslog default
rc_add killprocs shutdown

# Keep the kernel settings compatible with the current embedded kernel.
for file in "$ROOTFS/etc/sysctl.conf" "$ROOTFS"/etc/sysctl.d/*.conf "$ROOTFS"/usr/lib/sysctl.d/*.conf; do
    [[ -f "$file" ]] || continue
    sed -i '/^[[:space:]]*kernel\.unprivileged_bpf_disabled[[:space:]]*=/s/^/# /' "$file"
done
if [[ -f "$ROOTFS/etc/sysctl.conf" ]]; then
    sed -i '/^[[:space:]]*net\.ipv4\.ip_forward[[:space:]]*=/d' "$ROOTFS/etc/sysctl.conf"
fi

# Select legacy iptables backend.
for suffix in "" "-save" "-restore"; do
    target="iptables-legacy${suffix}"
    link="iptables${suffix}"

    chroot "$ROOTFS" test -x "/usr/sbin/$target"

    ln -sfn "$target" "$ROOTFS/usr/sbin/$link"
done

chroot "$ROOTFS" iptables --version | grep -F '(legacy)'

# Standard getty/login, with an empty root password (development only).
chroot "$ROOTFS" passwd -d root
if [[ -f "$ROOTFS/etc/securetty" ]]; then
    grep -qxF ttyPS0 "$ROOTFS/etc/securetty" || printf '%s\n' ttyPS0 >> "$ROOTFS/etc/securetty"
fi
chmod 755 "$ROOTFS/etc/early-clock"

# Recreate device nodes after alpine-make-rootfs cleanup.
mkdir -p "$ROOTFS"/{dev,proc,sys,run,tmp}
chmod 1777 "$ROOTFS/tmp"
[[ -c "$ROOTFS/dev/console" ]] || mknod -m600 "$ROOTFS/dev/console" c 5 1
[[ -c "$ROOTFS/dev/null" ]] || mknod -m666 "$ROOTFS/dev/null" c 1 3
ln -sfn /sbin/init "$ROOTFS/init"

# Verify that the selected MPM and pyroute2 work together, without editing net.py.
chroot "$ROOTFS" /bin/sh -ec '
    test -x /init
    grep -q "^root::" /etc/shadow
    apk info -e uhd-mpm=4.11.0.0-r3
    apk info -e py3-pyroute2=0.7.12-r1
'
# Read-only Netlink tests in the privileged CI container; not a hardware test.
chroot "$ROOTFS" /usr/bin/python3 - <<'CHECK'
import pyroute2
from pyroute2 import IPRoute
from usrp_mpm.periph_manager.e31x import e31x
from usrp_mpm.sys_utils import net
assert pyroute2.__version__ == '0.7.12', pyroute2.__version__
assert e31x.description.startswith('ThunderZU')
with IPRoute() as ipr:
    links = ipr.filter_messages(lambda x: x.get_attr('IFLA_IFNAME') == 'lo', ipr.link('dump'))
    assert len(links) == 1 and links[0].get_attr('IFLA_IFNAME') == 'lo'
assert '127.0.0.1' in net.get_local_ip_addrs(ipv4_only=True)
print('[CONFIGURE] pyroute2 / original UHD network API smoke test PASS')
CHECK
