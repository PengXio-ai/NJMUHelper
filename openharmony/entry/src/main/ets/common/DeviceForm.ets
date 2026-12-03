/**
 * DeviceForm — 多端形态判定中心（手机 / 平板 / 电脑 / 智慧屏 + PC 模式）
 *
 * 为什么要有这一层：
 *   此前「大屏布局」的判定散落在 8 个页面里，每个页面各注册一份 mediaquery
 *   （`(width>=600vp)` + `(orientation: landscape)`），口径是 `wide && landscape`。
 *   这个口径在手机横屏上够用，但对两类设备是错的：
 *   · 智慧屏：永远是横屏大窗口，布局判定没问题，真正缺的是**焦点**与**更大的可点击区**
 *     （遥控器没有触摸，看不到焦点就没法操作）；
 *   · 电脑 / MatePad Edge 电脑模式：差的不只是宽度，还有**鼠标悬停**、**内容限宽**、
 *     **窗口化留白**，以及「用户随时切换 PC / 平板模式」时布局要立刻跟着变。
 *
 * 判定口径（本文件是唯一出口，页面不要再自己判）：
 *   form    设备种类  由 deviceInfo.deviceType 决定，运行期不变
 *   pcMode  电脑形态  设备本身就是 PC，**或**窗口带系统标题栏，**或**大窗口浮动运行
 *   size    窗口档位  按窗口宽（vp）分 compact / medium / expanded / huge
 *   shape   窗口形状  tall（竖长）/ wide（宽屏）/ short（矮屏，高度 < 540）
 *   density 疏密      compact / normal / roomy，决定留白与字号档
 *   fold    折叠形态  none / folded / unfolded / half（含三折叠组合态）
 *   pointer 输入方式  remote（TV）/ mouse（PC）/ touch（手机平板）
 *
 * 为什么还要 shape 与 fold：
 *   只看宽度会漏掉两类真实设备——
 *   · **阔折叠**（如 Pura X 内屏 16:10、Mate XT 三折）：展开后宽度未必到 840，
 *     但高度往往只有 400 出头，"横屏两列"能排下、垂直留白却站不住；
 *     合起来的外屏又接近方形，比常规直板矮一截。
 *   · **阔直板**（屏幕比例偏宽的直板机）：宽度到不了平板断点，单列布局没毛病，
 *     但内容边距照 16 给会显得两侧挤，字号也偏小。
 *   所以宽度只管"几列"，形状管"垂直留白"，密度管"边距与字号"，三者分开。
 *
 * MatePad Edge 的双模式：
 *   同一台设备在「平板模式」与「电脑模式」间切换时 deviceType 不变，
 *   所以不能只看设备类型。这里用三条并行证据：
 *     ① deviceType 本来就是 pc / 2in1；
 *     ② 窗口有装饰栏（`getWindowDecorHeight() > 0`）—— 桌面窗口形态才有标题栏；
 *     ③ 非全屏且窗口宽 ≥ 840vp —— 窗口化运行。
 *   任意一条成立即按电脑处理；切回平板模式（全屏、无装饰栏）自动回落。
 *   监听 `windowSizeChange` + `windowStatusChange` 双通道，切模式立刻广播。
 *
 * 广播键（页面用 @StorageProp 订阅即可，不要自己注册 mediaquery）：
 *   uiForm( string )  uiPcMode( boolean )  uiSizeClass( string )
 *   uiWinW( number )  uiWinH( number )     uiColumns( number )
 *   uiShape( string ) uiDensity( string )  uiFold( string )
 *   winFloating( boolean，兼容旧实现)
 */
import { deviceInfo } from '@kit.BasicServicesKit';
import { display, window } from '@kit.ArkUI';

export class DeviceForm {
  // ── 设备种类 ──
  static readonly PHONE: string = 'phone';
  static readonly TABLET: string = 'tablet';
  static readonly DESKTOP: string = 'desktop';
  static readonly TV: string = 'tv';

