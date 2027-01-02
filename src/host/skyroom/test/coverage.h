// coverage.h — `skyroom test --coverage` (docs/xctest.md): which of the changed lines no test ran.
#pragma once
#import "testtarget.h"

NSArray<NSString *> *CoveredBinaries(NSArray<TestTarget *> *targets);   // those that count which of their lines run
// The lines that differ from the last commit, or from where this branch left `since`, by file. Nil and why if git can't tell.
NSDictionary<NSString *, NSIndexSet *> *ChangedLines(NSString *since, NSString **error);
// What the .profraw files in `folder` say about these lines, as --json prints it, or about all lines in the current directory. Nil and why not.
NSDictionary *Coverage(NSArray<NSString *> *binaries, NSString *folder, NSDictionary<NSString *, NSIndexSet *> *changed, NSString **error);
void PrintCoverage(NSDictionary *coverage);
