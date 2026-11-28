/**
 * NavImmersive — 悬浮底栏的「跟手沉浸」控制器
 *
 * 模型：一个 0 ~ 1 的**连续进度** navProgress。
 *   0 = 完全显示，1 = 完全滑出屏幕，中间是任意过渡态。
 *   滚动多少就推走多少（跟手），松手后补间到 0 或 1（收尾）。
 *   页面侧只负责喂偏移，不持有任何状态 → 大页面不会因此重建。
 *
 * ── 页面侧怎么接（**喂错通道就是「不隐藏只抖」**）──
 *   · 增量通道 `onScrollStep(dy)` —— **绝大多数情况都用这个**：
 *       `.onDidScroll((dy: number, _st: ScrollState) => NavImmersive.onScrollStep(dy))`
 *   · 绝对通道 `onScrollOffset(key, offset)` —— **只给拿得到绝对位置的源**：
 *       `.onScroll((e: OnScrollEvent) => NavImmersive.onScrollOffset('web', e.yOffset))`
 *       或先 `Scroller.currentOffset().yOffset` 现读一次再喂进来。
 *   `.onScrollStop(() => NavImmersive.onScrollStop())` 两者相同。
 *
 * ⚠️ 2026-11-02 定案 —— **这是「新闻页怎么改都藏不起来」的真根因**。
 *
 * 之前这里写的是「`List` 给绝对位置、`Scroll` 给每帧位移」，**前半句是错的**。
 * 查 SDK 声明（`list.d.ts` / `common.d.ts`）原文：
 *   · `List.onScroll`（已废弃，`@useinstead onDidScroll`）：
 *       `scrollOffset: Offset relative to the previous frame.`
 *       `The offset is positive when the list content scrolls up …`
 *   · `onDidScroll` 用的是同一个类型 `OnScrollCallback`：
 *       `@param scrollOffset - offset this frame did scroll.`
 *   → **`List` / `Grid` 和 `Scroll` 一样给的都是「本帧位移量」，不是绝对位置。**
 *
 * 后果：新闻页把每帧位移送进 `onScrollOffset()` 求差，得到二阶差分。
 * 匀速滑动时相邻两帧位移相等 → 差值恒为 0（`dy === 0` 直接 return）；
 * 只在起步/收尾那几帧差值非 0，且正负交替、量级 0~2vp。
 * 于是进度在整个手势里原地微摆 —— 顶栏和底栏**一起抖，却永远到不了 1**。
 * 历史事故（同一条链）：2.10.13 之前 `Scroll` 也是这个喂法。
 *
 * 修正口径已经统一成一句话：
 *   **`onScroll` / `onDidScroll` 的第一个参数一律当增量喂 `onScrollStep()`**；
 *   `onScrollOffset()` 只留给 Web 的 `e.yOffset` 和 `Scroller.currentOffset()`。
 *   （`ScrollState` 枚举 0/1/2 是第二个参数，与偏移量毫无关系。）
 *
 * ── 收尾用官方 animateTo ──
 * 跟手阶段属性必须"零延迟"地跟随手指，所以**不能**给属性挂 `.animation()`；
 * 但松手之后那一段不该再靠 JS 定时器逐帧写 —— 那会在 JS 忙的时候（长列表滚动、图片解码）
 * 掉帧，看起来就是"补间一顿一顿"。现在收尾只有一次写入：
 * `animateTo(200ms, FastOutSlowIn, 写目标值)`，插值由渲染层做，JS 忙也不影响。
 * 代价是补间期间被打断时 progress 与屏幕值会差一点，`syncToVisual()` 按同一条曲线
 * 反推当前屏幕位置再接管，肉眼看不出接缝。
 *
 * 谁订阅：custom 模式下只有 FloatingTabBar（`@StorageProp('navProgress')`）；
 *   native 模式（官方悬浮 bar，2.10.12）不写 AppStorage，直接调
 *   `TabsController.setTabBarTranslate()` / `setTabBarOpacity()`。
 *   两条通道**互斥**：同一次进度变化只走其中一条，绝不双写
 *   （官方明确警告过：手动设置与系统联动动画同用会互相覆盖）。
 *
 * 智慧屏例外：遥控器没有连续滚动手势，底栏滑走就叫不回来（只能杀进程重进），
 * 所以 `attach()` 里对 TV 直接关掉自动隐藏。用户在「我的 → 设置」里也可以自行关闭。
 */

