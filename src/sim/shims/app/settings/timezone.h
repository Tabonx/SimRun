// timezone.h — the time zone of the app's process, which `skyroom set` changes as moving to another one does.
#pragma once
#import <Foundation/Foundation.h>
#include "common.h"

SR_HIDDEN BOOL SRTimeZoneExists(NSString *name);
// nil: the one the app was launched with.
SR_HIDDEN void SRTimeZoneSet(NSString *name);
// Tells a running app that it has changed.
SR_HIDDEN void SRTimeZoneTell(void);
