# src/sim/sim.mk — the sim side: what SimRun puts in Simulator processes, built for the iOS Simulator into build/bin and
# build/lib, and again marked for the watchOS Simulator into build/lib/watchos.
#
# src/sim: one folder per build target, named after it (simfb builds SimFramebuffer); shims/ groups the dylibs that are
# inserted into sim processes, its folders following the same rule. common/ is no target: what the sim libraries share
# (common.h), compiled once and linked into each one that uses it.
SIM   := src/sim
SHIMS := $(SIM)/shims
SIMLIBS := $(LIB)/template.dylib $(LIB)/xpcservices.dylib $(LIB)/app.dylib $(LIB)/camera.dylib $(LIB)/SimFramebuffer $(LIB)/simpair $(LIB)/simshell $(LIB)/simstore $(LIB)/wcd.dylib \
           $(LIB)/cfprefsd.dylib $(LIB)/containermanagerd.dylib $(LIB)/determinism.dylib $(LIB)/locationd.dylib $(LIB)/lsd.dylib $(LIB)/storekitd.dylib \
           $(LIB)/runningboardd.dylib $(LIB)/sharingd.dylib $(LIB)/tccd.dylib $(LIB)/webinspectord.dylib $(LIB)/widgets.dylib $(LIB)/xctest.dylib
IOS_ONLY_LIBS := $(LIB)/camera.dylib $(LIB)/lsd.dylib $(LIB)/runningboardd.dylib $(LIB)/sharingd.dylib $(LIB)/simshell $(LIB)/webinspectord.dylib $(LIB)/widgets.dylib $(LIB)/xctest.dylib
WATCHLIB  := $(LIB)/watchos
WATCHLIBS := $(WATCHLIB)/simns $(patsubst $(LIB)/%,$(WATCHLIB)/%,$(filter-out $(IOS_ONLY_LIBS),$(SIMLIBS)))

COMMON_OBJ := $(call sim_objs,$(SIM)/common/common.m $(SIM)/common/record.m)
TYPES_OBJ  := $(call sim_objs,$(SIM)/common/types.m)
STORE_OBJ  := $(call sim_objs,$(SIM)/common/store.m)
GROUPS_OBJ := $(call sim_objs,$(SIM)/common/groups.c)
$(OBJ)/sim/$(SIM)/common/%.o $(OBJ)/sim/$(SIM)/simstore/%.o $(OBJ)/sim/$(SHIMS)/xpcservices/%.o: CPPFLAGS += -I$(SIM)/common

# simns: the launchd_sim stand-in (docs/simns.md), run by SimRun as `simns --serve`
SIMNS_OBJ := $(call sim_objs,$(SIM)/simns/simns.c $(SHIMS)/template/dyld.c $(SHIMS)/template/loading.c)
$(OBJ)/sim/$(SIM)/simns/%.o: CFLAGS += -Wall
$(OBJ)/sim/$(SIM)/simns/%.o: CPPFLAGS += -I$(SHIMS)/template
$(BIN)/simns: $(SIMNS_OBJ) | $(BIN)
	$(SIM_CLANG) $^ -framework CoreFoundation -o $@
	@$(SIGN) $@ 2>/dev/null

# simpair: pairs the iPhone and the Apple Watch (docs/pairing.md); its entitlement goes in __TEXT,__entitlements,
# where a sim process's entitlements are read from
SIMPAIR_OBJ := $(call sim_objs,$(SIM)/simpair/simpair.m)
$(LIB)/simpair: $(SIMPAIR_OBJ) $(SIM)/simpair/Entitlements.plist | $(LIB)
	$(SIM_LINK) $(SIMPAIR_OBJ) -framework Foundation -Wl,-sectcreate,__TEXT,__entitlements,$(SIM)/simpair/Entitlements.plist -o $@
	@$(SIGN) $@ 2>/dev/null

# simshell: SpringBoard's numbers for the device's display (docs/scenes.md); SpringBoardUI loads only with its entitlement
SIMSHELL_OBJ := $(call sim_objs,$(SIM)/simshell/simshell.m $(SIM)/shims/template/dyld.c)
$(LIB)/simshell: $(SIMSHELL_OBJ) $(SIM)/simshell/Entitlements.plist | $(LIB)
	$(SIM_LINK) $(SIMSHELL_OBJ) -framework Foundation -framework CoreGraphics \
	  -Wl,-sectcreate,__TEXT,__entitlements,$(SIM)/simshell/Entitlements.plist -o $@
	@$(SIGN) $@ 2>/dev/null

