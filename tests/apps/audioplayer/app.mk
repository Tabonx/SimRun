AudioPlayer_DIR := tests/apps/audioplayer
AudioPlayer_SRC := $(AudioPlayer_DIR)/AudioPlayer.swift
AudioPlayer_CC  := $(call IOS_SWIFT,17.0)
$(eval $(call test_app,AudioPlayer))
