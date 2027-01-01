# tests/tests.mk — test apps (build/apps) and test programs (build/tests). What each app is made of stands in its folder, and the
# rules of the test bundles (build/xctest) in tests/xctest/xctest.mk.

# ---------------------------------------------------------------- test apps
# A test app <Name>: build/apps/<Name>.app with the executable <Name>, built from <Name>_SRC by <Name>_CC with
# <Name>_FLAGS (and <Name>_DEPS, if those name files), <Name>_DIR/Info.plist, the extensions <Name>_PLUGINS in PlugIns/, and
# <Name>_RESOURCES; signed. The app.mk in the folder of an app says what these are.
IOS_SWIFT   = xcrun -sdk iphonesimulator swiftc -target arm64-apple-ios$(1)-simulator -parse-as-library
define test_app
TEST_APPS += $(APPS)/$(1).app
$(APPS)/$(1).app: $$($(1)_SRC) $$($(1)_DIR)/app.mk $$($(1)_DIR)/Info.plist $$($(1)_DEPS) $$($(1)_PLUGINS) $$($(1)_RESOURCES) | $(APPS)
	@rm -rf $$@ && mkdir -p $$@ && cp $$($(1)_DIR)/Info.plist $$@/
	$$(if $$($(1)_PLUGINS),@mkdir -p $$@/PlugIns && cp -R $$($(1)_PLUGINS) $$@/PlugIns/)
	$$(if $$($(1)_RESOURCES),@cp -R $$($(1)_RESOURCES) $$@/)
	$$($(1)_CC) $$($(1)_SRC) $$($(1)_FLAGS) -o $$@/$(1) || { rm -rf $$@; exit 1; }
	@$$(SIGN) $$@
endef
# What Xcode extracts of the App Intents of an app or its extension: the constant values of its types, as the compiler knows
# them. $(1) is the module, $(2) its compiler and $(3) its sources.
INTENT_PROTOCOLS := tests/apps/systemtest/IntentProtocols.json
define extract_intents
	@mkdir -p $(@D) && printf '%s\n' $(abspath $(3)) > $(@D)/sources && echo $(abspath $(@D))/values > $(@D)/list
	$(2) -wmo -module-name $(1) -emit-module -o $(@D)/$(1).swiftmodule -emit-const-values-path $(@D)/values \
	  -Xfrontend -const-gather-protocols-file -Xfrontend $(INTENT_PROTOCOLS) $(3)
	xcrun appintentsmetadataprocessor --force --quiet-warnings --output $(@D) --module-name $(1) --platform-family iOS \
	  --deployment-target 17.0 --target-triple arm64-apple-ios17.0-simulator --sdk-root $$(xcrun -sdk iphonesimulator --show-sdk-path) \
	  --toolchain-dir $$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain --xcode-version $$(xcodebuild -version | sed -n 's/Build version //p') \
	  --source-file-list $(@D)/sources --swift-const-vals-list $(@D)/list
	@touch $@
