// Virtual gamepad (Nintendo button positions), physical controllers and keyboards (GameController), handed to the host through dm_input_set and dm_pad_set_player (hle_hid.c, bit layout in dm_input.h).
//   Two layouts, three in handheld mode, picked in the in-game menu (GameMenu.swift); the choice is kept in NSUserDefaults (each game is its own app, so per game); the first launch uses the game profile's pad_layout (DM_GAME_PAD_LAYOUT).
//   The menu button starts at the top centre and can be dragged within the safe area (saved per game; dropping near top centre snaps back to default). DM_MENU_BUTTON selects its idle behaviour (startup-only):
//     dim (default) dims to 25% after three idle seconds and brightens when touched; fade hides to 0% after three idle seconds until any touch reveals it (without opening the menu); off hides it completely.
//   Tap (touch): no control but the menu button, every other touch goes to the game's local touch viewport; offered only while the game is in handheld mode, the only one in which it reads the touch screen (Balatro, played by touch).
//   2D (simple): top corners ZL above L (one column), ZR above R likewise, teardrops with the tip toward the screen corner; − and + side by side at the top centre; the left stick in the bottom-left corner (fixed ring, tilt measured from the ring centre, small dead zone);
//     the A (right) B (bottom) X (top) Y (left) diamond in the bottom-right corner, sliding a finger between keys switches keys. Each bottom corner holds a single control, so it sits close in (reaching halfway into the side safe-area inset).
//   3D (full, Pro Controller style): everything in 2D (left stick and diamond keep their place and size), plus a D-pad (inward of and below the left stick, 8-way), a right stick that is not drawn
//     (a touch landing in the right third of the screen on no control holds it: centred where it lands, the centre dragged along once the finger passes the stick radius) and L3 / R3 (small round keys in the top row, inward of ZL / ZR).
//     Breath of the Wild crouches with L3 and uses the scope with R3; 3D World and Breath of the Wild turn the camera with the right stick.
//   Touch-down ownership: the menu button where it is nearer than a locked key (a view of its own, DmMenuButton), locked keys next (shoulders, − / +, L3 / R3), then whichever of the diamond, the D-pad and the left stick has the smallest distance / grab radius (the left stick's grab circle borders the D-pad),
//     then in 3D the right stick for a touch in the right third.
//   Everything hugs the edges and corners to leave the picture room; controls sit over the picture, one CAShapeLayer each: a press only swaps the fill, a stick only moves its knob, nothing redraws the whole screen.
//   Touches no control takes (in 3D, those outside the right third) go to the game's touch screen when DmLayout assigns a local game viewport (pushGame; Super Mario Galaxy's pointer in handheld mode).
//   The virtual gamepad (all but the menu button) hides while a physical controller or keyboard is connected and comes back when neither remains; unclaimed touches go to the game only when a local game viewport exists. Physical controllers keep every button (D-pad and right stick included) and map by position: bottom = B, right = A, left = Y, top = X (same positions as on a Switch controller); a Nintendo pad maps by its labels (pad_apple.h).
//   Physical keyboards (GCKeyboard) use the Mac key map (front_mac.m): WASD left stick, arrow keys D-pad (with Shift held: right stick), J=A K=B U=X I=Y, F/G stick presses, Q/E/Z/C = L/R/ZL/ZR, Return=+ Tab=−, [ / ] = SL/SR on a single Joy-Con, Space=shake.
//   Each physical controller is a player of its own (local co-op), as on the Mac: the first one connected is player 1, together with the touch gamepad and physical keyboard, the next player 2, and so on up to 8; see "Physical controllers" below.
//   Shaking the phone shakes the controller (DM_BTN_SHAKE: its six-axis sensor, hle_hid.c), whichever controls are in use; see "Shaking the phone" below.
// PS3 port (JoJo's Bizarre Adventure: Eyes of Heaven): DmGamepad.m from DevZer0D4Y/JoJoASBR-iOS, its touch gamepad half (layouts, skin, editor, menu
// button, touch ownership, physical keyboard). Physical controllers stay with SDL / cellPad (the overlay only hides while one is connected); the phone's shake
// and gyro are left out (no PS3 game here reads them). Buttons reach the game through ps3_vpad_set as a DualShock, by position: A (right) = circle,
// B (bottom) = cross, X (top) = triangle, Y (left) = square, L / R = L1 / R1, ZL / ZR = L2 / R2, + = START, - = SELECT, L3 / R3 the stick presses.
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <CoreText/CoreText.h>
#include <pthread.h>
#include <stdatomic.h>
#include "ps3_dmpad_shim.h"
#include "stick_deadzone.h"
#import "DmLayout.h"

enum { B_A = 0, B_B, B_X, B_Y, B_LS, B_RS, B_L, B_R, B_ZL, B_ZR, B_PLUS, B_MINUS, B_LEFT, B_UP, B_RIGHT, B_DOWN, B_N };
enum { C_NONE = 0, C_STICK, C_DPAD, C_FACE, C_BTN, C_GAME };   // which control a touch holds; C_GAME: none, the touch goes to the game's touch screen (finger slot << 8)

static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
static uint64_t g_touch_btn, g_shake_btn, g_kbd_btn;
static int g_kbd_w, g_kbd_a, g_kbd_s, g_kbd_d;
static int g_kbd_rl, g_kbd_ru, g_kbd_rr, g_kbd_rd;   // arrow keys pressed with Shift held: right stick (released as right stick regardless of Shift state)
static int32_t g_touch_lx, g_touch_ly, g_touch_rx, g_touch_ry;
static int32_t axis_pick(int32_t a, int32_t b) { return abs(b) > abs(a) ? b : a; }
static void publish(void) {   // touch gamepad, physical keyboard and shake; the host ORs them with player 1's controller and takes whichever stick is deflected more (hle_hid.c)
    pthread_mutex_lock(&g_mu);
    int32_t klx = (g_kbd_d - g_kbd_a) * DM_STICK_MAX, kly = (g_kbd_w - g_kbd_s) * DM_STICK_MAX;
    int32_t krx = (g_kbd_rr - g_kbd_rl) * DM_STICK_MAX, kry = (g_kbd_ru - g_kbd_rd) * DM_STICK_MAX;
    dm_input_set(g_touch_btn | g_shake_btn | g_kbd_btn,
                 axis_pick(g_touch_lx, klx), axis_pick(g_touch_ly, kly),
                 axis_pick(g_touch_rx, krx), axis_pick(g_touch_ry, kry));
    pthread_mutex_unlock(&g_mu);
}

// ---- Physical keyboard (GCKeyboard, Mac key map from front_mac.m) ----
static uint64_t kbd_button(GCKeyCode code) {
    if (code == GCKeyCodeKeyJ) return DM_BTN_A;
    if (code == GCKeyCodeKeyK) return DM_BTN_B;
    if (code == GCKeyCodeKeyU) return DM_BTN_X;
    if (code == GCKeyCodeKeyI) return DM_BTN_Y;
    if (code == GCKeyCodeKeyF) return DM_BTN_LS;
    if (code == GCKeyCodeKeyG) return DM_BTN_RS;
    if (code == GCKeyCodeKeyQ) return DM_BTN_L;
    if (code == GCKeyCodeKeyE) return DM_BTN_R;
    if (code == GCKeyCodeKeyZ) return DM_BTN_ZL;
    if (code == GCKeyCodeKeyC) return DM_BTN_ZR;
    if (code == GCKeyCodeReturnOrEnter) return DM_BTN_PLUS;
    if (code == GCKeyCodeTab) return DM_BTN_MINUS;
    if (code == GCKeyCodeLeftArrow) return DM_BTN_LEFT;
    if (code == GCKeyCodeUpArrow) return DM_BTN_UP;
    if (code == GCKeyCodeRightArrow) return DM_BTN_RIGHT;
    if (code == GCKeyCodeDownArrow) return DM_BTN_DOWN;
    if (code == GCKeyCodeOpenBracket) return DM_BTN_RSL;
    if (code == GCKeyCodeCloseBracket) return DM_BTN_RSR;
    if (code == GCKeyCodeSpacebar) return DM_BTN_SHAKE;
    return 0;
}
static int *kbd_rstick_axis(GCKeyCode code) {
    if (code == GCKeyCodeLeftArrow) return &g_kbd_rl;
    if (code == GCKeyCodeUpArrow) return &g_kbd_ru;
    if (code == GCKeyCodeRightArrow) return &g_kbd_rr;
    if (code == GCKeyCodeDownArrow) return &g_kbd_rd;
    return NULL;
}
static void kbd_key(GCKeyCode code, BOOL pressed, BOOL shift) {
    int down = pressed ? 1 : 0;
    uint64_t button = kbd_button(code);
    int *rs = kbd_rstick_axis(code);
    pthread_mutex_lock(&g_mu);
    if (code == GCKeyCodeKeyW) g_kbd_w = down;
    else if (code == GCKeyCodeKeyA) g_kbd_a = down;
    else if (code == GCKeyCodeKeyS) g_kbd_s = down;
    else if (code == GCKeyCodeKeyD) g_kbd_d = down;
    else if (rs) {
        // Shift + arrow drives the right stick; releasing an arrow clears both right stick and D-pad so modifier transitions never leave either stuck.
        if (down && shift) { *rs = 1; g_kbd_btn &= ~button; }
        else if (down) { *rs = 0; g_kbd_btn |= button; }
        else { *rs = 0; g_kbd_btn &= ~button; }
    } else if (button) {
        g_kbd_btn = down ? (g_kbd_btn | button) : (g_kbd_btn & ~button);
    } else {
        pthread_mutex_unlock(&g_mu);
        return;
    }
    pthread_mutex_unlock(&g_mu);
    publish();
}
static BOOL kbd_clear_locked(void) {
    BOOL had = g_kbd_btn || g_kbd_w || g_kbd_a || g_kbd_s || g_kbd_d || g_kbd_rl || g_kbd_ru || g_kbd_rr || g_kbd_rd;
    g_kbd_btn = 0;
    g_kbd_w = g_kbd_a = g_kbd_s = g_kbd_d = 0;
    g_kbd_rl = g_kbd_ru = g_kbd_rr = g_kbd_rd = 0;
    return had;
}
static void kbd_reset(void) {
    pthread_mutex_lock(&g_mu);
    BOOL had = kbd_clear_locked();
    pthread_mutex_unlock(&g_mu);
    if (had) publish();
}

// (the phone's shake and gyro: not used by the PS3 port)
static void motion_start(void) {}
static _Atomic int g_iface_orient = 3;      // UIInterfaceOrientation (the gyro mapping used it; kept for layoutSubviews)
static void phone_motion_start(UIView *body) { (void)body; }

// ---- Layout constants (in u; x measured from the outer edge, the right half mirrors) ----
static const CGFloat
    K_ZL_X = 44, K_ZL_Y = 40, K_ZL_R = 26,          // ZL / ZR: centre from the outer edge and the top, radius
    K_L_X = 44, K_L_Y = 108, K_L_R = 24,            // L / R: same column as ZL / ZR
    K_DROP_TIP = 1.45,                              // teardrop tip distance from the centre (times the radius)
    K_CORNER_IN = 0.5,                              // how far the bottom-corner controls reach into the side safe-area inset (in landscape there is only the rounded screen corner there; the Dynamic Island is mid-edge)
    K_FACE_X = 81, K_PAD_Y = 82,                    // diamond centre from the outer edge; diamond and stick centre from the bottom (B's lower edge about 5 above it)
    K_FACE_GAP = 50, K_FACE_R = 27,                 // diamond: key distance from the centre, key radius
    K_PILL_DX = 52, K_PILL_Y = 22, K_PILL_W = 50, K_PILL_H = 28,   // − / +: centre from the screen's midline (the middle goes to the layout button) and from the top, size
    K_MENU_R = 15,                                  // menu button: top centre, level with − / +; it takes a touch within 1.6 times this (at least 22 points, half of a 44-point target)
    K_STICK_X = 81, K_STICK_R = 77, K_KNOB_R = 30,  // left stick: mirrors the diamond, the ring as large as the whole diamond (key distance + key radius), the knob a little larger than a diamond key
    K_STICK_GRAB = 1.4,                             // how near the ring centre a touch-down grabs a stick (times the ring radius)
    K_FULL = 0.8,                                   // full tilt at this fraction of the ring radius (the knob still travels to the ring edge)
    K_DEAD = 0.1,                                   // stick dead zone (times the ring radius)
    // controls only the 3D layout has
    K_LOW_X = 231, K_LOW_Y = 64,                    // D-pad centre from the outer edge and the bottom (inward of and below the left stick, as on a Pro Controller)
    K_DPAD_R = 48, K_ARM_W = 17, K_ARM_IN = 11,     // D-pad: arm outer edge from the centre, half-width, tip from the centre
    K_DPAD_GRAB = 1.3,                              // D-pad grab radius (times the outer edge)
    K_RSTICK_R = 60,                                // right stick (not drawn): radius around its centre, the touch-down point
    K_RSWIPE = 1.0 / 3,                             // right stick area: this fraction of the screen width from the right edge (not in u)
    K_CLICK_X = 102, K_CLICK_R = 17;                // L3 / R3: centre from the outer edge (level with ZL / ZR), radius
