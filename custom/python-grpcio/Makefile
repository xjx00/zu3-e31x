include $(TOPDIR)/rules.mk

PKG_NAME:=python-grpcio
PKG_VERSION:=1.86.0
PKG_RELEASE:=2

PYPI_NAME:=grpcio
PKG_HASH:=2abff0d9fc4ddf18b9cc5ad9c6464065eadd8166dbf752ca8321f69932173975

PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=LICENSE

PKG_BUILD_FLAGS:=no-mips16
PKG_BUILD_PARALLEL:=1

PKG_BUILD_DEPENDS:= \
	python-setuptools/host \
	python-wheel/host

include $(TOPDIR)/feeds/packages/lang/python/pypi.mk
include $(INCLUDE_DIR)/package.mk
include $(TOPDIR)/feeds/packages/lang/python/python3-package.mk

GRPC_BUILD_JOBS?=$(shell nproc)

PYTHON3_PKG_BUILD_ARGS:=--skip-dependency-check

PYTHON3_PKG_SETUP_VARS:= \
	GRPC_PYTHON_BUILD_WITH_CYTHON=0 \
	GRPC_BUILD_WITH_BORING_SSL_ASM=0 \
	GRPC_PYTHON_BUILD_SYSTEM_OPENSSL=0 \
	GRPC_PYTHON_BUILD_SYSTEM_ZLIB=0 \
	GRPC_PYTHON_BUILD_SYSTEM_CARES=0 \
	GRPC_PYTHON_BUILD_SYSTEM_RE2=0 \
	GRPC_PYTHON_BUILD_EXT_COMPILER_JOBS=$(GRPC_BUILD_JOBS)

define Package/python3-grpcio
  SECTION:=lang
  CATEGORY:=Languages
  SUBMENU:=Python
  TITLE:=Python gRPC runtime
  URL:=https://grpc.io/
  DEPENDS:=+python3 +libstdcpp +libgcc \
    +python3-typing-extensions
endef

define Package/python3-grpcio/description
  Python gRPC runtime built from source using
  the OpenWrt cross-compilation toolchain.
endef

define Build/Prepare
	$(call Build/Prepare/Default)
	test -s $(PKG_BUILD_DIR)/src/python/grpcio/grpc/_cython/cygrpc.cpp
endef

$(eval $(call Py3Package,python3-grpcio))
$(eval $(call BuildPackage,python3-grpcio))
$(eval $(call BuildPackage,python3-grpcio-src))