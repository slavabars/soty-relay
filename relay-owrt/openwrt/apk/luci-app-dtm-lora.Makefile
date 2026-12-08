include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-dtm-lora
PKG_VERSION:=1.7.24
PKG_RELEASE:=42
PKG_LICENSE:=AGPL-3.0-or-later
PKG_MAINTAINER:=Soty <soty@dcns.ru>

# The build script passes the extracted panel; the default keeps the package
# Makefile self-contained when it is copied into an SDK.
DTM_LUCI_LORA_IPK?=$(CURDIR)/luci-app-dtm-lora.ipk

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-dtm-lora
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LuCI panel for the Soty LoRa gateway
  URL:=https://github.com/slavabars/soty-relay
  DEPENDS:=+luci-base +rpcd +uclient-fetch +dtm_lora_gw +dtm_relay
  PKGARCH:=all
endef

define Package/luci-app-dtm-lora/description
 LuCI panel for dtm_lora_gw: USB/Wi-Fi link, Heltec V3/V4 metrics and relay essentials.
endef

define Package/luci-app-dtm-lora/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
rm -f /tmp/luci-indexcache* 2>/dev/null
rm -rf /tmp/luci-modulecache/* 2>/dev/null
/etc/init.d/rpcd reload 2>/dev/null || true
endef

define Build/Prepare
	rm -rf $(PKG_BUILD_DIR)
	mkdir -p $(PKG_BUILD_DIR)/ipk $(PKG_BUILD_DIR)/data
	tar -xzf $(DTM_LUCI_LORA_IPK) -C $(PKG_BUILD_DIR)/ipk
	tar -xzf $(PKG_BUILD_DIR)/ipk/data.tar.gz -C $(PKG_BUILD_DIR)/data
endef

define Build/Compile
	true
endef

define Package/luci-app-dtm-lora/install
	$(CP) $(PKG_BUILD_DIR)/data/. $(1)/
endef

$(eval $(call BuildPackage,luci-app-dtm-lora))
