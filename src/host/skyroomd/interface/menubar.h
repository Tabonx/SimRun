// menubar.h — the menu bar item: how many apps run, a mark when something needs the person, and a menu with both. It also
// tells of a crash with a notification.
//
// While its menu is closed it doesn't poll: it hears of changes from the servers, and looks around once a minute.
#pragma once
#import <Cocoa/Cocoa.h>
#import "crashes.h"
#import "hub/watch.h"

NS_ASSUME_NONNULL_BEGIN
@interface SRMenuBar : NSObject
- (instancetype)initWithWatch:(SRWatch *)watch crashes:(SRCrashes *)crashes;   // tests: their own
@property (nonatomic) BOOL shown;
@property (readonly) NSString *summary;   // what VoiceOver says of the item
- (void)fill:(NSMenu *)menu;
@end
NS_ASSUME_NONNULL_END
