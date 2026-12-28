# src/host/host.mk — the Mac side: SimRun.app (simrund, the server and the interface, with everything it carries) and the
# simrun command line.

# make REMOTE=0 leaves out remote control, and so the download of WebRTC. The stamp relinks simrund after a switch.
REMOTE       ?= 1
REMOTE_STAMP := $(OBJ)/remote-$(REMOTE)
$(REMOTE_STAMP):
	@mkdir -p $(@D) && rm -f $(OBJ)/remote-* && touch $@

# Google's WebRTC, for remote control (remote.md): prebuilt for macOS by github.com/stasel/WebRTC, downloaded into
# vendor/ and checked against its checksum (mk/fetch-webrtc.sh). SimRun links it, and carries it, without its headers,
# in Contents/Frameworks.
WEBRTC_VERSION := 154.0.0
WEBRTC_ZIP     := WebRTC-M154.xcframework.zip
WEBRTC_SHA256  := a2bcdda93578c82452ceb6e49d54a2746e1bcb4caf7c2fa601ffac8028b58c16
WEBRTC         := vendor/WebRTC.framework
WEBRTC_STAMP   := vendor/.webrtc-$(WEBRTC_VERSION)
$(WEBRTC_STAMP): mk/fetch-webrtc.sh
	@rm -f vendor/.webrtc-*
	@mk/fetch-webrtc.sh $(WEBRTC_VERSION) $(WEBRTC_ZIP) $(WEBRTC_SHA256) $(WEBRTC) && touch $@
$(BUILD)/WebRTC.framework: $(WEBRTC_STAMP)
	@rm -rf $@ && ditto $(WEBRTC) $@
	@cd $@ && rm -rf Headers Modules Versions/A/Headers Versions/A/Modules

