#import <Foundation/Foundation.h>
#import <CoreData/CoreData.h>
#import <CloudKit/CloudKit.h>
#import <objc/runtime.h>

static void DumpMethods(Class cls, const char *filter) {
    unsigned int count = 0;
    Method *ms = class_copyMethodList(cls, &count);
    for (unsigned int i = 0; i < count; i++) {
        const char *name = sel_getName(method_getName(ms[i]));
        if (!filter || strcasestr(name, filter)) {
            printf("  -[%s %s]\n", class_getName(cls), name);
        }
    }
    free(ms);
}

int main(void) {
    printf("=== CKDatabase methods matching Operation/add/perform ===\n");
    DumpMethods(CKDatabase.class, "operation");
    printf("=== CKSyncEngine methods matching fetch/send/database ===\n");
    DumpMethods(NSClassFromString(@"CKSyncEngine"), "database");
    DumpMethods(NSClassFromString(@"CKSyncEngine"), "operation");
    printf("=== PFCloudKitExporter / PFCloudKitImporter (CoreData CloudKit internals!) ===\n");
    const char *cdClasses[] = { "PFCloudKitExporter", "PFCloudKitImporter", "PFCloudKitImportRecordsWorkItem", "PFCloudKitExportContext", "CKSyncEngine" };
    for (int i = 0; i < 5; i++) {
        Class c = NSClassFromString(@(cdClasses[i]));
        printf("Class %s -> %s\n", cdClasses[i], c ? "EXISTS" : "MISSING");
        if (c) DumpMethods(c, "database");
        if (c) DumpMethods(c, "operation");
    }
    return 0;
}
