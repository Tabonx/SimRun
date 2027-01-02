// app.h — app.dylib's modules: one per folder of shims/app, started in this order by app.m.
#pragma once
#import "common.h"

typedef enum {
  SRModuleLocale,       // locale/: the Mac's language & region; first, before the others read preferences
  SRModuleSettings,     // settings/: appearance, text size, orientation, ...; before scenes, which starts with them
  SRModuleContainer,    // container/
  SRModuleRender,       // render/: the in-process render server; before scenes, which UIKit asks for the display
  SRModuleSystem,       // system/: what iOS does to an app (skyroom openurl, background, push…); before scenes, which asks it
                        // what the app is launched with
  SRModuleHealth,       // system/health.m: that there is no Health
  SRModuleScenes,       // scenes/
  SRModuleStatusBar,    // statusbar/: SpringBoard's status bar, above the scene
  SRModuleKeyboard,     // keyboard/: the on-screen keyboard's window, above the scene
  SRModuleHID,          // hid/
  SRModuleTextInput,    // textinput/: the input method, text into the focused text input
  SRModulePasteboard,   // pboard/
  SRModuleDrag,         // drag/
  SRModuleDocPicker,    // docpicker/
  SRModuleKeychain,     // keychain/
  SRModuleNetwork,      // http/: HTTP requests recorded, replayed, routed by scripts
  SRModuleWebKit,       // webkit/
  SRModuleScript,       // script/
  SRModuleTCC,          // tcc/: privacy permissions; before the modules that register services with it
  SRModuleAudio,        // audio/: muting and the microphone
  SRModuleCamera,       // camera/: AVFoundation capture and UIImagePickerController(.camera)
  SRModuleMotion,       // motion/: CMMotionManager from the Mac's accelerometer and gyroscope
  SRModuleReload,       // src/reload/: new code into the running app
  SRModuleSpringBoard,  // springboard/: the runtime's SpringBoard, for what it shows above the app
  SRModuleCount
} SRModuleID;

// Whether `module` runs in this process: its roles include this one and its *_DISABLE variable isn't set. A module's
// interposers pass their calls on when it doesn't: every interposer in app.dylib is live wherever app.dylib is loaded.
// (Nor do interposers see calls made from inside app.dylib: a module can't count on another's interposer.)
SR_HIDDEN BOOL SRModuleOn(SRModuleID module);

// Runs `hook` once, before the class of this name gets its first message, or now if it has had one. Its framework may be
// loaded late, by the app's first use.
SR_HIDDEN void SRWhenUsed(const char *name, void (^hook)(Class class));

SR_HIDDEN void SRLocaleStart(void);
SR_HIDDEN void SRSettingsStart(void);
SR_HIDDEN void SRContainerStart(void);
SR_HIDDEN BOOL SRInstallApplicationRecord(void);   // system/record.m: NO on an iOS without such records
SR_HIDDEN void SRRenderStart(void);
SR_HIDDEN void SRSystemStart(void);
SR_HIDDEN void SRHealthStart(void);
SR_HIDDEN void SRScenesStart(void);
SR_HIDDEN void SRStatusBarStart(void);
SR_HIDDEN void SRKeyboardStart(void);
SR_HIDDEN void SRHIDStart(void);
SR_HIDDEN void SRTextInputStart(void);
SR_HIDDEN void SRPasteboardStart(void);
SR_HIDDEN void SRDragStart(void);
SR_HIDDEN void SRDocPickerStart(void);
SR_HIDDEN void SRKeychainStart(void);
SR_HIDDEN void SRNetworkStart(void);
SR_HIDDEN void SRWebKitStart(void);
SR_HIDDEN BOOL SRPagesPlay(void);   // sound: the app's audio session doesn't know. The answer is that of the call before
SR_HIDDEN void SRScriptStart(void);
SR_HIDDEN void SRTCCStart(void);
SR_HIDDEN void SRAudioStart(void);
SR_HIDDEN void SRCameraStart(void);
SR_HIDDEN void SRMotionStart(void);
SR_HIDDEN void SRSpringBoardStart(void);

// script/ui.m: SimFramebuffer's count of the frames presented so far, or NULL.
SR_HIDDEN uint64_t (*SRFrameCountFunction(void))(void);
