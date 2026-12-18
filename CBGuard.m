// CBGuard - guards SpringBoard against CarBridge 2.1.1's scene foreground assertion.
// Build: .github/workflows/build.yml (macOS runner, Apple clang, arm64 + arm64e).
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <dispatch/dispatch.h>
#import <ptrauth.h>
#import <stdio.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <time.h>
#include <sys/stat.h>
#include <stdlib.h>
#include <stdarg.h>

static IMP g_carBridgeEntry = NULL;
static BOOL g_wrapped = NO;
static const char *kLogPath = "/var/mobile/Library/Caches/CBGuard.log";
static const char *kBootPath = "/var/mobile/Library/Caches/CBGuard.boots";

static void cbg_raw(const char *tag) {
    const char *paths[] = { "/var/mobile/Library/Caches/CBGuard.raw", "/tmp/CBGuard.raw" };
    for (int i = 0; i < 2; i++) {
        int fd = open(paths[i], O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd >= 0) { write(fd, tag, strlen(tag)); close(fd); return; }
    }
}

static void cbg_rawfmt(const char *fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf) - 1, fmt, ap);
    va_end(ap);
    if (n > 0) {
        if (n > (int)sizeof(buf) - 1) n = (int)sizeof(buf) - 1;
        const char *paths[] = { "/var/mobile/Library/Caches/CBGuard.raw", "/tmp/CBGuard.raw" };
        for (int i = 0; i < 2; i++) {
            int fd = open(paths[i], O_WRONLY | O_CREAT | O_APPEND, 0644);
            if (fd >= 0) { write(fd, buf, n); close(fd); return; }
        }
    }
}

static void cbg_log(NSString *msg) {
    cbg_raw("[log] enter\n");
    @try {
        NSString *line = [NSString stringWithFormat:@"[CBGuard] %@ %@\n", [NSDate date], msg ?: @""];
        cbg_raw("[log] formatted\n");
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        cbg_raw("[log] data\n");
        int fd = open(kLogPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd >= 0) {
            write(fd, data.bytes, data.length);
            close(fd);
            cbg_raw("[log] wrote\n");
        }
    } @catch (__unused NSException *e) {
        cbg_raw("[log] exception\n");
    }
}

static const void *cbg_strip(const void *p) {
    if (!p) return NULL;
    return ptrauth_strip(p, ptrauth_key_function_pointer);
}

// Returns YES if this SpringBoard boot is allowed to install the guard.
// If SpringBoard restarts 3 times within 120s, skip installing (avoid crash loop / safe mode).
static BOOL cbg_boot_allowed(void) {
    time_t now = time(NULL);
    int rapid = 0;
    struct stat st;
    if (stat(kBootPath, &st) == 0 && (now - st.st_mtime) <= 120) {
        char buf[32] = {0};
        int fd = open(kBootPath, O_RDONLY);
        if (fd >= 0) {
            ssize_t n = read(fd, buf, sizeof(buf) - 1);
            close(fd);
            if (n > 0) rapid = atoi(buf);
        }
    }
    rapid++;
    char out[32];
    int len = snprintf(out, sizeof(out), "%d", rapid);
    int fd = open(kBootPath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) { write(fd, out, len); close(fd); }
    if (rapid >= 3) {
        cbg_log([NSString stringWithFormat:@"CRASH-LOOP-GUARD rapid=%d skip guard this boot", rapid]);
        return NO;
    }
    return YES;
}

static BOOL cbg_is_carBridge_imp(IMP imp) {
    const void *p = cbg_strip((const void *)imp);
    if (!p) return NO;
    Dl_info info;
    memset(&info, 0, sizeof(info));
    if (dladdr(p, &info) && info.dli_fname) {
        if (strstr(info.dli_fname, "CarBridge") != NULL) return YES;
    }
    return NO;
}

static void cbg_guard(id self, SEL _cmd, id sceneHandle, id diff, id previousSettings) {
    IMP entry = g_carBridgeEntry;
    if (!entry) return;
    @try {
        ((void (*)(id, SEL, id, id, id))entry)(self, _cmd, sceneHandle, diff, previousSettings);
    } @catch (NSException *e) {
        cbg_log([NSString stringWithFormat:@"CAUGHT %@: %@", e.name, e.reason]);
    } @catch (id any) {
        cbg_log(@"CAUGHT non-NSException");
    }
}

static void cbg_log_imp_state(const char *tag) {
    Class cls = objc_getClass("SBAppViewController");
    SEL sel = NSSelectorFromString(@"sceneHandle:didUpdateSettingsWithDiff:previousSettings:");
    Method m = (cls && sel) ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m) { cbg_log([NSString stringWithFormat:@"%s class/method missing", tag]); return; }
    IMP cur = method_getImplementation(m);
    const void *p = cbg_strip((const void *)cur);
    Dl_info info;
    memset(&info, 0, sizeof(info));
    const char *path = (dladdr(p, &info) && info.dli_fname) ? info.dli_fname : "(none)";
    cbg_log([NSString stringWithFormat:@"%s cur=%p path=%s wrapped=%d", tag, p, path, g_wrapped]);
}

static void cbg_try_install(void) {
    if (g_wrapped) return;
    Class cls = objc_getClass("SBAppViewController");
    if (!cls) return;
    SEL sel = NSSelectorFromString(@"sceneHandle:didUpdateSettingsWithDiff:previousSettings:");
    if (!sel) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP cur = method_getImplementation(m);
    if (!cur) return;
    if (!cbg_is_carBridge_imp(cur)) return; // wait until CarBridge's hook is installed

    g_carBridgeEntry = cur;
    method_setImplementation(m, (IMP)cbg_guard);
    g_wrapped = YES;
    cbg_log_imp_state("WRAPPED");
    cbg_rawfmt("WRAPPED cur=%p guard=%p\n", cbg_strip((const void *)cur), cbg_strip((const void *)cbg_guard));
}

static void cbg_poll(int n) {
    if (g_wrapped || n > 300) return;
    cbg_try_install();
    if (g_wrapped) return;
    if (n == 4 || n == 30 || n == 120) {
        cbg_log_imp_state("POLL");
        Class cls = objc_getClass("SBAppViewController");
        SEL sel = NSSelectorFromString(@"sceneHandle:didUpdateSettingsWithDiff:previousSettings:");
        Method m = (cls && sel) ? class_getInstanceMethod(cls, sel) : NULL;
        IMP cur = m ? method_getImplementation(m) : NULL;
        const void *p = cbg_strip((const void *)cur);
        Dl_info info; memset(&info, 0, sizeof(info));
        const char *path = (p && dladdr(p, &info) && info.dli_fname) ? info.dli_fname : "(none)";
        cbg_rawfmt("POLL n=%d cur=%p path=%s\n", n, p, path);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(500 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        cbg_poll(n + 1);
    });
}

__attribute__((constructor)) static void cbg_ctor(void) {
    BOOL allowed = cbg_boot_allowed();
    cbg_raw("ctor-enter\n");
    cbg_log(allowed ? @"loaded" : @"loaded (disabled)");
    if (!allowed) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        cbg_raw("async-enter\n");
        cbg_poll(0);
    });
}
