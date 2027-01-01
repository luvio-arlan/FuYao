#include "shim.h"

/* SwiftPM 的 C target 需要一个编译单元；符号本体来自 Rust 静态库 libfuyaffi.a。 */
uint32_t fuya_abi_version_shim(void) { return FUYA_ABI_VERSION; }

#ifdef __APPLE__
#include <ApplicationServices/ApplicationServices.h>
#include <dlfcn.h>
CFStringRef fuya_ax_prompt_option(void) { return kAXTrustedCheckOptionPrompt; }
// These two public constants are absent from the macOS 26 SDK. Resolve the
// actual keys on newer systems. Unknown keys must never produce a broad check.
static CFStringRef ax_string(const char *name) {
    const CFStringRef *address = dlsym(RTLD_DEFAULT, name);
    return address ? *address : NULL;
}
CFStringRef fuya_ax_target_option(void) {
    return ax_string("kAXTrustedCheckOptionTargetBundleIdentifier");
}
CFStringRef fuya_ax_all_apps(void) {
    return ax_string("kAXTrustedCheckTargetAllApplications");
}
#endif
