/**
 * 底栏模式判定（2.10.12）
 *
 * 为什么需要这个文件：官方提供了「滚动时自动隐藏底栏」的能力，但它们**只作用于 Tabs
 * 组件自己渲染的 bar 节点**，对自绘组件无效。本工程历史上因为低版本 ROM 上
 * `barFloatingStyle` 被忽略导致底栏消失（见 MainView 头注释 2.5.0 记录），改成了自绘底栏。
 * 现在两套并存，由本文件在运行时判定走哪一套。
 *
 * 官方给的三条路径（全部核实自本机 SDK 声明）：
 *   A. `UIContext.bindTabsToScrollable(tabsController, scroller)`  API 13+  全自动联动
 *   A'. `bindTabsToNestedScrollable(ctl, parent, child)`                   父子两层
 *   B. `HdsTabsController.applyHideAnimation(HdsAnimationMode.SCROLL_ANIMATION)`  HDS 6.1(23)+
 *   C. `TabsController.setTabBarTranslate(translate)` / `setTabBarOpacity(opacity)` API 13+
 * 官方明确警告：A 系与 C **不可同时使用**，绑定后系统动画会覆盖手动设置值。
 *
 * 本工程选 C：A 需要给 5 个 Tab 的 17 个滚动容器（含横竖屏分支）逐个建 Scroller 并
 * 按形态变化重绑，漏一个就是"那一页怎么滑都不隐藏"；C 可以把已经调好的 NavImmersive
 * 进度模型直接接到 bar 上，手感不变、改动面最小。
 *
 * 为什么不选 B（`applyHideAnimation`，声明在 @hms.hds.hdsBaseComponent.d.ets:5845）：
 * 它由 HDS 自己驱动整段收起/回弹动画，跟手程度与触发阈值都由系统定，与本工程已经调好的
 * 「下滑 150vp 推走 / 上滑 1.8 倍回显 / 松手过半补 1 / 上滑一律 settle 到显示」对不上。
 * C 只是把同一个进度值写到 bar 的 translate/opacity 上，手感完全复用，且不触犯
 * 「A 系与 C 不可同时使用」这条警告（警告针对的是 bindTabsToScrollable，B 属 HDS 封装，
 * 这里两者都没有用 A）。
 *
 * 判定条件（三者全满足才走原生 bar）：
 *   1. `canIUse('SystemCapability.UIDesign.HDSComponent.Core')` —— HDS 组件能力存在
 *      （OpenHarmony 上没有 UIDesignKit，这里会是 false）
 *   2. `deviceInfo.sdkApiVersion >= 26` —— `barFloatingStyle` 与 `uiMaterial` 的门限
 *   3. HDS 版本 >= 6.1.0(23) —— `barFloatingStyle` 的 @since，低版本会被静默忽略
 *
 * 任何一条不满足 → 回落到自绘底栏（视觉与行为跟现在完全一致），保证不会出现"底栏消失"。
 */
import { deviceInfo } from '@kit.BasicServicesKit';

/** HDS 组件能力的 syscap（见 @hms.hds.hdsMaterial.d.ets 的 @syscap 标注） */
const HDS_SYSCAP: string = 'SystemCapability.UIDesign.HDSComponent.Core';
/** barFloatingStyle 与沉浸材质的最低 API */
const MIN_API: number = 26;
/** barFloatingStyle 的最低 HDS 版本（6.1.0(23) 对应 API 23） */
const MIN_HDS_API: number = 23;

/** 判定结果缓存：-1 未判定 / 0 自绘 / 1 原生 */
let decided: number = -1;
/** 最近一次判定依据（诊断用） */
let reason: string = '';

/**
 * 是否使用原生悬浮 bar。
 * 结果缓存 —— 这个函数会在 build 里被调用，每次都去 canIUse 会有无谓开销。
 */
export function useNativeBar(): boolean {
  if (decided >= 0) {
    return decided === 1;
  }
  let api: number = 0;
  try {
    api = deviceInfo.sdkApiVersion;
  } catch (e) {
    decided = 0;
    reason = '读取设备版本失败 → 自绘';
    return false;
  }
  if (api < MIN_API) {
    decided = 0;
    reason = `API ${api} < ${MIN_API} → 自绘`;
    return false;
  }
  if (api < MIN_HDS_API) {
    // 理论上 api >= 26 时必然 >= 23，留着是为了表达 intent，防止将来调低 MIN_API 时漏判
    decided = 0;
    reason = `HDS 版本不足 → 自绘`;
    return false;
  }
  let ok: boolean = false;
  try {
    ok = canIUse(HDS_SYSCAP);
  } catch (e) {
    ok = false;
  }
  if (!ok) {
    // OpenHarmony 版没有 UIDesignKit，走到这里 → 自绘（与改造前一致）
    decided = 0;
    reason = '无 HDS 组件能力 → 自绘';
    return false;
  }
  decided = 1;
  reason = `API ${api} + HDS → 原生悬浮 bar`;
  return true;
}

/** 判定依据（外观设置的诊断行用，说清"为什么是这套底栏"） */
export function tabBarModeReason(): string {
  useNativeBar();
  return reason;
}

/** 模式名（短文案，UI 里当标签用） */
export function tabBarModeName(): string {
  return useNativeBar() ? '原生悬浮 bar' : '自绘底栏';
}

/**
 * 测试用：清掉缓存重新判定（切换深浅色 / 语言等不影响判定，只在诊断时用）。
 */
export function resetTabBarMode(): void {
  decided = -1;
  reason = '';
}