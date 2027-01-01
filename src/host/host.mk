# src/host/host.mk — the Mac side: SkyRoom.app (skyroomd, the server and the interface, with everything it carries) and the
# skyroom command line.

# The Mac side of SkyRoom is two programs: the server, skyroomd, and the interface, skyroom-interface, which a person opens. One
# folder per part: server/ (the process: SRServer, its menus and clients), device/ (the simulated iPhone: runtimes, device
# types, data containers), sim2host/ (the Mac-side services each simns publishes to the apps), apps/ (the builds and data of
# apps), session/ (a running app), inspector/ (what a person sees and changes beside a run's window), and for the interface
# interface/, hub/ (its window) and run/ (how a person starts an app); imports across folders name the folder.
SKYROOMD := src/host/skyroomd
INTERFACE_ONLY := $(filter-out %/interface/shared.m %/hub/watch.m %/hub/presentation.m %/hub/simdevice.m %/run/question.m,\
  $(wildcard $(foreach d,interface hub run,$(SKYROOMD)/$(d)/*.m)))
SKYROOMD_SRC := $(filter-out $(INTERFACE_ONLY),$(wildcard $(SKYROOMD)/*/*.m))
# running/ (what runs on this Mac: running.h) and closed/ (folders that macOS guards: closed.h) are shared with skyroom
RUNNING_OBJ := $(call mac_objs,src/host/running/running.m src/host/closed/closed.m)
# png/ (screenshots as files: png.h) too
PNG_OBJ := $(call mac_objs,src/host/png/png.m)
$(PNG_OBJ): CFLAGS += -O2 -Wall
SKYROOMD_OBJ := $(call mac_objs,$(SKYROOMD_SRC) src/sim/shims/template/dyld.c src/sim/shims/template/loading.c) $(RUNNING_OBJ) $(PNG_OBJ)
$(OBJ)/mac/src/host/skyroomd/%.o: CPPFLAGS += -Isrc/host/skyroomd -Isrc/host -Isrc/sim/shims/template
SKYROOMD_LINK := -framework Cocoa -framework QuartzCore -framework IOSurface -framework Metal \
  -framework UniformTypeIdentifiers -framework ImageIO -framework AVFoundation -framework CoreMedia -framework CoreImage \
  -framework VideoToolbox -framework IOKit -framework Security \
  -framework SystemConfiguration -framework UserNotifications -framework CoreVideo -lz
$(BIN)/skyroomd: $(SKYROOMD_OBJ) $(FILES_STAMP) | $(BIN)
	$(MAC_LINK) $(SKYROOMD_OBJ) $(SKYROOMD_LINK) -o $@

# The interface's Swift is one module, which sees the Objective-C through swift.h and is seen by it through SkyRoom-Swift.h.
# That header is only replaced when it says something else, so that an edit in Swift compiles no Objective-C. swiftc compiles
# again only what an edit in Swift can change. It doesn't see one in the headers, but it compiles all when a flag changes:
# the hash of swift.pch, which is made again only when a header that swift.h reads changes.
SWIFT_SRC := $(wildcard $(foreach d,interface hub run,$(SKYROOMD)/$(d)/*.swift))
SWIFT_DIR := $(OBJ)/mac/swift$(if $(RELEASE),-release)
SWIFT_OBJ := $(patsubst %.swift,$(SWIFT_DIR)/%.o,$(notdir $(SWIFT_SRC)))
SWIFT_HEADER := $(GEN)/SkyRoom-Swift.h
SWIFTFLAGS := -swift-version 6 -default-isolation MainActor
SWIFT_PCH := $(OBJ)/mac/$(SKYROOMD)/interface/swift.pch
$(SWIFT_PCH): $(SKYROOMD)/interface/swift.h $(FLAGS_STAMP)
	@mkdir -p $(@D)
	$(MAC_CLANG) $(OBJCFLAGS) $(CPPFLAGS) -I$(SKYROOMD) -Isrc/host $(DEPFLAGS) -x objective-c-header -c $< -o $@
-include $(SWIFT_PCH:.pch=.d)
$(SWIFT_DIR)/built: $(SWIFT_SRC) $(SWIFT_PCH) $(FLAGS_STAMP) $(FILES_STAMP)
	@mkdir -p $(@D) $(GEN) && touch $@.new   # as old as what it reads, for an edit that comes meanwhile
	@{ echo '{"": {"swift-dependencies": "$(SWIFT_DIR)/module.swiftdeps"}'; for f in $(basename $(SWIFT_SRC)); do \
	  o=$(SWIFT_DIR)/$${f##*/}; echo ",\"$$f.swift\": {\"object\": \"$$o.o\", \"swift-dependencies\": \"$$o.swiftdeps\"}"; done; echo '}'; } > $(SWIFT_DIR)/files.json
	$(MACSWIFT) $(SWIFTFLAGS) -DC$$(md5 -q $(SWIFT_PCH)) -module-name SkyRoom -parse-as-library -j8 -disable-bridging-pch -incremental -output-file-map $(SWIFT_DIR)/files.json \
	  -c $(SWIFT_SRC) -Iinclude -I$(SKYROOMD) -Isrc/host -import-objc-header $(SKYROOMD)/interface/swift.h -emit-module-path $(SWIFT_DIR)/SkyRoom.swiftmodule \
	  -emit-objc-header-path $(SWIFT_HEADER).new
	@cmp -s $(SWIFT_HEADER).new $(SWIFT_HEADER) || cp $(SWIFT_HEADER).new $(SWIFT_HEADER)
	@mv $@.new $@
$(SWIFT_OBJ) $(SWIFT_HEADER): $(SWIFT_DIR)/built ;

INTERFACE_OBJ := $(call mac_objs,$(INTERFACE_ONLY) $(addprefix $(SKYROOMD)/,interface/shared.m hub/watch.m hub/presentation.m \
  hub/simdevice.m run/question.m session/stateview.m sim2host/camerahost.m) $(wildcard $(SKYROOMD)/apps/*.m $(SKYROOMD)/device/*.m)) \
  $(RUNNING_OBJ) $(SWIFT_OBJ)
SEES_SWIFT := $(addprefix $(OBJ)/mac/$(SKYROOMD)/,interface/interface.o hub/hub.o hub/apppage.o)
$(SEES_SWIFT): $(SWIFT_HEADER)
$(SEES_SWIFT): CPPFLAGS += -I$(GEN)
SWIFT_LINK = -L$(shell xcrun --sdk macosx --show-sdk-path)/usr/lib/swift
INTERFACE := $(SWIFT_DIR)/skyroom-interface
$(INTERFACE): $(INTERFACE_OBJ) $(FILES_STAMP)
	$(MAC_LINK) $(INTERFACE_OBJ) $(SKYROOMD_LINK) $(SWIFT_LINK) -o $@

# A build is "SkyRoom Dev", an app of its own beside the SkyRoom a person has installed. `make RELEASE=1`, for tools/publish and the
# release workflow, makes that one, as resources/Info.plist has it, from the same programs but for the interface's optimized Swift.
KIND     := $(BUILD)$(if $(RELEASE),/release)
APP_INFO := $(KIND)/Info.plist
$(APP_INFO): resources/Info.plist src/host/host.mk
	@mkdir -p $(@D) && cp $< $@
ifndef RELEASE
	@plutil -replace CFBundleIdentifier -string com.tabonx.dev.skyroom $@ && plutil -replace CFBundleName -string "SkyRoom Dev" $@
	@plutil -insert SRKind -string Dev $@ && plutil -insert LSHasLocalizedDisplayName -bool true $@
# Finder and the Dock show another name than the folder's only when it is a localized one.
APP_NAMES := $(KIND)/InfoPlist.strings
$(APP_NAMES): $(APP_INFO)
	@echo "CFBundleDisplayName = \"$$(plutil -extract CFBundleName raw $<)\";" > $@
endif

# App icon: the Icon Composer document compiled into Assets.car (Liquid Glass icon) and AppIcon.icns (fallback). SkyRoom Dev's
# has another color, and Xcode 26's actool can't read what Xcode 27 writes in it (mk/icon.py).
XCODE_MAJOR = $(shell $(if $(DEVELOPER_DIR),DEVELOPER_DIR=$(DEVELOPER_DIR)) xcodebuild -version | awk 'NR==1 { split($$2, v, "."); print v[1] }')
ICON     := $(KIND)/icon
ICON_SRC := resources/AppIcon.icon
ICON_DOC := $(KIND)/icon-src/AppIcon.icon
ICON_ASSETS := $(shell find $(ICON_SRC)/Assets -type f ! -name .DS_Store | sed 's/ /\\ /g')
$(ICON_DOC)/icon.json: $(ICON_SRC)/icon.json $(ICON_ASSETS) mk/icon.py
	@rm -rf $(ICON_DOC) && mkdir -p $(ICON_DOC) && cp -R $(ICON_SRC)/Assets $(ICON_DOC)/
	@python3 mk/icon.py $< $@ $(XCODE_MAJOR) $(if $(RELEASE),,dev)
$(ICON)/Assets.car: $(ICON_DOC)/icon.json $(FLAGS_STAMP)
	@mkdir -p $(ICON)
	xcrun actool --output-format human-readable-text $(abspath $(ICON_DOC)) --compile $(abspath $(ICON)) --platform macosx --minimum-deployment-target 14.0 --app-icon AppIcon \
	  --output-partial-info-plist $(abspath $(ICON))/partial.plist

# SkyRoom.app: the interface, the server, the skyroom helper, simns, the sim-side libraries and the agent
# skill (mk/bundle.sh assembles and signs it). Made again only when one of those
# changed: the bundle's time is when it was last made.
APP := $(KIND)/SkyRoom.app
MENU_BAR_ICONS := resources/MenuBarTemplate.svg resources/MenuBarTroubleTemplate.svg
SKILL_FILES := $(shell find skills -type f ! -name .DS_Store)
# The server is an app of its own inside SkyRoom.app, so that opening SkyRoom never reaches it, and it has the Dock icon of the
# app it runs. The Dock calls it by its folder's name.
SERVER_INFO := $(KIND)/server/Info.plist
$(SERVER_INFO): $(APP_INFO)
	@mkdir -p $(@D) && cp $< $@
	@plutil -replace CFBundleIdentifier -string $$(plutil -extract CFBundleIdentifier raw $<).server $@ && plutil -remove CFBundleDocumentTypes $@
	@plutil -insert LSUIElement -bool true $@   # else it flashes in the Dock at each start, before main.m says so
$(APP): $(APP_INFO) $(APP_NAMES) $(SERVER_INFO) $(ICON)/Assets.car $(BIN)/skyroomd $(INTERFACE) $(BIN)/skyroom $(BIN)/simbox $(BIN)/simns $(SIMLIBS) \
        $(LIB)/mac.dylib $(LIB)/xctest-mac.dylib $(SKILL_FILES) $(MENU_BAR_ICONS) mk/bundle.sh
	@SIGN="$(SIGN)" mk/bundle.sh $@ \
	  Contents/Info.plist=$(APP_INFO) \
	  Contents/MacOS/SkyRoom=$(INTERFACE) \
	  Contents/Helpers/=$(BIN)/skyroom \
	  Contents/Helpers/SkyRoom.app/Contents/Info.plist=$(SERVER_INFO) \
	  Contents/Helpers/SkyRoom.app/Contents/MacOS/SkyRoom=$(BIN)/skyroomd \
	  Contents/Helpers/SkyRoom.app/Contents/Resources/=$(ICON)/AppIcon.icns \
	  $(if $(APP_NAMES),$(foreach d,Contents Contents/Helpers/SkyRoom.app/Contents,$(d)/Resources/en.lproj/=$(APP_NAMES))) \
	  Contents/Helpers/=$(BIN)/simbox \
	  $(foreach f,$(ICON)/Assets.car $(ICON)/AppIcon.icns $(MENU_BAR_ICONS) skills,Contents/Resources/=$(f)) \
	  $(foreach f,$(BIN)/simns $(SIMLIBS) $(LIB)/mac.dylib $(LIB)/xctest-mac.dylib,Contents/Resources/lib/=$(f))
	@touch $@

# simbox: starts an app confined by a sandbox profile (docs/reference.md)
SIMBOX_OBJ := $(call mac_objs,src/host/simbox/simbox.c)
$(BIN)/simbox: $(SIMBOX_OBJ) | $(BIN)
	$(MAC_LINK) $^ -o $@

# skyroom: the command line, a client of the server's socket (include/skyroomd_proto.h)
SKYROOM_OBJ := $(call mac_objs,$(wildcard src/host/skyroom/*.m src/host/skyroom/*/*.m)) $(RUNNING_OBJ) $(PNG_OBJ)
$(OBJ)/mac/src/host/skyroom/%.o: CFLAGS += -Wall
$(OBJ)/mac/src/host/skyroom/%.o: CPPFLAGS += -Isrc/host
$(OBJ)/mac/src/host/skyroom/diff.o: CFLAGS += -O2
$(OBJ)/mac/src/host/skyroom/capture/capture.o: CPPFLAGS += -I$(GEN)
$(OBJ)/mac/src/host/skyroom/capture/capture.o: $(GEN)/capture.h
$(GEN)/capture.h: src/host/skyroom/capture/capture.html
	@mkdir -p $(@D)
	@(cd $(dir $<) && xxd -i $(notdir $<)) > $@.tmp && mv $@.tmp $@

$(BIN)/skyroom: $(SKYROOM_OBJ) $(FILES_STAMP) | $(BIN)
	$(MAC_LINK) $(SKYROOM_OBJ) -framework Foundation -framework CoreGraphics -framework CoreServices -framework CoreText -framework ImageIO -lz -o $@

OBJS += $(SKYROOMD_OBJ) $(INTERFACE_OBJ) $(SKYROOM_OBJ) $(SIMBOX_OBJ)

