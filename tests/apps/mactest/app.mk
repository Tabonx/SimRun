# A macOS app with a framework, an XPC service and entitlements that need a profile of Apple's (tests/checks/mac.sh)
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
	$(MACTEST_SWIFT) -module-name MacTest $(filter-out %/Nested.swift,$(wildcard $(MACTEST)/*.swift)) -I$(BUILD)/mactest $@/Contents/Frameworks/Nested.framework/Versions/A/Nested \
	  -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o $@/Contents/MacOS/MacTest || { rm -rf $@; exit 1; }
	@$(SIGN) $@/Contents/Frameworks/Nested.framework
	@mkdir -p $@/Contents/XPCServices/Service.xpc/Contents/MacOS && cp /usr/bin/true $@/Contents/XPCServices/Service.xpc/Contents/MacOS/Service
	@plutil -create xml1 $@/Contents/XPCServices/Service.xpc/Contents/Info.plist
	@plutil -insert CFBundleIdentifier -string com.example.skyroom.service $@/Contents/XPCServices/Service.xpc/Contents/Info.plist
	@plutil -insert CFBundleExecutable -string Service $@/Contents/XPCServices/Service.xpc/Contents/Info.plist
	@$(SIGN) $@/Contents/XPCServices/Service.xpc
	@$(SIGN) --options runtime --entitlements $(MACTEST)/Entitlements.plist $@
TEST_APPS += $(APPS)/MacTest.app
