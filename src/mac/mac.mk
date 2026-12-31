# src/mac/mac.mk — mac.dylib, which SkyRoom inserts into a macOS app (docs/macos.md).
MAC_SDK = $(shell xcrun --sdk macosx --show-sdk-path)
MAC_OBJ := $(call mac_objs,$(wildcard src/mac/*.m)) $(SCRIPT_MAC) $(KEYCHAIN_MAC)
$(OBJ)/mac/src/mac/%.o: CPPFLAGS += -Isrc
$(LIB)/mac.dylib: $(MAC_OBJ) | $(LIB)
	$(MAC_LINK) -dynamiclib -install_name @rpath/mac.dylib $(MAC_OBJ) -framework AppKit -framework Carbon -framework IOKit -framework QuartzCore -framework Security \
	  -F$(MAC_SDK)/System/Library/PrivateFrameworks -framework SkyLight -lsandbox -o $@
	@$(SIGN) $@
OBJS += $(MAC_OBJ)
