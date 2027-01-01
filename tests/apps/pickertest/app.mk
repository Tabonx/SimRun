PickerTest_DIR   := tests/apps/pickertest
PickerTest_SRC   := $(PickerTest_DIR)/main.m
PickerTest_CC    := $(SIMCC)
PickerTest_FLAGS := -framework UIKit -framework UniformTypeIdentifiers
$(eval $(call test_app,PickerTest))
