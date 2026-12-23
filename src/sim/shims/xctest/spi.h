// spi.h — what xctest.dylib calls of XCTest's private frameworks (XCTestCore, XCTAutomationSupport, XCUIAutomation;
// Xcode 27.3's, read from their Objective-C metadata). Declared on NSObject: the classes are looked up when the tests
// run, nothing here is linked.
#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <xpc/xpc.h>

@interface NSObject (SRXCTestCore)
// XCTestConfiguration
- (void)setTestBundleURL:(NSURL *)url;
- (void)setReportResultsToIDE:(BOOL)on;
- (void)setTestsDrivenByIDE:(BOOL)on;
- (void)setReportActivities:(BOOL)on;
- (void)setTestsMustRunOnMainThread:(BOOL)on;
- (void)setInitializeForUITesting:(BOOL)on;
- (void)setInProcessParallelizationEnabled:(BOOL)on;
- (void)setProductModuleName:(NSString *)name;
- (void)setSessionIdentifier:(NSUUID *)identifier;
- (void)setTestsToRun:(id)set;
- (void)setTestsToSkip:(id)set;
- (void)setTargetApplicationPath:(NSString *)path;
- (void)setTargetApplicationBundleID:(NSString *)identifier;
- (void)setTargetApplicationArguments:(NSArray *)arguments;
- (void)setTargetApplicationEnvironment:(NSDictionary *)environment;
- (void)setTestApplicationDependencies:(NSDictionary *)pathsByBundleID;
- (void)setAutomationFrameworkPath:(NSString *)path;
- (void)setSystemAttachmentLifetime:(NSInteger)lifetime;
- (void)setIDECapabilities:(id)capabilities;
- (void)setTestExecutionOrdering:(NSInteger)ordering;
- (void)setRepetitionPolicy:(id)policy;
- (id)initWithRepetitionMode:(NSInteger)mode maximumIterations:(NSInteger)n repeatInNewRunnerProcess:(BOOL)newProcess;
// XCTestConfigurationLoader
+ (id)testIdentifierSetForIdentifiers:(NSArray<NSString *> *)identifiers outError:(NSError **)error;
// XCTTestIdentifier
- (NSString *)identifierString;
- (NSArray<NSString *> *)components;
- (NSArray *)argumentIDs;
- (BOOL)isContainer;
- (BOOL)representsBundle;
- (id)initWithStringRepresentation:(NSString *)string;
- (id)initWithSwiftTestingStringRepresentation:(NSString *)string;
- (id)initWithArray:(NSArray *)identifiers;
// XCTestCaseRunConfiguration, XCTTraits
- (NSInteger)iteration;
- (NSDictionary *)configurationDictionary;
- (NSString *)displayName;
// XCTIssue, XCTExpectedFailure, XCTSourceCodeContext, XCTSourceCodeLocation
- (NSString *)compactDescription;
- (NSString *)detailedDescription;
- (NSInteger)severity;
- (id)sourceCodeContext;
- (id)location;
- (id)fallbackLocation;
- (NSURL *)fileURL;
- (NSInteger)lineNumber;
- (id)issue;
- (NSString *)failureReason;
// XCActivityRecord, XCTAttachment
- (NSString *)title;
- (NSString *)activityType;
- (NSUUID *)uuid;
- (NSUUID *)parentID;
- (NSArray *)attachments;
- (NSData *)payload;
- (NSString *)uniformTypeIdentifier;
- (NSString *)fileNameOverride;
- (void)prepareForEncoding;
// XCTRunnerIDESession, DTXSocketTransport
- (id)initWithTransport:(id)transport delegate:(id)delegate;
- (id)initWithConnectedSocket:(int)fd disconnectAction:(dispatch_block_t)action;
- (id)_IDE_startExecutingTestPlanWithProtocolVersion:(NSNumber *)version;
- (id)_IDE_enumerateTests:(id)options;
- (id)_IDE_executeTestsWithIdentifiersToRun:(id)run identifiersToSkip:(id)skip;
- (id)_IDE_shutdown;
// XCTTestEnumerationOptions, XCTTestEnumerationResult, XCTTestIdentifierSet
- (id)initWithIncludeAllTestIdentifiers:(BOOL)all includeParallelizableTestIdentifierGroups:(BOOL)groups;
- (id)allTestIdentifiers;
- (NSArray *)sortedIdentifiers;
- (BOOL)containsTestIdentifier:(id)identifier includingParents:(BOOL)parents;
// XCTCapabilities
- (BOOL)hasCapability:(NSString *)name;
- (NSUInteger)versionForCapability:(NSString *)name;
- (id)initWithDictionary:(NSDictionary *)dictionary;
// XCTRunnerDaemonSession, as testmanagerd's client
- (id)exportedObject;
- (void)_XCT_receivedAccessibilityNotification:(int)notification fromElement:(id)element payload:(NSData *)payload;
- (void)_XCT_applicationDidUpdateState:(id)snapshot;
// XCTApplicationStateSnapshot, XCUIElementSnapshotRequestResult, XCTRunnerAutomationSession
- (id)initWithBundleID:(NSString *)identifier path:(NSString *)path runState:(NSUInteger)state processID:(int)pid activationPolicy:(NSUInteger)policy
               eventID:(NSUInteger)event processName:(NSString *)name;
