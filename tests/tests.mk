# tests/tests.mk — test apps (build/apps), test bundles (build/xctest) and test programs (build/tests).

# ---------------------------------------------------------------- test apps
# A test app <Name>: build/apps/<Name>.app with the executable <Name>, built from <Name>_SRC by <Name>_CC with
# <Name>_FLAGS (and <Name>_DEPS, if those name files), <Name>_DIR/Info.plist, and the test apps named in <Name>_WATCH in
# its Watch/ folder, as Xcode embeds an iPhone app's Watch apps, and the extensions <Name>_PLUGINS in PlugIns/, and
# <Name>_RESOURCES; signed.
IOS_SWIFT   = xcrun -sdk iphonesimulator swiftc -target arm64-apple-ios$(1)-simulator -parse-as-library
WATCH_SWIFT = xcrun -sdk watchsimulator swiftc -target arm64-apple-watchos$(1)-simulator -parse-as-library
define test_app
$(APPS)/$(1).app: $$($(1)_SRC) $$($(1)_DIR)/Info.plist $$($(1)_DEPS) $$(patsubst %,$(APPS)/%.app,$$($(1)_WATCH)) $$($(1)_PLUGINS) $$($(1)_RESOURCES) | $(APPS)
	@rm -rf $$@ && mkdir -p $$@ && cp $$($(1)_DIR)/Info.plist $$@/
	$$(if $$($(1)_WATCH),@mkdir -p $$@/Watch && cp -R $$(patsubst %,$(APPS)/%.app,$$($(1)_WATCH)) $$@/Watch/)
	$$(if $$($(1)_PLUGINS),@mkdir -p $$@/PlugIns && cp -R $$($(1)_PLUGINS) $$@/PlugIns/)
	$$(if $$($(1)_RESOURCES),@cp -R $$($(1)_RESOURCES) $$@/)
	$$($(1)_CC) $$($(1)_SRC) $$($(1)_FLAGS) -o $$@/$(1) || { rm -rf $$@; exit 1; }
	@$$(SIGN) $$@ 2>/dev/null
endef

Hello_DIR      := tests/apps/hello
Hello_SRC      := $(Hello_DIR)/main.m
Hello_CC       := $(SIMCC)
Hello_FLAGS    := -framework UIKit
FailTest_DIR   := tests/apps/failtest
FailTest_SRC   := $(FailTest_DIR)/main.m
FailTest_CC    := $(SIMCC)
FailTest_FLAGS := -framework UIKit
HIDTest_DIR    := tests/apps/hidtest
HIDTest_SRC    := $(HIDTest_DIR)/main.m
HIDTest_CC     := $(SIMCC)
HIDTest_FLAGS  := -framework UIKit
KeyboardTest_DIR   := tests/apps/keyboardtest
KeyboardTest_SRC   := $(KeyboardTest_DIR)/main.m
KeyboardTest_CC    := $(SIMCC)
KeyboardTest_FLAGS := -framework UIKit -framework CoreGraphics
DragTest_DIR   := tests/apps/dragtest
DragTest_SRC   := $(DragTest_DIR)/main.m
DragTest_CC    := $(SIMCC)
DragTest_FLAGS := -framework UIKit -framework CoreGraphics
WebTest_DIR    := tests/apps/webtest
WebTest_SRC    := $(WebTest_DIR)/main.m
WebTest_CC     := $(SIMCC)
WebTest_FLAGS  := -framework UIKit -framework WebKit -framework QuartzCore
# NetTest: the network as an app sees it, offline too
NetTest_DIR    := tests/apps/nettest
NetTest_SRC    := $(NetTest_DIR)/NetTest.swift
NetTest_CC     := $(call IOS_SWIFT,17.0)
PickerTest_DIR   := tests/apps/pickertest
PickerTest_SRC   := $(PickerTest_DIR)/main.m
PickerTest_CC    := $(SIMCC)
PickerTest_FLAGS := -framework UIKit -framework UniformTypeIdentifiers
DocTest_DIR      := tests/apps/doctest
DocTest_SRC      := $(DocTest_DIR)/DocTest.swift
DocTest_CC       := $(call IOS_SWIFT,18.0)
# BGDownload: a background URLSession download. Like Xcode's simulator builds, its entitlements (application-identifier,
# which nsurlsessiond takes the client's bundle ID from on iOS 26 and earlier) go in __TEXT,__entitlements.
BGDownload_DIR   := tests/apps/bgdownload
BGDownload_SRC   := $(BGDownload_DIR)/main.m
BGDownload_CC    := $(SIMCC)
BGDownload_DEPS  := $(BGDownload_DIR)/Entitlements.plist
BGDownload_FLAGS := -framework UIKit -Wl,-sectcreate,__TEXT,__entitlements,$(BGDownload_DEPS)
SUI_DIR        := tests/apps/swiftui
SUI_SRC        := $(SUI_DIR)/SUI.swift
SUI_CC         := $(call IOS_SWIFT,17.0)
# Overlays: alerts, dialogs, menus, sheets... on top of a page, for what app.snapshot() shows and where taps land
Overlays_DIR   := tests/apps/overlays
Overlays_SRC   := $(Overlays_DIR)/Overlays.swift
Overlays_CC    := $(call IOS_SWIFT,17.0)
# StoryboardTest: an app without scenes, which UIKit starts only if it was linked with an SDK before 27
StoryboardTest_DIR       := tests/apps/storyboard
StoryboardTest_SRC       := $(StoryboardTest_DIR)/main.m
StoryboardTest_CC        := $(SIMCC)
StoryboardTest_FLAGS     := -framework UIKit -Wl,-platform_version,ios-simulator,17.0,18.0
StoryboardTest_RESOURCES := $(BUILD)/storyboard/Main.storyboardc
$(StoryboardTest_RESOURCES): $(StoryboardTest_DIR)/Main.storyboard
	@mkdir -p $(@D)
	xcrun ibtool --compile $(abspath $@) --target-device iphone --target-device ipad --minimum-deployment-target 17.0 $(abspath $<)
