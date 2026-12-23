#!/bin/bash
#=================================================
shopt -s extglob

sed -i '$a src-git kiddin9 https://github.com/kiddin9/op-packages.git;main' feeds.conf.default
sed -i "/telephony/d" feeds.conf.default

sed -i "s?targets/%S/packages?targets/%S/\$(LINUX_VERSION)?" include/feeds.mk

sed -i '/	refresh_config();/d' scripts/feeds

sed -i "s?git.openwrt.org/\(project\|feed\)?github.com/openwrt?g" feeds.conf.default

./scripts/feeds update -a
./scripts/feeds install -a -p kiddin9 -f
./scripts/feeds install -a

# The kiddin9 feed gained its own opkg, firewall and firewall4 on 2026-09-28.
# A feed package with a core package's name replaces the core one outright (the
# log says "Overriding core package 'opkg' with version from kiddin9"), and the
# replacement never sees the patches this repo delivers into the core package
# directory. For opkg that patch is the force-overwrite flag package/install
# leans on: without it the build dies on the shared-file clashes (dnsmasq-full
# vs jansson4, my-default-settings vs wifi-scripts) five hours in - that is how
# the 2026-10-03 build failed. firewall and firewall4 are replaced for the same
# reason: the fullcone patches and the firewall.include file in
# devices/common/diy belong to the core copies. Drop the feed copies so the core
# packages, patched as always, are what gets built.
for pkg in opkg firewall firewall4; do
	rm -rf "feeds/kiddin9/$pkg" "package/feeds/kiddin9/$pkg"
	[ ! -e "feeds/kiddin9/$pkg" ] && [ ! -e "package/feeds/kiddin9/$pkg" ] || {
		echo "the kiddin9 feed copy of $pkg is still in the tree" >&2
		exit 1
	}
done
for pkg in opkg:package/system/opkg firewall:package/network/config/firewall firewall4:package/network/config/firewall4; do
	[ -f "${pkg#*:}/Makefile" ] || {
		echo "core package ${pkg%%:*} is missing at ${pkg#*:}; it can no longer be built from the tree" >&2
		exit 1
	}
done

# Belt and braces for the one patch the image build cannot do without: stage it
# now instead of trusting the diy overlay merge that runs later, and read it
# back so a silent no-op cannot cost another five-hour build.
mkdir -p package/system/opkg/patches
cp -f devices/common/diy/package/system/opkg/patches/010-opkg-force-depends.patch \
	package/system/opkg/patches/010-opkg-force-depends.patch || exit 1
grep -q force_overwrite package/system/opkg/patches/010-opkg-force-depends.patch || {
	echo "the opkg force-overwrite patch is not in place" >&2
	exit 1
}
echo "opkg patches staged: $(ls package/system/opkg/patches/ | tr '\n' ' ')"

sed --follow-symlinks -i "s#%C\"#%C by Kiddin'\"#" package/base-files/files/etc/os-release
sed -i -e '$a /etc/bench.log' \
        -e '/\/etc\/profile/d' \
        -e '/\/etc\/shinit/d' \
        package/base-files/files/lib/upgrade/keep.d/base-files-essential
sed -i -e '/^\/etc\/profile/d' \
        -e '/^\/etc\/shinit/d' \
        package/base-files/Makefile
sed -i "s/192.168.1/10.0.0/" package/base-files/files/bin/config_generate

sed -i "s#false; \\\#true; \\\#" include/download.mk

wget -N https://github.com/coolsnowwolf/lede/raw/refs/heads/master/package/kernel/linux/modules/video.mk -P package/kernel/linux/modules/
wget -N https://github.com/immortalwrt/immortalwrt/raw/refs/heads/openwrt-25.12/package/network/utils/nftables/patches/002-nftables-add-fullcone-expression-support.patch -P package/network/utils/nftables/patches/
wget -N https://github.com/immortalwrt/immortalwrt/raw/refs/heads/openwrt-25.12/package/libs/libnftnl/patches/001-libnftnl-add-fullcone-expression-support.patch -P package/libs/libnftnl/patches/
wget -N https://github.com/immortalwrt/immortalwrt/raw/refs/heads/openwrt-25.12/package/firmware/wireless-regdb/patches/600-custom-change-txpower-and-dfs.patch -P package/firmware/wireless-regdb/patches/
wget -N  https://github.com/coolsnowwolf/lede/raw/refs/heads/master/package/system/fstools/patches/0200-ntfs3-with-utf8.patch -P package/system/fstools/patches/
wget -N https://github.com/immortalwrt/immortalwrt/raw/refs/heads/openwrt-25.12/config/Config-kernel.in -P config/

rm -rf package/libs/openssl package/network/services/ppp
git_clone_path openwrt-25.12 https://github.com/immortalwrt/immortalwrt package/libs/openssl package/network/services/ppp

