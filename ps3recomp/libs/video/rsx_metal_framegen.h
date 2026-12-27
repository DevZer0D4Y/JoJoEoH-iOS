/*
 * PS3_FRAMEGEN=1 -- MetalFX frame interpolation for the draw engine's Metal
 * backend (included by rsx_metal_backend.m; everything here is file-local).
 *
 * The title renders at its own rate (inFAMOUS 2: 30-37 fps on an M4 Pro) and
 * every frame is presented twice as two different pictures: first a frame
 * MTLFXFrameInterpolator (macOS 26+, iOS 26+) makes between the previous one and this
 * one, then, half a frame interval later, the frame itself. Opt-in, off by
 * default, live (PS3_TOGGLE_FILE). When it cannot run (older macOS, a GPU
 * without it, a title or port that supplies no camera) one line says why and
 * the present is the old path, untouched.
 *
 * What the interpolator is given, all at the guest surface's size (so it runs
 * before the present chain: FXAA, PS3_UPSCALE or PS3_DOWNSCALE's reduction,
 * sharpening and gamma apply to the interpolated picture and to the real one
 * alike):
 *
 *   colour    the frame's 3D picture: a copy of the display surface taken
 *             where the title's 2D overlay starts (framegen_scene, the draw
 *             engine's PS3_FRAMEGEN_HUD_AFTER boundary), or the finished
 *             surface when the frame has no overlay. Three copies are kept
 *             (this frame, the previous one, the one before for the test).
 *   depth     the engine's R32F copy of the depth buffer (0 near .. 1 far,
 *             depthReversed = NO).
 *   motion    RG16F, made here (fg_mv_fs): the frame's depth through the
 *             engine's reprojection matrix gives where each pixel's world
 *             point was on screen in the previous frame; the texture holds
 *             previous - current in UV units and motionVectorScale is the
 *             size in pixels, which is the convention the header documents
 *             (an object that moved right by 10 px has -10) and that a
 *             synthetic test confirmed: on a periodic pattern, where the
 *             interpolator's own flow search is ambiguous, only that sign
 *             lands the picture on the midpoint.
 *   no scaler The guide pairs the interpolator with a temporal scaler; the
 *             descriptor's `scaler` is nullable and with nil, colour at the
 *             output size, the interpolator works on its own (same test).
 *
 * The HUD is put back over the interpolated picture by fg_hud_fs: wherever
 * the finished frame differs from the 3D picture, the finished frame wins
 * (exact compare: the 3D picture is a bit copy, so pixels the overlay did
 * not touch are equal). HUD pixels are thus never warped and never smeared
 * into the scene; under a translucent element the scene is the real frame's.
 * PS3_FRAMEGEN_UI=metalfx hands the finished frame to the interpolator as a
 * composited uiTexture instead and lets it do the same job its way.
 *
 * Pacing (windowed): the interpolated picture goes to the drawable in the
 * frame's own command buffer, as the frame always did. The frame itself goes
 * through the present chain a second time into a private texture of the
 * drawable's size, and a pacer thread copies that to its own drawable half
 * the last measured frame interval later (at most 50 ms; the title's frame
 * time is irregular, 25-40 ms, so a fixed half-interval would be wrong every
 * frame). A frame that arrives before the previous one's real picture went
 * out makes it go out at once. Headless there is no pacing: the interpolation
 * is encoded (so its GPU cost is in the frame) and the real frame is what the
 * offscreen target and the frame dump hold, as before.
 *
 * PS3_FRAMEGEN_TEST=<dir> (headless, diagnostic): the objective test. Every
 * other frame is withheld from a second interpolator, which is asked for the
 * frame between N and N+2 with motion vectors across both steps; the result
 * is dumped next to the real N+1 (and N, N+2, the motion, the depth, and the
 * same interpolation with zero motion vectors) every
 * PS3_FRAMEGEN_TEST_EVERY-th triple (default 20), at most
 * PS3_FRAMEGEN_TEST_MAX (default 30), from PS3_FRAMEGEN_TEST_AT (a unix
 * time) on. Raw files, read by the port's tools/framegen_test.py.
 */

#if GFX_HAVE_METALFX
#  define FG_HAVE 1
#else
#  define FG_HAVE 0
#endif

@interface FgFrame : NSObject {
@public
    id<MTLTexture> scene, prev, prev2, depth;
    float reproj[16], reproj2[16];
    int   have_prev, have_prev2, has_hud;
    float near_, far_, fovy, aspect, dt;
    float m[16], eye_step[3], eye_step2[3];     /* PS3_FRAMEGEN_TEST's meta file */
    u32   run;                  /* 1-based count of consecutive frames with a camera */
}
@end
@implementation FgFrame
@end

static struct {
    volatile int on;            /* PS3_FRAMEGEN (live); -1 unread */
    int failed;                 /* gave up for good (one log line) */
    int said;                   /* the "on" line was printed */
    int ui_metalfx;             /* PS3_FRAMEGEN_UI=metalfx */
    u32 scene_h[3];             /* the 3D picture ring (engine objects) */
    u32 n;                      /* frames taken: scene_h[n % 3] is the one being recorded */
    int scene_recorded;
    u32 run;
    u64 last_ns;                /* when the previous frame was handed over */
    FgFrame* pending;           /* this present's frame (RSX thread) */
    /* encode side */
    id<MTLLibrary> lib;
    id<MTLRenderPipelineState> mv_pso, hud_pso, copy_pso, luma_pso, me_px_pso;
    id<MTLComputePipelineState> lv_k, stats_k;
    id<MTLTexture> mv_cam;          /* PS3_FG_ME: the camera's motion */
    id<MTLTexture> luma[2], lv[4];  /* luma with mips (this, previous); block vectors per level */
    id<MTLBuffer> gate[4];          /* unexplained-block counts, one per frame in flight */
    u32 gate_i, gate_blocks;
    int gate_ok;                    /* this frame's motion was measured (the counts are its) */
    float gate_pct;                 /* PS3_FG_GATE: % of blocks unexplained -> the real frame */
    float gate_area;                /* PS3_FG_GATE_AREA: % of the picture uncovered -> the real frame */
    int gate_lv;                    /* PS3_FG_GATE_LEVEL: which threshold (0..3: 0.04 .. 0.12), default 3 */
    u32 held, held_r, held_a, held_f; /* frames the gate held: all, unexplained blocks, uncovered area, fast */
    float gate_fast;                /* PS3_FG_GATE_FAST: % of blocks moving over 32 px -> the real frame */
    int gate_all;                   /* PS3_FG_GATE_MOTION=all (default): the whole motion, not the camera's residual */
    float gate_fast_px;             /* PS3_FG_GATE_FAST_PX: "fast" is over this many pixels at 720 lines (scaled) */
    float local_lo, local_hi;       /* PS3_FG_LOCAL=lo,hi: the real frame where no motion explains the change */
    int me;                         /* PS3_FG_ME (default 1); -1 unread */
    MTLPixelFormat hud_fmt, copy_fmt, pick_fmt;
    id<MTLRenderPipelineState> pick_pso;
    id<MTLTexture> mv, out, hud_out, real[3];
    u32 real_n;
    id fi[4];                   /* id<MTLFXFrameInterpolator>: live, test, test with zero motion, test camera-only */
    int fi_ui[4];
    u32 calls[4];               /* encodes since the last history reset */
    u32 frames, interpolated;   /* for the periodic line */
    u64 stat_ns;
} s_fg = { .on = -1, .me = -1 };

static void fg_set(int id, int v) { (void)id; __atomic_store_n(&s_fg.on, v != 0, __ATOMIC_RELAXED); }
static int fg_on(void)
{
    if (__builtin_expect(__atomic_load_n(&s_fg.on, __ATOMIC_RELAXED) < 0, 0)) {
        ps3_toggle_watch(PS3T_FRAMEGEN, fg_set);
        const char* e = getenv("PS3_FRAMEGEN_UI");
        s_fg.ui_metalfx = e && !strcmp(e, "metalfx");
    }
    return __atomic_load_n(&s_fg.on, __ATOMIC_RELAXED) && !s_fg.failed;
}
static void fg_fail(const char* why)
{
    if (!s_fg.failed)
        fprintf(stderr, "[RSX metal] PS3_FRAMEGEN: frame interpolation unavailable (%s); presenting as usual\n", why);
    s_fg.failed = 1;
}
/* PS3_FRAMEGEN_HEADLESS_PACE=1 (diagnostic): a headless run takes the
 * windowed path -- interpolated picture first, the frame itself from the
 * pacer half an interval later -- with the offscreen target as its drawable,
 * so everything but the layer's own calls can be exercised without a window. */
static int fg_headless_pace(void)
{
    static int v = -1;
    if (v < 0) { const char* e = getenv("PS3_FRAMEGEN_HEADLESS_PACE"); v = e && *e == '1'; }
    return v;
}
static const char* fg_test_dir(void)
{
    static const char* d = (const char*)-1;
    if (d == (const char*)-1) { d = getenv("PS3_FRAMEGEN_TEST"); if (d && !*d) d = NULL; }
    return d;
}

/* ---- the engine's two hooks (RSX thread, record time) -------------------- */

