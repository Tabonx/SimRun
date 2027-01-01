// identity — made-up identifiers in place of the Mac's. A Simulator process is a process of the Mac, and MobileGestalt reads
// the serial number from the Mac's IORegistry. Built into xpcservices.dylib for the app and its helpers, and into
// identity.dylib for the runtime's daemons (docs/system.md).
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <ctype.h>
#include <stdbool.h>
#include <string.h>
#include <sys/param.h>
#include <unistd.h>
#include <uuid/uuid.h>

// unavailable in the SDK, not in the Simulator
extern kern_return_t sr_get_property(io_registry_entry_t, const io_name_t, io_struct_inband_t, uint32_t *) __asm("_IORegistryEntryGetProperty");
extern int sr_gethostuuid(uuid_t, const struct timespec *) __asm("_gethostuuid");

typedef struct {
  const char *text;
  bool number;   // a number of that name is one too, not the address of a register
  bool bytes;    // data of that name isn't text
} identifier_t;
static const identifier_t kSerial = { "SKYROOM000", .number = true }, kUUID = { "00000000-0000-0000-0000-000000000002" },
                          kChip = { "02", .number = true, .bytes = true }, kAddress = { "02:00:00:00:00:00", .bytes = true };   // as iOS gives one
enum { kFirstByte = 2 };   // of bytes, the others are 0

// What the property `name` identifies the Mac by, or NULL.
static const identifier_t *identifier(const char *name) {
  if (strcasestr(name, "ecid") || strcasestr(name, "udid")) {   // with its separators, so not "JEDEC-ID"
    return &kChip;
  }
  char plain[128];   // "unique-chip-id", "UniqueChipID"
  size_t n = 0;
  for (; *name && n < sizeof plain - 1; name++) {
    if (isalnum((unsigned char)*name)) {
      plain[n++] = (char)tolower((unsigned char)*name);
    }
  }
  plain[n] = 0;
  static const struct {
    const char *part;
    const identifier_t *is;
  } kParts[] = { { "serialnum", &kSerial }, { "ioplatformuuid", &kUUID }, { "uniqueid", &kChip }, { "uniquechipid", &kChip },
                 { "uniquedeviceid", &kChip }, { "panelid", &kChip }, { "macaddr", &kAddress }, { "bdaddr", &kAddress }, { "btaddr", &kAddress },
                 { "deviceaddr", &kAddress }, { "bluetooth", &kAddress } };
  static const typeof(*kParts) kWhole[] = { { "serial", &kSerial }, { "dieid", &kChip },
                                            { "uid", &kChip }, { "drom", &kChip }, { "domainuuid", &kUUID } };   // Thunderbolt's
  for (size_t i = 0; i < sizeof kParts / sizeof *kParts; i++) {
    if (strstr(plain, kParts[i].part)) {
      return kParts[i].is;
    }
  }
  for (size_t i = 0; i < sizeof kWhole / sizeof *kWhole; i++) {
    if (!strcmp(plain, kWhole[i].part)) {
      return kWhole[i].is;
    }
  }
  return NULL;
}
static void fill(const identifier_t *is, bool bytes, UInt8 *buffer, size_t size) {
  memset(buffer, 0, size);
  if (bytes && size) {
    buffer[0] = kFirstByte;
  } else if (size) {
    strlcpy((char *)buffer, is->text, size);
  }
}

