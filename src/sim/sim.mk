# src/sim/sim.mk — the sim side: what SkyRoom puts in Simulator processes, built for the iOS Simulator into build/bin and
# build/lib.
#
# src/sim: one folder per build target, named after it (simfb builds SimFramebuffer); shims/ groups the dylibs that are
# inserted into sim processes, its folders following the same rule. common/ is no target: what the sim libraries share
# (common.h), compiled once and linked into each one that uses it.
SIM     := src/sim
SHIMS   := $(SIM)/shims
APP_DIR := $(SHIMS)/app
COMMON  := $(SIM)/common/common.m $(SIM)/common/record.m
comma   := ,
$(OBJ)/sim/$(SIM)/%.o: CPPFLAGS += -I$(SIM)/common

# $(call sim_product,<file>,<sources>,<link flags>): links the sources into build/<file>.
define sim_product
SIM_PRODUCTS += $(BUILD)/$(1)
OBJS += $(call sim_objs,$(2))
$(BUILD)/$(1): $(call sim_objs,$(2)) $(FILES_STAMP) | $(BUILD)/$(patsubst %/,%,$(dir $(1)))
	$(if $(filter %.m,$(2)),$(SIM_LINK),$(SIM_CLANG)) $(call sim_objs,$(2)) $(3) -o $$@
	@$(SIGN) $$@
endef
# $(call shim,<name>,<sources outside its folder>,<link flags>): build/lib/<name>.dylib of all sources in shims/<name>.
shim = $(call sim_product,lib/$(1).dylib,$(wildcard $(SHIMS)/$(1)/*.m $(SHIMS)/$(1)/*.c) $(2),-dynamiclib $(3))
# A program's entitlements go in __TEXT,__entitlements, where a sim process's entitlements are read from.
entitled = -Wl,-sectcreate,__TEXT,__entitlements,$(SIM)/$(1)/Entitlements.plist

# simns: the launchd_sim stand-in (docs/simns.md), run by SkyRoom as `simns --serve`
$(OBJ)/sim/$(SIM)/simns/%.o: CFLAGS += -Wall
$(OBJ)/sim/$(SIM)/simns/%.o: CPPFLAGS += -I$(SHIMS)/template
$(eval $(call sim_product,bin/simns,$(wildcard $(SIM)/simns/*.c) $(SHIMS)/template/dyld.c $(SHIMS)/template/loading.c,-framework CoreFoundation))
# simshell: SpringBoard's numbers for the device's display (docs/scenes.md); SpringBoardUI loads only with its entitlement
$(LIB)/simshell: $(SIM)/simshell/Entitlements.plist
$(eval $(call sim_product,lib/simshell,$(SIM)/simshell/simshell.m $(SHIMS)/template/dyld.c,-framework Foundation \
  -framework CoreGraphics $(call entitled,simshell)))
# simstore: skyroom store for an app that doesn't run (docs/system.md)
$(eval $(call sim_product,lib/simstore,$(SIM)/simstore/simstore.m $(SIM)/common/store.m,-framework Foundation \
  -framework StoreKit -Wl$(comma)-needed_framework$(comma)StoreKit))
# SimFramebuffer: the fake SimFramebuffer.framework (SIMULATOR_FRAMEBUFFER_FRAMEWORK)
$(eval $(call sim_product,lib/SimFramebuffer,$(SIM)/simfb/simfb.m,-dynamiclib -framework Foundation -framework IOSurface \
  -framework CoreFoundation -framework CoreGraphics -framework Metal -install_name @rpath/SimFramebuffer.framework/SimFramebuffer))

# template.dylib, first in a launch template (docs/launch.md). Only libSystem: its constructor must run before any
# framework's
$(OBJ)/sim/$(SHIMS)/template/%.o: CFLAGS += -Wall
$(OBJ)/%/$(SHIMS)/template/dyld.o: CFLAGS += -O2   # what it puts into dyld runs millions of times in a launch
$(eval $(call sim_product,lib/template.dylib,$(SHIMS)/template/template.c $(SHIMS)/template/dyld.c,-dynamiclib))

# xpcservices.dylib, in the app and every helper it spawns, so Foundation and IOKit only
$(eval $(call shim,xpcservices,$(COMMON) $(SHIMS)/identity/identity.c,-framework Foundation -framework IOKit))

# app.dylib, the modules SkyRoom puts in the app (app.h), one folder each, which include each other's headers by folder
# ("hid/hid.h"), the script engine (src/script: "script/script.h"), the keychain (src/keychain), the log (src/log) and hot reload (src/reload). tccd's questions are answered by
# shims/tccd/server.m. The private frameworks' symbols (FrontBoardServices, GraphicsServices,
# BackBoardServices...) are looked up at load.
$(OBJ)/sim/$(APP_DIR)/%.o: CPPFLAGS += -I$(APP_DIR) -Isrc -I$(SHIMS)/tccd
$(eval $(call shim,app,$(wildcard $(APP_DIR)/*/*.m) $(SCRIPT_SRC) $(KEYCHAIN_SRC) $(LOG_SRC) $(RELOAD_SRC) $(SHIMS)/tccd/server.m $(COMMON) $(addprefix $(SIM)/common/,types.m store.m groups.c),\
  -framework Foundation -framework UIKit -framework QuartzCore -framework CoreGraphics -framework IOKit \
  -framework UniformTypeIdentifiers -framework Security -framework Metal -framework AudioToolbox -framework CoreAudio \
  -framework IOSurface -framework CoreMedia -framework CoreVideo -framework ImageIO -lMobileGestalt \
  -Wl$(comma)-undefined$(comma)dynamic_lookup -Wl$(comma)-w))

