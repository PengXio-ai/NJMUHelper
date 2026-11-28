/**
 * 课程表：周视图（左侧节次 + 7 天列，课程块按节次跨行）
 * 顶部支持学年/学期/周次选择，header 显示几月几日
 * 设置弹窗（bindSheet 半屏，内容为 ScheduleSettingsPanel 组件）
 * 课程详情（bindSheet 半屏，内容为 CourseDetailPanel 组件）
 * 课程颜色：按课程名 hash 取固定色板（一门课一色），可单独为每门课指定颜色
 */
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { display, mediaquery } from '@kit.ArkUI';
import { ResponsiveUtil } from '../common/ResponsiveUtil';
import { JwApi } from '../api/JwApi';
import { AppState } from '../common/AppState';
import { Const, SectionTime } from '../common/Constants';
import { SectionUtil } from '../common/SectionUtil';
import { DataStore } from '../common/DataStore';
import { DateUtil } from '../common/DateUtil';
import { TermBase } from '../common/TermBase';
import { ScheduleConfig, COURSE_BG_HEX, COURSE_FG_HEX } from '../common/ScheduleConfig';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { ChevronRight } from './common/ChevronRight';
import { ChevronLeft } from './common/ChevronLeft';
import { WallpaperTone } from '../common/WallpaperTone';
import { Immersive } from './common/Immersive';
import { DeviceForm } from '../common/DeviceForm';
import { NavImmersive } from '../common/NavImmersive';
import { CourseItem, TermInfo } from '../model/Models';
import { EMPTY_COURSE } from '../model/Empty';
import { LoadingTip } from './common/UiKit';
import { NetState } from '../common/NetState';
import { ScheduleSettingsPanel } from './ScheduleSettingsPanel';
import { CalendarExport } from '../common/CalendarExport';
import { common } from '@kit.AbilityKit';
import { CourseDetailPanel } from './CourseDetailPanel';
import { CourseEditSheet } from './CourseEditSheet';
import { ScheduleShareSheet } from './ScheduleShareSheet';
// 沉浸光感：顶栏按钮走 MaterialButton（常驻材质），半模态弹窗内容走 MaterialSheetPanel，
// 日期条/时间条改用 MaterialCardLayer 承载层（移除挂在 Row/Column 上的 systemMaterial 旧写法）
import { MaterialButton } from './common/MaterialButton';
import { MaterialSheetPanel } from './common/MaterialCard';
import { MaterialCardLayer } from './common/MaterialCarrier';
import { materialAvailable, sheetBlurStyle } from '../common/SystemMaterial';
import { T } from '../common/I18n';
import { NotifyScheduler } from '../common/NotifyScheduler';
import { FormRefresh } from '../form/FormRefresh';
import {
  CourseOverlay, CourseOverride, OVR_ALL_WEEKS, OVR_WILDCARD, ShareScheduleStore
} from '../common/CourseOverlay';
import { LocalCourse } from '../common/LocalCourse';
import { ImageExport, ExportResult } from '../common/ScoreImageExport';
import { Anim } from '../common/Anim';
import { LogStore } from '../common/LogStore';
import { Interact } from './common/Interact';
import { Notify } from '../common/Notify';
import { ExportStudio } from './common/ExportStudio';
import { ExportStyle } from '../common/ExportStyle';
import { ExportCheckRow } from './common/ExportSheetKit';

/**
 * 课表导出图的展示位掩码（工坊参数面板逐位勾选）。
 * 默认全开：用户点导出时想要的是"完整那张"，先关掉几项再导是少数情况。
 */
const SH_HEAD_SUB: number = 1 << 0;
const SH_STATS: number = 1 << 1;
const SH_FOOTER: number = 1 << 2;
const SH_ALL: number = 0x7;

/**
 * 切周滑入幅度（vp）：换周时网格先偏到这个位置再滑回 0。
 * 28 是"看得出在动、又不至于让对面露出大片空白"的经验值（约半列宽）。
 */
const WEEK_SLIDE: number = 28;

@Component
export struct ScheduleView {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  /** 窗口档位（决定课表表体宽度）：订阅而非现测，拖动窗口才重排 */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  /** 响应式依赖：玻璃/灰字设置变化时触发本页重渲染（取值经 GlassMaterial 静态方法读取） */
  @StorageProp('glassStrength') glassStrength: number = 70;
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  /** 灰字广播依赖登记：grayTick 变化触发整页重算（本页为常驻 Tab 页，缺此订阅灰字色不实时刷新） */
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  /** 首页「下一节课/下次课」点击跳转广播：tick 自增驱动消费 pendingCourse——
   *  Tabs 保活本页不重建，二次及以后点击 aboutToAppear 不再触发，必须靠 @Watch 兜住 */
  @StorageProp('pendingCourseTick') @Watch('onPendingCourseTick') pendingCourseTick: number = 0;
  /** 学期档案页「查看该学期课表」跳转广播（同 pendingCourse 套路：tick 自增驱动消费 pendingTermId） */
  @StorageProp('pendingTermTick') @Watch('onPendingTermTick') pendingTermTick: number = 0;
  @StorageProp('subtitleColor') subtitleColor: string = '';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 壁纸亮度（顶栏文字自适应用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅（custom 调值触发重渲染） */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @State courses: CourseItem[] = [];
  @State terms: TermInfo[] = [];
  @State selectedTermIndex: number = 0;
  @State viewWeek: number = 1;
  /**
   * 切周滑入偏移（vp）：换周时先把网格整体挪到 ±WEEK_SLIDE，换完数据再动画回 0。
   * 只驱动 translate（渲染级变换），不动布局，因此整页只有一条补间。
   */
  @State weekShiftX: number = 0;
  /** 当前时刻（当天第几分钟），-1 = 还没取到。只在"跨节"时提交，避免每 30 秒整页重建 */
  @State nowMin: number = -1;
  /** 最近一次 tick 取到的真实时刻（普通字段，不参与渲染，只用来判断是否跨节） */
  private nowMinRaw: number = -1;
  /** 时间线刷新定时器句柄（30 秒一次；页面消失必须清掉，否则回调持有已销毁的组件） */
  private nowTimer: number = -1;
  /** currentSection 的按时刻缓存（时间列一帧会问它十几次） */
  private curSecCache: number = -2;
  private curSecVal: number = 0;
  /** 课程查找面板 */
  @State showSearchSheet: boolean = false;
  @State searchKw: string = '';
  /** 定位后短暂高亮的课程 id（2.4 秒后自动清空） */
  @State focusId: string = '';
  private focusTimer: number = -1;
  /** 课表滚动控制器（搜索定位后滚到对应节次） */
  private gridScroller: Scroller = new Scroller();

  /**
   * 课表表体宽度（vp）。日期栏与主体必须同宽，两处都调它。
   * 手机上 720 刚好铺满；平板横屏 1280 宽若仍按 720，两侧各空 280，
   * 而课表恰恰是"格子越多越好读"的类型，所以宽窗放开到 900 / 1080。
   */
  private gridWidth(): number {
    // 引用 uiSizeClass 让 build 依赖窗口档位（DeviceForm 的静态值本身不是响应式的）
    const s: string = this.uiSizeClass;
    if (s === DeviceForm.HUGE) {
      return 1080;
    }
    if (s === DeviceForm.EXPANDED) {
      return 900;
    }
    return 720;
  }
  @State loading: boolean = true;
  /**
   * 网络状态：恢复网络时自动重跑 load()。
   *
   * 课表是**唯一一个"空"就等于"坏了"的页面**：没有课表时用户只看得到一行提示，
   * 而断网 + 首装的组合恰好也是空，两者必须靠文案区分（见下面的空态）。
   */
  @StorageProp('netOnline') @Watch('onNetBack') netOnline: boolean = true;
  /**
   * 后台刷新完成信号。课表页常驻 Tabs（`aboutToAppear` 只跑一次），
   * `refreshAll` 把新课表写到磁盘后，如果不订阅这个信号，页面会一直显示进页面那一刻的旧课表。
   * 这里只重读缓存、**不发请求**（网络请求由 onNetBack 与下拉刷新负责）。
   */
  @StorageProp('dataRefreshTick') @Watch('onRefreshTick') refreshTick: number = 0;
  /** 手动刷新中（刷新按钮）：控制图标旋转与重复点击保护 */
  @State refreshingCourses: boolean = false;
  /** 刷新图标旋转角度（点刷新时 0→360） */
  @State refreshAngle: number = 0;
  @State showSheet: boolean = false;
  /**
   * 防窥遮罩**盖不住 bindSheet**（SDK 原文：OverlayManager 在页面之上，但在 Dialog /
   * Popup / Menu / BindSheet / BindContentCover / Toast 之下），所以遮罩出现时若弹层还开着，
   * 旁人看到的就是那张没打码的弹层。这里在进入窥屏隐藏态的瞬间把弹层收掉。
   */
  @StorageProp('peepHidden') @Watch('onPeepHidden') peepHidden: boolean = false;

  private onPeepHidden(): void {
    if (!this.peepHidden) {
      return;
    }
    this.showSheet = false;
    this.showSearchSheet = false;
    this.showShareSheet = false;
    this.showWeekSheet = false;
  }

  /** 详情面板是否切到了「编辑课程」视图（同一个 bindSheet 内切换内容） */
  @State editMode: boolean = false;
  /** 编辑目标课程（已剥掉 #ov 的原始条目） */
  @State editCourseItem: CourseItem = EMPTY_COURSE;
  /** 编辑面板的默认作用范围：0 全部 / 1 本次 */
  @State editScope: number = 0;
  /** 编辑面板的兄弟时间段（同课程名的其他条目） */
  @State editSiblings: CourseItem[] = [];
  /** 新建课程：预填的星期与起始节次（点空白格进入） */
  @State addMode: boolean = false;
  @State addWeekday: number = 1;
  @State addSection: number = 1;
  /** 有备注的「课程|周次」集合：课表格子右上角画小圆点用 */
  @State noteKeys: Record<string, boolean> = {};
  @State showWeekSheet: boolean = false;
  @State showTermSheet: boolean = false;
  @State showSettingsSheet: boolean = false;
  /** 日历导出执行中（防重复点击） */
  @State exportingCalendar: boolean = false;
  /** 课表图片生成中（防重复点击） */
  /** 导出工坊：是否展开 */
  @State showExportStudio: boolean = false;
  /** 导出参数版本号：改一项勾选 +1，工坊据此重画预览 */
  /** 导出图外观（工坊里拨的，见 common/ExportStyle）：卡内直接读，值变即重画 */
  @StorageProp('exportStyleSign') exportSignRaw: string = '1';
  @StorageProp('exportStyleRound') exportRoundRaw: string = '1';
  @StorageProp('exportStylePad') exportPadRaw: string = ExportStyle.PAD_NORMAL;
  /** 导出图主题色：只作用于导出卡头部，不动 App 内样式 */
  @StorageProp('exportStyleTint') exportTintRaw: string = ExportStyle.TINT_BLUE;
  /** 署名 / 圆角：卡内 @Builder 里要用布尔，直接在这里派生（字符串到布尔只算一次） */
  private get exportSignOn(): boolean {
    return ExportStyle.live(ExportStyle.KEY_SIGN, this.exportSignRaw) !== '0';
  }
  private get exportRoundOn(): boolean {
    return ExportStyle.live(ExportStyle.KEY_ROUND, this.exportRoundRaw) !== '0';
  }
  private get exportPadMode(): string {
    return ExportStyle.padMode(ExportStyle.live(ExportStyle.KEY_PAD, this.exportPadRaw));
  }
  /** 留白/圆角的算法只在 ExportStyle 里有一份（纯函数）；这里只负责把本页订阅到的值传进去 */
  private exportPadH(base: number): number {
    return ExportStyle.padHOf(this.exportPadMode, base);
  }

