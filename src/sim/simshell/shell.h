// shell.h — the keys of simshell's file: one BSXPCCoder message, whose values are UIKit's own objects.
#pragma once
#define SR_SHELL_EDGES          @"edges"           // UISApplicationSupportDisplayEdgeInfo
#define SR_SHELL_SENSOR_AREA    @"sensorArea"      // UISDisplaySingleRectShape: the Dynamic Island (absent without one)
#define SR_SHELL_DEVICE         @"device"          // UISDeviceContext
#define SR_SHELL_SAFE_AREA      @"safeArea"        // _UISceneSafeAreaEdgeInsetResolver
#define SR_SHELL_BAR_SIZES      @"barSizes"        // _UISceneBarSizeClassResolver
#define SR_SHELL_BAR_ALIGNMENTS @"barAlignments"   // _UISceneBarAlignmentsResolver
#define SR_SHELL_VERSION 1   // part of the cached file's name: raise it when simshell writes something else
