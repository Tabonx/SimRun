// client.h — what simrun's commands share: reaching SimRun over its socket, options, printing (text, or JSON with
// --json) and exit statuses.
#pragma once
#import <Foundation/Foundation.h>
#include "simrund_proto.h"

// simrun's exit statuses (docs/cli.md); `run` without --detach exits with the app's.
enum { kOK = 0, kFailed = 1, kUsage = 2, kNotRunning = 3, kNoSuchApp = 4, kTimedOut = 5, kAppExited = 6, kNotLaunched = 7, kNeedsRelaunch = 8 };

// ---- talking to SimRun
NSDictionary *Error(NSString *code, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);   // as SimRun's error replies
// A connection to SimRun; `start` starts it if it isn't running. -1 and why if it can't be reached.
int Connect(BOOL start, NSDictionary **err);
// Sends `req` over one and waits for its outcome: the last message SimRun sends, or an Error().
// `timeout` (s, 0: none) is how long SimRun may stay silent. The messages before the last (a script's console
// lines, say) go to `progress`. `opened` gets the socket: shutdown() on it, from another thread, ends the wait.
NSDictionary *Ask(NSDictionary *req, BOOL start, double timeout, void (^progress)(NSDictionary *message), void (^opened)(int sock));
NSDictionary *Request(NSDictionary *req, BOOL start);   // Ask() for a quick answer
NSDictionary *WithAppPaths(NSDictionary *req);   // as Ask() sends it: an app's path made absolute
NSString *OwnApp(void);
// When the SimRun that runs is another one than ours, such as the version before an update: it quits if nothing runs in
// it, else its own simrun carries on with argv in our place.
void FollowServer(char **argv);
NSString *OtherSimrun(void);   // as FollowServer(), but only says which simrun would carry on, or nil

// ---- printing
extern BOOL gJSON;   // --json: one JSON object on stdout, errors included
int Fail(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
int FailWith(NSDictionary *error, NSDictionary *more);   // an error reply; `more`: what else --json tells
int Usage(void);   // simrun.m
void Print(NSString *s);
void PrintJSON(id object);
void PrintTable(NSArray<NSArray<NSString *> *> *rows);
NSDictionary *AppJSON(NSDictionary *instance);   // a running app, as --json describes it everywhere
NSString *ErrorText(NSDictionary *error);        // its message, and for an app that is gone the end of its log and where it crashed
NSString *CrashText(NSDictionary *exit);         // why an app that is gone crashed; "" if it didn't
NSDictionary *ExitJSON(NSDictionary *exit);

// Shows all runs in the interface, the SimRun a person opens, which is started if need be. Else behind the window in front.
NSDictionary *OpenInterface(BOOL front);   // the error

// ---- options
NSString *ParseOptions(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *names, NSSet<NSString *> *flags,
                       NSSet<NSString *> *lists, BOOL stopAtPositional, NSMutableDictionary *options, NSMutableArray *positional);
// The common case: `count` positional arguments at most and at least `least`; NO after saying what is wrong.
BOOL Parse(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *names, NSArray<NSString *> *flags, NSUInteger least,
           NSUInteger most, NSMutableDictionary *options, NSMutableArray *positional);
NSString *AbsolutePath(NSString *p);
double NumberFrom(NSString *s);   // NAN if it isn't one

// ---- commands with a file of their own
NSString *RunRequest(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *capture, NSMutableDictionary **request);   // launch.m
NSDictionary *Opening(NSString *url);      // launch.m: a `run` request's `launch`
void SetVariables(NSMutableArray<NSString *> *env, NSDictionary<NSString *, NSString *> *vars);
NSDictionary *DeterminismOptions(void);    // determinism.m: `run`'s options for that, and the variables they stand for
NSString *DeterminismVariables(NSMutableDictionary *options, NSMutableDictionary<NSString *, NSString *> *vars);   // the error
int Run(NSArray<NSString *> *args);        // launch.m
int Relaunch(NSArray<NSString *> *args);
int RelaunchApp(NSString *app, NSString *profile);
int State(NSArray<NSString *> *args);      // state.m
NSDictionary *StateRequest(NSString *what, NSString *app, NSString *name, NSString *profile);
int Logs(NSArray<NSString *> *args);
NSArray<NSString *> *LogTail(NSString *path, NSUInteger lines);
int Crash(NSArray<NSString *> *args);      // crash.m
int Eval(NSArray<NSString *> *args);       // eval.m
NSString *Target(NSString *target);        // eval.m: a locator as an agent writes it, as JavaScript
NSString *Quoted(NSString *s);             // eval.m: a JavaScript string literal
int Capture(NSArray<NSString *> *args);    // capture/
int Diff(NSArray<NSString *> *args);       // diff.m
int Reload(NSArray<NSString *> *args);     // reload/
int Build(NSArray<NSString *> *args);      // build/
int Test(NSArray<NSString *> *args);       // test/
int Set(NSArray<NSString *> *args);        // set.m
NSString *SettingsVariable(NSArray<NSString *> *pairs, NSString **problem);   // set.m: the SIMRUN_SETTINGS of `run --set`
NSDictionary *System(NSString *name, NSString *app, NSDictionary *args, NSDictionary *options);   // system.m: a system operation
int Done(NSDictionary *reply, NSString *what);   // system.m: prints what it did
int OpenURL(NSArray<NSString *> *args);    // system.m
int Background(NSArray<NSString *> *args);
int Foreground(NSArray<NSString *> *args);
int Lock(NSArray<NSString *> *args);
int MemoryWarning(NSArray<NSString *> *args);
int Push(NSArray<NSString *> *args);
int Notifications(NSArray<NSString *> *args);
int Privacy(NSArray<NSString *> *args);
int Location(NSArray<NSString *> *args);
int Widgets(NSArray<NSString *> *args);
int Intents(NSArray<NSString *> *args);
int Intent(NSArray<NSString *> *args);
int BackgroundTasks(NSArray<NSString *> *args);
int Store(NSArray<NSString *> *args);
int ICloud(NSArray<NSString *> *args);
int AddMedia(NSArray<NSString *> *args);
int MCP(NSArray<NSString *> *args);        // mcp.m
int Skill(NSArray<NSString *> *args);      // skill.m
