// mark.m — a place that a person marks on an app's screen, for an agent (server.h).
#import "server.h"
#import "inspector/layers.h"
#import "session/markview.h"
#import "session/scriptrun.h"

@implementation SRServer (Mark)
- (void)markForAgent:(id)sender {
  [self markOn:[self requestFor:sender]];
}
- (void)markOn:(SRRequest *)r {
  SRSession *s = r.session;
  if (s.marking || !s.ready) {
    s.marking = nil;
    return;
  }
  NSSize points = s.screenSize;
  SRMarkView *view = [[SRMarkView alloc] initWithScreen:points];
  NSString *time = [NSDateFormatter localizedStringFromDate:[NSDate date] dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle];
  __weak SRServer *weakSelf = self;
  __weak SRMarkView *weakView = view;
  __block NSData *picture = nil;
  __block BOOL told = NO;
  s.marking = view;
  [s say:@"Drag a box, or click. Esc ends"];
  [s takeScreenshot:@"public.png" scale:0 clip:CGRectNull then:^(NSData *png, double scale, NSString *why) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (png) {
        picture = png;
        weakView.picture = [[NSImage alloc] initWithData:png];
      } else if (weakView && s.marking == weakView) {
        s.marking = nil;
        [s say:@"No picture yet"];
      }
    });
  }];
  SRAskApp(s.suspended ? nil : s, @"return await app.ax.at()", ^(NSArray *elements) {
    told = [elements isKindOfClass:NSArray.class];
    weakView.elements = told ? elements : @[];
  });
  view.onCancel = ^{
    s.marking = nil;
  };
  view.onMark = ^(CGRect box, NSString *note) {
    SRMarkView *marked = weakView;
    NSString *path = [NSTemporaryDirectory() stringByAppendingFormat:@"skyroom-marked-%@.png", NSUUID.UUID.UUIDString];
    NSError *error = nil;
    BOOL drawn = [SRMarkedPicture(picture, box, points) writeToFile:path options:NSDataWritingAtomic error:&error];
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:[NSString stringWithFormat:@"A person has marked a place on the app’s screen, as it was at %@. The app has gone on since.", time]];
    if (note.length) {
      [lines addObject:[NSString stringWithFormat:@"They say: “%@”", note]];
    }
    [lines addObject:[NSString stringWithFormat:@"The place, in points: %@", SRPlaceForAgent(box)]];
    [lines addObject:drawn ? [@"The whole screen then, with the place in a red box: " stringByAppendingString:path] : [@"There is no picture: " stringByAppendingString:error.localizedDescription ?: @"it couldn’t be drawn"]];
    BOOL around = NO;
    NSArray *there = SRElementsIn(marked.elements, box, &around);
    [lines addObject:!told ? @"The accessibility elements there couldn’t be read." : !there.count ? @"No accessibility element is there."
                     : around ? @"No accessibility element is in it. This one is around it:" : @"Accessibility elements in it, in reading order. Some may be covered:"];
    [lines addObjectsFromArray:SRLinesForAgent(there)];
    [lines addObject:[NSString stringWithFormat:@"\nThis tells what is on the screen now:\n%@ eval %@ \"app.snapshot()\"\n", SRSkyroomCommand(), r.launchID]];
    s.marking = nil;
    [weakSelf copy:[lines componentsJoinedByString:@"\n"] forAgentOf:r];
  };
}
@end
