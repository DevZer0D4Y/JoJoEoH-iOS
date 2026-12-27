/* The SPU GET fast-path switch (runtime/spu/spu_dma.h) lives in the game module
 * side of the engine/module split; inFAMOUS 2's job-module sources carried its
 * weak definition, this title has none. Not an engine TU (no ps3_module_vars.h). */
int g_spu_get_wide = -1;
