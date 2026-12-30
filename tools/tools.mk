# tools/tools.mk — tools for working on SkyRoom (not part of SkyRoom.app).

TOOLS := $(BIN)/hostinput
$(BIN)/hostinput: tools/hostinput.swift | $(BIN)
	$(MACSWIFT) $< -o $@
