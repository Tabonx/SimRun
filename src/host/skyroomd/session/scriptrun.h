// scriptrun.h — one script running in an app (the script module, protocol.h SR_MSG_SCRIPT_*).
#pragma once
#import <Foundation/Foundation.h>
#include <mach/mach.h>

@class SRSession;

@interface SRScriptRun : NSObject
// `output` is called on a background queue: with each console line ("log") and probable mistake ("warning"), with
// SR_SCRIPT_FLAG_FILMED where it puts a finger or the mouse ("pointer"), with
// SR_SCRIPT_FLAG_SNAPSHOT the screen as text once the script has ended and the UI has settled ("snapshot"), then once
// with the outcome: "result" (the script's value, possibly empty), "exception" (it threw, or was cancelled), "gone"
// (the app went away first) or "stuck" (it was cancelled, and the app doesn't react). nil if the app's port is dead.
- (instancetype)initWithSource:(NSString *)source flags:(uint32_t)flags scriptPort:(mach_port_t)scriptPort
                        output:(void (^)(NSString *key, NSString *text))output;
// Ends the script wherever it is; `reason` becomes its exception. nil: nobody is interested in it any more.
- (void)cancel:(NSString *)reason;
// Tells the script what became of the screenshot it asked for: the "id" of the "screenshot" output (JSON { id, path }),
// and the file or why there is none.
- (void)answerScreenshot:(id)ident path:(NSString *)path error:(NSString *)error;
@property (atomic, readonly) BOOL running;   // its outcome isn't known yet
@end

// What a script returns, on the main thread: nil if it throws, or the app doesn't answer within 8 s.
void SRAskApp(SRSession *session, NSString *source, void (^done)(id answer));
