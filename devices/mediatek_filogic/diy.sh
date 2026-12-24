#!/bin/bash
set -e
shopt -s extglob
SHELL_FOLDER=$(dirname $(readlink -f "$0"))

# Argon is the LuCI theme for this firmware. It comes from the kiddin9 feed like
# everything else; cloning luci-theme-argon into package/ as well defined the
# same package twice and the feed copy is the one that actually got built.

sed -i -E -e 's/ ?root=\/dev\/fit0 rootwait//' -e "/rootdisk =/d" -e '/bootargs.* = ""/d' target/linux/mediatek/dts/*{qihoo-360t7,netcore-n60*,h3c-magic-nx30-pro,jdcloud-re-cp-03,cmcc-rax3000m,jcg-q30-pro,tplink-tl-xdr*,abt-asr3000,komi-a31,nokia-ea0326gmp,bt-r320}*.dts*

# This device runs the vendor U-Boot with the stock flash layout, and upstream's
# xiaomi_redmi-router-ax6000-stock definition already emits both images it needs:
# initramfs-factory.ubi for the vendor U-Boot web recovery, and
# squashfs-sysupgrade.bin for the upgrades that follow. No extra image target is
# required. The -ubootmod layout must not be used with vendor U-Boot.

# Preserve upstream root provisioning. Operator starts locked on fresh boot.
shadow=package/base-files/files/etc/shadow
awk -F: '
  $1 == "root" { root++; if ($2 != "" && $2 != "!" && $2 != "*") exit 1 }
  $1 == "admin" && $2 != "!" && $2 != "*" { exit 1 }
  END { if (root != 1) exit 1 }
' "$shadow"

# The SSH server stays installed but off: the first-boot script disables it and
# that script runs again after a factory reset, so a shipped unit never listens
# on 22. Leaving it installed is what lets root switch it back on from the web
# (系统设置) to change the account passwords when a unit comes back for support.

# TK跨境系统 root filesystem overlay (contains no user nodes, MACs or credentials)
mkdir -p files
cp -a ../overlay/. files/
install -d files/www/luci-static/tk-dashboard
install -m 0644 ../tk2/ui/dist/dashboard.{css,js} files/www/luci-static/tk-dashboard/
chmod 0755 files/etc/init.d/* files/etc/uci-defaults/*
install -m 0755 ../tk2/target/aarch64-unknown-linux-musl/release/tk-ax6000 files/usr/libexec/passwall-smart/tk-deployment-budget
chmod 0755 files/etc/uci-defaults/99-tk-crossborder files/etc/init.d/passwall-smart-incremental files/etc/init.d/tk-wifi-default files/usr/libexec/passwall-smart/*

# Branding and first-boot LAN address
sed -i 's/Kwrt/TK跨境系统/g' package/base-files/files/bin/config_generate package/base-files/image-config.in config/Config-images.in include/version.mk 2>/dev/null || true
sed -i 's/10\.0\.0\.1/10.5.0.1/g' package/base-files/files/bin/config_generate 2>/dev/null || true

# The product name above is for display only. DISTRIB_ID is an identifier and
# must stay ASCII: a Chinese value there ends up as mojibake in
# /etc/os-release's ID field, which is where a "TK跨境系统" version string kept
# turning into garbage. NAME and DISTRIB_DESCRIPTION keep the Chinese name.
sed -i "s/^DISTRIB_ID=.*/DISTRIB_ID='tk-crossborder'/" package/base-files/files/etc/openwrt_release 2>/dev/null || true
grep -q "^DISTRIB_ID='tk-crossborder'" package/base-files/files/etc/openwrt_release || {
	echo "openwrt_release was not updated; the system identifier would not be ASCII" >&2
	exit 1
}