static void eng_framegen_scene(void* user, u32 surface)
{
    (void)user;
    if (!fg_on()) return;
    id<MTLTexture> src = eng_obj(surface);
    if (!src) return;
    id<MTLTexture> have = eng_obj(s_fg.scene_h[0]);
    if (!have || [have width] != [src width] || [have height] != [src height] ||
        [have pixelFormat] != [src pixelFormat]) {
        for (int k = 0; k < 3; k++) {
            if (s_fg.scene_h[k]) eng_obj_release(NULL, s_fg.scene_h[k]);
            MTLTextureDescriptor* td =
                [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:[src pixelFormat]
                                                                   width:[src width] height:[src height]
                                                               mipmapped:NO];
            td.usage       = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
            td.storageMode = MTLStorageModePrivate;
            s_fg.scene_h[k] = eng_obj_add_scaled([s_dev newTextureWithDescriptor:td], eng_obj_is_scaled(surface));
        }
        s_fg.run = 0;
        if (!s_fg.scene_h[0] || !s_fg.scene_h[1] || !s_fg.scene_h[2]) { fg_fail("no memory for the colour copies"); return; }
    }
    if (s_eng_rec_count >= ENG_MAX_RECORDS) { s_eng_dropped++; return; }
    EngRecord* r = &s_eng_rec[s_eng_rec_count++];
    memset(r, 0, sizeof *r);
    r->kind = ENG_REC_COLOR_COPY;
    r->rt[0] = surface;
    r->resolve_dst = s_fg.scene_h[s_fg.n % 3u];
    s_fg.scene_recorded = 1;
}

/* PS3RECOMP_ENG_FPSLOG: where the backend turned frames down. */
static u32 s_fgb[5];   /* frames, no depth, no scene copy, size/format mismatch, first of a run */
static void fg_why(int k)
{
    static int on = -1;
    if (on < 0) on = getenv("PS3RECOMP_ENG_FPSLOG") ? 1 : 0;
    if (!on) return;
    s_fgb[k]++;
    if (k || ++s_fgb[0] < 600) return;
    fprintf(stderr, "[rsx framegen] backend, last %u frames: refused for no depth %u, no scene copy %u,"
                    " size/format %u; first of a run %u\n", s_fgb[0], s_fgb[1], s_fgb[2], s_fgb[3], s_fgb[4]);
    memset(s_fgb, 0, sizeof s_fgb);
}

static void eng_framegen_frame(void* user, const struct rsx_framegen_frame* f)
{
    (void)user;
    s_fg.pending = nil;
    if (fg_on()) fg_why(0);
    if (fg_on() && f && f->depth && !s_fg.scene_recorded) fg_why(2);
    else if (fg_on() && f && f->depth && !eng_obj(f->depth)) fg_why(1);
    const int ok = fg_on() && f && f->depth && s_fg.scene_recorded && eng_obj(f->depth);
    s_fg.scene_recorded = 0;
    if (!ok) { s_fg.run = 0; return; }
    FgFrame* j = [FgFrame new];
    j->scene = eng_obj(s_fg.scene_h[s_fg.n % 3u]);
    j->prev  = eng_obj(s_fg.scene_h[(s_fg.n + 2u) % 3u]);
    j->prev2 = eng_obj(s_fg.scene_h[(s_fg.n + 1u) % 3u]);
    j->depth = eng_obj(f->depth);
    memcpy(j->reproj, f->reproj, sizeof j->reproj);
    memcpy(j->reproj2, f->reproj2, sizeof j->reproj2);
    j->have_prev  = f->have_prev && s_fg.run >= 1;
    j->have_prev2 = f->have_prev2 && s_fg.run >= 2;
    if (!j->have_prev) s_fg.run = 0;            /* a camera cut starts a new run */
    j->has_hud = (int)f->has_hud;
    memcpy(j->m, f->m, sizeof j->m);
    memcpy(j->eye_step, f->eye_step, sizeof j->eye_step);
    memcpy(j->eye_step2, f->eye_step2, sizeof j->eye_step2);
    j->near_ = f->near_; j->far_ = f->far_; j->fovy = f->fovy_deg; j->aspect = f->aspect;
    const u64 now = eng_pt_now();
    j->dt = s_fg.last_ns ? (float)((double)(now - s_fg.last_ns) * 1e-9) : 1.0f / 30.0f;
    if (!(j->dt > 0.001f)) j->dt = 0.001f;
    if (j->dt > 0.25f) j->dt = 0.25f;
    s_fg.last_ns = now;
    j->run = ++s_fg.run;
    s_fg.n++;
    if (!j->scene || !j->prev || !j->prev2 || !j->depth) return;
    s_fg.pending = j;
}

/* ---- encode side ---------------------------------------------------------- */

#if FG_HAVE
static NSString* const kFgMSL = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct FgOut { float4 pos [[position]]; float2 uv; };\n"
"vertex FgOut fg_vs(uint vid [[vertex_id]]) {\n"
"    float2 p = float2((vid << 1) & 2, vid & 2);\n"
"    FgOut o; o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);\n"
"    o.uv = float2(p.x, 1.0 - p.y);\n"
"    return o;\n"
"}\n"
/* Camera motion vectors: (u, v, z, 1) . R is the same world point in the
 * previous frame, homogeneous; previous - current, in UV units. A point that
 * was behind the previous camera has no previous position: zero. */
"struct FgMv { float4 r[4]; float4 misc; };\n"
"fragment float4 fg_mv_fs(FgOut i [[stage_in]],\n"
"                         texture2d<float> zt [[texture(0)]],\n"
"                         constant FgMv& p [[buffer(0)]]) {\n"
"    float2 size = float2(zt.get_width(), zt.get_height());\n"
"    float z = zt.read(uint2(i.pos.xy)).x;\n"
"    float2 uv = i.pos.xy / size;\n"
"    float4 h = uv.x * p.r[0] + uv.y * p.r[1] + z * p.r[2] + p.r[3];\n"
"    float2 mv = float2(0.0);\n"
"    if (h.w * p.misc.x > 0.0) mv = clamp(h.xy / h.w - uv, float2(-2.0), float2(2.0));\n"
"    return float4(mv, 0.0, 1.0);\n"
"}\n"
/* PS3_FG_ME: motion measured between the two pictures, coarse to fine, the
 * camera's motion as one of the guesses. The camera alone says every point
 * stays put in the world, which is wrong for whatever moves with the camera:
 * characters on a moving boat, the player the camera follows, the boat's own
 * deck. The interpolator moved them by the camera's motion -- heads doubled a
 * head's width apart and the deck smeared off the bottom of the screen (the
 * boat to New Marais, phone, build 13; the opening cutscene on the Mac).
 *
 * Both pictures go to luma with mip levels (fg_luma_fs). Per level, from
 * 1/8 size up (fg_lv_fs), each block of 8x8 texels of that level picks the
 * vector, in full-size pixels, with the smallest sum of luma differences
 * between the block and the previous picture where the vector points, from:
 * the camera's vector at its centre, no motion, the vectors of its block and
 * the 4 around it one level coarser, and on the coarsest level every vector
 * on a grid of +-6 texels (+-48 px); then refined by one texel and half a
 * texel. Anything but the camera's vector pays a fixed cost, so flat areas
 * (sky, fog), where every vector matches, keep the camera's exact motion. A
 * sample that points outside the previous picture costs as much as a large
 * difference. Per pixel (fg_me_pixel_fs): its own camera vector or the vector
 * of its 8x8 block or one around it, scored over 3x3 pixels in colour, so the
 * edge between a character and the scene behind follows the picture.
 *
 * The finest level also counts the blocks no vector explains (mean luma
 * difference over 0.04, 0.06, 0.08, 0.12) into a small buffer; fg_pick_fs
 * shows the real frame instead of the interpolated one when too many are
 * (PS3_FG_GATE): what the interpolator makes of motion nobody measured is
 * pieces of the picture in the wrong places (characters torn into patches in
 * fast camera moves, Mac test), and a frame shown twice is not.
 * Vectors previous - current; written back in UV units. */
"constant float3 fg_luma = float3(0.299, 0.587, 0.114);\n"
"constant float2 fg_dirs[8] = { float2(-1.0, -1.0), float2(0.0, -1.0), float2(1.0, -1.0), float2(-1.0, 0.0),\n"
"                               float2(1.0, 0.0), float2(-1.0, 1.0), float2(0.0, 1.0), float2(1.0, 1.0) };\n"
"fragment float fg_luma_fs(FgOut i [[stage_in]], texture2d<float> src [[texture(0)]]) {\n"
"    return dot(src.read(uint2(i.pos.xy)).rgb, fg_luma);\n"
"}\n"
"struct FgLv { float2 full; float lod; float pen; float bad0, bad1, bad2, bad3; int wide; int parent; int count; int pad; };\n"
/* One threadgroup of 64 per block: each thread holds one texel of the block
 * and scores every 64th candidate, then the best is reduced in threadgroup
 * memory and refined by eight threads at a time (one per direction). As one
 * thread per block (the first version) the coarse level's 175 candidates ran
 * one after the other in 135 threads: 45-60 ms of GPU per frame on an M1. */
