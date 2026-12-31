# tests/tests.mk — test apps (build/apps), test bundles (build/xctest) and test programs (build/tests).

# ---------------------------------------------------------------- test apps
# A test app <Name>: build/apps/<Name>.app with the executable <Name>, built from <Name>_SRC by <Name>_CC with
# <Name>_FLAGS (and <Name>_DEPS, if those name files), <Name>_DIR/Info.plist, the extensions <Name>_PLUGINS in PlugIns/, and
# <Name>_RESOURCES; signed.
IOS_SWIFT   = xcrun -sdk iphonesimulator swiftc -target arm64-apple-ios$(1)-simulator -parse-as-library
define test_app
$(APPS)/$(1).app: $$($(1)_SRC) $$($(1)_DIR)/Info.plist $$($(1)_DEPS) $$($(1)_PLUGINS) $$($(1)_RESOURCES) | $(APPS)
	@rm -rf $$@ && mkdir -p $$@ && cp $$($(1)_DIR)/Info.plist $$@/
	$$(if $$($(1)_PLUGINS),@mkdir -p $$@/PlugIns && cp -R $$($(1)_PLUGINS) $$@/PlugIns/)
	$$(if $$($(1)_RESOURCES),@cp -R $$($(1)_RESOURCES) $$@/)
	$$($(1)_CC) $$($(1)_SRC) $$($(1)_FLAGS) -o $$@/$(1) || { rm -rf $$@; exit 1; }
	@$$(SIGN) $$@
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
	@$(SIGN) $@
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
Around_RESOURCES := $(BUILD)/around/Assets.car
$(Around_RESOURCES): $(wildcard $(Around_DIR)/*.icon/* $(Around_DIR)/*.icon/Assets/*)
	@mkdir -p $(@D)
	xcrun actool --output-format human-readable-text $(abspath $(Around_DIR))/Cake.icon $(abspath $(Around_DIR))/Night.icon --compile $(abspath $(@D)) \
	  --platform iphonesimulator --minimum-deployment-target 26.0 --app-icon Cake --alternate-app-icon Night --output-partial-info-plist $(abspath $(@D))/icon.plist
Around_PLUGINS := $(BUILD)/plugins/AroundWidgets.appex
Around_WIDGETS := $(Around_DIR)/Widgets/Widgets.swift $(Around_DIR)/Activity.swift
Around_INTENTS := $(BUILD)/intents/AroundWidgets/Metadata.appintents
$(Around_INTENTS): $(Around_WIDGETS) $(INTENT_PROTOCOLS)
	$(call extract_intents,AroundWidgets,$(Around_CC),$(Around_WIDGETS))
$(Around_PLUGINS): $(Around_WIDGETS) $(Around_DIR)/Widgets/Info.plist $(Around_INTENTS) $(Around_DEPS)
	@mkdir -p $@ && cp -R $(Around_INTENTS) $(Around_DIR)/Widgets/Info.plist $@/
	$(Around_CC) -application-extension -Xlinker -e -Xlinker _NSExtensionMain $(filter %.swift,$^) $(Around_FLAGS) -o $@/AroundWidgets
	@$(SIGN) $@

TEST_APP_NAMES := Around Hello FailTest RepeatTest SUI Overlays StoryboardTest ShareTest HIDTest KeyboardTest Glass DragTest WebTest NetTest BGDownload PickerTest DocTest AudioPlayer SystemTest SystemUIKit
$(foreach a,$(TEST_APP_NAMES),$(eval $(call test_app,$(a))))

# Showcase: a SwiftUI tour of what works under SkyRoom, with an Icon Composer icon compiled for it (Assets.car and the
# fallback PNGs) in build/showcase.
SHOWCASE      := tests/apps/showcase
SHOWCASE_OBJ  := $(BUILD)/showcase
SHOWCASE_ICON := $(SHOWCASE)/AppIcon.icon/icon.json $(wildcard $(SHOWCASE)/AppIcon.icon/Assets/*)
$(SHOWCASE_OBJ)/Showcase: $(wildcard $(SHOWCASE)/*.swift)
	@mkdir -p $(@D)
	$(call IOS_SWIFT,26.0) -O $^ -o $@
$(SHOWCASE_OBJ)/icon/Assets.car: $(SHOWCASE_ICON)
	@rm -rf $(@D) && mkdir -p $(@D)
	xcrun actool --output-format human-readable-text $(abspath $(SHOWCASE)/AppIcon.icon) --compile $(abspath $(@D)) --platform iphonesimulator --minimum-deployment-target 26.0 \
	  --app-icon AppIcon --output-partial-info-plist $(abspath $(SHOWCASE_OBJ))/icon.plist
$(APPS)/Showcase.app: $(SHOWCASE_OBJ)/Showcase $(SHOWCASE_OBJ)/icon/Assets.car $(SHOWCASE)/Info.plist | $(APPS)
	@rm -rf $@ && mkdir -p $@
	@cp $(SHOWCASE)/Info.plist $(SHOWCASE_OBJ)/Showcase $@/ && cp $(SHOWCASE_OBJ)/icon/* $@/
	@$(SIGN) $@

# MacTest: a macOS app with a framework, an XPC service and entitlements that need a profile of Apple's (tests/checks/mac.sh)
MACTEST       := tests/apps/mactest
MACTEST_SWIFT  = $(MACSWIFT) -parse-as-library -g
$(APPS)/MacTest.app: $(wildcard $(MACTEST)/*) | $(APPS)
	@rm -rf $@ && mkdir -p $(BUILD)/mactest $@/Contents/MacOS $@/Contents/Frameworks/Nested.framework/Versions/A/Resources
	@cp $(MACTEST)/Info.plist $@/Contents/
	@cd $@/Contents/Frameworks/Nested.framework && ln -s A Versions/Current && ln -s Versions/Current/Nested Nested && ln -s Versions/Current/Resources Resources
	@plutil -create xml1 $@/Contents/Frameworks/Nested.framework/Resources/Info.plist
	@plutil -insert CFBundleIdentifier -string com.example.skyroom.nested $@/Contents/Frameworks/Nested.framework/Resources/Info.plist
	@plutil -insert CFBundleExecutable -string Nested $@/Contents/Frameworks/Nested.framework/Resources/Info.plist
	$(MACTEST_SWIFT) -module-name Nested -emit-library -emit-module -emit-module-path $(BUILD)/mactest/Nested.swiftmodule $(MACTEST)/Nested.swift \
	  -Xlinker -install_name -Xlinker @rpath/Nested.framework/Versions/A/Nested -o $@/Contents/Frameworks/Nested.framework/Versions/A/Nested
	$(MACTEST_SWIFT) -module-name MacTest $(MACTEST)/MacTest.swift $(MACTEST)/Cloud.swift $(MACTEST)/Keychain.swift $(MACTEST)/Screens.swift $(MACTEST)/Input.swift -I$(BUILD)/mactest $@/Contents/Frameworks/Nested.framework/Versions/A/Nested \
	  -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o $@/Contents/MacOS/MacTest || { rm -rf $@; exit 1; }
	@$(SIGN) $@/Contents/Frameworks/Nested.framework
	@mkdir -p $@/Contents/XPCServices/Service.xpc/Contents/MacOS && cp /usr/bin/true $@/Contents/XPCServices/Service.xpc/Contents/MacOS/Service
	@plutil -create xml1 $@/Contents/XPCServices/Service.xpc/Contents/Info.plist
	@plutil -insert CFBundleIdentifier -string com.example.skyroom.service $@/Contents/XPCServices/Service.xpc/Contents/Info.plist
	@plutil -insert CFBundleExecutable -string Service $@/Contents/XPCServices/Service.xpc/Contents/Info.plist
	@$(SIGN) $@/Contents/XPCServices/Service.xpc
	@$(SIGN) --options runtime --entitlements $(MACTEST)/Entitlements.plist $@

TEST_APPS := $(patsubst %,$(APPS)/%.app,$(TEST_APP_NAMES) Showcase MacTest)

# ---------------------------------------------------------------- tests for `skyroom test` (tests/checks/xctest.sh)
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
	@$(SIGN) $@
	@touch $@
endef
$(XCTESTS)/UnitTests.xctest: tests/xctest/UnitTests.swift tests/xctest/UnitTests.plist
	$(test_bundle)
$(XCTESTS)/SUIUITests.xctest: tests/xctest/SUIUITests.swift tests/xctest/SUIUITests.plist
	$(test_bundle)
$(XCTESTS)/SUI.app: $(APPS)/SUI.app $(XCTESTS)/UnitTests.xctest
	@ditto $< $@
	@ditto $(XCTESTS)/UnitTests.xctest $@/PlugIns/UnitTests.xctest
	@$(SIGN) $@
	@touch $@
$(XCTESTS)/SUIUITests-Runner.app: $(XCTESTS)/SUIUITests.xctest tests/xctest/Runner.plist
	@ditto $< $@/PlugIns/SUIUITests.xctest
	@cp $(XCTEST_PLATFORM)/Library/Xcode/Agents/XCTRunner.app/XCTRunner $@/SUIUITests-Runner
	@cp tests/xctest/Runner.plist $@/Info.plist
	@$(SIGN) $@
	@touch $@
$(XCTESTS)/SystemTest.app $(XCTESTS)/WebTest.app $(XCTESTS)/Around.app $(XCTESTS)/KeyboardTest.app: $(XCTESTS)/%: $(APPS)/%
	@ditto $< $@
	@touch $@
$(XCTESTS)/SUI.xctestrun: tests/xctest/SUI.xctestrun $(addprefix $(XCTESTS)/,SUI.app SUIUITests-Runner.app SystemTest.app WebTest.app Around.app KeyboardTest.app)
	@cp $< $@
# The same unit tests for macOS, in MacTest and on their own
XCTEST_MAC      = $(shell xcrun -sdk macosx --show-sdk-platform-path)/Developer
$(XCTESTS)/mac/UnitTests.xctest: tests/xctest/UnitTests.swift tests/xctest/UnitTests.plist
	@mkdir -p $@/Contents/MacOS
	$(MACSWIFT) -emit-library -Xlinker -bundle -g -F $(XCTEST_MAC)/Library/Frameworks -I $(XCTEST_MAC)/usr/lib -L $(XCTEST_MAC)/usr/lib \
	  -plugin-path $(XCTEST_MACROS) -module-name UnitTests $< -o $@/Contents/MacOS/UnitTests
	@cp tests/xctest/UnitTests.plist $@/Contents/Info.plist
	@plutil -replace CFBundleSupportedPlatforms -json '["MacOSX"]' $@/Contents/Info.plist
	@$(SIGN) $@
	@touch $@
$(XCTESTS)/mac/MacTest.app: $(APPS)/MacTest.app $(XCTESTS)/mac/UnitTests.xctest
	@ditto $< $@
	@ditto $(XCTESTS)/mac/UnitTests.xctest $@/Contents/PlugIns/UnitTests.xctest
	@$(SIGN) --options runtime --entitlements $(MACTEST)/Entitlements.plist $@
	@touch $@
$(XCTESTS)/mac/MacTest.xctestrun: tests/xctest/MacTest.xctestrun $(XCTESTS)/mac/MacTest.app
	@cp $< $@
XCTEST_FIXTURES := $(XCTESTS)/SUI.xctestrun $(XCTESTS)/mac/MacTest.xctestrun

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

crashtest_SRC  := tests/crash/crashtest.m
crashtest_FLAGS := -framework Foundation
filetest_SRC   := tests/isolation/filetest.m
filetest_FLAGS := -framework Foundation
oslogtest_SRC  := tests/oslog/oslogtest.m
oslogtest_FLAGS := -framework Foundation
relaunch_SRC   := tests/daemons/relaunch.c

TEST_PROGRAM_NAMES := nettest nwtest pbtest kctest loctest motiontest cameratest containertest crashtest filetest oslogtest relaunch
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
$(TBIN)/oldserver: tests/cli/oldserver.m | $(TBIN)
	$(MACCC) $< -framework Foundation -o $@

$(TBIN)/macwatch: tests/mac/macwatch.m | $(TBIN)
	$(MACCC) $< -framework AppKit -framework Carbon -o $@

# tests/launch/bench.py's timeline, inserted into the app it measures
$(TBIN)/probe.dylib: tests/launch/probe.m | $(TBIN)
	$(SIMCC) -dynamiclib $< -framework UIKit -framework QuartzCore -o $@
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

TEST_PROGS := $(TBIN)/hubtest $(TBIN)/pagetest $(TBIN)/runtest $(TBIN)/windowtest $(TBIN)/launchestest $(TBIN)/spawntest $(TBIN)/oldserver $(TBIN)/macwatch $(TBIN)/conformances $(patsubst %,$(TBIN)/%,$(TEST_PROGRAM_NAMES))
