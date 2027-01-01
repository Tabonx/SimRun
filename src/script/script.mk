# src/script/script.mk — the script engine of `skyroom eval` (docs/scripting.md), compiled into the library that SkyRoom inserts
# into an app. It knows no platform: what it takes from one is in platform.h.
SCRIPT_DIR := src/script
SCRIPT_SRC := $(wildcard $(SCRIPT_DIR)/*.m)

# js/*.js are embedded as C arrays (xxd -i: core.js -> core_js[])
$(GEN)/script_js.h: $(wildcard $(SCRIPT_DIR)/js/*.js) $(FILES_STAMP)
	@mkdir -p $(@D)
	@(cd $(SCRIPT_DIR)/js && for f in *.js; do xxd -i $$f; done) > $@.tmp && mv $@.tmp $@
SCRIPT_CONTEXT := $(call sim_objs,$(SCRIPT_DIR)/context.m) $(call mac_objs,$(SCRIPT_DIR)/context.m)
$(SCRIPT_CONTEXT): $(GEN)/script_js.h
$(SCRIPT_CONTEXT): CPPFLAGS += -I$(GEN)
$(call sim_objs,$(SCRIPT_DIR)/inspect.m) $(call mac_objs,$(SCRIPT_DIR)/inspect.m): CPPFLAGS += -Isrc/sim/common

# For src/mac/mac.mk.
SCRIPT_MAC := $(call mac_objs,$(SCRIPT_SRC))
