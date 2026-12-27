/*
 * ps3ios_iso_ui -- the "game not found" screen: where to put the extracted
 * disc, and an ISO picker that unpacks a disc image into that place.
 *
 *   Choose ISO…    the Files picker (the image is read where it is, not copied
 *                  first; iCloud files are downloaded); an encrypted redump
 *                  image needs its disc key: a .dkey picked with it, one next
 *                  to it or in Documents/jojo, or typed in
 *   Check again    after copying the PS3_GAME folder in with the Files app
 *   Close
 *
 * The image's PS3_GAME goes to Documents/jojo/vfs/PS3_GAME (ps3ios_iso.c),
 * through a temporary folder so a stopped or failed unpack leaves nothing
 * half-made behind. The ISO itself is left alone.
 */
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <stdatomic.h>
#include "ps3ios_iso.h"

#define WANT_TITLE "BLJS10318"
static const uint64_t k_install_room = 3500ull << 20;   /* the game's own HDD install on first boot */

typedef void (^retry_block)(void);
static void show_missing(UIViewController* vc, NSString* docs, NSString* problem, retry_block retry);
static void pick_iso(UIViewController* vc, NSString* docs, NSString* problem, retry_block retry);

static NSString* gb(uint64_t b) { return [NSString stringWithFormat:@"%.1f GB", (double)b / 1e9]; }

static void alert(UIViewController* vc, NSString* title, NSString* msg, void (^ok)(void))
{
    UIAlertController* a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* x) { (void)x; if (ok) ok(); }]];
    [vc presentViewController:a animated:YES completion:nil];
}

/* dismiss whatever vc shows (if anything), then go on */
static void then(UIViewController* vc, void (^next)(void))
{
    if (vc.presentedViewController) [vc dismissViewControllerAnimated:YES completion:next];
    else next();
}

/* ---- the unpack itself ----------------------------------------------------------- */

typedef struct { _Atomic int stop; _Atomic int pct; void* label; } prog_ctx;

static int on_progress(void* c, uint64_t done, uint64_t total)
{
    prog_ctx* p = c;
    const int pct = total ? (int)(done * 100 / total) : 100;
    if (atomic_exchange(&p->pct, pct) != pct) {
        UIAlertController* a = (__bridge UIAlertController*)p->label;
        NSString* m = [NSString stringWithFormat:@"%d %%\n%@ of %@\n\nKeep the app open until it finishes.", pct, gb(done), gb(total)];
        dispatch_async(dispatch_get_main_queue(), ^{ a.message = m; });
    }
    return atomic_load(&p->stop);
}

