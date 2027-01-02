// command.h — what a command of skyroom is. Each is one Command next to its code; skyroom.m has the table of them. Parsing,
// `skyroom help` and the errors about wrong arguments come from it.
#pragma once
#import <Foundation/Foundation.h>

typedef enum {
  kOne,        // the last one given counts
  kNumber,     // one that isn't negative, kept as the text it was given as
  kRepeated,   // an array
  kPair,       // two values, an array
  kRest,       // all arguments after it, an array
} OptionKind;

typedef struct {
  NSString *flags;   // "-p, --profile"
  NSString *value;   // "<name>"; nil: it takes none and is @YES
  NSString *key;     // in the command's options
  NSString *help;
  OptionKind kind;
} Option;

enum : NSUInteger { kAny = NSUIntegerMax };

typedef struct Command {
  NSString *name;       // "quit", "state save"
  NSString *does;       // in the overview; nil: another command's line names it
  NSString *synopsis;   // what follows the name
  NSString *help;       // lines that start with a space are printed as they are, others are wrapped
  const Option *options;           // up to one without flags
  const struct Command *extends;   // whose options it takes as well
  NSUInteger least, most;          // positional arguments
  BOOL stopsAtFirst;               // what follows the first positional argument is an app's
  BOOL passesAll;                  // its arguments are another tool's
  int (*run)(NSMutableDictionary<NSString *, id> *options, NSMutableArray<NSString *> *arguments);
} Command;

#define OPTIONS(...) (const Option[]){ __VA_ARGS__, {} }
#define PROFILE_OPTION { @"-p, --profile", @"<name>", @"profile", @"the app that runs with this profile" }

extern const Command *const kCommands[];   // skyroom.m, up to NULL
extern const Command *gCommand;            // the one that runs

const Command *FindCommand(NSArray<NSString *> *words);   // the one these arguments of skyroom start with
const Option *FindOption(const Command *command, NSString *flag);
// Splits `args` into options and positional arguments. What is wrong with them, or nil.
NSString *Parse(const Command *command, NSArray<NSString *> *args, NSMutableDictionary *options, NSMutableArray<NSString *> *positional, BOOL *help);

NSString *Overview(void);
NSString *HelpFor(NSString *name);   // a command's, or that of all whose names start with this word ("state"); nil if there is none
NSString *HelpForAll(void);
int WrongUsage(NSString *name, NSString *problem);
int Usage(void);   // WrongUsage() of the command that runs