  // ── 窗口档位 ──
  static readonly COMPACT: string = 'compact';    // < 600vp，单列
  static readonly MEDIUM: string = 'medium';      // 600 ~ 839，宽两列
  static readonly EXPANDED: string = 'expanded';  // 840 ~ 1439，可双栏
  static readonly HUGE: string = 'huge';          // ≥ 1440，限宽居中 + 高密度

  // ── 窗口形状 ──
  static readonly TALL: string = 'tall';          // 竖长（手机竖屏、平板竖屏）
  static readonly WIDE: string = 'wide';          // 宽屏且高度够用（平板横屏、PC）
  static readonly SHORT: string = 'short';        // 矮屏（高度 < 540：折叠内屏横屏、手机横屏、外屏方形）

  // ── 疏密档 ──
  static readonly D_COMPACT: string = 'compact';  // 矮屏：压垂直留白
  static readonly D_NORMAL: string = 'normal';
  static readonly D_ROOMY: string = 'roomy';      // 阔直板 / 平板：加水平留白

  // ── 折叠形态 ──
  static readonly FOLD_NONE: string = 'none';
  static readonly FOLD_UNKNOWN: string = 'unknown';
  static readonly FOLD_FOLDED: string = 'folded';
  static readonly FOLD_UNFOLDED: string = 'unfolded';
  static readonly FOLD_HALF: string = 'half';

  // ── 断点（vp）──
  static readonly BP_MEDIUM: number = 600;
  static readonly BP_EXPANDED: number = 840;
  static readonly BP_HUGE: number = 1440;
  /** 矮屏阈值：窗口高度低于此值，垂直留白与行高必须收一档 */
  static readonly BP_SHORT: number = 540;
  /** 阔直板下限：手机形态下窗口宽 ≥ 470vp 视为偏宽直板 */
  static readonly BP_WIDE_SLAB: number = 470;

  /** 窗口宽（vp），0 = 尚未测量 */
  private static winW: number = 0;
  private static winH: number = 0;
  /** 窗口装饰栏高度（px）：> 0 说明是桌面窗口形态（有标题栏） */
  private static decorH: number = 0;
  private static floating: boolean = false;
  private static attached: boolean = false;
  private static foldable: boolean = false;
  /** 原始 FoldStatus 数值；0 = 未知或非折叠 */
  private static foldRaw: number = 0;
  private static win: window.Window | null = null;

  // ───────────────────────── 静态形态 ─────────────────────────

  /** 设备种类（运行期不变） */
  static form(): string {
    const t: string = deviceInfo.deviceType;
    if (t === 'tv') {
      return DeviceForm.TV;
    }
    if (t === '2in1' || t === 'pc') {
      return DeviceForm.DESKTOP;
    }
    if (t === 'tablet') {
      return DeviceForm.TABLET;
    }
    return DeviceForm.PHONE;
  }

  /** 智慧屏：遥控器操作、远距离观看 */
  static isTv(): boolean {
    return deviceInfo.deviceType === 'tv';
  }

  /** 设备本身是电脑（2in1 / PC）——注意 MatePad Edge 电脑模式不属于此类，要看 pcMode() */
  static isDesktopDevice(): boolean {
    const t: string = deviceInfo.deviceType;
    return t === '2in1' || t === 'pc';
  }

  static isTablet(): boolean {
    return deviceInfo.deviceType === 'tablet';
  }

  static isPhone(): boolean {
    const t: string = deviceInfo.deviceType;
    return t === 'phone' || t === 'default';
  }

  // ───────────────────────── 电脑形态（含 MatePad Edge 电脑模式）─────────────────────────