"static float fg_lv_cost(threadgroup const float* cy, float2 o, float2 lsz, texture2d<float> lp, sampler s,\n"
"                        float2 v, constant FgLv& p) {\n"
"    float2 d = v / p.full; float c = 0.0;\n"
"    for (int k = 0; k < 64; k++) {\n"
"        float2 q = (min(o + float2(k & 7, k >> 3), lsz - 1.0) + 0.5) / lsz + d;\n"
"        if (q.x < 0.0 || q.y < 0.0 || q.x > 1.0 || q.y > 1.0) { c += 0.15; continue; }\n"
"        c += abs(cy[k] - lp.sample(s, q, level(p.lod)).r);\n"
"    }\n"
"    return c;\n"
"}\n"
"kernel void fg_lv_k(uint2 tg [[threadgroup_position_in_grid]],\n"
"                    uint t [[thread_index_in_threadgroup]],\n"
"                    texture2d<float> lc [[texture(0)]],\n"
"                    texture2d<float> lp [[texture(1)]],\n"
"                    texture2d<float> cam [[texture(2)]],\n"
"                    texture2d<float> up [[texture(3)]],\n"
"                    texture2d<float, access::write> outv [[texture(4)]],\n"
"                    sampler s [[sampler(0)]],\n"
"                    constant FgLv& p [[buffer(0)]],\n"
"                    device atomic_uint* bad [[buffer(1)]]) {\n"
"    threadgroup float cy[64];\n"
"    threadgroup float2 cand[192];\n"
"    threadgroup float rc[64];\n"
"    threadgroup float2 rv[64];\n"
"    threadgroup uint ncand;\n"
"    uint L = uint(p.lod);\n"
"    float2 lsz = float2(lc.get_width(L), lc.get_height(L));\n"
"    float2 o = float2(tg) * 8.0;\n"
"    if (o.x >= lsz.x || o.y >= lsz.y) return;\n"
"    cy[t] = lc.sample(s, (min(o + float2(t & 7, t >> 3), lsz - 1.0) + 0.5) / lsz, level(p.lod)).r;\n"
"    float tex = exp2(p.lod);\n"
"    if (t == 0) {\n"
"        float2 cuv = min(o + 4.0, lsz - 1.0) / lsz;\n"
"        uint n = 0;\n"
"        cand[n++] = cam.read(uint2(min(cuv * p.full, p.full - 1.0))).xy * p.full;\n"
"        cand[n++] = float2(0.0);\n"
"        if (p.parent) {\n"
"            int2 pb = int2(tg) / 2, pl = int2(up.get_width(), up.get_height()) - 1;\n"
"            cand[n++] = up.read(uint2(clamp(pb, int2(0), pl))).xy;\n"
"            cand[n++] = up.read(uint2(clamp(pb + int2(-1, 0), int2(0), pl))).xy;\n"
"            cand[n++] = up.read(uint2(clamp(pb + int2(1, 0), int2(0), pl))).xy;\n"
"            cand[n++] = up.read(uint2(clamp(pb + int2(0, -1), int2(0), pl))).xy;\n"
"            cand[n++] = up.read(uint2(clamp(pb + int2(0, 1), int2(0), pl))).xy;\n"
"        }\n"
"        if (p.wide) for (int y = -6; y <= 6; y++) for (int x = -6; x <= 6; x++) if (x || y) cand[n++] = float2(x, y) * tex;\n"
"        ncand = n;\n"
"    }\n"
"    threadgroup_barrier(mem_flags::mem_threadgroup);\n"
/* A flat block (sky, fog, a dark coat: luma spread under 3 of 255) matches
 * every vector about equally; what it picked was noise -- fast vectors in
 * the sky that the gate took for motion. It keeps the camera's. */
"    if (t == 0) {\n"
"        float m = 0.0, m2 = 0.0;\n"
"        for (int k = 0; k < 64; k++) { m += cy[k]; m2 += cy[k] * cy[k]; }\n"
"        m /= 64.0; float sd = sqrt(max(m2 / 64.0 - m * m, 0.0));\n"
"        if (sd < 0.012) ncand = 1;\n"
"    }\n"
"    threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"    bool flat = ncand == 1;\n"
"    float2 vc = cand[0];\n"
"    float bc = 1e9; float2 bv = vc;\n"
"    for (uint k = t; k < ncand; k += 64) {\n"
"        float2 v = cand[k];\n"
"        float c = fg_lv_cost(cy, o, lsz, lp, s, v, p) + (k > 0 && length(v - vc) > 0.75 ? p.pen : 0.0);\n"
"        if (c < bc) { bc = c; bv = v; }\n"
"    }\n"
"    rc[t] = bc; rv[t] = bv;\n"
"    threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"    for (uint st = 32; st > 0; st >>= 1) {\n"
"        if (t < st && rc[t + st] < rc[t]) { rc[t] = rc[t + st]; rv[t] = rv[t + st]; }\n"
"        threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"    }\n"
"    for (int r = 0; r < (flat ? 0 : 2); r++) {\n"
"        float2 at = rv[0]; float atc = rc[0];\n"
"        threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"        if (t < 8) {\n"
"            float2 v = at + fg_dirs[t] * (r == 0 ? 1.0 : 0.5) * tex;\n"
"            float c = fg_lv_cost(cy, o, lsz, lp, s, v, p) + (length(v - vc) > 0.75 ? p.pen : 0.0);\n"
"            if (c < atc) { rc[t] = c; rv[t] = v; } else { rc[t] = atc; rv[t] = at; }\n"
"        }\n"
"        threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"        for (uint st = 4; st > 0; st >>= 1) {\n"
"            if (t < st && rc[t + st] < rc[t]) { rc[t] = rc[t + st]; rv[t] = rv[t + st]; }\n"
"            threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"        }\n"
"    }\n"
"    if (t != 0) return;\n"
"    float r = rc[0] / 64.0;\n"
"    if (p.count) {\n"
"        if (r > p.bad0) atomic_fetch_add_explicit(&bad[0], 1u, memory_order_relaxed);\n"
"        if (r > p.bad1) atomic_fetch_add_explicit(&bad[1], 1u, memory_order_relaxed);\n"
"        if (r > p.bad2) atomic_fetch_add_explicit(&bad[2], 1u, memory_order_relaxed);\n"
"        if (r > p.bad3) atomic_fetch_add_explicit(&bad[3], 1u, memory_order_relaxed);\n"
"    }\n"
"    outv.write(float4(rv[0], r, 0.0), tg);\n"
"}\n"
/* The finest blocks' field: where neighbouring blocks move apart, the
 * picture between them is uncovered in the frame halfway, and the
 * interpolator has to invent it -- about the gap times the edge, halved.
 * bad[4] sums that area in pixels; bad[5] counts blocks moving over p.fast_all px.
 * bad[6] and bad[7] are the same two over the motion the camera does NOT
 * explain (the block's vector minus the camera's at its centre): a camera
 * turn moves every block 40-90 px between two of the phone's frames and the
 * camera's vectors describe it exactly, so counted on the whole motion the
 * gate held most frames of play (build 14 on the phone: 124-137 of 150
 * frames in 10 s shown as the real frame, the picture back at 15 a second).
 * The fast threshold is p.fast pixels (32 at 720 lines, scaled). */
"struct FgSt { float2 full; float fast; float fast_all; };\n"
"static float2 fg_res_at(texture2d<float> blk, texture2d<float> cam, uint2 b, float2 full) {\n"
"    float2 c = min(float2(b) * 8.0 + 4.0, full - 1.0);\n"
"    return blk.read(b).xy - cam.read(uint2(c)).xy * full;\n"
"}\n"
"kernel void fg_stats_k(uint2 b [[thread_position_in_grid]],\n"
"                       texture2d<float> blk [[texture(0)]],\n"
"                       texture2d<float> cam [[texture(1)]],\n"
"                       device atomic_uint* bad [[buffer(0)]],\n"
"                       constant FgSt& p [[buffer(1)]]) {\n"
"    uint2 n = uint2(blk.get_width(), blk.get_height());\n"
"    if (b.x >= n.x || b.y >= n.y) return;\n"
"    float2 v = blk.read(b).xy, r = fg_res_at(blk, cam, b, p.full);\n"
"    float d = 0.0, dr = 0.0;\n"
"    if (b.x + 1 < n.x) { d = max(d, length(v - blk.read(b + uint2(1, 0)).xy));\n"
"                         dr = max(dr, length(r - fg_res_at(blk, cam, b + uint2(1, 0), p.full))); }\n"
"    if (b.y + 1 < n.y) { d = max(d, length(v - blk.read(b + uint2(0, 1)).xy));\n"
"                         dr = max(dr, length(r - fg_res_at(blk, cam, b + uint2(0, 1), p.full))); }\n"
"    if (d > 2.0) atomic_fetch_add_explicit(&bad[4], uint(4.0 * d + 0.5), memory_order_relaxed);\n"
"    if (length(v) > p.fast_all) atomic_fetch_add_explicit(&bad[5], 1u, memory_order_relaxed);\n"
"    if (dr > 2.0) atomic_fetch_add_explicit(&bad[6], uint(4.0 * dr + 0.5), memory_order_relaxed);\n"
"    if (length(r) > p.fast) atomic_fetch_add_explicit(&bad[7], 1u, memory_order_relaxed);\n"
"}\n"
"struct FgPx { float pen; float pad0, pad1, pad2; };\n"
"fragment float4 fg_me_pixel_fs(FgOut i [[stage_in]],\n"
"                               texture2d<float> cur [[texture(0)]],\n"
"                               texture2d<float> prev [[texture(1)]],\n"
"                               texture2d<float> cam [[texture(2)]],\n"
"                               texture2d<float> blk [[texture(3)]],\n"
"                               sampler s [[sampler(0)]],\n"
"                               constant FgPx& p [[buffer(0)]]) {\n"
"    float2 size = float2(cur.get_width(), cur.get_height());\n"
"    int2 lim = int2(size) - 1;\n"
"    int2 px = int2(i.pos.xy);\n"
"    float2 vc = cam.read(uint2(px)).xy * size;\n"
"    int2 b = px / 8, bl = int2(blk.get_width(), blk.get_height()) - 1;\n"
"    float3 cc[9];\n"
"    for (int k = 0; k < 9; k++) cc[k] = cur.read(uint2(clamp(px + int2(k % 3 - 1, k / 3 - 1), int2(0), lim))).rgb;\n"
"    float2 cand[6];\n"
"    cand[0] = vc;\n"
"    cand[1] = blk.read(uint2(clamp(b, int2(0), bl))).xy;\n"
"    cand[2] = blk.read(uint2(clamp(b + int2(-1, 0), int2(0), bl))).xy;\n"
"    cand[3] = blk.read(uint2(clamp(b + int2(1, 0), int2(0), bl))).xy;\n"
"    cand[4] = blk.read(uint2(clamp(b + int2(0, -1), int2(0), bl))).xy;\n"
"    cand[5] = blk.read(uint2(clamp(b + int2(0, 1), int2(0), bl))).xy;\n"
"    float2 best = vc; float bc = 1e9;\n"
"    for (int c = 0; c < 6; c++) {\n"
"        float2 v = cand[c];\n"
"        float e = (c > 0 && length(v - vc) > 0.75) ? p.pen : 0.0;\n"
"        for (int k = 0; k < 9; k++) {\n"
"            float2 q = float2(px + int2(k % 3 - 1, k / 3 - 1)) + 0.5 + v;\n"
"            if (q.x < 0.0 || q.y < 0.0 || q.x > size.x || q.y > size.y) { e += 0.45; continue; }\n"
"            float3 d = abs(cc[k] - prev.sample(s, q / size).rgb);\n"
"            e += d.r + d.g + d.b;\n"
"        }\n"
"        if (e < bc) { bc = e; best = v; }\n"
"    }\n"
"    return float4(best / size, 0.0, 1.0);\n"
"}\n"
/* The picture shown before the frame: the real frame when the gate says the
 * motion was not measured (g[0] blocks or more over counter g[1]), too much of
 * the picture would be uncovered (g[3] pixels or more in counter g[5]) or too
 * many blocks move fast (g[4] or more in counter g[6]), else the interpolated one with the title's HUD
 * put back (g[2]: wherever the finished frame is not the 3D picture, the
 * finished frame). */
/* Where the block search found no good match (lightning, sparks, smoke, a
 * flash: what changes every frame instead of moving), the interpolator's
 * guess is pieces of the effect in the wrong places, one picture in two:
 * the effect blinked (phone, build 15). There the picture before the frame
 * is the frame itself, faded in over lo..hi of the block's best mean luma
 * difference (lv[0].z, sampled between block centres so the edge is soft):
 * the effect then changes 15 times a second, whole. Only where the block
 * hardly moves (under 1.5 px, gone by 4): on a moving arm the frame's own
 * copy of the arm landed beside the interpolated one as dark patches (Mac,
 * the fall into the storm). lo >= hi: off. */
"struct FgLocal { float lo, hi, pad0, pad1; };\n"
"fragment float4 fg_pick_fs(FgOut i [[stage_in]],\n"
"                           texture2d<float> interp [[texture(0)]],\n"
"                           texture2d<float> scene [[texture(1)]],\n"
"                           texture2d<float> fin [[texture(2)]],\n"
"                           texture2d<float> blk [[texture(3)]],\n"
"                           sampler s [[sampler(0)]],\n"
"                           device const uint* bad [[buffer(0)]],\n"
"                           constant uint* g [[buffer(1)]],\n"
"                           constant FgLocal& lc [[buffer(2)]]) {\n"
"    uint2 px = uint2(i.pos.xy);\n"
"    float4 b = fin.read(px);\n"
"    if ((g[0] && bad[g[1] & 3u] >= g[0]) || (g[3] && bad[g[5] & 7u] >= g[3]) || (g[4] && bad[g[6] & 7u] >= g[4])) return b;\n"
"    if (g[2]) { float3 d = abs(scene.read(px).rgb - b.rgb); if (max(d.r, max(d.g, d.b)) > 0.0) return b; }\n"
"    float4 a = interp.read(px);\n"
"    if (lc.hi > lc.lo) {\n"
"        float2 uv = (float2(px) + 0.5) / float2(interp.get_width(), interp.get_height());\n"
"        float4 bv = blk.sample(s, uv);\n"
"        float w = smoothstep(lc.lo, lc.hi, bv.z) * (1.0 - smoothstep(1.5, 4.0, length(bv.xy)));\n"
"        a = mix(a, b, w);\n"
"    }\n"
"    return a;\n"
"}\n"
/* The title's HUD back over the interpolated picture: wherever the finished
 * frame is not the 3D picture, the finished frame. */
"fragment float4 fg_hud_fs(FgOut i [[stage_in]],\n"
"                          texture2d<float> interp [[texture(0)]],\n"
"                          texture2d<float> scene [[texture(1)]],\n"
"                          texture2d<float> fin [[texture(2)]]) {\n"
"    uint2 px = uint2(i.pos.xy);\n"
"    float4 a = scene.read(px), b = fin.read(px);\n"
"    float3 d = abs(a.rgb - b.rgb);\n"
"    return max(d.r, max(d.g, d.b)) > 0.0 ? b : interp.read(px);\n"
"}\n"
"fragment float4 fg_copy_fs(FgOut i [[stage_in]],\n"
"                           texture2d<float> src [[texture(0)]],\n"
"                           sampler s [[sampler(0)]]) {\n"
"    return src.sample(s, i.uv);\n"
"}\n";

static id<MTLRenderPipelineState> fg_pso(NSString* fs, MTLPixelFormat fmt)
{
    if (!s_fg.lib) {
        NSError* err = nil;
        s_fg.lib = [s_dev newLibraryWithSource:kFgMSL options:nil error:&err];
        if (!s_fg.lib) { fprintf(stderr, "[RSX metal] PS3_FRAMEGEN shaders: %s\n", [[err localizedDescription] UTF8String]); return nil; }
    }
    MTLRenderPipelineDescriptor* pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction   = [s_fg.lib newFunctionWithName:@"fg_vs"];
    pd.fragmentFunction = [s_fg.lib newFunctionWithName:fs];
    pd.colorAttachments[0].pixelFormat = fmt;
    NSError* err = nil;
    id<MTLRenderPipelineState> p = [s_dev newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!p) fprintf(stderr, "[RSX metal] PS3_FRAMEGEN pipeline %s: %s\n", [fs UTF8String], [[err localizedDescription] UTF8String]);
    return p;
}

static id<MTLComputePipelineState> fg_kernel(NSString* name)
{
    if (!s_fg.lib && !fg_pso(@"fg_copy_fs", MTLPixelFormatBGRA8Unorm)) return nil;   /* builds the library */
    NSError* err = nil;
    id<MTLFunction> f = [s_fg.lib newFunctionWithName:name];
    id<MTLComputePipelineState> k = f ? [s_dev newComputePipelineStateWithFunction:f error:&err] : nil;
    if (!k) fprintf(stderr, "[RSX metal] PS3_FRAMEGEN kernel %s: %s\n", [name UTF8String],
                    err ? [[err localizedDescription] UTF8String] : "not in the library");
    else if ([k maxTotalThreadsPerThreadgroup] < 64) {
        fprintf(stderr, "[RSX metal] PS3_FRAMEGEN kernel %s: only %lu threads per group\n", [name UTF8String],
                (unsigned long)[k maxTotalThreadsPerThreadgroup]);
        k = nil;
    }
    return k;
}

static id<MTLTexture> fg_tex(id<MTLTexture> have, MTLPixelFormat fmt, NSUInteger w, NSUInteger h, MTLTextureUsage usage)
{
    if (have && [have width] == w && [have height] == h && [have pixelFormat] == fmt &&
        ([have usage] & usage) == usage) return have;
    MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:w height:h mipmapped:NO];
    td.usage       = usage;
    td.storageMode = MTLStorageModePrivate;
    return [s_dev newTextureWithDescriptor:td];
}

