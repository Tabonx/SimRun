// types — what UTType would read from LaunchServices' database, which there is none of without lsd (common.h). UTType
// itself knows the names of the system's types and nothing about them: a JPEG was no image, and .jpg no JPEG.
//
// The types are those that the runtime's bundles of types and the app's Info.plist declare, and the dynamic ones that
// stand for a tag nobody declares. The functions before UTType (UTTypeCreatePreferredIdentifierForTag) answer from them too.
#import <Foundation/Foundation.h>
#import <MobileCoreServices/MobileCoreServices.h>
#import "hook.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import "common.h"

@interface UTType (SRRecord)
- (instancetype)_initWithTypeRecord:(id)record;
+ (UTType *)_typeWithIdentifier:(NSString *)identifier allowUndeclared:(BOOL)undeclared;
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
    NSString *system = [@(getenv("SIMULATOR_ROOT") ?: "") stringByAppendingPathComponent:@"System/Library/CoreServices"];
    NSString *more = [system stringByAppendingPathComponent:@"CoreTypes.bundle/Contents/Library"];   // RawCameraTypes, CoreTypes-0003...
    NSMutableArray *bundles = [NSMutableArray arrayWithObject:[system stringByAppendingPathComponent:@"MobileCoreTypes.bundle"]];
    for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:more error:NULL] sortedArrayUsingSelector:@selector(compare:)]) {
      [bundles addObject:[more stringByAppendingPathComponent:name]];
    }
    NSMutableArray *infos = [NSMutableArray arrayWithObject:NSBundle.mainBundle.infoDictionary ?: @{}];
    for (NSString *bundle in bundles) {
      [infos addObject:[NSDictionary dictionaryWithContentsOfFile:[bundle stringByAppendingPathComponent:@"Info.plist"]] ?: @{}];
    }
    NSMutableArray *declared = [NSMutableArray array];
    NSMutableDictionary *byID = [NSMutableDictionary dictionary];
    for (NSDictionary *info in infos) {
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

// A dynamic identifier holds its type's tag and what it conforms to: "dyn.a" and "?0=6:1=zz" in base 32 are the files .zz.
// A number stands for the name at its place in this list, 0 for "conforms to".
static NSArray<NSString *> *SRNumbered(void) {
  return @[ @"", @"public.filename-extension", @"com.apple.ostype", @"public.mime-type", @"com.apple.nspboard-type", @"public.url-scheme",
            @"public.data", @"public.text", @"public.plain-text", @"public.utf16-plain-text", @"com.apple.traditional-mac-plain-text",
            @"public.image", @"public.video", @"public.audio", @"public.directory", @"public.folder", @"com.apple.package", @"public.url",
            @"public.utf16-external-plain-text", @"public.content", @"com.apple.device-model-code", @"public.bluetooth-vendor-product-id" ];
}
static NSString *const kDynamic = @"dyn.a";
static const char kDigits[] = "abcdefghkmnpqrstuvwxyz0123456789";
static NSString *SRReplaced(NSString *text, NSString *pattern, NSString *with) {
  return [text stringByReplacingOccurrencesOfString:pattern withString:with options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
}
static NSString *SRDynamicIdentifier(NSString *tag, NSString *class, NSString *supertype) {
  NSString *(^name)(NSString *) = ^(NSString *identifier) {
    NSUInteger number = [SRNumbered() indexOfObject:identifier.lowercaseString];
    return number == NSNotFound ? SRReplaced(identifier.lowercaseString, @"[\\\\:=,]", @"\\\\$0") : [NSString stringWithFormat:@"%lX", number];
  };
  NSString *conforms = supertype ? [NSString stringWithFormat:@"?0=%@:", name(supertype)] : @"";
  NSString *text = [NSString stringWithFormat:@"%@%@=%@", conforms, name(class), SRReplaced(tag.lowercaseString, @"[\\\\:=,]", @"\\\\$0")];
  NSMutableString *identifier = [kDynamic mutableCopy];
  unsigned bits = 0, count = 0;
  for (const char *c = text.UTF8String; *c; c++) {
    bits = bits << 8 | (uint8_t)*c;
    for (count += 8; count >= 5; count -= 5) {
      [identifier appendFormat:@"%c", kDigits[bits >> (count - 5) & 31]];
    }
  }
  if (count) {
    [identifier appendFormat:@"%c", kDigits[bits << (5 - count) & 31]];
  }
  return identifier;
}
static NSDictionary *SRDynamicDeclaration(NSString *identifier) {
  if (![identifier hasPrefix:kDynamic]) {
    return nil;
  }
  NSMutableData *data = [NSMutableData data];
  unsigned bits = 0, count = 0;
  for (const char *c = identifier.UTF8String + kDynamic.length; *c; c++) {
    const char *digit = strchr(kDigits, *c);
    if (!digit) {
      return nil;
    }
    bits = bits << 5 | (unsigned)(digit - kDigits);
    if ((count += 5) >= 8) {
      uint8_t byte = bits >> (count -= 8);
      [data appendBytes:&byte length:1];
    }
  }
  NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
  NSString *value = @"((?:[^\\\\:=,]|\\\\.)*)";
  NSRegularExpression *form = [NSRegularExpression regularExpressionWithPattern:[NSString stringWithFormat:@"^(?:\\?0=%@:)?%@=%@$", value, value, value]
                                                                        options:0 error:NULL];
  NSTextCheckingResult *parts = [form firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
  NSString *(^name)(NSUInteger) = ^NSString *(NSUInteger index) {
    NSRange range = [parts rangeAtIndex:index];
    if (range.location == NSNotFound) {
      return nil;
    }
    NSString *name = SRReplaced([text substringWithRange:range], @"\\\\(.)", @"$1");
    NSUInteger number = strtoul(name.UTF8String, NULL, 16);
    return index < 3 && number < SRNumbered().count && [[NSString stringWithFormat:@"%lX", number] isEqual:name] ? SRNumbered()[number] : name;
  };
  if (!parts || ![SRDynamicIdentifier(name(3), name(2), name(1)) isEqual:identifier]) {
    return nil;
  }
  return @{ kID : identifier, kConforms : SRList(name(1)), kTags : @{ name(2) : @[ name(3) ] } };
}

static NSDictionary *SRDeclaration(NSString *identifier) {
  SRLoadTypes();
  return gByID[identifier.lowercaseString] ?: SRDynamicDeclaration(identifier);
}
// The identifiers of all it conforms to, but itself.
static NSOrderedSet<NSString *> *SRAncestors(NSString *identifier) {
  SRLoadTypes();
  NSMutableOrderedSet *all = [NSMutableOrderedSet orderedSetWithObject:identifier.lowercaseString];
  for (NSUInteger i = 0; i < all.count; i++) {
    for (NSString *parent in SRList(SRDeclaration(all[i])[kConforms])) {
      [all addObject:parent.lowercaseString];
    }
  }
  [all removeObjectAtIndex:0];
  return all;
}
static BOOL SRConforms(NSString *identifier, NSString *to) {
  return ![identifier caseInsensitiveCompare:to] || [SRAncestors(identifier) containsObject:to.lowercaseString];
}
static NSArray<NSString *> *SRTagsOf(NSString *identifier, NSString *class) {
  return SRList(SRDeclaration(identifier)[kTags][class]);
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
      class_replaceMethod(class, @selector(isDynamic), imp_implementationWithBlock(^BOOL(id record) {
        return [[record identifier] hasPrefix:kDynamic];
      }), "B@:");
      class_replaceMethod(class, @selector(isDeclared), imp_implementationWithBlock(^BOOL(id record) {
        return gByID[[record identifier].lowercaseString] != nil;
      }), "B@:");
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

static NSArray<NSString *> *SRDeclaredWithTag(NSString *tag, NSString *class, NSString *supertype) {
  SRLoadTypes();
  NSMutableArray *identifiers = [NSMutableArray array];
  for (NSDictionary *declaration in gDeclared) {
    for (NSString *own in SRList(declaration[kTags][class])) {
      if (![own caseInsensitiveCompare:tag] && (!supertype || SRConforms(declaration[kID], supertype))) {
        [identifiers addObject:declaration[kID]];
        break;
      }
    }
  }
  return identifiers;
}
static NSArray<NSString *> *SRIdentifiersWithTag(NSString *tag, NSString *class, NSString *supertype) {
  NSArray *declared = SRDeclaredWithTag(tag, class, supertype);
  return declared.count ? declared : @[ SRDynamicIdentifier(tag, class, supertype) ];
}
// UTType has none for what can't be an extension or a MIME type.
static NSArray<UTType *> *SRTypesWithTag(NSString *tag, NSString *class, UTType *supertype) {
  BOOL extension = [class isEqual:UTTagClassFilenameExtension], mime = [class isEqual:UTTagClassMIMEType];
  if (!tag.length || (extension && [tag rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@" ./"]].length) ||
      (mime && ![tag containsString:@"/"])) {
    return @[];
  }
  NSMutableArray *types = [NSMutableArray array];
  for (NSString *identifier in SRIdentifiersWithTag(tag, class, supertype.identifier)) {
    [types addObject:[UTType typeWithIdentifier:identifier]];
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
  UTType *type = SRTypesWithTag(url.pathExtension, UTTagClassFilenameExtension, directory.boolValue ? UTTypeDirectory : UTTypeData).firstObject;
  if (!type || (directory.boolValue && type.isDynamic)) {
    type = directory.boolValue ? UTTypeFolder : UTTypeData;
  }
  return typed ? type : type.identifier;
}

#define NS(string) ((__bridge NSString *)(string))
static CFStringRef SRPreferredIdentifier(CFStringRef class, CFStringRef tag, CFStringRef supertype) {
  return class && tag ? CFBridgingRetain(SRIdentifiersWithTag(NS(tag), NS(class), NS(supertype)).firstObject) : NULL;
}
static CFArrayRef SRAllIdentifiers(CFStringRef class, CFStringRef tag, CFStringRef supertype) {
  return class && tag ? CFBridgingRetain(SRIdentifiersWithTag(NS(tag), NS(class), NS(supertype))) : NULL;
}
static CFStringRef SRPreferredTag(CFStringRef identifier, CFStringRef class) {
  return CFBridgingRetain(SRTagsOf(NS(identifier), NS(class)).firstObject);
}
static CFArrayRef SRAllTags(CFStringRef identifier, CFStringRef class) {
  NSArray *tags = SRTagsOf(NS(identifier), NS(class));
  return tags.count ? CFBridgingRetain(tags) : NULL;
}
static Boolean SRIdentifierConforms(CFStringRef identifier, CFStringRef to) {
  return identifier && to && SRConforms(NS(identifier), NS(to));
}
static NSDictionary *SRStaticDeclaration(CFStringRef identifier) {
  SRLoadTypes();
  return identifier ? gByID[NS(identifier).lowercaseString] : nil;
}
static Boolean SRIsDeclared(CFStringRef identifier) {
  return SRStaticDeclaration(identifier) != nil;
}
static CFStringRef SRDescription(CFStringRef identifier) {
  return CFBridgingRetain(SRStaticDeclaration(identifier)[@"UTTypeDescription"]);
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  void *replacement, *original;
} interposers[] = {
  { (void *)SRPreferredIdentifier, (void *)UTTypeCreatePreferredIdentifierForTag },
  { (void *)SRAllIdentifiers, (void *)UTTypeCreateAllIdentifiersForTag },
  { (void *)SRPreferredTag, (void *)UTTypeCopyPreferredTagWithClass },
  { (void *)SRAllTags, (void *)UTTypeCopyAllTagsWithClass },
  { (void *)SRIdentifierConforms, (void *)UTTypeConformsTo },
  { (void *)SRIsDeclared, (void *)UTTypeIsDeclared },
  { (void *)SRDescription, (void *)UTTypeCopyDescription },
};

void SRTypesStart(void) {
  Class type = NSClassFromString(@"UTType"), meta = object_getClass(type);
  // `undeclared`: also one that nobody declares and that isn't dynamic, as UIImage asks for what it can read
  UTType *(^made)(NSString *, BOOL) = ^UTType *(NSString *identifier, BOOL undeclared) {
    return SRDeclaration(identifier) || [identifier hasPrefix:kDynamic] || (undeclared && identifier) ? SRMakeType(identifier) : nil;
  };
  SEL plain = @selector(typeWithIdentifier:), any = @selector(_typeWithIdentifier:allowUndeclared:);
  SRForward(meta, plain, constant, UTType *(*)(Class, SEL, NSString *), ^UTType *(Class self, NSString *identifier) {
    return constant(self, plain, identifier) ?: made(identifier, NO);
  });
  SRReplace(meta, any, ^UTType *(Class self, NSString *identifier, BOOL undeclared) {
    return constant(self, plain, identifier) ?: made(identifier, undeclared);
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
      UTType *type = [UTType typeWithIdentifier:SRDeclaration(identifier)[kID] ?: identifier];
      if (type) {
        [types addObject:type];
      }
    }
    return types;
  });
  SRReplace(type, @selector(tags), ^NSDictionary *(UTType *self) {
    NSMutableDictionary *tags = [NSMutableDictionary dictionary];
    for (NSString *class in SRDeclaration(self.identifier)[kTags]) {
      tags[class] = SRTagsOf(self.identifier, class);
    }
    return tags;
  });
  SRReplace(type, @selector(preferredFilenameExtension), ^NSString *(UTType *self) {
    return SRTagsOf(self.identifier, UTTagClassFilenameExtension).firstObject;
  });
  SRReplace(type, @selector(preferredMIMEType), ^NSString *(UTType *self) {
    return SRTagsOf(self.identifier, UTTagClassMIMEType).firstObject;
  });
  SRReplace(type, @selector(localizedDescription), ^NSString *(UTType *self) {
    return SRDeclaration(self.identifier)[@"UTTypeDescription"];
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
  SEL one = @selector(getResourceValue:forKey:error:), many = @selector(resourceValuesForKeys:error:);
  SRForward(NSURL.class, one, getOne, BOOL (*)(NSURL *, SEL, id *, NSURLResourceKey, NSError **), ^BOOL(NSURL *self, id *value, NSURLResourceKey key, NSError **error) {
    id type = SRTypeOfFile(self, key);
    if (type && value) {
      *value = type;
    }
    return type ? YES : getOne(self, one, value, key, error);
  });
  SRForward(NSURL.class, many, getMany, NSDictionary *(*)(NSURL *, SEL, NSArray *, NSError **), ^NSDictionary *(NSURL *self, NSArray *keys, NSError **error) {
    NSMutableDictionary *types = [NSMutableDictionary dictionary];
    for (NSURLResourceKey key in keys) {
      types[key] = SRTypeOfFile(self, key);
    }
    NSMutableArray *others = [keys mutableCopy];
    [others removeObjectsInArray:types.allKeys];   // the original fails for all of them
    NSMutableDictionary *values = [getMany(self, many, others, error) mutableCopy];
    [values addEntriesFromDictionary:types];
    return values;
  });
}
