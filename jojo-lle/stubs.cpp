/*
 * JoJo: Eyes of Heaven -- PRX loading hook.
 *
 * The firmware modules this title needs (liblv2, libsysmodule, libsre,
 * libspurs_jq, libatrac3plus) are lifted into lle/ and self-register from
 * constructors, so there is nothing to load by hand here.
 */
#include <cstdint>
extern "C" void ps3_load_prx_modules(void) {}