  /**
   * 是否处于「电脑形态」。三条证据任一成立：
   *  ① 设备类型是 pc / 2in1；
   *  ② 窗口带装饰栏（标题栏）—— 平板全屏时没有，电脑模式窗口化时有；
   *  ③ 非全屏且窗口宽 ≥ 840vp —— 大窗口浮动/最大化运行。
   */
  static pcMode(): boolean {
    if (DeviceForm.isDesktopDevice()) {
      return true;
    }
    if (DeviceForm.decorH > 0) {
      return true;
    }
    return DeviceForm.floating && DeviceForm.winW >= DeviceForm.BP_EXPANDED;
  }

  /** 是否窗口化运行（非全屏且窗口小于屏幕） */
  static isFloating(): boolean {
    return DeviceForm.floating;
  }

  // ───────────────────────── 窗口档位 ─────────────────────────

  /** 当前窗口档位（未测量时按设备类型兜底：TV 给 huge，PC 给 expanded） */
  static sizeClass(): string {
    if (DeviceForm.winW <= 0) {
      if (DeviceForm.isTv()) {
        return DeviceForm.HUGE;
      }
      if (DeviceForm.isDesktopDevice()) {
        return DeviceForm.EXPANDED;
      }
      return DeviceForm.COMPACT;
    }
    return DeviceForm.sizeClassOf(DeviceForm.winW);
  }

  /** 按宽度算档位（纯函数，便于测试与复用） */
  static sizeClassOf(wVp: number): string {
    if (wVp >= DeviceForm.BP_HUGE) {
      return DeviceForm.HUGE;
    }
    if (wVp >= DeviceForm.BP_EXPANDED) {
      return DeviceForm.EXPANDED;
    }
    if (wVp >= DeviceForm.BP_MEDIUM) {
      return DeviceForm.MEDIUM;
    }
    return DeviceForm.COMPACT;
  }

  /**
   * 内容列数：手机 1 列，平板 / 折叠展开 2 列，电脑 / TV 2~3 列。
   * 注意 MEDIUM（600~839）也给 2 列——平板竖屏、折叠屏展开态大多落在这一档，
   * 之前只有 TV 才给 2 列，导致平板竖屏一直用手机的单列布局，两侧空一大片。
   */
  static columns(): number {
    const s: string = DeviceForm.sizeClass();
    if (s === DeviceForm.HUGE) {
      return 3;
    }
    if (s === DeviceForm.EXPANDED) {
      return 2;
    }
    if (s === DeviceForm.MEDIUM) {
      return 2;
    }
    return 1;
  }

  /**
   * 大屏内容区最大宽度（vp）；0 = 不限制。
   * 超宽窗口上让正文/列表居中收窄——一行文字横跨 2000px 是无法阅读的。
   * 课表这类「格子越多越好」的页面显式传 0 不要限制。
   */
  static contentMaxWidth(): number {
    const s: string = DeviceForm.sizeClass();
    if (s === DeviceForm.HUGE) {
      return 1320;
    }
    if (s === DeviceForm.EXPANDED) {
      return 1040;
    }
    return 0;
  }

  /**
   * 超宽窗口的左右留白（vp）。页面把 `uiSizeClass` 订阅进来后调本方法，
   * 比 `contentMaxWidth()` 更安全：只加内边距，不改容器结构，滚动与吸顶全不受影响。
   * 手机 / 平板竖屏返回 0（保持原有 16 的边距观感）。
   */
  static sideInsetOf(size: string): number {
    if (size === DeviceForm.HUGE) {
      return 120;
    }
    if (size === DeviceForm.EXPANDED) {
      return 24;
    }
    return 0;
  }