# ShareTest: the share sheet of ShareLink and UIActivityViewController
ShareTest_DIR  := tests/apps/sharetest
ShareTest_SRC  := $(ShareTest_DIR)/ShareTest.swift
ShareTest_CC   := $(call IOS_SWIFT,17.0)
# RepeatTest: what tests/determinism drives; it needs an app group and keychain, so entitlements as BGDownload's.
RepeatTest_DIR   := tests/apps/repeattest
RepeatTest_SRC   := $(RepeatTest_DIR)/RepeatTest.swift
RepeatTest_CC    := $(call IOS_SWIFT,17.0)
RepeatTest_DEPS  := $(RepeatTest_DIR)/Entitlements.plist
RepeatTest_FLAGS := -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker $(RepeatTest_DEPS)
Glass_DIR      := tests/apps/glass
Glass_SRC      := $(Glass_DIR)/Glass.swift
Glass_CC       := $(call IOS_SWIFT,26.0)
AudioPlayer_DIR := tests/apps/audioplayer
AudioPlayer_SRC := $(AudioPlayer_DIR)/AudioPlayer.swift
AudioPlayer_CC  := $(call IOS_SWIFT,17.0)
# WatchTest: a watch-only SwiftUI app, built for the watchOS Simulator.
WatchTest_DIR  := tests/apps/watchtest
WatchTest_SRC  := $(WatchTest_DIR)/WatchTest.swift
WatchTest_CC   := $(call WATCH_SWIFT,10.0)
# WCPhone and WCWatch: WatchConnectivity between SimRun's iPhone and Apple Watch. WCWatch is WCPhone's watch app, in its
# Watch/ folder as Xcode puts it there (and in build/apps, to run it).
WCWatch_DIR    := tests/apps/wcwatch
WCWatch_SRC    := $(WCWatch_DIR)/WCWatch.swift tests/apps/wcphone/Session.swift
WCWatch_CC     := $(call WATCH_SWIFT,10.0)
WCPhone_DIR    := tests/apps/wcphone
WCPhone_SRC    := $(WCPhone_DIR)/WCPhone.swift $(WCPhone_DIR)/Session.swift
WCPhone_CC     := $(call IOS_SWIFT,17.0)
WCPhone_WATCH  := WCWatch

