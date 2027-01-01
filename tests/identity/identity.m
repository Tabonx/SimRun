// identity — where the Mac's identifiers can be read, built for the Mac and for the Simulator. It prints the names of places, never
// an identifier:
//   identity known <file>         writes the identifiers to the file, on the Mac
//   identity read <file>          tells every place where this process reads one of them
//   identity files <file> <dir>   tells the files in which one of them stands
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <ifaddrs.h>
#include <net/if_dl.h>
#include <sys/socket.h>
#include <sys/sysctl.h>

extern kern_return_t GetProperty(io_registry_entry_t, const io_name_t, io_struct_inband_t, uint32_t *) __asm("_IORegistryEntryGetProperty");
extern int HostUUID(uuid_t, const struct timespec *) __asm("_gethostuuid");

static NSMutableDictionary<NSString *, NSMutableSet<NSData *> *> *gKnown;
static NSCountedSet<NSString *> *gFound;

static NSData *Bytes(id value) {
  if ([value isKindOfClass:NSNumber.class]) {
    uint64_t n = [value unsignedLongLongValue];
    return [NSData dataWithBytes:&n length:sizeof n];
  }
  return [value isKindOfClass:NSString.class] ? [value dataUsingEncoding:NSUTF8StringEncoding] : [value isKindOfClass:NSData.class] ? value : nil;
}

// ---------- known
static void Know(NSString *name, NSData *bytes) {
  NSUInteger length = bytes.length, different = 0;
  const uint8_t *b = bytes.bytes;
  while (length && !b[length - 1]) {
    length--;
  }
  for (NSUInteger i = 0; i < length; i++) {
    different += b[i] && !memchr(b, b[i], i);
  }
  if (different < 4) {
    return;   // none, or an address that macOS hides
  }
  NSMutableSet *forms = gKnown[name] ?: (gKnown[name] = [NSMutableSet set]);
  [forms addObject:[bytes subdataWithRange:NSMakeRange(0, length)]];
}
static void KnowNumber(NSString *name, NSData *bytes, BOOL address) {
  Know(name, bytes);
  const uint8_t *b = bytes.bytes;
  NSMutableArray *hex = [NSMutableArray array];
  for (NSUInteger i = 0; i < bytes.length; i++) {
    [hex addObject:[NSString stringWithFormat:@"%02x", b[address ? i : bytes.length - 1 - i]]];
  }
  for (NSString *between in address ? @[ @":", @"-", @"" ] : @[ @"" ]) {
    NSString *text = [hex componentsJoinedByString:between];
    while ([text hasPrefix:@"00"] && text.length > 8) {
      text = [text substringFromIndex:2];
    }
    Know(name, Bytes(text));
    Know(name, Bytes(text.uppercaseString));
  }
}
static void EachEntry(void (^look)(io_registry_entry_t entry, NSDictionary *properties)) {
  for (NSString *plane in @[ @"IOService", @"IODeviceTree" ]) {
    io_iterator_t all = 0;
    IORegistryCreateIterator(0, plane.UTF8String, kIORegistryIterateRecursively, &all);
    for (io_registry_entry_t entry; (entry = IOIteratorNext(all)); IOObjectRelease(entry)) {
      @autoreleasepool {
        CFMutableDictionaryRef properties = NULL;
        if (!IORegistryEntryCreateCFProperties(entry, &properties, NULL, 0) && properties) {
          look(entry, CFBridgingRelease(properties));
        }
      }
    }
    IOObjectRelease(all);
  }
}
static void KnowAll(void) {
  EachEntry(^(io_registry_entry_t entry, NSDictionary *p) {
    for (NSString *key in @[ @"IOPlatformSerialNumber", @"mlb-serial-number", @"BatterySerialNumber", @"raw-panel-serial-number" ]) {
      Know(key, Bytes(p[key]));
    }
    for (NSString *key in @[ @"IOMACAddress", @"local-mac-address" ]) {
      if ([Bytes(p[key]) length] == 6) {
        KnowNumber(@"MAC address", p[key], YES);
      }
    }
    for (NSString *key in p) {
      if (Bytes(p[key]) && ([key.lowercaseString containsString:@"ecid"] || [key.lowercaseString containsString:@"udid"] || [key isEqual:@"unique-chip-id"] || [key isEqual:@"die-id"])) {
        KnowNumber(key, Bytes(p[key]), NO);
      }
    }
    Know(@"unique-device-id", Bytes(p[@"unique-device-id"]));
    if (IOObjectConformsTo(entry, "IOThunderboltSwitch")) {
      KnowNumber(@"Thunderbolt UID", Bytes(p[@"UID"]), NO);
      Know(@"Thunderbolt DROM", Bytes(p[@"DROM"]));
    }
    for (NSString *key in @[ @"IOPlatformUUID", @"Domain UUID" ]) {
      NSUUID *uuid = [p[key] isKindOfClass:NSString.class] ? [[NSUUID alloc] initWithUUIDString:p[key]] : nil;
      if (uuid) {
        uuid_t bytes;
        [uuid getUUIDBytes:bytes];
        Know(key, [NSData dataWithBytes:bytes length:sizeof bytes]);
        Know(key, Bytes(uuid.UUIDString));
        Know(key, Bytes(uuid.UUIDString.lowercaseString));
      }
    }
  });
}