  /**
   * 正文理想宽度（vp）—— 各主页面 `.width(...)` 的那个数。
   *
   * 2.10.15 之前全工程写死 720：那是按手机竖屏（360~420）与平板竖屏（约 600~800）
   * 两眼一看就定的值，配上 `constraintSize({ maxWidth: '100%' })` 在手机上没问题，
   * 但在**平板横屏 / PC 全屏**上就是"屏幕很宽、内容只有中间一条"，两侧大片空白。
   * 720 之所以不能一刀切放大：手机上它被 maxWidth 收住，本来就不起作用；
   * 真正需要区分的是 600vp 以上的三档。
   *
   * 取值理由（卡片式布局，不是长文排版，所以比纯阅读的 720 更宽）：
   *   · MEDIUM（600~839，平板竖屏 / 折叠展开）→ 760：比 720 略宽，双侧卡片不显拥挤；
   *   · EXPANDED（840~1439，平板横屏 / PC 半屏）→ 900：两列卡片的舒适上限；
   *   · HUGE（≥1440，PC 全屏 / 智慧屏）→ 1040：再宽单列卡片会被拉成横条，
   *     而且 `sideInsetOf(HUGE)` 另有 120 的左右留白，两者相加仍留有余量。
   *
   * 传 `uiSizeClass` 而不是内部读静态值：静态值不在响应式依赖图里，
   * 拖动 PC 窗口跨断点时不会重排（页面必须真读一次自己订阅的那个 @StorageProp）。
   */
  static contentWOf(size: string): number {
    if (size === DeviceForm.HUGE) {
      return 1040;
    }
    if (size === DeviceForm.EXPANDED) {
      return 900;
    }
    if (size === DeviceForm.MEDIUM) {
      return 760;
    }
    return 720;
  }

  /**
   * 正文左右内边距（vp）—— 把「限宽居中」压成一次 padding 计算。
   *
   * 为什么不直接给容器 `constraintSize({ maxWidth })`：那要求父容器负责居中
   * （`Column` 的 `justifyContent` / `Scroll` 的 `align`），而全工程这些容器的对齐方式
   * 各不相同（Top / TopStart / Center 都有），改一个就得逐个核对父级 ——
   * 一不小心就把某个页面推成左对齐。改成对称内边距后：
   * **结构、滚动、吸顶、手势一律不动**，只是两侧留白变宽，视觉上就是居中收窄。
   *
   * 手机 / 平板竖屏（窗口宽 ≤ 限宽）返回 `base`，与改动前完全一致。
   *
   * @param size  uiSizeClass（页面订阅后传入，静态值不进响应式依赖图）
   * @param winW  窗口宽（vp，uiWinW）；0 表示未测量
   * @param base  原始边距（默认 16）
   */
  static bodySidePad(size: string, winW: number, base: number = 16): number {
    const cap: number = DeviceForm.contentWOf(size);
    if (winW <= 0 || winW <= cap) {
      return base;
    }
    return Math.max(base, Math.round((winW - cap) / 2));
  }

  // ───────────────────────── 窗口形状与疏密 ─────────────────────────

  /** 窗口宽高比（w/h）；未测量时为 0 */
  static aspect(): number {
    if (DeviceForm.winW <= 0 || DeviceForm.winH <= 0) {
      return 0;
    }
    return DeviceForm.winW / DeviceForm.winH;
  }

  /**
   * 窗口形状：
   *   SHORT 高度 < 540vp —— 折叠内屏横屏（约 400 出头）、手机横屏、折叠外屏近方形；
   *   WIDE  高度够用且明显宽于高；
   *   TALL  其余（竖屏）。
   * 页面据此决定「垂直留白要不要收一档」。
   */
  static shape(): string {
    if (DeviceForm.winH <= 0) {
      return DeviceForm.TALL;
    }
    if (DeviceForm.winH < DeviceForm.BP_SHORT) {
      return DeviceForm.SHORT;
    }
    return DeviceForm.aspect() > 1.05 ? DeviceForm.WIDE : DeviceForm.TALL;
  }

  static isShortWindow(): boolean {
    return DeviceForm.shape() === DeviceForm.SHORT;
  }

  /** 阔直板：窗口偏宽（≥ 470vp）但还没到两列断点 */
  static isWideSlab(): boolean {
    if (DeviceForm.winW <= 0) {
      return false;
    }
    return DeviceForm.sizeClass() === DeviceForm.COMPACT && DeviceForm.winW >= DeviceForm.BP_WIDE_SLAB;
  }