# SystemTest and SystemUIKit: what iOS does to an app (docs/system.md), as SwiftUI and as a UIKit scene delegate see it.
SystemTest_DIR   := tests/apps/systemtest
SystemTest_SRC   := $(wildcard $(SystemTest_DIR)/*.swift)
SystemTest_CC    := $(call IOS_SWIFT,17.0)
SystemTest_DEPS  := $(SystemTest_DIR)/Entitlements.plist
SystemTest_FLAGS := -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker $(SystemTest_DEPS)
SystemTest_PLUGINS := $(BUILD)/plugins/SystemWidgets.appex
$(SystemTest_PLUGINS): $(wildcard $(SystemTest_DIR)/Widgets/*) $(SystemTest_DIR)/Shared.swift $(SystemTest_DEPS)
	@mkdir -p $@ && cp $(SystemTest_DIR)/Widgets/Info.plist $@/
	$(SystemTest_CC) $(SystemTest_FLAGS) -application-extension -Xlinker -e -Xlinker _NSExtensionMain $(filter %.swift,$^) -o $@/SystemWidgets
	@$(SIGN) $@ 2>/dev/null
# What Xcode extracts of the App Intents of an app or its extension: the constant values of its types, as the compiler knows
# them. $(1) is the module, $(2) its compiler and $(3) its sources.
INTENT_PROTOCOLS := $(SystemTest_DIR)/IntentProtocols.json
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
SystemTest_RESOURCES := $(BUILD)/intents/SystemTest/Metadata.appintents
$(SystemTest_RESOURCES): $(SystemTest_SRC) $(INTENT_PROTOCOLS)
	$(call extract_intents,SystemTest,$(SystemTest_CC),$(SystemTest_SRC))
SystemUIKit_DIR   := tests/apps/systemuikit
SystemUIKit_SRC   := $(SystemUIKit_DIR)/main.m
SystemUIKit_CC    := $(SIMCC)
SystemUIKit_DEPS  := $(SystemTest_DIR)/Entitlements.plist
SystemUIKit_FLAGS := -framework UIKit -Wl,-sectcreate,__TEXT,__entitlements,$(SystemUIKit_DEPS)

# Around: what the system shows around an app (docs/springboard.md), and a Live Activity in its widget extension.
Around_DIR   := tests/apps/around
Around_SRC   := $(wildcard $(Around_DIR)/*.swift)
Around_CC    := $(call IOS_SWIFT,18.0)
Around_DEPS  := $(Around_DIR)/Entitlements.plist
Around_FLAGS := -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker $(Around_DEPS)
Around_PLUGINS := $(BUILD)/plugins/AroundWidgets.appex
Around_WIDGETS := $(Around_DIR)/Widgets/Widgets.swift $(Around_DIR)/Activity.swift
Around_INTENTS := $(BUILD)/intents/AroundWidgets/Metadata.appintents
$(Around_INTENTS): $(Around_WIDGETS) $(INTENT_PROTOCOLS)
	$(call extract_intents,AroundWidgets,$(Around_CC),$(Around_WIDGETS))
$(Around_PLUGINS): $(Around_WIDGETS) $(Around_DIR)/Widgets/Info.plist $(Around_INTENTS) $(Around_DEPS)
	@mkdir -p $@ && cp -R $(Around_INTENTS) $(Around_DIR)/Widgets/Info.plist $@/
	$(Around_CC) -application-extension -Xlinker -e -Xlinker _NSExtensionMain $(filter %.swift,$^) $(Around_FLAGS) -o $@/AroundWidgets
	@$(SIGN) $@ 2>/dev/null

TEST_APP_NAMES := Around Hello FailTest RepeatTest SUI Overlays StoryboardTest ShareTest HIDTest KeyboardTest Glass DragTest WebTest NetTest BGDownload PickerTest DocTest AudioPlayer WatchTest WCPhone SystemTest SystemUIKit
$(foreach a,$(TEST_APP_NAMES) WCWatch,$(eval $(call test_app,$(a))))

# Showcase: a SwiftUI tour of what works under SimRun — the iPhone app (*.swift) and its Watch app (Watch/), which share
# WatchConnectivity code (Shared/) and the Icon Composer icon. Each half is compiled for its own Simulator, with its icon
# compiled for it (Assets.car, and the iPhone's fallback PNGs), in build/showcase; the Watch app is put in the iPhone
# app's Watch/ folder as Xcode embeds it, and both are signed, the Watch app first.
SHOWCASE       := tests/apps/showcase
SHOWCASE_OBJ   := $(BUILD)/showcase
SHOWCASE_WATCH := $(SHOWCASE_OBJ)/ShowcaseWatch.app
SHOWCASE_ICON  := $(SHOWCASE)/AppIcon.icon/icon.json $(wildcard $(SHOWCASE)/AppIcon.icon/Assets/*)
SHOWCASE_PHONE_SRC := $(wildcard $(SHOWCASE)/*.swift $(SHOWCASE)/Shared/*.swift)
SHOWCASE_WATCH_SRC := $(wildcard $(SHOWCASE)/Watch/*.swift $(SHOWCASE)/Shared/*.swift)
$(SHOWCASE_OBJ)/phone/Showcase: $(SHOWCASE_PHONE_SRC)
	@mkdir -p $(@D)
	$(call IOS_SWIFT,26.0) -O $^ -o $@
$(SHOWCASE_OBJ)/watch/ShowcaseWatch: $(SHOWCASE_WATCH_SRC)
	@mkdir -p $(@D)
	$(call WATCH_SWIFT,10.0) -O $^ -o $@
$(SHOWCASE_OBJ)/phone/icon/Assets.car: $(SHOWCASE_ICON)
	@rm -rf $(@D) && mkdir -p $(@D)
	xcrun actool $(abspath $(SHOWCASE)/AppIcon.icon) --compile $(abspath $(@D)) --platform iphonesimulator --minimum-deployment-target 26.0 \
	  --app-icon AppIcon --output-partial-info-plist $(abspath $(SHOWCASE_OBJ))/phone/icon.plist >/dev/null
$(SHOWCASE_OBJ)/watch/icon/Assets.car: $(SHOWCASE_ICON)
	@rm -rf $(@D) && mkdir -p $(@D)
	xcrun actool $(abspath $(SHOWCASE)/AppIcon.icon) --compile $(abspath $(@D)) --platform watchsimulator --minimum-deployment-target 10.0 \
	  --app-icon AppIcon --output-partial-info-plist $(abspath $(SHOWCASE_OBJ))/watch/icon.plist >/dev/null
$(SHOWCASE_WATCH): $(SHOWCASE_OBJ)/watch/ShowcaseWatch $(SHOWCASE_OBJ)/watch/icon/Assets.car $(SHOWCASE)/Watch/Info.plist
	@rm -rf $@ && mkdir -p $@
	@cp $(SHOWCASE)/Watch/Info.plist $(SHOWCASE_OBJ)/watch/ShowcaseWatch $@/ && cp $(SHOWCASE_OBJ)/watch/icon/* $@/
	@$(SIGN) $@ 2>/dev/null
$(APPS)/Showcase.app: $(SHOWCASE_OBJ)/phone/Showcase $(SHOWCASE_OBJ)/phone/icon/Assets.car $(SHOWCASE)/Info.plist $(SHOWCASE_WATCH) | $(APPS)
	@rm -rf $@ && mkdir -p $@/Watch
	@cp $(SHOWCASE)/Info.plist $(SHOWCASE_OBJ)/phone/Showcase $@/ && cp $(SHOWCASE_OBJ)/phone/icon/* $@/
	@cp -R $(SHOWCASE_WATCH) $@/Watch/
	@$(SIGN) $@ 2>/dev/null

TEST_APPS := $(patsubst %,$(APPS)/%.app,$(TEST_APP_NAMES) Showcase)

# ---------------------------------------------------------------- tests for `simrun test` (tests/checks/xctest.sh)
# UnitTests.xctest on its own and in SUI's PlugIns, SUIUITests in a copy of Xcode's runner, as Xcode embeds them, and an
# .xctestrun file of both, which xcodebuild test-without-building takes too.
XCTESTS        := $(BUILD)/xctest
XCTEST_PLATFORM = $(shell xcrun -sdk iphonesimulator --show-sdk-platform-path)/Developer
XCTEST_MACROS   = $(shell dirname $$(xcrun -f swiftc))/../lib/swift/host/plugins/testing
XCTEST_SWIFT    = $(call IOS_SWIFT,17.0) -emit-library -Xlinker -bundle -Onone -g -F $(XCTEST_PLATFORM)/Library/Frameworks \
  -I $(XCTEST_PLATFORM)/usr/lib -L $(XCTEST_PLATFORM)/usr/lib -plugin-path $(XCTEST_MACROS)
define test_bundle
	@mkdir -p $@
	$(XCTEST_SWIFT) -module-name $(basename $(@F)) $< -o $@/$(basename $(@F))
	@cp tests/xctest/$(basename $(@F)).plist $@/Info.plist
	@$(SIGN) $@ 2>/dev/null
	@touch $@
endef
$(XCTESTS)/UnitTests.xctest: tests/xctest/UnitTests.swift tests/xctest/UnitTests.plist
	$(test_bundle)
$(XCTESTS)/SUIUITests.xctest: tests/xctest/SUIUITests.swift tests/xctest/SUIUITests.plist
	$(test_bundle)
$(XCTESTS)/SUI.app: $(APPS)/SUI.app $(XCTESTS)/UnitTests.xctest
	@ditto $< $@
	@ditto $(XCTESTS)/UnitTests.xctest $@/PlugIns/UnitTests.xctest
	@$(SIGN) $@ 2>/dev/null
	@touch $@
$(XCTESTS)/SUIUITests-Runner.app: $(XCTESTS)/SUIUITests.xctest tests/xctest/Runner.plist
	@ditto $< $@/PlugIns/SUIUITests.xctest
	@cp $(XCTEST_PLATFORM)/Library/Xcode/Agents/XCTRunner.app/XCTRunner $@/SUIUITests-Runner
	@cp tests/xctest/Runner.plist $@/Info.plist
	@$(SIGN) $@ 2>/dev/null
	@touch $@
$(XCTESTS)/SystemTest.app $(XCTESTS)/WebTest.app $(XCTESTS)/Around.app: $(XCTESTS)/%: $(APPS)/%
	@ditto $< $@
	@touch $@
$(XCTESTS)/SUI.xctestrun: tests/xctest/SUI.xctestrun $(addprefix $(XCTESTS)/,SUI.app SUIUITests-Runner.app SystemTest.app WebTest.app Around.app)
	@cp $< $@
XCTEST_FIXTURES := $(XCTESTS)/SUI.xctestrun

# ---------------------------------------------------------------- test programs
# A test program <name>: build/tests/<name> from <name>_SRC, linked with <name>_FLAGS; signed.
define test_program
$(TBIN)/$(1): $$($(1)_SRC) | $(TBIN)
	$$(SIMCC) $$< $$($(1)_FLAGS) -o $$@
	@$$(SIGN) $$@ 2>/dev/null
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
mpstest_SRC    := tests/mps/mpstest.m
mpstest_FLAGS  := -framework Foundation -framework Metal -framework MetalPerformanceShaders -framework MetalPerformanceShadersGraph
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

crashtest_SRC  := tests/crash/crashtest.m
crashtest_FLAGS := -framework Foundation
filetest_SRC   := tests/isolation/filetest.m
filetest_FLAGS := -framework Foundation
relaunch_SRC   := tests/daemons/relaunch.c

TEST_PROGRAM_NAMES := nettest nwtest pbtest kctest loctest mpstest audiotest motiontest cameratest containertest crashtest filetest relaunch turn
$(foreach p,$(TEST_PROGRAM_NAMES),$(eval $(call test_program,$(p))))

# hubtest: the overview and the menu bar item offscreen (tests/hub/hubtest.m); windowtest: a run's window without showing it
# (tests/window/windowtest.m)
OFFSCREEN_OBJ := $(filter-out %/server/main.o,$(SIMRUND_OBJ))
$(TBIN)/hubtest: tests/hub/hubtest.m
$(TBIN)/windowtest: tests/window/windowtest.m
$(TBIN)/hubtest $(TBIN)/windowtest: $(OFFSCREEN_OBJ) $(REMOTE_STAMP) | $(TBIN) $(REMOTE_NEEDS)
	$(MACCC) -Isrc/host/simrund/hub -Isrc/host/simrund -Isrc/host $(filter tests/%,$^) $(OFFSCREEN_OBJ) $(SIMRUND_LINK) -Wl,-rpath,$(abspath vendor) -o $@
# SpawnLoadingFast with a simbox that is slow. macOS lets others suspend only a program that may be debugged
$(TBIN)/spawntest: tests/launch/spawntest.c $(call mac_objs,src/sim/shims/template/loading.c src/sim/shims/template/dyld.c) | $(TBIN)
	$(MACCC) -Wall -Isrc/sim/shims/template $^ -o $@
	@$(SIGN) --entitlements tests/launch/spawntest.entitlements $@ 2>/dev/null
$(TBIN)/oldserver: tests/cli/oldserver.m | $(TBIN)
	$(MACCC) $< -framework Foundation -o $@
# a viewer without a browser (tests/remote): the same WebRTC, from vendor/
$(TBIN)/remotetest: tests/remote/remotetest.m $(WEBRTC_STAMP) | $(TBIN)
	$(MACCC) -Wall -Fvendor $< -framework Foundation -framework WebRTC -Wl,-rpath,$(abspath vendor) -o $@

# tests/launch/bench.py's timeline, inserted into the app it measures
$(TBIN)/probe.dylib: tests/launch/probe.m | $(TBIN)
	$(SIMCC) -dynamiclib $< -framework UIKit -framework QuartzCore -o $@
	@$(SIGN) $@ 2>/dev/null

# conformances: what the Swift runtime says about types, those of a library too (tests/swift)
$(TBIN)/libShapes.dylib: tests/swift/Shapes.swift | $(TBIN)
	$(call IOS_SWIFT,17.0) -module-name Shapes -emit-library -emit-module -emit-module-path $(TBIN)/Shapes.swiftmodule $< \
	  -Xlinker -install_name -Xlinker @rpath/libShapes.dylib -o $@
	@$(SIGN) $@ 2>/dev/null
$(TBIN)/libLate.dylib: tests/swift/Late.swift | $(TBIN)
	$(call IOS_SWIFT,17.0) -emit-library $< -o $@
	@$(SIGN) $@ 2>/dev/null
$(TBIN)/conformances: tests/swift/main.swift $(TBIN)/libShapes.dylib $(TBIN)/libLate.dylib
	$(filter-out -parse-as-library,$(call IOS_SWIFT,17.0)) -I $(TBIN) -L $(TBIN) -lShapes $< -Xlinker -rpath -Xlinker $(abspath $(TBIN)) -o $@
	@$(SIGN) $@ 2>/dev/null

TEST_PROGS := $(TBIN)/hubtest $(TBIN)/windowtest $(TBIN)/spawntest $(TBIN)/oldserver $(TBIN)/conformances $(TBIN)/probe.dylib $(patsubst %,$(TBIN)/%,$(TEST_PROGRAM_NAMES)) $(if $(REMOTE_NEEDS),$(TBIN)/remotetest)

# ---------------------------------------------------------------- checks
# A test program that is a check of its own (docs/checks.md): build/checks/<name> from tests/checks/<name>.m; -fmodules
# links the frameworks it imports.
CHECK_PROGS := $(patsubst tests/checks/%.m,$(BUILD)/checks/%,$(wildcard tests/checks/*.m))
$(BUILD)/checks/%: tests/checks/%.m
	@mkdir -p $(@D)
	$(SIMCC) -fmodules $< -o $@
	@$(SIGN) $@ 2>/dev/null