endef
include $(wildcard tests/apps/*/app.mk)
include tests/xctest/xctest.mk

# ---------------------------------------------------------------- test programs
# A test program <name>: build/tests/<name> from <name>_SRC, linked with <name>_FLAGS; signed.
define test_program
$(TBIN)/$(1): $$($(1)_SRC) | $(TBIN)
	$$(SIMCC) $$< $$($(1)_FLAGS) -o $$@
	@$$(SIGN) $$@
endef

nettest_SRC    := tests/net/nettest.m
nettest_FLAGS  := -framework Foundation
nwtest_SRC     := tests/net/nwtest.m
nwtest_FLAGS   := -framework Foundation -framework Network
pbtest_SRC     := tests/pboard/pbtest.m
pbtest_FLAGS   := -framework UIKit
kctest_SRC     := tests/keychain/kctest.m
kctest_FLAGS   := -framework Foundation -framework Security
loctest_SRC    := tests/locale/loctest.m
loctest_FLAGS  := -framework Foundation -framework CoreText
audiotest_SRC  := tests/audio/audiotest.m
audiotest_FLAGS := -framework Foundation -framework AVFoundation -framework AudioToolbox -framework CoreMedia
motiontest_SRC := tests/motion/motiontest.m
motiontest_FLAGS := -framework Foundation -framework CoreMotion
# turns a Simulator (tests/fidelity/compare.sh)
turn_SRC       := tests/fidelity/turn.m
turn_FLAGS     := -framework Foundation
cameratest_SRC := tests/camera/cameratest.m
cameratest_FLAGS := -framework UIKit -framework CoreGraphics -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework CoreImage -framework AudioToolbox -lMobileGestalt

containertest_SRC := tests/containers/containertest.m
containertest_FLAGS := -framework Foundation -Wl,-sectcreate,__TEXT,__entitlements,tests/containers/Entitlements.plist
entitled_SRC   := tests/permissions/entitled.m
entitled_FLAGS := -framework Foundation -framework Contacts -framework Photos -Wl,-sectcreate,__TEXT,__entitlements,tests/permissions/Entitlements.plist
latehealth_SRC := tests/health/latehealth.m
latehealth_FLAGS := -framework Foundation

crashtest_SRC  := tests/crash/crashtest.m
crashtest_FLAGS := -framework Foundation
filetest_SRC   := tests/isolation/filetest.m
filetest_FLAGS := -framework Foundation
oslogtest_SRC  := tests/oslog/oslogtest.m
oslogtest_FLAGS := -framework Foundation
relaunch_SRC   := tests/daemons/relaunch.c
identity_SRC   := tests/identity/identity.m
identity_FLAGS := -framework Foundation -framework IOKit

TEST_PROGRAM_NAMES := entitled latehealth nettest nwtest pbtest kctest loctest motiontest cameratest containertest crashtest filetest oslogtest relaunch identity
$(foreach p,$(TEST_PROGRAM_NAMES) audiotest turn,$(eval $(call test_program,$(p))))

# hubtest: the overview and the menu bar item offscreen (tests/hub/hubtest.m); windowtest: a run's window without showing it
# (tests/window/windowtest.m); launchestest: where runs stand, without an app (tests/launches/launchestest.m)
OFFSCREEN_OBJ := $(filter-out %/main.o,$(sort $(SKYROOMD_OBJ) $(INTERFACE_OBJ)))
$(TBIN)/hubtest: tests/hub/hubtest.m
$(TBIN)/windowtest: tests/window/windowtest.m
$(TBIN)/launchestest: tests/launches/launchestest.m
$(TBIN)/hubtest $(TBIN)/windowtest $(TBIN)/launchestest: $(OFFSCREEN_OBJ) $(FILES_STAMP) | $(TBIN)
	$(MACCC) -Isrc/host/skyroomd/hub -Isrc/host/skyroomd -Isrc/host $(filter tests/%,$^) $(OFFSCREEN_OBJ) $(SKYROOMD_LINK) $(SWIFT_LINK) -o $@
# pagetest: what the window with all runs shows, without it (tests/hub/pagetest.swift); runtest: the Run sheet and Run App…
# (tests/run/runtest.swift). They are compiled into the interface's module
$(TBIN)/pagetest: tests/hub/pagetest.swift tests/hub/pagetest.h
$(TBIN)/runtest: tests/run/runtest.swift
$(TBIN)/pagetest $(TBIN)/runtest: $(SWIFT_SRC) $(OFFSCREEN_OBJ) $(FILES_STAMP) tests/tests.mk | $(TBIN)
	$(MACSWIFT) $(SWIFTFLAGS) -module-name SkyRoom -parse-as-library -wmo -emit-object $(filter %.swift,$^) -Iinclude -I$(SKYROOMD) -Isrc/host \
	  -import-objc-header $(or $(filter tests/%.h,$^),$(SKYROOMD)/interface/swift.h) -o $@.o
	$(MAC_LINK) $@.o $(filter-out $(SWIFT_OBJ),$(OFFSCREEN_OBJ)) $(SKYROOMD_LINK) $(SWIFT_LINK) -o $@
# SpawnLoadingFast with a simbox that is slow. macOS lets others suspend only a program that may be debugged
$(TBIN)/spawntest: tests/launch/spawntest.c $(call mac_objs,src/sim/shims/template/loading.c src/sim/shims/template/dyld.c) | $(TBIN)
	$(MACCC) -Wall -Isrc/sim/shims/template $^ -o $@
	@$(SIGN) --entitlements tests/launch/spawntest.entitlements $@
$(TBIN)/debugger: tests/launch/debugger.c tests/launch/debugger.entitlements | $(TBIN)
	$(MACCC) -Wall $< -o $@
	@$(SIGN) --entitlements tests/launch/debugger.entitlements $@
$(TBIN)/oldserver: tests/cli/oldserver.m | $(TBIN)
	$(MACCC) $< -framework Foundation -o $@

$(TBIN)/identity-mac: tests/identity/identity.m | $(TBIN)
	$(MACCC) $< -framework Foundation -framework IOKit -o $@

$(TBIN)/hosttest: tests/pboard/hosttest.m src/host/skyroomd/sim2host/pasteboardhost.m src/host/skyroomd/sim2host/pasteboardhost.h include/pboard.h | $(TBIN)
	$(MACCC) -Isrc/host/skyroomd $(filter %.m,$^) -framework AppKit -o $@

$(TBIN)/macwatch: tests/mac/macwatch.m | $(TBIN)
	$(MACCC) $< -framework AppKit -framework Carbon -o $@

$(TBIN)/userdrag: tests/mac/userdrag.m | $(TBIN)
	$(MACCC) $< -framework AppKit -o $@

$(TBIN)/asleep.dylib: tests/mac/asleep.m | $(TBIN)
	$(MACCC) -dynamiclib $< -framework CoreGraphics -o $@
	@$(SIGN) $@

# tests/launch/bench.py's timeline, inserted into the app it measures
$(TBIN)/probe.dylib: tests/launch/probe.m | $(TBIN)
	$(SIMCC) -dynamiclib $< -framework UIKit -framework QuartzCore -o $@
	@$(SIGN) $@

# the methods that a system lacks, as SkyRoom's own libraries find them (tests/launch/misfit.m)
$(TBIN)/misfit.dylib: tests/launch/misfit.m src/sim/common/hook.h | $(TBIN)
	$(SIMCC) -Isrc/sim/common -dynamiclib $< -framework Foundation -o $@
	@$(SIGN) $@
$(TBIN)/misfit-mac.dylib: tests/launch/misfit.m src/sim/common/hook.h | $(TBIN)
	$(MACCC) -Isrc/sim/common -dynamiclib $< -framework Foundation -o $@
	@$(SIGN) $@

# conformances: what the Swift runtime says about types, those of a library too (tests/swift)
$(TBIN)/libShapes.dylib: tests/swift/Shapes.swift | $(TBIN)
	$(call IOS_SWIFT,17.0) -module-name Shapes -emit-library -emit-module -emit-module-path $(TBIN)/Shapes.swiftmodule $< \
	  -Xlinker -install_name -Xlinker @rpath/libShapes.dylib -o $@
	@$(SIGN) $@
$(TBIN)/libLate.dylib: tests/swift/Late.swift | $(TBIN)
	$(call IOS_SWIFT,17.0) -emit-library $< -o $@
	@$(SIGN) $@
$(TBIN)/conformances: tests/swift/main.swift $(TBIN)/libShapes.dylib $(TBIN)/libLate.dylib
	$(filter-out -parse-as-library,$(call IOS_SWIFT,17.0)) -I $(TBIN) -L $(TBIN) -lShapes $< -Xlinker -rpath -Xlinker $(abspath $(TBIN)) -o $@
	@$(SIGN) $@

TEST_PROGS := $(TBIN)/hubtest $(TBIN)/pagetest $(TBIN)/runtest $(TBIN)/windowtest $(TBIN)/launchestest $(TBIN)/spawntest $(TBIN)/debugger $(TBIN)/oldserver $(TBIN)/macwatch $(TBIN)/hosttest $(TBIN)/identity-mac $(TBIN)/userdrag $(TBIN)/conformances $(TBIN)/misfit.dylib $(TBIN)/misfit-mac.dylib $(TBIN)/asleep.dylib $(patsubst %,$(TBIN)/%,$(TEST_PROGRAM_NAMES))
