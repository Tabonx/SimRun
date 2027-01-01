# tests/xctest/xctest.mk — the test bundles for `skyroom test` in build/xctest (tests/checks/xctest.sh).
# UnitTests.xctest, with tests in a second module (Linked), on its own and in SUI's PlugIns, SUIUITests in a copy of Xcode's runner, as Xcode embeds them, and an
# .xctestrun file of both, which xcodebuild test-without-building takes too.
XCTESTS        := $(BUILD)/xctest
XCTEST_PLATFORM = $(shell xcrun -sdk iphonesimulator --show-sdk-platform-path)/Developer
XCTEST_MACROS   = $(shell dirname $$(xcrun -f swiftc))/../lib/swift/host/plugins/testing
XCTEST_SWIFT    = $(call IOS_SWIFT,17.0) -Onone -g -F $(XCTEST_PLATFORM)/Library/Frameworks \
  -I $(XCTEST_PLATFORM)/usr/lib -L $(XCTEST_PLATFORM)/usr/lib -plugin-path $(XCTEST_MACROS)
define test_bundle
	@mkdir -p $@
	$(XCTEST_SWIFT) -emit-library -Xlinker -bundle -module-name $(basename $(@F)) $< $(filter %.o,$^) -o $@/$(basename $(@F))
	@cp tests/xctest/$(basename $(@F)).plist $@/Info.plist
	@$(SIGN) $@
	@touch $@
endef
$(XCTESTS)/Linked.o: tests/xctest/Linked.swift
	@mkdir -p $(@D)
	$(XCTEST_SWIFT) -emit-object -module-name Linked $< -o $@
$(XCTESTS)/libLoaded.dylib: tests/xctest/Loaded.swift
	@mkdir -p $(@D)
	$(XCTEST_SWIFT) -emit-library -module-name Loaded $< -o $@
	@$(SIGN) $@
$(XCTESTS)/UnitTests.xctest: tests/xctest/UnitTests.swift tests/xctest/UnitTests.plist $(XCTESTS)/Linked.o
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
XCTEST_MACSWIFT = $(MACSWIFT) -parse-as-library -g -F $(XCTEST_MAC)/Library/Frameworks -I $(XCTEST_MAC)/usr/lib -L $(XCTEST_MAC)/usr/lib \
  -plugin-path $(XCTEST_MACROS)
$(XCTESTS)/mac/Linked.o: tests/xctest/Linked.swift
	@mkdir -p $(@D)
	$(XCTEST_MACSWIFT) -emit-object -module-name Linked $< -o $@
$(XCTESTS)/mac/libLoaded.dylib: tests/xctest/Loaded.swift
	@mkdir -p $(@D)
	$(XCTEST_MACSWIFT) -emit-library -module-name Loaded $< -o $@
	@$(SIGN) $@
$(XCTESTS)/mac/UnitTests.xctest: $(XCTESTS)/mac/Linked.o
$(XCTESTS)/mac/UnitTests.xctest $(XCTESTS)/mac/MacUITests.xctest: $(XCTESTS)/mac/%.xctest: tests/xctest/%.swift tests/xctest/UnitTests.plist
	@mkdir -p $@/Contents/MacOS
	$(XCTEST_MACSWIFT) -emit-library -Xlinker -bundle -module-name $* $(filter %.swift %.o,$^) -o $@/Contents/MacOS/$*
	@sed 's/UnitTests/$*/' tests/xctest/UnitTests.plist > $@/Contents/Info.plist
	@plutil -replace CFBundleSupportedPlatforms -json '["MacOSX"]' $@/Contents/Info.plist
	@$(SIGN) $@
	@touch $@
$(XCTESTS)/mac/MacTest.app: $(APPS)/MacTest.app $(XCTESTS)/mac/UnitTests.xctest
	@ditto $< $@
	@ditto $(XCTESTS)/mac/UnitTests.xctest $@/Contents/PlugIns/UnitTests.xctest
	@$(SIGN) --options runtime --entitlements $(MACTEST)/Entitlements.plist $@
	@touch $@
# Xcode's runner, of which a build keeps the one architecture that it builds for
$(XCTESTS)/mac/MacUITests-Runner.app: $(XCTESTS)/mac/MacUITests.xctest
	@rm -rf $@ && ditto --arch arm64 $(XCTEST_MAC)/Library/Xcode/Agents/XCTRunner.app $@
	@mv $@/Contents/MacOS/XCTRunner $@/Contents/MacOS/MacUITests-Runner
	@for key in CFBundleExecutable CFBundleName; do plutil -replace $$key -string MacUITests-Runner $@/Contents/Info.plist; done
	@plutil -replace CFBundleIdentifier -string com.example.MacUITests.xctrunner $@/Contents/Info.plist
	@ditto $< $@/Contents/PlugIns/MacUITests.xctest
	@$(SIGN) $@
	@touch $@
$(XCTESTS)/mac/MacTest.xctestrun: tests/xctest/MacTest.xctestrun $(XCTESTS)/mac/MacTest.app $(XCTESTS)/mac/MacUITests-Runner.app
	@cp $< $@
XCTEST_FIXTURES := $(XCTESTS)/SUI.xctestrun $(XCTESTS)/mac/MacTest.xctestrun $(XCTESTS)/libLoaded.dylib $(XCTESTS)/mac/libLoaded.dylib
