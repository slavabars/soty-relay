# LuCI application for the Soty LoRa gateway.
#
# Canonical OpenWrt feed package; the tested local path is
# ../openwrt/build-lora-luci-ipk.sh, which does not need an SDK.
include $(TOPDIR)/rules.mk

LUCI_TITLE:=Soty radio
LUCI_DESCRIPTION:=LuCI panel for the Soty LoRa gateway (dtm_lora_gw)
LUCI_DEPENDS:=+dtm_lora_gw +dtm_relay +uclient-fetch
LUCI_PKGARCH:=all
PKG_LICENSE:=AGPL-3.0-or-later

include $(TOPDIR)/feeds/luci/luci.mk
