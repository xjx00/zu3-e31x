include $(TOPDIR)/rules.mk

PKG_NAME:=usrp-mpm
PKG_VERSION:=4.11.0.0
PKG_RELEASE:=2

PKG_SOURCE_PROTO:=git
PKG_SOURCE_URL:=https://github.com/EttusResearch/uhd.git
PKG_SOURCE_VERSION:=0d7ed3b1a4e301032b0c6b04799d7631c5098528
PKG_MIRROR_HASH:=e67d5034ac969e2913963be2a63a76d6ca321041abea7162263525dba0ffc6f7

PKG_LICENSE:=GPL-3.0-or-later
PKG_BUILD_PARALLEL:=1
PKG_INSTALL:=1

PKG_BUILD_DEPENDS:= \
	boost \
	python3/host \
	python-setuptools/host

CMAKE_SOURCE_SUBDIR:=mpm

include $(INCLUDE_DIR)/package.mk
include $(INCLUDE_DIR)/cmake.mk
include $(TOPDIR)/feeds/packages/lang/python/python3-version.mk

PYTHON_VERSION:=$(PYTHON3_VERSION)
PYTHON_SITE:=/usr/lib/python$(PYTHON_VERSION)/site-packages

HOST_PYTHON:=$(STAGING_DIR_HOSTPKG)/bin/python$(PYTHON_VERSION)
HOST_TOOLS_DIR:=$(PKG_BUILD_DIR)/.host-python
HOST_PYTHON_WRAPPER:=$(PKG_BUILD_DIR)/mpm-host-python

CMAKE_OPTIONS += \
	-DMPM_DEVICE=e31x \
	-DMPM_VERSION=$(PKG_VERSION)-g$(shell echo $(PKG_SOURCE_VERSION) | cut -c1-8) \
	-DCMAKE_INSTALL_PREFIX=/usr \
	-DCMAKE_INSTALL_LIBDIR=lib \
	-DCMAKE_BUILD_TYPE=Release \
	-DENABLE_LIBMPM=ON \
	-DENABLE_E300=ON \
	-DENABLE_REGMAPS=ON \
	-DBOOST_ROOT=$(STAGING_DIR)/usr \
	-DPYTHON_EXECUTABLE=$(HOST_PYTHON_WRAPPER) \
	-DPYTHON_INCLUDE_DIRS=$(STAGING_DIR)/usr/include/python$(PYTHON_VERSION) \
	-DPYTHON_LIBRARIES=$(STAGING_DIR)/usr/lib/libpython$(PYTHON_VERSION).so \
	-DRUNTIME_PYTHON_EXECUTABLE=/usr/bin/python3 \
	-DRUNTIME_PYTHON_VERSION=$(PYTHON_VERSION) \
	-DUSRP_MPM_PYTHON_DIR=lib/python$(PYTHON_VERSION)/site-packages \
	-DUHD_PYTHON_DIR=lib/python$(PYTHON_VERSION)/site-packages

define Package/usrp-mpm
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=USRP MPM daemon for ThunderZU
  URL:=https://github.com/EttusResearch/uhd

  DEPENDS:=@aarch64 \
    +libstdcpp \
    +libudev-zero \
    +python3

  # These modules are imported at runtime and installed from binary feeds.
  EXTRA_DEPENDS:= \
    python3-gevent (>=25.9.1), \
    python3-grpcio (>=1.86.0), \
    python3-netaddr (>=1.3.0), \
    python3-protobuf (>=7.36.2), \
    python3-pyroute2 (>=0.7.9), \
    python3-pyudev (>=0.24.5), \
    python3-six (>=1.16.0)
endef

define Package/usrp-mpm/description
 USRP MPM daemon for ThunderZU running OpenWrt.
endef

define Build/Prepare
	$(call Build/Prepare/Default)

	$(CP) $(CURDIR)/files/e31x.py \
		$(PKG_BUILD_DIR)/mpm/python/usrp_mpm/periph_manager/e31x.py
endef

define Build/Configure
	$(INSTALL_DIR) $(HOST_TOOLS_DIR)

	$(HOST_PYTHON) -m pip install \
		--no-index \
		--only-binary=:all: \
		--find-links="$(CURDIR)/.host-wheels" \
		--target="$(HOST_TOOLS_DIR)" \
		grpcio==1.86.0 \
		grpcio-tools==1.86.0 \
		protobuf==7.36.2 \
		Mako==1.3.0

	printf '%s\n' \
		'#!/bin/sh' \
		'export PYTHONPATH="$(HOST_TOOLS_DIR)"' \
		'exec "$(HOST_PYTHON)" "$$$$@"' \
		> $(HOST_PYTHON_WRAPPER)

	chmod +x $(HOST_PYTHON_WRAPPER)

	$(HOST_PYTHON_WRAPPER) -c 'import sys; print(sys.version)'
	$(HOST_PYTHON_WRAPPER) -c 'import mako, grpc_tools'

	$(call Build/Configure/Default)
endef

define Package/usrp-mpm/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_DIR) $(1)/usr/lib
	$(INSTALL_DIR) $(1)$(PYTHON_SITE)
	$(INSTALL_DIR) $(1)/etc/init.d

	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libusrp-periphs.so* \
		$(1)/usr/lib/

	$(CP) $(PKG_INSTALL_DIR)$(PYTHON_SITE)/usrp_mpm \
		$(1)$(PYTHON_SITE)/

	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/bin/usrp_hwd.py \
		$(1)/usr/bin/

	$(INSTALL_BIN) $(CURDIR)/files/mpmd.init \
		$(1)/etc/init.d/mpmd
endef

$(eval $(call BuildPackage,usrp-mpm))
