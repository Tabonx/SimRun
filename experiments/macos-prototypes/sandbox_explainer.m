#import <Foundation/Foundation.h>
#include <execinfo.h>
#include <fcntl.h>
#include <errno.h>
#include <dlfcn.h>

// Private libsystem_sandbox API (declared in <sandbox.h> / libsystem_sandbox.dylib)
enum sandbox_filter_type { SANDBOX_FILTER_NONE = 0, SANDBOX_FILTER_PATH = 1 };
extern int sandbox_check(pid_t pid, const char *operation, enum sandbox_filter_type type, ...);

static void ExplainDenial(const char *path, int oflag) {
    const char *op = (oflag & (O_WRONLY | O_RDWR | O_CREAT)) ? "file-write-data" : "file-read-data";
    int denied = sandbox_check(getpid(), op, SANDBOX_FILTER_PATH, path);
    if (denied == 1) {
        const char *hint = "outside sandbox container (add user-selected file entitlement / NSOpenPanel or move into container)";
        if (strstr(path, "/Desktop/")) hint = "missing com.apple.security.files.user-selected.read-write or Desktop access";
        else if (strstr(path, "/Downloads/")) hint = "missing com.apple.security.files.downloads.read-write";
        else if (strstr(path, "/Movies/")) hint = "missing com.apple.security.assets.movies.read-write";
        else if (strstr(path, "/Pictures/")) hint = "missing com.apple.security.assets.pictures.read-write";
        void *frames[8];
        int n = backtrace(frames, 8);
        char **syms = backtrace_symbols(frames, n);
        fprintf(stderr, "\n[SANDBOX-EXPLAINER] DENIED %s on \"%s\"\n  Likely fix: %s\n  Caller: %s\n",
                op, path, hint, n > 1 ? syms[1] : "?");
        free(syms);
        fflush(stderr);
    }
}

__attribute__((constructor))
static void TestSandboxExplain(void) {
    // Test trying to write to ~/Desktop and ~/Downloads inside App Sandbox!
    const char *homeEnv = getenv("SIMRUN_REAL_HOME");
    NSString *baseHome = homeEnv ? @(homeEnv) : NSHomeDirectory();
    NSString *deskPath = [baseHome stringByAppendingPathComponent:@"Desktop/simrun-forbidden.txt"];
    NSString *dlPath = [baseHome stringByAppendingPathComponent:@"Downloads/simrun-forbidden.txt"];
    const char *paths[] = { deskPath.fileSystemRepresentation, dlPath.fileSystemRepresentation, "/etc/hosts" };
    for (int i = 0; i < 3; i++) {
        int fd = open(paths[i], i < 2 ? (O_WRONLY | O_CREAT) : O_RDONLY, 0644);
        if (fd < 0 && (errno == EPERM || errno == EACCES)) {
            ExplainDenial(paths[i], i < 2 ? O_WRONLY : O_RDONLY);
        } else if (fd >= 0) {
            fprintf(stderr, "[SANDBOX-EXPLAINER] ALLOWED open(\"%s\")\n", paths[i]);
            close(fd);
        }
    }
    fflush(stderr);
    exit(0);
}