import { UIContext } from '@kit.ArkUI';

/**
 * 原生悬浮 bar 的位移接收方（MainView 注册；未注册 = 走自绘通道）。
 *
 * 用**函数类型**而不是 interface 对象：ArkTS 对"对象字面量必须对应显式 class/interface"
 * 有一条严格检查（arkts-no-untyped-obj-literals），带方法属性的字面量容易踩到；
 * 直接传一个 `(p: number) => void` 既简单又不会报。
 * 参数 p：0 = 完全显示，1 = 完全移出屏幕。
 */
export type NavProgressSink = (p: number) => void;

export class NavImmersive {
  /** 进度写入键（FloatingTabBar / 各页顶栏订阅） */
  static readonly KEY: string = 'navProgress';
  /**
   * 「是否处于沉浸隐藏态」布尔键（跨 0.5 时翻转一次）。
   *
   * 存在的唯一理由：状态栏图标明暗要跟着变（深色壁纸 + 深色图标 = 看不见），
   * 而 `setWindowSystemBarProperties` 是窗口级、跨进程调用，绝不能每帧写。
   * 订阅者拿到这个布尔后只在翻转时调一次窗口 API。
   */
  static readonly KEY_HIDDEN: string = 'navHidden';

  /** 下滑多少 vp 把底栏完全推走 */
  private static readonly HIDE_SPAN: number = 150;
  /** 上滑回显的倍速：往回滑比往下滑更"急"，符合"我要用底栏"的意图 */
  private static readonly SHOW_RATE: number = 1.8;
  /** 松手后收尾的判定线：过半就藏到底，否则全露 */
  private static readonly SETTLE_LINE: number = 0.42;
  /**
   * 写入节流：变化小于此值不写 AppStorage，避免无意义的通知。
   * 0.015 ≈ 全行程 150vp 里的 2.2vp —— 底栏是整块平移，2vp 的台阶看不出来，
   * 但写入次数少三成，等于少重建三成。
   */
  private static readonly EPS: number = 0.015;
  /**
   * 收尾时长的上下限（ms）：按**剩余行程**自适应。
   *
   * 固定 200ms 的问题是「短距离也走满 200ms」——进度从 0.9 收到 1 只差 15vp，
   * 却和从 0.2 收到 0 用一样长的时间，看上去就是"最后那一下黏在手上"。
   * 系统手势的收尾是「差得少就收得快」：这里按行程线性映射 120~240ms，
   * 短行程一下到位（干脆），长行程给足时间（不甩）。
   */
  private static readonly SETTLE_MIN_MS: number = 120;
  private static readonly SETTLE_MAX_MS: number = 240;
  /** 行程到这个比例就算"满行程"，时长走上限（再长的行程也不会更慢） */
  private static readonly SETTLE_FULL: number = 0.6;
  /**
   * 单帧位移上限（vp）：超过就当作"不是手指滚出来的"（下拉刷新回顶 / scrollTo / 列表重建），
   * 只挪锚点、不推栏。
   *
   * 原来写 120，实测偏紧：快速甩动时一帧真能走 120vp 以上（7200vp/s），
   * 结果整段甩动全被吞掉、栏一动不动。改成 200 后仍能拦住上千 vp 的程序化跳转。
   */
  private static readonly JUMP_LIMIT: number = 200;
  /**
   * 增量死区（vp）：本帧位移小于它先攒着，攒够才推栏。
   *
   * 目的是吃掉边界回弹、重复回调带来的 ±1~2vp 噪声 —— 没有这条，
   * 手指停住时栏会跟着这些小值来回微动，看起来就是"抖"。
   */
  private static readonly STEP_MIN: number = 2;

  private static progress: number = 0;
  private static enabled: boolean = true;
  /** 收尾补间用的 UIContext（MainView 启动时绑定；null 时退化为直接写值） */
  private static ui: UIContext | null = null;
  /**
   * 原生悬浮 bar 的接收方（native 模式注册）。
   * 注册了就只走它、不再写 AppStorage —— 见文件头「两路互斥」说明。
   */
  private static sink: NavProgressSink | null = null;

