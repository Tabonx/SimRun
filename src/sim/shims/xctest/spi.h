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
- (id)initWithDictionary:(NSDictionary *)dictionary;
@end
