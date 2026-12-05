VERSION ?= 0.1.0
GO ?= go
DIST ?= dist

.PHONY: all build test vet ipk luci bundle linux lora-gw lora-gw-ipk lora-gw-check lora-luci lora-luci-check clean

all: vet test build

build:
	CGO_ENABLED=0 $(GO) build -mod=vendor -trimpath -ldflags="-s -w" \
		-o $(DIST)/dtm_relay ./cmd/dtm_relay

lora-gw:
	CGO_ENABLED=0 $(GO) build -mod=vendor -trimpath -ldflags="-s -w" \
		-o $(DIST)/dtm_lora_gw ./lora-gw

test:
	$(GO) test -mod=vendor ./...

vet:
	$(GO) vet -mod=vendor ./...

ipk:
	VERSION=$(VERSION) ./openwrt/build-ipk.sh all

lora-gw-ipk:
	VERSION=$(VERSION) ./openwrt/build-lora-gw-ipk.sh all

lora-gw-check:
	VERSION=$(VERSION) ./openwrt/verify-lora-gw-ipk.sh

lora-luci:
	VERSION=$(VERSION) ./openwrt/build-lora-luci-ipk.sh

lora-luci-check:
	VERSION=$(VERSION) ./openwrt/verify-lora-luci-ipk.sh

luci:
	VERSION=$(VERSION) ./openwrt/build-luci-ipk.sh

bundle:
	VERSION=$(VERSION) ./openwrt/build-bundle.sh

linux:
	VERSION=$(VERSION) ./linux/build-linux-tar.sh

clean:
	rm -rf $(DIST)