static const NSTimeInterval K_MENU_SHOWN = 3;       // seconds at full opacity before dimming / auto-hiding
static const CGFloat K_MENU_IDLE_ALPHA = 0.25;      // idle opacity in Dimmed mode
typedef NS_ENUM(NSInteger, DmMenuMode) { DmMenuModeDim = 0, DmMenuModeFade = 1, DmMenuModeOff = 2 };
static const int k_btns[] = {B_ZL, B_L, B_ZR, B_R, B_MINUS, B_PLUS, B_LS, B_RS};   // keys locked at touch-down (L3 / R3 only in the 3D layout)
static NSString *const k_layout_key = @"DmPadLayout";   // NSUserDefaults: 0 = 2D, 1 = 3D, 2 = Tap (DM_GAME_PAD_LAYOUT's numbers)
static NSString *const k_menu_position_key = @"DmMenuPosition";
static NSString *const k_offsets_key = @"DmPadOffsets";   // NSUserDefaults: the controls the player moved, {"<slot>": {"<control>": "{dx, dy}"}}, each from its default place in u
static NSString *const k_sizes_key = @"DmPadSizes";       // NSUserDefaults: the controls the player resized, {"<slot>": {"<control>": 0.5 .. 2}}
enum { I_DPAD = B_UP, I_STICK = B_N, I_N, I_FACE = I_N, I_NONE };   // what the editor moves: a key (its B_ number), the D-pad, the left stick; I_FACE is the whole diamond
int dm_opmode(void);   // hle_oe.c: 0 = handheld

@interface DmGamepad : UIView
- (void)arrange:(DmLayout)layout;
- (BOOL)menuTakes:(CGPoint)p;
- (void)menuOpen:(BOOL)open;
- (BOOL)menuRevealedBy:(UIEvent *)e;
@end
// The menu button: a UIButton whose menu is the in-game menu (UIKit draws it and takes the touches while it is open). Its hit circle is larger than the drawn one, and a key nearer
// to the touch wins (− / + sit beside it), so it asks the pad
@interface DmMenuButton : UIButton
@end
@implementation DmMenuButton
- (BOOL)pointInside:(CGPoint)p withEvent:(UIEvent *)e { DmGamepad *pad = (DmGamepad *)self.superview; return ![pad menuRevealedBy:e] && [pad menuTakes:[self convertPoint:p toView:pad]]; }
// Keep the gear visible while its menu is presented (UIControl's context menu delegate methods).
- (void)contextMenuInteraction:(UIContextMenuInteraction *)i willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)c animator:(id<UIContextMenuInteractionAnimating>)a {
    [super contextMenuInteraction:i willDisplayMenuForConfiguration:c animator:a]; [(DmGamepad *)self.superview menuOpen:YES];
}
- (void)contextMenuInteraction:(UIContextMenuInteraction *)i willEndForConfiguration:(UIContextMenuConfiguration *)c animator:(id<UIContextMenuInteractionAnimating>)a {
    [super contextMenuInteraction:i willEndForConfiguration:c animator:a]; [(DmGamepad *)self.superview menuOpen:NO];
}
@end
static __weak DmGamepad *g_view;
static __weak DmGamepad *g_kbd_owner;
static void pads_start(void);   // Physical controllers, below
static int cp_handle_key(GCKeyCode code, BOOL pressed);   // Controller applet prompt, below

@implementation DmGamepad {
    NSMapTable<UITouch *, NSNumber *> *_owner;     // touch → control (with the key for C_BTN or the stick for C_STICK, << 8)
    UITouch *_stick[2]; CGPoint _stickNow[2];      // the touch holding each stick and where it is now (0 left, 1 right)
    CGPoint _rCentre;                              // the right stick's centre: where its touch landed, dragged along past K_RSTICK_R
    uint64_t _faceBits, _dpadBits, _btnBits;
    NSMapTable<UITouch *, NSNumber *> *_faceOf;    // which keys each touch on the diamond currently holds
    CATextLayer *_word[B_N];                       // a skin's word under a key's name
    CAShapeLayer *_key[B_N]; CATextLayer *_label[B_N];   // one layer per key
    CAShapeLayer *_ring, *_knob;                   // the left stick (the right one is not drawn)
    DmMenuButton *_menu;                           // opens the in-game menu (GameMenu.swift)
    DmMenuMode _menuMode;                          // DM_MENU_BUTTON: dim (25% idle), fade (0% until touch), off (hidden)
    BOOL _menuIsOpen, _menuDragging;               // keep the gear visible while it or its menu is in use
    NSTimeInterval _menuRevealedAt;                // timestamp of the touch event that revealed an auto-hidden gear: that touch does not open it
    CGPoint _menuPosition;                         // saved fractions [0, 1] of the safe travel area, independent of drag preview
    BOOL _menuMoved;
    UIImpactFeedbackGenerator *_touchFeedback;       // one short feedback per touch-control press edge
    unsigned _hapticSticks;
    BOOL _stickShown;                              // the left stick was held at the last refresh
    BOOL _full, _tap;                              // the 3D layout / the Tap layout is current
    CALayer *_controls;                            // holds every control layer: hidden while a physical controller or keyboard is connected (the view itself stays, for game touches)
    BOOL _padOff;                                  // a physical controller or keyboard is connected: every touch goes to the game
    BOOL _padConnected;                            // a physical controller is connected (GameController or Switch 2 Bluetooth)
    GCKeyboard *_keyboard;                         // coalesced physical keyboard (GameController)
    NSHashTable<id> *_textEditing;                 // active UITextField / UITextView editors; weak so a deallocated field never sticks editing on
    DmLayout _layout;
    CGFloat _sz[4][I_N];                           // the resized controls (k_sizes_key), same slots; 0 = 1 = as designed
    int _sel;                                      // the control the editor's Size slider is for (I_NONE = all of them)
    CGPoint _off[4][I_N];                          // the moved controls (k_offsets_key) by slot: 2D, 3D, and the same for the layouts beside the picture (portrait, fold)
    BOOL _editing; UIView *_editor;                // the controls editor: touches move controls, none reach the game
    UITouch *_editTouch; int _editItem; CGPoint _editFrom;   // the drag under way
    UITouch *_game[16];                            // touches on the game's touch screen by finger slot
}