  /** 锚点所属容器（每个 List/Web 分开记：切板块、切 Tab 时不会算出一段假增量） */
  private static anchorKey: string = '';
  /** 该容器上一次的绝对偏移 */
  private static anchorOffset: number = 0;
  /** 最后一次滚动方向：-1 上滑、1 下滑、0 还没动过 */
  private static lastDir: number = 0;
  /** 增量通道的死区累加器（见 STEP_MIN） */
  private static pendingDy: number = 0;

  /** 补间是否在跑；起点与开始时刻用于被打断时反推"屏幕上现在到哪了" */
  private static settling: boolean = false;
  /** 当前这段补间的目标值：同一目标重复 settle 时直接返回，不重启动画（重启 = 肉眼可见的抖） */
  private static settleTarget: number = 0;
  private static settleFrom: number = 0;
  private static settleAt: number = 0;
  /** 当前这段补间的时长（ms）：按行程自适应，反推屏幕位置时必须用同一个值 */
  private static settleMs: number = 200;
  /** native 通道的逐帧定时器（-1 = 没在跑）；自绘通道不用它 */
  private static settleTimer: number = -1;

  /** 绑定 UIContext（animateTo 需要它）。MainView 在 aboutToAppear 里调一次 */
  static bind(ctx: UIContext): void {
    NavImmersive.ui = ctx;
  }

  /**
   * 注册原生悬浮 bar 的接收方（native 模式）。
   * 传 null 表示回到自绘通道（OH 版 / 低版本 ROM / 未注册）。
   */
  static setBarSink(sink: NavProgressSink | null): void {
    const prev: NavProgressSink | null = NavImmersive.sink;
    // **换接收方前必须先停掉旧的 native 补间定时器**：它每 16ms 按"旧起点→旧终点"的曲线
    // 写一次进度，如果只是把 sink 换掉，旧定时器会继续往**新的**接收方上刷过期值，
    // 表现为底栏在新通道里抖一下再跳回去。
    NavImmersive.clearSettleTimer();
    NavImmersive.settling = false;
    NavImmersive.sink = sink;
    if (sink !== null) {
      // 切换通道时先把进度落到新接收方，避免"底栏停在上一套的半隐状态"
      sink(NavImmersive.progress);
      return;
    }
    if (prev !== null) {
      // 从 native 退回自绘：原生 bar 已经被 setTabBarTranslate 挪走了，必须显式归位，
      // 否则它会以"位移后的样子"停在屏幕上（自绘底栏出现、原生 bar 还在半空）。
      try {
        NavImmersive.nativeReset();
      } catch (e) {
        // 控制器已析构：忽略
      }
    }
  }

  /**
   * 原生 bar 归位（位移 0 / 透明度 1）。
   * 由 MainView 加固：这里只做"尽力而为"，真正的控制器引用在 MainView 手里。
   *
   * **钩子缺失时必须把进度也归零**：钩子只在 native 模式注册，切回自绘后
   * MainView 会把它置 null。若此时只跳过归位动作、把 progress 留在 1，
   * 就出现「自绘底栏按进度藏起来、原生 bar 也没人叫回来」的双向失效，
   * 用户视角就是「底栏彻底消失，且没有手势能找回来」。
   */
  static nativeResetHook: (() => void) | null = null;

  private static nativeReset(): void {
    const hook: (() => void) | null = NavImmersive.nativeResetHook;
    if (hook !== null) {
      try {
        hook();
        return;
      } catch (e) {
        // 控制器已析构：往下走通用归位
      }
    }
    NavImmersive.force(0);
  }

  /** 当前是否走原生 bar 通道 */
  static usingNativeBar(): boolean {
    return NavImmersive.sink !== null;
  }

