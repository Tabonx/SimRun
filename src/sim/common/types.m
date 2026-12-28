// types — what UTType would read from LaunchServices' database, which there is none of without lsd (common.h). UTType
// itself knows the names of the system's types and nothing about them: a JPEG was no image, and .jpg no JPEG.
//
// The types are those that MobileCoreTypes.bundle of the runtime and the app's Info.plist declare.
#import <Foundation/Foundation.h>
#import "hook.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import "common.h"

@interface UTType (SRRecord)
- (instancetype)_initWithTypeRecord:(id)record;
@end

static NSString *const kID = @"UTTypeIdentifier", *const kConforms = @"UTTypeConformsTo", *const kTags = @"UTTypeTagSpecification";

static NSArray *SRList(id value) {   // a declaration has one or a list of them
  return [value isKindOfClass:NSArray.class] ? value : value ? @[ value ] : @[];
}

static NSArray<NSDictionary *> *gDeclared;   // the app's before the system's, exported before imported
static NSDictionary<NSString *, NSDictionary *> *gByID;
static void SRLoadTypes(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSString *system = [@(getenv("SIMULATOR_ROOT") ?: "") stringByAppendingPathComponent:@"System/Library/CoreServices/MobileCoreTypes.bundle/Info.plist"];
    NSMutableArray *declared = [NSMutableArray array];
    NSMutableDictionary *byID = [NSMutableDictionary dictionary];
    for (NSDictionary *info in @[ NSBundle.mainBundle.infoDictionary ?: @{}, [NSDictionary dictionaryWithContentsOfFile:system] ?: @{} ]) {
      for (NSString *key in @[ @"UTExportedTypeDeclarations", @"UTImportedTypeDeclarations" ]) {
        for (NSDictionary *type in SRList(info[key])) {
          if ([type isKindOfClass:NSDictionary.class] && [type[kID] isKindOfClass:NSString.class] && !byID[[type[kID] lowercaseString]]) {
            byID[[type[kID] lowercaseString]] = type;
            [declared addObject:type];
          }
        }
      }
    }
    gDeclared = declared;
    gByID = byID;
  });
}

static NSDictionary *SRDeclaration(UTType *type) {
  SRLoadTypes();
  return gByID[type.identifier.lowercaseString];
}
// The identifiers of all it conforms to, but itself.
static NSOrderedSet<NSString *> *SRAncestors(NSString *identifier) {
  SRLoadTypes();
  NSMutableOrderedSet *all = [NSMutableOrderedSet orderedSetWithObject:identifier.lowercaseString];
  for (NSUInteger i = 0; i < all.count; i++) {
    for (NSString *parent in SRList(gByID[all[i]][kConforms])) {
      [all addObject:parent.lowercaseString];
    }
  }
  [all removeObjectAtIndex:0];
  return all;
}
static BOOL SRConforms(NSString *identifier, NSString *to) {
  return ![identifier caseInsensitiveCompare:to] || [SRAncestors(identifier) containsObject:to.lowercaseString];
}
static NSArray<NSString *> *SRTagsOf(UTType *type, NSString *class) {
  return SRList(SRDeclaration(type)[kTags][class]);
}

// A type UTType has no constant for, such as the app's own: one with a record that knows its identifier.
static UTType *SRMakeType(NSString *identifier) {
  static NSMutableDictionary<NSString *, UTType *> *made;
  static Class class;
  static char key;
  @synchronized(UTType.class) {
    if (!made) {
      made = [NSMutableDictionary dictionary];
      class = SRStubRecordClass(NSClassFromString(@"UTTypeRecord"), "SRTypeRecord");
      class_replaceMethod(class, @selector(identifier), imp_implementationWithBlock(^NSString *(id record) {
        return objc_getAssociatedObject(record, &key);
      }), "@@:");
      objc_registerClassPair(class);
    }
    if (!made[identifier.lowercaseString]) {
      id record = class_createInstance(class, 0);
      objc_setAssociatedObject(record, &key, identifier, OBJC_ASSOCIATION_COPY);
      made[identifier.lowercaseString] = [[UTType alloc] _initWithTypeRecord:record];
    }
    return made[identifier.lowercaseString];
  }
}

static NSArray<UTType *> *SRTypesWithTag(NSString *tag, NSString *class, UTType *supertype) {
  SRLoadTypes();
  NSMutableArray *types = [NSMutableArray array];
  for (NSDictionary *declaration in gDeclared) {
    for (NSString *own in SRList(declaration[kTags][class])) {
      if (![own caseInsensitiveCompare:tag] && (!supertype || SRConforms(declaration[kID], supertype.identifier))) {
        UTType *type = [UTType typeWithIdentifier:declaration[kID]];
        if (type) {
          [types addObject:type];
        }
        break;
      }
    }
  }
  return types;
}

// What a file is, by its name: NSURLContentTypeKey, or with NSURLTypeIdentifierKey the identifier.
static id SRTypeOfFile(NSURL *url, NSURLResourceKey key) {
  BOOL typed = [key isEqual:NSURLContentTypeKey];
  if ((!typed && ![key isEqual:NSURLTypeIdentifierKey]) || !url.isFileURL) {
    return nil;
  }
  NSNumber *directory = nil;
  if (![url getResourceValue:&directory forKey:NSURLIsDirectoryKey error:NULL]) {
    return nil;
  }
  UTType *otherwise = directory.boolValue ? UTTypeFolder : UTTypeData;
  UTType *type = SRTypesWithTag(url.pathExtension, UTTagClassFilenameExtension, directory.boolValue ? UTTypeDirectory : UTTypeData).firstObject ?: otherwise;
  return typed ? type : type.identifier;
}