static void unpack(UIViewController* vc, NSString* docs, ps3iso* iso, NSArray<NSURL*>* scoped,
                   NSString* problem, retry_block retry)
{
    NSString *vfs = [[docs stringByAppendingPathComponent:@"jojo"] stringByAppendingPathComponent:@"vfs"];
    NSString *tmp = [vfs stringByAppendingPathComponent:@".unpacking"];
    NSFileManager* fm = NSFileManager.defaultManager;
    void (^release_all)(void) = ^{ ps3iso_close(iso); for (NSURL* u in scoped) [u stopAccessingSecurityScopedResource]; };

    /* room: the files, plus the game's own install on first boot */
    const uint64_t need = ps3iso_game_bytes(iso);
    NSNumber* freeb = nil;
    [[NSURL fileURLWithPath:docs] getResourceValue:&freeb forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    if (freeb && freeb.unsignedLongLongValue < need + k_install_room) {
        release_all();
        alert(vc, @"Not enough storage",
              [NSString stringWithFormat:@"The game's files take %@, and the game installs about %@ more the first time it starts. "
               @"%@ is free.\n\nFree some space and choose the ISO again.", gb(need), gb(k_install_room), gb(freeb.unsignedLongLongValue)],
              ^{ show_missing(vc, docs, problem, retry); });
        return;
    }

    UIAlertController* pa = [UIAlertController alertControllerWithTitle:@"Unpacking the ISO"
                                                                message:@"0 %" preferredStyle:UIAlertControllerStyleAlert];
    prog_ctx* ctx = calloc(1, sizeof *ctx);
    atomic_store(&ctx->pct, -1);
    ctx->label = (__bridge void*)pa;
    [pa addAction:[UIAlertAction actionWithTitle:@"Stop" style:UIAlertActionStyleCancel
                                         handler:^(UIAlertAction* x) { (void)x; atomic_store(&ctx->stop, 1); }]];
    [vc presentViewController:pa animated:YES completion:nil];

    __block UIBackgroundTaskIdentifier bt = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"unpack ISO" expirationHandler:^{
        atomic_store(&ctx->stop, 1); }];
    fprintf(stderr, "[iso] unpacking %s v%s (%llu bytes) -> %s\n", ps3iso_title_id(iso), ps3iso_version(iso),
            (unsigned long long)need, vfs.UTF8String);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [fm removeItemAtPath:tmp error:nil];
        char err[512] = "";
        const int r = ps3iso_extract(iso, tmp.fileSystemRepresentation, on_progress, ctx, err, sizeof err);
        NSString* failure = nil;
        if (r == 0) {
            /* into place: vfs/PS3_GAME (an old link or a broken copy goes) and PS3_DISC.SFB */
            NSString* game = [vfs stringByAppendingPathComponent:@"PS3_GAME"];
            [fm removeItemAtPath:game error:nil];
            NSError* e = nil;
            if (![fm moveItemAtPath:[tmp stringByAppendingPathComponent:@"PS3_GAME"] toPath:game error:&e])
                failure = [NSString stringWithFormat:@"The unpacked files could not be moved into place: %@", e.localizedDescription];
            NSString* sfb = [vfs stringByAppendingPathComponent:@"PS3_DISC.SFB"];
            [fm removeItemAtPath:sfb error:nil];
            [fm moveItemAtPath:[tmp stringByAppendingPathComponent:@"PS3_DISC.SFB"] toPath:sfb error:nil];
        } else
            failure = r == 1 ? nil : [NSString stringWithUTF8String:err];
        [fm removeItemAtPath:tmp error:nil];
        fprintf(stderr, "[iso] unpack %s%s%s\n", r == 0 && !failure ? "done" : r == 1 ? "stopped" : "FAILED: ",
                failure ? failure.UTF8String : "", "");
        dispatch_async(dispatch_get_main_queue(), ^{
            release_all();
            free(ctx);
            if (bt != UIBackgroundTaskInvalid) { [UIApplication.sharedApplication endBackgroundTask:bt]; bt = UIBackgroundTaskInvalid; }
            then(vc, ^{
                if (r == 0 && !failure)
                    alert(vc, @"The game is ready",
                          @"The ISO is unpacked into jojo/vfs/PS3_GAME. You can delete the ISO now to get its space back.", retry);
                else if (r == 1)
                    show_missing(vc, docs, problem, retry);
                else
                    alert(vc, @"The ISO could not be unpacked", failure, ^{ show_missing(vc, docs, problem, retry); });
            });
        });
    });
}

/* ---- disc keys ---------------------------------------------------------------------- */

static BOOL try_key_file(ps3iso* iso, NSString* path)
{
    NSData* d = [NSData dataWithContentsOfFile:path];
    uint8_t key[16];
    if (!d || d.length > 4096 || ps3iso_parse_key(d.bytes, d.length, key)) return NO;
    const int ok = ps3iso_set_key(iso, key);
    fprintf(stderr, "[iso] key %s: %s\n", path.UTF8String, ok ? "decrypts the image" : "does not fit");
    return ok;
}

/* A .dkey that fits: picked with the ISO, next to it (same name), or in Documents/jojo or Documents. */
static BOOL find_key(ps3iso* iso, NSURL* isoURL, NSArray<NSURL*>* picked, NSString* docs)
{
    for (NSURL* u in picked) if ([u.pathExtension.lowercaseString isEqual:@"dkey"] && try_key_file(iso, u.path)) return YES;
    NSString* side = [isoURL.path.stringByDeletingPathExtension stringByAppendingPathExtension:@"dkey"];
    if (try_key_file(iso, side)) return YES;
    for (NSString* dir in @[ [docs stringByAppendingPathComponent:@"jojo"], docs ])
        for (NSString* n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil])
            if ([n.pathExtension.lowercaseString isEqual:@"dkey"] && try_key_file(iso, [dir stringByAppendingPathComponent:n])) return YES;
    return NO;
}

