#import <Foundation/Foundation.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <sys/mman.h>

__attribute__((constructor))
static void WTableProbe(void) {
    const struct mach_header_64 *h = (const void *)_dyld_get_image_header(0);
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    const struct load_command *c = (const void *)(h + 1);
    for (uint32_t k = 0; k < h->ncmds; k++, c = (const void *)((const char *)c + c->cmdsize)) {
        if (c->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const void *)c;
            if (strcmp(seg->segname, "__DATA_CONST") == 0) {
                uintptr_t addr = seg->vmaddr + slide;
                fprintf(stderr, "[WTABLE] __DATA_CONST addr=0x%lx size=%llu initprot=%d maxprot=%d\n",
                        (unsigned long)addr, seg->vmsize, seg->initprot, seg->maxprot);
                int mp = mprotect((void *)addr, vm_page_size, PROT_READ | PROT_WRITE);
                fprintf(stderr, "[WTABLE] mprotect(__DATA_CONST, RW) -> ret=%d errno=%d (%s)\n", mp, mp ? errno : 0, mp ? strerror(errno) : "OK");
                if (mp != 0) {
                    kern_return_t kr = vm_protect(mach_task_self(), addr, vm_page_size, FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
                    fprintf(stderr, "[WTABLE] vm_protect(__DATA_CONST, RW|COPY) -> kr=%d (0x%x)\n", kr, kr);
                    if (kr == KERN_SUCCESS) {
                        uint64_t orig = *(uint64_t *)addr;
                        *(volatile uint64_t *)addr = orig;
                        fprintf(stderr, "[WTABLE] WROTE TO __DATA_CONST VIA vm_protect(RW|COPY) UNDER HARDENED RUNTIME + APP SANDBOX! val=0x%llx\n", orig);
                    }
                } else {
                    uint64_t orig = *(uint64_t *)addr;
                    *(volatile uint64_t *)addr = orig;
                    fprintf(stderr, "[WTABLE] WROTE TO __DATA_CONST VIA mprotect(RW) UNDER HARDENED RUNTIME + APP SANDBOX! val=0x%llx\n", orig);
                }
            }
        }
    }
    fflush(stderr);
    exit(0);
}
