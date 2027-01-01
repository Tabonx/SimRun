# A background URLSession download. Like Xcode's simulator builds, its entitlements (application-identifier, which
# nsurlsessiond takes the client's bundle ID from on iOS 26 and earlier) go in __TEXT,__entitlements.
BGDownload_DIR   := tests/apps/bgdownload
BGDownload_SRC   := $(BGDownload_DIR)/main.m
BGDownload_CC    := $(SIMCC)
BGDownload_DEPS  := $(BGDownload_DIR)/Entitlements.plist
BGDownload_FLAGS := -framework UIKit -Wl,-sectcreate,__TEXT,__entitlements,$(BGDownload_DEPS)
$(eval $(call test_app,BGDownload))
