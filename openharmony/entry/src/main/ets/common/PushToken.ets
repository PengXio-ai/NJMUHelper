/**
 * Push Token 取号壳 —— **开源鸿蒙版空实现**。
 *
 * 华为版（app/harmonyos/ets/common/PushToken.ets）走 `@kit.PushKit` 取 token，
 * 仅供 AGC「实况窗调测设备管理」按 token 加白。OpenHarmony SDK 没有 PushKit，
 * 开鸿设备也没有对应服务，因此这里保持同名同接口、直接返回空串。
 *
 * ⚠ 本文件是 OH 专属：`tools/sync-oh.py` 的 KEEP_AS_IS 里登记着，
 *   同步华为版源码时不会被覆盖，删掉会导致 EntryAbility 编译失败。
 */
export class PushToken {
  /** 当前进程内已取到的 token —— 开鸿版恒为空串 */
  static current(): string {
    return '';
  }

  /** 幂等取号 —— 开鸿版无事可做，保持空实现让调用点原样保留 */
  static ensure(): void {
  }
}