  /** 疏密档：矮屏收紧，阔直板 / 平板放松，其余常规 */
  static density(): string {
    if (DeviceForm.isShortWindow()) {
      return DeviceForm.D_COMPACT;
    }
    if (DeviceForm.sizeClass() !== DeviceForm.COMPACT || DeviceForm.isWideSlab()) {
      return DeviceForm.D_ROOMY;
    }
    return DeviceForm.D_NORMAL;
  }

  /** 页面水平内边距（vp）：按疏密档给 */
  static hPadding(base: number): number {
    const d: string = DeviceForm.density();
    if (d === DeviceForm.D_ROOMY) {
      return base + 4;
    }
    if (d === DeviceForm.D_COMPACT) {
      return base - 4 > 8 ? base - 4 : 8;
    }
    return base;
  }

  /** 页面垂直间距（vp）：矮屏压到约 0.7 倍，阔直板 / 平板放宽约 1.15 倍 */
  static vGap(base: number): number {
    const d: string = DeviceForm.density();
    let v: number = base;
    if (d === DeviceForm.D_COMPACT) {
      v = base * 0.72;
    } else if (d === DeviceForm.D_ROOMY) {
      v = base * 1.15;
    }
    return Math.round(v);
  }

  // ───────────────────────── 折叠形态 ─────────────────────────

  static isFoldableDevice(): boolean {
    return DeviceForm.foldable;
  }

  /**
   * 折叠形态。三折叠（Mate XT 一类）的 FoldStatus 有 11 / 21 / 22 / 23 等组合值，
   * 这里统一归成 unfolded / folded / half 三态，页面不必关心具体是第几折展开。
   */
  static foldState(): string {
    if (!DeviceForm.foldable) {
      return DeviceForm.FOLD_NONE;
    }
    switch (DeviceForm.foldRaw) {
      case 1:   // FOLD_STATUS_EXPANDED
      case 11:  // EXPANDED_WITH_SECOND_EXPANDED
      case 12:  // FOLDED_WITH_SECOND_EXPANDED（第二折仍展开，可显示面积大于纯折叠）
        return DeviceForm.FOLD_UNFOLDED;
      case 2:   // FOLD_STATUS_FOLDED
      case 22:  // FOLDED_WITH_SECOND_HALF_FOLDED
        return DeviceForm.FOLD_FOLDED;
      case 3:   // FOLD_STATUS_HALF_FOLDED
      case 21:  // EXPANDED_WITH_SECOND_HALF_FOLDED
      case 23:  // HALF_FOLDED_WITH_SECOND_HALF_FOLDED
        return DeviceForm.FOLD_HALF;
      default:
        return DeviceForm.FOLD_UNKNOWN;
    }
  }

  /** 是否处于展开态（内屏） */
  static isUnfolded(): boolean {
    return DeviceForm.foldState() === DeviceForm.FOLD_UNFOLDED;
  }

  /** 内容是否该用两列：折叠展开、平板、宽窗一律两列 */
  static wantsTwoColumns(): boolean {
    return DeviceForm.columns() >= 2;
  }

  static foldLabel(): string {
    const f: string = DeviceForm.foldState();
    if (f === DeviceForm.FOLD_UNFOLDED) {
      return '展开';
    }
    if (f === DeviceForm.FOLD_FOLDED) {
      return '折叠';
    }
    if (f === DeviceForm.FOLD_HALF) {
      return '半折';
    }
    return '';
  }

  // ───────────────────────── 输入方式 ─────────────────────────

  /** 是否有鼠标指针（悬停态只在有指针时有意义） */
  static hasPointer(): boolean {
    return DeviceForm.isDesktopDevice() || DeviceForm.pcMode();
  }

  /** 是否是遥控器操作（焦点框必须显眼，且不能用 hover 提示） */
  static isRemote(): boolean {
    return DeviceForm.isTv();
  }

