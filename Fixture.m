// Run as an isolated CLI only. No system classes or CarBridge are used.
#define CBG_FIXTURE 1
#import "CBGuard.m"
#import <assert.h>
#import <stdlib.h>
#import <stdio.h>
#import <dlfcn.h>

@interface TestFault : NSException
@property(nonatomic,copy) NSArray<NSNumber *> *trace;
@end
@implementation TestFault
- (NSArray<NSNumber *> *)callStackReturnAddresses { return self.trace; }
@end
static NSException *fault;
static int calls;
static id a,b,c;
@interface FixtureObserver : NSObject
- (void)sceneHandle:(id)handle didUpdateSettingsWithDiff:(id)diff previousSettings:(id)old;
@end
@implementation FixtureObserver
- (void)sceneHandle:(id)handle didUpdateSettingsWithDiff:(id)diff previousSettings:(id)old {
    assert(a==handle && b==diff && c==old); calls++; if (fault) @throw fault;
}
@end
static int cases;
static void check(FixtureObserver *observer, NSException *e, BOOL shouldThrow) {
    int before=calls; fault=e; BOOL thrown=NO;
    @try { [observer sceneHandle:a didUpdateSettingsWithDiff:b previousSettings:c]; }
    @catch (NSException *actual) { assert(e==actual); thrown=YES; }
    assert(calls==before+1 && thrown==shouldThrow); cases++;
}
int main(int argc,char **argv) { @autoreleasepool {
    #if defined(__arm64e__)
    puts("HOST=arm64e");
    #elif defined(__arm64__)
    puts("HOST=arm64");
    #endif
    fflush(stdout);
    if(argc==2){void *module=dlopen(argv[1],RTLD_NOW|RTLD_LOCAL);if(!module){fprintf(stderr,"%s\n",dlerror());return 2;}puts("DLOPEN_OK");}
    FixtureObserver *o=[FixtureObserver new]; a=[NSObject new];b=[NSObject new];c=[NSObject new];
    NSString *reason=@"Something changed the scene's (demo) foreground status out from underneath us (current mode: 2, diff: d, window: w).";
    // Validate the OS exception name, text formatting, and the availability of
    // addresses on a real Foundation assertion, independently of synthetic PCs.
    BOOL captured=NO;
    @try {
        [[NSAssertionHandler currentHandler] handleFailureInMethod:@selector(sceneHandle:didUpdateSettingsWithDiff:previousSettings:) object:o file:@"FixtureObserver.m" lineNumber:443 description:@"%@",reason];
    } @catch(NSException *caught) {
        assert([caught.name isEqualToString:NSInternalInconsistencyException]);
        assert([caught.reason containsString:reason]);
        assert(caught.callStackReturnAddresses.count>2);
        assert(!matches(caught));
        captured=YES; puts("REAL_ASSERTION_NEGATIVE_OK");
    }
    assert(captured);
    TestFault *e=[[TestFault alloc] initWithName:NSInternalInconsistencyException reason:reason userInfo:nil];
    NSArray *good=@[@1,@2,@3,@0x100a1c38,@0x2002b17c,@6,@0x2002ab48]; e.trace=good;
    check(o,e,YES); // unprotected reproduction
    assert(cbgWrap([FixtureObserver class],0x10000000,0x20000000));
    assert(!cbgWrap([FixtureObserver class],0x10000000,0x20000000));
    check(o,nil,NO);check(o,e,NO);
    e.trace=@[@0x100a1c34,@0x2002b178,@0x2002ab44];check(o,e,NO);
    for(NSNumber *pc in @[good[3],good[4],good[6]]){
        NSMutableArray *bad=[good mutableCopy];[bad removeObject:pc];e.trace=bad;check(o,e,YES);
    }
    e.trace=@[@0x2002ab48,@0x100a1c38,@0x2002b17c];check(o,e,YES);
    e.trace=@[];check(o,e,YES);
    for(NSString *name in @[NSInvalidArgumentException,NSInternalInconsistencyException]){
        TestFault *bad=[[TestFault alloc] initWithName:name reason:[name isEqualToString:NSInvalidArgumentException]?reason:@"different assertion" userInfo:nil];bad.trace=good;check(o,bad,YES);
    }
    check(o,[NSException exceptionWithName:NSInternalInconsistencyException reason:reason userInfo:nil],YES);
    check(o,nil,NO);assert(cases==13);printf("GUARD_PASS cases=%d calls=%d\n",cases,calls);return 0;
} }
