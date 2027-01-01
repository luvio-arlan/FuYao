#include "shim.h"

/* SwiftPM 的 C target 需要一个编译单元；符号本体来自 Rust 静态库 libfuyaffi.a。 */
uint32_t fuya_abi_version_shim(void) { return FUYA_ABI_VERSION; }

#ifdef __APPLE__
#include <ApplicationServices/ApplicationServices.h>
CFStringRef fuya_ax_prompt_option(void) { return kAXTrustedCheckOptionPrompt; }
#endif
