DragTest_DIR   := tests/apps/dragtest
DragTest_SRC   := $(DragTest_DIR)/main.m
DragTest_CC    := $(SIMCC)
DragTest_FLAGS := -framework UIKit -framework CoreGraphics
$(eval $(call test_app,DragTest))
