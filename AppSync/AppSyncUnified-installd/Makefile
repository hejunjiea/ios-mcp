include $(THEOS)/makefiles/common.mk

TWEAK_NAME = mcp-appsync-installd

mcp-appsync-installd_FILES = AppSyncUnified-installd.x dump.cpp cdhash.m
mcp-appsync-installd_CFLAGS += -fvisibility=hidden -Wno-unused-private-field
# Theos 的 debug 配置下，dump.cpp 引入的 CoreFoundation 头会触发
# "import of C++ module ... within extern \"C\"" 报错，抑制该诊断让测试包可正常构建。
mcp-appsync-installd_CCFLAGS += -Wno-module-import-in-extern-c
mcp-appsync-installd_LIBRARIES = substrate
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
    mcp-appsync-installd_LIBRARIES += roothide
    mcp-appsync-installd_LDFLAGS += $(THEOS)/vendor/lib/libroot.a
endif

include $(THEOS_MAKE_PATH)/tweak.mk
