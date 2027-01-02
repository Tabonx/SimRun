// shell.h — the keys of simshell's file: one BSXPCCoder message, whose values are UIKit's own objects.
#pragma once
#define SR_SHELL_EDGES          @"edges"           // UISApplicationSupportDisplayEdgeInfo
#define SR_SHELL_SENSOR_AREA    @"sensorArea"      // UISDisplaySingleRectShape: the Dynamic Island (absent without one)
#define SR_SHELL_DEVICE         @"device"          // UISDeviceContext
#define SR_SHELL_SAFE_AREA      @"safeArea"        // _UISceneSafeAreaEdgeInsetResolver
#define SR_SHELL_SAFE_CORNERS   @"safeCorners"     // _UISceneSafeAreaCornerInsetResolver (a status bar in the corner)
#define SR_SHELL_BAR_POSITIONS  @"barPositions"    // _UISceneBarPositionResolver (bars at the side)
#define SR_SHELL_VERTICAL_BARS  @"verticalBars"    // NSNumber
#define SR_SHELL_BAR_SIZES      @"barSizes"        // _UISceneBarSizeClassResolver
#define SR_SHELL_BAR_ALIGNMENTS @"barAlignments"   // _UISceneBarAlignmentsResolver
#define SR_SHELL_CORNERS        @"corners"         // BSCornerRadiusConfiguration, when they differ
#define SR_SHELL_WIDTH_CLASS    @"widthClass"      // _UIUserInterfaceSizeClassResolver, where UIKit's own is wrong
#define SR_SHELL_REGIONS        @"regions-%ld-%d-%d"   // [_UISceneRegion], by interface orientation, whether the status bar is hidden and whether the fold divides the screen
#define SR_SHELL_INNER          @"inner-"          // before those from safeArea on: for the screen inside a phone that folds
#define SR_SHELL_VERSION 5   // part of the cached file's name: raise it when simshell writes something else

typedef NS_ENUM(NSUInteger, SRRegionType) { SRRegionExclusion = 1, SRRegionSurface, SRRegionBoundary };   // of a _UISceneRegion
