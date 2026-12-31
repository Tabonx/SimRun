# src/keychain/keychain.mk — the fake keychain (docs/keychain.md), compiled into the library that SkyRoom inserts into an app.
KEYCHAIN_SRC := src/keychain/secitem.m

# For src/mac/mac.mk.
KEYCHAIN_MAC := $(call mac_objs,$(KEYCHAIN_SRC))
