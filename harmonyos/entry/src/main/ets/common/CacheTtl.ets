import { DataStore } from './DataStore';

/**
 * 缓存有效期（TTL）的唯一口径。
 *
 * 为什么需要这一层：改前每个接口各写一套「要不要联网」的判断，且大多是
 * 「缓存非空就永不刷新」（学业/培养方案/教务通知）或「当天拉过就不再拉」（课表）。
 * 结果同一份数据在不同入口有不同新鲜度，用户看到的是「这页是新数据、那页是上周的」。
 *
 * 语义边界（很重要，别越界）：
 *   - TTL 只决定**要不要发请求**，不决定**要不要丢缓存**。
 *   - 请求失败时回退旧缓存的现有语义完全不变（有缓存就显示，只是提示可能过期）。
 *   - 用户显式下拉刷新 / force=true 时一律无视 TTL 直接联网。
 *
 * 时间戳来源：`DataStore.cacheStamp(key)` —— 即 cacheJSON 写入时落的分键时间戳。
 * 不走文件 mtime：大值缓存走 kv_big 文件，但小值在 Preferences 里没有 mtime 可用。
 */
export class CacheTtl {
  /** 常规数据：课表 / 考试 / 通知公告 / 校历 / 一卡通 / 图书馆 */
  static readonly NORMAL_MS: number = 10 * 60 * 1000;
  /**
   * 重数据：学业成绩 / 培养方案进度 / 学期档案。
   * 一次拉取要解析上百 KB 体检单页面，教务侧一学期变动个位数次，没必要 10 分钟一问。
   */
  static readonly HEAVY_MS: number = 30 * 60 * 1000;

  /**
   * 缓存年龄（毫秒）。无时间戳返回 `Number.MAX_SAFE_INTEGER`（等价「极旧」）。
   * 时间戳异常（NaN / 负值 / 未来时间）一律按「极旧」处理：宁可多请求一次，
   * 也不要因为设备时钟回拨把缓存当成永远新鲜。
   */
  static ageOf(key: string): number {
    const stamp: string = DataStore.cacheStamp(key);
    if (stamp.length === 0) {
      return Number.MAX_SAFE_INTEGER;
    }
    const t: number = Number.parseInt(stamp, 10);
    if (Number.isNaN(t) || t <= 0) {
      return Number.MAX_SAFE_INTEGER;
    }
    const age: number = Date.now() - t;
    if (age < 0) {
      return Number.MAX_SAFE_INTEGER;
    }
    return age;
  }

  /** 是否仍在有效期内 */
  static isFresh(key: string, ttlMs: number): boolean {
    return CacheTtl.ageOf(key) < ttlMs;
  }

  /** 常规数据是否新鲜 */
  static isFreshNormal(key: string): boolean {
    return CacheTtl.isFresh(key, CacheTtl.NORMAL_MS);
  }

  /** 重数据是否新鲜 */
  static isFreshHeavy(key: string): boolean {
    return CacheTtl.isFresh(key, CacheTtl.HEAVY_MS);
  }

  /** 给 UI 文案用：10 / 30 */
  static minutesOf(ms: number): number {
    return Math.round(ms / 60000);
  }
}
