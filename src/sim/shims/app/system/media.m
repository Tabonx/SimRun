// media — `skyroom addmedia`: puts photos, videos and contacts in the device's libraries, which all its apps share. The
// runtime's own assetsd and contactsd keep them (docs/system.md); the app adds them, whether or not it may itself.
#import <Contacts/Contacts.h>
#import <Photos/Photos.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <dlfcn.h>
#import "app.h"
#import "system/system.h"
#import "tcc/tcc.h"

static NSUInteger SRAddContacts(NSString *path, NSError **error) {
  dlopen("/System/Library/Frameworks/Contacts.framework/Contacts", RTLD_NOW);
  NSData *data = [NSData dataWithContentsOfFile:path options:0 error:error];
  NSRange card = data ? [data rangeOfData:[NSData dataWithBytes:"BEGIN:VCARD" length:11] options:0 range:NSMakeRange(0, data.length)] : NSMakeRange(NSNotFound, 0);
  NSArray<CNContact *> *contacts = card.location != NSNotFound ? [NSClassFromString(@"CNContactVCardSerialization") contactsWithData:data error:error] : nil;
  if (!contacts.count) {
    return 0;
  }
  CNSaveRequest *request = [NSClassFromString(@"CNSaveRequest") new];
  for (CNContact *contact in contacts) {
    [request addContact:[contact mutableCopy] toContainerWithIdentifier:nil];
  }
  return [[NSClassFromString(@"CNContactStore") new] executeSaveRequest:request error:error] ? contacts.count : 0;
}

static BOOL SRAddPhoto(NSString *path, BOOL video, NSError **error) {
  // assetsd refuses a broken file but leaves it in DCIM, and imports it from there later, 0 pixels wide
  if (video ? !UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(path) : ![UIImage imageWithContentsOfFile:path]) {
    return NO;
  }
  dlopen("/System/Library/Frameworks/Photos.framework/Photos", RTLD_NOW);
  return [[NSClassFromString(@"PHPhotoLibrary") sharedPhotoLibrary] performChangesAndWait:^{
    PHAssetCreationRequest *request = [NSClassFromString(@"PHAssetCreationRequest") creationRequestForAsset];
    [request addResourceWithType:video ? PHAssetResourceTypeVideo : PHAssetResourceTypePhoto fileURL:[NSURL fileURLWithPath:path] options:nil];
  } error:error];
}

static void SRAddMedia(NSArray *paths, SRSystemReply reply) {
  NSUInteger photos = 0, videos = 0, contacts = 0;
  for (NSString *path in paths) {
    UTType *type = [UTType typeWithFilenameExtension:path.pathExtension];
    NSError *error = nil;
    NSUInteger added = 0;
    if (![NSFileManager.defaultManager isReadableFileAtPath:path]) {
      reply(nil, [path stringByAppendingString:@" can't be read"]);
      return;
    }
    if ([type conformsToType:UTTypeVCard]) {
      contacts += added = SRAddContacts(path, &error);
    } else if ([type conformsToType:UTTypeImage]) {
      photos += added = SRAddPhoto(path, NO, &error);
    } else if ([type conformsToType:UTTypeMovie]) {
      videos += added = SRAddPhoto(path, YES, &error);
    } else {
      reply(nil, [path stringByAppendingString:@" is no image, video or vCard"]);
      return;
    }
    if (!added) {
      reply(nil, [NSString stringWithFormat:@"%@ wasn't added: %@", path, error ?: @"there is nothing in it that iOS can read"]);
      return;
    }
  }
  reply(@{ @"photos": @(photos), @"videos": @(videos), @"contacts": @(contacts) }, nil);
}

void SRMediaStart(void) {
  dispatch_queue_t queue = dispatch_queue_create("com.tabonx.skyroom.media", DISPATCH_QUEUE_SERIAL);
  SRSystemOn(@"addmedia", ^(NSDictionary *args, SRSystemReply reply) {
    dispatch_async(queue, ^{
      SRTCCAllowAll(YES);
      SRAddMedia([args[@"paths"] isKindOfClass:NSArray.class] ? args[@"paths"] : @[], ^(id value, NSString *error) {
        SRTCCAllowAll(NO);
        dispatch_async(dispatch_get_main_queue(), ^{
          reply(value, error);
        });
      });
    });
  });
}
