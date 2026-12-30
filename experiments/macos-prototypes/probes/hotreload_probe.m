#import <AppKit/AppKit.h>
#import <libkern/OSCacheControl.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <os/lock.h>
#import <pthread.h>
#import <sys/mman.h>
#import <dlfcn.h>

__attribute__((noinline))
static int TargetFunc(void) {
    return 42;
}

__attribute__((noinline))
static int ReplacementFunc(void) {
    return 1337;
}

static void TestPatching(void) {
    fprintf(stderr, "=== HOT RELOAD MEMORY PROBE (pid=%d) ===\n", getpid());

    // 1. Test plain anonymous mmap + mprotect(PROT_READ|PROT_EXEC)
    void *anon = mmap(NULL, vm_page_size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    // ARM64: mov w0, #777; ret -> 0x52806120, 0xd65f03c0
    uint32_t code[2] = { 0x52806120, 0xd65f03c0 };
    memcpy(anon, code, sizeof code);
    int mp = mprotect(anon, vm_page_size, PROT_READ | PROT_EXEC);
    fprintf(stderr, "[1] anon mprotect(RX): ret=%d errno=%d (%s)\n", mp, mp ? errno : 0, mp ? strerror(errno) : "OK");
    if (mp == 0) {
        sys_icache_invalidate(anon, sizeof code);
        int (*fn)(void) = (int (*)(void))anon;
        fprintf(stderr, "    executed anon RX fn() = %d (expected 777)\n", fn());
    }

    // 2. Test MAP_JIT + pthread_jit_write_protect_np
    void *jit = mmap(NULL, vm_page_size, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_ANON | MAP_PRIVATE | MAP_JIT, -1, 0);
    fprintf(stderr, "[2] mmap(MAP_JIT): ptr=%p errno=%d (%s)\n", jit, jit == MAP_FAILED ? errno : 0, jit == MAP_FAILED ? strerror(errno) : "OK");
    if (jit != MAP_FAILED) {
        pthread_jit_write_protect_np(0);
        memcpy(jit, code, sizeof code);
        pthread_jit_write_protect_np(1);
        sys_icache_invalidate(jit, sizeof code);
        int (*fn)(void) = (int (*)(void))jit;
        fprintf(stderr, "    executed MAP_JIT fn() = %d (expected 777)\n", fn());
    }

    // 3. Test SimRun's vm_remap self-patching over signed __TEXT page (TargetFunc -> ReplacementFunc)!
    fprintf(stderr, "[3] TargetFunc() BEFORE patch = %d\n", TargetFunc());
    uintptr_t from = (uintptr_t)&TargetFunc;
    uintptr_t to = (uintptr_t)&ReplacementFunc;
    uintptr_t page = trunc_page(from);
    void *copy = mmap(NULL, vm_page_size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    memcpy(copy, (const void *)page, vm_page_size);
    uint32_t branch = 0x14000000 | (((to - from) / 4) & 0x3ffffff);
    memcpy((uint8_t *)copy + (from - page), &branch, 4);
    int mp2 = mprotect(copy, vm_page_size, PROT_READ | PROT_EXEC);
    if (mp2 == 0) {
        sys_icache_invalidate(copy, vm_page_size);
        vm_address_t addr = page;
        vm_prot_t cur, maxp;
        kern_return_t kr = vm_remap(mach_task_self(), &addr, vm_page_size, 0,
                                    VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, mach_task_self(),
                                    (vm_address_t)copy, TRUE, &cur, &maxp, VM_INHERIT_COPY);
        fprintf(stderr, "    vm_remap over __TEXT: kr=%d (0x%x)\n", kr, kr);
        if (kr == KERN_SUCCESS) {
            sys_icache_invalidate((void *)page, vm_page_size);
            fprintf(stderr, "    TargetFunc() AFTER vm_remap patch = %d (expected 1337!)\n", TargetFunc());
        }
    } else {
        fprintf(stderr, "    vm_remap skipped because mprotect(RX) failed: errno=%d (%s)\n", errno, strerror(errno));
    }
    munmap(copy, vm_page_size);
    if (anon != MAP_FAILED) munmap(anon, vm_page_size);
    if (jit != MAP_FAILED) munmap(jit, vm_page_size);
    fflush(stderr);
}

__attribute__((constructor))
static void ProbeInit(void) {
    TestPatching();
    exit(0);
}