  /**
   * 解绑（MainView 销毁时调用）。
   *
   * 三件事必须一次做完，少一件就会留下"跨实例的脏状态"：
   *  ① 停掉 native 补间定时器 —— 它的回调夹带着旧 MainView 的 tabsController 与 sink 闭包；
   *  ② 把原生 bar 归位 —— 否则它停在被 translate 挪走的位置上；
   *  ③ **把 progress 归零并广播** —— 静态字段活得比组件久，下一次 MainView 挂载时
   *     若 progress 还是 1，新 bar 一注册就被推到屏幕外，用户看到的是"一进首页底栏就是藏着的，
   *     必须先往上一滑才出来"。这个现象很难和"滚动隐藏逻辑"区分开，所以在这里根治。
   */
  static detach(): void {
    NavImmersive.clearSettleTimer();
    NavImmersive.settling = false;
    const had: boolean = NavImmersive.sink !== null;
    NavImmersive.sink = null;
    if (had) {
      NavImmersive.nativeReset();
    }
    NavImmersive.nativeResetHook = null;
    NavImmersive.progress = 0;
    NavImmersive.anchorKey = '';
    NavImmersive.anchorOffset = 0;
    NavImmersive.lastDir = 0;
    NavImmersive.pendingDy = 0;
    NavImmersive.settleTarget = 0;
    AppStorage.setOrCreate<number>(NavImmersive.KEY, 0);
    // **`navHidden` 必须一起归零**：它是**边沿**信号（只在跨 0.5 时翻转），不是连续值。
    // 只在销毁时把进度写回 0 而不管这个布尔：若销毁那一刻进度恰好 >0.5（用户正在滚动中就退出 /
    // 形态切换重建 MainView），布尔会一直停在 true → 下一次挂载时状态栏图标按「已隐藏」配色，
    // 而底栏其实是显示着的，直到用户再滚动跨一次 0.5 才纠正。
    // 现象就是「状态栏图标一直偏白，在浅色壁纸上几乎看不见」，且极难与壁纸取色问题区分。
    NavImmersive.publishHidden(0);
  }

  /**
   * 绑定运行环境（幂等）。
   * @param allowAutoHide 是否允许随滚动自动隐藏（智慧屏 / 用户在设置里关掉时传 false）
   */
  static attach(allowAutoHide: boolean): void {
    NavImmersive.enabled = allowAutoHide;
    // 开关翻转就是一次断点：死区累加器与方向记号都不许跨过它（否则关掉自动隐藏后
    // 再打开，第一段滚动会带着上一次的残留 dy 起步）
    NavImmersive.pendingDy = 0;
    if (!allowAutoHide && NavImmersive.progress > 0) {
      NavImmersive.clearSettleTimer();
      NavImmersive.settling = false;
      NavImmersive.progress = 0;
      NavImmersive.write(0, true);
    }
  }

  /** 当前进度（0 显示，1 隐藏） */
  static value(): number {
    return NavImmersive.progress;
  }

  static isHidden(): boolean {
    return NavImmersive.progress > 0.5;
  }

  /**
   * 喂一次**绝对偏移**（vp）—— **只给拿得到绝对位置的源**（`Web.e.yOffset` /
   * `Scroller.currentOffset().yOffset`）。
   *
   * `onScroll` / `onDidScroll` 的第一个参数是**本帧位移量**（SDK：`offset this frame did scroll`），
   * 送进这里会再求一次差 → 二阶差分（正负交替、量级 0~2vp）→ 进度原地摆动、
   * 栏只抖不隐藏。那种情况请用 `onScrollStep()`。
   *
   * @param key 容器标识（同一时刻只有一个容器在滚，但切板块时要能分辨开）
   * @param offset 绝对滚动位置（0 = 顶部，向下为正）
   * @returns 新进度，供调用方做阈值联动（如首页顶栏）
   */
  static onScrollOffset(key: string, offset: number): number {
    if (!NavImmersive.enabled) {
      return NavImmersive.progress;
    }
    // 换了容器：只记锚点，不算增量（否则会拿 A 的位置减 B 的位置，凭空推走或拽回底栏）
    if (key !== NavImmersive.anchorKey) {
      NavImmersive.anchorKey = key;
      NavImmersive.anchorOffset = offset;
      NavImmersive.lastDir = 0;
      return NavImmersive.progress;
    }
    const dy: number = offset - NavImmersive.anchorOffset;
    NavImmersive.anchorOffset = offset;
    if (dy === 0) {
      return NavImmersive.progress;
    }
    // 一帧跳 JUMP_LIMIT 以上不可能是手指滚出来的（下拉刷新回顶、切板块、scrollTo、列表重建）：
    // 只挪锚点，不推栏。真要收起来的话，这些路径本来就会显式调 hide()/show()。
    if (Math.abs(dy) > NavImmersive.JUMP_LIMIT) {
      return NavImmersive.progress;
    }
    return NavImmersive.feed(dy);
  }