static id<MTLRenderCommandEncoder> fg_pass(id<MTLCommandBuffer> cb, id<MTLTexture> dst)
{
    MTLRenderPassDescriptor* rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture     = dst;
    rp.colorAttachments[0].loadAction  = MTLLoadActionDontCare;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    return [cb renderCommandEncoderWithDescriptor:rp];
}

/* The motion vectors of `depth` through `reproj` (NULL: none, all zero) into `mv`. */
static int fg_encode_mv(id<MTLCommandBuffer> cb, id<MTLTexture> depth, const float* reproj, id<MTLTexture> mv)
{
    if (!s_fg.mv_pso && !(s_fg.mv_pso = fg_pso(@"fg_mv_fs", MTLPixelFormatRG16Float))) return 0;
    struct { float r[16]; float misc[4]; } p;
    memset(&p, 0, sizeof p);
    if (reproj) { memcpy(p.r, reproj, sizeof p.r); p.misc[0] = 1.0f; }
    id<MTLRenderCommandEncoder> e = fg_pass(cb, mv);
    if (!e) return 0;
    [e setRenderPipelineState:s_fg.mv_pso];
    [e setFragmentTexture:depth atIndex:0];
    [e setFragmentBytes:&p length:sizeof p atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    return 1;
}

/* PS3_FG_ME=0: the camera's motion only (the old vectors). */
static int fg_me_on(void)
{
    if (s_fg.me < 0) {
        const char* e = getenv("PS3_FG_ME");
        s_fg.me = !(e && *e == '0');
        e = getenv("PS3_FG_GATE");
        /* Build 15 defaults: hold only what interpolation cannot do -- 10% of
         * blocks no vector explains (a flash, an explosion, lightning that is
         * different every frame), or 30% of blocks moving over 64 px of a
         * 720-line picture between two rendered frames (a whip pan). Build 14
         * held at 5% of blocks over 32 px (any camera turn at the phone's
         * 15 a second) or 45% of the picture uncovered: 124-137 of 150
         * frames of play on the phone, i.e. 15 pictures a second with a
         * judder instead of 30. The uncovered-area test is off (0): clean
         * pictures reached 15-31% at 15 a second and play went higher.
         *
         * Build 14's calibration, on the intro and the opening cutscene (Mac): 36
         * triples against the real middle frame (frames 66 ms apart) and 40
         * frames of the live path at the phone's 15 a second, looked at.
         * Blocks over 0.06-0.08 of luma are common in clean results (hair,
         * sunglasses, the comic's ink a pixel off), and at 15 a second even
         * clean shots had 3-4% of blocks over 0.12 and 15-31% of the picture
         * uncovered by the estimate. What held apart the torn and smeared
         * pictures (a comic panel changing, an explosion, whip pans) from
         * the clean ones was motion: every one had 6-94% of its blocks moving
         * over 32 px, every clean one under 0.2%. So: 5% of blocks fast, or
         * the extremes of the other two (10% unexplained, 45% uncovered). */
        s_fg.gate_pct = e && *e ? (float)atof(e) : 10.0f;
        e = getenv("PS3_FG_GATE_LEVEL");
        s_fg.gate_lv = e && *e ? atoi(e) & 3 : 3;
        e = getenv("PS3_FG_GATE_AREA");
        s_fg.gate_area = e && *e ? (float)atof(e) : 0.0f;
        e = getenv("PS3_FG_GATE_FAST");
        s_fg.gate_fast = e && *e ? (float)atof(e) : 30.0f;
        /* PS3_FG_LOCAL=<lo>,<hi> (mean luma difference per texel of a block's
         * best match, which includes the 0.02 a vector other than the
         * camera's pays): default 0.08,0.14 -- ~1% of blocks in ordinary
         * play (effects, particles), none on clean surfaces; =0 off. */
        e = getenv("PS3_FG_LOCAL");
        s_fg.local_lo = 0.08f; s_fg.local_hi = 0.14f;
        if (e && *e) { float lo = 0, hi = 0;
            if (sscanf(e, "%f,%f", &lo, &hi) == 2 && hi > lo) { s_fg.local_lo = lo; s_fg.local_hi = hi; }
            else s_fg.local_lo = s_fg.local_hi = 0.0f; }
        e = getenv("PS3_FG_GATE_FAST_PX");
        s_fg.gate_fast_px = e && *e && atof(e) > 0 ? (float)atof(e) : 64.0f;
        /* PS3_FG_GATE_MOTION=camera: the uncovered and fast tests count the
         * motion the camera does not explain; =all (default) the whole
         * motion. The camera's own vectors are not good enough to subtract
         * (Mac, 15 a second: 1.15-1.6x the measured motion in turns), so
         * camera is a diagnostic. */
        e = getenv("PS3_FG_GATE_MOTION");
        s_fg.gate_all = !(e && !strcmp(e, "camera"));
        if (s_fg.me)
            fprintf(stderr, "[RSX metal] PS3_FRAMEGEN motion: measured between the pictures, the camera's as a guess;"
                            " the real frame instead when %.1f%% of blocks are unexplained (PS3_FG_GATE), %.1f%% of"
                            " the picture would be uncovered (PS3_FG_GATE_AREA) or %.1f%% of blocks move over %.0f px"
                            " at 720 lines (PS3_FG_GATE_FAST, _PX; 0 = never), %s (PS3_FG_GATE_MOTION);"
                            " the real frame locally where a block's best match is off by %.2f..%.2f (PS3_FG_LOCAL)\n",
                    s_fg.gate_pct, s_fg.gate_area, s_fg.gate_fast, s_fg.gate_fast_px,
                    s_fg.gate_all ? "the whole motion" : "beyond the camera's own motion", s_fg.local_lo, s_fg.local_hi);
        else fprintf(stderr, "[RSX metal] PS3_FRAMEGEN motion: the camera's only (PS3_FG_ME=0)\n");
    }
    return s_fg.me;
}

static const float kFgBad[4] = { 0.04f, 0.06f, 0.08f, 0.12f };

/* The camera's vectors `cam` checked against the two pictures (PS3_FG_ME,
 * above) into `out`; the unexplained-block counts go to the gate buffer
 * s_fg.gate[s_fg.gate_i]. 0: not possible here (sizes differ), use `cam`. */
static int fg_encode_me(id<MTLCommandBuffer> cb, id<MTLTexture> cur, id<MTLTexture> prev, id<MTLTexture> cam,
                        id<MTLTexture> out)
{
    if (!fg_me_on() || !s_eng_linear_sampler) return 0;
    const NSUInteger w = [cam width], h = [cam height];
    if ([cur width] != w || [cur height] != h || [prev width] != w || [prev height] != h ||
        [out width] != w || [out height] != h || w < 64 || h < 64) return 0;
    if (!s_fg.luma_pso && !(s_fg.luma_pso = fg_pso(@"fg_luma_fs", MTLPixelFormatR16Float))) { s_fg.me = 0; return 0; }
    if (!s_fg.lv_k && !(s_fg.lv_k = fg_kernel(@"fg_lv_k"))) { s_fg.me = 0; return 0; }
    if (!s_fg.stats_k && !(s_fg.stats_k = fg_kernel(@"fg_stats_k"))) { s_fg.me = 0; return 0; }
    if (!s_fg.me_px_pso && !(s_fg.me_px_pso = fg_pso(@"fg_me_pixel_fs", MTLPixelFormatRG16Float))) { s_fg.me = 0; return 0; }
    const MTLTextureUsage use = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    for (int k = 0; k < 2; k++) {
        id<MTLTexture> t = s_fg.luma[k];
        if (!t || [t width] != w || [t height] != h) {
            MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR16Float
                                                                                          width:w height:h mipmapped:YES];
            td.mipmapLevelCount = 4;
            td.usage = use; td.storageMode = MTLStorageModePrivate;
            s_fg.luma[k] = [s_dev newTextureWithDescriptor:td];
            if (!s_fg.luma[k]) return 0;
        }
    }
    for (int L = 0; L < 4; L++) {
        const NSUInteger lw = MAX((NSUInteger)1, w >> L), lh = MAX((NSUInteger)1, h >> L);
        s_fg.lv[L] = fg_tex(s_fg.lv[L], MTLPixelFormatRGBA16Float, (lw + 7) / 8, (lh + 7) / 8,
                            MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
        if (!s_fg.lv[L]) return 0;
    }
    for (int k = 0; k < 4; k++)
        if (!s_fg.gate[k] && !(s_fg.gate[k] = [s_dev newBufferWithLength:64 options:MTLResourceStorageModeShared])) return 0;
    s_fg.gate_i = (s_fg.gate_i + 1) & 3;
    id<MTLBuffer> gb = s_fg.gate[s_fg.gate_i];
    s_fg.gate_blocks = (u32)([s_fg.lv[0] width] * [s_fg.lv[0] height]);

    /* luma of both pictures, with their mip levels */
    for (int k = 0; k < 2; k++) {
        id<MTLRenderCommandEncoder> e = fg_pass(cb, s_fg.luma[k]);
        if (!e) return 0;
        [e setRenderPipelineState:s_fg.luma_pso];
        [e setFragmentTexture:k ? prev : cur atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
    }
    id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
    [bl generateMipmapsForTexture:s_fg.luma[0]];
    [bl generateMipmapsForTexture:s_fg.luma[1]];
    [bl fillBuffer:gb range:NSMakeRange(0, 64) value:0];
    [bl endEncoding];

    /* What another vector has to win by: 0.02 of luma per texel for a block
     * (5 of 255 -- above the noise of sampling between pixels, far under a
     * face against the scene behind it), 0.06 per colour channel over 3x3. */
    for (int L = 3; L >= 0; L--) {
        struct { float full[2]; float lod, pen, bad[4]; int wide, parent, count, pad; } prm;
        prm.full[0] = (float)w; prm.full[1] = (float)h;
        prm.lod = (float)L; prm.pen = 64.0f * 0.02f;
        for (int k = 0; k < 4; k++) prm.bad[k] = kFgBad[k];
        prm.wide = L == 3; prm.parent = L < 3; prm.count = L == 0; prm.pad = 0;
        id<MTLComputeCommandEncoder> c = [cb computeCommandEncoder];
        if (!c) return 0;
        [c setComputePipelineState:s_fg.lv_k];
        [c setTexture:s_fg.luma[0] atIndex:0];
        [c setTexture:s_fg.luma[1] atIndex:1];
        [c setTexture:cam atIndex:2];
        [c setTexture:L < 3 ? s_fg.lv[L + 1] : s_fg.lv[L] atIndex:3];
        [c setTexture:s_fg.lv[L] atIndex:4];
        [c setSamplerState:s_eng_linear_sampler atIndex:0];
        [c setBytes:&prm length:sizeof prm atIndex:0];
        [c setBuffer:gb offset:0 atIndex:1];
        [c dispatchThreadgroups:MTLSizeMake([s_fg.lv[L] width], [s_fg.lv[L] height], 1)
          threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        if (L == 0) {
            const struct { float full[2], fast, fast_all; } st = { { (float)w, (float)h }, 32.0f * (float)h / 720.0f,
                                                                    s_fg.gate_fast_px * (float)h / 720.0f };
            [c setComputePipelineState:s_fg.stats_k];
            [c setTexture:s_fg.lv[0] atIndex:0];
            [c setTexture:cam atIndex:1];
            [c setBuffer:gb offset:0 atIndex:0];
            [c setBytes:&st length:sizeof st atIndex:1];
            [c dispatchThreadgroups:MTLSizeMake(([s_fg.lv[0] width] + 7) / 8, ([s_fg.lv[0] height] + 7) / 8, 1)
              threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        }
        [c endEncoding];
    }
    const struct { float pen, pad0, pad1, pad2; } px = { 9.0f * 3.0f * 0.02f, 0, 0, 0 };
    id<MTLRenderCommandEncoder> e = fg_pass(cb, out);
    if (!e) return 0;
    [e setRenderPipelineState:s_fg.me_px_pso];
    [e setFragmentTexture:cur atIndex:0];
    [e setFragmentTexture:prev atIndex:1];
    [e setFragmentTexture:cam atIndex:2];
    [e setFragmentTexture:s_fg.lv[0] atIndex:3];
    [e setFragmentSamplerState:s_eng_linear_sampler atIndex:0];
    [e setFragmentBytes:&px length:sizeof px atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    s_fg.gate_ok = 1;
    return 1;
}

/* The motion handed to the interpolator for `prev` -> `cur`: the camera's
 * through `reproj`, then measured (PS3_FG_ME). Returns the texture to use. */
static id<MTLTexture> fg_motion(id<MTLCommandBuffer> cb, id<MTLTexture> depth, const float* reproj,
                                id<MTLTexture> cur, id<MTLTexture> prev, id<MTLTexture> out)
{
    const MTLTextureUsage use = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    s_fg.gate_ok = 0;
    s_fg.mv_cam = fg_tex(s_fg.mv_cam, MTLPixelFormatRG16Float, [depth width], [depth height], use);
    if (!s_fg.mv_cam || !fg_encode_mv(cb, depth, reproj, s_fg.mv_cam)) return nil;
    return fg_encode_me(cb, cur, prev, s_fg.mv_cam, out) ? out : s_fg.mv_cam;
}

/* Interpolator `slot` for these sizes and formats, or nil (and frame
 * generation is off for good). */
static id fg_interpolator(int slot, id<MTLTexture> color, id<MTLTexture> depth, int ui) API_AVAILABLE(macos(26.0), ios(26.0))
{
    id<MTLFXFrameInterpolator> fi = (id<MTLFXFrameInterpolator>)s_fg.fi[slot];
    if (fi && [fi outputWidth] == [color width] && [fi outputHeight] == [color height] &&
        [fi inputWidth] == [depth width] && [fi inputHeight] == [depth height] &&
        [fi colorTextureFormat] == [color pixelFormat] && [fi depthTextureFormat] == [depth pixelFormat] &&
        s_fg.fi_ui[slot] == ui)
        return fi;
    s_fg.fi[slot] = nil; s_fg.calls[slot] = 0;
    if (![MTLFXFrameInterpolatorDescriptor supportsDevice:s_dev]) { fg_fail("not supported on this GPU"); return nil; }
    MTLFXFrameInterpolatorDescriptor* d = [MTLFXFrameInterpolatorDescriptor new];
    d.inputWidth   = [depth width];  d.inputHeight  = [depth height];
    d.outputWidth  = [color width];  d.outputHeight = [color height];
    d.colorTextureFormat  = [color pixelFormat];
    d.outputTextureFormat = [color pixelFormat];
    d.depthTextureFormat  = [depth pixelFormat];
    d.motionTextureFormat = MTLPixelFormatRG16Float;
    if (ui) d.uiTextureFormat = [color pixelFormat];
    d.scaler = nil;                 /* no temporal scaler: colour is at the output size */
    fi = [d newFrameInterpolatorWithDevice:s_dev];
    if (!fi) { fg_fail("could not create the interpolator"); return nil; }
    if (([color usage] & [fi colorTextureUsage]) != [fi colorTextureUsage] ||
        ([depth usage] & [fi depthTextureUsage]) != [fi depthTextureUsage]) {
        fg_fail("the colour or depth copy's usage does not allow it"); return nil; }
    s_fg.fi[slot] = fi; s_fg.fi_ui[slot] = ui;
    if (!s_fg.said++)
        fprintf(stderr, "[RSX metal] PS3_FRAMEGEN: MetalFX frame interpolation %lux%lu (depth and motion %lux%lu)\n",
                (unsigned long)[color width], (unsigned long)[color height],
                (unsigned long)[depth width], (unsigned long)[depth height]);
    return fi;
}

/* One interpolation into `out`: the frame between `prev` and `cur`. */
static int fg_encode_interp(id<MTLCommandBuffer> cb, int slot, const FgFrame* j, id<MTLTexture> prev,
                            id<MTLTexture> cur, id<MTLTexture> mv, id<MTLTexture> ui, int reset,
                            float dt, id<MTLTexture> out) API_AVAILABLE(macos(26.0), ios(26.0))
{
    id<MTLFXFrameInterpolator> fi = (id<MTLFXFrameInterpolator>)fg_interpolator(slot, cur, j->depth, ui != nil);
    if (!fi) return 0;
    fi.colorTexture     = cur;
    fi.prevColorTexture = prev;
    fi.depthTexture     = j->depth;
    fi.motionTexture    = mv;
    fi.outputTexture    = out;
    fi.uiTexture        = ui;
    fi.uiTextureComposited = ui != nil;
    fi.motionVectorScaleX = (float)[mv width];      /* the texture holds UV differences */
    fi.motionVectorScaleY = (float)[mv height];
    fi.jitterOffsetX = 0.0f; fi.jitterOffsetY = 0.0f;
    fi.depthReversed = NO;                          /* 1 is far */
    fi.nearPlane = j->near_; fi.farPlane = j->far_;
    fi.fieldOfView = j->fovy; fi.aspectRatio = j->aspect;
    fi.deltaTime = dt;
    fi.shouldResetHistory = reset ? YES : NO;
    [fi encodeToCommandBuffer:cb];
    if (reset) s_fg.calls[slot] = 0;
    s_fg.calls[slot]++;
    return 1;
}
#endif /* FG_HAVE */

/* The live path: encode this frame's interpolation after its records.
 * Returns the picture to show before the frame (the guest surface's size and
 * format, HUD included), or nil when there is none this time. */
static id<MTLTexture> fg_encode(id<MTLCommandBuffer> cb, FgFrame* j, id<MTLTexture> fin)
{
#if FG_HAVE
    if (!j || s_fg.failed) return nil;
    if (@available(macOS 26.0, iOS 26.0, *)) {
        const NSUInteger w = [j->scene width], h = [j->scene height];
        const MTLPixelFormat fmt = [j->scene pixelFormat];
        if ([fin width] != w || [fin height] != h || [fin pixelFormat] != fmt) {
            static int said;
            if (!said++)
                fprintf(stderr, "[rsx framegen] the 3D copy is %lux%lu format %lu, the finished frame %lux%lu format %lu:"
                                " not interpolated\n", (unsigned long)w, (unsigned long)h, (unsigned long)fmt,
                        (unsigned long)[fin width], (unsigned long)[fin height], (unsigned long)[fin pixelFormat]);
            fg_why(3);
            return nil;
        }
        s_fg.mv = fg_tex(s_fg.mv, MTLPixelFormatRG16Float, [j->depth width], [j->depth height],
                         MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        s_fg.out = fg_tex(s_fg.out, fmt, w, h, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        if (!s_fg.mv || !s_fg.out) { fg_fail("no memory for its targets"); return nil; }
        s_fg.frames++;
        if (!j->have_prev) { fg_why(4); return nil; }   /* nothing to interpolate from */
        id<MTLTexture> mv = fg_motion(cb, j->depth, j->reproj, j->scene, j->prev, s_fg.mv);
        if (!mv) { fg_fail("the motion pass failed"); return nil; }
        const int ui = s_fg.ui_metalfx && j->has_hud;
        if (!fg_encode_interp(cb, 0, j, j->prev, j->scene, mv, ui ? fin : nil, j->run <= 2,
                              j->dt, s_fg.out))
            return nil;
        s_fg.interpolated++;
        if (s_fg.gate_ok) {
            /* measured motion: the gate (and the HUD) in one pass */
            if (!s_fg.pick_pso || s_fg.pick_fmt != fmt) {
                s_fg.pick_pso = fg_pso(@"fg_pick_fs", fmt); s_fg.pick_fmt = fmt;
                if (!s_fg.pick_pso) { fg_fail("the gate pass failed"); return nil; }
            }
            const u32 thr = s_fg.gate_pct > 0.0f ? (u32)ceilf(s_fg.gate_pct * 0.01f * (float)s_fg.gate_blocks) : 0u;
            const u32 thr_a = s_fg.gate_area > 0.0f
                            ? (u32)ceilf(s_fg.gate_area * 0.01f * (float)[j->scene width] * (float)[j->scene height]) : 0u;
            const u32 thr_f = s_fg.gate_fast > 0.0f ? (u32)ceilf(s_fg.gate_fast * 0.01f * (float)s_fg.gate_blocks) : 0u;
            const u32 ia = s_fg.gate_all ? 4u : 6u, iff = s_fg.gate_all ? 5u : 7u;
            const u32 g[8] = { thr, (u32)s_fg.gate_lv, (u32)(j->has_hud && !ui), thr_a, thr_f, ia, iff, 0 };
            id<MTLBuffer> gb = s_fg.gate[s_fg.gate_i];
            s_fg.hud_out = fg_tex(s_fg.hud_out, fmt, w, h, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
            id<MTLRenderCommandEncoder> e = s_fg.hud_out ? fg_pass(cb, s_fg.hud_out) : nil;
            if (!e) return nil;
            [e setRenderPipelineState:s_fg.pick_pso];
            [e setFragmentTexture:s_fg.out atIndex:0];
            [e setFragmentTexture:j->scene atIndex:1];
            [e setFragmentTexture:fin atIndex:2];
            [e setFragmentBuffer:gb offset:0 atIndex:0];
            [e setFragmentBytes:g length:sizeof g atIndex:1];
            const float lc[4] = { s_fg.local_lo, s_fg.local_hi, 0.0f, 0.0f };
            [e setFragmentTexture:s_fg.lv[0] atIndex:3];
            [e setFragmentSamplerState:s_eng_linear_sampler atIndex:0];
            [e setFragmentBytes:lc length:sizeof lc atIndex:2];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e endEncoding];
            if (thr || thr_a || thr_f) {
                const int lv = s_fg.gate_lv;
                [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
                    (void)done;
                    const u32* c = (const u32*)[gb contents];
                    const int r = thr && c[lv] >= thr, a = thr_a && c[ia] >= thr_a, f = thr_f && c[iff] >= thr_f;
                    if (r || a || f) __atomic_add_fetch(&s_fg.held, 1u, __ATOMIC_RELAXED);
                    if (f) __atomic_add_fetch(&s_fg.held_f, 1u, __ATOMIC_RELAXED);
                    if (r) __atomic_add_fetch(&s_fg.held_r, 1u, __ATOMIC_RELAXED);
                    if (a) __atomic_add_fetch(&s_fg.held_a, 1u, __ATOMIC_RELAXED);
                }];
            }
            return s_fg.hud_out;
        }
        if (!j->has_hud || ui) return s_fg.out;
        if (!s_fg.hud_pso || s_fg.hud_fmt != fmt) {
            s_fg.hud_pso = fg_pso(@"fg_hud_fs", fmt); s_fg.hud_fmt = fmt;
            if (!s_fg.hud_pso) { fg_fail("the HUD pass failed"); return nil; }
        }
        s_fg.hud_out = fg_tex(s_fg.hud_out, fmt, w, h, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        id<MTLRenderCommandEncoder> e = s_fg.hud_out ? fg_pass(cb, s_fg.hud_out) : nil;
        if (!e) return s_fg.out;
        [e setRenderPipelineState:s_fg.hud_pso];
        [e setFragmentTexture:s_fg.out atIndex:0];
        [e setFragmentTexture:j->scene atIndex:1];
        [e setFragmentTexture:fin atIndex:2];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        return s_fg.hud_out;
    }
    fg_fail("needs macOS 26 / iOS 26");
    return nil;
#else
    (void)cb; (void)j; (void)fin;
    fg_fail("built without MetalFX");
    return nil;
#endif
}

/* ---- the pacer: the real frame, half an interval after the interpolated one */

static struct {
    pthread_mutex_t mu;
    pthread_cond_t  cv, done;
    int started, pending, flush;
    id<MTLTexture> tex;
    u64 at_ns;
    u32 shown, flushed;
} s_fgp = { .mu = PTHREAD_MUTEX_INITIALIZER, .cv = PTHREAD_COND_INITIALIZER, .done = PTHREAD_COND_INITIALIZER };

#if FG_HAVE
static void* fg_pacer_main(void* arg)
{
    (void)arg;
    pthread_setname_np("ps3recomp.framegen.pacer");
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    pthread_mutex_lock(&s_fgp.mu);
    for (;;) {
        while (!s_fgp.pending) pthread_cond_wait(&s_fgp.cv, &s_fgp.mu);
        while (!s_fgp.flush) {
            const u64 now = eng_pt_now();
            if (now >= s_fgp.at_ns) break;
            const u64 left = s_fgp.at_ns - now;
            struct timespec ts = { (time_t)(left / 1000000000ull), (long)(left % 1000000000ull) };
            pthread_cond_timedwait_relative_np(&s_fgp.cv, &s_fgp.mu, &ts);
        }
        id<MTLTexture> tex = s_fgp.tex;
        if (s_fgp.flush) s_fgp.flushed++;
        pthread_mutex_unlock(&s_fgp.mu);
        @autoreleasepool {
            CAMetalLayer* layer = s_headless ? nil : s_layer;
            id<CAMetalDrawable> drawable = (layer && tex && s_fg.copy_pso) ? [layer nextDrawable] : nil;
            /* PS3_FRAMEGEN_HEADLESS_PACE: the offscreen target stands in for the drawable. */
            id<MTLTexture> dst = s_headless ? s_offscreen : [drawable texture];
            if (tex && s_fg.copy_pso && dst && [dst pixelFormat] == s_fg.copy_fmt) {
                id<MTLCommandBuffer> cb = [s_queue commandBuffer];
                id<MTLRenderCommandEncoder> e = fg_pass(cb, dst);
                if (e) {
                    [e setRenderPipelineState:s_fg.copy_pso];
                    [e setFragmentTexture:tex atIndex:0];
                    [e setFragmentSamplerState:s_eng_linear_sampler atIndex:0];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                    [e endEncoding];
                }
                /* no copy, no present: the drawable's contents are undefined
                 * (DontCare) and the interpolated picture stays up instead */
                if (drawable && e) eng_present_drawable(cb, drawable);
                [cb addCompletedHandler:^(id<MTLCommandBuffer> done) { present_health(done, PH_COPY); }];
                [cb commit];
            }
        }
        pthread_mutex_lock(&s_fgp.mu);
        s_fgp.shown++;
        s_fgp.pending = 0; s_fgp.flush = 0; s_fgp.tex = nil;
        pthread_cond_broadcast(&s_fgp.done);
    }
    return NULL;
}
#endif

/* A real frame still waiting for its time goes out now (the next frame is
 * here, or frame generation stopped). Called before a present takes a
 * drawable, so the two threads never hold the layer at once. */
static void fg_pacer_flush(void)
{
    if (!s_fgp.started) return;
    pthread_mutex_lock(&s_fgp.mu);
    if (s_fgp.pending) {
        s_fgp.flush = 1;
        pthread_cond_signal(&s_fgp.cv);
        while (s_fgp.pending) pthread_cond_wait(&s_fgp.done, &s_fgp.mu);
    }
    pthread_mutex_unlock(&s_fgp.mu);
}

/* The private target the real frame's present chain renders into (the
 * drawable's size and format). nil: no pacing possible, present as usual. */
static id<MTLTexture> fg_real_target(id<MTLTexture> drawable_tex)
{
#if FG_HAVE
    const MTLPixelFormat fmt = [drawable_tex pixelFormat];
    if (!s_fg.copy_pso || s_fg.copy_fmt != fmt) {
        fg_pacer_flush();
        s_fg.copy_pso = fg_pso(@"fg_copy_fs", fmt); s_fg.copy_fmt = fmt;
        if (!s_fg.copy_pso) { fg_fail("the copy pass failed"); return nil; }
    }
    const u32 k = s_fg.real_n++ % 3u;
    s_fg.real[k] = fg_tex(s_fg.real[k], fmt, [drawable_tex width], [drawable_tex height],
                          MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    return s_fg.real[k];
#else
    (void)drawable_tex;
    return nil;
#endif
}

/* After the frame's command buffer is committed: show `tex` in `after_s`. */
static void fg_pacer_schedule(id<MTLTexture> tex, float after_s)
{
#if FG_HAVE
    if (!s_fgp.started) {
        pthread_t th;
        pthread_attr_t at;
        pthread_attr_init(&at);
        pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED);
        if (pthread_create(&th, &at, fg_pacer_main, NULL) != 0) { fg_fail("no pacer thread"); return; }
        s_fgp.started = 1;
    }
    pthread_mutex_lock(&s_fgp.mu);
    s_fgp.tex = tex;
    s_fgp.at_ns = eng_pt_now() + (u64)((double)after_s * 1e9);
    s_fgp.pending = 1; s_fgp.flush = 0;
    pthread_cond_signal(&s_fgp.cv);
    pthread_mutex_unlock(&s_fgp.mu);
#else
    (void)tex; (void)after_s;
#endif
}

/* PS3RECOMP_ENG_FPSLOG: what frame generation did, per 10 s. */
static void fg_report(void)
{
    static int on = -1;
    if (on < 0) on = getenv("PS3RECOMP_ENG_FPSLOG") ? 1 : 0;
    if (!on || !s_fg.frames) return;
    const u64 now = eng_pt_now();
    if (!s_fg.stat_ns) s_fg.stat_ns = now;
    if (now - s_fg.stat_ns < 10000000000ull) return;
    pthread_mutex_lock(&s_fgp.mu);
    const u32 shown = s_fgp.shown, flushed = s_fgp.flushed;
    s_fgp.shown = s_fgp.flushed = 0;
    pthread_mutex_unlock(&s_fgp.mu);
    const u32 held = __atomic_exchange_n(&s_fg.held, 0u, __ATOMIC_RELAXED);
    const u32 hr = __atomic_exchange_n(&s_fg.held_r, 0u, __ATOMIC_RELAXED);
    const u32 ha = __atomic_exchange_n(&s_fg.held_a, 0u, __ATOMIC_RELAXED);
    const u32 hf = __atomic_exchange_n(&s_fg.held_f, 0u, __ATOMIC_RELAXED);
    fprintf(stderr, "[rsx framegen] %u frames with a camera, %u interpolated (%u of them shown as the real frame:"
            " %u unexplained, %u uncovered, %u fast); %u real frames paced (%u early: the next frame came first)\n",
            s_fg.frames, s_fg.interpolated, held, hr, ha, hf, shown, flushed);
    s_fg.frames = s_fg.interpolated = 0; s_fg.stat_ns = now;
}

/* ---- PS3_FRAMEGEN_TEST ---------------------------------------------------- */

static void eng_readback_body(id<MTLTexture> t, u32 x, u32 y, u32 w, u32 h, void* out, u32 out_pitch);

static void fg_test_dump(const char* dir, u32 k, const char* name, id<MTLTexture> t, u32 bpp)
{
    const u32 w = (u32)[t width], h = (u32)[t height];
    void* px = malloc((size_t)w * h * bpp);
    if (!px) return;
    eng_readback_body(t, 0, 0, w, h, px, w * bpp);
    char path[1024];
    snprintf(path, sizeof path, "%s/t%03u_%s_%ux%u.raw", dir, k, name, w, h);
    FILE* f = fopen(path, "wb");
    if (f) { fwrite(px, 1, (size_t)w * h * bpp, f); fclose(f); }
    free(px);
}

/* After the present was committed (RSX thread, headless). Frames 1, 3, 5...
 * of a run are the stream the test interpolator sees; the even ones are the
 * truth it is compared with. */
/* PS3_FG_LIVEDUMP=<dir> (headless, diagnostic): every PS3_FG_LIVEDUMP_EVERY-th
 * frame (default 15) the live path's own work -- the two real frames, the
 * interpolated picture before the gate, the motion -- with the gate's counts
 * in L<k>_meta.txt; at most PS3_FG_LIVEDUMP_MAX (default 40). For frames
 * rendered at the phone's rate (PS3_FPS_LOCK=30), where there is no real
 * middle frame to compare with. Read by tools/framegen_live.py. */
static void fg_live_dump(FgFrame* j)
{
    static const char* dir = (const char*)-1;
    static u32 every, max_n, n, k;
    static long at;
    if (dir == (const char*)-1) {
        dir = getenv("PS3_FG_LIVEDUMP"); if (dir && !*dir) dir = NULL;
        const char* a = getenv("PS3_FG_LIVEDUMP_AT"); at = a ? atol(a) : 0;   /* unix time to start at */
        const char* e = getenv("PS3_FG_LIVEDUMP_EVERY"); every = e && atoi(e) > 0 ? (u32)atoi(e) : 15u;
        e = getenv("PS3_FG_LIVEDUMP_MAX"); max_n = e && atoi(e) > 0 ? (u32)atoi(e) : 40u;
    }
    if (!dir || !j || !j->have_prev || !s_fg.gate_ok || !s_fg.out || k >= max_n) return;
    if (at && time(NULL) < at) return;
    if (++n % every) return;
    id<MTLCommandBuffer> cb = [s_queue commandBuffer];
    [cb commit];
    [cb waitUntilCompleted];
    u32 c[16];
    memcpy(c, [s_fg.gate[s_fg.gate_i] contents], sizeof c);
    fg_test_dump(dir, k, "prev", j->prev, 4);
    if (s_fg.mv_cam) fg_test_dump(dir, k, "mvc", s_fg.mv_cam, 4);
    fg_test_dump(dir, k, "cur", j->scene, 4);
    fg_test_dump(dir, k, "interp", s_fg.out, 4);
    if (s_fg.hud_out) fg_test_dump(dir, k, "shown", s_fg.hud_out, 4);
    fg_test_dump(dir, k, "mv", s_fg.mv, 4);
    char path[1024];
    snprintf(path, sizeof path, "%s/L%03u_meta.txt", dir, k);
    FILE* f = fopen(path, "w");
    if (f) {
        const MTLPixelFormat fmt = [j->scene pixelFormat];
        fprintf(f, "gate %u %u %u %u of %u area %u fast %u rarea %u rfast %u\nbgra %d\ndt %g\ntime %ld\n", c[0], c[1], c[2], c[3],
                s_fg.gate_blocks, c[4], c[5], c[6], c[7], (fmt == MTLPixelFormatBGRA8Unorm || fmt == MTLPixelFormatBGRA8Unorm_sRGB) ? 1 : 0,
                j->dt, (long)time(NULL));
        fclose(f);
    }
    /* the files are named t<k>_<name>: rename to L<k>_ so the two dumps can share a folder */
    const char* names[] = { "prev", "cur", "interp", "mv", "mvc", "shown" };
    for (int i = 0; i < 6; i++) {
        char a[1024], b[1024];
        const NSUInteger w = [j->scene width], h = [j->scene height];
        snprintf(a, sizeof a, "%s/t%03u_%s_%lux%lu.raw", dir, k, names[i], (unsigned long)w, (unsigned long)h);
        snprintf(b, sizeof b, "%s/L%03u_%s_%lux%lu.raw", dir, k, names[i], (unsigned long)w, (unsigned long)h);
        rename(a, b);
    }
    k++;
}

static void fg_test_step(FgFrame* j, id<MTLTexture> fin)
{
#if FG_HAVE
    fg_live_dump(j);
    const char* dir = fg_test_dir();
    if (!dir || !j || s_fg.failed) return;
    if (@available(macOS 26.0, iOS 26.0, *)) {
        static id<MTLTexture> mv2, mv0, out, out0, mv2m, outc;
        static u32 triples, dumps, every, max_dumps, stream;
        static long at;
        static double gpu_ms; static u32 gpu_n;
        if (!every) {
            const char* e = getenv("PS3_FRAMEGEN_TEST_EVERY"); every = e && atoi(e) > 0 ? (u32)atoi(e) : 20u;
            e = getenv("PS3_FRAMEGEN_TEST_MAX"); max_dumps = e && atoi(e) > 0 ? (u32)atoi(e) : 30u;
            e = getenv("PS3_FRAMEGEN_TEST_AT"); at = e ? atol(e) : 0;
        }
        if (j->run < 3 || !(j->run & 1u)) { if (j->run < 3) stream = 0; return; }
        if (!j->have_prev2) { stream = 0; return; }
        const NSUInteger w = [j->scene width], h = [j->scene height];
        const MTLPixelFormat fmt = [j->scene pixelFormat];
        const MTLTextureUsage use = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        mv2  = fg_tex(mv2, MTLPixelFormatRG16Float, [j->depth width], [j->depth height], use);
        mv0  = fg_tex(mv0, MTLPixelFormatRG16Float, [j->depth width], [j->depth height], use);
        out  = fg_tex(out, fmt, w, h, use);
        out0 = fg_tex(out0, fmt, w, h, use);
        mv2m = fg_tex(mv2m, MTLPixelFormatRG16Float, [j->depth width], [j->depth height], use);
        outc = fg_tex(outc, fmt, w, h, use);
        if (!mv2 || !mv0 || !out || !out0 || !mv2m || !outc) return;
        eng_enc_join();
        const int reset = (stream == 0);
        id<MTLCommandBuffer> cb = [s_queue commandBuffer];
        /* the motion alone first, to time it and read its gate counts */
        id<MTLCommandBuffer> cbm = [s_queue commandBuffer];
        if (!fg_encode_mv(cbm, j->depth, j->reproj2, mv2)) return;
        id<MTLTexture> mvt = fg_encode_me(cbm, j->scene, j->prev2, mv2, mv2m) ? mv2m : mv2;
        [cbm commit];
        [cbm waitUntilCompleted];
        const double gme = ([cbm GPUEndTime] - [cbm GPUStartTime]) * 1e3;
        u32 gcnt[8] = { 0, 0, 0, 0, 0, 0, 0, 0 };
        if (mvt == mv2m) memcpy(gcnt, [s_fg.gate[s_fg.gate_i] contents], sizeof gcnt);
        static double me_ms; static u32 me_n;
        me_ms += gme; me_n++;
        if (me_n % 100u == 0) fprintf(stderr, "[framegen test] motion (camera + measured) %.2f ms GPU on average\n", me_ms / me_n);
        if (!fg_encode_interp(cb, 1, j, j->prev2, j->scene, mvt, nil, reset, j->dt * 2.0f, out)) return;
        if (mvt != mv2 && !fg_encode_interp(cb, 3, j, j->prev2, j->scene, mv2, nil, reset, j->dt * 2.0f, outc)) return;
        [cb commit];
        [cb waitUntilCompleted];
        const double g1 = ([cb GPUEndTime] - [cb GPUStartTime]) * 1e3;
        id<MTLCommandBuffer> cb0 = [s_queue commandBuffer];
        if (!fg_encode_mv(cb0, j->depth, NULL, mv0) ||
            !fg_encode_interp(cb0, 2, j, j->prev2, j->scene, mv0, nil, reset, j->dt * 2.0f, out0)) return;
        [cb0 commit];
        [cb0 waitUntilCompleted];
        stream++;
        if (stream > 3) { gpu_ms += g1; gpu_n++; }
        triples++;
        if (gpu_n && triples % 100u == 0)
            fprintf(stderr, "[framegen test] %u triples; motion pass + interpolation %.2f ms GPU on average\n",
                    triples, gpu_ms / gpu_n);
        /* The interpolator's first two frames after a reset come out as the
         * current frame: only a settled stream is worth dumping. */
        if (stream <= 3 || dumps >= max_dumps || (triples % every) != 0) return;
        if (at && time(NULL) < at) return;
        const u32 k = dumps++;
        fg_test_dump(dir, k, "c0", j->prev2, 4);
        fg_test_dump(dir, k, "c1", j->prev, 4);
        fg_test_dump(dir, k, "c2", j->scene, 4);
        fg_test_dump(dir, k, "interp", out, 4);
        fg_test_dump(dir, k, "interp0", out0, 4);
        if (mvt != mv2) { fg_test_dump(dir, k, "interpc", outc, 4); fg_test_dump(dir, k, "mvc", mv2, 4); }
        fg_test_dump(dir, k, "mv", mvt, 4);
        fg_test_dump(dir, k, "depth", j->depth, 4);
        /* The live path's own work for this frame: the picture shown before
         * it (between N+1 and N+2, HUD put back) and the finished frame. */
        if (j->have_prev && s_fg.out && fin) {
            fg_test_dump(dir, k, "live", (j->has_hud && !s_fg.ui_metalfx && s_fg.hud_out) ? s_fg.hud_out : s_fg.out, 4);
            fg_test_dump(dir, k, "final", fin, 4);
        }
        char path[1024];
        snprintf(path, sizeof path, "%s/t%03u_meta.txt", dir, k);
        FILE* f = fopen(path, "w");
        if (f) {
            fprintf(f, "gate %u %u %u %u of %u area %u fast %u\nme_ms %.3f\n", gcnt[0], gcnt[1], gcnt[2], gcnt[3],
                    s_fg.gate_blocks, gcnt[4], gcnt[5], gme);
            fprintf(f, "time %ld\nrun %u\ngpu_ms %.3f\nbgra %d\nnear %g\nfar %g\nfovy %g\ndt %g\nhas_hud %d\nreproj2",
                    (long)time(NULL), j->run, g1,
                    (fmt == MTLPixelFormatBGRA8Unorm || fmt == MTLPixelFormatBGRA8Unorm_sRGB) ? 1 : 0,
                    j->near_, j->far_, j->fovy, j->dt, j->has_hud);
            for (int i = 0; i < 16; i++) fprintf(f, " %.9g", j->reproj2[i]);
            fprintf(f, "\nreproj");
            for (int i = 0; i < 16; i++) fprintf(f, " %.9g", j->reproj[i]);
            fprintf(f, "\nm");
            for (int i = 0; i < 16; i++) fprintf(f, " %.9g", j->m[i]);
            fprintf(f, "\neye_step %.6f %.6f %.6f\neye_step2 %.6f %.6f %.6f\n", j->eye_step[0], j->eye_step[1],
                    j->eye_step[2], j->eye_step2[0], j->eye_step2[1], j->eye_step2[2]);
            fclose(f);
        }
        fprintf(stderr, "[framegen test] dumped triple %u (run frame %u, %.2f ms GPU) to %s\n", k, j->run, g1, dir);
    }
#else
    (void)j; (void)fin;
#endif
}
