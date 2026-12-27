// inspector.m — the inspector at a run's window: what its tabs show of the run, and where their buttons lead (server.h).
#import "server.h"
#import "inspector/conditions.h"
#import "inspector/data.h"
#import "inspector/layers.h"
#import "inspector/log.h"

@implementation SRServer (Inspector)
- (void)toggleInspectorOf:(SRRequest *)r {
  SRSession *s = r.session ?: r.endedSession;
  if (s.inspector) {
    s.inspector = nil;
    return;
  }
  SRConditionsView *conditions = [SRConditionsView new];
  SRLayersView *layers = [SRLayersView new];
  SRDataView *data = [SRDataView new];
  SRInspector *inspector = [[SRInspector alloc] initWithTabs:@[ conditions, layers, data, [SRLogView new] ]];
  __weak SRServer *weakSelf = self;
  __weak SRInspector *weakInspector = inspector;
  SRRequest * (^run)(void) = ^{   // its window can be that of a later run by then
    return [weakSelf requestForWindow:weakInspector];
  };
  conditions.onChange = ^(NSDictionary *change) {
    [weakSelf apply:change to:run()];
  };
  layers.onCopy = ^{
    [weakSelf copyForAgentOf:run()];
  };
  data.onChange = ^(NSDictionary *change) {
    [weakSelf changeData:change of:run()];
  };
  inspector.onTakeOver = ^{
    [run().session takeOver:nil];
  };
  inspector.onTab = ^{
    [weakSelf refreshInspectors];
  };
  [self show:r in:inspector];
  s.inspector = inspector;
}
- (void)toggle:(SRInspectorTab)tab of:(SRRequest *)r {
  SRInspector *inspector = (r.session ?: r.endedSession).inspector;
  if (inspector && inspector.shows != tab) {
    inspector.shows = tab;
    return;
  }
  [self toggleInspectorOf:r];
  (r.session ?: r.endedSession).inspector.shows = tab;
}
- (void)refreshInspectors {
  for (SRRequest *r in self.requestsWithWindow) {
    SRInspector *inspector = (r.session ?: r.endedSession).inspector;
    if (inspector) {
      [self show:r in:inspector];
      [inspector place];
    }
  }
}

- (void)show:(SRRequest *)r in:(SRInspector *)inspector {
  BOOL looking = r.session && !r.session.inControl;
  NSString *why = nil;
  switch (inspector.shows) {
    case SRTabConditions: {
      NSMutableDictionary *conditions = [[self conditionsOf:r] mutableCopy];
      conditions[@"next"] = r.nextDate;
      conditions[@"timeZone"] = SRValuesOf(r.env, @"TZ").lastObject;
      BOOL may = r.session.takesScripts && !looking;
      why = !r.session ? @"It has ended. This is how it was." : !r.session.takesScripts ? @"It takes no commands (SCRIPT_DISABLE), so nothing can be changed here."
                                                              : looking ? @"An agent uses it. You can look, or take over to change something." : nil;
      looking = looking && r.session.takesScripts;
      [r.session readConditions:nil];
      [(SRConditionsView *)inspector.tabs[SRTabConditions] show:conditions languages:r.appPath ? [NSBundle bundleWithPath:r.appPath].localizations : @[] enabled:may];
      break;
    }
    case SRTabLayers:
      looking = looking && r.session.takesScripts;
      why = looking ? @"An agent uses it. You can look, or take over to edit layers." : nil;
      [(SRLayersView *)inspector.tabs[SRTabLayers] show:r.session];
      break;
    case SRTabData:
      why = looking ? @"An agent uses it. You can look, or take over to change its data." : nil;
      [(SRDataView *)inspector.tabs[SRTabData] show:r.identifier name:r.title profile:r.profile enabled:[self mayChangeDataOf:r]];
      break;
    case SRTabLog: {
      looking = NO;
      BOOL reused = !r.session && [_active indexOfObjectPassingTest:^BOOL(SRRequest *other, NSUInteger i, BOOL *stop) {
        return r.logPath && [other.logPath isEqual:r.logPath];
      }] != NSNotFound;
      [(SRLogView *)inspector.tabs[SRTabLog] show:reused ? nil : r.logPath why:reused ? @"The log now belongs to a newer run." : @"Its output goes to the terminal that started it."];
      break;
    }
  }
  [inspector say:why looking:looking];
}

// ---------------------------------------------------------------- the menus
static NSArray<NSString *> *Names(void) {
  return @[ @"Conditions", @"Layers", @"Data", @"Log" ];
}
- (void)addTabsTo:(NSMenu *)menu {
  [self addItem:@"Show Inspector" action:@selector(toggleInspector:) key:@"i" to:menu];
  [Names() enumerateObjectsUsingBlock:^(NSString *name, NSUInteger tab, BOOL *stop) {
    [self addItem:[@"Show " stringByAppendingString:name] action:@selector(toggleTab:) key:@[ @"k", @"y", @"e", @"l" ][tab] to:menu];
    menu.itemArray.lastObject.tag = (NSInteger)tab;
  }];
}
- (void)validateTab:(NSMenuItem *)item of:(SRRequest *)r {
  SRInspector *inspector = (r.session ?: r.endedSession).inspector;
  BOOL tab = item.action == @selector(toggleTab:), shown = inspector && (!tab || inspector.shows == item.tag);
  item.title = [NSString stringWithFormat:@"%@ %@", shown ? @"Hide" : @"Show", tab ? Names()[(NSUInteger)item.tag] : @"Inspector"];
}
- (void)toggleInspector:(id)item {
  [self toggleInspectorOf:[self requestFor:item]];
}
- (void)toggleTab:(NSMenuItem *)item {
  [self toggle:item.tag of:[self requestFor:item]];
}
@end