@interface PS3KeyPicker : NSObject <UIDocumentPickerDelegate>
@property (copy) void (^picked)(NSURL* url);
@end
@implementation PS3KeyPicker
- (void)documentPicker:(UIDocumentPickerViewController*)c didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls { (void)c; if (self.picked) self.picked(urls.firstObject); }
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)c { (void)c; if (self.picked) self.picked(nil); }
@end
static PS3KeyPicker* s_keypicker;

static void ask_key(UIViewController* vc, NSString* docs, ps3iso* iso, NSArray<NSURL*>* scoped, NSString* problem, retry_block retry, NSString* note)
{
    UIAlertController* a = [UIAlertController alertControllerWithTitle:@"This ISO is encrypted"
        message:[NSString stringWithFormat:@"%@It is a redump-style image: it needs its disc key, the 32 characters of its .dkey file. "
                 @"Type or paste the key, or choose the .dkey file.", note ?: @""]
        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField* f) {
        f.placeholder = @"Disc key (32 hex characters)";
        f.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
        f.autocorrectionType = UITextAutocorrectionTypeNo;
        f.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    }];
    void (^cancel)(void) = ^{ ps3iso_close(iso); for (NSURL* u in scoped) [u stopAccessingSecurityScopedResource]; show_missing(vc, docs, problem, retry); };
    [a addAction:[UIAlertAction actionWithTitle:@"Use this key" style:UIAlertActionStyleDefault handler:^(UIAlertAction* x) {
        (void)x;
        NSString* t = a.textFields.firstObject.text ?: @"";
        uint8_t key[16];
        if (ps3iso_parse_key(t.UTF8String, strlen(t.UTF8String), key))
            ask_key(vc, docs, iso, scoped, problem, retry, @"That is not a disc key (32 hex characters, 0-9 and A-F).\n\n");
        else if (!ps3iso_set_key(iso, key))
            ask_key(vc, docs, iso, scoped, problem, retry, @"That key does not decrypt this ISO. Check that it is the key of this exact disc.\n\n");
        else
            unpack(vc, docs, iso, scoped, problem, retry);
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Choose .dkey file…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* x) {
        (void)x;
        UIDocumentPickerViewController* p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeData, UTTypeText ] asCopy:YES];
        s_keypicker = [PS3KeyPicker new];
        s_keypicker.picked = ^(NSURL* u) {
            s_keypicker = nil;
            if (!u) { ask_key(vc, docs, iso, scoped, problem, retry, nil); return; }
            if (try_key_file(iso, u.path)) unpack(vc, docs, iso, scoped, problem, retry);
            else ask_key(vc, docs, iso, scoped, problem, retry, @"That file is not a key for this ISO.\n\n");
        };
        p.delegate = s_keypicker;
        [vc presentViewController:p animated:YES completion:nil];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction* x) { (void)x; cancel(); }]];
    [vc presentViewController:a animated:YES completion:nil];
}

/* ---- the ISO picker ------------------------------------------------------------------- */

@interface PS3IsoPicker : NSObject <UIDocumentPickerDelegate>
@property (weak) UIViewController* vc;
@property (copy) NSString* docs;
@property (copy) NSString* problem;
@property (copy) retry_block retry;
@end
static PS3IsoPicker* s_picker;

