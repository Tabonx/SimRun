# src/reload/reload.mk — new code into a running app (docs/hot-reload.md), compiled into the library that SkyRoom inserts into an app.
RELOAD_SRC := $(wildcard src/reload/*.m)

# For src/mac/mac.mk.
RELOAD_MAC := $(call mac_objs,$(RELOAD_SRC))