# determinism.dylib, in apps launched with a clock or a random seed of their own (docs/determinism.md)
$(eval $(call shim,determinism,,-framework Foundation -framework Metal -framework Security))

# camera.dylib, AVFoundation capture and UIImagePickerController(.camera), which app.dylib's camera module loads into the
# app and its WebKit extensions once AVFCapture is loaded (app/camera/cameraapi.h). Vision is looked up when a metadata
# output first scans, not linked.
$(OBJ)/sim/$(SHIMS)/camera/%.o: CPPFLAGS += -I$(APP_DIR) -I$(SHIMS)/tccd
$(eval $(call shim,camera,,-framework Foundation -framework UIKit -framework AVFoundation -framework QuartzCore \
  -framework CoreGraphics -framework CoreMedia -framework CoreVideo -framework ImageIO -framework IOSurface \
  -framework AudioToolbox -framework Accelerate))

# widgets.dylib, in the widget extensions that app.dylib spawns to draw their widgets (docs/system.md). Its Swift is
# compiled against the SDK's interface of WidgetKit with what it lacks added (WidgetKit.swiftinterface).
WIDGETS_DIR := $(SHIMS)/widgets
WIDGETS_OBJ := $(call sim_objs,$(WIDGETS_DIR)/bootstrap.m $(COMMON))
WIDGETS_KIT := $(GEN)/widgets/WidgetKit.swiftmodule/arm64-apple-ios-simulator.swiftinterface
WIDGETS_SDK_KIT = $(shell xcrun -sdk iphonesimulator --show-sdk-path)/System/Library/Frameworks/WidgetKit.framework/Modules/WidgetKit.swiftmodule
$(WIDGETS_KIT): $(WIDGETS_DIR)/WidgetKit.swiftinterface
	@mkdir -p $(@D)
	@cat $(WIDGETS_SDK_KIT)/$(@F) $< > $@
$(LIB)/widgets.dylib: $(WIDGETS_DIR)/widgets.swift $(WIDGETS_KIT) $(wildcard $(WIDGETS_DIR)/include/*) $(WIDGETS_OBJ) | $(LIB)
	$(SIMSWIFT) -swift-version 5 -O -parse-as-library -emit-library -module-name SkyRoomWidgets -I $(GEN)/widgets -I $(WIDGETS_DIR)/include \
	  $< $(WIDGETS_OBJ) -framework ExtensionFoundation \
	  -Xlinker -U -Xlinker '_OBJC_CLASS_$$_CHSWidgetMetrics' -o $@
	@$(SIGN) $@
SIM_PRODUCTS += $(LIB)/widgets.dylib
OBJS += $(WIDGETS_OBJ)

# xctest.dylib, in the processes `skyroom test` runs tests in (docs/xctest.md)
$(eval $(call shim,xctest,,-framework Foundation -framework UniformTypeIdentifiers -framework CoreGraphics -framework ImageIO -framework UIKit))

# In daemons (SIMNS_DAEMON_INSERT):
# all of them, which would read the Mac's identifiers
$(eval $(call shim,identity,,-framework CoreFoundation -framework IOKit))
# containermanagerd, which would delete apps' data containers as orphans when it starts
$(eval $(call shim,containermanagerd,,-framework Foundation))
# cfprefsd, where a profile has the preferences of its app groups
$(eval $(call shim,cfprefsd,$(SIM)/common/groups.c,))
# locationd: what it would ask LaunchServices and SpringBoard
$(eval $(call shim,locationd,$(SIM)/common/record.m,-framework Foundation))
# lsd: a database of the runtime's apps that is made once for the Mac
$(eval $(call shim,lsd,,-framework Foundation))
# storekitd: the apps' records in LaunchServices
$(eval $(call shim,storekitd,$(COMMON),-framework Foundation -lsqlite3))
# runningboardd, beside an app's SpringBoard (docs/springboard.md)
$(eval $(call shim,runningboardd,$(COMMON),-framework Foundation))
# linkd, beside an app's SpringBoard: an index of only that app
$(eval $(call shim,linkd,,-framework Foundation))
# sharingd, which would look for extensions without an end
$(eval $(call shim,sharingd,,-framework Foundation))
# contactsd, calaccessd and others (simns/daemons.h): what they would ask tccd
$(eval $(call shim,tccd,$(COMMON) $(SIM)/common/types.m,-framework Foundation -framework UniformTypeIdentifiers -framework MobileCoreServices))
# webinspectord: the socket launchd_sim would give it
$(eval $(call shim,webinspectord,,-framework Foundation))

SIMLIBS := $(filter $(LIB)/%,$(SIM_PRODUCTS))