static UIColor *k_idle, *k_on, *k_line, *k_ringFill, *k_text, *k_textOn;
static CAShapeLayer *shape(CALayer *parent) {
    CAShapeLayer *l = [CAShapeLayer layer];
    l.fillColor = k_idle.CGColor; l.strokeColor = k_line.CGColor; l.lineWidth = 1.5;
    l.shadowColor = UIColor.blackColor.CGColor; l.shadowOpacity = 0.2; l.shadowRadius = 3; l.shadowOffset = CGSizeMake(0, 1);
    [parent addSublayer:l]; return l;
}
static CATextLayer *label(CALayer *parent, NSString *s) {
    CATextLayer *t = [CATextLayer layer];
    t.string = s; t.alignmentMode = kCAAlignmentCenter; t.foregroundColor = k_text.CGColor;
    [parent addSublayer:t]; return t;
}
// ---- Skin ----
// A game's own look for the touch controls: "pad" in the app's dm/theme.json (the profile's launcher_theme.json):
//   {"style": "manga", "cluster": true, "line": "#RRGGBB", "ink": "#RRGGBB", "star": "#RRGGBB", "keys": {"A": ["#RRGGBB", "STRONG"], ...}}
// manga: keys of dark ink with a coloured rim and a hard offset shadow, slanted plates for the shoulder keys, a star on the stick; keys gives a key its colour and a word under its name.
// cluster: L, R and ZR sit in an arc around the diamond, under the right thumb (a fighting game uses them all the time), not in the top corners. Landscape only.
static NSDictionary *g_skin;
static NSString *const k_names[B_N] = {@"A", @"B", @"X", @"Y", @"L3", @"R3", @"L", @"R", @"ZL", @"ZR", @"+", @"−"};
// What the keys SHOW: the PS3 button each one sends (positional bridge in ps3ios_touch.m). k_names stays the skin/layout key.
static NSString *const k_captions[B_N] = {@"○", @"✕", @"△", @"□", @"L3", @"R3", @"L1", @"R1", @"L2", @"R2", @"START", @"SELECT"};
static UIColor *skinColor(id v, CGFloat alpha) {
    unsigned rgb = 0;
    if (![v isKindOfClass:NSString.class] || sscanf([v UTF8String], "#%6x", &rgb) != 1) return nil;
    return [UIColor colorWithRed:(rgb >> 16 & 255) / 255.0 green:(rgb >> 8 & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:alpha];
}
// The JoJo skin: the "pad" block of ASBR's launcher_theme.json (dm/games/010017A0128C4000), colours as they are there; the key captions
// Every control in one neutral white on dark; ASBR's colours can come back through pad_theme.json.
// (WEAK / MEDIUM / STRONG / DODGE / STYLE / ASSIST / HEAT) name ASBR's moves, not Eyes of Heaven's, so they are left out.
// Documents/pad_theme.json, if present, replaces it (same format as ASBR's: {"pad": {...}}).
static NSString *const k_jojo_pad = @"{\"pad\": {\"style\": \"manga\", \"cluster\": true, \"line\": \"#FFFFFF\", \"ink\": \"#101010\", \"star\": \"#8C8C8C\"}}";
static void skinLoad(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSData *j = docs ? [NSData dataWithContentsOfFile:[docs stringByAppendingPathComponent:@"pad_theme.json"]] : nil;
    if (!j) j = [k_jojo_pad dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *t = j ? [NSJSONSerialization JSONObjectWithData:j options:0 error:nil] : nil;
    NSDictionary *pad = [t isKindOfClass:NSDictionary.class] ? t[@"pad"] : nil;
    if ([pad isKindOfClass:NSDictionary.class] && [pad[@"style"] isEqual:@"manga"]) g_skin = pad;
}
static id skinKey(int b, NSUInteger i) {   // 0 the key's colour, 1 its word
    NSDictionary *keys = g_skin[@"keys"]; NSString *n = k_names[b];
    NSArray *a = n && [keys isKindOfClass:NSDictionary.class] ? keys[n] : nil;
    return [a isKindOfClass:NSArray.class] && a.count > i ? a[i] : nil;
}
static UIColor *keyColor(int b) { return skinColor(skinKey(b, 0), 1) ?: skinColor(g_skin[@"line"], 1) ?: UIColor.whiteColor; }
static BOOL fullOnly(int b) { return b == B_LS || b == B_RS || b >= B_LEFT; }   // keys shown only in the 3D layout
static BOOL parseMenuPosition(NSString *value, CGPoint *out) {
    if (!value.length) return NO;
    double x = 0, y = 0; char extra = 0;
    if (sscanf(value.UTF8String, "{%lf, %lf}%c", &x, &y, &extra) != 2) return NO;
    if (!isfinite(x) || !isfinite(y) || x < 0 || x > 1 || y < 0 || y > 1) return NO;
    *out = CGPointMake(x, y);
    return YES;
}

- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        _layout = dm_layout(self.bounds, UIEdgeInsetsZero, NO, CGRectNull, DM_PICTURE_16_9);   // until the front end arranges it
        [self registerForTraitChanges:@[UITraitDisplayScale.class] withHandler:^(id<UITraitEnvironment> environment, UITraitCollection *previous) {
            [(UIView *)environment setNeedsLayout];
        }];
        self.multipleTouchEnabled = YES; self.opaque = NO; self.backgroundColor = UIColor.clearColor;
        const char *feedback = getenv("DM_TOUCH_HAPTICS");
        if (!feedback || atoi(feedback)) {
            _touchFeedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
            [_touchFeedback prepare];
        }
        _owner = [NSMapTable strongToStrongObjectsMapTable]; _faceOf = [NSMapTable strongToStrongObjectsMapTable];
        _textEditing = [NSHashTable weakObjectsHashTable];
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            // each colour carries its own low opacity instead of lowering the whole view's alpha (that would add an off-screen pass for the full-screen layer)
            k_idle = [UIColor colorWithWhite:1 alpha:0.14]; k_on = [UIColor colorWithWhite:1 alpha:0.45]; k_line = [UIColor colorWithWhite:1 alpha:0.38];
            skinLoad();
            k_ringFill = [UIColor colorWithWhite:1 alpha:0.06]; k_text = [UIColor colorWithWhite:1 alpha:0.6]; k_textOn = [UIColor colorWithWhite:0 alpha:0.7];
        });
        _controls = [CALayer layer]; [self.layer addSublayer:_controls];
        _ring = shape(_controls); _ring.fillColor = k_ringFill.CGColor;
        _knob = shape(_controls);
        CAShapeLayer *in = [CAShapeLayer layer]; in.fillColor = nil; in.strokeColor = k_line.CGColor; in.lineWidth = 1.5;   // inner ring of the knob
        [_knob addSublayer:in];
        for (int b = 0; b < B_N; b++) {
            _key[b] = shape(_controls);
            if (k_names[b]) _label[b] = label(_key[b], k_captions[b]);   // the D-pad arms carry no label
        }
        if (g_skin) {
            UIColor *ink = skinColor(g_skin[@"ink"], 0.5) ?: [UIColor colorWithWhite:0 alpha:0.5], *line = skinColor(g_skin[@"line"], 0.85) ?: k_line, *star = skinColor(g_skin[@"star"], 0.9) ?: line;
            for (int b = 0; b < B_N; b++) {
                CAShapeLayer *l = _key[b]; UIColor *c = keyColor(b);
                l.strokeColor = [c colorWithAlphaComponent:0.9].CGColor; l.lineWidth = 2.25; l.lineJoin = kCALineJoinMiter;
                l.shadowColor = UIColor.blackColor.CGColor; l.shadowOpacity = 0.55; l.shadowRadius = 0; l.shadowOffset = CGSizeMake(2.5, 3);
                NSString *w = skinKey(b, 1);
                if ([w isKindOfClass:NSString.class]) _word[b] = label(l, w);
            }
            _ring.fillColor = [ink colorWithAlphaComponent:0.28].CGColor; _ring.strokeColor = line.CGColor; _ring.lineWidth = 2.25; _ring.lineDashPattern = @[@10, @5];
            _knob.strokeColor = line.CGColor; _knob.lineWidth = 2.25; _knob.shadowOpacity = 0.55; _knob.shadowRadius = 0; _knob.shadowOffset = CGSizeMake(2.5, 3);
            in.fillColor = [UIColor colorWithWhite:1 alpha:0.9].CGColor; in.strokeColor = nil;   // the star, white with a hard coloured shadow
            in.shadowColor = star.CGColor; in.shadowOpacity = 1; in.shadowRadius = 0; in.shadowOffset = CGSizeMake(2.5, 2.5);
        }
        [self setControlsOpacity:getenv("DM_TOUCH_OPACITY")];
        _menu = [DmMenuButton buttonWithType:UIButtonTypeCustom];
        _menu.backgroundColor = k_idle; _menu.layer.borderColor = k_line.CGColor; _menu.layer.borderWidth = 1.5;
        _menu.layer.shadowColor = UIColor.blackColor.CGColor; _menu.layer.shadowOpacity = 0.2; _menu.layer.shadowRadius = 3; _menu.layer.shadowOffset = CGSizeMake(0, 1);
        _menu.tintColor = k_text; _menu.accessibilityLabel = @"Menu";
        const char *ignoreSaved = getenv("DM_SAVED_CHOICES");
        CGPoint savedPos = CGPointZero;
        if ((!ignoreSaved || strcmp(ignoreSaved, "0")) && parseMenuPosition([NSUserDefaults.standardUserDefaults stringForKey:k_menu_position_key], &savedPos)) {
            _menuPosition = savedPos;
            _menuMoved = YES;
        }
        _menu.menu = CFBridgingRelease(dm_game_menu()); _menu.showsMenuAsPrimaryAction = YES;
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragMenu:)];
        pan.maximumNumberOfTouches = 1;
        [_menu addGestureRecognizer:pan];
        __weak DmGamepad *weakSelf = self;
        [_menu addAction:[UIAction actionWithHandler:^(UIAction *a) { (void)a; [weakSelf showMenu]; }] forControlEvents:UIControlEventTouchDown];
        [_menu addAction:[UIAction actionWithHandler:^(UIAction *a) { (void)a; [weakSelf reset]; kbd_reset(); }] forControlEvents:UIControlEventMenuActionTriggered];   // the menu opens: release every key and touch first
        [self addSubview:_menu];
        const char *menuMode = getenv("DM_MENU_BUTTON");
        if (menuMode && !strcmp(menuMode, "off")) _menuMode = DmMenuModeOff;
        else if (menuMode && !strcmp(menuMode, "fade")) _menuMode = DmMenuModeFade;
        else _menuMode = DmMenuModeDim;
        _menu.hidden = _menuMode == DmMenuModeOff;   // read once per start: the gear is the only way into the in-game menu, so that menu does not offer this switch
        [self showMenu];
        NSNumber *saved = [NSUserDefaults.standardUserDefaults objectForKey:k_layout_key];
        int l = saved ? (int)saved.integerValue : DM_GAME_PAD_LAYOUT;
        if (l == 2 && dm_opmode() != 0) l = 0;   // Tap only in handheld mode (env.txt's DM_OPMODE may have changed it)
        _full = l == 1; _tap = l == 2;
        _editItem = _sel = I_NONE;
        if (!ignoreSaved || strcmp(ignoreSaved, "0")) { [self loadOffsets]; [self loadSizes]; }
        [self applyLayout];
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        [nc addObserver:self selector:@selector(padsChanged:) name:GCControllerDidConnectNotification object:nil];
        [nc addObserver:self selector:@selector(padsChanged:) name:GCControllerDidDisconnectNotification object:nil];
        [nc addObserver:self selector:@selector(keyboardChanged:) name:GCKeyboardDidConnectNotification object:nil];
        [nc addObserver:self selector:@selector(keyboardChanged:) name:GCKeyboardDidDisconnectNotification object:nil];
        [nc addObserver:self selector:@selector(windowResignedKey:) name:UIWindowDidResignKeyNotification object:nil];
        for (NSNotificationName name in @[UITextFieldTextDidBeginEditingNotification, UITextFieldTextDidEndEditingNotification,
                                           UITextViewTextDidBeginEditingNotification, UITextViewTextDidEndEditingNotification])
            [nc addObserver:self selector:@selector(keyboardTextChanged:) name:name object:nil];
        g_view = self;
        pads_start();
        [self padsChanged:nil];
        [self keyboardChanged:nil];
        motion_start();
        phone_motion_start(self);
    }
    return self;
}
- (void)dealloc {
    if (g_kbd_owner == self) {
        _keyboard.keyboardInput.keyChangedHandler = nil;
        g_kbd_owner = nil;
    }
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)applyLayout {   // show / hide the controls for the current layout
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (int b = 0; b < B_N; b++) _key[b].hidden = _tap || (fullOnly(b) && !_full);
    _ring.hidden = _knob.hidden = _tap;
    [CATransaction commit];
}
- (int)padLayout { return _tap ? 2 : _full ? 1 : 0; }
- (void)setPadLayout:(int)l {   // the in-game menu's pick: release every touch first (no key stays held), save, lay out again
    if (l == 2 && dm_opmode() != 0) l = 0;
    [self reset];
    _full = l == 1; _tap = l == 2;
    if (_tap) [self edit:NO];
    [NSUserDefaults.standardUserDefaults setObject:@(l) forKey:k_layout_key];
    [self applyLayout]; [self setNeedsLayout];
}
- (void)opmodeChanged {   // docked: the Tap layout goes (the game reads no touch screen then), unsaved, so handheld mode at the next start brings it back
    if (!_tap || dm_opmode() == 0) return;
    [self reset]; _tap = NO; _full = NO; [self applyLayout]; [self setNeedsLayout];
}
- (void)willMoveToSuperview:(UIView *)newSuperview {
    [super willMoveToSuperview:newSuperview];
    if (!newSuperview) [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeMenu) object:nil];
}
- (void)showMenu {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeMenu) object:nil];
    if (_menu.hidden) return;
    if (_menu.alpha < 1) [UIView animateWithDuration:0.15 delay:0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                                        animations:^{ self->_menu.alpha = 1; } completion:nil];
    if (!_menuIsOpen && !_menuDragging) [self performSelector:@selector(fadeMenu) withObject:nil afterDelay:K_MENU_SHOWN];
}
- (void)fadeMenu {   // dim to 25% in Dimmed mode; fade to 0% in Auto-hide mode (UIKit hit-testing skips alpha 0)
    if (_menu.hidden || _menuIsOpen || _menuDragging) return;
    CGFloat target = _menuMode == DmMenuModeFade ? 0 : K_MENU_IDLE_ALPHA;
    [UIView animateWithDuration:0.4 delay:0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ self->_menu.alpha = target; } completion:nil];
}
- (BOOL)menuRevealedBy:(UIEvent *)e { return e && _menuRevealedAt > 0 && e.timestamp == _menuRevealedAt; }
- (void)menuOpen:(BOOL)open { _menuIsOpen = open; if (open) kbd_reset(); [self showMenu]; }
- (void)setTouchFeedback:(BOOL)on {
    if (!on) { _touchFeedback = nil; return; }
    if (!_touchFeedback) { _touchFeedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight]; [_touchFeedback prepare]; }
}

// ---- Layout (points; computed inside the safe area) ----
- (void)arrange:(DmLayout)layout {
    if (CGRectEqualToRect(_layout.controls, layout.controls) && CGRectEqualToRect(_layout.game, layout.game) && _layout.separated == layout.separated && _layout.topSafeOnly == layout.topSafeOnly && _layout.customPicture == layout.customPicture) return;
    [self reset];   // A finger held across a pose change must not leave a key or game touch stuck.
    _layout = layout;
    [self setNeedsLayout];
}
- (CGRect)safe { return CGRectIntersection(_layout.controls, UIEdgeInsetsInsetRect(self.bounds, dm_game_safe_insets(self.bounds, self.safeAreaInsets, _layout.topSafeOnly))); }
- (CGRect)corner { if (_layout.separated) return self.safe; UIEdgeInsets i = self.safeAreaInsets; i.left *= K_CORNER_IN; i.right *= K_CORNER_IN; return UIEdgeInsetsInsetRect(self.bounds, i); }   // the rectangle the bottom-corner controls use
- (CGFloat)u { if (_layout.separated) { CGRect s = self.safe; return MIN(MIN(s.size.height / 430.0, s.size.width / 700.0), 1.3); } return MIN(self.bounds.size.height / 430.0, 1.3); }   // 1 = 430 points tall (iPhone Pro Max landscape)
static CGPoint side(CGRect s, int right, CGFloat dx, CGFloat y) { return CGPointMake(right ? CGRectGetMaxX(s) - dx : CGRectGetMinX(s) + dx, y); }
- (BOOL)portraitControls { return _layout.separated && self.bounds.size.height > self.bounds.size.width; }
- (CGPoint)portraitThumbCenter:(BOOL)right {
    CGRect s = self.safe;
    return CGPointMake(CGRectGetMinX(s) + s.size.width * (right ? 0.72 : 0.28),
                       CGRectGetMinY(s) + s.size.height * 0.58);
}
- (CGPoint)faceCenter { CGRect s = self.corner; CGFloat u = self.u;
    if (self.portraitControls) return [self portraitThumbCenter:YES];
    CGFloat edge = _layout.separated ? self.faceGap + self.faceHitR : 0;
    return side(s, 1, MAX(K_FACE_X * u, edge), CGRectGetMaxY(s) - MAX(K_PAD_Y * u, edge)); }