@implementation PS3IsoPicker
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)c
{
    (void)c;
    show_missing(self.vc, self.docs, self.problem, self.retry);
    s_picker = nil;
}
- (void)documentPicker:(UIDocumentPickerViewController*)c didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls
{
    (void)c;
    UIViewController* vc = self.vc;
    NSString *docs = self.docs, *problem = self.problem;
    retry_block retry = self.retry;
    s_picker = nil;
    NSMutableArray<NSURL*>* scoped = [NSMutableArray array];
    for (NSURL* u in urls) if ([u startAccessingSecurityScopedResource]) [scoped addObject:u];
    /* the image: an .iso, else the biggest file picked */
    NSURL* isoURL = nil;
    unsigned long long best = 0;
    for (NSURL* u in urls) {
        if ([u.pathExtension.lowercaseString isEqual:@"iso"]) { isoURL = u; break; }
        NSNumber* sz = nil;
        [u getResourceValue:&sz forKey:NSURLFileSizeKey error:nil];
        if (sz.unsignedLongLongValue > best && ![u.pathExtension.lowercaseString isEqual:@"dkey"]) { best = sz.unsignedLongLongValue; isoURL = u; }
    }
    void (^fail)(NSString*) = ^(NSString* why) {
        for (NSURL* u in scoped) [u stopAccessingSecurityScopedResource];
        alert(vc, @"This ISO cannot be used", why, ^{ show_missing(vc, docs, problem, retry); });
    };
    if (!isoURL) { fail(@"No disc image was picked. Choose the game's .iso file."); return; }

    UIAlertController* wait = [UIAlertController alertControllerWithTitle:@"Reading the ISO…" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [vc presentViewController:wait animated:YES completion:nil];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        /* a coordinated read: iCloud Drive files are downloaded before they are opened */
        __block ps3iso* iso = NULL;
        __block NSString* why = nil;
        NSError* ce = nil;
        [[NSFileCoordinator new] coordinateReadingItemAtURL:isoURL options:NSFileCoordinatorReadingWithoutChanges error:&ce byAccessor:^(NSURL* u) {
            char err[512] = "";
            iso = ps3iso_open(u.fileSystemRepresentation, err, sizeof err);
            if (!iso) why = [NSString stringWithUTF8String:err];
        }];
        if (!iso && !why) why = ce.localizedDescription ?: @"The file cannot be read.";
        if (iso && ps3iso_needs_key(iso)) find_key(iso, isoURL, urls, docs);
        dispatch_async(dispatch_get_main_queue(), ^{
            then(vc, ^{
                if (!iso) { fail(why); return; }
                fprintf(stderr, "[iso] %s: %s v%s, %s\n", isoURL.lastPathComponent.UTF8String, ps3iso_title_id(iso), ps3iso_version(iso),
                        ps3iso_is_encrypted(iso) ? (ps3iso_needs_key(iso) ? "encrypted, no key yet" : "encrypted, key found") : "decrypted");
                if (ps3iso_needs_key(iso)) { ask_key(vc, docs, iso, scoped, problem, retry, nil); return; }
                if (strcmp(ps3iso_title_id(iso), WANT_TITLE)) {
                    NSString* t = [NSString stringWithUTF8String:ps3iso_title_id(iso)];
                    ps3iso_close(iso);
                    fail([NSString stringWithFormat:@"This disc is %@. This app is made from the Japanese disc of Eyes of Heaven (%s).", t, WANT_TITLE]);
                    return;
                }
                unpack(vc, docs, iso, scoped, problem, retry);
            });
        });
    });
}
@end

static void pick_iso(UIViewController* vc, NSString* docs, NSString* problem, retry_block retry)
{
    NSMutableArray<UTType*>* types = [NSMutableArray array];
    UTType* iso = [UTType typeWithIdentifier:@"public.iso-image"];
    if (iso) [types addObject:iso];
    [types addObject:UTTypeData];   /* .iso files some providers do not tag, and .dkey files */
    UIDocumentPickerViewController* p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:NO];
    p.allowsMultipleSelection = YES;   /* the ISO and its .dkey together */
    s_picker = [PS3IsoPicker new];
    s_picker.vc = vc; s_picker.docs = docs; s_picker.problem = problem; s_picker.retry = retry;
    p.delegate = s_picker;
    [vc presentViewController:p animated:YES completion:nil];
}

static void show_missing(UIViewController* vc, NSString* docs, NSString* problem, retry_block retry)
{
    UIAlertController* a = [UIAlertController alertControllerWithTitle:@"JoJo Eyes of Heaven" message:problem
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Choose ISO…" style:UIAlertActionStyleDefault
                                        handler:^(UIAlertAction* x) { (void)x; pick_iso(vc, docs, problem, retry); }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Check again" style:UIAlertActionStyleDefault
                                        handler:^(UIAlertAction* x) { (void)x; retry(); }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel
                                        handler:^(UIAlertAction* x) { (void)x; exit(0); }]];
    [vc presentViewController:a animated:YES completion:nil];
}

/* The shell's entry: problem = what ps3_ios_game_prepare says is missing; retry
 * re-checks (and starts the game when it is all there). */
void ps3_ios_game_missing(UIViewController* vc, NSString* docs, NSString* problem, void (^retry)(void))
{
    show_missing(vc, docs, problem, retry);
}