echo "$(date +"%s")" >version.date
sed -i '/$(curdir)\/compile:/c\$(curdir)/compile: package/opkg/host/compile' package/Makefile
# TK CrossBorder keeps only what its three menu groups need. Dropped from the
# Kwrt default set: advancedplus (software-package editor), sysctl, upnp,
# syscontrol (luci-mod-system already provides Reboot), wizard, fan, oui and
# filemanager. luci-app-nlbwmon is added per-target in devices/${TARGET}/.config
# because the overview's per-device traffic needs it.
sed -i "s/DEFAULT_PACKAGES:=/DEFAULT_PACKAGES:=luci-app-firewall luci-app-package-manager \
luci-base luci-compat luci-lib-ipkg luci-lib-fs \
coremark wget-ssl curl autocore htop nano zram-swap kmod-lib-zstd kmod-tcp-bbr bash openssh-sftp-server block-mount resolveip ds-lite swconfig luci-app-wifihistory /" include/target.mk

sed -i "s/^.*vermagic$/\techo '1' > \$(LINUX_DIR)\/.vermagic/" include/kernel-defaults.mk

status=$(curl -H "Authorization: token $REPO_TOKEN" -s "https://api.github.com/repos/kiddin9/op-packages/actions/runs" | jq -r '.workflow_runs[0].status')
echo "$status"
while [[ "$status" == "in_progress" || "$status" == "queued" ]];do
	echo "wait 5s"
	sleep 5
	status=$(curl -H "Authorization: token $REPO_TOKEN" -s "https://api.github.com/repos/kiddin9/op-packages/actions/runs" | jq -r '.workflow_runs[0].status')
done

# Xray 26.9.9's go.mod requires Go >= 1.27, while the 25.12 branch pins the
# default to 1.26. The `golang` package is only a stub that resolves golang/host
# to golang$(GO_DEFAULT_VERSION)/host, and the kiddin9 feed ships golang1.27, so
# raising this one value is enough. Fetching master's golang/Makefile instead
# does nothing: that file just reads $(GO_DEFAULT_VERSION), and the version
# lives in golang-values.mk, which was never updated.
sed -i 's/^GO_DEFAULT_VERSION:=.*/GO_DEFAULT_VERSION:=1.27/' feeds/packages/lang/golang/golang-values.mk
grep -q '^GO_DEFAULT_VERSION:=1.27' feeds/packages/lang/golang/golang-values.mk || {
	echo "golang-values.mk was not updated; xray-core would build against the wrong Go" >&2
	exit 1
}

#sed -i "/call Build\/check-size,\$\$(KERNEL_SIZE)/d" include/image.mk

sed -i "/+= targz/d" include/image.mk

git_clone_path master https://github.com/coolsnowwolf/lede mv target/linux/generic/hack-6.12

rm -rf target/linux/generic/hack-6.12/767-net-phy-realtek-add-led*
wget -N https://raw.githubusercontent.com/coolsnowwolf/lede/master/target/linux/generic/pending-6.12/613-netfilter_optional_tcp_window_check.patch -P target/linux/generic/pending-6.12/

# find target/linux/x86 -name "config*" -exec bash -c 'cat kernel.conf >> "{}"' \;
sed -i 's/max_requests 3/max_requests 20/g' package/network/services/uhttpd/files/uhttpd.config
#rm -rf ./feeds/packages/lang/{golang,node}
sed -i "s/tty\(0\|1\)::askfirst/tty\1::respawn/g" target/linux/*/base-files/etc/inittab

date=`date +%m.%d.%Y`
sed -i -e "/\(# \)\?REVISION:=/c\REVISION:=$date" -e '/VERSION_CODE:=/c\VERSION_CODE:=$(REVISION)' include/version.mk

sed -i 's/option timeout 30/option timeout 60/g' package/system/rpcd/files/rpcd.config

sed -i \
	-e "s/+\(luci\|luci-ssl\|uhttpd\)\( \|$\)/\2/" \
	-e "s/+nginx\( \|$\)/+nginx-ssl\1/" \
	-e 's/+python\( \|$\)/+python3/' \
	-e 's?../../lang?$(TOPDIR)/feeds/packages/lang?' \
	package/feeds/kiddin9/*/Makefile

sed -i "s/OpenWrt/Kwrt/g" package/base-files/files/bin/config_generate package/base-files/image-config.in package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc config/Config-images.in Config.in include/u-boot.mk include/version.mk || true

sed -i -e "s/set \${s}.country='\${country || ''}'/set \${s}.country='\${country || \"CN\"}'/g" -e "s/set \${s}.disabled=.*/set \${s}.disabled='0'/" package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc

rm -rf package/feeds/packages/jool