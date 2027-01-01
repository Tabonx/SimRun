# src/mac/mac.mk — mac.dylib, which SkyRoom inserts into a macOS app (docs/macos.md).
MAC_SDK = $(shell xcrun --sdk macosx --show-sdk-path)
MAC_OBJ := $(call mac_objs,$(wildcard src/mac/*.m)) $(SCRIPT_MAC) $(KEYCHAIN_MAC) $(LOG_MAC) $(RELOAD_MAC)
$(OBJ)/mac/src/mac/%.o: CPPFLAGS += -Isrc
$(LIB)/mac.dylib: $(MAC_OBJ) | $(LIB)
	$(MAC_LINK) -dynamiclib -install_name @rpath/mac.dylib $(MAC_OBJ) -framework AppKit -framework Carbon -framework IOKit -framework IOSurface -framework QuartzCore -framework Security -framework UniformTypeIdentifiers \
	  -F$(MAC_SDK)/System/Library/PrivateFrameworks -framework SkyLight -lsandbox -o $@
	@$(SIGN) $@
OBJS += $(MAC_OBJ)

# xctest-mac.dylib, in the processes `skyroom test` runs the tests of macOS apps in (docs/xctest.md)
XCTEST_MAC_OBJ := $(call mac_objs,$(addprefix src/sim/shims/xctest/,xctest.m ide.m daemon.m peer.m) src/mac/xctest/target.m src/mac/xctest/exittest.m)
$(XCTEST_MAC_OBJ): CPPFLAGS += -Isrc/sim/common -Isrc/sim/shims/xctest
$(LIB)/xctest-mac.dylib: $(XCTEST_MAC_OBJ) | $(LIB)
	$(MAC_LINK) -dynamiclib -install_name @rpath/xctest-mac.dylib $(XCTEST_MAC_OBJ) -framework Foundation -framework AppKit -framework UniformTypeIdentifiers \
	  -framework CoreGraphics -framework CoreLocation -o $@
	@$(SIGN) $@
OBJS += $(XCTEST_MAC_OBJ)
