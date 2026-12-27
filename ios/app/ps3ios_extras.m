/*
 * ps3ios_extras -- the "Cheats & settings" screen: the title's cheats (ps3_cheats.h,
 * cheats/cheats.cpp) and the engine's settings. A setting is an environment variable: kept in
 * the app's preferences, set before the program starts (a line of env.txt wins), and applied
 * at once when the engine can (ps3_settings.h).
 */
#import <UIKit/UIKit.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "ps3emu/ps3_settings.h"
#include "ps3emu/ps3_cheats.h"

typedef struct { const char *section, *title, *key, *labels, *values, *dflt; } Setting;
static const Setting kSettings[] = {
    /* JoJo: only the engine switches. The rest of inFAMOUS 2's table (FOV, crowd, detail distance,
     * map speed, picture hooks) drives IF2-only code; defaults = the configuration tested on the Mac. */
    { "Performance", "Job scheduler", "PS3_NATIVE_JOBS", "Native (fast)|Original", "1|0", "0" },
    { "Performance", "Native SPU code", "PS3_SPU_NATIVE", "On (fast)|Off", "1|0", "0" },
    /* Flicker A/B (build 4): half-drawn frames reached the screen with the encoder thread on. */
    { "Display", "Present on a thread", "PS3RECOMP_METAL_ENCODE_THREAD", "Off|On", "0|1", "0" },
    { "Display", "Upscaler", "PS3_UPSCALE", "MetalFX|Off", "metalfx|off", "metalfx" },
    { "Display", "Render scale", "PS3_RES_SCALE", "75%|100%", "0.75|1.0", "0.75" },
    { "Display", "FPS counter", "PS3_IOS_FPS", "On|Off", "1|0", "1" },
    /* Heat (build 11): the game's SPURS asks for 6 SPUs; each idle one wakes on every write its
     * peers make to the SPURS control line. 3 runs the same jobs on fewer host threads. */
    { "Performance", "SPU workers", "PS3_SPURS_SPUS", "3 (cooler)|4|6 (as on PS3)", "3|4|6", "3" },
    /* Flicker A/B (build 5): build 4 (encoder thread off, native jobs/SPU off) still drops Jotaro's
     * body every other frame. The draw engine's cross-frame shortcuts, inFAMOUS 2 defaults. */
    { "Renderer shortcuts", "Index prep-ahead", "PS3_PC_PREP_AHEAD", "On|Off", "1|0", "1" },
    { "Renderer shortcuts", "Vertex cache", "PS3RECOMP_ENG_VCACHE", "On|Off", "1|0", "1" },
    { "Renderer shortcuts", "Repeated-draw fast path", "PS3RECOMP_ENG_FASTDRAW", "On|Off", "1|0", "1" },
    { "Renderer shortcuts", "Delta draw engine", "PS3RECOMP_ENG_DELTA", "On|Off", "1|0", "1" },
};
enum { N_SETTINGS = sizeof kSettings / sizeof kSettings[0] };

static NSString* pref_key(const char* k) { return [@"PS3Set_" stringByAppendingString:@(k)]; }
static NSArray<NSString*>* split(const char* s) { return [@(s) componentsSeparatedByString:@"|"]; }
static NSString* current(const Setting* s)
{
    return [NSUserDefaults.standardUserDefaults stringForKey:pref_key(s->key)] ?: @(s->dflt);
}

/* Before the program starts; `fixed`: the names env.txt set, which win. */
void ps3_ios_extras_env(NSSet<NSString*>* fixed)
{
    for (int i = 0; i < N_SETTINGS; i++) {
        if ([fixed containsObject:@(kSettings[i].key)]) continue;
        setenv(kSettings[i].key, current(&kSettings[i]).UTF8String, 1);
        fprintf(stderr, "[ios] setting %s=%s\n", kSettings[i].key, getenv(kSettings[i].key));
    }
}

@interface PS3Extras : UITableViewController
@end
@implementation PS3Extras {
    NSMutableArray<NSString*>* _names;
    NSMutableArray<NSMutableArray<NSNumber*>*>* _rows;   /* >= 0 a setting, < 0 a cheat (-1 - index) */
}
- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)add:(NSString*)sec row:(int)r
{
    NSUInteger i = [_names indexOfObject:sec];
    if (i == NSNotFound) { i = _names.count; [_names addObject:sec]; [_rows addObject:[NSMutableArray array]]; }
    [_rows[i] addObject:@(r)];
}
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = @"Cheats & settings";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                          target:self action:@selector(done)];
    _names = [NSMutableArray array]; _rows = [NSMutableArray array];
    if (g_ps3_cheats.refresh) g_ps3_cheats.refresh();
    for (int i = 0; i < N_SETTINGS; i++) [self add:@(kSettings[i].section) row:i];
    for (int i = 0; i < ps3_cheats_count(); i++)
        [self add:[@"Cheats: " stringByAppendingString:@(g_ps3_cheats.e[i]->group ?: "Other")] row:-1 - i];
}
- (void)done { [self dismissViewControllerAnimated:YES completion:nil]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView*)t { (void)t; return (NSInteger)_names.count; }
- (NSInteger)tableView:(UITableView*)t numberOfRowsInSection:(NSInteger)s { (void)t; return (NSInteger)_rows[(NSUInteger)s].count; }
- (NSString*)tableView:(UITableView*)t titleForHeaderInSection:(NSInteger)s { (void)t; return _names[(NSUInteger)s]; }

