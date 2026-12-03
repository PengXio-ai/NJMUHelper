/**
 * `@kit.LiveViewKit` → `liveViewManager` 的 OpenHarmony 空实现层。
 *
 * 为什么有这一层：实况窗（Live View）是华为 HMS 的胶囊/卡片实况能力，
 *   OpenHarmony SDK 里没有 `@kit.LiveViewKit`，开鸿设备也没有对应系统服务。
 *
 * 设计依据：`common/LiveViewGateway.ets` 本来就写着完整的失败兜底 ——
 *   1. `probe()` 里 `isLiveViewEnabled()` 抛异常 ⇒ `markUnsupported('probe')` ⇒ 7 天内不再尝试；
 *   2. 实况窗不可用时全链路**自动降级为常驻通知**（`fallbackOn` 标记 / NotifyScheduler 分支）；
 *   3. `stopLiveView` / `getActiveLiveView` 的失败也已被 try/catch 覆盖。
 *   所以这里让每个写入口**抛异常**（而不是静默返回成功），是最省事且最贴合既有设计的做法：
 *   兜底链会自己接住，并把这个能力判定为「不支持」持久化下来，之后连 IPC 都不再发生。
 *
 * ⚠ 类型形状必须与真实 `liveViewManager` 一致（字段名、可选性、嵌套结构），
 *   否则 Gateway 里的对象字面量会报 arkts-no-untyped-obj-literals —— 下面严格照抄实际用法。
 * ⚠ 真实 SDK 是 `namespace liveViewManager`，`liveViewManager.LiveView` 可直接当**类型**用。
 *   ArkTS 不支持在本工程里再造 namespace，所以 OH 版文件由 `tools/sync-oh.py` 做两件事：
 *     ① import 换成 `./oh/LiveViewCompat`；② 类型引用 `liveViewManager.Xxx` 改成本文件导出的 `Xxx`。
 *   改这里的类型名时，记得同步 sync-oh.py 的 LIVETYPE_RE。
 */

/** 胶囊类型 */
export enum CapsuleType {
  CAPSULE_TYPE_TIMER = 0,
  CAPSULE_TYPE_PROGRESS = 1,
  CAPSULE_TYPE_BASIC = 2
}

/** 布局类型 */
export enum LayoutType {
  LAYOUT_TYPE_FLIGHT = 0,
  LAYOUT_TYPE_TIMER = 1,
  LAYOUT_TYPE_PROGRESS = 2
}

/** 生命周期模式 */
export enum LifeCycleMode {
  STOP_BY_APP = 0,
  KEEP = 1
}

/** 进度条指示器类型 */
export enum IndicatorType {
  INDICATOR_TYPE_UNDISPLAYED = 0,
  INDICATOR_TYPE_DISPLAYED = 1
}

/** 文本片段（primary.content 是数组） */
export interface LiveViewText {
  text: string;
}

/** 布局数据（flight 布局的四段文案） */
export interface FlightLayout {
  layoutType: LayoutType;
  firstTitle?: string;
  firstContent?: string;
  lastTitle?: string;
  lastContent?: string;
}

/** 进度条布局 */
export interface ProgressLayout {
  layoutType: LayoutType;
  progress?: number;
  color?: string;
  backgroundColor?: string;
  indicatorType?: IndicatorType;
}

/** 布局数据（兼容旧名：LayoutData = FlightLayout） */
export type LayoutData = FlightLayout;

/** 主区数据 */
export interface PrimaryData {
  title?: string;
  content?: LiveViewText[];
  keepTime?: number;
  aliveTime?: number;
  clickAction?: Object;
  layoutData?: FlightLayout | ProgressLayout;
}

/** 计时胶囊 */
export interface TimerCapsule {
  type: CapsuleType;
  status?: number;
  content?: string;
  time?: number;
  isCountdown?: boolean;
}

/** 进度胶囊 */
export interface ProgressCapsule {
  type: CapsuleType;
  status?: number;
  max?: number;
  progress?: number;
  indeterminate?: boolean;
  content?: string;
}

/** 实况窗数据体 */
export interface LiveViewData {
  primary?: PrimaryData;
  capsule?: TimerCapsule | ProgressCapsule;
}

/** 实况窗本体 */
export interface LiveView {
  id: number;
  event: string;
  lifeCycleMode?: LifeCycleMode;
  isMute?: boolean;
  liveViewData?: LiveViewData;
}

/** 停止参数 */
export interface StopLiveViewOptions {
  id: number;
  event?: string;
  liveViewData?: LiveViewData;
}

/**
 * 实况窗系统开关 —— 开鸿无此服务。
 *
 * 刻意**抛异常**而非返回 false：`LiveViewGateway.probe()` 对两者处理不同 ——
 *   返回 false = 「系统开关被用户关掉了」⇒ 只降级到常驻通知，但每秒还会再探一次；
 *   抛异常 = 「设备不支持」⇒ `markUnsupported()` 写盘，7 天内彻底不再尝试。
 * 开鸿设备是后者，写盘后连 IPC 都不再发生。
 */
export async function isLiveViewEnabled(): Promise<boolean> {
  throw new Error('LiveViewKit unavailable on OpenHarmony');
}

/** 创建/更新/停止 —— 一律抛错，由 LiveViewGateway 的 catch 记录并降级为常驻通知 */
export async function startLiveView(_liveView: LiveView): Promise<void> {
  throw new Error('LiveViewKit unavailable on OpenHarmony');
}

export async function updateLiveView(_liveView: LiveView): Promise<void> {
  throw new Error('LiveViewKit unavailable on OpenHarmony');
}

export async function stopLiveView(_options: LiveView): Promise<void> {
  throw new Error('LiveViewKit unavailable on OpenHarmony');
}

export async function getActiveLiveView(_id: number): Promise<LiveView | undefined> {
  throw new Error('LiveViewKit unavailable on OpenHarmony');
}
