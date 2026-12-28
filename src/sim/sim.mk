# src/sim/sim.mk — the sim side: what SimRun puts in Simulator processes, built for the iOS Simulator into build/bin and
# build/lib, and again marked for the watchOS Simulator into build/lib/watchos.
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
$(BUILD)/$(1): $(call sim_objs,$(2)) | $(BUILD)/$(patsubst %/,%,$(dir $(1)))
	$(if $(filter %.m,$(2)),$(SIM_LINK),$(SIM_CLANG)) $(call sim_objs,$(2)) $(3) -o $$@
	@$(SIGN) $$@ 2>/dev/null
endef
# $(call shim,<name>,<sources outside its folder>,<link flags>): build/lib/<name>.dylib of all sources in shims/<name>.
shim = $(call sim_product,lib/$(1).dylib,$(wildcard $(SHIMS)/$(1)/*.m $(SHIMS)/$(1)/*.c) $(2),-dynamiclib $(3))
# A program's entitlements go in __TEXT,__entitlements, where a sim process's entitlements are read from.
entitled = -Wl,-sectcreate,__TEXT,__entitlements,$(SIM)/$(1)/Entitlements.plist

# simns: the launchd_sim stand-in (docs/simns.md), run by SimRun as `simns --serve`
$(OBJ)/sim/$(SIM)/simns/%.o: CFLAGS += -Wall
$(OBJ)/sim/$(SIM)/simns/%.o: CPPFLAGS += -I$(SHIMS)/template
$(eval $(call sim_product,bin/simns,$(SIM)/simns/simns.c $(SHIMS)/template/dyld.c $(SHIMS)/template/loading.c,-framework CoreFoundation))
# simpair: pairs the iPhone and the Apple Watch (docs/pairing.md)
$(LIB)/simpair: $(SIM)/simpair/Entitlements.plist
$(eval $(call sim_product,lib/simpair,$(SIM)/simpair/simpair.m,-framework Foundation $(call entitled,simpair)))
# simshell: SpringBoard's numbers for the device's display (docs/scenes.md); SpringBoardUI loads only with its entitlement
$(LIB)/simshell: $(SIM)/simshell/Entitlements.plist
$(eval $(call sim_product,lib/simshell,$(SIM)/simshell/simshell.m $(SHIMS)/template/dyld.c,-framework Foundation \
  -framework CoreGraphics $(call entitled,simshell)))
# simstore: simrun store for an app that doesn't run (docs/system.md)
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

# xpcservices.dylib, in the app and every helper it spawns, so Foundation only
$(eval $(call shim,xpcservices,$(COMMON),-framework Foundation))

# app.dylib, the modules SimRun puts in the app (app.h), one folder each, which include each other's headers by folder
# ("hid/hid.h"); script/'s JS modules (js/*.js) are embedded as C arrays (xxd -i: core.js -> core_js[]). tccd's questions
# are answered by shims/tccd/server.m. The private frameworks' symbols (FrontBoardServices, GraphicsServices,
# BackBoardServices...) are looked up at load.
$(OBJ)/sim/$(APP_DIR)/%.o: CPPFLAGS += -I$(APP_DIR) -I$(SHIMS)/tccd -I$(GEN)
$(GEN)/script_js.h: $(wildcard $(APP_DIR)/script/js/*.js)
	@mkdir -p $(@D)
	@(cd $(APP_DIR)/script/js && for f in *.js; do xxd -i $$f; done) > $@.tmp && mv $@.tmp $@
$(OBJ)/sim/$(APP_DIR)/script/context.o: $(GEN)/script_js.h
$(eval $(call shim,app,$(wildcard $(APP_DIR)/*/*.m) $(SHIMS)/tccd/server.m $(COMMON) $(addprefix $(SIM)/common/,types.m store.m groups.c),\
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
	$(SIMSWIFT) -swift-version 5 -O -parse-as-library -emit-library -module-name SimRunWidgets -I $(GEN)/widgets -I $(WIDGETS_DIR)/include \
	  $< $(WIDGETS_OBJ) -framework ExtensionFoundation \
	  -Xlinker -U -Xlinker '_OBJC_CLASS_$$_CHSWidgetMetrics' -o $@
	@$(SIGN) $@ 2>/dev/null
SIM_PRODUCTS += $(LIB)/widgets.dylib
OBJS += $(WIDGETS_OBJ)

# xctest.dylib, in the processes `simrun test` runs tests in (docs/xctest.md)
$(eval $(call shim,xctest,,-framework Foundation -framework UniformTypeIdentifiers -framework CoreGraphics -framework ImageIO -framework UIKit))

# In daemons (SIMNS_DAEMON_INSERT):
# wcd, the WatchConnectivity daemon: what it would ask LaunchServices, AppConduit and Carousel
$(eval $(call shim,wcd,,-framework Foundation))
# containermanagerd, which would delete apps' data containers as orphans when it starts
$(eval $(call shim,containermanagerd,,-framework Foundation))
# cfprefsd, where a profile has the preferences of its app groups
$(eval $(call shim,cfprefsd,$(SIM)/common/groups.c,))
# locationd: what it would ask LaunchServices and SpringBoard
$(eval $(call shim,locationd,,-framework Foundation))
# lsd: a database of the runtime's apps that is made once for the Mac
$(eval $(call shim,lsd,,-framework Foundation))
# storekitd: the apps' records in LaunchServices
$(eval $(call shim,storekitd,$(COMMON),-framework Foundation -lsqlite3))
# runningboardd, beside an app's SpringBoard (docs/springboard.md)
$(eval $(call shim,runningboardd,$(COMMON),-framework Foundation))
# sharingd, which would look for extensions without an end
$(eval $(call shim,sharingd,,-framework Foundation))
# contactsd and assetsd: what they would ask tccd
$(eval $(call shim,tccd,$(COMMON) $(SIM)/common/types.m,-framework Foundation -framework UniformTypeIdentifiers))
# webinspectord: the socket launchd_sim would give it
$(eval $(call shim,webinspectord,,-framework Foundation))

SIMLIBS := $(filter $(LIB)/%,$(SIM_PRODUCTS))

IOS_ONLY  := camera.dylib lsd.dylib runningboardd.dylib sharingd.dylib simshell webinspectord.dylib widgets.dylib xctest.dylib
WATCHLIB  := $(LIB)/watchos
WATCHLIBS := $(WATCHLIB)/simns $(patsubst $(LIB)/%,$(WATCHLIB)/%,$(filter-out $(addprefix $(LIB)/,$(IOS_ONLY)),$(SIMLIBS)))
# watchOS: the same simns and libraries, marked for the watchOS Simulator (LC_BUILD_VERSION), which is all that tells
# them apart. dyld_sim skips an inserted library of another platform without a word, and the watchOS SDK can't build
# them (it has no IOSurface, and marks mach_msg, posix_spawn and UIKit unavailable); what they call exists in the
# watchOS runtime too. In the app, SRIsWatch() says which platform it is in.
WATCH_SDK := $(or $(shell xcrun -sdk watchsimulator --show-sdk-version 2>/dev/null),10.0)
define watchos_copy
	@cp $< $@.tmp && codesign --remove-signature $@.tmp
	xcrun vtool -set-build-version watchossim 10.0 $(WATCH_SDK) -replace -output $@ $@.tmp
	@rm $@.tmp && $(SIGN) $@ 2>/dev/null
endef
$(WATCHLIB):
	@mkdir -p $@
$(WATCHLIB)/simns: $(BIN)/simns | $(WATCHLIB)
	$(watchos_copy)
$(WATCHLIB)/%: $(LIB)/% | $(WATCHLIB)
	$(watchos_copy)