  /**
   * 喂一次**本帧偏移量**（vp）—— **只给 `Scroll` 用**（`onScroll` / `onDidScroll` 同义）。
   *
   * SDK 语义（`scroll.d.ts`）：`Scroll` 的 xOffset/yOffset 都是「相对上一帧的偏移量」，
   * 且**正数表示向上滚动**（= 内容往后翻、浏览下文）。本项目约定 dy > 0 → 推走栏，
   * 与"往下翻内容就收起导航"的直觉一致，所以这里**原样透传、不取反**。
   *
   * 与 `onScrollOffset` 的分工是本文件最容易搞错的地方：把每帧偏移量送进锚点求差，
   * 得到的是二阶差分（正负交替、量级 0~2vp），栏就只会原地抖、永远藏不起来。
   *
   * @param dy 本帧垂直偏移量（vp，正 = 内容往上翻）
   */
  static onScrollStep(dy: number): number {
    if (!NavImmersive.enabled || dy === 0) {
      return NavImmersive.progress;
    }
    // 从绝对通道切过来（例如从新闻列表进正文页）：锚点作废，但**不能动 lastDir**，
    // 松手收尾还要靠它判断方向。
    if (NavImmersive.anchorKey !== '') {
      NavImmersive.anchorKey = '';
    }
    if (Math.abs(dy) > NavImmersive.JUMP_LIMIT) {
      // 程序化跳转（scrollTo / 列表重建）不推栏，同时丢掉死区残留：
      // 否则残留会跟跳转后的第一帧真实位移合并，把一次正常的小幅滚动放大成越阈值的"假手势"。
      NavImmersive.pendingDy = 0;
      return NavImmersive.progress;
    }
    // 死区：把 ±1~2vp 的回弹噪声攒起来，攒够 STEP_MIN 才真正推栏
    NavImmersive.pendingDy += dy;
    if (Math.abs(NavImmersive.pendingDy) < NavImmersive.STEP_MIN) {
      return NavImmersive.progress;
    }
    const step: number = NavImmersive.pendingDy;
    NavImmersive.pendingDy = 0;
    return NavImmersive.feed(step);
  }

  /**
   * 松手/滚动停止时收尾。返回最终目标（0 / 1）。
   *
   * **最后一次是上滑 → 一律显示**（哪怕只滑了十几 vp）。
   * 早先只看"进度是否过半"：藏起来之后随手往上划一下，进度从 1 掉到 0.8、仍过半，
   * 于是又被判回"藏" —— 用户看到底栏闪了一下就没了，感受就是"叫不回来"。
   * 上滑本身就是"我要用底栏"的意图，方向比进度更可信。
   */
  static onScrollStop(): number {
    if (!NavImmersive.enabled) {
      return NavImmersive.progress;
    }
    const up: boolean = NavImmersive.lastDir < 0;
    NavImmersive.lastDir = 0;
    // 死区累加器一起清空：松手时残余的 1.x vp 若留给下一次手势，新一段滚动的第一帧会凭空多走
    // 那 1.x vp —— 单次看不出来，但「慢速轻扫」时它是首帧突然一动的来源。
    NavImmersive.pendingDy = 0;
    const target: number = up ? 0 : (NavImmersive.progress > NavImmersive.SETTLE_LINE ? 1 : 0);
    NavImmersive.settleTo(target);
    // 返回收尾目标：首页顶栏是布尔 + animateTo 的，它得知道底栏最后停在哪一档，
    // 否则会出现「底栏回来了、顶栏还藏着」（或反之）。
    return target;
  }

  /** 滚到顶 / 拉到底：直接还给用户底栏（这两个位置本来也没有"继续沉浸"的必要） */
  static revealFromEdge(): void {
    if (!NavImmersive.enabled || NavImmersive.progress <= 0) {
      return;
    }
    NavImmersive.settleTo(0);
  }

