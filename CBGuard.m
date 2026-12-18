// CBGuard - guards SpringBoard against CarBridge 2.1.1's scene foreground assertion.
// Build: see .github/workflows/build.yml (macOS runner, Apple clang, arm64 + arm64e).
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <dispatch/dispatch.h>
#import <ptrauth.h>
#import <stdio.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>

static IMP g_carBridgeEntry = NULL;
static BOOL g_wrapped = NO;
static const char *kLogPath = "/var/mobile/Library/Caches/CBGuard.log";

static void cbg_raw(const char *tag) {
    const char *paths[] = { "/var/mobile/Library/Caches/CBGuard.raw", "/tmp/CBGuard.raw" };
    for (int i = 0; i < 2; i++) {
        int fd = open(paths[i], O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd >= 0) { write(fd, tag, strlen(tag)); close(fd); return; }
    }
}

static void cbg_log(NSString *msg) {
    @try {
        NSString *line = [NSString stringWithFormat:@"[CBGuard] %@ %@\n", [NSDate date], msg ?: @""];
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        int fd = open(kLogPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd >= 0) {
            write(fd, data.bytes, data.length);
            close(fd);
        }
    } @catch (__unused NSException *e) {}
}

static const void *cbg_strip(const void *p) {
    if (!p) return NULL;
    return ptrauth_strip(p, ptrauth_key_function_pointer);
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

static void cbg_try_install(void) {
    if (g_wrapped) return;
    cbg_raw("try-install\n");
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
    IMP now = class_getInstanceMethod(cls, sel) ? method_getImplementation(class_getInstanceMethod(cls, sel)) : NULL;
    cbg_log([NSString stringWithFormat:@"WRAPPED carBridgeHook=%p now=%p guard=%p",
             cbg_strip((const void *)cur), cbg_strip((const void *)now), cbg_strip((const void *)cbg_guard)]);
}

static void cbg_poll(int n) {
    if (g_wrapped || n > 300) return;
    cbg_try_install();
    if (g_wrapped) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(500 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        cbg_poll(n + 1);
    });
}

__attribute__((constructor)) static void cbg_ctor(void) {
    cbg_raw("ctor-enter\n");
    cbg_log(@"loaded");
    cbg_raw("after-log\n");
    dispatch_async(dispatch_get_main_queue(), ^{
        cbg_raw("async-enter\n");
        cbg_poll(0);
    });
}
