/**
 * 通知与提醒设置（唯一读写入口）
 *
 * 约定：
 *  - 存 '1' / '0'，缺省时用 defaultOn 兜底（避免历史用户第一次进来全关）；
 *  - 总开关默认关（首次由用户主动开启，开启时才申请通知权限）；
 *  - 所有键均已加入 DataStore.BACKUP_KEYS（换机恢复不丢设置），
 *    唯独快照键 notify_snapshot 不参与备份（指纹是设备本地的，跨设备恢复会造成假新增）。
 */
import { DataStore } from './DataStore';
import { T } from './I18n';

export class NotifySettings {
  /** 提前提醒分钟数候选（用户还可自定义，见 LEAD_MIN ~ LEAD_MAX） */
  static readonly LEAD_OPTIONS: number[] = [10, 15, 30, 60];
  /** 实况窗收起延迟候选（分钟） */
  static readonly GRACE_OPTIONS: number[] = [5, 10, 15];
  /** 考试实况窗提前量候选（分钟）：别给 24h —— aliveTime 上限 28800 秒，卡会在夜里自己消失 */
  static readonly EXAM_LEAD_OPTIONS: number[] = [60, 120, 240];

  /**
   * 计划**搜索**窗口天数（固定 14，不再让用户选）。
   *
   * 与"按天建提醒"无关：系统里始终只维护**下一条**课的提醒，这个窗口只用来
   * 「往后找最近的一节课在哪天」。必须够长，否则国庆/寒假这类 7~9 天的空档里
   * 会算不出下一条课，把提醒全撤销掉。
   */
  static readonly PLAN_DAYS: number = 14;

  /**
   * 自定义提前量的合法区间（含端点）。
   * 上限 180 不是随便定的：`aliveTime` 硬上限 8 小时，而一节大课最多约 4 小时，
   * 提前量再大就会在课前把卡的时间轴撑爆，进度条整天停在 0%。
   */
  static readonly LEAD_MIN: number = 1;
  static readonly LEAD_MAX: number = 180;
  /** 自定义提前量非法时的回落值 */
  static readonly LEAD_DEFAULT: number = 30;

  private static on(key: string, defaultOn: boolean): boolean {
    const v: string = DataStore.get(key);
    if (v.length === 0) {
      return defaultOn;
    }
    return v === '1';
  }

  private static setOn(key: string, on: boolean): void {
    DataStore.put(key, on ? '1' : '0');
  }

  private static num(key: string, def: number, allow: number[]): number {
    const raw: string = DataStore.get(key);
    const n: number = Number.parseInt(raw, 10);
    if (isNaN(n) || allow.indexOf(n) < 0) {
      return def;
    }
    return n;
  }

  /** 归一化自定义提前量：非整数 / 越界一律回落默认值（**唯一校验入口**） */
  static normalizeLead(v: number): number {
    if (isNaN(v) || !isFinite(v)) {
      return NotifySettings.LEAD_DEFAULT;
    }
    const n: number = Math.round(v);
    if (n < NotifySettings.LEAD_MIN || n > NotifySettings.LEAD_MAX) {
      return NotifySettings.LEAD_DEFAULT;
    }
    return n;
  }

  // ── 开关 ──

  /** 总开关（默认关：用户主动开启后才申请通知权限并排程） */
  static master(): boolean {
    return NotifySettings.on(DataStore.KEY_NOTIFY_MASTER, false);
  }

  static setMaster(on: boolean): void {
    NotifySettings.setOn(DataStore.KEY_NOTIFY_MASTER, on);
  }

  /** 课前提醒（代理提醒） */
  static classReminder(): boolean {
    return NotifySettings.on(DataStore.KEY_NOTIFY_CLASS, true);
  }

  static setClassReminder(on: boolean): void {
    NotifySettings.setOn(DataStore.KEY_NOTIFY_CLASS, on);
  }

  /** 实况窗 */
  static liveView(): boolean {
    return NotifySettings.on(DataStore.KEY_NOTIFY_LIVE, true);
  }

