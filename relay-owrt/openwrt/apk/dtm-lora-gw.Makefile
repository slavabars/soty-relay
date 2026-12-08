include $(TOPDIR)/rules.mk

PKG_NAME:=dtm_lora_gw
PKG_VERSION:=1.7.24
PKG_RELEASE:=42
PKG_LICENSE:=AGPL-3.0-or-later
PKG_MAINTAINER:=Soty <soty@dcns.ru>

# The build script passes absolute paths; the defaults only keep the package
# Makefile self-contained when it is copied into an SDK.
DTM_LORA_BINARY?=$(CURDIR)/dtm_lora_gw
DTM_FILES_DIR?=$(CURDIR)/files

include $(INCLUDE_DIR)/package.mk

define Package/dtm_lora_gw
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Soty LoRa gateway for a USB-attached Meshtastic node
  URL:=https://github.com/slavabars/soty-relay
  DEPENDS:=+kmod-usb-acm
endef

define Package/dtm_lora_gw/description
 Exposes a Meshtastic node as a clean TCP Stream API on the LAN and filters
 the serial console. Soty envelopes travel as opaque PRIVATE_APP payloads.
endef

define Package/dtm_lora_gw/conffiles
/etc/config/dtm_lora_gw
endef

define Package/dtm_lora_gw/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
/etc/init.d/dtm_lora_gw enable
if ls /dev/ttyACM* >/dev/null 2>&1; then
	/etc/init.d/dtm_lora_gw start
else
	echo "dtm_lora_gw: no /dev/ttyACM* yet; service enabled but not started"
fi
endef

define Package/dtm_lora_gw/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
/etc/init.d/dtm_lora_gw stop 2>/dev/null || true
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Compile
	true
endef

define Package/dtm_lora_gw/install
	$(INSTALL_DIR) $(1)/usr/bin $(1)/etc/init.d $(1)/etc/config
	$(INSTALL_BIN) $(DTM_LORA_BINARY) $(1)/usr/bin/dtm_lora_gw
	$(INSTALL_BIN) $(DTM_FILES_DIR)/dtm_lora_gw.init $(1)/etc/init.d/dtm_lora_gw
	$(INSTALL_CONF) $(DTM_FILES_DIR)/dtm_lora_gw.config $(1)/etc/config/dtm_lora_gw
endef

$(eval $(call BuildPackage,dtm_lora_gw))
