// client.h — what skyroom's commands share: reaching SkyRoom over its socket, printing (text, or JSON with --json) and exit statuses.
#pragma once
#import <Foundation/Foundation.h>
#import "command.h"
#include "skyroomd_proto.h"

// skyroom's exit statuses (docs/reference.md); `run` without --detach exits with the app's.
enum { kOK = 0, kFailed = 1, kUsage = 2, kNotRunning = 3, kNoSuchApp = 4, kTimedOut = 5, kAppExited = 6, kNotLaunched = 7, kNeedsRelaunch = 8 };

// ---- talking to SkyRoom
NSDictionary *Error(NSString *code, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);   // as SkyRoom's error replies
// A connection to SkyRoom; `start` starts it if it isn't running. -1 and why if it can't be reached.
int Connect(BOOL start, NSDictionary **err);
// Sends `req` (with these three descriptors, if any) and hands `goesOn` each message SkyRoom sends, up to the one it returns NO
// for or an error. That message, an Error() if SkyRoom can't be reached or is silent for `timeout` (s, 0: any time), or nil once the
// connection is lost.
NSDictionary *Converse(NSDictionary *req, BOOL start, double timeout, const int *fds, BOOL (^goesOn)(NSDictionary *message));
NSDictionary *Receive(int s);   // one message, nil if there is none
// Converse() for the outcome: the last message SkyRoom sends, or an Error().
// `timeout` (s, 0: none) is how long SkyRoom may stay silent. The messages before the last (a script's console
// lines, say) go to `progress`.
NSDictionary *Ask(NSDictionary *req, BOOL start, double timeout, void (^progress)(NSDictionary *message));
NSDictionary *Request(NSDictionary *req, BOOL start);   // Ask() for a quick answer
void AskForRuntime(NSMutableDictionary *request, NSDictionary *options);   // --runtime, or what is the default here
NSMutableDictionary *About(NSString *action, NSString *app, NSDictionary *options);   // a request about a running app
// When the SkyRoom that runs is another one than ours, such as the version before an update: it quits if nothing runs in
// it, else its own skyroom carries on with argv in our place, on the same socket. One of another kind (SkyRoom Dev) quits only on our
// kind's default socket.
void FollowServer(char **argv);
NSString *HandedOver(void);   // after that, for where a command isn't as the called version's skill and help say: a line on it, else ""

// ---- printing
extern BOOL gJSON;   // --json: one JSON object on stdout, errors included
int Fail(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
int FailWith(NSDictionary *error, NSDictionary *more);   // an error reply; `more`: what else --json tells
void Print(NSString *s);
void PrintJSON(id object);
void PrintTable(NSArray<NSArray<NSString *> *> *rows);
NSDictionary *AppJSON(NSDictionary *instance);   // a running app, as --json describes it everywhere
NSString *ErrorText(NSDictionary *error);        // its message, and for an app that is gone the end of its log and where it crashed
NSString *CrashText(NSDictionary *exit);         // why an app that is gone crashed; "" if it didn't
NSDictionary *ExitJSON(NSDictionary *exit);

// Shows all runs in the interface, the SkyRoom a person opens, which is started if need be. Else behind the window in front.
NSDictionary *OpenInterface(BOOL front);   // the error

NSString *AbsolutePath(NSString *p);
// What is in the file, or in stdin for "-"; nil if it can't be read.
NSData *Input(NSString *file);
double NumberFrom(NSString *s);   // NAN if it isn't one

// ---- what commands use of each other
NSString *RunRequest(NSMutableDictionary *options, NSMutableArray<NSString *> *arguments, BOOL capture, NSMutableDictionary **request);   // launch.m
NSDictionary *Opening(NSString *url);      // launch.m: a `run` request's `launch`
void SetVariables(NSMutableArray<NSString *> *env, NSDictionary<NSString *, NSString *> *vars);
int RelaunchApp(NSString *app, NSString *profile);
NSArray<NSString *> *LogTail(NSString *path, NSUInteger lines, NSUInteger *before);   // `before`: how many lines there are before these
extern const Command RunCommand;
NSString *DeterminismVariables(NSMutableDictionary *options, NSMutableDictionary<NSString *, NSString *> *vars);   // determinism.m: takes its options out and gives their variables. The error
NSDictionary *StateRequest(NSString *what, NSString *app, NSString *name, NSString *profile);   // state.m
int Eval(NSMutableDictionary *options, NSMutableArray<NSString *> *arguments);   // eval.m
NSString *Target(NSString *target);        // eval.m: a locator as an agent writes it, as JavaScript
NSString *Quoted(NSString *s);             // eval.m: a JavaScript string literal
NSString *SettingsVariable(NSArray<NSString *> *pairs, NSString **problem);   // set.m: the SKYROOM_SETTINGS of `run --set`
NSDictionary *System(NSString *name, NSString *app, NSDictionary *args, NSDictionary *options);   // system.m: a system operation
int Done(NSDictionary *reply, NSString *what);   // system.m: prints what it did