  static setLiveView(on: boolean): void {
    NotifySettings.setOn(DataStore.KEY_NOTIFY_LIVE, on);
  }

  /** 新成绩通知 */
  static score(): boolean {
    return NotifySettings.on(DataStore.KEY_NOTIFY_SCORE, true);
  }

  static setScore(on: boolean): void {
    NotifySettings.setOn(DataStore.KEY_NOTIFY_SCORE, on);
  }

  /** 教务公告通知 */
  static notice(): boolean {
    return NotifySettings.on(DataStore.KEY_NOTIFY_NOTICE, true);
  }

  static setNotice(on: boolean): void {
    NotifySettings.setOn(DataStore.KEY_NOTIFY_NOTICE, on);
  }

  /** 考试临近提醒 */
  static exam(): boolean {
    return NotifySettings.on(DataStore.KEY_NOTIFY_EXAM, true);
  }

  static setExam(on: boolean): void {
    NotifySettings.setOn(DataStore.KEY_NOTIFY_EXAM, on);
  }

  /** 后台自动刷新 */
  static bgRefresh(): boolean {
    return NotifySettings.on(DataStore.KEY_NOTIFY_BG, true);
  }

  static setBgRefresh(on: boolean): void {
    NotifySettings.setOn(DataStore.KEY_NOTIFY_BG, on);
  }

  /**
   * 保持登录态（后台静默重建会话 + CASTGC 续期）。
   *
   * 为什么必须与 `bgRefresh()` 分开：改前后台任务整体的闸门是
   * `master() && bgRefresh()`（见 `BackgroundRefresh.run`），于是
   * **关掉消息推送 = 后台永不登录**。而这两件事的目的完全不同：
   *   · 推送 = 主动打扰用户（关掉是合理偏好）；
   *   · 保活 = 让用户下次打开 App 时不用重新登录（关掉没有用户收益）。
   * 默认 **开**：它不产生任何打扰，只发极低频的请求。
   */
  static autoRenew(): boolean {
    return NotifySettings.on(DataStore.KEY_NOTIFY_BG_SESSION, true);
  }

  static setAutoRenew(on: boolean): void {
    NotifySettings.setOn(DataStore.KEY_NOTIFY_BG_SESSION, on);
  }

  /**
   * 通知正文是否显示明细（课程名 / 通知标题 / 考场地点）。
   * 默认 **关**（脱敏）：这些内容会原样出现在锁屏上，默认不该把成绩单推给别人看。
   */
  static detail(): boolean {
    return NotifySettings.on(DataStore.KEY_NOTIFY_DETAIL, false);
  }

  static setDetail(on: boolean): void {
    NotifySettings.setOn(DataStore.KEY_NOTIFY_DETAIL, on);
  }

  // ── 参数 ──

  /**
   * 课前提前分钟（默认 30）。
   * 现在允许自定义值（1~180），不能再走 `num()` 的白名单校验 —— 白名单会把 45 分钟判成非法并回落 30。
   */
  static leadMinutes(): number {
    return NotifySettings.normalizeLead(Number.parseInt(DataStore.get(DataStore.KEY_NOTIFY_LEAD), 10));
  }

  static setLeadMinutes(v: number): void {
    DataStore.put(DataStore.KEY_NOTIFY_LEAD, `${NotifySettings.normalizeLead(v)}`);
  }

  /** 考试实况窗提前量（默认 120 分钟） */
  static examLeadMinutes(): number {
    return NotifySettings.num(DataStore.KEY_NOTIFY_EXAM_LEAD, 120, NotifySettings.EXAM_LEAD_OPTIONS);
  }

  static setExamLeadMinutes(v: number): void {
    DataStore.put(DataStore.KEY_NOTIFY_EXAM_LEAD, `${v}`);
  }

