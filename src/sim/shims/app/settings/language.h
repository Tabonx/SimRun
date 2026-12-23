// language.h — the settings an app reads once, as it starts: its language and region, and the writing direction.
#pragma once
#import <Foundation/Foundation.h>
#include "common.h"

// Whether `identifier` (ar_EG, pt-BR, cs) is a locale iOS has.
SR_HIDDEN BOOL SRLocaleExists(NSString *identifier);
// Puts the settings where Xcode's App Language and App Region options do, in the preferences the arguments make up.
// Before anything reads them.
SR_HIDDEN void SRLanguageApply(void);
// Starts the app again in this process, as iOS does when the language changes, with the settings it has now.
SR_HIDDEN void SRLanguageRestart(void);