- (CGFloat)faceGap { return K_FACE_GAP * self.u; }
- (CGFloat)faceR { return K_FACE_R * self.u; }
- (CGFloat)sz:(int)i { CGFloat v = i >= 0 && i < I_N ? _sz[self.slot][i] : 0; return v > 0 ? v : 1; }   // the player's size for a control
- (CGFloat)faceROf:(int)b { return self.faceR * [self sz:b]; }
- (CGFloat)faceHitROf:(int)b { return MAX([self faceROf:b] * 1.25, _layout.separated ? 22 : 0); }
- (CGFloat)faceHitR { return MAX(self.faceR * 1.25, _layout.separated ? 22 : 0); }
- (CGPoint)facePos:(int)b { return [self place:b at:[self baseFace:b]]; }
- (CGPoint)baseFace:(int)b { CGPoint c = self.faceCenter; CGFloat g = self.faceGap;
    switch (b) { case B_A: return CGPointMake(c.x + g, c.y); case B_B: return CGPointMake(c.x, c.y + g); case B_X: return CGPointMake(c.x, c.y - g); default: return CGPointMake(c.x - g, c.y); } }
- (CGPoint)stickHome { return [self place:I_STICK at:self.baseStick]; }
- (CGPoint)baseStick {
    if (self.portraitControls) {
        CGPoint p = [self portraitThumbCenter:NO];
        if (_full) p.x -= self.dpadR + 6 * self.u;
        return p;
    }
    CGRect s = self.corner;
    return side(s, 0, K_STICK_X * self.u, CGRectGetMaxY(s) - K_PAD_Y * self.u);
}
- (CGPoint)stickCentre:(int)i { return i ? _rCentre : self.stickHome; }
- (CGFloat)stickR:(int)i { return (i ? K_RSTICK_R : K_STICK_R * [self sz:I_STICK]) * self.u; }
- (BOOL)inRightArea:(CGPoint)p { CGRect b = _layout.controls; return p.x >= CGRectGetMaxX(b) - b.size.width * K_RSWIPE; }
- (CGPoint)dpadCenter { return [self place:I_DPAD at:self.baseDpad]; }
- (CGPoint)baseDpad {
    if (self.portraitControls) {
        CGPoint p = [self portraitThumbCenter:NO];
        p.x += [self stickR:0] + 6 * self.u;
        return p;
    }
    CGRect s = self.corner; CGFloat u = self.u;
    return side(s, 0, K_LOW_X * u, CGRectGetMaxY(s) - K_LOW_Y * u);
}
- (CGFloat)dpadR { return K_DPAD_R * self.u * [self sz:I_DPAD]; }
- (CGFloat)clickR:(int)b { return K_CLICK_R * self.u * [self sz:b]; }
static BOOL isDrop(int b) { return b == B_ZL || b == B_L || b == B_ZR || b == B_R; }
static BOOL isClick(int b) { return b == B_LS || b == B_RS; }
- (CGPoint)dropCenter:(int)b { return [self place:b at:[self baseDrop:b]]; }
- (CGPoint)baseDrop:(int)b { CGRect s = self.safe; CGFloat u = self.u; BOOL z = b == B_ZL || b == B_ZR;
    CGFloat edge = _layout.separated ? 22 : 0;
    if (self.cluster && b != B_ZL) {   // an arc around the diamond
        CGPoint c = self.faceCenter;
        return b == B_R ? CGPointMake(c.x - 124 * u, c.y + 28 * u) : b == B_L ? CGPointMake(c.x - 112 * u, c.y - 40 * u) : CGPointMake(c.x - 64 * u, c.y - 98 * u);
    }
    return side(s, b == B_ZR || b == B_R, MAX((z ? K_ZL_X : K_L_X) * u, edge), CGRectGetMinY(s) + MAX((z ? K_ZL_Y : K_L_Y) * u, edge)); }
- (BOOL)cluster { return !_layout.separated && [g_skin[@"cluster"] isEqual:@YES]; }
- (CGFloat)dropR:(int)b { if (self.cluster) return K_L_R * self.u * [self sz:b]; return (b == B_ZL || b == B_ZR ? K_ZL_R : K_L_R) * self.u * [self sz:b]; }
- (CGPoint)clickCenter:(int)b { return [self place:b at:[self baseClick:b]]; }
- (CGPoint)baseClick:(int)b { CGRect s = self.safe; CGFloat u = self.u; CGFloat edge = _layout.separated ? 22 : 0;
    return side(s, b == B_RS, MAX(K_CLICK_X * u, edge), CGRectGetMinY(s) + MAX(K_ZL_Y * u, edge)); }
- (CGRect)pillRect:(int)b { CGFloat u = self.u * [self sz:b], w = K_PILL_W * u, h = K_PILL_H * u; CGPoint c = [self place:b at:[self basePill:b]];
    return CGRectMake(c.x - w / 2, c.y - h / 2, w, h); }
- (CGPoint)basePill:(int)b { CGRect s = self.safe; CGFloat u = self.u;
    return CGPointMake(CGRectGetMidX(s) + (b == B_PLUS ? K_PILL_DX : -K_PILL_DX) * u, CGRectGetMinY(s) + MAX(K_PILL_Y * u, _layout.separated ? 14 : 0)); }   // − on the left, + on the right
// ---- Moved controls ----
- (int)slot { return (_full ? 1 : 0) + (_layout.separated ? 2 : 0); }
- (CGPoint)baseOf:(int)i {
    if (i == I_STICK) return self.baseStick;
    if (i == I_DPAD) return self.baseDpad;
    if (i <= B_Y) return [self baseFace:i];
    return isDrop(i) ? [self baseDrop:i] : isClick(i) ? [self baseClick:i] : [self basePill:i];
}
- (CGFloat)radiusOf:(int)i {   // how much of a control stays on the screen around its centre, and how near a drag takes it
    CGFloat u = self.u;
    return i == I_STICK ? [self stickR:0] : i == I_DPAD ? self.dpadR : i <= B_Y ? [self faceROf:i] : isDrop(i) ? [self dropR:i] : isClick(i) ? [self clickR:i] : K_PILL_W * u * [self sz:i] / 2;
}
- (CGRect)travelOf:(int)i {
    CGRect a = CGRectIntersection(_layout.controls, self.bounds);
    if (CGRectIsNull(a)) return CGRectZero;
    CGFloat m = [self radiusOf:i] * (i == I_STICK ? 0.6 : 1);
    return CGRectInset(a, MIN(m, a.size.width / 2), MIN(m, a.size.height / 2));
}
- (CGPoint)place:(int)i at:(CGPoint)c {
    CGPoint o = _off[self.slot][i];
    if (o.x == 0 && o.y == 0 && [self sz:i] == 1) return c;   // a resized one is kept on the screen as well
    CGFloat u = self.u; CGRect a = [self travelOf:i];
    CGPoint p = CGPointMake(c.x + o.x * u, c.y + o.y * u);
    if (CGRectIsEmpty(a)) return p;
    return CGPointMake(MIN(CGRectGetMaxX(a), MAX(CGRectGetMinX(a), p.x)), MIN(CGRectGetMaxY(a), MAX(CGRectGetMinY(a), p.y)));
}
- (CGPoint)posOf:(int)i { return [self place:i at:[self baseOf:i]]; }
- (void)put:(int)i at:(CGPoint)p {
    CGPoint c = [self baseOf:i]; CGFloat u = self.u; if (u <= 0) return;
    CGPoint *o = &_off[self.slot][i];
    *o = CGPointMake((p.x - c.x) / u, (p.y - c.y) / u);
    if (o->x == 0 && o->y == 0) return;
    p = [self place:i at:c]; *o = CGPointMake((p.x - c.x) / u, (p.y - c.y) / u);   // kept on the screen
}
- (BOOL)itemShown:(int)i { return i == I_STICK || i <= B_Y || (i == I_DPAD ? _full : i < B_LEFT && (_full || !fullOnly(i))); }
- (BOOL)anyMoved:(int)from to:(int)to { for (int i = from; i <= to; i++) { CGPoint o = _off[self.slot][i]; if (o.x != 0 || o.y != 0 || [self sz:i] != 1) return YES; } return NO; }
- (CGFloat)faceGrab:(CGPoint)p {   // <= 1: the diamond takes this touch. Moved keys each take their own surroundings
    CGFloat r = MAX(self.faceR * 1.6, self.faceHitR);
    if (![self anyMoved:B_A to:B_Y]) return dist(p, self.faceCenter) / (self.faceGap + r);
    CGFloat best = CGFLOAT_MAX;
    for (int b = B_A; b <= B_Y; b++) best = MIN(best, dist(p, [self facePos:b]) / MAX([self faceROf:b] * 1.6, [self faceHitROf:b]));
    return best;
}
static NSString *itemName(int i) { return i == I_STICK ? @"stick" : i == I_DPAD ? @"dpad" : i < B_LEFT ? k_names[i] : nil; }
- (void)loadOffsets {
    NSDictionary *all = [NSUserDefaults.standardUserDefaults dictionaryForKey:k_offsets_key];
    for (int s = 0; s < 4; s++) {
        NSDictionary *d = all[@(s).stringValue];
        if (![d isKindOfClass:NSDictionary.class]) continue;
        for (int i = 0; i < I_N; i++) {
            NSString *n = itemName(i), *v = n ? d[n] : nil;
            if (![v isKindOfClass:NSString.class]) continue;
            CGPoint o = CGPointFromString(v);
            if (isfinite(o.x) && isfinite(o.y)) _off[s][i] = o;
        }
    }
}
- (void)loadSizes {
    NSDictionary *all = [NSUserDefaults.standardUserDefaults dictionaryForKey:k_sizes_key];
    for (int s = 0; s < 4; s++) {
        NSDictionary *d = all[@(s).stringValue];
        if (![d isKindOfClass:NSDictionary.class]) continue;
        for (int i = 0; i < I_N; i++) {
            NSString *n = itemName(i); NSNumber *v = n ? d[n] : nil;
            if ([v isKindOfClass:NSNumber.class] && isfinite(v.doubleValue) && v.doubleValue >= 0.5 && v.doubleValue <= 2) _sz[s][i] = v.doubleValue;
        }
    }
}
- (void)saveSizes {
    NSMutableDictionary *all = [NSMutableDictionary new];
    for (int s = 0; s < 4; s++) {
        NSMutableDictionary *d = [NSMutableDictionary new];
        for (int i = 0; i < I_N; i++) { NSString *n = itemName(i); if (n && _sz[s][i] > 0 && _sz[s][i] != 1) d[n] = @(_sz[s][i]); }
        if (d.count) all[@(s).stringValue] = d;
    }
    if (all.count) [NSUserDefaults.standardUserDefaults setObject:all forKey:k_sizes_key];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:k_sizes_key];
}
- (void)saveOffsets {   // after every change: nothing to confirm, and nothing is lost if the app is closed
    NSMutableDictionary *all = [NSMutableDictionary new];
    for (int s = 0; s < 4; s++) {
        NSMutableDictionary *d = [NSMutableDictionary new];
        for (int i = 0; i < I_N; i++) { CGPoint o = _off[s][i]; NSString *n = itemName(i); if (n && (o.x != 0 || o.y != 0)) d[n] = NSStringFromCGPoint(o); }
        if (d.count) all[@(s).stringValue] = d;
    }
    if (all.count) [NSUserDefaults.standardUserDefaults setObject:all forKey:k_offsets_key];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:k_offsets_key];
}

