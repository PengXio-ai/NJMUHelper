/**
 * 网络状态与「数据新鲜度」—— 离线提示的判定口径 **只在这里**。
 *
 * ── 为什么必须区分两种"离线"（2026-11-07）──
 * 改前全应用只有一个 `sessionExpired` 判据，而它的语义是「教务把请求重定向到统一身份认证」。
 * 于是：
 *   · **真断网**（飞行模式 / 地铁 / 校园网认证掉线）时，`connection` 请求直接抛错，
 *     根本走不到"看到登录页"这一步 ⇒ `sessionExpired` 恒为 false ⇒ 首页**没有任何提示**，
 *     用户看到的是"数据一直在转圈 / 空白"，以为应用坏了；
 *   · 反过来，只有 `sessionExpired` 时又会被误读成"你没网"，用户跑去检查 WiFi。
 * 两种场景的**可行动作完全不同**（一个是等网络，一个是重登），提示也必须分开。
 *
 * ── 谁维护 `AppStorage('netOnline')` ──
 * `EntryAbility`（只有那里持有 `connection.NetConnection` 与它的生命周期）。
 * 本类**不注册监听**：多注册一个 NetConnection 就多一份 IPC 与反注册责任，
 * 而且两个监听器对同一事件的到达顺序无法保证（会闪一下错误状态）。
 */
import { DataStore } from './DataStore';
import { T } from './I18n';

export class NetState {
  /** AppStorage 键：当前是否可用网络（缺省 true，避免首帧闪"离线"） */
  static readonly KEY_ONLINE: string = 'netOnline';

  /** 读取当前网络状态（后台进程没有 AppStorage 时按"有网"处理，避免误判） */
  static online(): boolean {
    try {
      const v: boolean | undefined = AppStorage.get<boolean>(NetState.KEY_ONLINE);
      return v === undefined ? true : v;
    } catch (e) {
      return true;
    }
  }

  /** 写网络状态（只由 EntryAbility 的网络监听调用） */
  static publish(online: boolean): void {
    try {
      if (AppStorage.get<boolean>(NetState.KEY_ONLINE) !== online) {
        AppStorage.setOrCreate<boolean>(NetState.KEY_ONLINE, online);
      }
    } catch (e) {
      // 非 UI 上下文：忽略
    }
  }

  /**
   * 本地缓存的"年纪"文案（用于降级展示：「数据更新于 12 分钟前」）。
   *
   * 取课表/考试/成绩三者里**最新**的那个时间戳：任何一个刚同步过，
   * 都说明会话链路是通的，不该显示成"很久没更新"。
   * 全部为空（从没成功拉过）返回空串，调用方据此不显示这一句。
   */
  static cacheAgeText(): string {
    const keys: string[] = [DataStore.KEY_COURSES, DataStore.KEY_EXAMS, DataStore.KEY_TERM_SCORES];
    return NetState.newestAgeText(keys);
  }

  /**
   * 一组缓存键里**最新**的落盘时间戳（毫秒）。全无有效戳返回 0。
   *
   * 为什么要"最新"而不是"某个指定键"：一页数据通常由多个接口拼出来
   * （学业页 = 成绩 + 总成绩 + 培养方案），任何一个刚同步过都说明链路是通的，
   * 取最旧的会把"刚更新过的页面"显示成"三天没更新"。
   */
  static newestStamp(keys: string[]): number {
    let newest: number = 0;
    for (let i: number = 0; i < keys.length; i++) {
      const t: number = Number.parseInt(DataStore.cacheStamp(keys[i]), 10);
      if (!Number.isNaN(t) && t > newest) {
        newest = t;
      }
    }
    return newest;
  }

  /** 一组缓存键的"年纪"文案（最近一次落盘距今）；从没同步过返回空串 */
  static newestAgeText(keys: string[]): string {
    const newest: number = NetState.newestStamp(keys);
    if (newest <= 0) {
      return '';
    }
    return NetState.ageLabel(Date.now() - newest);
  }

  /**
   * 这组数据是否**从未成功同步过**（本机没有有效缓存戳）。
   *
   * 它是"空态文案"的分水岭：离线 + 从没同步过 ⇒「本机还没有…，联网后自动获取」；
   * 离线 + 有历史戳 ⇒ 数据是真的空（本学期没排考试 / 没有欠费），保留原文案。
   * 只判 `online()` 而不判这个，会把"确实没有数据"也说成"离线所以没有"。
   */
  static neverSynced(keys: string[]): boolean {
    return NetState.newestStamp(keys) <= 0;
  }

  /**
   * 离线提示条的第二行：数据年龄 / 从没同步过。
   *
   * @param keys    该页依赖的缓存键（多个时取最新戳）
   * @param subject 数据名（已翻译），如 T('考试安排')
   */
  static cacheAgeDetail(keys: string[], subject: string): string {
    const age: string = NetState.newestAgeText(keys);
    if (age.length === 0) {
      return T('本机还没有成功同步过{0}', subject);
    }
    return T('数据更新于 {0}', age);
  }

  /**
   * 空态文案：离线且从没同步过时换成"离线专用"说法，其余情况原样返回。
   *
   * 改前所有页面的空态都是「本学期暂无考试安排」这类**在线语义**文案。完全离线、
   * 缓存又空的时候，用户看到的是"没有考试"这种确定性结论，而事实是"没拿到"。
   * 这两件事的可行动作完全不同（一个放心，一个去连网）。
   */
  static emptyText(fallback: string, keys: string[]): string {
    if (NetState.online() || !NetState.neverSynced(keys)) {
      return fallback;
    }
    return T('离线：本机还没有同步过这项数据，联网后会自动获取');
  }

  /** 毫秒差 → 人话（刚刚 / N 分钟前 / N 小时前 / N 天前） */
  static ageLabel(deltaMs: number): string {
    if (deltaMs < 0) {
      return '';
    }
    const min: number = Math.floor(deltaMs / 60000);
    if (min < 1) {
      return T('刚刚');
    }
    if (min < 60) {
      return T('{0} 分钟前', min);
    }
    const hour: number = Math.floor(min / 60);
    if (hour < 24) {
      return T('{0} 小时前', hour);
    }
    return T('{0} 天前', Math.floor(hour / 24));
  }
}
