// entitled — a program whose entitlements allow it the contacts and adding photos, as those of the system's apps do, and not
// the photos. Exits with 0 when it can use the contacts without asking.
#import <Contacts/Contacts.h>
#import <Photos/Photos.h>

int main(void) {
  @autoreleasepool {
    NSInteger contacts = [CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts];
    NSInteger photos = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
    NSInteger adding = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelAddOnly];
    CNMutableContact *eva = [CNMutableContact new];
    eva.givenName = @"Eva";
    CNSaveRequest *request = [CNSaveRequest new];
    [request addContact:eva toContainerWithIdentifier:nil];
    NSError *error = nil;
    BOOL saved = [[CNContactStore new] executeSaveRequest:request error:&error];
    printf("contacts %ld, photos %ld, adding photos %ld, %s\n", (long)contacts, (long)photos, (long)adding, saved ? "saved" : error.description.UTF8String);
    return contacts != CNAuthorizationStatusAuthorized || photos != PHAuthorizationStatusNotDetermined || adding != PHAuthorizationStatusAuthorized || !saved;
  }
}