// ---- Controls editor (the in-game menu's Edit touch controls) ----
- (BOOL)canEdit { return !_tap && !_padOff; }
- (void)edit:(BOOL)on {
    if (on == _editing || (on && !self.canEdit)) return;
    [self reset];
    _editing = on; _sel = I_NONE;
    if (!on) { [_editor removeFromSuperview]; _editor = nil; [self refresh]; return; }
    kbd_reset();
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 300, 154)];
    box.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.92]; box.layer.cornerRadius = 14;
    box.layer.borderWidth = 1.5; box.layer.borderColor = (skinColor(g_skin[@"line"], 1) ?: k_line).CGColor;
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, 4, 300, 30)];
    title.text = @"Drag to move. Tap one to resize it."; title.textColor = UIColor.whiteColor; title.textAlignment = NSTextAlignmentCenter; title.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    title.userInteractionEnabled = YES;   // the panel itself moves by its title, off a control it covers
    [title addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragEditor:)]];
    UILabel *name = [[UILabel alloc] initWithFrame:CGRectMake(16, 38, 60, 32)]; name.text = @"Opacity"; name.textColor = UIColor.whiteColor; name.font = [UIFont systemFontOfSize:14];
    UILabel *pct = [[UILabel alloc] initWithFrame:CGRectMake(240, 38, 46, 32)]; pct.tag = 2; pct.textColor = UIColor.whiteColor; pct.textAlignment = NSTextAlignmentRight; pct.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightRegular];
    UISlider *sl = [[UISlider alloc] initWithFrame:CGRectMake(78, 38, 160, 32)]; sl.tag = 1; sl.minimumValue = 0.1f; sl.maximumValue = 1; sl.accessibilityLabel = @"Touch controls opacity";
    sl.value = _key[B_A].opacity; sl.enabled = dm_pad_opacity_editable();
    pct.text = [NSString stringWithFormat:@"%ld%%", lroundf(sl.value * 100)];
    [sl addTarget:self action:@selector(opacitySlid:) forControlEvents:UIControlEventValueChanged];
    UILabel *zname = [[UILabel alloc] initWithFrame:CGRectMake(16, 74, 66, 32)]; zname.tag = 5; zname.textColor = UIColor.whiteColor; zname.font = [UIFont systemFontOfSize:14]; zname.adjustsFontSizeToFitWidth = YES; zname.minimumScaleFactor = 0.6;
    UILabel *zpct = [[UILabel alloc] initWithFrame:CGRectMake(240, 74, 46, 32)]; zpct.tag = 4; zpct.textColor = UIColor.whiteColor; zpct.textAlignment = NSTextAlignmentRight; zpct.font = pct.font;
    UISlider *zs = [[UISlider alloc] initWithFrame:CGRectMake(86, 74, 152, 32)]; zs.tag = 3; zs.minimumValue = 0.5f; zs.maximumValue = 2; zs.accessibilityLabel = @"Touch control size";
    [zs addTarget:self action:@selector(sizeSlid:) forControlEvents:UIControlEventValueChanged];
    [zs addTarget:self action:@selector(sizeDone:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    __weak DmGamepad *weak = self;
    UIButton *reset = [UIButton buttonWithType:UIButtonTypeSystem]; reset.frame = CGRectMake(12, 112, 130, 36); [reset setTitle:@"Reset" forState:UIControlStateNormal];
    reset.menu = [UIMenu menuWithChildren:@[[UIAction actionWithTitle:@"Reset positions, sizes and opacity" image:nil identifier:nil handler:^(UIAction *a) { (void)a; [weak editReset]; }]]];
    ((UIAction *)reset.menu.children.firstObject).attributes = UIMenuElementAttributesDestructive;
    reset.showsMenuAsPrimaryAction = YES;   // a second tap: every change is saved at once, so a stray tap must not clear a layout
    UIButton *done = [UIButton buttonWithType:UIButtonTypeSystem]; done.frame = CGRectMake(158, 112, 130, 36); [done setTitle:@"Done" forState:UIControlStateNormal];
    done.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    [done addAction:[UIAction actionWithHandler:^(UIAction *a) { (void)a; [weak edit:NO]; }] forControlEvents:UIControlEventTouchUpInside];
    for (UIView *v in @[title, name, sl, pct, zname, zs, zpct, reset, done]) [box addSubview:v];
    CGRect s = self.safe; box.center = CGPointMake(CGRectGetMidX(s), CGRectGetMidY(s));
    _editor = box; [self addSubview:box]; [self showSize]; [self refresh];
}
- (void)dragEditor:(UIPanGestureRecognizer *)g {
    CGPoint d = [g translationInView:self], c = _editor.center; [g setTranslation:CGPointZero inView:self];
    _editor.center = CGPointMake(c.x + d.x, c.y + d.y); [self clampEditor];
}
- (void)clampEditor {   // all of it on the screen where it fits
    CGRect a = CGRectInset(self.bounds, MIN(150, self.bounds.size.width / 2), MIN(77, self.bounds.size.height / 2)); CGPoint c = _editor.center;
    _editor.center = CGPointMake(MIN(CGRectGetMaxX(a), MAX(CGRectGetMinX(a), c.x)), MIN(CGRectGetMaxY(a), MAX(CGRectGetMinY(a), c.y)));
}
- (void)opacitySlid:(UISlider *)sl {
    float v = roundf(sl.value * 20) / 20; char t[16]; snprintf(t, sizeof t, "%.2f", v);
    ((UILabel *)[_editor viewWithTag:2]).text = [NSString stringWithFormat:@"%ld%%", lroundf(v * 100)];
    if (fabsf(v - _key[B_A].opacity) < 0.001f) return;
    [self setControlsOpacity:t]; dm_pad_opacity_save(t);
}
- (void)showSize {   // the Size row for the picked control: one, the diamond's four, or all of them
    if (!_editor) return;
    CGFloat v = 1;
    if (_sel == I_FACE) v = [self sz:B_A];
    else if (_sel != I_NONE) v = [self sz:_sel];
    else { double t = 0; int n = 0; for (int i = 0; i < I_N; i++) if ([self itemShown:i]) { t += [self sz:i]; n++; } if (n) v = t / n; }
    ((UISlider *)[_editor viewWithTag:3]).value = (float)v;
    ((UILabel *)[_editor viewWithTag:4]).text = [NSString stringWithFormat:@"%ld%%", lround(v * 100)];
    NSString *n = _sel == I_NONE ? @"all" : _sel == I_FACE ? @"○✕△□" : _sel == I_STICK ? @"stick" : _sel == I_DPAD ? @"D-pad" : k_captions[_sel];
    ((UILabel *)[_editor viewWithTag:5]).text = [@"Size " stringByAppendingString:n ?: @""];
}
- (void)sizeSlid:(UISlider *)zs {
    CGFloat v = round(zs.value * 20) / 20;
    for (int i = 0; i < I_N; i++) {
        BOOL mine = _sel == I_NONE ? [self itemShown:i] : _sel == I_FACE ? i <= B_Y : i == _sel;
        if (mine) _sz[self.slot][i] = v;
    }
    ((UILabel *)[_editor viewWithTag:4]).text = [NSString stringWithFormat:@"%ld%%", lround(v * 100)];
    [self setNeedsLayout];
}
- (void)sizeDone:(UISlider *)zs { (void)zs; [self saveSizes]; [self showSize]; }
- (void)editReset {
    if (!_editing) return;
    [self editEnd];
    memset(_off[self.slot], 0, sizeof _off[0]); [self saveOffsets];
    memset(_sz[self.slot], 0, sizeof _sz[0]); _sel = I_NONE; [self saveSizes]; [self showSize]; [self refresh];
    UISlider *sl = (UISlider *)[_editor viewWithTag:1];
    if (sl.enabled) { sl.value = 1; [self opacitySlid:sl]; }
    [self setNeedsLayout];
}
- (int)editItemAt:(CGPoint)p {   // the control whose place is nearest for its size, then the gap in the middle of the diamond: all four keys
    int best = I_NONE; CGFloat bd = 1;
    for (int i = 0; i < I_N; i++) {
        if (![self itemShown:i]) continue;
        CGFloat r = i == I_STICK || i == I_DPAD ? [self radiusOf:i] : MAX([self radiusOf:i] * 1.25, 22), d = dist(p, [self posOf:i]) / r;
        if (d <= bd) { bd = d; best = i; }
    }
    CGPoint m = CGPointZero; for (int b = B_A; b <= B_Y; b++) { CGPoint q = [self facePos:b]; m.x += q.x / 4; m.y += q.y / 4; }
    if (bd > 0.5 && dist(p, m) <= self.faceGap * 0.35) return I_FACE;   // enlarged keys reach over the middle
    if (best != I_NONE) return best;
    return dist(p, m) <= self.faceGap ? I_FACE : I_NONE;
}
- (void)editBegin:(UITouch *)t {
    if (_editTouch) return;
    CGPoint p = [t locationInView:self]; int i = [self editItemAt:p];
    _sel = i; [self showSize];          // a tap picks what Size is for; empty space = all of them
    if (i == I_NONE) { [self refresh]; return; }
    _editTouch = t; _editItem = i; _editFrom = p;
    if (i != I_FACE) { CGPoint c = [self posOf:i]; _editFrom = CGPointMake(p.x - c.x, p.y - c.y); }   // where on the control the finger is
    [_touchFeedback impactOccurredWithIntensity:0.6]; [self refresh];
}
- (void)editMove:(CGPoint)p {
    if (_editItem != I_FACE) [self put:_editItem at:CGPointMake(p.x - _editFrom.x, p.y - _editFrom.y)];
    else {
        CGPoint d = CGPointMake(p.x - _editFrom.x, p.y - _editFrom.y), q[4]; BOOL x = YES, y = YES; _editFrom = p;
        for (int b = B_A; b <= B_Y; b++) {   // the diamond stops at an edge as a whole, keeping its shape
            CGRect a = [self travelOf:b]; q[b] = [self facePos:b];
            CGFloat nx = q[b].x + d.x, ny = q[b].y + d.y;
            if ((d.x < 0 && nx < CGRectGetMinX(a)) || (d.x > 0 && nx > CGRectGetMaxX(a))) x = NO;
            if ((d.y < 0 && ny < CGRectGetMinY(a)) || (d.y > 0 && ny > CGRectGetMaxY(a))) y = NO;
        }
        if (!x) _editFrom.x -= d.x;
        if (!y) _editFrom.y -= d.y;   // the finger comes back to where it left the diamond before it moves again
        for (int b = B_A; b <= B_Y; b++) [self put:b at:CGPointMake(q[b].x + (x ? d.x : 0), q[b].y + (y ? d.y : 0))];
    }
    [self setNeedsLayout];
}
- (void)editEnd {
    if (!_editTouch) return;
    _editTouch = nil; _editItem = I_NONE;
    [self saveOffsets]; [self refresh]; [self setNeedsLayout];
}
- (CGPoint)defaultMenuCenter { CGRect s = self.safe; return CGPointMake(CGRectGetMidX(s), CGRectGetMinY(s) + MAX(K_PILL_Y * self.u, _layout.separated ? 14 : 0)); }
- (CGFloat)menuHitRadius { return MAX(K_MENU_R * self.u * 1.6, 22); }
- (CGRect)menuTravelArea {   // inset by the drawn button radius so the gear stays inside safe and top-centre remains reachable
    CGRect safe = self.safe;
    if (CGRectIsNull(safe) || CGRectIsEmpty(safe)) return CGRectZero;
    CGFloat margin = MIN(K_MENU_R * self.u, MIN(safe.size.width, safe.size.height) / 2);
    return CGRectInset(safe, margin, margin);
}

static CGFloat dist(CGPoint a, CGPoint b) { return hypot(a.x - b.x, a.y - b.y); }
static CGFloat rectDist(CGPoint p, CGRect r) {
    CGFloat dx = MAX(MAX(CGRectGetMinX(r) - p.x, 0), p.x - CGRectGetMaxX(r));
    CGFloat dy = MAX(MAX(CGRectGetMinY(r) - p.y, 0), p.y - CGRectGetMaxY(r));
    return hypot(dx, dy);
}
- (BOOL)menuPositionLeavesControlsFree:(CGPoint)p {   // keep the gear's hit area off every visible control's footprint
    if (_tap || _padOff) return YES;
    CGFloat u = self.u, mr = K_MENU_R * u, hr = self.menuHitRadius;
    if (dist(p, self.stickHome) <= [self stickR:0] + hr) return NO;
    if (_full && dist(p, self.dpadCenter) <= self.dpadR + hr) return NO;
    if (![self anyMoved:B_A to:B_Y] && dist(p, self.faceCenter) <= self.faceGap + mr) return NO;
    for (int b = B_A; b <= B_Y; b++) if (dist(p, [self facePos:b]) <= self.faceR + hr) return NO;
    for (int i = 0; i < (int)(sizeof k_btns / sizeof *k_btns); i++) {
        int b = k_btns[i];
        if (fullOnly(b) && !_full) continue;
        if (isDrop(b)) { if (dist(p, [self dropCenter:b]) <= [self dropR:b] + hr) return NO; }
        else if (isClick(b)) { if (dist(p, [self clickCenter:b]) <= K_CLICK_R * u + hr) return NO; }
        else { if (rectDist(p, [self pillRect:b]) <= mr + 4 * u) return NO; }
    }
    return YES;
}
- (CGPoint)menuCenter {
    CGRect area = self.menuTravelArea;
    if (_menuMoved && !CGRectIsEmpty(area)) {
        CGPoint p = CGPointMake(area.origin.x + _menuPosition.x * area.size.width,
                                area.origin.y + _menuPosition.y * area.size.height);
        if ([self menuPositionLeavesControlsFree:p]) return p;
    }
    return self.defaultMenuCenter;
}
- (void)dragMenu:(UIPanGestureRecognizer *)pan {
    UIGestureRecognizerState state = pan.state;
    _menuDragging = state == UIGestureRecognizerStateBegan || state == UIGestureRecognizerStateChanged;
    [self showMenu];
    CGRect area = self.menuTravelArea;
    if (state == UIGestureRecognizerStateCancelled || state == UIGestureRecognizerStateFailed || CGRectIsEmpty(area)) {
        _menu.center = self.menuCenter;
        return;
    }
    CGPoint delta = [pan translationInView:self];
    [pan setTranslation:CGPointZero inView:self];
    CGPoint center = _menu.center;
    CGPoint target = CGPointMake(MIN(CGRectGetMaxX(area), MAX(CGRectGetMinX(area), center.x + delta.x)),
                                 MIN(CGRectGetMaxY(area), MAX(CGRectGetMinY(area), center.y + delta.y)));
    if (_menuDragging) {
        _menu.center = target;
        return;
    }
    if (state == UIGestureRecognizerStateEnded) {
        if (dist(target, self.defaultMenuCenter) <= K_MENU_R * self.u) {
            _menuMoved = NO;
            [NSUserDefaults.standardUserDefaults removeObjectForKey:k_menu_position_key];
        } else if ([self menuPositionLeavesControlsFree:target]) {
            _menuPosition = CGPointMake((target.x - area.origin.x) / area.size.width,
                                        (target.y - area.origin.y) / area.size.height);
            _menuMoved = YES;
            [NSUserDefaults.standardUserDefaults setObject:NSStringFromCGPoint(_menuPosition) forKey:k_menu_position_key];
        }
    }
    _menu.center = self.menuCenter;
}
- (CGFloat)buttonDistance:(int)b point:(CGPoint)p {
    CGFloat u = self.u;
    if (isDrop(b)) return dist(p, [self dropCenter:b]) / MAX([self dropR:b] * 1.35, _layout.separated ? 22 : 0);
    if (isClick(b)) return dist(p, [self clickCenter:b]) / MAX([self clickR:b] * 1.35, _layout.separated ? 22 : 0);
    CGRect r = CGRectInset([self pillRect:b], -8 * u, -8 * u);
    if (!_layout.separated && !CGRectContainsPoint(r, p)) return CGFLOAT_MAX;
    CGFloat w = MAX(r.size.width, _layout.separated ? 28 : 0), h = MAX(r.size.height, _layout.separated ? 28 : 0);
    return MAX(fabs(p.x - CGRectGetMidX(r)) / (w / 2), fabs(p.y - CGRectGetMidY(r)) / (h / 2));
}
- (int)btnAt:(CGPoint)p {   // Locked at touch-down; nearest normalized target wins overlapping separated-layout hits.
    int best = -1; CGFloat distance = 1;
    for (int i = 0; i < (int)(sizeof k_btns / sizeof *k_btns); i++) { int b = k_btns[i];
        if (fullOnly(b) && !_full) continue;
        CGFloat d = [self buttonDistance:b point:p];
        if (d <= 1 && (best < 0 || d < distance)) {
            best = b; distance = d;
            if (!_layout.separated && ![self anyMoved:0 to:B_LEFT - 1]) return b;
        }
    }
    return best;
}
- (BOOL)menuTakes:(CGPoint)p {   // the menu button takes a touch in its hit circle unless a locked key's target is nearer (the drawn keys are hidden in Tap and with a controller)
    if (_menu.hidden || _menuDragging) return NO;
    CGFloat distance = dist(p, _menu.center), radius = self.menuHitRadius;
    if (distance > radius) return NO;
    if (_tap || _padOff || (_layout.separated && !CGRectContainsPoint(_layout.controls, p))) return YES;
    int hit = [self btnAt:p];
    return hit < 0 || distance / radius < [self buttonDistance:hit point:p];
}
- (uint64_t)faceAt:(CGPoint)p {   // keys under the finger in the diamond (between two keys both count)
    uint64_t m = 0;
    for (int b = B_A; b <= B_Y; b++) if (dist(p, [self facePos:b]) <= [self faceHitROf:b]) m |= 1ull << b;
    return m;
}
- (uint64_t)dpadAt:(CGPoint)p {   // 8 directions: 45° each, diagonals press two keys; a small centre circle counts as none
    CGPoint c = self.dpadCenter; CGFloat dx = p.x - c.x, dy = p.y - c.y;
    if (hypot(dx, dy) < self.dpadR * 0.25) return 0;
    double a = atan2(-dy, dx) * 180 / M_PI; uint64_t m = 0;
    if (a > -67.5 && a < 67.5) m |= 1ull << B_RIGHT;
    if (a > 22.5 && a < 157.5) m |= 1ull << B_UP;
    if (a > 112.5 || a < -112.5) m |= 1ull << B_LEFT;
    if (a < -22.5 && a > -157.5) m |= 1ull << B_DOWN;
    return m;
}
- (CGPoint)knobOffset:(int)i {   // knob offset from the stick centre (clamped to the stick radius)
    if (!_stick[i]) return CGPointZero;
    CGPoint h = [self stickCentre:i]; CGFloat dx = _stickNow[i].x - h.x, dy = _stickNow[i].y - h.y, d = hypot(dx, dy), R = [self stickR:i];
    if (d > R) { dx *= R / d; dy *= R / d; }
    return CGPointMake(dx, dy);
}

// ---- Touch ----
- (void)recompute {
    uint64_t face = 0; for (UITouch *t in _faceOf) face |= [_faceOf objectForKey:t].unsignedLongLongValue;
    uint64_t btn = 0, dpad = 0;
    for (UITouch *t in _owner) { uint64_t v = [_owner objectForKey:t].unsignedLongLongValue; int c = (int)(v & 0xff);
        if (c == C_BTN) btn |= 1ull << (v >> 8);
        else if (c == C_DPAD) dpad |= [self dpadAt:[t locationInView:self]]; }
    int32_t ax[4] = {0};
    for (int i = 0; i < 2; i++) {
        CGPoint o = [self knobOffset:i]; CGFloat R = [self stickR:i], d = hypot(o.x, o.y), dz = R * K_DEAD;
        if (d <= dz) continue;
        CGFloat m = fmin((d - dz) / (R * K_FULL - dz), 1) / d;   // outside the dead zone: 0 rising to full at the full-tilt radius
        ax[i * 2] = (int32_t)lrint(o.x * m * 32767); ax[i * 2 + 1] = (int32_t)lrint(-o.y * m * 32767);   // host: up is positive; rounded so full tilt is exactly 32767
    }
    BOOL changed = face != _faceBits || dpad != _dpadBits || btn != _btnBits;
    uint64_t pressed = (face | dpad | btn) & ~(_faceBits | _dpadBits | _btnBits);
    unsigned gripping = (_stick[0] ? 1u : 0) | (_stick[1] ? 2u : 0);
    if (pressed || (gripping & ~_hapticSticks)) {
        [_touchFeedback impactOccurredWithIntensity:0.6]; [_touchFeedback prepare];
    }
    _hapticSticks = gripping;
    _faceBits = face; _dpadBits = dpad; _btnBits = btn;
    pthread_mutex_lock(&g_mu);
    g_touch_btn = face | dpad | btn; g_touch_lx = ax[0]; g_touch_ly = ax[1]; g_touch_rx = ax[2]; g_touch_ry = ax[3];
    pthread_mutex_unlock(&g_mu);
    publish();
    BOOL stick = _stick[0] != nil;   // only the left stick is drawn: the right one needs no refresh
    if (changed || stick || _stickShown) [self refresh];   // also refresh on the stick release so the knob returns to the centre
    _stickShown = stick;
}
// Touches no control takes go to the game's touch screen, normalized on front_ios.m's actual 16:9 viewport (including portrait and tabletop splits): Super Mario Galaxy's pointer in handheld mode (profile op_mode). The host reports them only in handheld mode, as on the Switch (hle_hid.c touch_read)
- (void)pushGame {
    CGRect b = _layout.game;
    if (b.size.width <= 0 || b.size.height <= 0) { dm_touch_set(NULL, 0); return; }
    dm_touch t[16]; int n = 0;
    for (int i = 0; i < 16; i++) if (_game[i]) {
        CGPoint p = dm_game_touch_point(b, [_game[i] locationInView:self]);
        t[n++] = (dm_touch){(uint32_t)i, (float)p.x, (float)p.y};
    }
    dm_touch_set(t, n);
}
- (BOOL)gameBegin:(UITouch *)t {
    if (!dm_game_touch_begins(_layout, [t locationInView:self])) return NO;
    for (int i = 0; i < 16; i++) if (!_game[i]) { _game[i] = t; [_owner setObject:@(C_GAME | (uint64_t)i << 8) forKey:t]; return YES; }
    return NO;
}
// While an offline HTML page is shown over the picture (web_apple.m front_web_touch), a touch no control would take goes to the page instead of the game's touch screen:
// the gamepad lets it through. The same tests as touchesBegan
int front_web_touch(void);
- (BOOL)controlAt:(CGPoint)p {
    if (_padOff || (_layout.separated && !CGRectContainsPoint(_layout.controls, p))) return NO;
    if (_tap) return NO;
    if ([self btnAt:p] >= 0) return YES;
    if ([self faceGrab:p] <= 1) return YES;
    if (_full && dist(p, self.dpadCenter) / MAX(self.dpadR * K_DPAD_GRAB, _layout.separated ? 22 : 0) < 1) return YES;
    if (!_stick[0] && dist(p, self.stickHome) / MAX([self stickR:0] * K_STICK_GRAB, _layout.separated ? 22 : 0) < 1) return YES;
    return _full && !_stick[1] && [self inRightArea:p];
}
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    UIView *v = [super hitTest:p withEvent:e];   // before showMenu: an auto-hidden button (alpha 0) is skipped, so the touch that brings it back does not open it
    if (_menuMode == DmMenuModeFade && e && e.type == UIEventTypeTouches) {   // every touch, also one a web view below takes (nil)
        if (_menu.alpha == 0) _menuRevealedAt = e.timestamp;
        [self showMenu];
    }
    return v == self && !_editing && front_web_touch() && ![self controlAt:p] ? nil : v;
}
- (void)touchesBegan:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e {
    BOOL game = NO;
    if (_editing) { for (UITouch *t in ts) [self editBegin:t]; return; }
    if (_menuMode == DmMenuModeFade) [self showMenu];
    for (UITouch *t in ts) {
        if (_padOff) { game |= [self gameBegin:t]; continue; }
        CGPoint p = [t locationInView:self];
        if (_layout.separated && !CGRectContainsPoint(_layout.controls, p)) { game |= [self gameBegin:t]; continue; }
        int hit = _tap ? -1 : [self btnAt:p];   // the menu button took its own touches (menuTakes)
        if (hit >= 0) { [_owner setObject:@(C_BTN | (uint64_t)hit << 8) forKey:t]; continue; }
        if (_tap) { game |= [self gameBegin:t]; continue; }
        // diamond, D-pad, left stick: take the one with the smallest distance / grab radius, if it is <= 1
        CGFloat best = 1; int kind = C_NONE, idx = 0;
        CGFloat f = [self faceGrab:p]; if (f <= best) { best = f; kind = C_FACE; }
        if (_full) { CGFloat d = dist(p, self.dpadCenter) / MAX(self.dpadR * K_DPAD_GRAB, _layout.separated ? 22 : 0); if (d < best) { best = d; kind = C_DPAD; } }
        if (!_stick[0]) { CGFloat s = dist(p, self.stickHome) / MAX([self stickR:0] * K_STICK_GRAB, _layout.separated ? 22 : 0); if (s < best) { best = s; kind = C_STICK; } }
        if (kind == C_NONE && _full && !_stick[1] && [self inRightArea:p]) { kind = C_STICK; idx = 1; _rCentre = p; }   // the right stick: centred where the touch lands
        if (kind == C_FACE) { [_owner setObject:@(C_FACE) forKey:t]; [_faceOf setObject:@([self faceAt:p]) forKey:t]; }
        else if (kind == C_DPAD) [_owner setObject:@(C_DPAD) forKey:t];
        else if (kind == C_STICK) { [_owner setObject:@(C_STICK | (uint64_t)idx << 8) forKey:t]; _stick[idx] = t; _stickNow[idx] = p; }
        else game |= [self gameBegin:t];
    }
    if (game) [self pushGame];
    [self recompute];
}
- (void)touchesMoved:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e {
    BOOL game = NO;
    if (_editing) { if (_editTouch && [ts containsObject:_editTouch]) [self editMove:[_editTouch locationInView:self]]; return; }
    for (UITouch *t in ts) {
        uint64_t v = [_owner objectForKey:t].unsignedLongLongValue; int c = (int)(v & 0xff); CGPoint p = [t locationInView:self];
        if (c == C_FACE) [_faceOf setObject:@([self faceAt:p]) forKey:t];
        else if (c == C_STICK) { _stickNow[v >> 8] = p;
            if ((v >> 8) == 1) { CGFloat d = dist(p, _rCentre), R = [self stickR:1];   // the right stick's centre follows a finger past its radius, so turning back responds at once
                if (d > R) _rCentre = CGPointMake(p.x - (p.x - _rCentre.x) * R / d, p.y - (p.y - _rCentre.y) * R / d); } }
        else if (c == C_GAME) game = YES;
    }
    if (game) [self pushGame];
    [self recompute];
}
- (void)endTouches:(NSSet<UITouch *> *)ts tapped:(BOOL)ended {
    BOOL game = NO;
    if (_editing) { if (_editTouch && [ts containsObject:_editTouch]) [self editEnd]; return; }
    for (UITouch *t in ts) {
        uint64_t v = [_owner objectForKey:t].unsignedLongLongValue;
        if ((v & 0xff) == C_GAME && (v >> 8) < 16) { _game[v >> 8] = nil; game = YES; }
        [_owner removeObjectForKey:t]; [_faceOf removeObjectForKey:t]; for (int i = 0; i < 2; i++) if (t == _stick[i]) _stick[i] = nil;
    }
    if (game) [self pushGame];
    [self recompute];
}
- (void)touchesEnded:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e { [self endTouches:ts tapped:YES]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e { [self endTouches:ts tapped:NO]; }
- (void)reset { [self editEnd]; [_owner removeAllObjects]; [_faceOf removeAllObjects]; _stick[0] = _stick[1] = nil; for (int i = 0; i < 16; i++) _game[i] = nil; [self pushGame]; [self recompute]; }

// ---- Shapes ----
static CGPathRef circlePath(CGPoint c, CGFloat r) { return CGPathCreateWithEllipseInRect(CGRectMake(c.x - r, c.y - r, 2 * r, 2 * r), NULL); }
static CGPathRef dropPath(CGPoint c, CGFloat r, CGFloat tipAngle, CGFloat round) {   // teardrop: circle + two tangents meeting at the tip, tip slightly rounded
    CGFloat d = r * K_DROP_TIP, th = acos(r / d);
    CGPoint tip = CGPointMake(c.x + d * cos(tipAngle), c.y + d * sin(tipAngle));
    CGPoint p1 = CGPointMake(c.x + r * cos(tipAngle + th), c.y + r * sin(tipAngle + th)), p2 = CGPointMake(c.x + r * cos(tipAngle - th), c.y + r * sin(tipAngle - th));
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, p2.x, p2.y);
    CGPathAddArcToPoint(p, NULL, tip.x, tip.y, p1.x, p1.y, round);
    CGPathAddArc(p, NULL, c.x, c.y, r, tipAngle + th, tipAngle - th + 2 * M_PI, false);
    CGPathCloseSubpath(p); return p;
}
static CGPathRef armPath(CGPoint c, CGFloat R, CGFloat w, CGFloat in, CGFloat angle, CGFloat round) {   // one D-pad arm: an upward pentagon (tip toward the centre) rotated by angle around the centre
    CGPoint v[5] = {{-w, -R}, {w, -R}, {w, -(in + w)}, {0, -in}, {-w, -(in + w)}};
    CGFloat cs = cos(angle), sn = sin(angle);
    for (int i = 0; i < 5; i++) v[i] = CGPointMake(c.x + v[i].x * cs - v[i].y * sn, c.y + v[i].x * sn + v[i].y * cs);
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, (v[4].x + v[0].x) / 2, (v[4].y + v[0].y) / 2);
    for (int i = 0; i < 5; i++) CGPathAddArcToPoint(p, NULL, v[i].x, v[i].y, v[(i + 1) % 5].x, v[(i + 1) % 5].y, round);
    CGPathCloseSubpath(p); return p;
}
static CGPathRef platePath(CGPoint c, CGFloat hw, CGFloat hh) {   // a slanted plate
    CGFloat k = hh * 0.45; CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, c.x - hw + k, c.y - hh); CGPathAddLineToPoint(p, NULL, c.x + hw + k, c.y - hh);
    CGPathAddLineToPoint(p, NULL, c.x + hw - k, c.y + hh); CGPathAddLineToPoint(p, NULL, c.x - hw - k, c.y + hh);
    CGPathCloseSubpath(p); return p;
}
static CGPathRef starPath(CGPoint c, CGFloat r) {
    CGMutablePathRef p = CGPathCreateMutable();
    for (int i = 0; i < 10; i++) {
        CGFloat a = -M_PI_2 + 0.12 + i * M_PI / 5, q = i & 1 ? r * 0.46 : r, x = c.x + q * cos(a), y = c.y + q * sin(a);
        if (i) CGPathAddLineToPoint(p, NULL, x, y); else CGPathMoveToPoint(p, NULL, x, y);
    }
    CGPathCloseSubpath(p); return p;
}
static void setPath(CAShapeLayer *l, CGPathRef p) { l.path = p; l.shadowPath = p; CGPathRelease(p); }
static void placeLabel(CATextLayer *t, CGPoint c, CGFloat fs) {
    // Longer captions (START, SELECT) shrink to fit their 50 x 28 pill, and the layer is as wide as they need.
    NSUInteger n = [t.string isKindOfClass:NSString.class] ? [(NSString *)t.string length] : 0;
    if (n > 2) fs *= 3.0 / n;
    CTFontRef f = g_skin ? (CTFontRef)CFBridgingRetain([UIFont systemFontOfSize:fs weight:UIFontWeightBlack]) : CTFontCreateUIFontForLanguage(kCTFontUIFontEmphasizedSystem, fs, NULL);
    if (g_skin) t.transform = CATransform3DIdentity;   // (a frame is set on an untransformed layer)
    t.font = f; t.fontSize = fs;
    CGFloat h = CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f), w = fs * MAX(3, n * 0.95);
    t.frame = CGRectMake(c.x - w / 2, c.y - h / 2, w, h);
    if (g_skin) t.transform = CATransform3DMakeAffineTransform(CGAffineTransformMake(1, 0, -0.18, 1, 0, 0));   // slanted lettering
    CFRelease(f);
}
static void placeWord(CATextLayer *t, CGPoint c, CGFloat fs) { placeLabel(t, c, fs); CGRect r = t.bounds; r.size.width = fs * 8; t.bounds = r; }

