/* Apple hosts: what the shared code asks of the Vulkan backend and its menu. */
#if defined(__APPLE__)
void   rsx_vk_log_lines(const char* e, unsigned en, const char* p, unsigned pn) { (void)e; (void)en; (void)p; (void)pn; }
double rsx_vk_playlog_t0(void) { return 0.0; }
int    rsx_vk_raw_ib_failed(void) { return 0; }
int    rsx_vk_shot_state(void) { return 0; }
int    vk_overlay_menu_open(void) { return 0; }
/* the walker / executor split (rsx_split.c) runs on Windows and Linux only */
volatile unsigned g_rsx_split_wmask, g_rsx_split_wend;
int g_rsx_wm_verify;
int rsx_split_wmask_on(void) { return 0; }
#else
typedef int rsx_apple_stubs_unused;
#endif