// ---------- read
static NSArray<NSString *> *KnownIn(NSData *data) {
  NSMutableArray *names = [NSMutableArray array];
  for (NSString *name in gKnown) {
    for (NSData *form in gKnown[name]) {
      if (data.length >= form.length && [data rangeOfData:form options:0 range:NSMakeRange(0, data.length)].length) {
        [names addObject:name];
        break;
      }
    }
  }
  return names;
}
static void Look(NSString *place, id value) {
  if ([value isKindOfClass:NSDictionary.class]) {
    for (id key in value) {
      Look([NSString stringWithFormat:@"%@ %@", place, key], value[key]);
    }
  } else if ([value isKindOfClass:NSArray.class]) {
    for (id one in value) {
      Look(place, one);
    }
  } else {
    for (NSString *name in KnownIn(Bytes(value))) {
      [gFound addObject:[NSString stringWithFormat:@"%@ in %@", name, place]];
    }
  }
}
static BOOL IsMadeUp(id value) {   // docs/system.md
  if ([value isKindOfClass:NSData.class] && [value length]) {
    NSMutableData *bytes = [NSMutableData dataWithLength:[value length]];
    *(uint8_t *)bytes.mutableBytes = 2;
    return [value isEqual:bytes];
  }
  return [@[ @2, @"02", @"02:00:00:00:00:00", @"SKYROOM000", @"00000000-0000-0000-0000-000000000002" ] containsObject:value ?: @""];
}
static void ReadRegistry(void) {
  __block NSUInteger entries = 0;
  EachEntry(^(io_registry_entry_t entry, NSDictionary *properties) {
    entries++;
    for (NSString *key in properties) {
      Look([@"CreateCFProperties " stringByAppendingString:key], properties[key]);
      id value = CFBridgingRelease(IORegistryEntryCreateCFProperty(entry, (__bridge CFStringRef)key, NULL, 0));
      Look([@"CreateCFProperty " stringByAppendingString:key], value);
      io_struct_inband_t buffer;
      uint32_t size = sizeof buffer;
      if (strlen(key.UTF8String) < sizeof(io_name_t) && !GetProperty(entry, key.UTF8String, buffer, &size)) {
        NSData *bytes = [NSData dataWithBytes:buffer length:size];
        Look([@"GetProperty " stringByAppendingString:key], bytes);
        if (size && IsMadeUp(value) && ![value isEqual:[value isKindOfClass:NSData.class] ? bytes : [value isKindOfClass:NSNumber.class] ? @(buffer[0]) : @(buffer)]) {
          [gFound addObject:[@"another value than CreateCFProperty's in GetProperty " stringByAppendingString:key]];
        }
      }
    }
  });
  for (NSString *key in @[ @"IOPlatformSerialNumber", @"IOPlatformUUID", @"unique-chip-id", @"serial-number", @"IOMACAddress" ]) {
    Look([@"SearchCFProperty " stringByAppendingString:key],
         CFBridgingRelease(IORegistryEntrySearchCFProperty(IORegistryGetRootEntry(0), "IOService", (__bridge CFStringRef)key, NULL, kIORegistryIterateRecursively)));
    Look([@"SearchCFProperty " stringByAppendingString:key],
         CFBridgingRelease(IORegistryEntrySearchCFProperty(IORegistryGetRootEntry(0), "IODeviceTree", (__bridge CFStringRef)key, NULL, kIORegistryIterateRecursively)));
  }
  printf("IORegistry: %s\n", entries > 100 ? "read" : "empty");
}
static void ReadGestalt(void) {
  CFTypeRef (*copy)(CFStringRef, CFDictionaryRef) = dlsym(dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_NOW), "MGCopyAnswer");
  for (NSString *question in @[ @"SerialNumber", @"MLBSerialNumber", @"UniqueDeviceID", @"UniqueDeviceIDData", @"UniqueChipID", @"DieId", @"WifiAddress",
                                @"WifiAddressData", @"BluetoothAddress", @"BluetoothAddressData", @"EthernetMacAddress", @"BatterySerialNumber" ]) {
    Look([@"MobileGestalt " stringByAppendingString:question], copy ? CFBridgingRelease(copy((__bridge CFStringRef)question, NULL)) : nil);
  }
}
static void ReadSystem(void) {
  uuid_t uuid = { 0 };
  HostUUID(uuid, &(struct timespec){ .tv_sec = 2 });
  Look(@"gethostuuid", [NSData dataWithBytes:uuid length:sizeof uuid]);
  struct ifaddrs *all = NULL;
  getifaddrs(&all);
  for (struct ifaddrs *one = all; one; one = one->ifa_next) {
    if (one->ifa_addr && one->ifa_addr->sa_family == AF_LINK) {
      Look(@"getifaddrs", [NSData dataWithBytes:one->ifa_addr length:one->ifa_addr->sa_len]);
    }
  }
  int oid[CTL_MAXNAME + 2] = { 0, 2, 1 };
  size_t depth = 1;
  NSUInteger names = 0;
  for (;; names++) {
    int next[CTL_MAXNAME];
    size_t size = sizeof next;
    if (sysctl(oid, (u_int)depth + 2, next, &size, NULL, 0) || !size) {
      break;
    }
    depth = size / sizeof *next;
    memcpy(oid + 2, next, size);
    char name[512] = "";
    size_t length = sizeof name;
    int ask[CTL_MAXNAME + 2] = { 0, 1 };
    memcpy(ask + 2, next, size);
    sysctl(ask, (u_int)depth + 2, name, &length, NULL, 0);
    NSMutableData *value = [NSMutableData dataWithLength:1 << 16];
    length = value.length;
    if (!sysctl(next, (u_int)depth, value.mutableBytes, &length, NULL, 0)) {
      Look([NSString stringWithFormat:@"sysctl %s", name], [value subdataWithRange:NSMakeRange(0, length)]);
    }
  }
  printf("sysctl: %s\n", names > 100 ? "read" : "empty");
}