- (void)layoutSubviews {
    [super layoutSubviews];
    UIWindowScene *ws = self.window.windowScene; if (ws) atomic_store(&g_iface_orient, (int)ws.effectiveGeometry.interfaceOrientation);
    CGFloat u = self.u;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    CGFloat scale = MAX(self.traitCollection.displayScale, 1);
    for (int b = 0; b < B_N; b++) if (_label[b] && _label[b].contentsScale != scale) {
        _label[b].contentsScale = scale; [_label[b] setNeedsDisplay];
    }
    for (int b = 0; b < B_N; b++) if (_word[b]) _word[b].contentsScale = scale;
    _controls.frame = self.layer.bounds;
    for (int b = B_A; b <= B_Y; b++) { CGPoint c = [self facePos:b]; CGFloat u = self.u * [self sz:b]; setPath(_key[b], circlePath(c, [self faceROf:b]));
        placeLabel(_label[b], _word[b] ? CGPointMake(c.x, c.y - 5 * u) : c, 20 * u); if (_word[b]) placeWord(_word[b], CGPointMake(c.x, c.y + 11 * u), 8.5 * u); }
    for (int i = 0; i < (int)(sizeof k_btns / sizeof *k_btns); i++) { int b = k_btns[i]; CGFloat u = self.u * [self sz:b];
        if (isDrop(b) && g_skin) {
            CGPoint c = [self dropCenter:b];
            setPath(_key[b], platePath(c, 29 * u, 19 * u));
            placeLabel(_label[b], _word[b] ? CGPointMake(c.x, c.y - 5 * u) : c, 15 * u); if (_word[b]) placeWord(_word[b], CGPointMake(c.x, c.y + 9 * u), 9 * u);
        } else if (isDrop(b)) {
            BOOL right = b == B_ZR || b == B_R; CGPoint c = [self dropCenter:b];
            setPath(_key[b], dropPath(c, [self dropR:b], right ? -M_PI_4 : -3 * M_PI_4, 4 * u)); placeLabel(_label[b], c, 16 * u);   // tip toward the near top corner
        } else if (isClick(b)) {
            CGPoint c = [self clickCenter:b]; setPath(_key[b], circlePath(c, [self clickR:b])); placeLabel(_label[b], c, 13 * u);
        } else {
            CGRect rc = [self pillRect:b];
            setPath(_key[b], CGPathCreateWithRoundedRect(rc, rc.size.height / 2, rc.size.height / 2, NULL)); placeLabel(_label[b], CGPointMake(CGRectGetMidX(rc), CGRectGetMidY(rc)), 18 * u);
        }
    }
    static const struct { int b; CGFloat angle; } arms[] = {{B_UP, 0}, {B_RIGHT, M_PI_2}, {B_DOWN, M_PI}, {B_LEFT, -M_PI_2}};   // the same arm in 90° steps
    for (int i = 0; i < 4; i++) setPath(_key[arms[i].b], armPath(self.dpadCenter, self.dpadR, K_ARM_W * u * [self sz:I_DPAD], K_ARM_IN * u * [self sz:I_DPAD], arms[i].angle, 6 * u));
    CGFloat mr = K_MENU_R * u; CGPoint mc = self.menuCenter;
    if (_menuDragging) {
        CGRect area = self.menuTravelArea;
        if (!CGRectIsEmpty(area))
            mc = CGPointMake(MIN(CGRectGetMaxX(area), MAX(CGRectGetMinX(area), _menu.center.x)),
                             MIN(CGRectGetMaxY(area), MAX(CGRectGetMinY(area), _menu.center.y)));
    }
    _menu.frame = CGRectMake(mc.x - mr, mc.y - mr, 2 * mr, 2 * mr); _menu.layer.cornerRadius = mr;
    _menu.layer.shadowPath = [UIBezierPath bezierPathWithOvalInRect:_menu.bounds].CGPath;
    [_menu setImage:[UIImage systemImageNamed:@"gearshape.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 * u weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
    setPath(_ring, circlePath(self.stickHome, [self stickR:0]));
    CGFloat k = K_KNOB_R * u * [self sz:I_STICK]; _knob.bounds = CGRectMake(0, 0, 2 * k, 2 * k);
    setPath(_knob, circlePath(CGPointMake(k, k), k));
    CAShapeLayer *in = (CAShapeLayer *)_knob.sublayers.firstObject; CGPathRef ip = g_skin ? starPath(CGPointMake(k, k), k * 0.74) : circlePath(CGPointMake(k, k), k * 0.62);
    in.frame = _knob.bounds; in.path = ip; CGPathRelease(ip);
    [CATransaction commit];
    if (_editor) [self clampEditor];
    [self refresh];
}
- (void)safeAreaInsetsDidChange { [super safeAreaInsetsDidChange]; [self setNeedsLayout]; }
- (void)refresh {   // pressed state → fill, sticks → knob position
    uint64_t all = _faceBits | _dpadBits | _btnBits;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    const int lit = _editItem != I_NONE ? _editItem : _editing ? _sel : I_NONE;   // the control being moved, or the one Size is for
    for (int b = 0; b < B_N; b++) { BOOL on = ((all >> b) & 1) || (lit == I_FACE ? b <= B_Y : lit == I_DPAD ? b >= B_LEFT : lit == b);
        _key[b].fillColor = (on ? k_on : k_idle).CGColor; _label[b].foregroundColor = (on ? k_textOn : k_text).CGColor;
        if (g_skin) {
            UIColor *c = keyColor(b), *ink = skinColor(g_skin[@"ink"], 0.5) ?: [UIColor colorWithWhite:0 alpha:0.5];
            _key[b].fillColor = (on ? [c colorWithAlphaComponent:0.9] : ink).CGColor;
            _label[b].foregroundColor = (on ? UIColor.blackColor : c).CGColor;
            _word[b].foregroundColor = (on ? UIColor.blackColor : [UIColor colorWithWhite:1 alpha:0.85]).CGColor;
        }
    }
    CGPoint h = self.stickHome, o = [self knobOffset:0];
    _knob.position = CGPointMake(h.x + o.x, h.y + o.y); _knob.fillColor = (_stick[0] || lit == I_STICK ? k_on : k_idle).CGColor;
    if (g_skin) _knob.fillColor = (_stick[0] || lit == I_STICK ? (skinColor(g_skin[@"star"], 0.8) ?: k_on) : skinColor(g_skin[@"ink"], 0.6) ?: k_idle).CGColor;
    [CATransaction commit];
}

// DM_TOUCH_OPACITY scales every drawn control, the pressed state too; never below 10%, so the controls cannot be lost. Set on each small layer, not on the
// full-screen _controls layer (an off-screen pass of the whole screen). The menu button keeps its own setting (DM_MENU_BUTTON)
- (void)setControlsOpacity:(const char *)value {
    double v = value && *value ? strtod(value, NULL) : 1;
    float o = isfinite(v) && v > 0 ? (float)MIN(1.0, MAX(0.1, v)) : 1;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (int b = 0; b < B_N; b++) _key[b].opacity = o;
    _ring.opacity = o; _knob.opacity = o;
    [CATransaction commit];
}
- (void)updateControlsVisibility {
    BOOL hidden = _padConnected || _keyboard != nil;
    if (_padOff == hidden) return;
    _padOff = hidden;
    _controls.hidden = hidden;
    if (hidden) [self edit:NO];
    [self reset];
    [self setNeedsLayout];   // recheck the movable gear against visible/hidden controls
}
- (BOOL)keyboardAllowed {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return NO;
    UIWindow *window = self.window;
    if (!window || !window.isKeyWindow) return NO;
    UIWindowScene *scene = window.windowScene;
    if (!scene || scene.activationState != UISceneActivationStateForegroundActive) return NO;
    if (window.rootViewController.presentedViewController) return NO;
    if (_menuIsOpen || _textEditing.anyObject != nil) return NO;
    return YES;
}
- (void)handleKeyboard:(GCKeyboardInput *)keyboard keyCode:(GCKeyCode)keyCode pressed:(BOOL)pressed {
    if (![self keyboardAllowed]) { kbd_reset(); return; }
    if (cp_handle_key(keyCode, pressed)) return;
    BOOL cmd = [keyboard buttonForKeyCode:GCKeyCodeLeftGUI].isPressed || [keyboard buttonForKeyCode:GCKeyCodeRightGUI].isPressed;
    if (pressed && (cmd || keyCode == GCKeyCodeLeftGUI || keyCode == GCKeyCodeRightGUI)) return;
    BOOL shift = [keyboard buttonForKeyCode:GCKeyCodeLeftShift].isPressed || [keyboard buttonForKeyCode:GCKeyCodeRightShift].isPressed;
    kbd_key(keyCode, pressed, shift);
}
- (void)keyboardChanged:(NSNotification *)note {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self keyboardChanged:note]; });
        return;
    }
    if (g_view != self) return;
    GCKeyboard *gone = [note.name isEqualToString:GCKeyboardDidDisconnectNotification] ? note.object : nil;
    GCKeyboard *now = GCKeyboard.coalescedKeyboard;
    if (gone && now == gone) now = nil;
    GCKeyboard *was = _keyboard;
    if (gone && was && gone != was && now == was) return;   // stale disconnect for an earlier keyboard
    if (was && was != now && g_kbd_owner == self) was.keyboardInput.keyChangedHandler = nil;
    _keyboard = now;
    kbd_reset();
    if (now != was) {
        if (now) LOG("front end: physical keyboard connected (%s)", now.vendorName.UTF8String ?: "keyboard");
        else LOG("front end: physical keyboard disconnected");
    }
    if (now) {
        now.handlerQueue = dispatch_get_main_queue();
        g_kbd_owner = self;
        __weak DmGamepad *weakSelf = self;
        now.keyboardInput.keyChangedHandler = ^(GCKeyboardInput *keyboard, GCDeviceButtonInput *key, GCKeyCode keyCode, BOOL pressed) {
            (void)key;
            DmGamepad *view = weakSelf;
            if (!view || g_view != view || keyboard != view->_keyboard.keyboardInput) return;
            [view handleKeyboard:keyboard keyCode:keyCode pressed:pressed];
        };
    } else if (g_kbd_owner == self) {
        g_kbd_owner = nil;
    }
    [self updateControlsVisibility];
}
- (void)keyboardTextChanged:(NSNotification *)note {
    if (g_view != self) return;
    id obj = note.object ?: self;
    BOOL began = [note.name isEqualToString:UITextFieldTextDidBeginEditingNotification] ||
                 [note.name isEqualToString:UITextViewTextDidBeginEditingNotification];
    if (began) [_textEditing addObject:obj];
    else [_textEditing removeObject:obj];
    kbd_reset();
}
- (void)windowResignedKey:(NSNotification *)note {
    if (g_view != self) return;
    if (!note.object || note.object == self.window) kbd_reset();
}