  /** 悬停反馈是否启用（TV / 纯触摸设备不启用，避免点一下就留下"残留 hover"） */
  static hoverEnabled(): boolean {
    if (DeviceForm.isTv()) {
      return false;
    }
    return DeviceForm.isDesktopDevice() || DeviceForm.pcMode();
  }

  /** 是否显示键盘焦点框（TV 必开；PC 上用键盘操作时也应有，但默认交给系统） */
  static needFocusRing(): boolean {
    return DeviceForm.isTv();
  }

  /**
   * 智慧屏尺寸放大系数：远距离观看，字号/图标/行高整体放大。
   * 手机 / 平板 / PC 恒为 1，不影响既有观感。
   */
  static tvScale(base: number): number {
    return DeviceForm.isTv() ? base * 1.25 : base;
  }

  // ───────────────────────── 运行时测量 ─────────────────────────

  /**
   * 绑定主窗口并开始监听尺寸/状态变化。
   * 在 EntryAbility.onWindowStageCreate 里调一次即可；重复调用会被忽略。
   */
  static attach(mainWindow: window.Window): void {
    DeviceForm.win = mainWindow;
    DeviceForm.measure();
    if (DeviceForm.attached) {
      return;
    }
    DeviceForm.attached = true;
    try {
      // 拖动窗口改变尺寸（PC 缩放 / MatePad Edge 切模式都会触发）
      mainWindow.on('windowSizeChange', () => {
        DeviceForm.measure();
      });
    } catch (e) {
      // 部分设备不支持，忽略
    }
    try {
      // 全屏 / 最大化 / 浮动 / 分屏 之间切换
      mainWindow.on('windowStatusChange', () => {
        DeviceForm.measure();
      });
    } catch (e) {
      // 忽略
    }
    try {
      // 折叠屏：展开 / 折叠 / 半折。窗口尺寸通常也会跟着变，
      // 但半折（悬停）态尺寸可能不变，只靠 windowSizeChange 会漏 → 单独订阅一遍。
      display.on('foldStatusChange', (_status: display.FoldStatus) => {
        DeviceForm.measure();
      });
    } catch (e) {
      // 非折叠设备/低版本不支持，忽略
    }
  }

  /** 立即重新测量并广播（外部需要时可主动调，如从后台回到前台） */
  static measure(): void {
    const w: window.Window | null = DeviceForm.win;
    if (w === null) {
      return;
    }
    let vpW: number = DeviceForm.winW;
    let vpH: number = DeviceForm.winH;
    let floating: boolean = DeviceForm.floating;
    let decorH: number = DeviceForm.decorH;
    try {
      const props: window.WindowProperties = w.getWindowProperties();
      const d: display.Display = display.getDefaultDisplaySync();
      // windowRect 是 px，界面用的是 vp，按屏幕密度换算
      const density: number = d.densityPixels > 0 ? d.densityPixels : 1;
      vpW = props.windowRect.width / density;
      vpH = props.windowRect.height / density;
      // ⚠ 必须扣掉左右安全区：横屏 / 折叠屏展开时三键导航或侧边挖孔会占住窗口左右边缘，
      //   而 MainView 用 `padding(left/right: leftInsetPx/rightInsetPx)` 让出这部分（见 EntryAbility.publishInsets）。
      //   不扣的话这里报的是「整窗宽」，页面按它判"正文够宽、可以两列"，
      //   实际可用宽度少掉 2×inset，于是并排卡片被挤成省略号 —— 断点定错了维度。
      //   扣除后 uiWinW 与页面真实可用的 vp 宽度一致，bodySidePad/columns 全部自动跟上。
      let sbW: number = 0;
      try {
        const sys: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
        const cut: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
        sbW = Math.max(sys.leftRect.width + sys.rightRect.width,
          cut.leftRect.width + cut.rightRect.width);
      } catch (e) {
        sbW = 0;
      }
      const sbVp: number = sbW / density;
      // 只减去"确实小于整窗"的侧边量：整窗宽都避让（异常值）时宁可不减，
      // 也不要把可用宽度算成 0 甚至负数 —— 那会让 sizeClass 掉到最小档、整页布局塌掉。
      if (sbVp > 0 && sbVp < vpW * 0.5) {
        vpW = vpW - sbVp;
      }
      const smaller: boolean = props.windowRect.width < d.width || props.windowRect.height < d.height;
      floating = !props.isFullScreen && smaller;
    } catch (e) {
      // 保留上一次测量结果
    }
    try {
      // 装饰栏高度 > 0 = 桌面窗口形态（有系统标题栏）。平板全屏时为 0。
      decorH = w.getWindowDecorHeight();
    } catch (e) {
      decorH = 0;
    }
    // 折叠形态：折叠屏才有意义，非折叠设备恒为 0
    let foldable: boolean = DeviceForm.foldable;
    let foldRaw: number = DeviceForm.foldRaw;
    try {
      foldable = display.isFoldable();
      foldRaw = foldable ? (display.getFoldStatus() as number) : 0;
    } catch (e) {
      foldable = false;
      foldRaw = 0;
    }
    DeviceForm.winW = vpW;
    DeviceForm.winH = vpH;
    DeviceForm.floating = floating;
    DeviceForm.decorH = decorH;
    DeviceForm.foldable = foldable;
    DeviceForm.foldRaw = foldRaw;
    DeviceForm.publish();
  }

