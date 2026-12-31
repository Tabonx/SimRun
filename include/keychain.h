// keychain.h — SkyRoom's fake keychain store, shared by the keychain module (every app's SecItem* calls) and SkyRoom.app (the
// inspector's tab Data). Objective-C (Foundation) code only. See docs/keychain.md.
//
// One XML property list, SRKC_FILE, for all iOS apps in their default profile, one for each other profile, and one for each profile
// of a macOS app: no encryption, readable and editable by hand. Every access holds flock(2) on "<file>.lock" (shared to read, exclusive to write); writes replace the file
// atomically. The file is the only state: apps don't cache it, so changes made by SkyRoom (or an editor) apply at once.
//
//   { version: 1,
//     items: [ { class:      "genp" | "inet" | "keys" | "cert"    (kSecClass value; identities are a cert + its key)
//                uuid:       string                               (our id; persistent refs carry it)
//                creator:    string                               (bundle id of the app that added it; SkyRoom only)
//                attributes: { acct, svce, agrp, pdmn, sync, cdat, mdat, labl, ... }   (kSecAttr* keys, plist values);
//                                                                   without agrp it is in macOS's file-based keychain
//                value:      string | data }, ... ] }             (kSecValueData; a password is a string when it is
//                                                                   UTF-8, key/cert data is the external representation)
#pragma once
#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

#define SRKC_FILE "Library/Keychains/skyroom-keychain.plist"   // relative to SKYROOM_SHARED of the apps, on macOS to their home

// Loads the items, runs `body` on them (mutable) and, if `write` and body returns YES, saves them. The whole call
// holds the store's lock. Returns NO if the file exists but can't be read (it is then left alone) or can't be saved.
// With busy, report contention instead of waiting for a possibly stopped writer.
static inline BOOL srkc_transact_checked(NSString *path, BOOL write, BOOL *busy, BOOL (^body)(NSMutableArray<NSMutableDictionary *> *items)) {
  [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  int lock = open([path stringByAppendingString:@".lock"].fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
  if (lock < 0) {
    return NO;
  }
  if (flock(lock, (write ? LOCK_EX : LOCK_SH) | (busy ? LOCK_NB : 0))) {
    if (busy) {
      *busy = errno == EWOULDBLOCK;
    }
    close(lock);
    return NO;
  }
  NSMutableArray *items = [NSMutableArray array];
  NSError *error = nil;
  NSData *d = [NSData dataWithContentsOfFile:path options:0 error:&error];
  BOOL ok = d || error.code == NSFileReadNoSuchFileError;
  if (d.length) {
    NSDictionary *root = [NSPropertyListSerialization propertyListWithData:d options:NSPropertyListMutableContainers format:NULL error:NULL];
    id a = [root isKindOfClass:NSDictionary.class] ? root[@"items"] : nil;
    if ([a isKindOfClass:NSMutableArray.class]) {
      for (id it in a) {
        if ([it isKindOfClass:NSMutableDictionary.class] && [it[@"class"] isKindOfClass:NSString.class]) {
          [items addObject:it];
        }
      }
    } else {
      ok = NO;   // damaged (hand-edited?): don't overwrite it
    }
  }
  if (ok && body(items) && write) {
    NSData *out = [NSPropertyListSerialization dataWithPropertyList:@{ @"version": @1, @"items": items } format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    ok = out && [out writeToFile:path options:NSDataWritingAtomic error:NULL];
    if (ok) {
      chmod(path.fileSystemRepresentation, 0600);   // plaintext secrets: owner only
    }
  }
  flock(lock, LOCK_UN);
  close(lock);
  return ok;
}

static inline BOOL srkc_transact(NSString *path, BOOL write, BOOL (^body)(NSMutableArray<NSMutableDictionary *> *items)) {
  return srkc_transact_checked(path, write, NULL, body);
}
