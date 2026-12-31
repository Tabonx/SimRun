# src/log/log.mk — what an app writes with Logger, compiled into the library that SkyRoom inserts into an app.
LOG_SRC := src/log/log.m

# For src/mac/mac.mk.
LOG_MAC := $(call mac_objs,$(LOG_SRC))