# simstore: simrun store for an app that doesn't run (docs/system.md)
SIMSTORE_OBJ := $(call sim_objs,$(SIM)/simstore/simstore.m)
$(LIB)/simstore: $(SIMSTORE_OBJ) $(STORE_OBJ) | $(LIB)
	$(SIM_LINK) $^ -framework Foundation -framework StoreKit -Wl,-needed_framework,StoreKit -o $@
	@$(SIGN) $@ 2>/dev/null

# SimFramebuffer: the fake SimFramebuffer.framework (SIMULATOR_FRAMEBUFFER_FRAMEWORK)
SIMFB_OBJ := $(call sim_objs,$(SIM)/simfb/simfb.m)
$(LIB)/SimFramebuffer: $(SIMFB_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -framework IOSurface -framework CoreFoundation -framework CoreGraphics -framework Metal \
	  -install_name @rpath/SimFramebuffer.framework/SimFramebuffer -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/template: template.dylib, first in a launch template (docs/launch.md). Only libSystem: its constructor must run
# before any framework's
TEMPLATE_OBJ := $(call sim_objs,$(SHIMS)/template/template.c $(SHIMS)/template/dyld.c)
$(OBJ)/sim/$(SHIMS)/template/%.o: CFLAGS += -Wall
$(OBJ)/%/$(SHIMS)/template/dyld.o: CFLAGS += -O2   # what it puts into dyld runs millions of times in a launch
$(LIB)/template.dylib: $(TEMPLATE_OBJ) | $(LIB)
	$(SIM_CLANG) -dynamiclib $^ -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/xpcservices: xpcservices.dylib, in the app and every helper it spawns, so Foundation only
XPCSERVICES_OBJ := $(call sim_objs,$(SHIMS)/xpcservices/xpcservices.m)
$(LIB)/xpcservices.dylib: $(XPCSERVICES_OBJ) $(COMMON_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/app: app.dylib, the modules SimRun puts in the app (app.h), one folder each, which include each other's headers
# by folder ("hid/hid.h"); script/'s JS modules (js/*.js) are embedded as C arrays (xxd -i: core.js -> core_js[]).
# tccd's questions are answered by shims/tccd/server.m. The private frameworks' symbols
# (FrontBoardServices, GraphicsServices, BackBoardServices...) are looked up at load.
APP_DIR := $(SHIMS)/app
APP_MODULES := accessibility locale settings container watch render system scenes statusbar keyboard hid textinput pboard drag docpicker keychain http webkit mps script tcc audio camera motion reload swift springboard
APP_OBJ := $(call sim_objs,$(APP_DIR)/app.m $(foreach m,$(APP_MODULES),$(wildcard $(APP_DIR)/$(m)/*.m)))
TCC_SERVER_OBJ := $(call sim_objs,$(SHIMS)/tccd/server.m)
$(OBJ)/sim/$(APP_DIR)/%.o: CPPFLAGS += -I$(SIM)/common -I$(APP_DIR) -I$(SHIMS)/tccd -I$(GEN)
$(GEN)/script_js.h: $(wildcard $(APP_DIR)/script/js/*.js)
	@mkdir -p $(@D)
	@(cd $(APP_DIR)/script/js && for f in *.js; do xxd -i $$f; done) > $@.tmp && mv $@.tmp $@
$(OBJ)/sim/$(APP_DIR)/script/context.o: $(GEN)/script_js.h
$(LIB)/app.dylib: $(APP_OBJ) $(TCC_SERVER_OBJ) $(COMMON_OBJ) $(TYPES_OBJ) $(STORE_OBJ) $(GROUPS_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation \
	  -framework UIKit -framework QuartzCore -framework CoreGraphics -framework IOKit -framework UniformTypeIdentifiers \
	  -framework Security -framework Metal -framework AudioToolbox -framework CoreAudio \
	  -framework IOSurface -framework CoreMedia -framework CoreVideo -framework ImageIO -lMobileGestalt \
	  -Wl,-undefined,dynamic_lookup -Wl,-w -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/determinism: determinism.dylib, in apps launched with a clock or a random seed of their own (docs/determinism.md)
DETERMINISM_OBJ := $(call sim_objs,$(wildcard $(SHIMS)/determinism/*.m))
$(LIB)/determinism.dylib: $(DETERMINISM_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -framework Metal -framework Security -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/camera: camera.dylib, AVFoundation capture and UIImagePickerController(.camera), which app.dylib's camera module
# loads into the app and its WebKit extensions once AVFCapture is loaded (app/camera/cameraapi.h). iOS only: no watchOS
# copy. Vision is looked up when a metadata output first scans, not linked.
CAMERA_OBJ := $(call sim_objs,$(wildcard $(SHIMS)/camera/*.m))
$(OBJ)/sim/$(SHIMS)/camera/%.o: CPPFLAGS += -I$(SIM)/common -I$(APP_DIR) -I$(SHIMS)/tccd
$(LIB)/camera.dylib: $(CAMERA_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -framework UIKit -framework AVFoundation -framework QuartzCore \
	  -framework CoreGraphics -framework CoreMedia -framework CoreVideo -framework ImageIO -framework IOSurface \
	  -framework AudioToolbox -framework Accelerate -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/widgets: widgets.dylib, in the widget extensions that app.dylib spawns to draw their widgets (docs/system.md). Its
# Swift is compiled against the SDK's interface of WidgetKit with what it lacks added (WidgetKit.swiftinterface). iOS only.
WIDGETS_DIR := $(SHIMS)/widgets
WIDGETS_OBJ := $(call sim_objs,$(WIDGETS_DIR)/bootstrap.m)
WIDGETS_KIT := $(GEN)/widgets/WidgetKit.swiftmodule/arm64-apple-ios-simulator.swiftinterface
WIDGETS_SDK_KIT = $(shell xcrun -sdk iphonesimulator --show-sdk-path)/System/Library/Frameworks/WidgetKit.framework/Modules/WidgetKit.swiftmodule
$(OBJ)/sim/$(WIDGETS_DIR)/%.o: CPPFLAGS += -I$(SIM)/common
$(WIDGETS_KIT): $(WIDGETS_DIR)/WidgetKit.swiftinterface
	@mkdir -p $(@D)
	@cat $(WIDGETS_SDK_KIT)/$(@F) $< > $@
$(LIB)/widgets.dylib: $(WIDGETS_DIR)/widgets.swift $(WIDGETS_KIT) $(wildcard $(WIDGETS_DIR)/include/*) $(WIDGETS_OBJ) $(COMMON_OBJ) | $(LIB)
	$(SIMSWIFT) -swift-version 5 -O -parse-as-library -emit-library -module-name SimRunWidgets -I $(GEN)/widgets -I $(WIDGETS_DIR)/include \
	  $< $(WIDGETS_OBJ) $(COMMON_OBJ) -framework ExtensionFoundation \
	  -Xlinker -U -Xlinker '_OBJC_CLASS_$$_CHSWidgetMetrics' -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/wcd: wcd.dylib, in wcd, the WatchConnectivity daemon (SIMNS_DAEMON_INSERT), what it would ask LaunchServices,
# AppConduit and Carousel
WCD_OBJ := $(call sim_objs,$(SHIMS)/wcd/wcd.m)
$(LIB)/wcd.dylib: $(WCD_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/xctest: xctest.dylib, in the processes `simrun test` runs tests in (docs/xctest.md)
XCTEST_OBJ := $(call sim_objs,$(wildcard $(SHIMS)/xctest/*.m))
$(OBJ)/sim/$(SHIMS)/xctest/%.o: CPPFLAGS += -I$(SIM)/common
$(LIB)/xctest.dylib: $(XCTEST_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -framework UniformTypeIdentifiers -framework CoreGraphics -framework ImageIO -framework UIKit -o $@
	@$(SIGN) $@

# shims/containermanagerd: containermanagerd.dylib, in containermanagerd (SIMNS_DAEMON_INSERT), which would delete
# apps' data containers as orphans when it starts
CONTAINERMANAGERD_OBJ := $(call sim_objs,$(SHIMS)/containermanagerd/containermanagerd.m)
$(LIB)/containermanagerd.dylib: $(CONTAINERMANAGERD_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/cfprefsd: cfprefsd.dylib, in cfprefsd (SIMNS_DAEMON_INSERT), where a profile has the preferences of its app groups
CFPREFSD_OBJ := $(call sim_objs,$(SHIMS)/cfprefsd/cfprefsd.c)
$(OBJ)/sim/$(SHIMS)/cfprefsd/%.o: CPPFLAGS += -I$(SIM)/common
$(LIB)/cfprefsd.dylib: $(CFPREFSD_OBJ) $(GROUPS_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/locationd: locationd.dylib, in locationd (SIMNS_DAEMON_INSERT), what it would ask LaunchServices and SpringBoard
LOCATIOND_OBJ := $(call sim_objs,$(SHIMS)/locationd/locationd.m)
$(LIB)/locationd.dylib: $(LOCATIOND_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/lsd: lsd.dylib, in lsd (SIMNS_DAEMON_INSERT), a database of the runtime's apps that is made once for the Mac
LSD_OBJ := $(call sim_objs,$(SHIMS)/lsd/lsd.m)
$(LIB)/lsd.dylib: $(LSD_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/storekitd: storekitd.dylib, in storekitd (SIMNS_DAEMON_INSERT), the apps' records in LaunchServices
STOREKITD_OBJ := $(call sim_objs,$(SHIMS)/storekitd/storekitd.m)
$(OBJ)/sim/$(SHIMS)/storekitd/%.o: CPPFLAGS += -I$(SIM)/common
$(LIB)/storekitd.dylib: $(STOREKITD_OBJ) $(COMMON_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -lsqlite3 -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/runningboardd: runningboardd.dylib, in the runningboardd beside an app's SpringBoard (docs/springboard.md)
RUNNINGBOARDD_OBJ := $(call sim_objs,$(SHIMS)/runningboardd/runningboardd.m)
$(OBJ)/sim/$(SHIMS)/runningboardd/%.o: CPPFLAGS += -I$(SIM)/common
$(LIB)/runningboardd.dylib: $(RUNNINGBOARDD_OBJ) $(COMMON_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/sharingd: sharingd.dylib, in sharingd (SIMNS_DAEMON_INSERT), which would look for extensions without an end
SHARINGD_OBJ := $(call sim_objs,$(SHIMS)/sharingd/sharingd.m)
$(LIB)/sharingd.dylib: $(SHARINGD_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/tccd: tccd.dylib, in contactsd and assetsd (SIMNS_DAEMON_INSERT), what they would ask tccd
TCCD_OBJ := $(call sim_objs,$(SHIMS)/tccd/tccd.m) $(TCC_SERVER_OBJ)
$(OBJ)/sim/$(SHIMS)/tccd/%.o: CPPFLAGS += -I$(SIM)/common
$(LIB)/tccd.dylib: $(TCCD_OBJ) $(COMMON_OBJ) $(TYPES_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -framework UniformTypeIdentifiers -o $@
	@$(SIGN) $@ 2>/dev/null

# shims/webinspectord: webinspectord.dylib, in webinspectord (SIMNS_DAEMON_INSERT), the socket launchd_sim would give it
WEBINSPECTORD_OBJ := $(call sim_objs,$(SHIMS)/webinspectord/webinspectord.m)
$(LIB)/webinspectord.dylib: $(WEBINSPECTORD_OBJ) | $(LIB)
	$(SIM_LINK) -dynamiclib $^ -framework Foundation -o $@
	@$(SIGN) $@ 2>/dev/null

OBJS += $(COMMON_OBJ) $(TYPES_OBJ) $(SIMNS_OBJ) $(SIMPAIR_OBJ) $(SIMFB_OBJ) $(TEMPLATE_OBJ) $(XPCSERVICES_OBJ) $(APP_OBJ) $(CAMERA_OBJ) $(WCD_OBJ) \
        $(CONTAINERMANAGERD_OBJ) $(DETERMINISM_OBJ) $(LOCATIOND_OBJ) $(LSD_OBJ) $(STOREKITD_OBJ) $(TCCD_OBJ) $(WEBINSPECTORD_OBJ) $(WIDGETS_OBJ) $(XCTEST_OBJ)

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
