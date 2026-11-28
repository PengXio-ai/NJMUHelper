/**
 * 通知与提醒相关纯类型（不依赖任何平台 API，便于复用与单测）
 */

/** 一条待发送的系统通知 */
export interface NotifyPayload {
  /** 通知 id（同一 group 下唯一，用于去重与撤销） */
  id: number;
  /** 通知分组（score / notice / exam / session / class） */
  group: string;
  title: string;
  text: string;
  /** 点击后打开的目标页面标记（score / notice / schedule / home） */
  open: string;
  /** 是否常驻（实况窗降级时使用） */
  ongoing?: boolean;
  /** 自动消失时间戳（0 = 不设置） */
  autoDeletedTime?: number;
  /**
   * 打扰等级（决定用哪个通知槽 → 决定是否响铃/横幅）。
   *
   * 本 SDK 的 `addSlot(type)` 只能传 `SlotType`，**无法自定义 SlotLevel**
   * （重载只有 `addSlot(type)` / `addSlot(type, cb)`，见 @ohos.notificationManager.d.ts）。
   * 但 SlotType 与 SlotLevel 是**固定映射**的，所以"选槽"就等于"选级别"：
   *   URGENT   → SERVICE_INFORMATION  = LEVEL_HIGH（横幅 + 响铃）
   *   NORMAL   → LIVE_VIEW / 自定义     = LEVEL_DEFAULT（响铃，无横幅）
   *   SILENT   → CONTENT_INFORMATION  = LEVEL_MIN（只在通知中心，无声无横幅）
   *
   * 不传时按 NORMAL，保持既有调用点的行为不变。
   */
  level?: NotifyLevel;
}

/** 打扰等级（见 NotifyPayload.level 的映射说明） */
export enum NotifyLevel {
  /** 必须马上知道：考试临近、登录过期导致后台停摆 */
  URGENT = 'urgent',
  /** 常规提醒：新成绩、教务通知、课前提醒 */
  NORMAL = 'normal',
  /** 不打扰：上课中的常驻卡片、实况窗降级、刷新类状态 */
  SILENT = 'silent'
}

/** 后台刷新结果 */
export interface RefreshResult {
  ok: boolean;
  /** ok / session / timeout / network / baseline / disabled */
  reason: string;
  newScores: number;
  newNotices: number;
}

/** 一节课在具体日期上的实例（带分钟，供提醒与实况窗使用） */
export interface Occurrence {
  /** 稳定标识：termId|date|startSection|courseName */
  key: string;
  /** yyyy-MM-dd */
  date: string;
  /** 1=周一 … 7=周日 */
  weekday: number;
  /** 当日分钟数（0:00 起） */
  startMin: number;
  endMin: number;
  startSection: number;
  endSection: number;
  name: string;
  location: string;
  teacher: string;
  /** HH:mm */
  startText: string;
  endText: string;
  /** 提醒触发时刻（startMin - leadMin），可早于当日 0 点 */
  remindMin: number;
}