- (id)initWithRootElementSnapshot:(id)snapshot runtimeIssues:(id)issues;
- (id)initWithConnection:(id)connection pid:(int)pid remoteInterfaceCapabilities:(id)capabilities;
+ (id)capabilitiesBuilder;
- (id)capabilities;
// UIKit's
- (instancetype)_initWithSourceApplication:(NSString *)app processHandle:(id)process annotation:(id)annotation openInPlace:(BOOL)inPlace;
- (instancetype)initWithURL:(NSURL *)url openURLOptions:(id)options workspaceOriginatingProcess:(id)process responder:(id)responder;
- (id)_FBSScene;
- (void)_respondToActions:(NSSet *)actions forFBSScene:(id)fbsScene inUIScene:(id)scene fromTransitionContext:(id)context;

// XCTImage and what it is made of
- (instancetype)initWithUniformTypeIdentifier:(NSString *)uti compressionQuality:(double)quality;
- (instancetype)initWithScale:(double)scale;
- (instancetype)initWithData:(NSData *)data encodedIn:(id)encoding metadata:(id)metadata;

// XCAccessibilityElement, XCSynthesizedEventRecord, XCPointerEventPath, XCPointerEvent
+ (instancetype)elementWithProcessIdentifier:(int)pid;
- (int)processIdentifier;
- (const void *)AXUIElement;
- (NSArray *)eventPaths;
- (NSArray *)pointerEvents;
- (NSUInteger)eventType;
- (CGPoint)coordinate;
- (NSString *)string;
- (NSString *)key;
- (NSUInteger)keyModifierFlags;
- (NSInteger)interfaceOrientation;
- (double)offset;
- (double)duration;
// XCDeviceEvent
- (uint32_t)eventPage;
- (uint32_t)usage;
// XCTAccessibilityFramework, XCTAutomationSession
- (id)initForLocalAccess;
- (id)initForRemoteAccess;
- (void)performWithAXTimeout:(double)timeout block:(void (^)(void))block;
- (id)initWithAccessibilityFramework:(id)framework;
- (id)snapshotForElement:(id)element attributes:(NSArray *)attributes parameters:(NSDictionary *)parameters timeoutControls:(id)timeout error:(NSError **)error;
- (NSDictionary *)attributesForElement:(id)element attributes:(NSArray *)attributes error:(NSError **)error;
- (id)parameterizedAttribute:(NSString *)attribute forElement:(id)element parameter:(id)parameter error:(NSError **)error;
- (void)fetchMatchesForQuery:(id)query reply:(void (^)(id results, NSError *error))reply;
- (void)notifyWhenMainRunLoopIsIdle:(void (^)(id value, NSError *error))reply;
- (void)notifyWhenAnimationsAreIdle:(void (^)(id value, NSError *error))reply;
@end
