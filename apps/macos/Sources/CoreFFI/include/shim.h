#ifndef FUYA_SHIM_H
#define FUYA_SHIM_H

#include "fuyacore.h"

#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
// Expose the SDK's immutable option key without importing a mutable global
// or hard-coding the value of Apple's key in the Swift 6 accessibility layer.
CFStringRef _Nonnull fuya_ax_prompt_option(void) CF_RETURNS_NOT_RETAINED;
CFStringRef _Nullable fuya_ax_target_option(void) CF_RETURNS_NOT_RETAINED;
CFStringRef _Nullable fuya_ax_all_apps(void) CF_RETURNS_NOT_RETAINED;
#endif

#endif /* FUYA_SHIM_H */