  /** 立即显示（切页、点击底栏、回到前台时用） */
  static show(animated: boolean = true): void {
    NavImmersive.releaseAnchor();
    if (NavImmersive.progress <= 0 && !NavImmersive.settling) {
      return;
    }
    if (animated) {
      NavImmersive.settleTo(0);
    } else {
      NavImmersive.force(0);
    }
  }

  /** 立即隐藏 */
  static hide(animated: boolean = true): void {
    NavImmersive.releaseAnchor();
    if (!NavImmersive.enabled || (NavImmersive.progress >= 1 && !NavImmersive.settling)) {
      return;
    }
    if (animated) {
      NavImmersive.settleTo(1);
    } else {
      NavImmersive.force(1);
    }
  }

  // ───────────────────────── 内部 ─────────────────────────

  private static feed(dy: number): number {
    // 补间跑到一半时手指又碰上来：先把进度对齐到屏幕上的位置，再叠加这次的位移
    NavImmersive.syncToVisual();
    if (dy > 0) {
      NavImmersive.lastDir = 1;
      NavImmersive.setProgress(NavImmersive.progress + dy / NavImmersive.HIDE_SPAN);
    } else {
      NavImmersive.lastDir = -1;
      NavImmersive.setProgress(NavImmersive.progress + (dy * NavImmersive.SHOW_RATE) / NavImmersive.HIDE_SPAN);
    }
    return NavImmersive.progress;
  }

  /** 丢弃锚点：页面间跳转后必须调，否则下一帧会把两页的偏移差算成一次手势 */
  static releaseAnchor(): void {
    NavImmersive.anchorKey = '';
    NavImmersive.lastDir = 0;
    NavImmersive.pendingDy = 0;
  }

  private static setProgress(v: number): void {
    let n: number = v;
    if (n < 0) {
      n = 0;
    }
    if (n > 1) {
      n = 1;
    }
    NavImmersive.progress = n;
    NavImmersive.write(n);
  }

  /** 按当前通道落地进度（force = 无视阈值，必须落地） */
  private static write(v: number, force: boolean = false): void {
    const rounded: number = Math.round(v * 1000) / 1000;
    NavImmersive.publishHidden(rounded);
    const sink: NavProgressSink | null = NavImmersive.sink;
    if (sink !== null) {
      // native 通道：直接推 bar 位移/透明度（官方 setTabBarTranslate / setTabBarOpacity）
      sink(rounded);
      // **仍然同步写 navProgress**：这不是"双写驱动"——native 模式下 FloatingTabBar 不渲染，
      // 这个键的订阅者是 NavHotZone（判断"底栏是否已经藏起来，要不要出唤出热区"）
      // 与各页顶栏（跟着一起滑走）。不写的后果：滚到页面底部后底栏滑走，
      // 既没有内容可上滑、热区又不出现 → 叫不回来。
      if (force || NavImmersive.keyDiffers(rounded)) {
        AppStorage.setOrCreate<number>(NavImmersive.KEY, rounded);
      }
      return;
    }
    if (!force && !NavImmersive.keyDiffers(rounded)) {
      return;
    }
    AppStorage.setOrCreate<number>(NavImmersive.KEY, rounded);
  }

  /**
   * 跨过半程时翻转一次 `navHidden`（0.5 两侧只在跨越时写）。
   *
   * 状态栏图标明暗要跟着壁纸走，而窗口 API 是跨进程调用 —— 每帧写会让 JS 线程被
   * IPC 拖死。这个键的作用就是把"每帧连续值"压成"一次性布尔边沿"。
   */
  private static publishHidden(v: number): void {
    const hidden: boolean = v > 0.5;
    const old: boolean | undefined = AppStorage.get<boolean>(NavImmersive.KEY_HIDDEN);
    if (old === hidden) {
      return;
    }
    AppStorage.setOrCreate<boolean>(NavImmersive.KEY_HIDDEN, hidden);
  }

  /** 与当前广播值的差是否超过 EPS（避免无意义通知） */
  private static keyDiffers(v: number): boolean {
    const old: number | undefined = AppStorage.get<number>(NavImmersive.KEY);
    return old === undefined || Math.abs(old - v) >= NavImmersive.EPS;
  }

