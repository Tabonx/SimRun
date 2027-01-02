// ChronoServices.h — what widgets.dylib uses of ChronoServices.framework, which has no headers.
#pragma once
#import <Foundation/Foundation.h>
#import <Intents/Intents.h>
#import <UIKit/UIKit.h>

typedef enum CHSWidgetFamily : NSInteger { CHSWidgetFamilySmall = 1 } CHSWidgetFamily;

NS_ASSUME_NONNULL_BEGIN
@interface CHSWidgetMetrics : NSObject
- (instancetype)initWithSize:(CGSize)size
                cornerRadius:(CGFloat)radius
                 scaleFactor:(CGFloat)scale
                   fontStyle:(NSInteger)style
              safeAreaInsets:(UIEdgeInsets)safeArea
                layoutInsets:(UIEdgeInsets)layout
              contentMargins:(UIEdgeInsets)margins
         supportsDynamicText:(BOOL)dynamic;
@end

@interface CHSWidget : NSObject
@end

@interface CHSWidgetDescriptor : NSObject
@property (readonly) NSString *kind;
@property (readonly, nullable) NSString *displayName;
@property (readonly, nullable) NSString *widgetDescription;
@property (readonly, nullable) NSString *intentType;   // a class of its own, or "appintent:" and an AppIntent
@property (readonly) NSUInteger supportedFamilies;   // a bit for each family
@property (readonly, nullable) id defaultIntentReference;
@property (readonly, nullable) id defaultIntent;
- (CHSWidget *)widgetForFamily:(CHSWidgetFamily)family intent:(nullable id)intent;
@end

@interface INAppIntent : INIntent   // of Intents.framework
- (instancetype)initWithAppBundleIdentifier:(NSString *)app
                        appIntentIdentifier:(NSString *)intent
                       serializedParameters:(NSDictionary *)parameters;
@end

// A parameter in an .intentdefinition, and what makes it valid: a value of another one.
@class INCodableAttribute;
@interface INCodableAttributeRelationship : NSObject
@property (readonly, nullable) INCodableAttribute *parentCodableAttribute;
@property (readonly) NSUInteger relation;   // 0: none
- (BOOL)compareValue:(nullable id)parentValue;
@end
@interface INCodableAttribute : NSObject
@property (readonly, nullable) INCodableAttributeRelationship *relationship;
@property (readonly) NSString *propertyName;
@property (readonly) NSUInteger modifier;   // 0 for an array
@property (readonly) BOOL supportsDynamicEnumeration;   // the app's Intents extension has its values
@property (readonly, nullable) id metadata;
@end
@interface INIntent (SRDefinition)
- (nullable id)_codableDescription;
@end

// The intent of a widget nobody has configured: with the defaults its .intentdefinition has.
INIntent *_Nullable SRWidgetsDefaultIntent(NSString *className);
NS_ASSUME_NONNULL_END
