// texts.h — the texts that one sees on an app's screen, as they look, for app.audit() (src/script/js/audit.js).
#pragma once
#import "session/layerstream.h"

// { x, y, width, height } in points, { color, background, contrast } as SRContrastOf() has them, and `cut`: it is one line that ends
// in "…". Left out is what has no certain contrast, as a covered text, and less than three letters. nil: why there are none.
void SRTextsOn(SRSession *session, void (^done)(NSArray<NSDictionary *> *texts, NSString *why));