  /** 无动画落到某值（中断补间 / 关掉自动隐藏时用） */
  private static force(target: number): void {
    NavImmersive.clearSettleTimer();
    NavImmersive.settling = false;
    NavImmersive.progress = target;
    NavImmersive.pendingDy = 0;
    if (NavImmersive.sink !== null) {
      // native 通道没有"渲染层补间"可顶，清掉定时器直接写终值即可
      NavImmersive.write(target, true);
      return;
    }
    const ui: UIContext | null = NavImmersive.ui;
    if (ui === null) {
      NavImmersive.write(target, true);
      return;
    }
    // 只有再发一次零时长动画，才能把渲染层上正在跑的那段补间顶掉
    ui.animateTo({ duration: 0 }, (): void => {
      NavImmersive.write(target, true);
    });
  }

  /**
   * 补间到目标值。
   *
   * **自绘通道**：整个补间只有**一次**写入，把目标值写进 animateTo 的闭包，插值交给渲染层。
   * 以前是 setInterval(16ms) 逐帧逼近，JS 线程一忙就掉帧，底栏跟着一顿一顿。
   *
   * **native 通道**：`setTabBarTranslate` 不是响应式属性，没有"写一个值让渲染层插值"的路径，
   * 必须自己按帧推进。这里用 setInterval 逐帧写 —— 代价可以接受，因为官方 bar 的位移
   * 只是单个节点的 translate，每帧一次同步调用比自绘模式下重建组件树便宜得多。
   */
  private static settleTo(target: number): void {
    // 同一目标正在补间：**直接返回，绝不重启动画**。
    //
    // `onScrollStop` 在一次手势结束时可能连着来好几发（系统在边界回弹、fling 收尾时会补发），
    // 早先每发都重启一次 200ms animateTo：每次都先把进度"对齐到当前屏幕位置"再重新起跑，
    // 对齐曲线只要有一点误差，栏就会被拽回去几 vp 再走一遍 —— 肉眼看到的就是原地抖。
    if (NavImmersive.settling && NavImmersive.settleTarget === target) {
      return;
    }
    if (!NavImmersive.settling && NavImmersive.progress === target) {
      return;
    }
    // 上一段补间还没跑完就又来一段（换了方向的松手、连点两次底栏）：先把 progress 对齐到
    // 屏幕上此刻的位置，再以它为起点。否则 progress 早已是上一段的目标值，新补间会从
    // "终点"起跳 → 底栏先瞬移到终点再往回走一段，看着像抽搐。
    // 自绘通道因为插值在渲染层，同样需要这一步（syncToVisual 内部按同一条曲线反推）。
    NavImmersive.syncToVisual();
    const from: number = NavImmersive.progress;
    NavImmersive.progress = target;
    NavImmersive.settleTarget = target;
    NavImmersive.settleFrom = from;
    NavImmersive.settleAt = Date.now();
    // 时长按剩余行程自适应：差得少就收得快（短行程不会"黏手"，长行程也不会被甩飞）
    const dist: number = Math.min(1, Math.abs(target - from) / NavImmersive.SETTLE_FULL);
    NavImmersive.settleMs = Math.round(
      NavImmersive.SETTLE_MIN_MS + (NavImmersive.SETTLE_MAX_MS - NavImmersive.SETTLE_MIN_MS) * dist);
    if (NavImmersive.sink !== null) {
      NavImmersive.settleNative(from, target);
      return;
    }
    const ui: UIContext | null = NavImmersive.ui;
    if (ui === null) {
      NavImmersive.settling = false;
      NavImmersive.write(target, true);
      return;
    }
    NavImmersive.settling = true;
    ui.animateTo({
      duration: NavImmersive.settleMs,
      curve: Curve.FastOutSlowIn,
      onFinish: (): void => {
        NavImmersive.settling = false;
      }
    }, (): void => {
      NavImmersive.write(target, true);
    });
  }

