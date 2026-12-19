include $(TOPDIR)/rules.mk

PKG_NAME:=luci-theme-maofan
PKG_VERSION:=1.3.1
PKG_RELEASE:=3
PKG_LICENSE:=Apache-2.0

LUCI_TITLE:=Maofan theme
LUCI_DEPENDS:=+luci-base
LUCI_PKGARCH:=all
LUCI_MINIFY_CSS:=0
LUCI_BASENAME:=maofan-theme
PKG_PO_VERSION:=$(PKG_VERSION)-r$(PKG_RELEASE)

define Package/$(PKG_NAME)/postrm
#!/bin/sh
[ -n "$$IPKG_INSTROOT" ] && exit 0
[ "$$1" = upgrade ] && exit 0
uci -q delete luci.themes.Maofan
[ "$$(uci -q get luci.main.mediaurlbase)" != /luci-static/maofan ] || {
	if [ -d /www/luci-static/bootstrap ]; then
		uci set luci.main.mediaurlbase=/luci-static/bootstrap
	elif [ -d /www/luci-static/argon ]; then
		uci set luci.main.mediaurlbase=/luci-static/argon
	fi
}
uci commit luci
exit 0
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