# simrund, one folder per part: server/ (the process: SRServer, its menus and clients), device/ (the simulated iPhone and
# Apple Watch: runtimes, device types, data containers, pairing), sim2host/ (the Mac-side services each simns publishes
# to the apps), apps/ (the builds and data of apps), session/ (a running app), interface/ (the other process), hub/ (its
# window), run/ (how a person starts an app), inspector/ (what a person sees and changes beside a run's window) and
# remote/ (remote control); imports across folders name the folder. It finds WebRTC.framework in the app's Frameworks, or in
# vendor/ when run as build/bin/simrund.
SIMRUND_SRC := $(wildcard src/host/simrund/*/*.m)
ifeq ($(REMOTE),0)
SIMRUND_SRC := $(filter-out src/host/simrund/remote/%,$(SIMRUND_SRC)) src/host/simrund/remote/none.m
else
SIMRUND_SRC := $(filter-out %/remote/none.m,$(SIMRUND_SRC))
REMOTE_NEEDS := $(WEBRTC_STAMP)
REMOTE_LINK  := -Fvendor -framework WebRTC
REMOTE_PARTS := Contents/Resources/=resources/remote.html Contents/Frameworks/=$(BUILD)/WebRTC.framework
endif
# running/ (what runs on this Mac: running.h) is shared with simrun
RUNNING_OBJ := $(call mac_objs,src/host/running/running.m)
# png/ (screenshots as files: png.h) too
PNG_OBJ := $(call mac_objs,src/host/png/png.m)
$(PNG_OBJ): CFLAGS += -O2 -Wall
SIMRUND_OBJ := $(call mac_objs,$(SIMRUND_SRC) src/sim/shims/template/dyld.c src/sim/shims/template/loading.c) $(RUNNING_OBJ) $(PNG_OBJ)
$(OBJ)/mac/src/host/simrund/%.o: CPPFLAGS += -Isrc/host/simrund -Isrc/host -Isrc/sim/shims/template -Fvendor
$(filter $(OBJ)/mac/src/host/simrund/remote/%,$(SIMRUND_OBJ)): | $(REMOTE_NEEDS)
SIMRUND_LINK := $(REMOTE_LINK) -framework Cocoa -framework QuartzCore -framework IOSurface -framework Metal \
  -framework UniformTypeIdentifiers -framework ImageIO -framework AVFoundation -framework CoreMedia -framework CoreImage \
  -framework VideoToolbox -framework IOKit -framework Security \
  -framework SystemConfiguration -framework Network -framework UserNotifications -framework CoreVideo -lz
$(BIN)/simrund: $(SIMRUND_OBJ) $(REMOTE_STAMP) $(REMOTE_NEEDS) | $(BIN)
	$(MAC_LINK) $(SIMRUND_OBJ) $(SIMRUND_LINK) \
	  -Wl,-rpath,@executable_path/../Frameworks -Wl,-rpath,@executable_path/../../../../Frameworks -Wl,-rpath,@executable_path/../../vendor -o $@

# A build is "SimRun Dev", an app of its own beside the SimRun a person has installed. `make RELEASE=1`, for tools/publish and the
# release workflow, makes that one, as resources/Info.plist has it, from the same programs.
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
XCODE_MAJOR := $(shell $(if $(DEVELOPER_DIR),DEVELOPER_DIR=$(DEVELOPER_DIR)) xcodebuild -version | awk 'NR==1 { split($$2, v, "."); print v[1] }')
ICON     := $(KIND)/icon
ICON_SRC := resources/AppIcon.icon
ICON_DOC := $(KIND)/icon-src/AppIcon.icon
ICON_ASSETS := $(shell find $(ICON_SRC)/Assets -type f ! -name .DS_Store | sed 's/ /\\ /g')
$(ICON_DOC)/icon.json: $(ICON_SRC)/icon.json $(ICON_ASSETS) mk/icon.py
	@rm -rf $(ICON_DOC) && mkdir -p $(ICON_DOC) && cp -R $(ICON_SRC)/Assets $(ICON_DOC)/
	@python3 mk/icon.py $< $@ $(XCODE_MAJOR) $(if $(RELEASE),,dev)
$(ICON)/Assets.car: $(ICON_DOC)/icon.json
	@mkdir -p $(ICON)
	xcrun actool $(abspath $(ICON_DOC)) --compile $(abspath $(ICON)) --platform macosx --minimum-deployment-target 14.0 --app-icon AppIcon \
	  --output-partial-info-plist $(abspath $(ICON))/partial.plist >/dev/null

# SimRun.app: the executable, the simrun helper, simns, the sim-side libraries, the agent skill, the
# remote-control page and WebRTC.framework (mk/bundle.sh assembles and signs it). Made again only when one of those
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
$(APP): $(APP_INFO) $(APP_NAMES) $(SERVER_INFO) $(ICON)/Assets.car $(BIN)/simrund $(BIN)/simrun $(BIN)/simbox $(BIN)/simns $(SIMLIBS) \
        $(WATCHLIBS) $(SKILL_FILES) $(foreach p,$(REMOTE_PARTS),$(lastword $(subst =, ,$(p)))) mk/bundle.sh
	@SIGN="$(SIGN)" mk/bundle.sh $@ \
	  Contents/Info.plist=$(APP_INFO) \
	  Contents/MacOS/SimRun=$(BIN)/simrund \
	  Contents/Helpers/=$(BIN)/simrun \
	  Contents/Helpers/SimRun.app/Contents/Info.plist=$(SERVER_INFO) \
	  Contents/Helpers/SimRun.app/Contents/MacOS/SimRun=$(BIN)/simrund \
	  Contents/Helpers/SimRun.app/Contents/Resources/=$(ICON)/AppIcon.icns \
	  $(if $(APP_NAMES),$(foreach d,Contents Contents/Helpers/SimRun.app/Contents,$(d)/Resources/en.lproj/=$(APP_NAMES))) \
	  Contents/Helpers/=$(BIN)/simbox \
	  $(foreach f,$(ICON)/Assets.car $(ICON)/AppIcon.icns skills,Contents/Resources/=$(f)) \
	  $(foreach f,$(BIN)/simns $(SIMLIBS),Contents/Resources/lib/=$(f)) \
	  $(foreach f,$(WATCHLIBS),Contents/Resources/lib/watchos/=$(f)) \
	  $(REMOTE_PARTS)
	@touch $@
	@echo "built $@"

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

$(BIN)/simrun: $(SIMRUN_OBJ) | $(BIN)
	$(MAC_LINK) $^ -framework Foundation -framework CoreGraphics -framework CoreServices -framework CoreText -framework ImageIO -lz -o $@

OBJS += $(SIMRUND_OBJ) $(SIMRUN_OBJ) $(SIMBOX_OBJ)