// ---- Physical controllers (PS3 port) ----
// SDL / cellPad drive a real controller; the touch gamepad only hides while one is connected (as in ASBR), and the SDL virtual pad steps aside so the
// real one is port 1 (ps3_vpad_physical, ps3ios_touch.m).
void ps3_vpad_physical(int connected);   // ps3ios_touch.m
- (void)padsChanged:(NSNotification *)note {
    (void)note;
    BOOL any = NO;
    for (GCController *c in GCController.controllers) if (c.extendedGamepad || c.microGamepad) { any = YES; break; }
    dispatch_async(dispatch_get_main_queue(), ^{ self->_padConnected = any; [self updateControlsVisibility]; ps3_vpad_physical(any); });
}
@end

static void pads_start(void) {}
static int cp_handle_key(GCKeyCode code, BOOL pressed) { (void)code; (void)pressed; return 0; }   // no controller-applet prompt on the PS3

// ---- Entry points (as in ASBR's DmGamepad.m) ----
void dm_input_set(uint64_t b, int32_t lx, int32_t ly, int32_t rx, int32_t ry) { ps3_vpad_set(b, lx, ly, rx, ry); }
void dm_gamepad_opacity(const char *value) { [g_view setControlsOpacity:value]; }
void dm_gamepad_touch_feedback(bool on) { [g_view setTouchFeedback:on]; }
bool dm_pad_can_edit(void) { return g_view && [g_view canEdit]; }
void dm_pad_edit(void) { [g_view edit:YES]; }
int dm_pad_layout(void) { return g_view ? [g_view padLayout] : 0; }
bool dm_pad_layout_offered(int layout) { return layout == 0 || layout == 1 || (layout == 2 && dm_opmode() == 0); }
void dm_pad_layout_set(int layout) { [g_view setPadLayout:layout]; }
void dm_gamepad_reset(void) { [g_view reset]; kbd_reset(); }

