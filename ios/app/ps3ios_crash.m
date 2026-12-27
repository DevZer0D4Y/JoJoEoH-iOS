/*
 * ps3ios_crash -- say in the run log why the app died. Builds 10-12 ended their logs mid-frame with
 * nothing: a fault outside the guest-pointer checks goes to the default action without a word.
 *
 *  - Signals: installed before the runtime's own handlers, which chain to these when they do not take
 *    the fault. One block in the log: signal, address, registers, a frame-pointer backtrace with image
 *    offsets (atos -l), then the default action, so iOS still writes its .ips.
 *  - exit(): a clean exit is logged as one.
 *  - MetricKit: iOS hands the last run's crash (watchdog and other kills included) to the next launch;
 *    it goes to Documents/logs/crash-<time>.json and a line in the log.
 */
#import <Foundation/Foundation.h>
#import <MetricKit/MetricKit.h>
#include <dlfcn.h>
#include <errno.h>
#include <mach-o/dyld.h>
#include <mach/mach.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/ucontext.h>
#include <unistd.h>

static uintptr_t s_base;                 /* the main image's load address */
static volatile sig_atomic_t s_dying;

static void w(const char* s) { (void)!write(STDERR_FILENO, s, strlen(s)); }
static void whex(uint64_t v)
{
    char b[19] = "0x"; int n = 2, sh = 60;
    while (sh > 0 && !((v >> sh) & 15)) sh -= 4;
    for (; sh >= 0; sh -= 4) b[n++] = "0123456789abcdef"[(v >> sh) & 15];
    b[n] = 0; w(b);
}
static void wdec(long v)
{
    char b[24]; int n = 23; b[n] = 0; const int neg = v < 0; unsigned long u = neg ? -(unsigned long)v : (unsigned long)v;
    do b[--n] = (char)('0' + u % 10); while (u /= 10);
    if (neg) b[--n] = '-';
    w(b + n);
}
static void waddr(uint64_t a)            /* an address, as an offset into the app when it is one */
{
    Dl_info d;
    a &= 0x0000007FFFFFFFFFull;          /* pointer authentication bits */
    whex(a);
    if (dladdr((void*)(uintptr_t)a, &d) && d.dli_fbase) {
        const char* f = d.dli_fname ? strrchr(d.dli_fname, '/') : NULL;
        w(" "); w(f ? f + 1 : "?"); w("+"); whex(a - (uint64_t)(uintptr_t)d.dli_fbase);
        if (d.dli_sname) { w(" "); w(d.dli_sname); }
    }
    w("\n");
}
static int rd(uint64_t a, void* out, size_t n)   /* a read that cannot fault */
{
    vm_size_t got = 0;
    return vm_read_overwrite(mach_task_self(), (vm_address_t)a, n, (vm_address_t)out, &got) == KERN_SUCCESS && got == n;
}
static void on_signal(int sig, siginfo_t* si, void* uctx)
{
    if (!s_dying) {
        s_dying = 1;
        char name[64] = "";
        pthread_getname_np(pthread_self(), name, sizeof name);
        w("\n[crash] signal "); wdec(sig);
        w(sig == SIGSEGV ? " SIGSEGV" : sig == SIGBUS ? " SIGBUS" : sig == SIGABRT ? " SIGABRT" : sig == SIGILL ? " SIGILL" :
          sig == SIGTRAP ? " SIGTRAP" : sig == SIGFPE ? " SIGFPE" : sig == SIGSYS ? " SIGSYS" : "");
        w(" code "); wdec(si ? si->si_code : 0); w(" address "); whex(si ? (uint64_t)(uintptr_t)si->si_addr : 0);
        w(" thread \""); w(name); w("\"\n[crash] app loaded at "); whex(s_base); w("\n");
#if defined(__aarch64__)
        const ucontext_t* uc = (const ucontext_t*)uctx;
        if (uc && uc->uc_mcontext) {
            const uint64_t* x = uc->uc_mcontext->__ss.__x;
            uint64_t fp = (uint64_t)__darwin_arm_thread_state64_get_fp(uc->uc_mcontext->__ss);
            w("[crash] pc "); waddr((uint64_t)__darwin_arm_thread_state64_get_pc(uc->uc_mcontext->__ss));
            w("[crash] lr "); waddr((uint64_t)__darwin_arm_thread_state64_get_lr(uc->uc_mcontext->__ss));
            for (int i = 0; i < 29; i++) { if (i % 6 == 0) w(i ? "\n[crash] x" : "[crash] x"); else w(" x"); wdec(i); w("="); whex(x[i]); }
            w("\n");
            for (int i = 0; i < 40 && fp && !(fp & 7); i++) {
                uint64_t f[2];
                if (!rd(fp, f, sizeof f) || !f[1]) break;
                w("[crash] #"); wdec(i); w(" "); waddr(f[1]);
                if (f[0] <= fp) break;
                fp = f[0];
            }
        }
#endif
        w("[crash] end\n");
        fsync(STDERR_FILENO);
    }
    struct sigaction dfl;
    memset(&dfl, 0, sizeof dfl);
    dfl.sa_handler = SIG_DFL;
    sigaction(sig, &dfl, NULL);          /* the instruction runs again and iOS writes its report */
    if (sig == SIGABRT || sig == SIGSYS) raise(sig);
}
static void on_exit_(void) { w("[ios] exit(): the program ended by itself\n"); }

@interface PS3CrashReports : NSObject <MXMetricManagerSubscriber>
@end
@implementation PS3CrashReports { NSString* _dir; }
- (instancetype)initWithDir:(NSString*)d { if ((self = [super init])) _dir = d; return self; }
- (void)didReceiveDiagnosticPayloads:(NSArray<MXDiagnosticPayload*>*)ps
{
    for (MXDiagnosticPayload* p in ps) {
        if (!p.crashDiagnostics.count && !p.hangDiagnostics.count) continue;
        NSString* f = [NSString stringWithFormat:@"crash-%.0f.json", p.timeStampEnd.timeIntervalSince1970];
        [p.JSONRepresentation writeToFile:[_dir stringByAppendingPathComponent:f] atomically:YES];
        for (MXCrashDiagnostic* c in p.crashDiagnostics)
            fprintf(stderr, "[ios] an earlier run (build %s) crashed: exception %d code %lld signal %d, %s -> logs/%s\n",
                    c.metaData.applicationBuildVersion.UTF8String ?: "?", c.exceptionType.intValue, c.exceptionCode.longLongValue,
                    c.signal.intValue, c.terminationReason.UTF8String ?: "no termination reason", f.UTF8String);
        if (p.hangDiagnostics.count) fprintf(stderr, "[ios] an earlier run hung (%lu report(s)) -> logs/%s\n", (unsigned long)p.hangDiagnostics.count, f.UTF8String);
    }
}
@end

/* First thing after the log is open, before the runtime installs its own handlers. */
void ps3_ios_crash_install(NSString* docs)
{
    s_base = (uintptr_t)_dyld_get_image_header(0);
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = on_signal;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&sa.sa_mask);
    static const int k[] = { SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGTRAP, SIGFPE, SIGSYS };
    for (size_t i = 0; i < sizeof k / sizeof *k; i++) sigaction(k[i], &sa, NULL);
    atexit(on_exit_);
    static PS3CrashReports* sub;
    sub = [[PS3CrashReports alloc] initWithDir:[docs stringByAppendingPathComponent:@"logs"]];
    [MXMetricManager.sharedManager addSubscriber:sub];
    fprintf(stderr, "[ios] crash recorder on (app loaded at 0x%llx)\n", (unsigned long long)s_base);
}