// A copy of the property's value without the Mac's identifiers, those in a dictionary or an array too.
static CFTypeRef cleaned(CFStringRef name, CFTypeRef value) {
  CFTypeID type = CFGetTypeID(value);
  if (type == CFDictionaryGetTypeID()) {
    CFIndex count = CFDictionaryGetCount(value);
    const void **keys = calloc((size_t)count, sizeof *keys), **values = calloc((size_t)count, sizeof *values);
    CFDictionaryGetKeysAndValues(value, keys, values);
    CFMutableDictionaryRef copy = CFDictionaryCreateMutableCopy(NULL, 0, value);
    for (CFIndex i = 0; i < count; i++) {
      CFTypeRef own = cleaned(keys[i], values[i]);
      CFDictionarySetValue(copy, keys[i], own);
      CFRelease(own);
    }
    free(keys);
    free(values);
    return copy;
  }
  if (type == CFArrayGetTypeID()) {
    CFMutableArrayRef copy = CFArrayCreateMutableCopy(NULL, 0, value);
    for (CFIndex i = 0; i < CFArrayGetCount(copy); i++) {
      CFTypeRef own = cleaned(name, CFArrayGetValueAtIndex(copy, i));
      CFArraySetValueAtIndex(copy, i, own);
      CFRelease(own);
    }
    return copy;
  }
  char key[128] = "";
  const identifier_t *is = CFStringGetCString(name, key, sizeof key, kCFStringEncodingUTF8) ? identifier(key) : NULL;
  if (is && type == CFStringGetTypeID() && CFStringGetLength(value)) {
    return CFStringCreateWithCString(NULL, is->text, kCFStringEncodingUTF8);
  }
  if (is && type == CFNumberGetTypeID() && is->number) {
    return CFNumberCreate(NULL, kCFNumberIntType, &(int){ kFirstByte });
  }
  if (is && type == CFDataGetTypeID()) {
    CFMutableDataRef data = CFDataCreateMutable(NULL, 0);
    CFDataSetLength(data, CFDataGetLength(value));
    fill(is, is->bytes, CFDataGetMutableBytePtr(data), (size_t)CFDataGetLength(data));
    return data;
  }
  return CFRetain(value);
}
static CFTypeRef replaced(CFStringRef name, CFTypeRef value) {
  CFTypeRef own = value ? cleaned(name, value) : NULL;
  if (value) {
    CFRelease(value);
  }
  return own;
}

static CFTypeRef my_create_property(io_registry_entry_t entry, CFStringRef key, CFAllocatorRef allocator, IOOptionBits options) {
  return replaced(key, IORegistryEntryCreateCFProperty(entry, key, allocator, options));
}
static CFTypeRef my_search_property(io_registry_entry_t entry, const io_name_t plane, CFStringRef key, CFAllocatorRef allocator, IOOptionBits options) {
  return replaced(key, IORegistryEntrySearchCFProperty(entry, plane, key, allocator, options));
}
static kern_return_t my_create_properties(io_registry_entry_t entry, CFMutableDictionaryRef *properties, CFAllocatorRef allocator, IOOptionBits options) {
  kern_return_t kr = IORegistryEntryCreateCFProperties(entry, properties, allocator, options);
  if (!kr) {
    *properties = (CFMutableDictionaryRef)replaced(CFSTR(""), *properties);
  }
  return kr;
}
static kern_return_t my_get_property(io_registry_entry_t entry, const io_name_t name, io_struct_inband_t buffer, uint32_t *size) {
  uint32_t room = *size;
  kern_return_t kr = sr_get_property(entry, name, buffer, size);
  const identifier_t *is = kr ? NULL : identifier(name);
  if (!is) {
    return kr;
  }
  CFStringRef key = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
  CFTypeRef value = key ? IORegistryEntryCreateCFProperty(entry, key, NULL, 0) : NULL;   // the bytes alone don't tell a string from data
  CFTypeID type = value ? CFGetTypeID(value) : CFDataGetTypeID();
  if (type == CFStringGetTypeID() && *size > 1) {
    *size = (uint32_t)MIN(strlen(is->text) + 1, room);
    fill(is, false, (UInt8 *)buffer, *size);
  } else if (type == CFDataGetTypeID() || (type == CFNumberGetTypeID() && is->number)) {
    fill(is, is->bytes || type == CFNumberGetTypeID(), (UInt8 *)buffer, *size);
  }
  if (value) {
    CFRelease(value);
  }
  if (key) {
    CFRelease(key);
  }
  return kr;
}
static int my_gethostuuid(uuid_t uuid, const struct timespec *wait) {
  return uuid_parse(kUUID.text, uuid);
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *new, *old;
} interposers[] = {
  { (const void *)my_create_property, (const void *)IORegistryEntryCreateCFProperty },
  { (const void *)my_search_property, (const void *)IORegistryEntrySearchCFProperty },
  { (const void *)my_create_properties, (const void *)IORegistryEntryCreateCFProperties },
  { (const void *)my_get_property, (const void *)sr_get_property },
  { (const void *)my_gethostuuid, (const void *)sr_gethostuuid },
};
