// Containment only. Never write FBScene settings or patch CarBridge on disk.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dispatch/dispatch.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <ptrauth.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <unistd.h>
#import <fcntl.h>
#import <time.h>
#import <stdio.h>
#import <string.h>
#import <stdlib.h>
#import <stdatomic.h>
#import "Policy.h"

static _Atomic(IMP) nextObserver;
static uintptr_t sbImage, cbImage;
static void mark(const char *tag) {
#ifndef CBG_FIXTURE
    char line[100]; int len=snprintf(line,sizeof line,"%lld pid=%d %s\n",(long long)time(NULL),getpid(),tag);
    if(len<=0 || (size_t)len>=sizeof line) return;
    int fd=open("/var/mobile/Library/Caches/CBG443.log",O_WRONLY|O_APPEND|O_CREAT|O_NOFOLLOW|O_NONBLOCK,0600);
    if(fd<0) return;
    struct stat st;
    if(!fstat(fd,&st) && S_ISREG(st.st_mode) && st.st_uid==geteuid() && st.st_nlink==1 && st.st_size<65536)
        (void)write(fd,line,(size_t)len);
    close(fd);
#else
    puts(tag);
#endif
}
static BOOL matches(NSException *e) {
    if(![e.name isEqualToString:NSInternalInconsistencyException]) return NO;
    NSString *reason=e.reason;
    if(![reason containsString:@"Something changed the scene's ("] ||
       ![reason containsString:@") foreground status out from underneath us (current mode: "]) return NO;
    NSArray<NSNumber *> *trace=e.callStackReturnAddresses;
    uintptr_t pcs[64]; size_t n=MIN(trace.count,64UL);
    for(size_t i=0;i<n;i++) pcs[i]=(uintptr_t)trace[i].unsignedLongLongValue;
    return cbgStack(pcs,n,sbImage,cbImage);
}
static void observe(id self,SEL cmd,id handle,id diff,id old) {
    IMP target=atomic_load(&nextObserver);
    @try {
        ((void (*)(id,SEL,id,id,id))target)(self,cmd,handle,diff,old);
    } @catch(NSException *e) {
        if(!matches(e)) { mark("RETHROW"); @throw; }
        mark("MATCH_443");
    }
}
static BOOL cbgWrap(Class cls,uintptr_t sb,uintptr_t cb) {
    if(!cls || !sb || !cb || atomic_load(&nextObserver)) return NO;
    SEL cmd=sel_registerName("sceneHandle:didUpdateSettingsWithDiff:previousSettings:");
    Method m=class_getInstanceMethod(cls,cmd);
    if(!m || method_getNumberOfArguments(m)!=5) return NO;
    Class parent=class_getSuperclass(cls);
    if(parent && m==class_getInstanceMethod(parent,cmd)) return NO;
    char t[64]={0}; method_getReturnType(m,t,sizeof t); if(t[0]!='v') return NO;
    for(unsigned i=0;i<5;i++) {
        method_getArgumentType(m,i,t,sizeof t);
        if(t[0]!=(i==1?':':'@') || t[1]=='?') return NO;
    }
    IMP prior=method_getImplementation(m);
    if(!prior || prior==(IMP)observe) return NO;
    sbImage=sb; cbImage=cb; atomic_store(&nextObserver,prior);
    IMP displaced=method_setImplementation(m,(IMP)observe);
    if(displaced && displaced!=prior && displaced!=(IMP)observe) atomic_store(&nextObserver,displaced);
    mark("WRAPPED"); return YES;
}
#ifndef CBG_FIXTURE
static uintptr_t image(const char *suffix,const uint8_t expected[16]) {
    size_t len=strlen(suffix); uint32_t count=_dyld_image_count();
    for(uint32_t i=0;i<count;i++) {
        const char *path=_dyld_get_image_name(i);
        if(!path || strlen(path)<len || strcmp(path+strlen(path)-len,suffix)) continue;
        const struct mach_header_64 *h=(const struct mach_header_64 *)_dyld_get_image_header(i);
        if(!h || h->magic!=MH_MAGIC_64 || h->sizeofcmds>1048576) continue;
        const uint8_t *p=(const uint8_t *)(h+1), *end=p+h->sizeofcmds;
        for(uint32_t j=0;j<h->ncmds && (size_t)(end-p)>=sizeof(struct load_command);j++) {
            const struct load_command *lc=(const void *)p;
            if(lc->cmdsize<sizeof(*lc) || lc->cmdsize>(size_t)(end-p)) break;
            if(lc->cmd==LC_UUID && lc->cmdsize==sizeof(struct uuid_command) &&
               !memcmp(((const struct uuid_command *)p)->uuid,expected,16)) return (uintptr_t)h;
            p+=lc->cmdsize;
        }
    }
    return 0;
}
// Do not re-arm on a second rapid SpringBoard launch. No timer in steady state.
static BOOL permit(void) {
    int fd=open("/var/mobile/Library/Caches/CBG443.boot",O_RDWR|O_CREAT|O_NOFOLLOW|O_NONBLOCK,0600);
    if(fd<0) return NO;
    struct stat s; BOOL ok=NO;
    if(!fstat(fd,&s) && S_ISREG(s.st_mode) && s.st_nlink==1 && s.st_uid==geteuid()) {
        BOOL recent=s.st_size>0 && time(NULL)-s.st_mtime<120;
        ok=write(fd,"1",1)==1 && !recent;
    }
    close(fd);return ok;
}
static void install(unsigned attempt) {
    static const uint8_t sbID[]={0x91,0xd0,0x9b,0x29,0xa3,0x28,0x3a,0x4c,0xbe,0xe6,0xd1,0xeb,0x63,0x79,0x19,0x54};
    static const uint8_t cbID[]={0xee,0xca,0xa4,0x49,0x9f,0x54,0x36,0xd6,0xbe,0xa7,0xa7,0x63,0x3b,0x6f,0xff,0x8a};
    uintptr_t sb=image("/SpringBoard.framework/SpringBoard",sbID);
    uintptr_t cb=image("/CarBridge.dylib",cbID);
    if(!sb || !cb) {
        if(attempt>=4) {mark("SKIP_IMAGES");return;}
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{install(attempt+1);});
        return;
    }
    if(!permit()){mark("SKIP_BOOT_OR_IO");return;}
    if(!cbgWrap(objc_lookUpClass("SBAppViewController"),sb,cb)) mark("SKIP_ABI");
}
__attribute__((constructor)) static void start(void) {
#if defined(__arm64e__)
    if(strcmp(getprogname(),"SpringBoard")) return;
    char build[64]={0}; size_t n=sizeof build;
    if(sysctlbyname("kern.osversion",build,&n,NULL,0) || strcmp(build,"20G75")) return;
    dispatch_async(dispatch_get_main_queue(),^{mark("START");install(0);});
#endif
}
#endif
