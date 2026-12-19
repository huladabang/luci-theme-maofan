include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-maofan
PKG_VERSION:=1.3.4
PKG_RELEASE:=2
PKG_LICENSE:=Apache-2.0

LUCI_TITLE:=Maofan app
LUCI_DEPENDS:=+luci-base +maofan-data
LUCI_PKGARCH:=all
LUCI_MINIFY_CSS:=0
PKG_PO_VERSION:=$(PKG_VERSION)-r$(PKG_RELEASE)

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
