#import "mac.h"
#include "protocol.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>

extern int64_t sandbox_extension_consume(const char *token);
extern void _CFURLAttachSecurityScopeToFileURL(CFURLRef url, CFDataRef token);

// The panel that opens or saves files is a window of a service that the sandbox denies, so AppKit gives the app none. This one stands in for
// it: SkyRoom has the files chosen (docs/docpicker.md). It keeps what the app sets, and what it doesn't know answers nothing.
@interface SRFilePanel : NSPanel
@end
@implementation SRFilePanel {
  Class _class;
  NSMutableDictionary<NSString *, id> *_values;
  BOOL _waits;
}
- (instancetype)initFor:(Class)class {
  self = [super initWithContentRect:NSMakeRect(0, 0, 420, 120) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
  BOOL opens = class == NSOpenPanel.class;
  _class = class;
  _values = [@{
    @"URLs": @[], @"allowedContentTypes": @[], @"nameFieldStringValue": opens ? @"" : @"Untitled", @"nameFieldLabel": @"Save As:", @"message": @"",
    @"prompt": opens ? @"Open" : @"Save", @"canChooseFiles": @YES, @"resolvesAliases": @YES, @"canCreateDirectories": @(!opens), @"showsTagField": @YES,
  } mutableCopy];
  self.title = opens ? @"Open" : @"Save";
  self.releasedWhenClosed = NO;
  return self;
}

// ---------------------------------------------------------------- what the app sets and reads
static NSString *Property(SEL selector) {
  NSString *name = NSStringFromSelector(selector);
  NSUInteger prefix = [name hasPrefix:@"set"] ? 3 : [name hasPrefix:@"is"] ? 2 : 0;
  name = [name substringFromIndex:prefix];
  if ([name hasPrefix:@"URL"] || !prefix) {
    return [name stringByReplacingOccurrencesOfString:@":" withString:@""];
  }
  return [[name substringToIndex:1].lowercaseString stringByAppendingString:[name substringWithRange:NSMakeRange(1, name.length - (prefix == 3 ? 2 : 1))]];
}
- (void)forwardInvocation:(NSInvocation *)call {
  NSMethodSignature *signature = call.methodSignature;
  NSString *property = Property(call.selector);
  const char *type = signature.numberOfArguments == 3 ? [signature getArgumentTypeAtIndex:2] : signature.methodReturnType;
  if (signature.numberOfArguments == 3 && [NSStringFromSelector(call.selector) hasPrefix:@"set"]) {
    __unsafe_unretained id object = nil;
    BOOL flag = NO;
    if (*type == '@') {
      [call getArgument:&object atIndex:2];
    } else if (*type == 'B' || *type == 'c') {
      [call getArgument:&flag atIndex:2];
      object = @(flag);
    }
    [_values setValue:[object conformsToProtocol:@protocol(NSCopying)] ? [object copy] : object forKey:property];
    return;
  }
  NSMutableData *answer = [NSMutableData dataWithLength:MAX(signature.methodReturnLength, sizeof(id))];
  id value = signature.numberOfArguments == 2 ? _values[property] : nil;
  if (*type == '@') {
    *(void **)answer.mutableBytes = (__bridge void *)value;
  } else if (*type == 'B' || *type == 'c') {
    *(BOOL *)answer.mutableBytes = [value isKindOfClass:NSNumber.class] && [value boolValue];
  }
  if (signature.methodReturnLength) {
    [call setReturnValue:answer.mutableBytes];
  }
}
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
  return [super methodSignatureForSelector:selector] ?: [_class instanceMethodSignatureForSelector:selector];
}
- (BOOL)respondsToSelector:(SEL)selector {
  return [super respondsToSelector:selector] || [_class instancesRespondToSelector:selector];
}
- (BOOL)isKindOfClass:(Class)class {
  return [super isKindOfClass:class] || [_class isSubclassOfClass:class];
}
- (void)setValue:(id)value forUndefinedKey:(NSString *)key {
  [_values setValue:value forKey:key];
}
- (id)valueForUndefinedKey:(NSString *)key {
  return _values[key];
}