  // ── 导出图主题色 ────────────────────────────────────────────────
  //
  // 一律"现算"而不是存 @State：三个派生的浅色文字都是纯函数的结果，
  // 存成字段就要在 @Watch 里手动维护 5 个同步点，漏一个就是"换了色、文字还是旧色"。
  // 计算量是 3 次 hex 解析，相对一次离屏快照可以忽略。
  private exportTint(): string {
    return ExportStyle.tintOf(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }

  /** 头部渐变三段色标（0 / 0.55 / 1） */
  private exportTintStops(): [ResourceColor, number][] {
    const s: string[] = ExportStyle.tintStops(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
    return [[s[0], 0.0], [s[1], 0.55], [s[2], 1.0]];
  }

  /** 单场/整份卡的第二档渐变（0.6 处略浅，视觉上与整份卡区分开） */
  private exportTintStopsSoft(): [ResourceColor, number][] {
    const s: string[] = ExportStyle.tintStops(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
    return [[s[0], 0.0], [s[1], 0.6], [s[2], 1.0]];
  }

  /** 卡片纯色底（不画渐变的卡用） */
  private exportTintBase(): string {
    return ExportStyle.tintBase(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }

  /** 头部浅色文字（副标题/日期/统计说明） */
  private exportTintSoft(): string {
    return ExportStyle.onTintSoft(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }

  /** 头部更淡的文字（9~10vp 脚注） */
  private exportTintFaint(): string {
    return ExportStyle.onTintFaint(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }

  /** 头部强调色（进度条/数值高亮） */
  private exportTintAccent(): string {
    return ExportStyle.onTintAccent(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }

  /** 头部渐变上的分隔线 */
  private exportTintLine(): string {
    return ExportStyle.onTintLine();
  }

  /** 浅底（白卡/浅色胶囊）上的强调色 —— 卡片主体用，不是头部 */
  private exportTintOnLight(): string {
    return ExportStyle.onTintOnLight(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }

  /** 浅色胶囊/徽章底（跟着主题走，避免绛红卡上冒出一块浅蓝） */
  private exportTintWash(): string {
    return ExportStyle.onTintWash(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }
  private exportRadius(v: number): number {
    return ExportStyle.radiusOf(this.exportRoundOn, v);
  }
  @State exportRev: number = 0;
  /** 课表导出图的展示位（见 SH_* 常量） */
  @State shareBits: number = SH_ALL;
  /** 课表分享面板（口令导出/导入） */
  @State showShareSheet: boolean = false;
  /** 当前是否正在显示「他人导入课表」（顶部横幅） */
  @State shareOn: boolean = false;
  /** 导入课表的学期名（横幅文案） */
  @State shareLabel: string = '';
  /** 待定位的学期 id（学期档案页跳转用；terms 就绪后再应用） */
  private wantTermId: string = '';
  // 分享图版式参数（离屏渲染前由 prepareShareLayout 计算，@Builder 只读）
  private shareSecCount: number = 8;
  private shareCellHv: number = 54;
  @State sheetWidth: Dimension = '100%'; // 平板加宽半模态面板（≥600vp 视为平板）
  @State selected: CourseItem = EMPTY_COURSE;
  // 课程表设置
  @State scheduleBg: string = ''; // base64 图片数据，空=无背景
  @State cfg: ScheduleConfig = new ScheduleConfig(); // 完整自定义配置
  @State customTermStart: string = ''; // 当前学期开学日（含自定义覆盖），用于设置面板回显
  /** 开学时间来源：'auto' 跟随教务系统 / 'custom' 使用自定义时间（设置面板回显） */
  @State termStartMode: string = 'auto';
  /** 课程独立颜色（课程名 → 自定义 hex），空=按课程名 hash 默认 */
  @State customColors: Record<string, string> = {};
  private currentWeek: number = 1;
  // ── 拖拽移动单次课（系统拖拽：长按课程块 → 拖到目标格子 → 松手）──
  /** 正在拖的课程原始 id（空 = 没在拖） */
  private dragBaseId: string = '';
  private dragWeekday: number = 0;
  private dragStart: number = 0;
  private dragEnd: number = 0;
  /** 拖拽刚结束：松手会补一次 click，用它挡掉详情弹窗 */
  private dragJustEnded: boolean = false;
  /** 列的实测宽度与顶部 y（vp，相对窗口），落点换算用 */
  private colW: number = 0;
  private colTop: number = 0;
  /** 全局学期广播（首页顶栏切换学期时同步本页） */
  @StorageProp('currentTermId') @Watch('onGlobalTermChanged') currentTermId: string = '';
  /** 横屏标记（平板横屏下左列周数选择 + 右列课程表） */
  @State isLandscape: boolean = false;
  /** 平板（大屏）标记：屏幕宽度 ≥600vp；竖屏时课程表底部显示点阵周次（手机不显示） */
  @State isTablet: boolean = false;
  private landscapeListener: mediaquery.MediaQueryListener | null = null;
  /** 窗口宽度断点监听（PC 窗口缩放时切换布局） */
  private wideListener: mediaquery.MediaQueryListener | null = null;
  /** 当前窗口是否横向 / 是否宽 ≥ 600vp（两者组合出布局判定） */
  private landscapeMq: boolean = false;
  private wideMq: boolean = false;

  // ─────────────────── 课表渲染缓存（memo） ───────────────────
  // 为什么要有这一层：coursesOfDay / coursesOfNextWeek / weekdays / noScheduleCourses /
  // weekCourseCount / isDotFilled 都是"全量遍历 courses"的函数，却在一次 build 里被反复调用
  // （7 个日列各调 2 次、表头 3 次、点阵 20 周 × 5 行 × 7 天 = 700 次）。
  // 40 门课的课表单帧要扫几千次数组，滚动手势和切周动画都在这里掉帧。
  //
  // 失效判定用「courses 引用 + cfg 引用 + 当前周 + 学期总周数」：
  // courses 全工程只有整体赋值（没有 push/splice 就地改），cfg 只在保存设置时重新 load，
  // 四项任一变化才重建；引用比较即使在某些运行时返回新包装对象，也只是退化成每次重算，
  // 不影响正确性。
  private memoSrc: CourseItem[] | null = null;
  private memoCfg: ScheduleConfig | null = null;
  private memoViewWeek: number = -1;
  private memoTermWeeks: number = -1;
  /** 本周课程，按 weekday 索引（1..7；索引 0 不用） */
  private memoDay: CourseItem[][] = [];
  /** 下周课程（仅本周没有的位置），按 weekday 索引 */
  private memoNext: CourseItem[][] = [];
  /** 实际显示的星期列：5 列或 7 列 */
  private memoWeekdays: number[] = [];
  /** 无固定时间地点的课程 */
  private memoNoSched: CourseItem[] = [];
  /** 本周上课节数合计 */
  private memoWeekCount: number = 0;
  /** 点阵位图：索引 = (week-1)*35 + (day-1)*5 + row（row 0..4，对应 1-2 / 3-4 … 节） */
  private memoDots: boolean[] = [];
  /** 网格线样式缓存（见 gridBorderStyle：一帧内被 105 个空格子各问一次） */
  private memoGridCfg: ScheduleConfig | null = null;
  private memoGridBorder: BorderOptions | null = null;
  /** 本周时间冲突：课程 id → 与之冲突的课名（多门用「、」连接） */
  private memoConflict: Record<string, string> = {};
  /** 各节次的起止分钟数（从 SectionUtil.list 预先换算，避免每帧对每节 split 字符串） */
  private memoSecStart: number[] = [];
  private memoSecEnd: number[] = [];

  /**
   * 重建渲染缓存（命中直接返回）。所有课表数据读取都先过这里。
   * 与旧实现逐字段等价：
   *  - 无固定时间的课**照旧**参与格子分配（旧 coursesOfDay 也没排除它们，只排除越界节次）；
   *  - weekend 列的存在性按"整个学期任意周有周末课"判定，不是只看本周；
   *  - 越界节次（> 配置节数）既不画格子也不计入本周节数。
   */
  private ensureMemo(): void {
    const termWeeks: number = this.currentTerm().totalWeeks;
    if (this.memoSrc === this.courses && this.memoCfg === this.cfg
      && this.memoViewWeek === this.viewWeek && this.memoTermWeeks === termWeeks) {
      return;
    }
    this.memoSrc = this.courses;
    this.memoCfg = this.cfg;
    this.memoViewWeek = this.viewWeek;
    this.memoTermWeeks = termWeeks;

    const maxSec: number = SectionUtil.count(this.cfg);
    const cur: number = this.viewWeek;
    const nextW: number = cur + 1;
    const hasNext: boolean = nextW <= termWeeks;
    const day: CourseItem[][] = [];
    const next: CourseItem[][] = [];
    for (let d: number = 0; d <= 7; d++) {
      day.push([]);
      next.push([]);
    }
    const noSched: CourseItem[] = [];
    let weekCount: number = 0;
    let hasSat: boolean = false;
    let hasSun: boolean = false;
    const dotLen: number = termWeeks > 0 ? termWeeks * 35 : 0;
    const dots: boolean[] = [];
    for (let i: number = 0; i < dotLen; i++) {
      dots.push(false);
    }

    for (const c of this.courses) {
      if (c.noSchedule) {
        noSched.push(c);
      }
      // 周末列存在性：整个学期任意周出现即算（旧 hasWeekendCourse 口径）
      if (c.weekday === 6) {
        hasSat = true;
      } else if (c.weekday === 7) {
        hasSun = true;
      }
      // 越界节次：不画格子、不计节数（与旧实现一致）
      if (c.startSection > maxSec || c.endSection > maxSec) {
        continue;
      }
      const inCur: boolean = c.weeks.includes(cur);
      if (inCur) {
        if (!c.noSchedule) {
          weekCount += c.endSection - c.startSection + 1;
        }
        if (c.weekday >= 1 && c.weekday <= 7) {
          day[c.weekday].push(c);
        }
      } else if (hasNext && c.weekday >= 1 && c.weekday <= 7 && c.weeks.includes(nextW)) {
        next[c.weekday].push(c);
      }
      // 点阵位图：每门课把它覆盖的「周 × 星期 × 节段行」一次点亮，
      // 避免渲染点阵时 700 次调用每次都重新扫全课程
      if (c.weekday >= 1 && c.weekday <= 7 && c.startSection >= 1 && c.endSection >= c.startSection && dotLen > 0) {
        const r0: number = Math.max(0, Math.floor((c.startSection - 1) / 2));
        const r1: number = Math.min(4, Math.floor((c.endSection - 1) / 2));
        for (const w of c.weeks) {
          if (w < 1 || w > termWeeks) {
            continue;
          }
          const base: number = (w - 1) * 35 + (c.weekday - 1) * 5;
          for (let r: number = r0; r <= r1; r++) {
            dots[base + r] = true;
          }
        }
      }
    }

    const wd: number[] = [1, 2, 3, 4, 5];
    if (this.cfg.showWeekend || hasSat) {
      wd.push(6);
    }
    if (this.cfg.showWeekend || hasSun) {
      wd.push(7);
    }

    // 时间冲突：同一天里两门课的节次区间有交集。
    // 每日课数通常个位数，两两比较可忽略；同名课的多时间段不算冲突（同一门课排了两段很常见）。
    const conflict: Record<string, string> = {};
    for (let d: number = 1; d <= 7; d++) {
      const list: CourseItem[] = day[d];
      if (list.length < 2) {
        continue;
      }
      for (let i: number = 0; i < list.length; i++) {
        for (let j: number = i + 1; j < list.length; j++) {
          const a: CourseItem = list[i];
          const b: CourseItem = list[j];
          if (a.name === b.name) {
            continue;
          }
          if (a.startSection <= b.endSection && b.startSection <= a.endSection) {
            conflict[a.id] = conflict[a.id] === undefined ? b.name : `${conflict[a.id]}、${b.name}`;
            conflict[b.id] = conflict[b.id] === undefined ? a.name : `${conflict[b.id]}、${a.name}`;
          }
        }
      }
    }

    this.memoDay = day;
    this.memoNext = next;
    this.memoNoSched = noSched;
    this.memoWeekCount = weekCount;
    this.memoWeekdays = wd;
    this.memoDots = dots;
    this.memoConflict = conflict;

    // 节次起止分钟数一并算好：时间线每 30 秒要按当前时刻做插值，
    // 时间列也要判断"现在上的是第几节"，都不该每帧重新 split "HH:MM"
    const sections: SectionTime[] = SectionUtil.list(this.cfg);
    const sm: number[] = [];
    const em: number[] = [];
    for (const s of sections) {
      sm.push(DateUtil.minutesOf(s.start));
      em.push(DateUtil.minutesOf(s.end));
    }
    this.memoSecStart = sm;
    this.memoSecEnd = em;
  }

  /**
   * 此刻在第几节（1-based；课间 / 不在本周 / 已放学返回 0）
   *
   * 原来这里还负责算时间线纵坐标（nowLineY），时间线取消后只剩"第几节"，
   * 但仍要缓存：build 里时间条每个节次都问一次，不缓存就是 O(节数) 次比较。
   */
  private currentSection(): number {
    // 缓存键必须带上"是否本周"：单看 nowMin 的话，同一分钟内左右翻周仍会命中旧值
    const key: number = this.nowMin * 2 + (this.viewWeek === this.currentWeek ? 1 : 0);
    if (this.curSecCache === key) {
      return this.curSecVal;
    }
    let v: number = 0;
    if (this.nowMin >= 0 && this.viewWeek === this.currentWeek) {
      this.ensureMemo();
      const n: number = this.memoSecStart.length;
      for (let i: number = 0; i < n; i++) {
        if (this.nowMin >= this.memoSecStart[i] && this.nowMin <= this.memoSecEnd[i]) {
          v = i + 1;
          break;
        }
      }
    }
    this.curSecCache = key;
    this.curSecVal = v;
    return v;
  }

  /** 指定时刻落在第几节（纯计算，供定时器判断"是否跨节"，不碰状态） */
  private sectionAt(now: number): number {
    if (now < 0 || this.viewWeek !== this.currentWeek) {
      return 0;
    }
    this.ensureMemo();
    const n: number = this.memoSecStart.length;
    for (let i: number = 0; i < n; i++) {
      if (now >= this.memoSecStart[i] && now <= this.memoSecEnd[i]) {
        return i + 1;
      }
    }
    return 0;
  }

  /**
   * 起"现在几点"定时器（30 秒一跳）。
   * 时间线取消后 nowMin 只剩一个消费者：左侧时间条的当前节次高亮。
   * 每月 30 秒无条件写 @State 会让整张课表（7 列 × 节数格）重建一次，
   * 而绝大多数 tick 并不会跨节 —— 所以先算节次，只有真的换节才提交状态。
   */
  private startNowTicker(): void {
    this.nowMin = DateUtil.minutesOfNow();
    this.curSecCache = -2;
    this.nowMinRaw = this.nowMin;
    if (this.nowTimer !== -1) {
      clearInterval(this.nowTimer);
    }
    this.nowTimer = setInterval(() => {
      const v: number = DateUtil.minutesOfNow();
      const wasIn: number = this.sectionAt(this.nowMinRaw);
      this.nowMinRaw = v;
      const nowIn: number = this.sectionAt(v);
      if (nowIn !== wasIn || (this.nowMin < 0 && v >= 0)) {
        this.nowMin = v;
      }
    }, 30000);
  }

  /** 该课程本周与谁冲突（空串 = 不冲突） */
  private conflictOf(c: CourseItem): string {
    this.ensureMemo();
    return this.memoConflict[c.id] ?? '';
  }

  /** 页面出现：计算当前周次并加载课表 + 恢复设置 */
  aboutToAppear(): void {
    // 学期档案页可能在页面挂载前就写了 pendingTermId（Tabs 保活时本页不再走 aboutToAppear，
    // 那种情况靠 @Watch 兜住；这里处理"刚挂载就带着目标学期"的一次性场景）
    if (AppState.pendingTermId.length > 0) {
      this.wantTermId = AppState.pendingTermId;
      AppState.pendingTermId = '';
    }
    // 恢复设置
    this.scheduleBg = DataStore.getScheduleBg();
    this.cfg = ScheduleConfig.load();
    this.customColors = this.loadCustomColors();
    if (AppState.mockCurrentWeek > 0) {
      this.currentWeek = AppState.mockCurrentWeek;
    } else {
      const week: number = DateUtil.weekOfTerm(AppState.term, new Date());
      this.currentWeek = week < 1 ? 1 : week;
    }
    this.viewWeek = this.currentWeek;
    this.customTermStart = AppState.term.startDate;
    this.termStartMode = DataStore.termStartMode();
    // 注册全局学期切换监听（首页顶栏切换后立即同步本页）
    AppState.registerTermListener('schedule', () => {
      this.onGlobalTermChanged();
    });
    this.load();
    // 平板适配：半模态面板宽度（≥600vp 视为平板，加宽并水平居中；手机保持全宽）
    try {
      const d = display.getDefaultDisplaySync();
      const screenVp: number = this.getUIContext().px2vp(d.width);
      this.isTablet = screenVp >= 600;
      this.sheetWidth = screenVp >= 600 ? `${Math.min(Math.round(screenVp * 0.7), 840)}vp` : '100%';
    } catch (e) {
      this.isTablet = false;
      this.sheetWidth = '100%';
    }
    // 首页"下次课"点击跳转：自动打开对应课程详情
    this.consumePendingCourse();
    this.listenLandscape();
    // 时间线：进入页面先取一次，之后 30 秒一跳
    this.startNowTicker();
  }

  /** 消费首页传来的待打开课程：置空 pendingCourse 并打开对应课程详情面板 */
  private consumePendingCourse(): void {
    const pc: CourseItem | null = AppState.pendingCourse;
    if (pc !== null && pc.id.length > 0) {
      AppState.pendingCourse = null;
      this.selected = pc;
      // 双保险：onDisappear 已复位，但首页跳转是"外部触发"，不能让上一位用户的编辑态串进来
      this.editMode = false;
      this.addMode = false;
      this.showSheet = true;
    }
  }

  /** 二次及以后点击（本页已被 Tabs 保活）：pendingCourseTick 自增触发，同样消费一次 */
  onPendingCourseTick(): void {
    this.consumePendingCourse();
  }

  /** 首页顶栏切换学期（JwApi.setTerm 广播 currentTermId）后同步本页课表：直接用新学期重载课表 */
  private async onGlobalTermChanged(): Promise<void> {
    // 同步 selectedTermIndex 到 AppState.term.id（纠正任何错位）
    const id: string = AppState.term.id;
    for (let i: number = 0; i < this.terms.length; i++) {
      if (this.terms[i].id === id) {
        this.selectedTermIndex = i;
        break;
      }
    }
    // 应用「自定义开学时间」覆盖到当前选中项（影响日期标签/周次映射）
    if (this.terms[this.selectedTermIndex]) {
      this.terms[this.selectedTermIndex] = JwApi.applyCustomStart(this.terms[this.selectedTermIndex]);
    }
    this.customTermStart = this.terms[this.selectedTermIndex]?.startDate ?? AppState.term.startDate;
    // 清空旧课表 + 强制按 AppState.term 重载（不依赖缓存，避免与新学期混淆）
    this.courses = [];
    this.loading = true;
    try {
      const list: CourseItem[] = await JwApi.getCoursesSmart(AppState.term.id, false);
      this.courses = list;
      const week: number = DateUtil.weekOfTerm(AppState.term, new Date());
      this.currentWeek = week < 1 ? 1 : week;
      this.viewWeek = this.currentWeek;
    } catch (e) {
      // ignore
    } finally {
      this.loading = false;
    }
  }

  /** 设置面板修改/清除自定义开学时间：持久化 + 实时刷新周次映射 */
  private onTermStartChanged(date: string): void {
    const id: string = AppState.term.id;
    DataStore.setCustomTermStart(id, date);
    // 开学日变化 → 基线记忆失效，重新解析（自定义 > 校历 > 映射表 > 规则）
    TermBase.invalidate();
    const start: string = TermBase.resolve(id).startDate;
    const cur: TermInfo = AppState.term;
    const term: TermInfo = { id: cur.id, label: cur.label, startDate: start, totalWeeks: cur.totalWeeks };
    if (this.terms[this.selectedTermIndex]) {
      const t: TermInfo = this.terms[this.selectedTermIndex];
      this.terms[this.selectedTermIndex] = { id: t.id, label: t.label, startDate: start, totalWeeks: t.totalWeeks };
    }
    // 经 JwApi.setTerm 统一设置：写 current_term_id 并广播 currentTermId，课表/首页/卡片一起换周次
    JwApi.setTerm(term);
    this.customTermStart = start;
    // 开学日变化影响周次映射，重新计算当前周
    const week: number = DateUtil.weekOfTerm(term, new Date());
    this.currentWeek = week < 1 ? 1 : week;
    this.viewWeek = this.currentWeek;
    // 周次变了 → 桌面卡片的「第 N 周 / 今明课表」立即重推
    FormRefresh.refreshAll('term-start').catch((_e: Object) => {
    });
  }

  /**
   * 设置面板切换开学时间来源：
   *  - 'custom'：若该学期尚无自定义日，把当前显示值落盘（选中即生效）；此后**每次同步课程表都沿用自定义日**
   *  - 'auto'：自定义日保留但不生效，开学日回到教务系统的默认推算值
   */
  private onTermStartModeChanged(mode: string): void {
    this.termStartMode = mode;
    DataStore.setTermStartMode(mode);
    TermBase.invalidate();
    const id: string = AppState.term.id;
    if (mode === 'custom' && DataStore.getCustomTermStart(id).length === 0) {
      const cur: string = this.customTermStart.length > 0 ? this.customTermStart : TermBase.resolve(id).startDate;
      DataStore.setCustomTermStart(id, cur);
    }
    const base: TermInfo = {
      id: id,
      label: AppState.term.label,
      startDate: mode === 'custom'
        ? (DataStore.getCustomTermStart(id).length > 0 ? DataStore.getCustomTermStart(id) : TermBase.resolve(id).startDate)
        : TermBase.resolve(id).startDate,
      totalWeeks: AppState.term.totalWeeks
    };
    const term: TermInfo = JwApi.applyCustomStart(base);
    AppState.term = term;
    if (this.terms[this.selectedTermIndex]) {
      const t: TermInfo = this.terms[this.selectedTermIndex];
      this.terms[this.selectedTermIndex] = { id: t.id, label: t.label, startDate: term.startDate, totalWeeks: t.totalWeeks };
    }
    this.customTermStart = term.startDate;
    const week: number = DateUtil.weekOfTerm(term, new Date());
    this.currentWeek = week < 1 ? 1 : week;
    this.viewWeek = this.currentWeek;
    // 来源切换可能改变基线日期 → 卡片同步重推
    FormRefresh.refreshAll('term-mode').catch((_e: Object) => {
    });
  }

  /** 后台刷新完成：只把磁盘上的新课表读进来（不发请求，避免与刷新链路重复） */
  private onRefreshTick(): void {
    const t: TermInfo = this.terms[this.selectedTermIndex] ?? AppState.term;
    const cached: CourseItem[] = JwApi.loadCachedCourses(t.id);
    if (cached.length > 0) {
      this.courses = cached;
    }
  }

  /** 网络恢复：重跑 load()（先读缓存再按需请求，不会重复打接口） */
  private onNetBack(): void {
    if (!this.netOnline) {
      return;
    }
    this.load();
  }

  private async load(): Promise<void> {
    // ★ loading 的语义只能是「**没有任何东西可显示**」：进页面时已有课表（切学期/回前台重入）
    //   就别点亮，否则靠渲染层的 `courses.length === 0` 兜住才不会闪骨架屏 —— 不能依赖下游。
    this.loading = this.courses.length === 0;
    // 提到 try 之外：catch 分支也要知道当前选的是哪个学期，才能读对应缓存
    let term: TermInfo = this.terms[this.selectedTermIndex] ?? AppState.term;
    try {
      if (this.terms.length === 0) {
        this.terms = await JwApi.getTerms();
        // 默认选中当前学期（最新学年第一学期，terms[0]）
        this.selectedTermIndex = 0;
        for (let i = 0; i < this.terms.length; i++) {
          if (this.terms[i].id === AppState.term.id) {
            this.selectedTermIndex = i;
            break;
          }
        }
        // 应用「自定义开学时间」覆盖到当前选中项（影响日期标签/周次映射）
        if (this.terms[this.selectedTermIndex]) {
          this.terms[this.selectedTermIndex] = JwApi.applyCustomStart(this.terms[this.selectedTermIndex]);
        }
        this.customTermStart = this.terms[this.selectedTermIndex]?.startDate ?? AppState.term.startDate;
      }
      term = this.terms[this.selectedTermIndex] ?? AppState.term;
      // 先展示缓存（有则立即上屏，避免空白）
      // 缓存按学期隔离：切到历史学期时读到的是该学期自己的课表，不会串成本学期的
      const cached: CourseItem[] = JwApi.loadCachedCourses(term.id);
      if (cached.length > 0) {
        this.courses = cached;
        // 缓存已上屏 ⇒ 不再需要骨架屏（数据层「先上屏、网络后台跑」）
        this.loading = false;
      }
      // 每天只自动查询识别一次：当天已有成功记录时 getCoursesSmart 直接返回缓存，不再请求教务系统
      const fresh: CourseItem[] = await JwApi.getCoursesSmart(term.id, false);
      if (fresh.length > 0) {
        this.courses = fresh;
      } else {
        // 接口返回空才回落到该学期自己的缓存
        const cachedFallback: CourseItem[] = JwApi.loadCachedCourses(term.id);
        if (cachedFallback.length > 0) {
          this.courses = cachedFallback;
        }
      }
    } catch (e) {
      // 网络异常时保持该学期缓存（不要回落到全局键，否则历史学期会显示成本学期课表）
      const cached: CourseItem[] = JwApi.loadCachedCourses(term.id);
      if (cached.length > 0) {
        this.courses = cached;
      }
    } finally {
      this.loading = false;
      this.rebuildNoteKeys();
      this.refreshShareBanner();
      this.applyWantedTerm();
    }
  }

  /** 刷新「正在显示导入课表」横幅状态（导入/恢复后也会调） */
  private refreshShareBanner(): void {
    this.shareOn = CourseOverlay.shareOn();
    const st: ShareScheduleStore | null = this.shareOn ? CourseOverlay.loadShare() : null;
    this.shareLabel = st !== null ? st.termLabel : '';
  }

  /** 学期档案页跳转过来：定位到指定学期 */
  onPendingTermTick(): void {
    const tid: string = AppState.pendingTermId;
    if (tid.length === 0) {
      return;
    }
    AppState.pendingTermId = '';
    this.wantTermId = tid;
    this.applyWantedTerm();
  }

  /**
   * 应用待定位学期。terms 可能还没拉到（冷启动直达），所以 load() 结束也会调一次；
   * 先清标记再 load()，避免 load → apply → load 自递归。
   */
  private applyWantedTerm(): void {
    if (this.wantTermId.length === 0 || this.terms.length === 0) {
      return;
    }
    const want: string = this.wantTermId;
    this.wantTermId = '';
    for (let i: number = 0; i < this.terms.length; i++) {
      if (this.terms[i].id === want) {
        if (i !== this.selectedTermIndex) {
          this.selectedTermIndex = i;
          this.load();
        }
        return;
      }
    }
  }

  /** 当前选中的学期对象 */
  private currentTerm(): TermInfo {
    return this.terms[this.selectedTermIndex] ?? AppState.term;
  }

  /**
   * 刷新按钮：强制重新查询识别课表（忽略"每天一次"限制），并同步更新原文件与周次。
   * 图标旋转 360° 作为反馈；失败时提示并可继续用缓存。
   */
  private async refreshCourses(): Promise<void> {
    if (this.refreshingCourses) {
      return;
    }
    this.refreshingCourses = true;
    this.getUIContext().animateTo({ duration: 620, curve: Curve.EaseInOut }, () => {
      this.refreshAngle += 360;
    });
    const term: TermInfo = this.currentTerm();
    try {
      const list: CourseItem[] = await JwApi.getCoursesSmart(term.id, true);
      if (list.length > 0) {
        this.courses = list;
      }
      const week: number = DateUtil.weekOfTerm(term, new Date());
      this.currentWeek = week < 1 ? 1 : week;
      this.getUIContext().getPromptAction().showToast({
        message: list.length > 0 ? `课表已更新（${list.length} 节）` : '教务系统暂无课表数据'
      });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: T('刷新失败，请检查网络后重试') });
    } finally {
      this.refreshingCourses = false;
    }
  }

  /** 导出日历前确认：整学期逐周写入会产生较多事件，且重复导出会重复写入。
   *  同时提供「每节课课前提醒」选择（不提醒 / 提前 10 分钟 / 提前 30 分钟）。 */
  private confirmExportCalendar(): void {
    if (this.exportingCalendar) {
      return;
    }
    if (this.courses.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: T('暂无课表数据，先刷新课表') });
      return;
    }
    AlertDialog.show({
      title: T('导出到系统日历'),
      message: `将把「${this.currentTerm().label}」的 ${this.courses.length} 门课按周次逐条写入系统日历（共约 ${this.estimateEventCount()} 条日程）。\n\n选择提醒方式（每节课都会提醒）：\n· 不提醒：只写日程，不弹通知\n· 提前 10 / 30 分钟：系统日历到点通知\n\n注意：重复导出会产生重复日程，请勿多次导出同一学期。`,
      autoCancel: true,
      alignment: DialogAlignment.Center,
      buttons: [
        {
          value: T('不提醒'),
          action: () => {
            this.doExportCalendar(0);
          }
        },
        {
          value: T('提前10分钟'),
          fontColor: $r('app.color.brand'),
          action: () => {
            this.doExportCalendar(10);
          }
        },
        {
          value: T('提前30分钟'),
          fontColor: $r('app.color.brand'),
          action: () => {
            this.doExportCalendar(30);
          }
        }
      ]
    });
  }

  /** 预估写入事件条数（排除无时段课程与越界周次） */
  private estimateEventCount(): number {
    let n: number = 0;
    for (const c of this.courses) {
      if (c.noSchedule) {
        continue;
      }
      for (const w of c.weeks) {
        if (w >= 1 && w <= this.currentTerm().totalWeeks) {
          n++;
        }
      }
    }
    return n;
  }

  /** 执行导出：逐门课 × 周次写入系统日历（含课前提醒） */
  private async doExportCalendar(reminderMin: number = 0): Promise<void> {
    if (this.exportingCalendar) {
      return;
    }
    this.exportingCalendar = true;
    const reminder: number[] = reminderMin > 0 ? [reminderMin] : [];
    this.getUIContext().getPromptAction().showToast({
      message: reminderMin > 0 ? `正在写入系统日历（每节课提前 ${reminderMin} 分钟提醒）…` : '正在写入系统日历…'
    });
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const n: number = await CalendarExport.exportSchedule(ctx, this.currentTerm(), this.courses, reminder);
      DataStore.put('course_reminder_min', `${reminderMin}`);
      const tip: string = reminderMin > 0 ? `已写入 ${n} 条日程，每节课提前 ${reminderMin} 分钟提醒` : `已写入 ${n} 条日程，打开「日历」即可查看`;
      this.getUIContext().getPromptAction().showToast({ message: tip });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: T('导出失败，请确认已授予日历权限后重试') });
    } finally {
      this.exportingCalendar = false;
    }
  }

  /** 课程详情 sheet 中的"上课时间"行内容 */
  private selectedTimeText(): string {
    const startSec: number = this.selected.startSection;
    const endSec: number = this.selected.endSection;
    const period: string = SectionUtil.period(startSec);
    const dateLabel: string = `${Const.WEEK_LABELS[this.selected.weekday - 1]}（${DateUtil.formatCn(this.dateOf(this.selected.weekday))}）`;
    return `${dateLabel} ${period} 第 ${startSec}-${endSec} 节（${SectionUtil.rangeText(this.cfg, startSec, endSec)}）`;
  }

  /** 取某星期几当天（当前周）的课程列表（走 ensureMemo 缓存，见字段区说明） */
  private coursesOfDay(weekday: number): CourseItem[] {
    this.ensureMemo();
    return this.memoDay[weekday] ?? [];
  }

  /** 取某星期几"下周"的课程（灰色半透明预览，只显示本周没有的位置避免重叠） */
  private coursesOfNextWeek(weekday: number): CourseItem[] {
    this.ensureMemo();
    return this.memoNext[weekday] ?? [];
  }

  /**
   * 课程块的 ForEach key。
   *
   * 平时就是「星期 + 课程 id」；只有 id 重复时才补下标。
   * 教务偶发「同一门课同一时段、教室不同」的两条记录 —— 它们的 id 相同
   * （`mapCourse` 的 id 是 name_teacher_星期_节次，不含教室），
   * ForEach 拿到重复 key 会**复用节点**：后一张卡的属性覆盖前一张，
   * 表现为「格子里只剩一门课、点开却是另一门」。补下标让两者各自成节点。
   *
   * 只在真重复时才加后缀，是为了避免正常课表因为多了一下标、
   * 删掉某节课就让同一天后面所有课块全部重建（视觉上闪一下）。
   */
  private cellKey(list: CourseItem[], weekday: number, course: CourseItem, idx: number,
    prefix: string): string {
    for (let i: number = 0; i < list.length; i++) {
      if (i !== idx && list[i].id === course.id) {
        return `${prefix}${weekday}-${course.id}-${idx}`;
      }
    }
    return `${prefix}${weekday}-${course.id}`;
  }

  // ─────────────────── 课表图片（离屏渲染导出） ───────────────────

  /**
   * 计算分享图版式：节数取"本周实际用到的最大节次"（最少 8 节，最多用户配置总节数），
   * 避免整张图下半截全是空格子；格高取用户设置并夹在 48~64vp 之间，保证文字不挤/图不过长。
   */
  private prepareShareLayout(): void {
    const maxSec: number = SectionUtil.count(this.cfg);
    let used: number = 0;
    const days: number[] = this.weekdays();
    for (const wd of days) {
      for (const c of this.coursesOfDay(wd)) {
        if (c.endSection > used) {
          used = c.endSection;
        }
      }
    }
    const n: number = Math.min(maxSec, Math.max(8, used));
    this.shareSecCount = n > 0 ? n : 8;
    this.shareCellHv = Math.max(48, Math.min(this.cfg.cellHeight, 64));
  }

  /** 分享图节次列表（1..shareSecCount），ForEach 需要变量 */
  private shareSectionList(): number[] {
    const out: number[] = [];
    for (let i: number = 1; i <= this.shareSecCount; i++) {
      out.push(i);
    }
    return out;
  }

  /** 分享图格高 */
  private shareCellH(): number {
    return this.shareCellHv;
  }

  /** 分享图网格总高 */
  private shareGridH(): number {
    return this.shareSecCount * this.shareCellHv;
  }

  /** 课程块在分享图中的纵向偏移（首节对齐格子上沿，留 2vp 内边距） */
  private shareBlockTop(course: CourseItem): number {
    return (course.startSection - 1) * this.shareCellHv + 2;
  }

  /** 课程块高度（跨节数 × 格高 - 4vp 间隙，末节越界时按可见范围截断） */
  private shareBlockH(course: CourseItem): number {
    const end: number = course.endSection > this.shareSecCount ? this.shareSecCount : course.endSection;
    const span: number = end - course.startSection + 1;
    return (span > 0 ? span : 1) * this.shareCellHv - 4;
  }

  /** 分享图星期副标题：几月几日 */
  private shareDayDate(weekday: number): string {
    return DateUtil.formatCn(this.dateOf(weekday));
  }

  /** 分享图日期区间：周一 ~ 周日 */
  private shareWeekRange(): string {
    return `${DateUtil.formatCn(this.dateOf(1))} - ${DateUtil.formatCn(this.dateOf(7))}`;
  }

  /** 分享图导出时间戳 */
  private shareStamp(): string {
    const d: Date = new Date();
    return `${d.getFullYear()}/${d.getMonth() + 1}/${d.getDate()}`;
  }

  /** 本周课程块数（不含无时间课程） */
  private shareCourseCount(): number {
    let n: number = 0;
    const days: number[] = this.weekdays();
    for (const wd of days) {
      n += this.coursesOfDay(wd).length;
    }
    return n;
  }

  /** 本周总节数（同一门课跨 N 节算 N 节） */
  private shareSectionSum(): number {
    let n: number = 0;
    const days: number[] = this.weekdays();
    for (const wd of days) {
      for (const c of this.coursesOfDay(wd)) {
        n += c.endSection - c.startSection + 1;
      }
    }
    return n;
  }

  /** 无时间课程名单文案（最多 4 门，超出显示"等 N 门"） */
  private shareNoScheduleText(): string {
    const list: CourseItem[] = this.noScheduleCourses();
    if (list.length === 0) {
      return '';
    }
    const names: string[] = [];
    const max: number = 4;
    for (let i: number = 0; i < list.length && i < max; i++) {
      names.push(list[i].name);
    }
    const tail: string = list.length > max ? ` 等 ${list.length} 门` : '';
    return `未排时间：${names.join('、')}${tail}`;
  }

  /**
   * 打开导出工坊（参数 + 实时预览同屏），课表图片的唯一导出口。
   * 版式走离屏渲染（7 列 × 15 节远超屏幕高度，组件快照会被截断），
   * 配色全走 hex（COURSE_BG_HEX / colorOf + 亮度自动黑/白），离屏渲染进程里 $r 资源不可靠。
   */
  private openExportStudio(): void {
    if (this.courses.length === 0) {
      Notify.warn(this.getUIContext(), T('暂无课表数据，先刷新课表'));
      return;
    }
    // 离屏渲染不会跑页面生命周期：版式参数（节次数 / 格高）必须在这里先算好
    this.prepareShareLayout();
    this.showExportStudio = true;
  }

  /** 导出文件名前缀 */
  private exportFilePrefix(): string {
    const term: TermInfo = this.currentTerm();
    return `课表_${term.label}_第${this.viewWeek}周`;
  }

  /** 工坊底部提示 */
  private exportHint(): string {
    let on: number = 0;
    if ((this.shareBits & SH_HEAD_SUB) !== 0) {
      on++;
    }
    if ((this.shareBits & SH_STATS) !== 0) {
      on++;
    }
    if ((this.shareBits & SH_FOOTER) !== 0) {
      on++;
    }
    return on === 0
      ? T('只导出网格本身（无周次、统计与署名）')
      : T('已选 {0} / 3 项 · 改完即时更新预览', on);
  }

  /** 切换某个展示位 */
  private toggleShareBit(bit: number): void {
    const next: number = (this.shareBits & bit) !== 0
      ? (this.shareBits & ~bit) : (this.shareBits | bit);
    this.shareBits = next & SH_ALL;
    this.exportRev++;
  }

  private bitLabelOf(bit: number): string {
    if (bit === SH_HEAD_SUB) {
      return T('顶部周次信息');
    }
    if (bit === SH_STATS) {
      return T('底部本周统计');
    }
    return T('页脚署名');
  }

  private bitDescOf(bit: number): string {
    if (bit === SH_HEAD_SUB) {
      return T('「学期 · 第 N 周」与日期范围');
    }
    if (bit === SH_STATS) {
      return T('本周门数 / 节数 · 未排时间课程');
    }
    return T('南依助手 · 课程表');
  }

  /** 工坊参数面板 */
  @Builder
  exportParams() {
    Column() {
      Row() {
        Text(T('图片里包含哪些内容'))
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.shareBits === SH_ALL ? T('清空') : T('全选'))
          .fontSize(12)
          .fontColor($r('app.color.brand'))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .border({ width: 1, color: $r('app.color.brand') })
          .borderRadius(12)
          .margin({ left: 10 })
          .maxLines(1)
          .onClick(() => {
            this.shareBits = this.shareBits === SH_ALL ? 0 : SH_ALL;
            this.exportRev++;
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 4, right: 4, top: 2, bottom: 6 })

      ExportCheckRow({
        title: this.bitLabelOf(SH_HEAD_SUB),
        desc: this.bitDescOf(SH_HEAD_SUB),
        checked: (this.shareBits & SH_HEAD_SUB) !== 0,
        divider: true,
        onToggle: (): void => {
          this.toggleShareBit(SH_HEAD_SUB);
        }
      })
      ExportCheckRow({
        title: this.bitLabelOf(SH_STATS),
        desc: this.bitDescOf(SH_STATS),
        checked: (this.shareBits & SH_STATS) !== 0,
        divider: true,
        onToggle: (): void => {
          this.toggleShareBit(SH_STATS);
        }
      })
      ExportCheckRow({
        title: this.bitLabelOf(SH_FOOTER),
        desc: this.bitDescOf(SH_FOOTER),
        checked: (this.shareBits & SH_FOOTER) !== 0,
        divider: false,
        onToggle: (): void => {
          this.toggleShareBit(SH_FOOTER);
        }
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 4, right: 4 })
  }

  /** 工坊渲染目标：导出前先按当前周重算版式（离屏渲染不跑 aboutToAppear） */
  @Builder
  exportCard() {
    this.scheduleShareCard()
  }

  /** 分享菜单：图片 / 口令 / 日历 */
  @Builder
  shareMenu() {
    Menu() {
      MenuItem({ content: T('生成课表图片') })
        .onClick(() => {
          this.openExportStudio();
        })
      MenuItem({ content: T('分享课表口令') })
        .onClick(() => {
          this.showShareSheet = true;
        })
      MenuItem({ content: T('导出到系统日历') })
        .onClick(() => {
          this.confirmExportCalendar();
        })
    }
  }

  /** 课程查找面板（bindSheet 半屏）：按课程名/教师名过滤，点结果直接跳到那一格 */
  @Builder
  searchSheet() {
    MaterialSheetPanel({
      panelRadius: 20,
      panelPadding: 0,
      panelTitle: T('查找课程'),
      panelShowClose: true,
      panelOnClose: (): void => {
        this.showSearchSheet = false;
      }
    }) {
      Column() {
        Row() {
          Image($r('app.media.doc_text_badge_magnifyingglass'))
            .width(16)
            .height(16)
            .fillColor($r('app.color.text_tertiary'))
            .margin({ right: 6 })
          TextInput({ placeholder: T('课程名或教师名'), text: this.searchKw })
            .layoutWeight(1)
            .height(36)
            .fontSize(14)
            .backgroundColor(Color.Transparent)
            .onChange((v: string) => {
              this.searchKw = v;
            })
        }
        .width('100%')
        .padding({ left: 10, right: 10 })
        .borderRadius(10)
        .backgroundColor($r('app.color.bg_chip'))

        if (this.searchKw.trim().length === 0) {
          Text(T('输入课程名或教师名开始查找'))
            .fontSize(12)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 20, bottom: 20 })
        } else if (this.searchHits().length === 0) {
          Text(T('没有找到匹配的课程'))
            .fontSize(12)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 20, bottom: 20 })
        } else {
          List({ space: 6 }) {
            ForEach(this.searchHits(), (c: CourseItem) => {
              ListItem() {
                Column() {
                  Text(c.name)
                    .fontSize(14)
                    .fontColor($r('app.color.text_primary'))
                    .fontWeight(FontWeight.Medium)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                  Text(`${this.weekdayLabel(c.weekday)} 第 ${c.startSection}-${c.endSection} 节 · ${c.location.length > 0 ? c.location : '—'} · ${c.weeksText}`)
                    .fontSize(11)
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                    .margin({ top: 3 })
                }
                .alignItems(HorizontalAlign.Start)
                .width('100%')
                .padding({ left: 12, right: 12, top: 10, bottom: 10 })
                .borderRadius(10)
                .backgroundColor($r('app.color.bg_chip'))
                .onClick(() => {
                  this.locateCourse(c);
                })
              }
            }, (c: CourseItem) => `hit-${c.id}`)
          }
          .edgeEffect(EdgeEffect.Spring)
          .width('100%')
          .constraintSize({ maxHeight: 380 })
          .scrollBar(BarState.Off)
          .margin({ top: 10 })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 4, bottom: 16 })
      .alignItems(HorizontalAlign.Center)
    }
  }

  /** 分享面板（bindSheet 半屏）：口令导出 + 导入 */
  @Builder
  shareSheet() {
    MaterialSheetPanel({
      panelRadius: 20,
      panelPadding: 0,
      panelTitle: T('课表分享'),
      panelShowClose: true,
      panelOnClose: (): void => {
        this.showShareSheet = false;
      }
    }) {
      ScheduleShareSheet({
        term: this.currentTerm(),
        courses: this.courses,
        onClose: () => {
          this.showShareSheet = false;
        },
        onChanged: () => {
          this.afterShareChanged();
        }
      })
    }
  }

  /** 导入 / 恢复后：重读课表 + 推卡片 + 重排提醒（与调课保存同一条链路） */
  private afterShareChanged(): void {
    this.load();
    FormRefresh.refreshAll('share').catch((_e: Object) => {
    });
    NotifyScheduler.rescheduleAll('share').catch((_e: Object) => {
    });
  }

  /** 顶部横幅：提示当前显示的是导入课表，一键恢复本校 */
  @Builder
  importBanner() {
    Row() {
      Text(T('正在显示导入的课表'))
        .fontSize(11)
        .fontColor($r('app.color.brand'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(T('恢复本校课表'))
        .fontSize(11)
        .fontColor($r('app.color.brand'))
        .fontWeight(FontWeight.Medium)
        .padding({ left: 8 })
        .onClick(() => {
          CourseOverlay.clearShare();
          this.refreshShareBanner();
          this.afterShareChanged();
          this.getUIContext().getPromptAction().showToast({ message: T('已恢复本校课表') });
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 6, bottom: 6 })
    .backgroundColor($r('app.color.brand_light'))
  }

  /** 分享图整卡（720vp 宽，高度由内容撑开） */
  @Builder
  scheduleShareCard() {
    Column() {
      // 头部：深绿渐变（与品牌色同族，纯 hex）
      Column() {
        Row() {
          Column() {
            Text(T('课程表'))
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
            if ((this.shareBits & SH_HEAD_SUB) !== 0) {
              Text(`${this.currentTerm().label} · 第 ${this.viewWeek} 周`)
                .fontSize(12)
                .fontColor(this.exportTintSoft())
                .margin({ top: 4 })
              Text(this.shareWeekRange())
                .fontSize(10)
                .fontColor(this.exportTintSoft())
                .margin({ top: 2 })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Column() {
            Text(T('南依助手'))
              .fontSize(11)
              .fontColor(this.exportTintSoft())
            Text(this.shareStamp())
              .fontSize(9)
              .fontColor(this.exportTintFaint())
              .margin({ top: 3 })
          }
          .alignItems(HorizontalAlign.End)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
      }
      .width('100%')
      .padding({ left: 22, right: 22, top: 20, bottom: 18 })
      .linearGradient({
        angle: 135,
        colors: this.exportTintStops()
      })

      // 网格：左节次列 + 7 天列
      Row() {
        Column() {
          // 与星期表头等高占位
          Column()
            .width('100%')
            .height(34)
          ForEach(this.shareSectionList(), (sec: number) => {
            Column() {
              Text(`${sec}`)
                .fontSize(9)
                .fontColor('#9AA6B4')
            }
            .width('100%')
            .height(this.shareCellH())
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
          }, (sec: number) => `share_sec_${sec}`)
        }
        .width(22)

        ForEach(this.weekdays(), (wd: number) => {
          Column() {
            // 星期表头
            Column() {
              Text(Const.WEEK_LABELS[wd - 1])
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor('#3C4A45')
              Text(this.shareDayDate(wd))
                .fontSize(8)
                .fontColor('#9AA6B4')
                .margin({ top: 2 })
            }
            .width('100%')
            .height(34)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)

            // 网格底线 + 课程块（Stack 叠加，课程块可跨节）
            Stack({ alignContent: Alignment.TopStart }) {
              Column() {
                ForEach(this.shareSectionList(), (sec: number) => {
                  Column()
                    .width('100%')
                    .height(this.shareCellH())
                    .border({ width: { bottom: 1 }, color: '#F1F4F6' })
                }, (sec: number) => `share_line_${wd}_${sec}`)
              }
              .width('100%')

              ForEach(this.coursesOfDay(wd), (course: CourseItem, i: number) => {
                this.shareCourseBlock(course)
              }, (course: CourseItem, i: number) => `share_blk_${wd}_${course.id}_${i}`)
            }
            .width('100%')
            .height(this.shareGridH())
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          .margin({ left: 2, right: 2 })
        }, (wd: number) => `share_day_${wd}`)
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 10, bottom: 4 })
      .backgroundColor('#FFFFFF')
      .alignItems(VerticalAlign.Top)

      // 底部：统计 + 无时间课程名单 + 署名（三者各自可关，见 SH_* 常量）
      if ((this.shareBits & (SH_STATS | SH_FOOTER)) !== 0) {
      Row() {
        Column() {
          if ((this.shareBits & SH_STATS) !== 0) {
            Text(`本周 ${this.shareCourseCount()} 门课 · ${this.shareSectionSum()} 节`)
              .fontSize(10)
              .fontColor('#6B7684')
            if (this.shareNoScheduleText().length > 0) {
              Text(this.shareNoScheduleText())
                .fontSize(9)
                .fontColor('#9AA6B4')
                .margin({ top: 3 })
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        // 署名受两个开关共同控制：页面「页脚」+ 工坊「底部署名」都开才显示
        if ((this.shareBits & SH_FOOTER) !== 0 && this.exportSignOn) {
          Text(T('南依助手 · 课程表'))
            .fontSize(9)
            .fontColor('#B4BEC8')
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Bottom)
      .padding({ left: this.exportPadH(14), right: this.exportPadH(14), top: 10, bottom: 14 })
      .backgroundColor('#FFFFFF')
      }
    }
    .width(720)
    .backgroundColor('#FFFFFF')
    .borderRadius(this.exportRadius(16))
    .clip(true)
  }

  /** 分享图单个课程块：名称（2 行）+ 地点，调课派生课带「调」角标 */
  @Builder
  shareCourseBlock(course: CourseItem) {
    Column() {
      Row() {
        Text(course.name)
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.contrastText(this.colorOf(course)))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (CourseOverlay.isDerived(course)) {
          Text('调')
            .fontSize(7)
            .fontColor(this.contrastText(this.colorOf(course)))
            .opacity(0.8)
            .border({ width: 1, color: this.contrastText(this.colorOf(course)) })
            .borderRadius(3)
            .padding({ left: 2, right: 2 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      if (course.location.length > 0) {
        Text(`@ ${course.location}`)
          .fontSize(8)
          .fontColor(this.contrastText(this.colorOf(course)))
          .opacity(0.72)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 1 })
      }
    }
    .width('100%')
    .height(this.shareBlockH(course))
    .padding({ left: 3, right: 3, top: 3, bottom: 2 })
    .backgroundColor(this.colorOf(course))
    .borderRadius(5)
    .alignItems(HorizontalAlign.Start)
    .position({ x: 0, y: this.shareBlockTop(course) })
  }

  /** 格子高度（vp，可配置） */
  private cellH(): number {
    return this.cfg.cellHeight;
  }

  /**
   * 课程名在格子里最多能画几行。
   *
   * 格子高度是「节次跨度 × cellH - 4」的**固定值**，而 Column 本身不裁剪，
   * 所以长课程名（大类基础课的全称常常 15~20 字）会直接画到下面那一格上去。
   * 这里按可用高度反算行数，再扣掉时间 / 地点 / 教师各占的一行。
   */
  private cellNameLines(course: CourseItem): number {
    const content: number = (course.endSection - course.startSection + 1) * this.cellH() - 4 - 12;
    const lineH: number = this.cfg.textSize + 3;
    let rows: number = Math.floor(content / lineH);
    if (this.cfg.showTimeInCell) {
      rows -= 1;
    }
    if (this.cfg.showLocation && course.location.length > 0) {
      rows -= 1;
    }
    if (this.cfg.showTeacher && course.teacher.length > 0) {
      rows -= 1;
    }
    return Math.max(1, Math.min(4, rows));
  }

  /**
   * 显示的星期几列表。
   * 规则：周一~周五固定显示；周六 / 周日——
   *  - 「显示周六周日」开关打开 → 显示；
   *  - 开关关闭但**本学期数据里存在该周末日的课程（任意周）** → 仍然显示。
   * 只要教务系统里有周末课，就一定会出现对应的列，不会因开关或周次判定被隐藏。
   */
  private weekdays(): number[] {
    this.ensureMemo();
    return this.memoWeekdays;
  }

  /** 课程名 hash 索引 */
  private colorIdx(name: string): number {
    return JwApi.ensureColorIndex(name);
  }

  /** 读取课程独立颜色 map（课程名 → hex） */
  private loadCustomColors(): Record<string, string> {
    const raw: string = DataStore.getCourseCustomColors();
    if (raw.length === 0) {
      return {};
    }
    try {
      return JSON.parse(raw) as Record<string, string>;
    } catch (e) {
      return {};
    }
  }

  /** 课程当前生效颜色：自定义 > hash 默认 */
  private colorOf(course: CourseItem): string {
    const custom: string = this.customColors[course.name] ?? '';
    if (custom.length > 0) {
      return custom;
    }
    return COURSE_BG_HEX[this.colorIdx(course.name)];
  }

  /** 格子背景色（非本周用灰） */
  private bgOf(course: CourseItem, isNext: boolean): string {
    if (isNext) {
      return '#9E9E9E';
    }
    return this.colorOf(course);
  }

  /** 解析 #RRGGBB → 亮度（0-1），用于文字叠加 */
  private hexLuma(hex: string): number {
    let r: number = 0;
    let g: number = 0;
    let b: number = 0;
    const h: string = hex.replace('#', '');
    if (h.length === 6) {
      r = Number.parseInt(h.substring(0, 2), 16);
      g = Number.parseInt(h.substring(2, 4), 16);
      b = Number.parseInt(h.substring(4, 6), 16);
    }
    return (0.299 * r + 0.587 * g + 0.114 * b) / 255;
  }

  /** 根据背景亮度自动选黑/白文字（文字叠加格子颜色） */
  private contrastText(bgHex: string): string {
    return this.hexLuma(bgHex) > 0.6 ? '#212121' : '#FFFFFF';
  }

  /**
   * 课表正文文字色：用户自定义过（cfg.textColor 非空）则用自定义；否则默认跟随壁纸自适应
   */
  private schedText(): ResourceColor {
    if (this.cfg.textColor.length > 0) {
      return this.cfg.textColor;
    }
    return WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode);
  }

  /** 课表次要文字色（时间轴、日期、底部说明）：同样"自定义优先，默认跟随壁纸" */
  private schedTextSec(): ResourceColor {
    if (this.cfg.textColor.length > 0) {
      return this.cfg.textColor;
    }
    return WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode);
  }

  /** 格子文字颜色：文字叠加 > 自定义文字色 > 课程主题文字色 */
  private fgOf(course: CourseItem, isNext: boolean): string {
    if (isNext) {
      return '#666666';
    }
    if (this.cfg.textMixWithBg) {
      return this.contrastText(this.bgOf(course, false));
    }
    if (this.cfg.textColor.length > 0) {
      return this.cfg.textColor;
    }
    return COURSE_FG_HEX[this.colorIdx(course.name)];
  }

  /** 格子边框样式 */
  private cellBorder(course: CourseItem, isNext: boolean): BorderOptions {
    if (this.cfg.borderWidth <= 0) {
      return { width: 0 } as BorderOptions;
    }
    let color: string = '';
    if (this.cfg.borderUseCourseColor) {
      color = this.bgOf(course, isNext);
    } else if (this.cfg.borderColor.length > 0) {
      color = this.cfg.borderColor;
    } else {
      // 未配置颜色默认浅灰描边
      color = '#CCCCCC';
    }
    const w: string = `${this.cfg.borderWidth}vp`;
    if (this.cfg.borderDashed) {
      return { width: w, style: BorderStyle.Dashed, dashGap: 3, color } as BorderOptions;
    }
    return { width: w, style: BorderStyle.Solid, color } as BorderOptions;
  }

  /** 格子内上课时间文本（只显示时刻，不显示第几节） */
  private cellTimeText(course: CourseItem): string {
    return SectionUtil.rangeText(this.cfg, course.startSection, course.endSection);
  }

  /** 格子内地点文本（@ 前缀开关） */
  private cellLocationText(course: CourseItem): string {
    if (course.location.length === 0) {
      return '';
    }
    return (this.cfg.showAtPrefix ? '@ ' : '') + course.location;
  }

  /** 格子文字水平对齐（右 > 中 > 左） */
  private cellTextAlign(): TextAlign {
    if (this.cfg.textRight) {
      return TextAlign.End;
    }
    if (this.cfg.textHCenter) {
      return TextAlign.Center;
    }
    return TextAlign.Start;
  }

  /** 格子内容水平对齐（右 > 中 > 左） */
  private cellHAlign(): HorizontalAlign {
    if (this.cfg.textRight) {
      return HorizontalAlign.End;
    }
    if (this.cfg.textHCenter) {
      return HorizontalAlign.Center;
    }
    return HorizontalAlign.Start;
  }

  /** 本周总课程节数（排除无固定时间地点的线上选修课，以及超出课表节数范围的课程） */
  private weekCourseCount(): number {
    this.ensureMemo();
    return this.memoWeekCount;
  }

  /** 无固定时间地点的课程（线上选修课，来自 sjkList，不画到周课表格子） */
  private noScheduleCourses(): CourseItem[] {
    this.ensureMemo();
    return this.memoNoSched;
  }

  /** 周次前/后切换（delta=±1，越界钳制） */
  private changeWeek(delta: number): void {
    this.jumpWeek(this.viewWeek + delta);
  }

  /**
   * 跳到指定周（左右滑、点击切周按钮、周次弹层/点阵选择共用）。
   *
   * 切周过渡（2.5.3 重做）：
   * 旧写法把 viewWeek 塞进 animateTo(300ms)，而每个 courseBlock 上都挂着
   * `.transition(TransitionEffect.OPACITY)` —— 一次换周就是 30+ 条透明度补间同时起跑，
   * 互相叠加看着像"整页闪一下"，帧预算也一次打满。
   * 现在：① 关动画把网格挪到起始偏移 → ② 换数据（无补间）→ ③ 一条位移补间回位。
   * 整页只有一条动画，观感是"整片课表左右滑入"，滑动手势与点击按钮共用同一路径。
   */
  private jumpWeek(target: number): void {
    if (target === this.viewWeek || target < 1 || target > this.currentTerm().totalWeeks) {
      return;
    }
    // 往后翻（周次变大）= 内容从右侧进入；往前翻从左侧进入
    const shift: number = target > this.viewWeek ? WEEK_SLIDE : -WEEK_SLIDE;
    this.getUIContext().animateTo({ duration: 0 }, () => {
      this.weekShiftX = shift;
    });
    this.viewWeek = target;
    this.getUIContext().animateTo({ duration: 300, curve: Anim.spring() }, () => {
      this.weekShiftX = 0;
    });
  }

  // ─────────────────── 左右滑动换周（跟手） ───────────────────
  // 旧做法是 SwipeGesture：滑动过程中格子纹丝不动，只在松手瞬间跳一周 —— 手感是"点了下一页"，
  // 不是"拖动"。现在换成水平 PanGesture：拖动时网格跟着手指走（带阻尼），松手按位移决定
  // 切周还是回弹，切周时从当前位置续接到滑入动画，前后连贯。
  //
  // 为什么用 PanGesture 而不是把外层换成横向 Scroll：横向 Scroll 要同时渲染三周内容，
  // 组件量和内存都翻倍；而且和外层纵向 Scroll 抢手势。这里只改位移，课程数据仍只有一份。
  //
  // distance 12 是刻意调大的：课程块本身是 draggable（长按拖动调课），
  // 阈值太小会让"手指按住时的轻微抖动"直接抢走长按，导致拖拽调课失效。

  /** 跟手位移上限（vp）：拖得再远也只露出这么多空白，不让整屏被拖走 */
  private static readonly WEEK_DRAG_MAX: number = WEEK_SLIDE * 1.8;

  /** 跟手位移 → 周次位移的阻尼系数（手指走 1vp，内容走 0.5vp，产生"有重量"的手感） */
  private static readonly WEEK_DRAG_DAMP: number = 0.5;

  /** 松手判定阈值（vp，按内容位移算，约等于手指走了 2 倍距离） */
  private static readonly WEEK_DRAG_TH: number = 46;

  /** 拖动中（用于挡住拖动结束后的误触） */
  private weekDragging: boolean = false;

  /** 拖动过程：网格跟着手指走 */
  private onWeekDragMove(dx: number): void {
    if (!this.weekDragging) {
      return;
    }
    const raw: number = dx * ScheduleView.WEEK_DRAG_DAMP;
    const max: number = ScheduleView.WEEK_DRAG_MAX;
    this.weekShiftX = raw > max ? max : (raw < -max ? -max : raw);
  }

  /** 松手：够了就切周，不够就弹回去 */
  private onWeekDragEnd(): void {
    this.weekDragging = false;
    const dx: number = this.weekShiftX;
    if (dx <= -ScheduleView.WEEK_DRAG_TH) {
      this.commitWeek(1); // 内容被往左拖 = 想看看下一周
    } else if (dx >= ScheduleView.WEEK_DRAG_TH) {
      this.commitWeek(-1);
    } else {
      this.bounceBack();
    }
  }

  /** 回弹到原位 */
  private bounceBack(): void {
    this.getUIContext().animateTo({ duration: 260, curve: Anim.spring() }, () => {
      this.weekShiftX = 0;
    });
  }

  /**
   * 从当前跟手位置续接切周：
   * 先顺着手指方向滑到滑出位 → 换数据 → 从反方向滑回 0。
   * 前两段都很快（110ms / 0），只有最后一段 240ms 是给人看的，所以看起来就是"翻过去了"。
   */
  private commitWeek(delta: number): void {
    const next: number = this.viewWeek + delta;
    const total: number = this.currentTerm().totalWeeks;
    if (next < 1 || next > total) {
      // 已经到头：只回弹，不硬切（否则会闪一下停在原地）
      this.bounceBack();
      return;
    }
    const outTo: number = delta > 0 ? -WEEK_SLIDE : WEEK_SLIDE;
    this.getUIContext().animateTo({ duration: 110, curve: Curve.EaseOut }, () => {
      this.weekShiftX = outTo;
    });
    // 本 SDK 的 animateTo 只有 (param, event) 两个参数，没有 onFinish 回调，
    // 所以用定时器接第二段（时长与上面 110ms 对齐）。
    setTimeout(() => {
      this.getUIContext().animateTo({ duration: 0 }, () => {
        this.weekShiftX = delta > 0 ? WEEK_SLIDE : -WEEK_SLIDE;
      });
      this.viewWeek = next;
      this.getUIContext().animateTo({ duration: 300, curve: Anim.spring() }, () => {
        this.weekShiftX = 0;
      });
    }, 110);
  }

  /** 周次列表缓存（2.5.5）：1..totalWeeks 每次 build 都被三处 ForEach 各要一份，
   *  原来每次都新建数组 → 三处 diff 全部重跑 */
  private memoWeekListN: number = -1;
  private memoWeekList: number[] = [];

  /** 全部周次列表（1..totalWeeks），用于快速选择 */
  private weekList(): number[] {
    const n: number = this.currentTerm().totalWeeks;
    if (this.memoWeekListN === n) {
      return this.memoWeekList;
    }
    const list: number[] = [];
    for (let i = 1; i <= n; i++) {
      list.push(i);
    }
    this.memoWeekListN = n;
    this.memoWeekList = list;
    return list;
  }

  /** 点阵周次：行对应节段（0→1-2节，1→3-4节，依此类推）。
   *  常量数组（2.5.5）：原来每次调用都 new 一个新数组，而它们驱动 5×7 的 ForEach，
   *  引用每次都变 → 点阵整块 diff 白跑。 */
  private static readonly DOT_ROWS: number[] = [0, 1, 2, 3, 4];
  private static readonly DOT_DAYS: number[] = [1, 2, 3, 4, 5, 6, 7];

  private dotRows(): number[] { return ScheduleView.DOT_ROWS; }
  private dotDays(): number[] { return ScheduleView.DOT_DAYS; }

  /** 某周某天某节段是否有课（读预计算位图：点阵一次渲染要问 700 次，不能再扫全课程） */
  private isDotFilled(week: number, day: number, row: number): boolean {
    this.ensureMemo();
    const i: number = (week - 1) * 35 + (day - 1) * 5 + row;
    if (i < 0 || i >= this.memoDots.length) {
      return false;
    }
    return this.memoDots[i];
  }

  // ─────────────────── 课程查找 ───────────────────

  /** 命中的课程（课程名或教师名模糊匹配，上限 40 条） */
  private searchHits(): CourseItem[] {
    const kw: string = this.searchKw.trim().toLowerCase();
    if (kw.length === 0) {
      return [];
    }
    const out: CourseItem[] = [];
    for (const c of this.courses) {
      const hitName: boolean = c.name.toLowerCase().indexOf(kw) >= 0;
      const hitTeacher: boolean = c.teacher.length > 0 && c.teacher.toLowerCase().indexOf(kw) >= 0;
      if (hitName || hitTeacher) {
        out.push(c);
        if (out.length >= 40) {
          break;
        }
      }
    }
    return out;
  }

  /** 星期几的中文名（搜索结果里用） */
  private weekdayLabel(wd: number): string {
    if (wd >= 1 && wd <= 7) {
      return Const.WEEK_LABELS[wd - 1];
    }
    return '';
  }

  /**
   * 定位到某门课：优先留在"本周"，本周没这门课就跳到它有课的第一周；
   * 然后滚到对应节次，并把那一格高亮 2.4 秒 —— 不然跳过去也看不出是哪一个。
   */
  private locateCourse(c: CourseItem): void {
    this.showSearchSheet = false;
    this.searchKw = '';
    let target: number = this.viewWeek;
    if (c.weeks.includes(this.currentWeek)) {
      target = this.currentWeek;
    } else if (c.weeks.length > 0) {
      target = c.weeks[0];
    }
    if (target !== this.viewWeek) {
      this.jumpWeek(target);
    }
    this.focusId = c.id;
    if (this.focusTimer !== -1) {
      clearTimeout(this.focusTimer);
    }
    this.focusTimer = setTimeout(() => {
      this.focusId = '';
      this.focusTimer = -1;
    }, 2400);
    // 滚到该节：往上留 40vp 余量，免得高亮格贴着顶栏
    if (c.startSection > 1) {
      const y: number = (c.startSection - 1) * this.cellH() - 40;
      this.gridScroller.scrollTo({
        xOffset: 0,
        yOffset: y > 0 ? y : 0,
        animation: { duration: 260, curve: Curve.EaseOut }
      });
    }
  }

  private async selectTerm(index: number): Promise<void> {
    this.selectedTermIndex = index;
    this.showTermSheet = false;
    this.loading = true;
    try {
      const term: TermInfo = JwApi.applyCustomStart(this.currentTerm());
      // 切换学期时同步更新当前学期（应用自定义开学时间覆盖，影响 AppState 内的学期）
      this.terms[this.selectedTermIndex] = term;
      AppState.term = term;
      this.customTermStart = term.startDate;
      const list: CourseItem[] = await JwApi.getCoursesSmart(term.id, false);
      this.courses = list;
      const week: number = DateUtil.weekOfTerm(term, new Date());
      this.currentWeek = week < 1 ? 1 : week;
      this.viewWeek = this.currentWeek;
    } catch (e) {
      // ignore
    } finally {
      this.loading = false;
    }
  }

  /** 周次 header 单格的副文案：几月几日 */
  private dateOf(weekday: number): Date {
    return DateUtil.dateOfWeekDay(this.currentTerm(), this.viewWeek, weekday);
  }

  @Builder
  topBar() {
    // 顶部标题栏（三层）：内容(底) / 全透明模糊(中) / 主题渐变(顶)
    Stack({ alignContent: Alignment.TopStart }) {
      // 顶：主题色渐变
      Column()
        .width('100%')
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .linearGradient({
          angle: 180,
          colors: Theme.barGradient(this.themeColor, this.barStyle)
        })
        .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
    Column() {
      Row() {
        Column() {
          Row() {
            Text(T('课程表'))
              .fontSize(20)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
              .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
              .height(28)
              .lineHeight(28)
              // 固定 28 高（与顶栏基线对齐）：不限行时多语言长标题会垂直被裁
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            // 设置按钮：紧贴"课程表"标题右侧 → MaterialButton（Toggle 承载层，btnPersistent 常驻：
            // 不随全局沉浸光感开关关闭而消失；光感关闭回落原白玻璃圆底）。
            // 原 28×28 圆形由内容 Image 20 + margin 4 撑出；原微阴影随材质统一让出。
            MaterialButton({
              btnRadius: 14,
              btnPersistent: true,
              btnBg: this.isDarkMode ? 'rgba(255,255,255,0.16)' : 'rgba(255,255,255,0.24)',
              btnBlur: Immersive.blur(BlurStyle.Thin, this.immersiveEffect),
              btnBorderW: 1,
              btnBorderC: 'rgba(255,255,255,0.28)',
              btnMargin: { left: 8 },
              btnOnClick: () => {
                this.showSettingsSheet = true;
              }
            }) {
              Image($r('app.media.gearshape'))
                .width(20)
                .height(20)
                .fillColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                .opacity(0.9)
                .margin(4)
            }
            // 查找课程：课多了以后靠肉眼在网格里找一门课很费劲，这里给个一级入口
            MaterialButton({
              btnRadius: 14,
              btnPersistent: true,
              btnBg: this.isDarkMode ? 'rgba(255,255,255,0.16)' : 'rgba(255,255,255,0.24)',
              btnBlur: Immersive.blur(BlurStyle.Thin, this.immersiveEffect),
              btnBorderW: 1,
              btnBorderC: 'rgba(255,255,255,0.28)',
              btnMargin: { left: 6 },
              btnOnClick: () => {
                this.searchKw = '';
                this.showSearchSheet = true;
              }
            }) {
              Image($r('app.media.doc_text_badge_magnifyingglass'))
                .width(18)
                .height(18)
                .fillColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                .opacity(0.9)
                .margin(5)
            }
            // 刷新按钮：强制重新查询识别课表（图标随刷新旋转）→ MaterialButton 常驻材质，写法同上
            MaterialButton({
              btnRadius: 14,
              btnPersistent: true,
              btnBg: this.isDarkMode ? 'rgba(255,255,255,0.16)' : 'rgba(255,255,255,0.24)',
              btnBlur: Immersive.blur(BlurStyle.Thin, this.immersiveEffect),
              btnBorderW: 1,
              btnBorderC: 'rgba(255,255,255,0.28)',
              btnMargin: { left: 6 },
              btnOnClick: () => {
                this.refreshCourses();
              }
            }) {
              Image($r('app.media.refresh_arrow'))
                .width(18)
                .height(18)
                .fillColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                .opacity(0.9)
                .rotate({ angle: this.refreshAngle })
                .margin(5)
            }
            // 分享按钮：菜单里放「生成课表图片 / 导出到系统日历」。
            // 原日历导出独占一个图标，再加分享就 4 个图标按钮，360vp 窄屏会挤到标题；
            // 二者同属"把课表带出 App"，合并成一个入口更省位置。
            // bindMenu 绑在内容 Image 上（CustomBuilder 重载无法作为参数传进 MaterialButton）。
            MaterialButton({
              btnRadius: 14,
              btnPersistent: true,
              btnBg: this.isDarkMode ? 'rgba(255,255,255,0.16)' : 'rgba(255,255,255,0.24)',
              btnBlur: Immersive.blur(BlurStyle.Thin, this.immersiveEffect),
              btnBorderW: 1,
              btnBorderC: 'rgba(255,255,255,0.28)',
              btnMargin: { left: 6 }
            }) {
              Image($r('app.media.share'))
                .width(18)
                .height(18)
                .fillColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                .opacity(0.9)
                .margin(5)
                .bindMenu(this.shareMenu())
            }
          }
          .alignItems(VerticalAlign.Center)

          // 学期选择器（点击弹层切换）
          Row() {
            Text(this.currentTerm().label)
              .fontSize(11)
              .fontColor(this.subtitleColor.length > 0 ? this.subtitleColor : WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            // 学期选择箭头：list.png 图标，深色模式用浅色 fillColor 适配
            Image($r('app.media.list_bullet'))
              .width(14)
              .height(14)
              .fillColor(this.subtitleColor.length > 0 ? this.subtitleColor : WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
              .margin({ left: 3 })
          }
          .height(15)
          .margin({ top: 2 })
          .onClick(() => {
            this.showTermSheet = true;
          })
        }
        .alignItems(HorizontalAlign.Start)
        // ★ 主标题整组微调：只改这个 offset 的 y（正=下移 / 负=上移）
        .offset({ y: 2.5 })

        Blank()

        // 右侧："回到本周" + 周次切换器，与"课程表"标题水平中线对齐
        if (this.viewWeek !== this.currentWeek) {
          // 回到本周 → MaterialButton 常驻材质（光感关闭回落原白玻璃胶囊底），间距右 8 保持原值
          MaterialButton({
            btnRadius: 12,
            btnPersistent: true,
            btnBg: this.isDarkMode ? 'rgba(255,255,255,0.16)' : 'rgba(255,255,255,0.24)',
            btnBlur: Immersive.blur(BlurStyle.Thin, this.immersiveEffect),
            btnBorderW: 1,
            btnBorderC: 'rgba(255,255,255,0.28)',
            btnMargin: { right: 8 },
            btnOnClick: () => {
              this.viewWeek = this.currentWeek;
            }
          }) {
            Text(T('回到本周'))
              .fontSize(11)
              .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          }
        }

        // 右侧：周次切换器胶囊 → MaterialButton（常驻材质）。胶囊整体不响应点击（btnOnClick 空实现），
        // 内部 ‹ / 周次文本 / › 保留各自 onClick（点击会冒泡到外层空回调，不影响原行为）。
        // 原 #33FFFFFF 玻璃底走 btnBg、磨砂走 btnBlur、14vp 圆角走 btnRadius、上下 4vp 留白保留在内容 Row。
        MaterialButton({
          btnRadius: 14,
          btnPersistent: true,
          btnBg: '#33FFFFFF',
          btnBlur: Immersive.blur(BlurStyle.Thin, this.immersiveEffect),
          btnOnClick: (): void => {
          }
        }) {
          Row() {
            Row() {
              ChevronLeft({ iconSize: 12 })
            }
            .width(22)
            .justifyContent(FlexAlign.Center)
            .onClick(() => {
              this.changeWeek(-1);
            })
            Text(`第 ${this.viewWeek} 周`)
              .fontSize(12)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
              .width(56)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                this.showWeekSheet = true;
              })
            Row() {
              ChevronRight({ iconSize: 12 })
            }
            .width(22)
            .justifyContent(FlexAlign.Center)
            .onClick(() => {
              this.changeWeek(1);
            })
          }
          .padding({ top: 4, bottom: 4 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center) // 右侧.alignItems(VerticalAlign.Top)"回到本周"/周次组件与"课程表"标题水平中线对齐
    }
    .width('100%')
    .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
    .justifyContent(FlexAlign.Center)
    .padding({ left: 16, right: 16, bottom: 12, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
    }
    .width('100%')
  }

  @Builder
  weekHeader() {
    // 日期条改为 Stack 结构：MaterialCardLayer 承载层画沉浸材质（Toggle 承载在内容区可生效，
    // 替代原先挂在 Row 上的 .systemMaterial 旧写法——那在内容区不生效）。
    // 强制常驻（layerForce:true）对齐原 immersiveForce 语义：不随全局沉浸光感开关、
    // 仅在用户自定义 headerColor（需要实色底）时不叠材质。材质生效时外壳让出磨砂/亮边/阴影。
    Stack({ alignContent: Alignment.Start }) {
      if (this.cfg.headerColor.length === 0 && GlassMaterial.immSupported()) {
        // 日期条承载层：连接边直角（下沿两角 0），与容器 borderRadius 一致——
        // 否则承载层把材质画成四角全圆，盖过容器圆角（用户看到的「左下角仍是圆的」根因）
        MaterialCardLayer({
          layerRadius: { topLeft: 12, topRight: 12, bottomRight: 0, bottomLeft: 0 },
          layerForce: true
        })
      }
      Row() {
        Column() {
          Text(`${this.dateOf(1).getMonth() + 1}月`)
            .fontSize(11)
            .fontColor(this.schedTextSec())
        }
        .width(40)
        .justifyContent(FlexAlign.Center)

        ForEach(this.weekdays(), (wd: number) => {
          Column() {
            Text(Const.WEEK_SHORT[wd - 1])
              .fontSize(this.cfg.headerFontSize)
              .fontWeight(this.fwMode === 'follow' ? (this.isToday(wd) ? FontWeight.Bold : FontWeight.Normal) : AppearanceStore.fontWeight(this.isToday(wd) ? FontWeight.Bold : FontWeight.Normal))
              .fontColor(this.isToday(wd) ? Theme.colorOf(this.themeColor) : this.schedTextSec())
            Text(`${this.dateOf(wd).getMonth() + 1}/${this.dateOf(wd).getDate()}`)
              .fontSize(11)
              .fontColor(this.isToday(wd) ? Theme.colorOf(this.themeColor) : this.schedTextSec())
              .margin({ top: 2 })
          }
          .layoutWeight(1)
          .margin({ left: 2, right: 2 })
          .padding({ top: 7, bottom: 7 })
          .backgroundColor(this.isToday(wd) ? Theme.rgba(Theme.colorOf(this.themeColor), 0.12) : Color.Transparent)
          .borderRadius(8)
        }, (wd: number) => `w${wd}`)
      }
      .width('100%')
      .padding({ top: 4, bottom: 4 })
    }
    .width('100%')
    .backgroundColor(this.cfg.headerColor.length > 0
      ? this.cfg.headerColor
      : GlassMaterial.homeCardBgForce(Color.Transparent))
    .backgroundBlurStyle(this.cfg.headerColor.length === 0 && GlassMaterial.immSupported()
      ? BlurStyle.NONE
      : GlassMaterial.bgBlur(this.immersiveEffect))
    // 日期条圆角：仅上方两角圆角；下沿两角均为直角（左下与时间条相接、右下与课程表相接，整条下沿齐平）
    .borderRadius({ topLeft: 12, topRight: 12, bottomRight: 0, bottomLeft: 0 })
    .border({
      width: this.cfg.headerColor.length === 0 && GlassMaterial.immSupported() ? 0 : 1,
      color: GlassMaterial.borderColor()
    })
    .shadow(this.cfg.headerColor.length === 0 && GlassMaterial.immSupported()
      ? { radius: 0, color: 'rgba(0,0,0,0)', offsetX: 0, offsetY: 0 }
      : GlassMaterial.capsuleShadow())
    .clip(true)
  }

  /** 判断某星期几是否今天（同周同星期才高亮） */
  private isToday(weekday: number): boolean {
    return this.viewWeek === this.currentWeek && DateUtil.weekdayOf(new Date()) === weekday;
  }

  /** 点阵周次缩略图：7 列（天）× 5 行（节段） */
  @Builder
  weekDotMatrix(week: number) {
    Column() {
      ForEach(this.dotRows(), (row: number) => {
        Row() {
          ForEach(this.dotDays(), (day: number) => {
            Circle()
              .width(4)
              .height(4)
              .fill(this.isDotFilled(week, day, row) ?
                (week === this.viewWeek ? $r('app.color.brand_on') :
                  (week === this.currentWeek ? Theme.colorOf(this.themeColor) : $r('app.color.text_secondary'))) :
                (week === this.viewWeek ? 'rgba(255,255,255,0.3)' : $r('app.color.divider')))
              .margin(2)
          }, (day: number) => `d${day}`)
        }
      }, (row: number) => `r${row}`)
    }
  }

  /** 周次卡片：标题/当前标签 + 点阵（左右排列，与参考图一致） */
  @Builder
  weekItemCard(week: number, onClick: () => void) {
    Row() {
      Column() {
        Text(`第${week}周`)
          .fontSize(13)
          .fontWeight(this.fwMode === 'follow' ? (week === this.viewWeek ? FontWeight.Bold : FontWeight.Normal) : AppearanceStore.fontWeight(week === this.viewWeek ? FontWeight.Bold : FontWeight.Normal))
          .fontColor(week === this.viewWeek ? $r('app.color.brand_on') :
            (week === this.currentWeek ? Theme.colorOf(this.themeColor) : $r('app.color.text_primary')))
        if (week === this.currentWeek) {
          Text(T('当前'))
            .fontSize(9)
            .fontColor(Theme.colorOf(this.themeColor))
            .padding({ left: 4, right: 4, top: 1, bottom: 1 })
            .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.12))
            .borderRadius(4)
            .margin({ top: 6 })
        }
      }
      .alignItems(HorizontalAlign.Start)

      Blank()

      this.weekDotMatrix(week)
    }
    .width('100%')
    .padding(12)
    // 普通周改云母磨砂（用户要求）：cardSurface 底 + Thin 磨砂；
    // 选中周实色主题底/当前周主题淡底保持实色（选中态靠实色背景表达，材质会吃掉选中态）
    .backgroundColor(week === this.viewWeek ? Theme.colorOf(this.themeColor) :
      (week === this.currentWeek ? Theme.rgba(Theme.colorOf(this.themeColor), 0.12)
        : GlassMaterial.cardSurfaceColor(this.isDarkMode)))
    .backgroundBlurStyle(week === this.viewWeek ? BlurStyle.NONE :
      (week === this.currentWeek ? BlurStyle.NONE : BlurStyle.Thin))
    .borderRadius(10)
    .onClick(onClick)
  }

  /** 周次卡片（4 列网格版）：标题在上、点阵在下并居中，避免窄格横向溢出 */
  @Builder
  weekItemCardGrid(week: number, onClick: () => void) {
    Column() {
      Row() {
        Text(`第${week}周`)
          .fontSize(13)
          .fontWeight(this.fwMode === 'follow' ? (week === this.viewWeek ? FontWeight.Bold : FontWeight.Normal) : AppearanceStore.fontWeight(week === this.viewWeek ? FontWeight.Bold : FontWeight.Normal))
          .fontColor(week === this.viewWeek ? $r('app.color.brand_on') :
            (week === this.currentWeek ? Theme.colorOf(this.themeColor) : $r('app.color.text_primary')))
        if (week === this.currentWeek) {
          Text(T('当前'))
            .fontSize(9)
            .fontColor(Theme.colorOf(this.themeColor))
            .padding({ left: 4, right: 4, top: 1, bottom: 1 })
            .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.12))
            .borderRadius(4)
            .margin({ left: 4 })
        }
      }
      .margin({ bottom: 8 })

      this.weekDotMatrix(week)
    }
    .width('100%')
    .padding(10)
    // 同 weekItemCard：普通周云母磨砂，选中周/当前周保持实色
    .backgroundColor(week === this.viewWeek ? Theme.colorOf(this.themeColor) :
      (week === this.currentWeek ? Theme.rgba(Theme.colorOf(this.themeColor), 0.12)
        : GlassMaterial.cardSurfaceColor(this.isDarkMode)))
    .backgroundBlurStyle(week === this.viewWeek ? BlurStyle.NONE :
      (week === this.currentWeek ? BlurStyle.NONE : BlurStyle.Thin))
    .borderRadius(10)
    .onClick(onClick)
  }

  /** 日期栏容器：与课程表主体同宽，并挂载周次选择弹层 */
  @Builder
  weekHeaderBar() {
    Row() {
      Column() {
        this.weekHeader()
      }
      .width(this.gridWidth())
      .constraintSize({ maxWidth: '100%' })
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .bindSheet($$this.showWeekSheet, this.weekPickerSheet(), {
      height: SheetSize.MEDIUM,
      preferType: SheetType.BOTTOM,
      width: this.sheetWidth,
      dragBar: true,
      // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
      showClose: false,
      // 必须显式透明：BindOptions.backgroundColor 默认 Color.White，白底会把 MaterialSheetPanel 的材质整块盖住
      backgroundColor: Color.Transparent,
      blurStyle: sheetBlurStyle()
    })
  }

  @Builder
  sectionColumn() {
    // 时间条改为 Stack 结构：MaterialCardLayer 承载层画沉浸材质（同日期条，替代 Row 上的
    // .systemMaterial 旧写法），layerForce 强制常驻；材质生效时外壳让出磨砂/亮边/阴影。
    Stack({ alignContent: Alignment.Start }) {
      if (GlassMaterial.immSupported()) {
        // 时间条承载层：上沿两角直角（与日期条齐平相接），下沿保留胶囊圆角
        MaterialCardLayer({
          layerRadius: { topLeft: 0, topRight: 0, bottomRight: 12, bottomLeft: 12 },
          layerForce: true
        })
      }
      Column() {
        ForEach(SectionUtil.list(this.cfg), (item: SectionTime) => {
          Column() {
            Text(`${item.index}`)
              .fontSize(13)
              // 正在上的那一节：主题色加粗。原来配时间线用的红色已随红线一起取消
              .fontWeight(this.currentSection() === item.index
                ? FontWeight.Bold
                : (this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium)))
              .fontColor(this.currentSection() === item.index
                ? Theme.colorOf(this.themeColor)
                : this.schedTextSec())
            if (this.cfg.showSectionTime) {
              Text(item.start)
                .fontSize(9)
                .fontColor(this.schedTextSec())
                .margin({ top: 2 })
              Text(item.end)
                .fontSize(9)
                .fontColor(this.schedTextSec())
            }
          }
          .width('100%')
          .height(this.cellH())
          .justifyContent(FlexAlign.Center)
        }, (item: SectionTime) => `s${item.index}`)
      }
      .width('100%')
    }
    .width(40)
    .backgroundColor(GlassMaterial.homeCardBgForce(Color.Transparent))
    .backgroundBlurStyle(GlassMaterial.immSupported()
      ? BlurStyle.NONE
      : GlassMaterial.bgBlur(this.immersiveEffect))
    .border({
      width: GlassMaterial.immSupported() ? 0 : 1,
      color: GlassMaterial.borderColor()
    })
    .shadow(GlassMaterial.immSupported()
      ? { radius: 0, color: 'rgba(0,0,0,0)', offsetX: 0, offsetY: 0 }
      : GlassMaterial.capsuleShadow())
    // 时间条圆角：仅下方两角圆角；上沿两角均为直角（左/右上角取消，与上方日期条齐平相接）
    .borderRadius({ topLeft: 0, topRight: 0, bottomRight: 12, bottomLeft: 12 })
    .clip(true)
  }

  @Builder
  dayColumn(weekday: number) {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        ForEach(SectionUtil.list(this.cfg), (item: SectionTime) => {
          Column()
            .width('100%')
            .height(this.cellH())
            .border(this.gridBorderStyle())
            .onClick(() => {
              // 点空白格 = 在这个位置新建一节课
              this.openAdd(weekday, item.index);
            })
        }, (item: SectionTime) => `g${weekday}-${item.index}`)
      }
      .width('100%')

      // 非本周课程（下周预览，灰色半透明，渲染在底层）
      if (this.cfg.showNextWeek) {
        ForEach(this.coursesOfNextWeek(weekday), (course: CourseItem, i: number) => {
          this.courseBlock(course, true)
        }, (course: CourseItem, i: number) => this.cellKey(this.coursesOfNextWeek(weekday), weekday, course, i, 'nx'))
      }

      // 本周课程（渲染在上层）
      ForEach(this.coursesOfDay(weekday), (course: CourseItem, i: number) => {
        this.courseBlock(course, false)
      }, (course: CourseItem, i: number) => this.cellKey(this.coursesOfDay(weekday), weekday, course, i, ''))
    }
    .layoutWeight(1)
    .margin({ left: 2, right: 2 })
    .height(this.cellH() * SectionUtil.count(this.cfg))
    // 拖拽落点换算要用列的实测位置：列宽是 layoutWeight(1) 分出来的，不能按 /7 硬算
    // （weekdays() 只有 5 列时更会错位）
    // colTop 必须取实时值（滚动过程中会持续变化），这里只在真的变了才写，
    // 避免滚动时每帧 7 列各写一次无意义的相同数值。
    .onAreaChange((_o: Area, n: Area) => {
      const w: number = n.width as number;
      const top: number = n.globalPosition.y as number;
      if (w === this.colW && top === this.colTop) {
        return;
      }
      this.colW = w;
      this.colTop = top;
    })
    .onDrop((e: DragEvent, _p: string) => {
      this.onCourseDrop(weekday, e);
    })
  }

  /** 课程格子沉浸光感是否生效：课表级开关（独立于全局沉浸光感开关）+ API≥26 + 材质构造成功 */
  private cellMatOn(): boolean {
    return this.cfg.cellMaterial && materialAvailable();
  }

  /** 课程格子：支持文字色/叠加/边框/圆角/透明度/大小/对齐/时间/地点/@/老师全套配置
   *  材质路径：Stack{ 材质承载层 + 课程底色半透明叠层 + 内容 }——材质让出格子实底，
   *  课程颜色作为叠层压在材质之上保留颜色语义（与 MaterialCard 的 tintOverlay 同源思路）。 */
  @Builder
  courseBlock(course: CourseItem, isNext: boolean) {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.cellMatOn()) {
        MaterialCardLayer({ layerRadius: this.cfg.cellRadius, layerShadow: false })
        Column()
          .width('100%')
          .height('100%')
          .borderRadius(this.cfg.cellRadius)
          .backgroundColor(this.bgOf(course, isNext))
          .opacity(0.62)
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no')
      }
      Column() {
        if (this.cfg.showTimeInCell) {
          Text(this.cellTimeText(course))
            .fontSize(this.cfg.textSize - 2)
            .fontColor(this.fgOf(course, isNext))
            .width('100%')
            .textAlign(this.cellTextAlign())
            .margin({ bottom: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        Text(course.name)
          .fontSize(this.cfg.textSize)
          .lineHeight(this.cfg.textSize + 3)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor(this.fgOf(course, isNext))
          .width('100%')
          .textAlign(this.cellTextAlign())
          .maxLines(this.cellNameLines(course))
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.cfg.showLocation && course.location.length > 0) {
          Text(this.cellLocationText(course))
            .fontSize(this.cfg.textSize - 2)
            .fontColor(this.fgOf(course, isNext))
            .opacity(0.85)
            .width('100%')
            .textAlign(this.cellTextAlign())
            .margin({ top: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.cfg.showTeacher && course.teacher.length > 0) {
          Text(course.teacher)
            .fontSize(this.cfg.textSize - 2)
            .fontColor(this.fgOf(course, isNext))
            .opacity(0.75)
            .width('100%')
            .textAlign(this.cellTextAlign())
            .margin({ top: 1 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')
      .height((course.endSection - course.startSection + 1) * this.cellH() - 4)
      .padding(6)
      .justifyContent(this.cfg.textVCenter ? FlexAlign.Center : FlexAlign.Start)
      .alignItems(this.cellHAlign())
      // 行数算得再准也可能被系统大字号破掉：兜底裁剪，绝不让字画进下一格
      .clip(true)
      // 右上角：备注小圆点 + 「调」角标（被调课/节假日改动）+「冲」角标（与别的课时间冲突）
      if (this.courseHasNote(course) || CourseOverlay.isDerived(course) || this.conflictOf(course).length > 0) {
        Row() {
          Blank()
          if (this.courseHasNote(course)) {
            Column()
              .width(5)
              .height(5)
              .borderRadius(3)
              .backgroundColor('#FFFFFF')
              .margin({ right: 3 })
              .accessibilityLevel('no')
          }
          if (CourseOverlay.isDerived(course)) {
            Text(T('调'))
              .fontSize(9)
              .fontColor('#FFFFFF')
              .backgroundColor('#66000000')
              .borderRadius(4)
              .padding({ left: 3, right: 3, top: 1, bottom: 1 })
          }
          if (this.conflictOf(course).length > 0) {
            Text(T('冲'))
              .fontSize(9)
              .fontColor('#FFFFFF')
              .backgroundColor('#CCE5484D')
              .borderRadius(4)
              .padding({ left: 3, right: 3, top: 1, bottom: 1 })
              .margin({ left: 3 })
              .accessibilityText(T('与其它课程时间冲突'))
          }
        }
        .width('100%')
        .padding({ top: 3, right: 4 })
      }
    }
    .width('100%')
    .height((course.endSection - course.startSection + 1) * this.cellH() - 4)
    .backgroundColor(this.cellMatOn() ? Color.Transparent : this.bgOf(course, isNext))
    .opacity(isNext ? this.cfg.nextWeekOpacity / 100 : this.cfg.cellOpacity / 100)
    // 搜索定位后短暂高亮：换成醒目的橙描边，2.4 秒后自动恢复
    .border(this.focusId === course.id
      ? { width: 2, color: '#FFB020' } as BorderOptions
      : this.cellBorder(course, isNext))
    .borderRadius(this.cfg.cellRadius)
    .position({ x: 0, y: (course.startSection - 1) * this.cellH() + 2 })
    // 长按拖到别的格子 = 只把这一周的课换个时间（写 OVR_MOVE）。
    // 走系统拖拽而不是手势组：拖影由系统画，页面不重渲染，也与外层「左右滑动换周」无手势仲裁冲突。
    .draggable(!isNext)
    .onDragStart((_e: DragEvent, _p: string): DragItemInfo => {
      this.dragBaseId = CourseOverlay.baseId(course.id);
      this.dragWeekday = course.weekday;
      this.dragStart = course.startSection;
      this.dragEnd = course.endSection;
      const info: DragItemInfo = { extraInfo: course.id };
      return info;
    })
    .onClick(() => {
      // 刚拖完松手会补一次点击，别顺手把详情弹出来
      if (this.dragJustEnded) {
        this.dragJustEnded = false;
        return;
      }
      this.selected = course;
      // 点课程 → 必须是"详情"而不是沿用上一次的编辑/新建态（onDisappear 之外的兜底）
      this.editMode = false;
      this.addMode = false;
      this.showSheet = true;
    })
    // 智慧屏/键盘：课程块可获焦并画出焦点框。
    // 此前课表 17 处点击、0 处 focusable —— 遥控器能滚动，却选不中任何一节课，
    // 进不了课程详情（这是 TV 端最致命的一条）。
    // 空白格**故意不加**：7 天 × 15 节 = 105 个可聚焦点会让方向键彻底失去方向感。
    .focusable(true)
    .focusOnTouch(false)
    .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
    // 这里**故意不挂 transition**：换周时整列课程会全部替换，若每个块各带一条透明度补间，
    // 30+ 条动画同时起跑就是"闪一下"的来源。过渡交给外层网格的统一位移（见 changeWeek）。
  }

  /** 该格子本周是否有备注 */
  private courseHasNote(c: CourseItem): boolean {
    return this.noteKeys[`${CourseOverlay.baseId(c.id)}|${this.viewWeek}`] === true;
  }

  /** 拖拽落点 → 写入「本次换时间」 */
  private onCourseDrop(weekday: number, event: DragEvent): void {
    const id: string = this.dragBaseId;
    if (id.length === 0) {
      return;
    }
    const span: number = this.dragEnd - this.dragStart + 1;
    const maxSec: number = SectionUtil.count(this.cfg);
    let sec: number = Math.round((event.getWindowY() - this.colTop) / this.cellH()) + 1;
    if (sec < 1) {
      sec = 1;
    }
    const maxStart: number = maxSec - span + 1;
    if (sec > maxStart) {
      sec = maxStart < 1 ? 1 : maxStart;
    }
    const fromWeekday: number = this.dragWeekday;
    const fromSec: number = this.dragStart;
    this.dragBaseId = '';
    this.dragJustEnded = true;
    if (weekday === fromWeekday && sec === fromSec) {
      return;
    }
    let target: CourseItem = EMPTY_COURSE;
    for (const x of this.courses) {
      if (x.id === id) {
        target = x;
        break;
      }
    }
    if (target.id.length === 0) {
      return;
    }
    CourseOverlay.moveOccurrence(this.currentTerm().id, target, this.viewWeek, weekday, sec, sec + span - 1, '');
    this.afterOverrideSaved('课程移动');
  }

  /**
   * 网格辅助线样式：
   *  - gridEnabled=false → 无网格线
   *  - gridDashed=true → 虚线；false → 实线
   *  粗细可调（gridWidth vp）。
   */
  private gridBorderStyle(): BorderOptions {
    // 缓存：网格线样式一帧内要被每个空格子问一次（7 列 × 15 节 = 105 次）。
    // 每次都 new 一个 BorderOptions，ArkUI 会认为属性"变了"，白白触发 105 次属性刷新；
    // 配置不变时复用同一对象，属性比较直接命中。
    if (this.memoGridCfg === this.cfg && this.memoGridBorder !== null) {
      return this.memoGridBorder;
    }
    let out: BorderOptions;
    if (!this.cfg.gridEnabled) {
      out = { width: 0 } as BorderOptions;
    } else {
      const w: string = `${this.cfg.gridWidth}vp`;
      out = this.cfg.gridDashed
        ? { width: { bottom: w, right: w }, style: BorderStyle.Dashed, dashGap: 3, color: $r('app.color.divider') } as BorderOptions
        : { width: { bottom: w, right: w }, style: BorderStyle.Solid, color: $r('app.color.divider') } as BorderOptions;
    }
    this.memoGridCfg = this.cfg;
    this.memoGridBorder = out;
    return out;
  }

  /**
   * 选择并导入图片作为课程表背景：
   * 1) 调 photoAccessHelper 选图（图片选择器）
   * 2) 读取文件 → 编码为 base64 → 写入 DataStore
   * 大图自动缩放至 1280px 边长以控制存储占用。
   */
  private async pickBackgroundImage(): Promise<void> {
    try {
      const picker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
      const result: ESObject = await picker.select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
        maxSelectNumber: 1
      });
      const uris: string[] = (result as Record<string, ESObject>)['photoUris'] as string[] ?? [];
      if (uris.length === 0) {
        return;
      }
      const srcPath: string = uris[0];
      // 读取并缩放图片
      const file: fileIo.File = fileIo.openSync(srcPath, fileIo.OpenMode.READ_ONLY);
      const stat: fileIo.Stat = fileIo.statSync(srcPath);
      const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
      fileIo.readSync(file.fd, buffer);
      fileIo.closeSync(file);
      const imgSource: image.ImageSource = image.createImageSource(buffer);
      const info: image.ImageInfo = await imgSource.getImageInfo();
      const longSide: number = Math.max(info.size.width, info.size.height);
      const target: number = longSide > 1280 ? 1280 : longSide;
      const scaled: image.PixelMap = await imgSource.createPixelMap({
        editable: false,
        desiredSize: {
          width: info.size.width >= info.size.height ? target : Math.round(target * info.size.width / info.size.height),
          height: info.size.height > info.size.width ? target : Math.round(target * info.size.height / info.size.width)
        }
      });
      const packer: image.ImagePacker = image.createImagePacker();
      const out: ArrayBuffer = await packer.packing(scaled, { format: 'image/jpeg', quality: 75 });
      imgSource.release();
      scaled.release();
      packer.release();
      // 编码 base64
      const base64: string = JwApi.arrayBufferToBase64(out);
      DataStore.setScheduleBg(base64);
      this.scheduleBg = base64;
      this.getUIContext().getPromptAction().showToast({ message: T('背景图已设置') });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: T('设置背景图失败') });
    }
  }

  /** 清除背景图（恢复默认透明） */
  private clearBackgroundImage(): void {
    DataStore.setScheduleBg('');
    this.scheduleBg = '';
    this.getUIContext().getPromptAction().showToast({ message: T('背景图已清除') });
  }

  /** 所有课程名（去重），课程详情"一键分配"用 */
  private courseNameList(): string[] {
    const names: string[] = [];
    for (const c of this.courses) {
      if (!names.includes(c.name)) {
        names.push(c.name);
      }
    }
    return names;
  }

  @Builder
  weekPickerSheet() {
    // 弹窗内容套 MaterialSheetPanel：材质由 Toggle 承载层渲染，bindSheet 必须显式透明底（见 weekHeaderBar 的选项）。
    // SheetSize.MEDIUM 固定高 → 保持 panelFillHeight 默认 true，材质裹住整块面板；内边距原样保留。
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelTitle: T('点阵周次'), panelShowClose: true, panelOnClose: (): void => { this.showWeekSheet = false; } }) {
      Column() {
        List({ space: 10 }) {
          ForEach(this.weekList(), (w: number) => {
            ListItem() {
              this.weekItemCard(w, () => {
                // 走统一切周路径（带滑入过渡），不再直接赋 viewWeek 丢掉动效
                this.jumpWeek(w);
                this.showWeekSheet = false;
              })
            }
            // key 带当前周：否则切换周后弹窗里的高亮不跟着走
          }, (w: number) => `pick${w}_${this.viewWeek === w ? 1 : 0}`)
        }
        .edgeEffect(EdgeEffect.Spring)
        .width('100%')
        .padding({ left: 16, right: 16 })
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .padding({ top: 8, bottom: 24 })
    }
  }

  @Builder
  termPickerSheet() {
    // 弹窗内容套 MaterialSheetPanel：材质由 Toggle 承载层渲染，bindSheet 必须显式透明底（见外层选项）。
    // SheetSize.FIT_CONTENT（高度随内容）→ panelFillHeight: false（true 会把弹窗撑到最大高度）；
    // 内层 20/8/24vp 内边距原样保留。学期行保留实色底：选中态靠实色背景表达，材质会吃掉选中态。
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelFillHeight: false, panelTitle: T('选择学年-学期'), panelShowClose: true, panelOnClose: (): void => { this.showTermSheet = false; } }) {
      Column() {
        if (this.terms.length === 0) {
          Text(T('暂无可查询的学期'))
            .fontSize(13)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .width('100%')
            .textAlign(TextAlign.Center)
            .margin({ top: 12 })
        } else {
          ForEach(this.terms, (term: TermInfo, index: number) => {
            Row() {
              Text(term.label)
                .fontSize(14)
                .fontColor(index === this.selectedTermIndex ? $r('app.color.brand_on') : $r('app.color.text_primary'))
                .layoutWeight(1)
              if (index === this.selectedTermIndex) {
                Image($r('app.media.checkmark_circle'))
                  .width(16)
                  .height(16)
                  .fillColor($r('app.color.brand_on'))
              }
            }
            .width('100%')
            .height(46)
            .padding({ left: 16, right: 16 })
            .backgroundColor(index === this.selectedTermIndex ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'))
            .borderRadius(10)
            .margin({ bottom: 8 })
            .onClick(() => {
              this.selectTerm(index);
            })
          }, (term: TermInfo) => term.id)
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 8, bottom: 24 })
    }
  }

  /** 课程表设置弹窗（bindSheet 半屏）：内容为 ScheduleSettingsPanel 组件 */
  @Builder
  settingsSheet() {
    // 弹窗内容套 MaterialSheetPanel：材质由 Toggle 承载层渲染，bindSheet 必须显式透明底（见外层选项）。
    // SheetSize.MEDIUM 固定高 → 保持 panelFillHeight 默认 true；ScheduleSettingsPanel 根为 Stack、无底色。
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelTitle: T('课程表设置'), panelShowClose: true, panelOnClose: (): void => { this.showSettingsSheet = false; } }) {
      ScheduleSettingsPanel({
        cfg: this.cfg,
        scheduleBg: this.scheduleBg,
        onPickBg: () => { this.pickBackgroundImage(); },
        onClearBg: () => { this.clearBackgroundImage(); },
        onClose: () => { this.showSettingsSheet = false; },
        onCfgChange: (c: ScheduleConfig) => { this.cfg = c; c.save(); },
        currentTermId: AppState.term.id,
        currentTermStart: this.customTermStart,
        onTermStartChange: (d: string) => { this.onTermStartChanged(d); },
        currentTermStartMode: this.termStartMode,
        onTermStartModeChange: (m: string) => { this.onTermStartModeChanged(m); },
        onLocalEditsChange: () => { this.afterOverrideSaved('课程恢复'); },
        // 合并开关改的是课表数据（条数/地点/教师都会变）⇒ 走与调课同一条刷新链路：
        // 重算课表 + 刷卡片 + 重排提醒，否则日历/通知里还是合并前的两条
        onMergeSameChange: () => { this.afterOverrideSaved('课程合并'); }
      })
    }
  }

  /** 课程详情弹窗（bindSheet 半屏）：内容为独立组件 CourseDetailPanel，本地 @State 镜像+回调实时刷新 */
  @Builder
  courseSheet() {
    // 弹窗内容套 MaterialSheetPanel：材质由 Toggle 承载层渲染，bindSheet 必须显式透明底
    // （竖屏/横屏两处 bindSheet 选项均已改）。SheetSize.MEDIUM 固定高 → panelFillHeight 默认 true；
    // CourseDetailPanel 根为 Scroll（自带滚动、无底色），不遮挡材质。
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelTitle: T(this.addMode ? '新建课程' : (this.editMode ? '编辑课程' : '课程详情')), panelShowClose: true, panelOnClose: (): void => {
      this.editMode = false;
      this.addMode = false;
      this.showSheet = false;
    } }) {
      // 同一个半模态面板内切换内容：详情 ↔ 编辑 ↔ 新建。
      // 不复用第二个 bindSheet —— 一个组件只能绑一个，另找宿主反而要多维护两处挂载点。
      if (this.editMode) {
        CourseEditSheet({
          course: this.editCourseItem,
          siblings: this.editSiblings,
          termId: this.currentTerm().id,
          week: this.viewWeek,
          totalWeeks: this.currentTerm().totalWeeks,
          mode: this.addMode ? 'create' : 'edit',
          initScope: this.editScope,
          initWeekday: this.addWeekday,
          initSection: this.addSection,
          customColors: this.customColors,
          onClose: () => {
            this.editMode = false;
            this.addMode = false;
            this.showSheet = false;
          },
          onSaved: () => {
            const wasAdd: boolean = this.addMode;
            this.editMode = false;
            this.addMode = false;
            this.showSheet = false;
            this.afterOverrideSaved(wasAdd ? '新建课程' : '课程修改');
          },
          onColorChange: (oldName: string, newName: string, hex: string) => {
            this.applyCourseColor(oldName, newName, hex);
          }
        })
      } else {
        CourseDetailPanel({
          selected: this.selected,
          customColors: this.customColors,
          courseNames: this.courseNameList(),
          timeText: this.selectedTimeText(),
          week: this.viewWeek,
          noteText: this.noteOf(this.selected),
          occurrenceText: this.occurrenceActionOf(this.selected),
          conflictText: this.conflictOf(this.selected),
          placeable: !this.selected.noSchedule,
          onEdit: () => {
            this.openEdit(this.selected, 0);
          },
          onEditOnce: () => {
            this.openEdit(this.selected, 1);
          },
          onClose: () => {
            this.showSheet = false;
          },
          onColorsChange: (m: Record<string, string>) => {
            this.customColors = m;
          }
        })
      }
    }
  }

  // ══════════ 编辑相关的取数与联动 ══════════

  /** 打开编辑器（scope：0 全部 / 1 本次）；顺便把兄弟时间段一起带过去 */
  private openEdit(c: CourseItem, scope: number): void {
    const base: CourseItem = this.rawOf(c);
    this.editCourseItem = base;
    this.editSiblings = this.siblingsOf(base);
    this.editScope = scope;
    this.addMode = false;
    this.editMode = true;
  }

  /** 点空白格：新建一门课，预填星期与起始节次 */
  private openAdd(weekday: number, section: number): void {
    this.addWeekday = weekday;
    this.addSection = section;
    this.editScope = 0;
    this.editSiblings = [];
    this.editCourseItem = EMPTY_COURSE;
    this.addMode = true;
    this.editMode = true;
    this.showSheet = true;
  }

  /** 剥掉「本周调课」派生后缀，拿回原始条目（找不到就返回入参） */
  private rawOf(c: CourseItem): CourseItem {
    const bid: string = CourseOverlay.baseId(c.id);
    if (bid === c.id) {
      return c;
    }
    for (const x of this.courses) {
      if (x.id === bid) {
        return x;
      }
    }
    return c;
  }

  /** 同一门课的全部时间段（按课程名归并、按原始 id 去重、按星期节次排序） */
  private siblingsOf(c: CourseItem): CourseItem[] {
    const out: CourseItem[] = [];
    const seen: Record<string, boolean> = {};
    for (const x of this.courses) {
      if (x.name !== c.name || x.noSchedule) {
        continue;
      }
      const bid: string = CourseOverlay.baseId(x.id);
      if (seen[bid] === true) {
        continue;
      }
      seen[bid] = true;
      out.push(x);
    }
    out.sort((a: CourseItem, b: CourseItem) =>
      a.weekday !== b.weekday ? a.weekday - b.weekday : a.startSection - b.startSection);
    if (out.length === 0) {
      out.push(c);
    }
    return out;
  }

  /** 该课本周的备注（本次改动的备注优先，其次整门课备注） */
  private noteOf(c: CourseItem): string {
    const termId: string = this.currentTerm().id;
    const o: CourseOverride | null = CourseOverlay.findFor(termId, c, this.viewWeek);
    if (o !== null && o.note.length > 0) {
      return o.note;
    }
    const co: CourseOverride | null = CourseOverlay.findCourseLevel(termId, c);
    return co !== null ? co.note : '';
  }

  /** 该课本周做了什么改动（详情面板提示条），无改动返回空串 */
  private occurrenceActionOf(c: CourseItem): string {
    const o: CourseOverride | null = CourseOverlay.findFor(this.currentTerm().id, c, this.viewWeek);
    return o === null ? '' : CourseOverlay.weekLevelAction(o);
  }

  /** 有备注的「课程|周次」集合，供课表格子画小圆点 */
  private rebuildNoteKeys(): void {
    const termId: string = this.currentTerm().id;
    const total: number = this.currentTerm().totalWeeks;
    const map: Record<string, boolean> = {};
    const list: CourseOverride[] = CourseOverlay.load(termId);
    for (let i = 0; i < list.length; i++) {
      const o: CourseOverride = list[i];
      if (o.note.length === 0 || o.courseId === OVR_WILDCARD) {
        continue;
      }
      const from: number = o.week === OVR_ALL_WEEKS ? 1 : o.week;
      const to: number = o.week === OVR_ALL_WEEKS ? total : CourseOverlay.effEnd(o);
      for (let w = from; w <= to; w++) {
        map[`${o.courseId}|${w}`] = true;
      }
    }
    this.noteKeys = map;
  }

  /** 课程颜色：改名时把旧名字的键迁到新名字（颜色表以课程名为键，不迁就丢色） */
  private applyCourseColor(oldName: string, newName: string, hex: string): void {
    const m: Record<string, string> = {};
    const keys: string[] = Object.keys(this.customColors);
    for (const k of keys) {
      if (k === newName) {
        continue;
      }
      if (k === oldName && oldName !== newName) {
        continue;
      }
      m[k] = this.customColors[k];
    }
    if (newName.length > 0 && hex.length > 0) {
      m[newName] = hex;
    }
    this.customColors = m;
    DataStore.setCourseCustomColors(JSON.stringify(m));
  }

  /**
   * 调课保存后：重读课表（apply 已生效）+ 推桌面卡片 + 重排课前提醒。
   * 少了任何一步都会出现「课表改了但卡片/提醒没改」。
   */
  private afterOverrideSaved(what: string = '调课'): void {
    this.load();
    FormRefresh.refreshAll('override').catch((_e: Object) => {
    });
    NotifyScheduler.rescheduleAll('override').catch((_e: Object) => {
    });
    this.getUIContext().getPromptAction().showToast({
      message: T(`${what}已保存，卡片与提醒将同步更新`),
      duration: 2000
    });
  }

  /** 课程表主体布局 */
  build() {
    // 外层 Stack：导出工坊要盖住顶栏与整个网格，不能塞进 Column（Column 的子项会占布局流）
    Stack() {
    Column() {
      Column() {
        // 顶栏单独包一层：分享面板需要一个空闲宿主（bindSheet 一个组件只能绑一个，
        // 下面学期弹层与课表 Stack 都已占用）。
        // 2.10.14：顶栏回到**布局流**、不再跟随滚动隐藏（只躲底栏）——
        // 用户明确要求「课表只隐藏底部 tab 栏，标题栏钉住」，同时避免顶栏每帧平移
        // 让渐变/模糊层重复采样造成的滚动卡顿。
        Column() {
          this.topBar()
        }
        .width('100%')
        .bindSheet($$this.showShareSheet, this.shareSheet(), {
          height: SheetSize.MEDIUM,
          preferType: SheetType.BOTTOM,
          width: this.sheetWidth,
          dragBar: true,
          showClose: false,
          backgroundColor: Color.Transparent,
          blurStyle: sheetBlurStyle()
        })

        // 导入横幅：只在显示他人课表时出现，避免误以为教务课表变了
        if (this.shareOn) {
          Column() {
            this.importBanner()
          }
          .width('100%')
        }

        // 横屏：左列点阵周次 + 右列（日期栏+课程表）；竖屏：日期栏 + 原 Stack 课程表
        if (this.isLandscape) {
          this.scheduleLandscape()
        } else {
          Stack() {
            Column() {
              // 有缓存课表时直接显示（断网/登录失败也能秒开缓存），仅无数据时显示加载中
              if (this.loading && this.courses.length === 0) {
                LoadingTip()
              } else if (this.courses.length === 0) {
                // 空态必须区分「离线且从没同步过」与「这学期确实没排课」：
                // 前者要去连网，后者要换学期，给出错误的那个等于让用户白折腾
                LoadingTip({ text: NetState.emptyText(T('本学期暂无课程，可点击顶部"切换学期"查看其它学期'),
                  [DataStore.KEY_COURSES]) })
              } else {
                if (this.scheduleBg.length > 0) {
                  Image(`data:image/jpeg;base64,${this.scheduleBg}`)
                    .width('100%')
                    .height('100%')
                    .objectFit(ImageFit.Cover)
                    .position({ x: 0, y: 0 })
                    .opacity(0.85)
                    .zIndex(0)
                }
                this.scheduleTable()
              }
            }
            .width('100%')
            .height('100%')
          }
          .width('100%')
          .layoutWeight(1)
          // 课程表区域：无圆角无裁剪（滑动时上下边缘不再出现圆角缺口）
          // 左右滑动切换上一周/下一周（水平滑动手势，不干扰表格内部垂直滚动）
          .gesture(
            PanGesture({ direction: PanDirection.Horizontal, distance: 12 })
              .onActionStart(() => {
                this.weekDragging = true;
              })
              .onActionUpdate((e: GestureEvent) => {
                this.onWeekDragMove(e.offsetX);
              })
              .onActionEnd(() => {
                this.onWeekDragEnd();
              })
              .onActionCancel(() => {
                this.weekDragging = false;
                this.bounceBack();
              })
          )
          // 课程详情弹层（bindSheet 半屏，内容组件本地镜像+回调实时刷新）
          .bindSheet($$this.showSheet, this.courseSheet(), {
            height: SheetSize.MEDIUM,
            preferType: SheetType.BOTTOM,
            width: this.sheetWidth,
            dragBar: true,
            // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
            showClose: false,
            // 必须显式透明：BindOptions.backgroundColor 默认 Color.White，白底会把 MaterialSheetPanel 的材质整块盖住
            backgroundColor: Color.Transparent,
            blurStyle: sheetBlurStyle(),
            // ⚠ 下滑 / 返回键 / 点遮罩关闭时**系统不会回调 panelOnClose**，
            //   而 editMode/addMode 只在 panelOnClose 与保存回调里复位 ⇒ 会残留。
            //   残留后果：新建课程后随手下滑关闭，再点任意一门课，面板标题变成
            //   「新建课程」、内容是一张空表单（editCourseItem 仍是 EMPTY_COURSE）。
            onDisappear: () => {
              this.editMode = false;
              this.addMode = false;
            }
          })
        }
      }
      .width('100%')
      .height('100%')
      // 背景透明：跟随全局壁纸/主题底色（与其它 Tab 一致）
      .backgroundColor(Color.Transparent)
      .bindSheet($$this.showTermSheet, this.termPickerSheet(), {
        height: SheetSize.FIT_CONTENT,
        preferType: SheetType.BOTTOM,
        width: this.sheetWidth,
        dragBar: false,
        // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
        showClose: false,
        // 必须显式透明：BindOptions.backgroundColor 默认 Color.White，白底会把 MaterialSheetPanel 的材质整块盖住
        backgroundColor: Color.Transparent,
        blurStyle: sheetBlurStyle()
      })
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.showSettingsSheet, this.settingsSheet(), {
      height: SheetSize.MEDIUM,
      preferType: SheetType.BOTTOM,
      width: this.sheetWidth,
      dragBar: true,
      // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
      showClose: false,
      // 必须显式透明：BindOptions.backgroundColor 默认 Color.White，白底会把 MaterialSheetPanel 的材质整块盖住
      backgroundColor: Color.Transparent,
      blurStyle: sheetBlurStyle()
    })

      // 导出工坊（全屏层）：参数 + 实时预览同屏，盖住顶栏与网格。
      // 改前是「菜单点一下 → 生成 → 系统相册确认框」，看不到结果、也没法改参数。
      if (this.showExportStudio) {
        ExportStudio({
          title: T('生成课表图片'),
          filePrefix: this.exportFilePrefix(),
          rev: this.exportRev,
          hint: this.exportHint(),
          disabled: this.courses.length === 0,
          // 箭头包一层：未绑定的方法引用在离屏快照里 this 为 undefined（见 AcademicPage 同款注释）
          params: (): void => {
            this.exportParams();
          },
          card: (): void => {
            this.exportCard();
          },
          onClose: (): void => {
            this.showExportStudio = false;
          }
        })
      }

    }
    .width('100%')
    .height('100%')
  }

  /** 页面消失：注销横竖屏监听 */
  aboutToDisappear(): void {
    // 注销 MediaQuery 监听（只置 null 不会取消注册，回调会持续持有已销毁的组件）
    if (this.landscapeListener !== null) {
      this.landscapeListener.off('change');
      this.landscapeListener = null;
    }
    if (this.wideListener !== null) {
      this.wideListener.off('change');
      this.wideListener = null;
    }

    this.landscapeListener = null;
    this.wideListener = null;
    // 时间线定时器：不清会一直跑着并持有已销毁的组件
    if (this.nowTimer !== -1) {
      clearInterval(this.nowTimer);
      this.nowTimer = -1;
    }
    // 搜索高亮的延时器同理
    if (this.focusTimer !== -1) {
      clearTimeout(this.focusTimer);
      this.focusTimer = -1;
    }
  }

  /** 监听窗口尺寸/方向变化：窗口缩放或旋转时实时切换布局（判定规则见 ResponsiveUtil） */
  private listenLandscape(): void {
    const mq = this.getUIContext().getMediaQuery();
    this.landscapeMq = mq.matchMediaSync(ResponsiveUtil.QUERY_LANDSCAPE).matches;
    this.wideMq = mq.matchMediaSync(ResponsiveUtil.QUERY_WIDE).matches;
    this.applyLayout();
    this.landscapeListener = mq.matchMediaSync(ResponsiveUtil.QUERY_LANDSCAPE);
    this.landscapeListener.on('change', (res: mediaquery.MediaQueryResult) => {
      this.landscapeMq = res.matches;
      this.applyLayout();
    });
    this.wideListener = mq.matchMediaSync(ResponsiveUtil.QUERY_WIDE);
    this.wideListener.on('change', (res: mediaquery.MediaQueryResult) => {
      this.wideMq = res.matches;
      this.applyLayout();
    });
  }

  /** 组合出布局判定：宽 ≥ 600vp 且横向 → 大屏布局，否则手机端布局（见 ResponsiveUtil.isWideLayout） */
  private applyLayout(): void {
    this.isLandscape = ResponsiveUtil.isWideLayout(this.wideMq, this.landscapeMq);
  }

  /** 课程表主体（竖屏/横屏右列共用，保证渲染完全一致、区域大小不变） */
  @Builder
  scheduleTable() {
    Column() {
      // 日期栏（周几行）固定在滚动区**外**：滑课表时它一动不动（2.10.14 恢复）。
      // 上一版把它塞进滚动内容里、靠「顶栏+日期栏一起滑走」来消除空白；现在顶栏常显，
      // 日期栏再跟着滚就会在标题栏下方露一条空白，所以搬回来钉在这里。
      this.weekHeaderBar()
      Row() {
      Scroll(this.gridScroller) {
        Column() {
          Stack({ alignContent: Alignment.TopStart }) {
            Row() {
              this.sectionColumn()
              ForEach(this.weekdays(), (wd: number) => {
                this.dayColumn(wd)
              }, (wd: number) => `day${wd}`)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
            // 切周滑入：只位移这张网格（渲染级变换，不触发布局重排），
            // 超出滚动视口的部分由 Scroll 自身裁剪；日期条不跟着动，数字直接换新的一周
            .translate({ x: this.weekShiftX })

            // 当前时间线已按用户要求取消（原来那条横跨课表的红线 + 左侧时刻气泡）。
            // 它挂在每帧都要参与的网格 Stack 上，又依赖 30 秒一跳的 nowMin，
            // 删掉后课表主体少一层绝对定位的覆盖节点，滚动与换周都更轻。
            // 「现在上的是第几节」的信息仍保留在左侧时间条：当前节次用主题色加粗标出。
          }
          .width('100%')

          Row() {
            Text(`本周共 ${this.weekCourseCount()} 节课`)
              .fontSize(11)
              .fontColor(this.schedTextSec())
            // 课表原文件：查看本次识别所用的原始导入文件（教务系统课表接口原始响应）
            //  改用材质按钮（透明 Toggle 承载层）→ 沉浸光感生效；外距走 btnMargin（自定义组件后不能链式属性）
            MaterialButton({
              btnRadius: 10,
              btnBg: $r('app.color.bg_chip'),
              btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
              btnBorderW: GlassMaterial.borderWidth(),
              btnBorderC: GlassMaterial.borderColor(),
              btnTint: '',
              btnTintRatio: 0,
              btnMargin: { top: 0, right: 0, bottom: 0, left: 8 },
              btnOnClick: (): void => {
                AppState.stack.pushPath({ name: Const.ROUTE_COURSE_RAW });
              }
            }) {
              Text(T('课表原文件'))
                .fontSize(11)
                .fontColor(Theme.colorOf(this.themeColor))
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            }
            Blank()
            Text(T('点击课程查看详情'))
              .fontSize(11)
              .fontColor(this.schedTextSec())
          }
          .width('100%')
          // bottom 100 是"悬浮底栏"预留（课程表页无悬浮底栏），正是课程表与点阵之间大间隙的来源；
          // 改小后（8vp）课程表与点阵间隙 = 8 + 点阵 margin 8 ≈ 16vp
          .padding({ left: 16, right: 16, top: 14, bottom: 8 })

          // 无时间课程（未安排具体时间地点的课程：含 sjkList 线上选修课 + kbList 中节次为空/0 的课，
          // 均不画到周课表格子）：单独列在课表下方，避免"我选了课但课表里没有"的困惑。
          if (this.noScheduleCourses().length > 0) {
            Column() {
              Row() {
                Text(T('无时间课程'))
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.schedTextSec())
                Text(`（${this.noScheduleCourses().length} 门，未安排具体时间）`)
                  .fontSize(11)
                  .fontColor(this.schedTextSec())
              }
              .width('100%')
              ForEach(this.noScheduleCourses(), (c: CourseItem) => {
                Row() {
                  Circle()
                    .width(6)
                    .height(6)
                    .fill(Const.COURSE_FG[c.colorIndex])
                    .margin({ right: 8 })
                  Text(c.name)
                    .fontSize(13)
                    .fontColor($r('app.color.text_primary'))
                    .layoutWeight(1)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(c.credit > 0 ? `${c.credit.toFixed(1)}学分` : '')
                    .fontSize(11)
                    .fontColor(this.schedTextSec())
                    .margin({ left: 8 })
                  Text(c.weeksText.length > 0 ? c.weeksText : '')
                    .fontSize(11)
                    .fontColor(this.schedTextSec())
                    .margin({ left: 8 })
                }
                .width('100%')
                .padding({ top: 6, bottom: 6 })
              }, (c: CourseItem) => `ns-${c.id}`)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: 16, right: 16, bottom: 8 })
          }

          // 平板（大屏）竖屏：点阵周次与课程表在同一滚动区域内一体滑动（手机竖屏不显示；横屏走左列）
          if (this.isTablet && !this.isLandscape) {
            Column() {
              this.weekDotsPanel()
            }
            .width('100%')
            // 底部预留 = 安全区 + 180：提高滚动到底部的余量，点阵最后一行不被导航栏/手势条遮挡
            .padding({ left: 16, right: 16, bottom: this.getUIContext().px2vp(this.bottomInsetPx) + 0 })
            .margin({ top: 8 })
          }
        }
        .width('100%')
        // 滚动内容底部预留：横屏 200vp（用户设定）/ 竖屏 48vp，让课程表（第九节等）能滚动更多、底部不被遮挡
        .padding({ bottom: this.isLandscape ? 200 : 85 })
      }
      .width(this.gridWidth())
      .constraintSize({ maxWidth: '100%' })
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      // 沉浸导航：下滑推走底栏、上滑拉回（跟手）
      .onScroll((_x: number, offY: number) => { NavImmersive.onScrollStep(offY); })
      .onScrollStop(() => { NavImmersive.onScrollStop(); })
      // 滚到顶一律全显：沉到底之后如果内容到顶了，用户视角就是「看不到东西了」，
      // 此时必须把顶栏/底栏还回来（官方 DynamicHide 也是这个规则）
      .onReachStart(() => { NavImmersive.revealFromEdge(); })
      // 三层结构：底层=全局壁纸（穿透可见）；中间=课表背景（图片/自定义色，未设置则透明）；上层=卡片与文字
      .backgroundColor(this.scheduleBg.length > 0 ? Color.Transparent :
        (this.cfg.bgColor.length > 0 ? this.cfg.bgColor : Color.Transparent))
      .align(Alignment.TopStart)
    }
    .layoutWeight(1)
    .width('100%')
    .justifyContent(FlexAlign.Center)
    // 课程查找面板挂在课表外层：竖屏/横屏各自的 Stack 已经绑了课程详情弹层，
    // 同一组件挂第二个 bindSheet 只有最后一个生效，所以另起宿主。
    .bindSheet($$this.showSearchSheet, this.searchSheet(), {
      height: SheetSize.MEDIUM,
      preferType: SheetType.BOTTOM,
      width: this.sheetWidth,
      dragBar: true,
      showClose: false,
      backgroundColor: Color.Transparent,
      blurStyle: sheetBlurStyle()
    })
    }
    .width('100%')
    .height('100%')
  }

  /** 点阵周次选择面板（标题 + 4 列周数网格）：横屏左列与平板竖屏底部共用 */
  @Builder
  weekDotsPanel() {
    Column() {
      Row() {
        Text(T('点阵周次'))
          .fontSize(15)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
        Blank()
      }
      .width('100%')
      .padding({ left: 4, right: 4, bottom: 12 })

      Grid() {
        ForEach(this.weekList(), (w: number) => {
          GridItem() {
            this.weekItemCardGrid(w, () => {
              this.jumpWeek(w);
            })
          }
          // key 带当前周：否则切周后点阵面板里的高亮不跟着走（同 weekPickerSheet 的 pick 键）
        }, (w: number) => `wk${w}_${this.viewWeek === w ? 1 : 0}`)
      }
      .columnsTemplate('1fr 1fr 1fr 1fr')
      .columnsGap(10)
      .rowsGap(12)
      .width('100%')
    }
    .width('100%')
  }

  /** 平板横屏布局：左列点阵周次 + 右列（日期栏+课程表，大小不变） */
  @Builder
  scheduleLandscape() {
    Row() {
      // 左列：点阵周次选择
      Scroll() {
        Column() {
          Row() {
            Text(T('点阵周次'))
              .fontSize(15)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
              .fontColor($r('app.color.text_primary'))
            Blank()
          }
          .width('100%')
          .padding({ left: 4, right: 4, bottom: 12 })

          Grid() {
            ForEach(this.weekList(), (w: number) => {
              GridItem() {
                this.weekItemCardGrid(w, () => {
                  this.jumpWeek(w);
                })
              }
              // key 带当前周：横屏左列是常驻面板，不补选中态就永远停在首次渲染的高亮
            }, (w: number) => `landwk${w}_${this.viewWeek === w ? 1 : 0}`)
          }
          .columnsTemplate('1fr 1fr 1fr 1fr')
          .columnsGap(10)
          .rowsGap(12)
          .width('100%')
        }
        .width('100%')
        .padding({ left: 16, right: 8, top: 12, bottom: 100 })
      }
      .layoutWeight(1)
      .height('100%')
      // 显式交叉轴拉伸：横屏 Row 里 height('100%') 可能不生效，导致该列高度塌缩、滚动受限
      .alignSelf(ItemAlign.Stretch)
      .scrollBar(BarState.Off)
      // 回弹反馈动效：与其他页面滚动容器一致的 Spring 手感（用户要求：横屏点阵支持上下滑+反馈动效）
      .edgeEffect(EdgeEffect.Spring)
      .align(Alignment.Top)
      // 横屏左列（点阵）是独立滚动容器：不喂的话在平板上滑这一列底栏纹丝不动
      .onScroll((_x: number, offY: number) => { NavImmersive.onScrollStep(offY); })
      .onScrollStop(() => { NavImmersive.onScrollStop(); })
      // 滚到顶一律全显：沉到底之后如果内容到顶了，用户视角就是「看不到东西了」，
      // 此时必须把顶栏/底栏还回来（官方 DynamicHide 也是这个规则）
      .onReachStart(() => { NavImmersive.revealFromEdge(); })

      // 右列：课程表（与竖屏同一渲染，大小不变）；日期栏已并入 scheduleTable 的滚动内容
      Column() {
        Stack() {
        if (this.scheduleBg.length > 0) {
          Image(`data:image/jpeg;base64,${this.scheduleBg}`)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .position({ x: 0, y: 0 })
            .opacity(0.85)
            .zIndex(0)
        }
        this.scheduleTable()
      }
      .layoutWeight(1)
      .height('100%')
      // 左右滑动切换上一周/下一周（与竖屏一致）
      .gesture(
        PanGesture({ direction: PanDirection.Horizontal, distance: 12 })
          .onActionStart(() => {
            this.weekDragging = true;
          })
          .onActionUpdate((e: GestureEvent) => {
            this.onWeekDragMove(e.offsetX);
          })
          .onActionEnd(() => {
            this.onWeekDragEnd();
          })
          .onActionCancel(() => {
            this.weekDragging = false;
            this.bounceBack();
          })
      )
      .bindSheet($$this.showSheet, this.courseSheet(), {
        height: SheetSize.MEDIUM,
        preferType: SheetType.BOTTOM,
        width: this.sheetWidth,
        dragBar: true,
        // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
        showClose: false,
        // 必须显式透明：BindOptions.backgroundColor 默认 Color.White，白底会把 MaterialSheetPanel 的材质整块盖住
        backgroundColor: Color.Transparent,
        blurStyle: sheetBlurStyle(),
        // 同横屏：非 panelOnClose 的关闭路径也要复位编辑态（理由见另一个 bindSheet）
        onDisappear: () => {
          this.editMode = false;
          this.addMode = false;
        }
      })
    }
    .layoutWeight(1)
    .height('100%')
    // 显式交叉轴拉伸：修复横屏右列高度塌缩（课程表 Scroll 视口过矮，节数多时底部"第九节"滚不上来）
    .alignSelf(ItemAlign.Stretch)
    // 课程表区域：无圆角无裁剪（与竖屏一致）

    .width('100%')
    .layoutWeight(1)
    .align(Alignment.Top)
    // 灰字广播依赖登记：grayTick 变化触发整页重算 graySecondary/grayTertiary 文本色（恒真不改变视觉）
    .opacity(this.grayTick >= 0 ? 1 : 1)
    }
  }
}