  /** 把测量结果写进 AppStorage（值未变化时不写，避免无谓的全局刷新） */
  private static publish(): void {
    const form: string = DeviceForm.form();
    DeviceForm.setIfChanged<string>('uiForm', form);
    DeviceForm.setIfChanged<boolean>('uiPcMode', DeviceForm.pcMode());
    DeviceForm.setIfChanged<string>('uiSizeClass', DeviceForm.sizeClass());
    DeviceForm.setIfChanged<number>('uiWinW', Math.round(DeviceForm.winW));
    DeviceForm.setIfChanged<number>('uiWinH', Math.round(DeviceForm.winH));
    DeviceForm.setIfChanged<number>('uiColumns', DeviceForm.columns());
    DeviceForm.setIfChanged<string>('uiShape', DeviceForm.shape());
    DeviceForm.setIfChanged<string>('uiDensity', DeviceForm.density());
    DeviceForm.setIfChanged<string>('uiFold', DeviceForm.foldState());
    // 兼容既有实现：MainView 的底栏留白读的是这个键
    DeviceForm.setIfChanged<boolean>('winFloating', DeviceForm.floating);
  }

  private static setIfChanged<T>(key: string, value: T): void {
    const old: T | undefined = AppStorage.get<T>(key);
    if (old === value) {
      return;
    }
    AppStorage.setOrCreate<T>(key, value);
  }

  /** 诊断文案（关于页展示，便于用户回报问题时一眼看出形态判定结果） */
  static describe(): string {
    const mode: string = DeviceForm.isTv()
      ? 'TV'
      : (DeviceForm.pcMode() ? (DeviceForm.isDesktopDevice() ? 'PC' : '电脑模式') : '平板/手机模式');
    const w: number = Math.round(DeviceForm.winW);
    const h: number = Math.round(DeviceForm.winH);
    const fold: string = DeviceForm.foldLabel();
    const foldPart: string = fold.length > 0 ? ` · 折叠${fold}` : '';
    return `${DeviceForm.formLabel()}${foldPart} · ${mode} · ${w}×${h}vp · ${DeviceForm.sizeClass()}/${DeviceForm.shape()}`;
  }

  static formLabel(): string {
    const f: string = DeviceForm.form();
    if (f === DeviceForm.TV) {
      return '智慧屏';
    }
    if (f === DeviceForm.DESKTOP) {
      return '电脑';
    }
    if (f === DeviceForm.TABLET) {
      return '平板';
    }
    return '手机';
  }
}