// What SwiftUI and NSDocument read
- (NSArray<NSURL *> *)_securityScopedURLs {
  return _values[@"URLs"];
}
- (NSURL *)_securityScopedURL {
  return _values[@"URL"];
}

// ---------------------------------------------------------------- choosing
- (NSArray<UTType *> *)types {
  NSMutableArray<UTType *> *types = [_values[@"allowedContentTypes"] mutableCopy];
  for (NSString *type in _values[@"allowedFileTypes"]) {
    UTType *known = [UTType typeWithIdentifier:type] ?: [UTType typeWithFilenameExtension:type];
    [types addObjectsFromArray:known ? @[ known ] : @[]];
  }
  return types;
}
- (NSDictionary *)asked {
  NSArray<UTType *> *types = self.types;
  NSMutableSet<NSString *> *extensions = [NSMutableSet set];
  for (UTType *type in types) {
    [extensions addObjectsFromArray:type.tags[UTTagClassFilenameExtension] ?: @[]];
  }
  if (_class == NSOpenPanel.class) {
    return @{ @"panel": @"open", @"files": _values[@"canChooseFiles"], @"directories": _values[@"canChooseDirectories"] ?: @NO,
              @"multiple": _values[@"allowsMultipleSelection"] ?: @NO, @"types": [types valueForKey:@"identifier"], @"extensions": extensions.allObjects };
  }
  NSString *name = [_values[@"nameFieldStringValue"] stringByReplacingOccurrencesOfString:@"/" withString:@":"];
  name = name.length ? name : @"Untitled";
  NSString *extension = [_values[@"currentContentType"] ?: types.firstObject preferredFilenameExtension];
  if (extension && ![extensions containsObject:name.pathExtension.lowercaseString]) {
    name = [name stringByAppendingPathExtension:extension];
  }
  return @{ @"panel": @"save", @"name": name };
}
- (void)showWith:(void (^)(NSModalResponse))done {
  _waits = YES;
  NSTextField *text = [NSTextField wrappingLabelWithString:@"SkyRoom shows no files here. Run skyroom pick to choose."];
  NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
  cancel.keyEquivalent = @"\e";
  NSMutableArray<NSView *> *views = [NSMutableArray array];
  if ([_values[@"message"] length]) {
    [views addObject:[NSTextField wrappingLabelWithString:_values[@"message"]]];
  }
  [views addObject:text];
  NSView *accessory = _values[@"accessoryView"];
  if (accessory) {
    [accessory.widthAnchor constraintGreaterThanOrEqualToConstant:NSWidth(accessory.frame)].active = YES;
    [accessory.heightAnchor constraintGreaterThanOrEqualToConstant:NSHeight(accessory.frame)].active = YES;
    [views addObject:accessory];
  }
  [views addObject:cancel];
  NSStackView *all = [NSStackView stackViewWithViews:views];
  all.orientation = NSUserInterfaceLayoutOrientationVertical;
  all.edgeInsets = NSEdgeInsetsMake(20, 20, 20, 20);
  self.contentView = all;

  mach_port_t answer = MACH_PORT_NULL;
  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &answer);
  SRMacSend(SR_MSG_PICK, answer, self.asked);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    union {
      sr_script_msg_t m;
      char buf[sizeof(sr_script_msg_t) + MAX_TRAILER_SIZE];
    } u = { 0 };
    NSDictionary *chosen = nil;
    if (mach_msg(&u.m.h, MACH_RCV_MSG, 0, sizeof u, answer, 0, MACH_PORT_NULL) == KERN_SUCCESS && u.m.h.msgh_id == SR_MSG_PICK) {
      chosen = [NSPropertyListSerialization propertyListWithData:[NSData dataWithBytes:u.m.data.address length:u.m.data.size] options:0 format:NULL error:NULL];
      mach_msg_destroy(&u.m.h);
    }
    mach_port_mod_refs(mach_task_self(), answer, MACH_PORT_RIGHT_RECEIVE, -1);
    // not the main queue, which a modal panel in one of its blocks holds up
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
      done([self take:chosen] ? NSModalResponseOK : NSModalResponseCancel);
    });
    CFRunLoopWakeUp(CFRunLoopGetMain());
  });
}
- (BOOL)take:(NSDictionary *)chosen {
  _waits = NO;
  if (chosen[@"error"]) {
    SRMacNothingCame([@"no files can be chosen: " stringByAppendingString:chosen[@"error"]]);
  }
  NSArray<NSString *> *tokens = chosen[@"tokens"];
  for (NSString *token in tokens) {
    sandbox_extension_consume(token.UTF8String);
  }
  NSMutableArray<NSURL *> *urls = [NSMutableArray array];
  for (NSString *path in chosen[@"paths"]) {
    NSURL *url = [NSURL fileURLWithPath:path];
    const char *token = tokens[urls.count].UTF8String;
    _CFURLAttachSecurityScopeToFileURL((__bridge CFURLRef)url, (__bridge CFDataRef)[NSData dataWithBytes:token length:strlen(token) + 1]);
    [urls addObject:url];
  }
  _values[@"URLs"] = urls;
  _values[@"URL"] = urls.firstObject;
  if (urls.count) {
    _values[@"directoryURL"] = urls[0].URLByDeletingLastPathComponent;
    _values[@"nameFieldStringValue"] = urls[0].lastPathComponent;
    for (UTType *type in self.types.reverseObjectEnumerator) {
      if (!_values[@"currentContentType"] || [type.tags[UTTagClassFilenameExtension] containsObject:urls[0].pathExtension.lowercaseString]) {
        _values[@"currentContentType"] = type;
      }
    }
  }
  return urls.count > 0;
}
- (void)cancel:(id)sender {
  if (_waits) {
    _waits = NO;
    SRMacSend(SR_MSG_PICK, MACH_PORT_NULL, @{});
  }
}
- (void)orderOut:(id)sender {
  [super orderOut:sender];
  [self cancel:sender];
}
- (void)close {
  [super close];
  [self cancel:nil];
}
- (void)endModal:(NSNumber *)response {
  if (NSApp.modalWindow == self) {
    [NSApp stopModalWithCode:response.integerValue];
    // the modal loop looks after an event
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0]
             atStart:NO];
  } else if (self.visible) {   // behind an alert
    [self performSelector:_cmd withObject:response afterDelay:0.1 inModes:@[ NSModalPanelRunLoopMode, NSDefaultRunLoopMode ]];
  }
}
- (NSModalResponse)runModal {
  [self showWith:^(NSModalResponse response) {
    [self endModal:@(response)];
  }];
  NSModalResponse response = [NSApp runModalForWindow:self];
  [self orderOut:nil];
  return response;
}
- (void)beginWithCompletionHandler:(void (^)(NSModalResponse))done {
  [self showWith:^(NSModalResponse response) {
    [self orderOut:nil];
    done(response);
  }];
  [self center];
  [self makeKeyAndOrderFront:nil];
}
- (void)beginSheetModalForWindow:(NSWindow *)window completionHandler:(void (^)(NSModalResponse))done {
  [self showWith:^(NSModalResponse response) {
    [self.sheetParent endSheet:self returnCode:response];
  }];
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserver:self selector:@selector(cancel:) name:NSWindowWillCloseNotification object:window];
  [window beginSheet:self completionHandler:^(NSModalResponse response) {
    [center removeObserver:self name:NSWindowWillCloseNotification object:window];
    done(response);
  }];
}
@end

void SRMacTakePanels(void) {
  for (Class class in @[ NSSavePanel.class, NSOpenPanel.class ]) {
    Method make = class_getInstanceMethod(class, @selector(init));   // the same for both
    method_setImplementation(make, imp_implementationWithBlock(^void *(NSSavePanel *panel) {
      return (void *)CFBridgingRetain([[SRFilePanel alloc] initFor:[panel isKindOfClass:NSOpenPanel.class] ? NSOpenPanel.class : NSSavePanel.class]);
    }));
    Method shared = class_getClassMethod(class, class == NSOpenPanel.class ? @selector(openPanel) : @selector(savePanel));
    method_setImplementation(shared, imp_implementationWithBlock(^id(Class c) {
      return [[SRFilePanel alloc] initFor:class];
    }));
  }
}
