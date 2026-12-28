# src/host/host.mk — the Mac side: SimRun.app (simrund, the server and the interface, with everything it carries) and the
# simrun command line.

# The Mac side of SimRun is two programs: the server, simrund, and the interface, simrun-interface, which a person opens. One
# folder per part: server/ (the process: SRServer, its menus and clients), device/ (the simulated iPhone: runtimes, device
# types, data containers), sim2host/ (the Mac-side services each simns publishes to the apps), apps/ (the builds and data of
# apps), session/ (a running app), inspector/ (what a person sees and changes beside a run's window), and for the interface
# interface/, hub/ (its window) and run/ (how a person starts an app); imports across folders name the folder.
SIMRUND := src/host/simrund
INTERFACE_ONLY := $(filter-out %/interface/shared.m %/hub/watch.m %/hub/presentation.m %/hub/simdevice.m %/run/question.m,\
  $(wildcard $(foreach d,interface hub run,$(SIMRUND)/$(d)/*.m)))
SIMRUND_SRC := $(filter-out $(INTERFACE_ONLY),$(wildcard $(SIMRUND)/*/*.m))
# running/ (what runs on this Mac: running.h) is shared with simrun
RUNNING_OBJ := $(call mac_objs,src/host/running/running.m)
# png/ (screenshots as files: png.h) too
PNG_OBJ := $(call mac_objs,src/host/png/png.m)
$(PNG_OBJ): CFLAGS += -O2 -Wall
SIMRUND_OBJ := $(call mac_objs,$(SIMRUND_SRC) src/sim/shims/template/dyld.c src/sim/shims/template/loading.c) $(RUNNING_OBJ) $(PNG_OBJ)
$(OBJ)/mac/src/host/simrund/%.o: CPPFLAGS += -Isrc/host/simrund -Isrc/host -Isrc/sim/shims/template
SIMRUND_LINK := -framework Cocoa -framework QuartzCore -framework IOSurface -framework Metal \
  -framework UniformTypeIdentifiers -framework ImageIO -framework AVFoundation -framework CoreMedia -framework CoreImage \
  -framework VideoToolbox -framework IOKit -framework Security \
  -framework SystemConfiguration -framework UserNotifications -framework CoreVideo -lz
$(BIN)/simrund: $(SIMRUND_OBJ) $(FILES_STAMP) | $(BIN)
	$(MAC_LINK) $(SIMRUND_OBJ) $(SIMRUND_LINK) -o $@

# The interface's Swift is one module, which sees the Objective-C through swift.h and is seen by it through SimRun-Swift.h.
# That header is only replaced when it says something else, so that an edit in Swift compiles no Objective-C. swiftc compiles
# again only what an edit in Swift can change. It doesn't see one in the headers, but it compiles all when a flag changes:
# the hash of swift.pch, which is made again only when a header that swift.h reads changes.
SWIFT_SRC := $(wildcard $(foreach d,interface hub run,$(SIMRUND)/$(d)/*.swift))
SWIFT_DIR := $(OBJ)/mac/swift$(if $(RELEASE),-release)
SWIFT_OBJ := $(patsubst %.swift,$(SWIFT_DIR)/%.o,$(notdir $(SWIFT_SRC)))
SWIFT_HEADER := $(GEN)/SimRun-Swift.h
SWIFTFLAGS := -swift-version 6 -default-isolation MainActor
SWIFT_PCH := $(OBJ)/mac/$(SIMRUND)/interface/swift.pch
$(SWIFT_PCH): $(SIMRUND)/interface/swift.h $(FLAGS_STAMP)
	@mkdir -p $(@D)
	$(MAC_CLANG) $(OBJCFLAGS) $(CPPFLAGS) -I$(SIMRUND) -Isrc/host $(DEPFLAGS) -x objective-c-header -c $< -o $@
-include $(SWIFT_PCH:.pch=.d)
$(SWIFT_DIR)/built: $(SWIFT_SRC) $(SWIFT_PCH) $(FLAGS_STAMP) $(FILES_STAMP)
	@mkdir -p $(@D) $(GEN) && touch $@.new   # as old as what it reads, for an edit that comes meanwhile
	@{ echo '{"": {"swift-dependencies": "$(SWIFT_DIR)/module.swiftdeps"}'; for f in $(basename $(SWIFT_SRC)); do \
	  o=$(SWIFT_DIR)/$${f##*/}; echo ",\"$$f.swift\": {\"object\": \"$$o.o\", \"swift-dependencies\": \"$$o.swiftdeps\"}"; done; echo '}'; } > $(SWIFT_DIR)/files.json
	$(MACSWIFT) $(SWIFTFLAGS) -DC$$(md5 -q $(SWIFT_PCH)) -module-name SimRun -parse-as-library -j8 -disable-bridging-pch -incremental -output-file-map $(SWIFT_DIR)/files.json \
	  -c $(SWIFT_SRC) -Iinclude -I$(SIMRUND) -Isrc/host -import-objc-header $(SIMRUND)/interface/swift.h -emit-module-path $(SWIFT_DIR)/SimRun.swiftmodule \
	  -emit-objc-header-path $(SWIFT_HEADER).new
	@cmp -s $(SWIFT_HEADER).new $(SWIFT_HEADER) || cp $(SWIFT_HEADER).new $(SWIFT_HEADER)
	@mv $@.new $@
$(SWIFT_OBJ) $(SWIFT_HEADER): $(SWIFT_DIR)/built ;

INTERFACE_OBJ := $(call mac_objs,$(INTERFACE_ONLY) $(addprefix $(SIMRUND)/,interface/shared.m hub/watch.m hub/presentation.m \
  hub/simdevice.m run/question.m session/stateview.m sim2host/camerahost.m) $(wildcard $(SIMRUND)/apps/*.m $(SIMRUND)/device/*.m)) \
  $(RUNNING_OBJ) $(SWIFT_OBJ)
SEES_SWIFT := $(addprefix $(OBJ)/mac/$(SIMRUND)/,interface/interface.o hub/hub.o hub/apppage.o)
$(SEES_SWIFT): $(SWIFT_HEADER)
$(SEES_SWIFT): CPPFLAGS += -I$(GEN)
SWIFT_LINK = -L$(shell xcrun --sdk macosx --show-sdk-path)/usr/lib/swift
INTERFACE := $(SWIFT_DIR)/simrun-interface
$(INTERFACE): $(INTERFACE_OBJ) $(FILES_STAMP)
	$(MAC_LINK) $(INTERFACE_OBJ) $(SIMRUND_LINK) $(SWIFT_LINK) -o $@

# A build is "SimRun Dev", an app of its own beside the SimRun a person has installed. `make RELEASE=1`, for tools/publish and the
# release workflow, makes that one, as resources/Info.plist has it, from the same programs but for the interface's optimized Swift.
KIND     := $(BUILD)$(if $(RELEASE),/release)
APP_INFO := $(KIND)/Info.plist
$(APP_INFO): resources/Info.plist src/host/host.mk
	@mkdir -p $(@D) && cp $< $@
ifndef RELEASE
	@plutil -replace CFBundleIdentifier -string dev.simrun.dev $@ && plutil -replace CFBundleName -string "SimRun Dev" $@
	@plutil -insert SRKind -string Dev $@ && plutil -insert LSHasLocalizedDisplayName -bool true $@
# Finder and the Dock show another name than the folder's only when it is a localized one.
APP_NAMES := $(KIND)/InfoPlist.strings
$(APP_NAMES): $(APP_INFO)
	@echo "CFBundleDisplayName = \"$$(plutil -extract CFBundleName raw $<)\";" > $@
endif

# App icon: the Icon Composer document compiled into Assets.car (Liquid Glass icon) and AppIcon.icns (fallback). SimRun Dev's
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

# SimRun.app: the interface, the server, the simrun helper, simns, the sim-side libraries and the agent
# skill (mk/bundle.sh assembles and signs it). Made again only when one of those
# changed: the bundle's time is when it was last made.
APP := $(KIND)/SimRun.app
SKILL_FILES := $(shell find skills -type f ! -name .DS_Store)
# The server is an app of its own inside SimRun.app, so that opening SimRun never reaches it, and it has the Dock icon of the
# app it runs. The Dock calls it by its folder's name.
SERVER_INFO := $(KIND)/server/Info.plist
$(SERVER_INFO): $(APP_INFO)
	@mkdir -p $(@D) && cp $< $@
	@plutil -replace CFBundleIdentifier -string $$(plutil -extract CFBundleIdentifier raw $<).server $@ && plutil -remove CFBundleDocumentTypes $@
	@plutil -insert LSUIElement -bool true $@   # else it flashes in the Dock at each start, before main.m says so
$(APP): $(APP_INFO) $(APP_NAMES) $(SERVER_INFO) $(ICON)/Assets.car $(BIN)/simrund $(INTERFACE) $(BIN)/simrun $(BIN)/simbox $(BIN)/simns $(SIMLIBS) \
        $(SKILL_FILES) mk/bundle.sh
	@SIGN="$(SIGN)" mk/bundle.sh $@ \
	  Contents/Info.plist=$(APP_INFO) \
	  Contents/MacOS/SimRun=$(INTERFACE) \
	  Contents/Helpers/=$(BIN)/simrun \
	  Contents/Helpers/SimRun.app/Contents/Info.plist=$(SERVER_INFO) \
	  Contents/Helpers/SimRun.app/Contents/MacOS/SimRun=$(BIN)/simrund \
	  Contents/Helpers/SimRun.app/Contents/Resources/=$(ICON)/AppIcon.icns \
	  $(if $(APP_NAMES),$(foreach d,Contents Contents/Helpers/SimRun.app/Contents,$(d)/Resources/en.lproj/=$(APP_NAMES))) \
	  Contents/Helpers/=$(BIN)/simbox \
	  $(foreach f,$(ICON)/Assets.car $(ICON)/AppIcon.icns skills,Contents/Resources/=$(f)) \
	  $(foreach f,$(BIN)/simns $(SIMLIBS),Contents/Resources/lib/=$(f))
	@touch $@

# simbox: starts an app confined by a sandbox profile (docs/reference.md)
SIMBOX_OBJ := $(call mac_objs,src/host/simbox/simbox.c)
$(BIN)/simbox: $(SIMBOX_OBJ) | $(BIN)
	$(MAC_LINK) $^ -o $@

# simrun: the command line, a client of the server's socket (include/simrund_proto.h)
SIMRUN_OBJ := $(call mac_objs,$(wildcard src/host/simrun/*.m src/host/simrun/*/*.m)) $(RUNNING_OBJ) $(PNG_OBJ)
$(OBJ)/mac/src/host/simrun/%.o: CFLAGS += -Wall
$(OBJ)/mac/src/host/simrun/%.o: CPPFLAGS += -Isrc/host
$(OBJ)/mac/src/host/simrun/diff.o: CFLAGS += -O2
$(OBJ)/mac/src/host/simrun/capture/capture.o: CPPFLAGS += -I$(GEN)
$(OBJ)/mac/src/host/simrun/capture/capture.o: $(GEN)/capture.h
$(GEN)/capture.h: src/host/simrun/capture/capture.html
	@mkdir -p $(@D)
	@(cd $(dir $<) && xxd -i $(notdir $<)) > $@.tmp && mv $@.tmp $@

$(BIN)/simrun: $(SIMRUN_OBJ) $(FILES_STAMP) | $(BIN)
	$(MAC_LINK) $(SIMRUN_OBJ) -framework Foundation -framework CoreGraphics -framework CoreServices -framework CoreText -framework ImageIO -lz -o $@

OBJS += $(SIMRUND_OBJ) $(INTERFACE_OBJ) $(SIMRUN_OBJ) $(SIMBOX_OBJ)