static void SRReplace(Class class, SEL selector, id with) {
  Method m = SRMethod(class, selector, SRBlockTypes(with));
  if (m) {
    method_setImplementation(m, imp_implementationWithBlock(with));
  }
}

void SRTypesStart(void) {
  Class type = NSClassFromString(@"UTType"), meta = object_getClass(type);
  Method named = class_getClassMethod(type, @selector(typeWithIdentifier:));
  UTType *(*constant)(Class, SEL, NSString *) = (void *)method_getImplementation(named);
  SRReplace(meta, method_getName(named), ^UTType *(Class self, NSString *identifier) {
    SRLoadTypes();
    return constant(self, method_getName(named), identifier) ?: gByID[identifier.lowercaseString] ? SRMakeType(identifier) : nil;
  });
  SRReplace(type, @selector(conformsToType:), ^BOOL(UTType *self, UTType *other) {   // UIKit asks for types that nobody declares, nil
    return other && SRConforms(self.identifier, other.identifier);
  });
  SRReplace(type, @selector(isSubtypeOfType:), ^BOOL(UTType *self, UTType *other) {
    return other && [SRAncestors(self.identifier) containsObject:other.identifier.lowercaseString];
  });
  SRReplace(type, @selector(isSupertypeOfType:), ^BOOL(UTType *self, UTType *other) {
    return other && [SRAncestors(other.identifier) containsObject:self.identifier.lowercaseString];
  });
  SRReplace(type, @selector(supertypes), ^NSSet *(UTType *self) {
    NSMutableSet *types = [NSMutableSet set];
    for (NSString *identifier in SRAncestors(self.identifier)) {
      UTType *type = [UTType typeWithIdentifier:gByID[identifier][kID] ?: identifier];
      if (type) {
        [types addObject:type];
      }
    }
    return types;
  });
  SRReplace(type, @selector(tags), ^NSDictionary *(UTType *self) {
    NSMutableDictionary *tags = [NSMutableDictionary dictionary];
    for (NSString *class in SRDeclaration(self)[kTags]) {
      tags[class] = SRTagsOf(self, class);
    }
    return tags;
  });
  SRReplace(type, @selector(preferredFilenameExtension), ^NSString *(UTType *self) {
    return SRTagsOf(self, UTTagClassFilenameExtension).firstObject;
  });
  SRReplace(type, @selector(preferredMIMEType), ^NSString *(UTType *self) {
    return SRTagsOf(self, UTTagClassMIMEType).firstObject;
  });
  SRReplace(type, @selector(localizedDescription), ^NSString *(UTType *self) {
    return SRDeclaration(self)[@"UTTypeDescription"];
  });
  SRReplace(meta, @selector(typesWithTag:tagClass:conformingToType:), ^NSArray *(Class self, NSString *tag, NSString *class, UTType *supertype) {
    return SRTypesWithTag(tag, class, supertype);
  });
  SRReplace(meta, @selector(typeWithTag:tagClass:conformingToType:), ^UTType *(Class self, NSString *tag, NSString *class, UTType *supertype) {
    return SRTypesWithTag(tag, class, supertype).firstObject;
  });
  for (NSArray *by in @[ @[ @"typeWithFilenameExtension:", UTTagClassFilenameExtension ], @[ @"typeWithMIMEType:", UTTagClassMIMEType ] ]) {
    SRReplace(meta, NSSelectorFromString(by[0]), ^UTType *(Class self, NSString *tag) {
      return SRTypesWithTag(tag, by[1], UTTypeData).firstObject;
    });
    SRReplace(meta, NSSelectorFromString([by[0] stringByAppendingString:@"conformingToType:"]), ^UTType *(Class self, NSString *tag, UTType *supertype) {
      return SRTypesWithTag(tag, by[1], supertype).firstObject;
    });
  }
  Method one = class_getInstanceMethod(NSURL.class, @selector(getResourceValue:forKey:error:));
  BOOL (*getOne)(NSURL *, SEL, id *, NSURLResourceKey, NSError **) = (void *)method_getImplementation(one);
  SRReplace(NSURL.class, method_getName(one), ^BOOL(NSURL *self, id *value, NSURLResourceKey key, NSError **error) {
    id type = SRTypeOfFile(self, key);
    if (type && value) {
      *value = type;
    }
    return type ? YES : getOne(self, method_getName(one), value, key, error);
  });
  Method many = class_getInstanceMethod(NSURL.class, @selector(resourceValuesForKeys:error:));
  NSDictionary *(*getMany)(NSURL *, SEL, NSArray *, NSError **) = (void *)method_getImplementation(many);
  SRReplace(NSURL.class, method_getName(many), ^NSDictionary *(NSURL *self, NSArray *keys, NSError **error) {
    NSMutableDictionary *types = [NSMutableDictionary dictionary];
    for (NSURLResourceKey key in keys) {
      types[key] = SRTypeOfFile(self, key);
    }
    NSMutableArray *others = [keys mutableCopy];
    [others removeObjectsInArray:types.allKeys];   // the original fails for all of them
    NSMutableDictionary *values = [getMany(self, method_getName(many), others, error) mutableCopy];
    [values addEntriesFromDictionary:types];
    return values;
  });
}