static NSString *const k_opacity_key = @"DmTouchOpacity";   // the editor's opacity, kept like the layout and the moved controls
bool dm_pad_opacity_editable(void) { return true; }
void dm_pad_opacity_save(const char *value) { if (value) [NSUserDefaults.standardUserDefaults setObject:@(value) forKey:k_opacity_key]; }

// ---- The in-game menu (the menu button's; ASBR's GameMenu.swift has the launcher settings, the PS3 port its own screen) ----
void ps3_ios_extras_show(UIViewController *from);   // ps3ios_extras.m
void ps3_ios_display_settings(void);                 // ps3ios_touch.m: resolution, upscaling, wide view, frame rate
static UIViewController *top_vc(UIView *v) {
    UIResponder *r = v;
    while (r && ![r isKindOfClass:UIViewController.class]) r = r.nextResponder;
    UIViewController *vc = (UIViewController *)r ?: v.window.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}
void *dm_game_menu(void) {
    UIDeferredMenuElement *dyn = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^done)(NSArray<UIMenuElement *> *)) {
        NSMutableArray<UIMenuElement *> *pads = [NSMutableArray array];
        NSArray *names = @[@"2D", @"3D (D-pad, right stick, L3 / R3)"];
        for (int l = 0; l < 2; l++) {
            UIAction *a = [UIAction actionWithTitle:names[l] image:nil identifier:nil handler:^(UIAction *x) { (void)x; dm_pad_layout_set(l); }];
            a.state = dm_pad_layout() == l ? UIMenuElementStateOn : UIMenuElementStateOff;
            [pads addObject:a];
        }
        UIMenu *layout = [UIMenu menuWithTitle:@"Touch controls" image:[UIImage systemImageNamed:@"gamecontroller"] identifier:nil
                                       options:UIMenuOptionsDisplayInline children:pads];
        UIAction *edit = [UIAction actionWithTitle:@"Move & resize controls" image:[UIImage systemImageNamed:@"slider.horizontal.3"] identifier:nil
                                           handler:^(UIAction *x) { (void)x; dm_pad_edit(); }];
        if (!dm_pad_can_edit()) edit.attributes = UIMenuElementAttributesDisabled;
        UIAction *display = [UIAction actionWithTitle:@"Display" image:[UIImage systemImageNamed:@"display"] identifier:nil
                                              handler:^(UIAction *x) { (void)x; ps3_ios_display_settings(); }];
        UIAction *settings = [UIAction actionWithTitle:@"Cheats & settings" image:[UIImage systemImageNamed:@"gearshape"] identifier:nil
                                               handler:^(UIAction *x) { (void)x; if (g_view) ps3_ios_extras_show(top_vc(g_view)); }];
        done(@[layout, edit, display, settings]);
    }];
    return (__bridge_retained void *)[UIMenu menuWithTitle:@"" children:@[dyn]];
}

// ---- Install (ps3ios_touch.m) ----
// A host view that lays the gamepad out over the whole picture inside the safe area, as ASBR's front_ios.m does (dm_layout: landscape, the 16:9 picture centred).
@interface DmPadHost : UIView @end
@implementation DmPadHost
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e { UIView *v = [super hitTest:p withEvent:e]; return v == self ? nil : v; }
- (void)layoutSubviews {
    [super layoutSubviews];
    for (UIView *v in self.subviews) if ([v isKindOfClass:DmGamepad.class]) {
        v.frame = self.bounds;
        [(DmGamepad *)v arrange:dm_layout(self.bounds, self.safeAreaInsets, NO, CGRectNull, DM_PICTURE_16_9)];
    }
}
@end
UIView *ps3_dmpad_install(UIView *host) {
    NSString *op = [NSUserDefaults.standardUserDefaults stringForKey:k_opacity_key];
    if (op && !getenv("DM_TOUCH_OPACITY")) setenv("DM_TOUCH_OPACITY", op.UTF8String, 0);
    DmPadHost *box = [[DmPadHost alloc] initWithFrame:host.bounds];
    box.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    box.backgroundColor = UIColor.clearColor;
    DmGamepad *pad = [[DmGamepad alloc] initWithFrame:box.bounds];
    [box addSubview:pad];
    [host addSubview:box];
    [box setNeedsLayout];
    return box;
}