  /**
   * FastOutSlowIn 求值（= `cubic-bezier(0.4, 0, 0.2, 1)`，即 ArkUI `Curve.FastOutSlowIn` 的定义）。
   *
   * **不能再用 `1-(1-t)³` 近似**：那是 easeOutCubic，t=0.5 处给 0.875，
   * 而真正的 FastOutSlowIn 只有约 0.72，差 15% 行程（顶栏 66vp ≈ 10vp）。
   * 补间被打断时按它反推"屏幕上的位置"，这点误差就是一次可见的回拽，反复打断看起来就是抖。
   *
   * 做法：先由 x(s) 反解参数 s（牛顿迭代，3~4 次收敛到 1e-4），再求 y(s)。
   *   x(s) = 3(1-s)²s·0.4 + 3(1-s)s²·0.2 + s³
   *   y(s) = 3(1-s)s² + s³                     （P1y=0、P2y=1，正好是 smoothstep）
   */
  private static fastOutSlowIn(t: number): number {
    if (t <= 0) {
      return 0;
    }
    if (t >= 1) {
      return 1;
    }
    let s: number = t;
    for (let i = 0; i < 4; i++) {
      const om: number = 1 - s;
      const x: number = 3 * om * om * s * 0.4 + 3 * om * s * s * 0.2 + s * s * s;
      const dx: number = 3 * om * om * 0.4 + 6 * om * s * (0.2 - 0.4) + 3 * s * s * (1 - 0.2);
      if (Math.abs(dx) < 1e-6) {
        break;
      }
      const d: number = (x - t) / dx;
      s = Math.max(0, Math.min(1, s - d));
      if (Math.abs(d) < 1e-4) {
        break;
      }
    }
    const om: number = 1 - s;
    return 3 * om * s * s + s * s * s;
  }

  /** native 通道的收尾：逐帧按 FastOutSlowIn 推进，与 syncToVisual 的反推曲线一致 */
  private static settleNative(from: number, target: number): void {
    NavImmersive.clearSettleTimer();
    NavImmersive.settling = true;
    const start: number = Date.now();
    const timer: number = setInterval((): void => {
      if (NavImmersive.sink === null) {
        // 通道在补间途中被切走（例如形态变化）：立刻停，交给新通道
        NavImmersive.clearSettleTimer();
        NavImmersive.settling = false;
        return;
      }
      const t: number = Math.min(1, (Date.now() - start) / NavImmersive.settleMs);
      const v: number = from + (target - from) * NavImmersive.fastOutSlowIn(t);
      NavImmersive.write(v, true);
      if (t >= 1) {
        NavImmersive.clearSettleTimer();
        NavImmersive.settling = false;
      }
    }, 16);
    NavImmersive.settleTimer = timer;
  }

  private static clearSettleTimer(): void {
    if (NavImmersive.settleTimer !== -1) {
      clearInterval(NavImmersive.settleTimer);
      NavImmersive.settleTimer = -1;
    }
  }

  /**
   * 把进度对齐到"屏幕上现在的位置"。
   *
   * 补间期间 progress 已经是终点值，而屏幕上还在路上；手指这时候接管，
   * 若直接用终点值继续算，底栏会先跳一下再跟手。这里按同一条曲线
   * （FastOutSlowIn ≈ 1-(1-t)³）反推 t 时刻的位置，接缝基本看不出来。
   */
  private static syncToVisual(): void {
    if (!NavImmersive.settling) {
      return;
    }
    // native 通道的补间是定时器推的：先停掉再把 progress 对齐到当前位置，
    // 否则定时器还会继续按"起点→终点"的旧曲线写，手指一动底栏就跳。
    NavImmersive.clearSettleTimer();
    NavImmersive.settling = false;
    const t: number = Math.min(1, (Date.now() - NavImmersive.settleAt) / NavImmersive.settleMs);
    const v: number = NavImmersive.settleFrom +
      (NavImmersive.progress - NavImmersive.settleFrom) * NavImmersive.fastOutSlowIn(t);
    NavImmersive.progress = v;
    // 这里**直接写值**，不走 force()：force 在自绘通道会再发一次 duration:0 的 animateTo
    // 去顶掉正在跑的补间，可此时我们本来就要接管（或重新起一段补间），
    // 多这一发等于每次接管都多插一帧、还可能与紧随其后的补间打架。
    NavImmersive.write(v, true);
  }
}