  /** 下课后保留实况窗的分钟数（默认 10 分钟；含义＝时间轴终点比下课晚多少） */
  static liveViewGrace(): number {
    return NotifySettings.num(DataStore.KEY_NOTIFY_GRACE, 10, NotifySettings.GRACE_OPTIONS);
  }

  static setLiveViewGrace(v: number): void {
    DataStore.put(DataStore.KEY_NOTIFY_GRACE, `${v}`);
  }

  // ── 提醒通道 ──

  /** 自动（默认）：代理提醒能用就用，被管控就自动切系统日历 */
  static readonly CH_AUTO: string = 'auto';
  /** 只用系统日历（不需要任何审核，课程会出现在系统日历里） */
  static readonly CH_CALENDAR: string = 'calendar';
  /** 只用代理提醒（需 AGC 开通权益；受管控设备上会一条都发不出去） */
  static readonly CH_PROXY: string = 'proxy';

  /** 用户选的通道（'auto' / 'calendar' / 'proxy'） */
  static channel(): string {
    const v: string = DataStore.get(DataStore.KEY_NOTIFY_CHANNEL);
    if (v === NotifySettings.CH_CALENDAR || v === NotifySettings.CH_PROXY) {
      return v;
    }
    return NotifySettings.CH_AUTO;
  }

  static setChannel(v: string): void {
    const ok: string = v === NotifySettings.CH_CALENDAR || v === NotifySettings.CH_PROXY
      ? v : NotifySettings.CH_AUTO;
    DataStore.put(DataStore.KEY_NOTIFY_CHANNEL, ok);
    // 用户手动换了通道 ⇒ 之前自动探测的结论作废，重新探测
    DataStore.remove(DataStore.KEY_NOTIFY_CHANNEL_FIXED);
  }

  /** auto 模式下探测出来的实际通道（'' = 还没探测） */
  static channelFixed(): string {
    const v: string = DataStore.get(DataStore.KEY_NOTIFY_CHANNEL_FIXED);
    if (v === NotifySettings.CH_CALENDAR || v === NotifySettings.CH_PROXY) {
      return v;
    }
    return '';
  }

  static setChannelFixed(v: string): void {
    if (v === NotifySettings.CH_CALENDAR || v === NotifySettings.CH_PROXY) {
      DataStore.put(DataStore.KEY_NOTIFY_CHANNEL_FIXED, v);
    } else {
      DataStore.remove(DataStore.KEY_NOTIFY_CHANNEL_FIXED);
    }
  }

  /** 当前实际生效的通道：'calendar' 或 'proxy'（auto 且未探测时按 proxy 试一次） */
  static effectiveChannel(): string {
    const mode: string = NotifySettings.channel();
    if (mode === NotifySettings.CH_CALENDAR) {
      return NotifySettings.CH_CALENDAR;
    }
    if (mode === NotifySettings.CH_PROXY) {
      return NotifySettings.CH_PROXY;
    }
    const fixed: string = NotifySettings.channelFixed();
    return fixed.length > 0 ? fixed : NotifySettings.CH_PROXY;
  }

  /** 是否有任一"需要排程"的能力开启（总开关 + 至少一项） */
  static anyActive(): boolean {
    if (!NotifySettings.master()) {
      return false;
    }
    return NotifySettings.classReminder() || NotifySettings.liveView() || NotifySettings.bgRefresh()
      || NotifySettings.score() || NotifySettings.notice() || NotifySettings.exam();
  }

  /** 设置页顶部的状态摘要 */
  static summary(): string {
    if (!NotifySettings.master()) {
      return T('未开启');
    }
    let n: number = 0;
    if (NotifySettings.classReminder()) {
      n++;
    }
    if (NotifySettings.liveView()) {
      n++;
    }
    if (NotifySettings.score()) {
      n++;
    }
    if (NotifySettings.notice()) {
      n++;
    }
    if (NotifySettings.exam()) {
      n++;
    }
    if (NotifySettings.bgRefresh()) {
      n++;
    }
    return n > 0 ? T('已开启 {0} 项', n) : T('已开启（未选具体项）');
  }
}