static NSString* cheat_value(const ps3_cheat* c)
{
    if (c->kind == PS3_CHEAT_TOGGLE) return c->value != 0.0 ? @"On" : @"Off";
    if (c->kind == PS3_CHEAT_CHOICE) return c->choices && (int)c->value >= 0 && (int)c->value < c->n_choices ? @(c->choices[(int)c->value]) : @"";
    if (c->kind == PS3_CHEAT_ACTION && !(c->max > c->min)) return @"";
    return [NSString stringWithFormat:c->kind == PS3_CHEAT_FLOAT ? @"%.2f" : @"%.0f", c->value];
}
- (UITableViewCell*)tableView:(UITableView*)t cellForRowAtIndexPath:(NSIndexPath*)p
{
    UITableViewCell* cell = [t dequeueReusableCellWithIdentifier:@"c"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"c"];
    const int r = _rows[(NSUInteger)p.section][(NSUInteger)p.row].intValue;
    BOOL on = YES;
    if (r >= 0) {
        const NSUInteger k = [split(kSettings[r].values) indexOfObject:current(&kSettings[r])];
        cell.textLabel.text = @(kSettings[r].title);
        cell.detailTextLabel.text = k == NSNotFound ? current(&kSettings[r]) : split(kSettings[r].labels)[k];
    } else {
        const ps3_cheat* c = g_ps3_cheats.e[-1 - r];
        on = c->unavailable == NULL;
        cell.textLabel.text = @(c->kind == PS3_CHEAT_ACTION && c->button ? c->button : c->name);
        cell.detailTextLabel.text = on ? cheat_value(c) : @(c->unavailable);
    }
    cell.textLabel.enabled = on;
    cell.selectionStyle = on ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    return cell;
}
- (void)say:(NSString*)title text:(NSString*)text
{
    UIAlertController* a = [UIAlertController alertControllerWithTitle:title message:text preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
/* A list to pick from, as an alert (it works the same on iPhone and iPad). */
- (void)pick:(NSString*)title help:(NSString*)help from:(NSArray<NSString*>*)labels then:(void (^)(NSUInteger))then
{
    UIAlertController* a = [UIAlertController alertControllerWithTitle:title message:help preferredStyle:UIAlertControllerStyleAlert];
    [labels enumerateObjectsUsingBlock:^(NSString* l, NSUInteger i, BOOL* stop) {
        (void)stop;
        [a addAction:[UIAlertAction actionWithTitle:l style:UIAlertActionStyleDefault handler:^(UIAlertAction* x) { (void)x; then(i); }]];
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)cheat:(ps3_cheat*)c set:(double)v
{
    const int ok = ps3_cheat_set(c, v);
    [self.tableView reloadData];
    if (!ok) [self say:@(c->name) text:@"It could not be applied now. Try again while you are playing."];
}
- (void)tableView:(UITableView*)t didSelectRowAtIndexPath:(NSIndexPath*)p
{
    [t deselectRowAtIndexPath:p animated:YES];
    const int r = _rows[(NSUInteger)p.section][(NSUInteger)p.row].intValue;
    if (r >= 0) {
        const Setting* s = &kSettings[r];
        [self pick:@(s->title) help:nil from:split(s->labels) then:^(NSUInteger i) {
            NSString* v = split(s->values)[i];
            [NSUserDefaults.standardUserDefaults setObject:v forKey:pref_key(s->key)];
            /* The fps counter reads its variable every second (ps3ios_shell.m). */
            const int ui = !strcmp(s->key, "PS3_IOS_FPS");
            if (ui) setenv(s->key, v.UTF8String, 1);
            const int live = ui || ps3_setting_apply(s->key, v.UTF8String);
            fprintf(stderr, "[ios] setting %s=%s (%s)\n", s->key, v.UTF8String, live ? "now" : "next start");
            [self.tableView reloadData];
            if (!live) [self say:@(s->title) text:@"This changes the next time you start the game."];
        }];
        return;
    }
    ps3_cheat* c = g_ps3_cheats.e[-1 - r];
    NSString* help = c->help ? @(c->help) : nil;
    if (c->unavailable) return;
    if (c->kind == PS3_CHEAT_TOGGLE) { [self cheat:c set:c->value == 0.0]; return; }
    if (c->kind == PS3_CHEAT_CHOICE) {
        NSMutableArray* l = [NSMutableArray array];
        for (int i = 0; i < c->n_choices; i++) [l addObject:@(c->choices[i])];
        [self pick:@(c->name) help:help from:l then:^(NSUInteger i) { [self cheat:c set:(double)i]; }];
        return;
    }
    if (!(c->max > c->min)) {
        [self pick:@(c->name) help:help from:@[ @"Do it" ] then:^(NSUInteger i) { (void)i; [self cheat:c set:c->value]; }];
        return;
    }
    UIAlertController* a = [UIAlertController alertControllerWithTitle:@(c->name)
        message:[NSString stringWithFormat:@"%@\n%g to %g", help ?: @"", c->min, c->max] preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField* f) {
        f.keyboardType = UIKeyboardTypeDecimalPad; f.text = [NSString stringWithFormat:@"%g", c->value]; }];
    __weak UIAlertController* wa = a;
    [a addAction:[UIAlertAction actionWithTitle:@"Apply" style:UIAlertActionStyleDefault handler:^(UIAlertAction* x) {
        (void)x;
        NSString* tx = [wa.textFields.firstObject.text stringByReplacingOccurrencesOfString:@"," withString:@"."];
        [self cheat:c set:tx.doubleValue]; }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
@end

void ps3_ios_extras_show(UIViewController* from)
{
    UINavigationController* n = [[UINavigationController alloc] initWithRootViewController:[PS3Extras new]];
    n.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    n.modalPresentationStyle = UIModalPresentationFormSheet;
    [from presentViewController:n animated:YES completion:nil];
}
