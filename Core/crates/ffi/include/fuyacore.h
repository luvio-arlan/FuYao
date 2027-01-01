/* FuYao Core · 窄 C ABI（v1）
 * 与 Core/crates/ffi/src/lib.rs 导出符号一一对应。
 *
 * 约定：
 *  - 句柄由调用方持有；文本输出写入调用方缓冲区，返回所需字节数（含结尾 NUL）。
 *  - 缓冲区不足时不写入并返回所需长度；返回负值为错误码。
 *  - 传入指针可为 NULL、长度为 0 表示空输入（会被拒绝）。
 */
#ifndef FUYACORE_H
#define FUYACORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define FUYA_ABI_VERSION 10006

#define FUYA_OK 0
#define FUYA_ERR_INPUT (-1)
#define FUYA_ERR_EVENT (-2)
#define FUYA_ERR_HANDLE (-4)
#define FUYA_ERR_INTERNAL (-5)

typedef struct FuyacoreHandle FuyacoreHandle;

FuyacoreHandle *fuya_core_create(void);
void fuya_core_destroy(FuyacoreHandle *handle);

/* 写入 {"abi":10006,"protocol":1}，返回所需字节数（含 NUL）。 */
int32_t fuya_core_version(char *out, size_t cap);

/* Read-only one-axis center envelope. Positions in points, times in seconds.
 * 1..32 strictly ordered samples, at most 2 s history. early and late are
 * delays since the last sample. Only FUYA_OK gives a usable interval.
 * FUYA_ERR_EVENT indicates inconsistent assumptions or observations.
 * The range never authorizes input. No pointers retained. */
typedef struct { double at, low, high; } FuyaMotionSample;
typedef struct { double low, high; int32_t status; } FuyaMotionRange;
FuyaMotionRange fuya_motion_range(const FuyaMotionSample *samples, size_t count,
                                 double speed, double acceleration, double early, double late);

/* 提交一条 CoreEvent（JSON 信封 {"v":1,"body":{...}}）。成功返回 FUYA_OK。 */
int32_t fuya_core_submit_event(FuyacoreHandle *handle,
                               const char *event_ptr, size_t event_len,
                               char *err_out, size_t err_cap);

/* 便捷入口：NUL 结尾的 UTF-8 事件字符串。 */
int32_t fuya_core_submit_event_cstr(FuyacoreHandle *handle,
                                    const char *event_cstr,
                                    char *err_out, size_t err_cap);

/* 拉取自上次调用以来的全部命令（JSON 数组）。返回写入字节数或所需长度；负值为错误。 */
int32_t fuya_core_poll_commands(FuyacoreHandle *handle, char *out, size_t cap);

/* 导出快照（JSON）。返回值同 poll_commands。 */
int32_t fuya_core_snapshot(FuyacoreHandle *handle, char *out, size_t cap);

/* 从快照恢复；失败返回 NULL。已派发未核验的动作恢复后为 uncertain。 */
FuyacoreHandle *fuya_core_restore(const char *snap_ptr, size_t snap_len);

/* 最近一次错误信息；返回所需字节数（含 NUL）。 */
int32_t fuya_core_last_error(FuyacoreHandle *handle, char *out, size_t cap);

/* 无状态技能调用（中文快路、报价、待办）。输入 {"op":...}，返回 {"ok":...} 或 {"error":...}。
 * 返回值用 fuya_string_free 释放。 */
char *fuya_skill_call(const char *ptr, size_t len);
void fuya_string_free(char *s);

/* 工作簿接口。输入为借用的 UTF-8 JSON 请求与原始字节。返回值由调用方
 * 使用 fuya_sheet_free 整体释放一次，不要单独释放 json 或 bytes。 */
typedef struct FuyaSheetResult {
    char *json;
    uint8_t *bytes;
    size_t len;
} FuyaSheetResult;
/* 报价与待办。spec 为 quotes / todos 的 UTF-8 JSON，最大 32 MiB。
 * 返回与 fuya_skill_call 相同的视图，不含 file。export 为真时由 bytes
 * 直接返回文件。含错误在内，每次调用都须用 fuya_sheet_free 释放一次。 */
FuyaSheetResult fuya_report_call(const uint8_t *spec, size_t spec_len);
FuyaSheetResult fuya_sheet_call(const uint8_t *spec, size_t spec_len,
                                const uint8_t *book, size_t book_len,
                                const uint8_t *source, size_t source_len);
void fuya_sheet_free(FuyaSheetResult result);

/* 智能体：一次任务的对话、界面、代号表与学会的做法。只算不做：不联网、不碰文件、见不到密钥。
 * 句柄同一时刻只能由一个线程使用。返回值用 fuya_string_free 释放。 */
typedef struct FuyaAgentHandle FuyaAgentHandle;
FuyaAgentHandle *fuya_agent_create(void);
/* 复制一份，各用各的；话没说完时拿它先看界面、先起草请求。 */
FuyaAgentHandle *fuya_agent_fork(const FuyaAgentHandle *handle);
void fuya_agent_destroy(FuyaAgentHandle *handle);
/* {"op":...} 进，{"ok":...} 或 {"error":...} 出。 */
char *fuya_agent_call(FuyaAgentHandle *handle, const char *ptr, size_t len);
/* Optional in-process equivalent of {"op":"observe"} for large views.
 * FYO1 and FYO2 layouts in Docs/ENGINEERING.md. No pointer in the frame. Borrows the
 * bytes for this call only. JSON reply uses fuya_string_free as usual. */
char *fuya_agent_observe(FuyaAgentHandle *handle, const uint8_t *ptr, size_t len);
/* 网络收到的字节原样送入，任意切分均可；返回事件数组。 */
char *fuya_agent_feed(FuyaAgentHandle *handle, const char *ptr, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* FUYACORE_H */
