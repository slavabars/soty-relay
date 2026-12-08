include $(TOPDIR)/rules.mk

PKG_NAME:=dtm_relay
PKG_VERSION:=1.7.24
PKG_RELEASE:=42
PKG_LICENSE:=AGPL-3.0-or-later
PKG_MAINTAINER:=Soty <soty@dcns.ru>

# The build script passes absolute paths; the defaults only keep the package
# Makefile self-contained when it is copied into an SDK.
DTM_BINARY?=$(CURDIR)/dtm_relay
DTM_FILES_DIR?=$(CURDIR)/files

include $(INCLUDE_DIR)/package.mk

define Package/dtm_relay
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Soty LAN relay and tracker
  URL:=https://github.com/slavabars/soty-relay
endef

define Package/dtm_relay/description
 Opaque end-to-end encrypted envelope relay and peer tracker for Soty.
 Wire-compatible with dtm_host; federation is off by default.
endef

define Package/dtm_relay/conffiles
/etc/config/dtm_relay
endef

define Package/dtm_relay/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
/etc/init.d/dtm_relay enable
/etc/init.d/dtm_relay start 2>/dev/null || true
endef

define Package/dtm_relay/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
/etc/init.d/dtm_relay stop 2>/dev/null || true
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Compile
	true
endef

define Package/dtm_relay/install
	$(INSTALL_DIR) $(1)/usr/bin $(1)/etc/init.d $(1)/etc/config
	$(INSTALL_BIN) $(DTM_BINARY) $(1)/usr/bin/dtm_relay
	$(INSTALL_BIN) $(DTM_FILES_DIR)/dtm_relay.init $(1)/etc/init.d/dtm_relay
	$(INSTALL_CONF) $(DTM_FILES_DIR)/dtm_relay.config $(1)/etc/config/dtm_relay
endef

$(eval $(call BuildPackage,dtm_relay))