static void ReadFiles(NSString *directory) {
  for (NSString *file in [NSFileManager.defaultManager enumeratorAtPath:directory]) {
    @autoreleasepool {
      if (KnownIn(Bytes(file)).count) {
        [gFound addObject:@"the name of a file"];
        continue;
      }
      NSData *data = [NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:file] options:NSDataReadingMappedIfSafe error:NULL];
      for (NSString *name in KnownIn(data)) {
        [gFound addObject:[NSString stringWithFormat:@"%@ in %@", name, file]];
      }
    }
  }
}

int main(int argc, char *argv[]) {
  @autoreleasepool {
    NSString *mode = argc > 2 ? @(argv[1]) : @"", *file = argc > 2 ? @(argv[2]) : nil;
    gKnown = [NSMutableDictionary dictionary];
    gFound = [NSCountedSet set];
    if ([mode isEqual:@"known"]) {
      KnowAll();
      [[NSKeyedArchiver archivedDataWithRootObject:gKnown requiringSecureCoding:NO error:NULL] writeToFile:file atomically:YES];
      puts([[gKnown.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@"\n"].UTF8String);
      return 0;
    }
    NSSet *classes = [NSSet setWithArray:@[ NSMutableDictionary.class, NSMutableSet.class, NSString.class, NSData.class ]];
    gKnown = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:[NSData dataWithContentsOfFile:file] error:NULL];
    if (!gKnown.count) {
      puts("nothing known");
      return 2;
    }
    if ([mode isEqual:@"read"]) {
      ReadRegistry();
      ReadGestalt();
      ReadSystem();
    } else if (argc > 3) {
      ReadFiles(@(argv[3]));
    }
    for (NSString *found in [gFound.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
      printf("FOUND %s\n", found.UTF8String);
    }
    return gFound.count != 0;
  }
}
