/**
 * 学业情况：
 *  - 平均学分绩点 GPA（大字号）
 *  - 4 个统计卡：已修 / 在读 / 未修 / 未通过
 *  - 课程分类与修读情况（点击分类查看：已完成 / 在读 / 未修 / 未通过 课程）
 *  - 未通过课程列表
 *  - 学业提醒
 *
 * 数据来源：JwApi.getAcademic() 解析完正方学业页纯文本得到总体统计；
 * 课程分类与详情从成绩（ScoreItem.kclbmc）+ 课表数据组合产生。
 *
 * 卡片外观接入（照首页 HomeView / 关于页 AboutPage 的写法推广）：
 *  - 7 张页面级卡片（GPA / 总体成绩 / 成绩分布 / 已修在读未修未通过 / 课程分类 / 课程明细 / 学业提醒）
 *    统一用 `MaterialCard` 承载（材质层在卡片内部、位于内容之下），材质生效时卡片自身的
 *    底色/磨砂/亮边/阴影一并让出，每张卡只有一层视觉；关闭光感回落为原来的纯色/毛玻璃卡片；
 *  - 原卡片上的 `.padding(...)` / `.borderRadius(...)` / `.margin(...)` / `.alignItems(...)`
 *    一律改走 `cardPadding` / `cardRadius` / `cardMargin` / `cardAlignItems`
 *    （尾随闭包初始化的自定义组件之后不能再链式加属性）；不对称 padding（{ top: 18, bottom: 18 }）
 *    挂到内部内容容器上，间距与原值逐张对齐；
 *  - 「展开全部 / 收起」是纯文字链（无胶囊底），保持原写法不改为材质按钮；
 *    卡片内部的子块（进度条、序号圆圈）同样保持原自绘玻璃写法（材质卡内部不再叠第二层材质）。
 */
import { JwApi, FetchResult } from '../api/JwApi';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { DataStore } from '../common/DataStore';
import { CacheTtl } from '../common/CacheTtl';
import { LogStore } from '../common/LogStore';
import { Notify, NotifyLevel } from '../common/Notify';
import { ExportStudio } from './common/ExportStudio';
import { ExportStyle } from '../common/ExportStyle';
import { ExportCheckRow } from './common/ExportSheetKit';
import { AntiPeepManager } from '../common/AntiPeepManager';
import { SensitiveText } from '../common/PrivacyShield';
import { ScoreMetrics, ScoreMetricsCalc } from '../common/ScoreMetrics';
import { CourseItem, AcademicReport, CreditCategory, OfficialScoreParts, OverallGradeStats, OverallGrades, ScoreItem, TermInfo, TermGpa, TermScore, LevelExamSummary, LevelExamItem, PlanProgress } from '../model/Models';
import { TermArchiveSection } from './TermArchiveSection';
import { EMPTY_REPORT } from '../model/Empty';
import { LoadingTip, PageHeader, StatCell } from './common/UiKit';
import { ChevronRight } from './common/ChevronRight';
import { AntiPeepOverlay } from './common/AntiPeepOverlay';
import { WallpaperFill } from './common/WallpaperFill';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperTone } from '../common/WallpaperTone';
// 沉浸光感：卡片统一走 MaterialCard（材质承载层在卡片内容之下，材质生效时卡片底色/磨砂/亮边/阴影
// 一并让出，每张卡只剩一层视觉）
import { MaterialCard, MaterialSheetPanel } from './common/MaterialCard';
import { MaterialButton } from './common/MaterialButton';
import { SheetUtil } from '../common/SheetUtil';
import { sheetBlurStyle } from '../common/SystemMaterial';
import { ImageExport, ExportResult } from '../common/ScoreImageExport';
import { common } from '@kit.AbilityKit';
import { T, I18n } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';
import { DeviceForm } from '../common/DeviceForm';
import { ProgressRing } from './common/ProgressRing';
import { OfflineBar } from './common/OfflineBar';
import { GpaStat } from '../common/GpaStat';
import { NetState } from '../common/NetState';

/** 成绩明细统计结果（基于成绩接口，非未开放的学业情况页） */
interface GradeStats {
  passed: number;
  failed: number;
  totalCredit: number;
}

/**
 * 学业提醒条目（结构化，而不是一段拼好的句子）。
 *
 * 为什么拆成 title + detail 而不是只留一个 text：
 *   ① 标题只放「指标 + 当前值 + 参照线」，这类信息可以一眼扫过；
 *   ② 结论（要不要处理、怎么处理）放 detail，用户再决定读不读；
 *   ③ 分档判定由**规则自己**给出 level，不再靠正则猜文案里有没有「留降级」——
 *      改文案就改坏分类，是以前最脆的一环。
 *
 * level：2 = 预警（触及学校硬性红线，有留降级 / 学位不授后果）
 *        1 = 关注（未达要求或需要尽早处理，但没有即时后果）
 *        0 = 达标（信息性，默认折叠，不占注意力）
 */
interface WarnRule {
  /** 规则标识（仅用于 key，稳定不变） */
  id: string;
  level: number;
  title: string;
  detail: string;
}

/** 取值区间（走势纵轴用） */
interface ValueRange {
  lo: number;
  hi: number;
}

/** 必修未通过聚合：门数与学分（同一份遍历同时得到，避免两处口径漂移） */
interface FailStats {
  count: number;
  credit: number;
}

/** 数值占位符：教务未提供真实数据时一律显示它，绝不编造分数/绩点 */
const NO_DATA: string = '--';

@Component
export struct AcademicPage {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  private static lastFetchMs: number = 0;
  /**
   * 页面级网络防抖（**只防抖，不承担缓存语义**）。
   *
   * 「缓存新不新鲜」由数据层的 `CacheTtl` 判定，页面只管一件事：短时间内反复进出
   * 学业页（切 Tab、返回再进）不要每次都打一轮教务。90 秒足够挡住这些无意义往返，
   * 又不会把本该发生的后台刷新拦掉。
   *
   * ⚠ 早前这里是 `CacheTtl.HEAVY_MS`（30 分钟）并与数据 TTL 等长。那是个错误设计：
   *   两者同长，谁先到点说不清，结果既拦掉了缓存过期后本该发生的后台刷新，
   *   又没让页面更快 —— 用户看到的还是「进页面先转圈」。
   */
  private static readonly MIN_GAP_MS: number = 90 * 1000;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  /** 灰字广播订阅：颜色表达式需传 this.grayTick 才登记响应式依赖（否则改色不实时刷新） */
  @StorageProp('grayTick') @Watch('onTrendRedraw') grayTick: number = 0;
  /** 响应式依赖：玻璃/灰字设置变化时即时刷新本页（取值经 GlassMaterial 静态方法读取） */
  @StorageProp('glassStrength') glassStrength: number = 70;
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('isDarkMode') @Watch('onTrendRedraw') isDarkMode: boolean = false;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /** 壁纸亮度（文字自适应用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @State report: AcademicReport = EMPTY_REPORT;
  @State courses: CourseItem[] = [];
  @State termScores: TermScore[] = [];
  /** 学期档案卡重算版本号：本页每次拉完成绩后自增，档案卡据此重算（档案数据取自同一批缓存） */
  @State archiveRev: number = 0;
  /** 总体成绩统计（移植自参考项目「成绩-总体」：累计绩点/已修学分/总课程 + 成绩分布） */
  @State overallStats: OverallGradeStats | null = null;
  /** 总体成绩 - 课程明细（含成绩/学分/绩点） */
  @State overallCourses: ScoreItem[] = [];
  /** 课程明细是否展开（默认只显示前 8 条） */
  @State detailExpanded: boolean = false;
  /** 学业总评成绩展示开关（南医大 2023 级起重要指标，可自定义显隐） */
  @State showOverallScore: boolean = true;
  /** 顶部 GPA 卡片显示内容：'gpa'=平均学分绩点 / 'overall'=学业总评成绩（持久化，可切换） */
  @State gpaCardMode: string = 'gpa';
  /** tab 内嵌模式：true=作为底部 tab 页渲染（无 NavDestination/返回键），false=二级推送页 */
  @Prop isTab: boolean = false;
  /** 等级考试汇总（四六级 CET4/CET6 + 计算机等级，来自考级项目报名接口） */
  @State levelExams: LevelExamSummary | null = null;
  /** 培养方案完成情况（教学执行计划 N153540 计算：在读/未修/应修学分） */
  @State planProgress: PlanProgress | null = null;
  /** 学期名称缓存（termId → label，避免重复构建） */
  private termLabels: TermInfo[] = [];
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  /** 统计卡点击弹窗：当前展开的统计类型（''=关闭；passed/failed/studying/unearned/band/category） */
  @State showStatSheet: boolean = false;
  @State statSheetTitle: string = '';
  @State statSheetKind: string = '';
  /** 弹窗直接展示的课程列表（新 kind 用预置列表，避免 @Builder 内动态查询受限） */
  @State statSheetList: ScoreItem[] = [];
  /** 弹窗空态说明文案（在读/未修等无数据源时） */
  @State statSheetHint: string = '';
  /** 在读/未修课程名列表（来自培养方案计算，纯课程名展示） */
  @State statSheetNames: string[] = [];
  /** 手动已修白名单（课程名列表，响应式，标记/取消后即时刷新统计） */
  @State planWhitelist: string[] = [];
  /** 导出图片：是否显示选择面板 / 是否导出中 */
  @State showExportSheet: boolean = false;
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
    this.showStatSheet = false;
    this.showExportSheet = false;
  }

  /**
   * 首页/后台刷新完成信号。
   *
   * 学业页挂在 `TabContent` 里**常驻不销毁**，`aboutToAppear` 只跑一次；而 `refreshAll`
   * 可能在任意时刻把它需要的数据刷新落盘。没有这个信号，刷新成功后本页仍停在
   * 进页那一刻的旧值上，只能靠用户手动下拉。
   *
   * ⚠ 回调里**只从缓存回填，绝不发请求** —— 否则 refreshAll → tick → 回填 → 请求 →
   *   refreshAll 会形成环。
   */
  @StorageProp('dataRefreshTick') @Watch('onRefreshTick') refreshTick: number = 0;

  private onRefreshTick(): void {
    if (this.loading) {
      // 骨架屏期间由 load() 自己推进，这里插手会和它的赋值顺序打架
      return;
    }
    this.fillFromCache();
  }

  /** 导出模块选择：'overview'=学业概览 / 'detail'=课程明细 / 'warning'=学业提醒（可多选，空=全部） */
  @State exportModules: string[] = ['overview', 'detail', 'warning'];
  /**
   * 导出参数版本号：工坊（`ExportStudio`）观察不到本页的 @State，
   * 每次改参数都 +1，由它的 `@Watch` 触发重画预览。
   * ⚠ 新增任何影响导出内容的参数，改完必须 `this.exportRev++`，否则预览不刷新。
   */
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
  /** 学期 GPA 走势（本地计算，来自 KEY_OVERALL_GRADES，不发网络请求） */
  @State @Watch('onTrendRedraw') gpaTrendList: TermGpa[] = [];
  /**
   * 走势图指标：`'gpa'` = 学期均绩点（默认） / `'score'` = 学期学业总评（CC×70%+NC×30%，仅初修）。
   * 两者同图不同量纲（4.5 满绩 vs 100 分制），所以纵轴比例、均值线、脚注文案全部要跟着切。
   */
  @State @Watch('onTrendRedraw') trendMetric: string = 'gpa';
  /** 走势图形态：`'bar'` = 柱状（默认） / `'line'` = 折线 */
  @State @Watch('onTrendRedraw') trendStyle: string = 'bar';
  /**
   * 绘图区实测宽度（vp，0 = 还没量到）。仅用于首帧按正文宽估算 —— 折线的真实坐标
   * 一律取自 Canvas 的 `ctx.width`，不再依赖这个测量值（见 `drawTrend()`）。
   */
  @State private plotW: number = 0;
  /**
   * 走势图折线/面积的画布上下文。
   *
   * 为什么从 `Shape + Path.commands` 换成 `Canvas`（真机踩过的三类坑，逐个对应）：
   *  ① **单位**：`Path.commands` 的坐标单位是 **px**，而圆点、网格、刻度全是 **vp** 布局。
   *     把 vp 数值直接塞进 commands，曲线就被按 1/屏幕密度 缩小并锚在绘图区左上角 ——
   *     真机表现是「线只画到中间、面积像一块矩形、圆点整排落在曲线之外」。
   *  ② **陈旧坐标**：commands 是字符串属性，一旦某次 build 用错了当时的 plotW/plotHeight，
   *     后续只有绘图区尺寸变化时才会重算，曲线就长期停在一个错的比例上。
   *  ③ **坐标空间**：`Shape.viewPort` 与子节点 width/height 的关系是「视口与组件尺寸不同就
   *     自动缩放适配」，一旦视口没显式对齐，就又变成另一套虚拟坐标。
   * `CanvasRenderingContext2D` 的坐标单位**默认就是 vp**（unit=DEFAULT），`ctx.width/height`
   * 直接给出画布的 vp 尺寸，与圆点的布局坐标天然同一套 —— 线头必定落在圆点圆心。
   * 代价是 Canvas 不会随状态自动重绘，必须显式 `drawTrend()`（onReady + @Watch 触发）。
   */
  private trendSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private trendCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.trendSettings);
  /**
   * 走势图上被点选的学期（存 `termLabel` 而不是数组下标）。
   *
   * 存下标会在两种情况下错位：① 刷新后新增/删除了学期，同一个下标指向另一个学期；
   * ② GPA 与总评两个口径的学期集合可能不等（某学期全是等级制外的无分课程时该点不出现）。
   * 存标签后，`trendSelIndex()` 每次按当前点位实时查找，找不到就自然失效 ——
   * 不需要在 build 里改 state（build 中改状态会被 ArkUI 判为非法），也不会显示错学期。
   */
  @State trendSelTerm: string = '';
  /** 学业提醒「已达标」条目是否展开（默认折叠：达标项不该和预警抢注意力） */
  @State showPassedWarn: boolean = false;
  /** 网络是否可用（离线时只读缓存、不发请求，并在页内给出离线提示） */
  @StorageProp('netOnline') netOnline: boolean = true;
  /** 敏感数值打码开关版本号（订阅后 GPA / 学分 才会跟着开关刷新，见 SensitiveText） */
  @StorageProp('privacyRev') privacyRev: number = 0;
  /**
   * 大屏判定与正文限宽：走 `DeviceForm` 的全局广播（`uiSizeClass` / `uiWinW`），
   * 不自己注册 mediaquery —— 本工程所有页面共用这一套断点，
   * 自己再算一遍迟早出现「同一个窗口在 A 页算大屏、在 B 页算手机」。
   */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  @StorageProp('uiWinW') uiWinW: number = 0;
  /**
   * 疏密档（`compact` / `normal` / `roomy`）—— 与 `uiSizeClass` 是**两个维度**，
   * 不能互相替代：
   *   · `uiSizeClass` 按宽算档（能不能并排），决定「几列」；
   *   · `uiDensity` 看**高度**是否够用（`< 540` 一律 compact），决定「留白给多少」。
   * 手机横屏 / 折叠内屏横屏是「宽 800 但高 380」：按宽算已经是 expanded，
   * 可垂直空间只有竖屏的一半，卡片内边距 18、间距 14、走势图 168 全部照旧，
   * 结果一屏连一张卡都放不下 —— 这类窗口必须靠 density 收留白。
   */
  @StorageProp('uiDensity') uiDensity: string = 'normal';

  /** 页面出现：触发学业数据加载 */
  aboutToAppear(): void {
    // 读取学业总评成绩展示开关（默认开启）
    this.showOverallScore = DataStore.get(DataStore.KEY_SHOW_OVERALL_SCORE) !== '0';
    this.gpaCardMode = DataStore.get(DataStore.KEY_GPA_CARD_MODE) === 'overall' ? 'overall' : 'gpa';
    // 走势图的指标与形态：白名单归一，脏值（含未来新增枚举）一律回默认，
    // 不要用二值三元 —— 那样以后加第三种形态会被静默吞掉（见「枚举设置读写共用同一张白名单」）
    const metric: string = DataStore.get(DataStore.KEY_TREND_METRIC);
    this.trendMetric = metric === 'score' ? 'score' : 'gpa';
    const style: string = DataStore.get(DataStore.KEY_TREND_STYLE);
    this.trendStyle = style === 'line' ? 'line' : 'bar';
    this.load();
    // 启动防窥保护监听
    AntiPeepManager.acquire('academic');
  }

  aboutToDisappear(): void {
    AntiPeepManager.release('academic');
  }

  /** 是否双列布局：窗口宽 ≥ 600vp（平板竖屏 / 平板横屏 / PC 窗口）才并排，手机保持单列 */
  /**
   * 页面级「两列并排」开关。
   *
   * ⚠ 阈值不再是「非 compact 就算宽」。MEDIUM（600~839）确实够放两列**容器**，
   *   但两列各占一半后，卡片内部只剩约 290vp —— 成绩分布的五档图例（色点 + 档名 +
   *   门数 + 百分比）在这个宽度里挤成一团，卡片比左侧矮一大截。
   *   所以并排要求窗口 ≥ 900vp（expanded 起），此时单张卡约 420vp，五档才排得开。
   *   MEDIUM 一律单列，宁可上下排也不要两张都看不清。
   */
  private wide(): boolean {
    if (this.uiSizeClass === '' || this.uiSizeClass === 'compact') {
      return false;
    }
    if (this.uiWinW <= 0) {
      // 尚未测量到窗口宽：退回按档位判断（expanded / huge 才有把握并排）
      return this.uiSizeClass === 'expanded' || this.uiSizeClass === 'huge';
    }
    return this.uiWinW >= 900;
  }

  /**
   * 卡片内部是否还能再并排一次（结构区的「学分类别 + 课程明细」）。
   *
   * ⚠ 判定必须用**正文实宽**，不能用窗口宽 `uiWinW`：
   *   正文被 `DeviceForm.contentWOf` 限宽（MEDIUM/HUGE 档 760 / 900 / 1040），
   *   窗口从 900 拉到 1439 这一段正文一直是 900vp，列宽根本没变过。
   *   改前写 `uiWinW >= 1320`，于是窗口 1200（每列 443）不并排、
   *   窗口 1320（每列 443，一模一样）却突然并排 —— 拖动 PC 窗口时结构区会
   *   在没有实际空间变化的位置跳一下，属于"断点定错了维度"。
   *
   * 阈值 443 的由来：并排后每列 (正文 − 14) / 2，课程明细一行要放下
   * 「课名 + 学分 + 绩点 + 分数」四段；443 时课名只剩 150 出头就全是省略号了。
   */
  private cardWide(): boolean {
    if (!this.wide()) {
      return false;
    }
    // 900 = 443 × 2 + 14：并排后每列 443，正是课程明细「课名 / 学分 / 绩点 / 分数」
    // 四段的最小可用列宽。正文到不了 900 就不并排 —— 宁可上下排，也不把四段挤成省略号。
    // 留 2vp 容差：内边距走 `Math.round`，窗口 1439 时正文会算成 899，
    // 不补容差就会在 1439（不并排）→1440（并排）之间闪一下，属于假断点。
    return this.bodyWidth() >= 898;
  }

  /**
   * 正文实际宽度（vp）。
   *
   * = 窗口宽 − 两侧内边距。内边距是 `bodySidePad` 算出来的「限宽居中」留白，
   * 加在**整窗**上，所以窗口 1200 时正文仍是 900（不是 900 − 300）。
   * 窗口窄于限宽时内边距退回 16，正文即窗口宽 − 32。
   */
  private bodyWidth(): number {
    const win: number = this.uiWinW;
    if (win <= 0) {
      return 0;
    }
    return win - this.sidePad() * 2;
  }

  /** 正文左右内边距：超宽窗口把内容收窄居中（手机/平板竖屏仍是 16，与改动前一致） */
  private sidePad(): number {
    return DeviceForm.bodySidePad(this.uiSizeClass, this.uiWinW, 16);
  }

  /**
   * 卡片内边距：手机竖屏 18（基准），矮屏 14，平板 / PC 20。
   *
   * 只按 density 分档、不按宽度：高度 < 540 的窗口（手机横屏、折叠内屏横屏、
   * 折叠外屏近方形）每屏只有 380 出头，18 → 14 每张卡省 8vp，
   * 一屏就能从「一张卡露一半」变成「整张卡 + 下一张的开头」。
   * 反过来平板 / PC 上 20 让卡片不显局促。
   */
  private cardPad(): number {
    if (this.uiDensity === 'compact') {
      return 14;
    }
    if (this.uiDensity === 'roomy') {
      return 20;
    }
    return 18;
  }

  /**
   * 卡片之间的垂直间距（同时也是并排时两列的水平间距）。
   *
   * 全页统一走这个函数，不要再各写 14 —— 卡片内边距按密度变了、间距不变的话，
   * 矮屏上「卡内 14 / 卡间 14」会让相邻两张卡糊成一片，分不清边界在哪。
   */
  private gap(): number {
    if (this.uiDensity === 'compact') {
      return 10;
    }
    if (this.uiDensity === 'roomy') {
      return 16;
    }
    return 14;
  }

  /**
   * 加载学业数据：**缓存先行，网络后台**。
   *
   * 时序（用户实际看到的）：
   *  ① 同步读盘回填六份缓存 → 立刻出画面（几十毫秒，无网络）
   *  ② 有缓存时 `loading = false`，骨架屏根本不出现
   *  ③ 网络请求在渲染之后才发，谁回来谁上屏，全程不挡 UI
   *
   * ⚠ `loading` 的语义必须严格是「**没有任何东西可显示**」—— 它是骨架屏的唯一开关。
   *   改前无条件 `= true`，等于把已经躺在磁盘上的成绩再盖一层 LoadingTip 去等网络，
   *   这才是「进学业页先空屏 1~3 秒」的直接原因。
   */
  /**
   * 六块学业数据「从缓存回填」，返回是否存在任何可显示内容。
   *
   * 三条判据的改动理由（都是"有缓存却显示空 / 显示一页 0"的直接原因）：
   *  · `hasReport` 原来用 `gpa > 0 || totalRequired > 0`。南医大没有部署 xsxyqk
   *    （学业情况）模块，`getAcademic` 里这两个字段**恒为 0** ⇒ 即使 `cache_academic`
   *    有内容也永远不会回填。
   *  · `termScores` 原来无条件覆盖，缓存为空时直接把界面上已有的成绩抹掉。
   *  · `hasCache` 原来只看「读到了非 null 对象」。一次网络抖动写进去的空对象也算数，
   *    于是既不显示骨架屏也不显示空态 —— 用户看到的是一整页 0。
   */
  private fillFromCache(): boolean {
    // ⚠ 整段必须包 try：这里调的 `loadJSON` / `migrateOverallCacheOnce` / `gpaTrend`
    //   全都在 `load()` 的 try 之外。一旦解析老版本缓存时抛异常（字段改名、半截写入、
    //   磁盘读失败都算），`aboutToAppear → load()` 就变成**未捕获的 Promise rejection**，
    //   页面直接停在骨架屏 —— 正是「aboutToAppear 副作用无 try/catch ⇒ 白屏」那条。
    //   异常时按「没有缓存」处理（返回 false），流程继续走网络拉取，页面仍能出内容。
    try {
    const cached: AcademicReport = JwApi.loadCachedAcademic();
    if (AcademicPage.reportHasData(cached)) {
      this.report = cached;
    }
    const cachedCourses: CourseItem[] = JwApi.loadCachedCourses();
    if (cachedCourses.length > 0) {
      this.courses = cachedCourses;
    }
    const cachedScores: TermScore[] = JwApi.loadCachedTermScores();
    if (cachedScores.length > 0) {
      this.termScores = cachedScores;
    }
    const cachedOverall: OverallGrades | null = JwApi.loadOverallGradesLocal();
    if (cachedOverall !== null) {
      this.overallStats = cachedOverall.stats;
      this.overallCourses = cachedOverall.courses;
    }
    const cachedLevelExams: LevelExamSummary | null = JwApi.loadCachedLevelExams();
    if (cachedLevelExams !== null) {
      this.levelExams = cachedLevelExams;
    }
    const cachedPlan: PlanProgress | null = JwApi.loadCachedPlanProgress();
    if (cachedPlan !== null) {
      this.planProgress = cachedPlan;
    }
    this.planWhitelist = DataStore.planPassWhitelist();
    // 走势按缓存算一次（纯本地，不发请求）。走 syncGpaTrend 而不是直接赋值：
    // 内容没变就不写 state，避免每次 dataRefreshTick 都让整张图重绘一遍。
    this.syncGpaTrend();
    this.archiveRev = this.archiveRev + 1;

    const hasReport: boolean = AcademicPage.reportHasData(cached);
    const hasOverall: boolean = cachedOverall !== null && cachedOverall.courses.length > 0;
    const hasLevel: boolean = cachedLevelExams !== null && cachedLevelExams.hasData;
    const hasPlan: boolean = cachedPlan !== null && cachedPlan.available;
    return hasReport || this.courses.length > 0 || this.termScores.length > 0
      || hasOverall || hasLevel || hasPlan;
    } catch (e) {
      LogStore.log('学业', '缓存回填', '异常', LogStore.errorOf(e as Object));
      return false;
    }
  }

  /** 学业报告里是否有任何有效内容（本校 gpa / totalRequired 恒为 0，不能只看这两个） */
  private static reportHasData(r: AcademicReport): boolean {
    return r.gpa > 0 || r.totalEarned > 0 || r.totalRequired > 0 || r.categories.length > 0;
  }

  private async load(force: boolean = false): Promise<void> {
    // ① 缓存回填（全部同步读，不发网络）
    const hasCache: boolean = this.fillFromCache();

    // ② 有东西可显示就绝不进骨架屏
    this.loading = !hasCache;

    LogStore.log('学业', '页面加载', '开始',
      `先展示缓存 课程${this.courses.length}节 成绩${this.termScores.length}学期 有缓存=${hasCache}`);

    // ③ 防抖：仅拦住「短时间内反复进出」，下拉刷新走 force 不受限
    if (!force && hasCache && Date.now() - AcademicPage.lastFetchMs < AcademicPage.MIN_GAP_MS) {
      this.archiveRev = this.archiveRev + 1;
      LogStore.log('学业', '页面加载', '缓存有效', '90 秒内已拉取过，本次只用缓存');
      return;
    }
    // ④ 离线短路：没有网络时六路请求必然全部失败（每路 timeout 5~7s），
    //    结果只是让用户白等一下再看到同一份缓存。直接跳过，改用页内离线提示告知数据年龄。
    //    下拉刷新（force）仍放行：网络可能刚恢复，用户主动重试要给真实结果。
    if (!force && !NetState.online() && !JwApi.USE_MOCK) {
      this.loading = false;
      this.archiveRev = this.archiveRev + 1;
      LogStore.log('学业', '页面加载', '离线', '无网络，仅展示本机缓存');
      return;
    }
    try {
      // 六路**并行**拉取：谁先完成谁先上屏（此前串行 await，后面的数据要干等前面的）
      // 每路都只在「拿到有效内容」时覆盖 state：接口失败时会回退缓存，回退值可能是
      // 一个空报告 / 空数组，直接赋值会把屏幕上已经显示好的数据抹成空。
      const p1: Promise<void> = JwApi.getAcademic(force)
        .then((r: AcademicReport): void => {
          if (AcademicPage.reportHasData(r)) {
            this.report = r;
          }
        })
        .catch((): void => {
        });
      const p2: Promise<void> = JwApi.getCoursesSmart(AppState.term.id, false)
        .then((c: CourseItem[]): void => {
          if (c.length > 0) {
            this.courses = c;
          }
        })
        .catch((): void => {
        });
      // 这三个接口**自身没有 TTL**（每次调用都会真发请求），由页面按缓存年龄决定要不要拉：
      //   · 成绩 / 总成绩 30 分钟（与 CacheTtl.HEAVY_MS 对齐）
      //   · 等级考试 10 分钟（数据几乎不变，只有出分季才有意义）
      // 刚取过就直接跳过，既省教务请求，也让首屏不会因为它们在后台刷新而反复重排。
      // 下拉刷新走 force，永远真拉。
      const needScores: boolean = force || !CacheTtl.isFreshHeavy(DataStore.KEY_TERM_SCORES);
      const needOverall: boolean = force || !CacheTtl.isFreshHeavy(DataStore.KEY_OVERALL_GRADES);
      const needLevel: boolean = force || !CacheTtl.isFreshNormal(DataStore.KEY_LEVEL_EXAMS);
      // 用 `fetchWithRetry`：失败先补拉一次，仍失败才回退上一次的值。
      // 这三块（成绩 / 总成绩 / 等级考试 / 培养方案）都是「要么全有要么全无」的整块数据，
      // 教务接口偶发抖一下就让整块显示为空，代价远大于补拉一次的开销。
      // ⚠ 只在 `ok` 为真且内容非空时覆盖 state —— 失败时保持屏幕上已有的数据不动。
      const p3: Promise<void> = needScores
        ? JwApi.fetchWithRetry<TermScore[]>('成绩', () => JwApi.getTermScores(), this.termScores)
          .then((r: FetchResult<TermScore[]>): void => {
            if (r.ok && r.data.length > 0) {
              this.termScores = r.data;
            }
          })
        : Promise.resolve();
      const p4: Promise<void> = needOverall
        ? JwApi.fetchWithRetry<OverallGrades | null>('总体成绩',
          () => JwApi.getOverallGrades(force), JwApi.loadOverallGradesLocal())
          .then((r: FetchResult<OverallGrades | null>): void => {
            const o: OverallGrades | null = r.data;
            if (r.ok && o !== null) {
              this.overallStats = o.stats;
              this.overallCourses = o.courses;
            }
          })
        : Promise.resolve();
      const p5: Promise<void> = needLevel
        ? JwApi.fetchWithRetry<LevelExamSummary | null>('等级考试',
          () => JwApi.getLevelExams(force), JwApi.loadCachedLevelExams())
          .then((r: FetchResult<LevelExamSummary | null>): void => {
            const le: LevelExamSummary | null = r.data;
            if (r.ok && le !== null) {
              this.levelExams = le;
            }
          })
        : Promise.resolve();
      const p6: Promise<void> = JwApi.fetchWithRetry<PlanProgress | null>('培养方案',
        () => JwApi.getPlanProgress(force), JwApi.loadCachedPlanProgress())
        .then((r: FetchResult<PlanProgress | null>): void => {
          const pp: PlanProgress | null = r.data;
          if (r.ok && pp !== null) {
            this.planProgress = pp;
          }
        });
      await Promise.all([p1, p2, p3, p4, p5, p6]);
      AcademicPage.lastFetchMs = Date.now();
      // 走势在这里统一重算一次，而不是塞在 p4 里。
      //
      // `JwApi.gpaTrend()` 的数据源是「总体成绩缓存」，**只有当它不足两个学期时才退回
      // 合并学期成绩缓存（p3）**。改前只在 p4 成功时重算 —— 于是新用户（总体成绩还没
      // 攒够两个学期、图上完全依赖 p3 那一路）下拉刷新拿到新成绩后，走势图纹丝不动，
      // 得退出重进才更新。放到 Promise.all 之后，两路谁成功都能覆盖到。
      // 失败时读到的仍是旧缓存，结果与改动前一致，不会把已有图抹掉。
      this.syncGpaTrend();
      // 成绩/总成绩刚落盘：让学期档案卡按最新缓存重算（纯本地，无额外请求）
      this.archiveRev = this.archiveRev + 1;
      LogStore.log('学业', '页面加载', '完成', '六路并行拉取结束（各数据完成即上屏）');
    } catch (e) {
      // 网络异常时保持缓存
      this.archiveRev = this.archiveRev + 1;
      LogStore.log('学业', '页面加载', '网络异常', LogStore.errorOf(e as Object));
    }
    this.loading = false;
  }

  /** 下拉刷新：重新加载学业情况 */
  private async buttonRefresh(): Promise<void> {
    if (this.refreshing) {
      return;
    }
    // 离线时用户主动刷新：先明确说一句，否则结果是"转了一圈什么都没变"，
    // 用户会以为按钮坏了。仍然放行请求 —— 网络可能刚刚恢复而系统监听还没回调。
    if (!NetState.online() && !JwApi.USE_MOCK) {
      Notify.warn(this.getUIContext(), T('当前无网络，正在尝试重连…'));
    }
    this.refreshing = true;
    try {
      await this.load(true);
    } finally {
      // ⚠ 必须在 finally 里复位。`load()` 的 try 只包住网络那一段，缓存回填抛异常时
      //   会一路抛到这里 —— 留在 true 的后果是顶栏「刷新」永久变灰、下拉圈永远转，
      //   用户只能杀进程。
      this.refreshing = false;
    }
  }

  private async onRefresh(): Promise<void> {
    try {
      await this.load(true);
    } finally {
      // `refreshing` 是 Refresh 组件的双绑状态：卡在 true 就是「下拉刷新圈不消失」
      this.refreshing = false;
    }
  }

  /** 切换导出模块勾选 */
  private toggleExportModule(m: string): void {
    const idx: number = this.exportModules.indexOf(m);
    if (idx >= 0) {
      this.exportModules.splice(idx, 1);
    } else {
      this.exportModules.push(m);
    }
    this.exportModules = this.exportModules.slice(0);
    // 通知工坊重画预览（少了这一行，勾选变了但预览还是老样子）
    this.exportRev++;
  }

  /** 导出模块是否勾选 */
  private isExportModule(m: string): boolean {
    return this.exportModules.indexOf(m) >= 0;
  }

  /**
   * 导出学业情况：打开工坊（参数 + 预览同屏，保存/分享都在工坊里）。
   *
   * 改前是「点按钮 → 生成 → 弹系统相册确认框」：用户看不到内容就得先决定存不存，
   * 参数想改还得关掉重来。现在生成与保存彻底拆开 —— 工坊先出 0.7 倍预览，
   * 改参数即时重画，满意了保存时才按 1:1 重出原图。
   */
  private openExportStudio(): void {
    if (this.exportModules.length === 0) {
      Notify.warn(this.getUIContext(), T('请至少选择一个导出模块'));
      return;
    }
    this.showExportSheet = true;
  }

  /** 导出文件名前缀（落盘与分享标题共用，含日期） */
  private exportFilePrefix(): string {
    const now: Date = new Date();
    const dateStr: string = `${now.getFullYear()}${String(now.getMonth() + 1).padStart(2, '0')}`
      + `${String(now.getDate()).padStart(2, '0')}`;
    return `学业情况_${dateStr}`;
  }
  private currentGpa(): number {
    // report.gpa 来自 xsxyqk 学业情况接口（南医大未部署，常为 0）；
    // 为 0 时回退到总体成绩统计的累计绩点（成绩明细加权计算，真实可靠）。
    // ⚠ 必须 `Number()` + NaN 守卫：磁盘缓存反序列化出来的字段可能是字符串，
    //   直接 `report.gpa > 0`（JS 会强制转换，判成 true）再返回，调用处
    //   `.toFixed(2)` 就会抛 TypeError —— 整页渲染中断。
    const rg: number = Number(this.report.gpa);
    if (!Number.isNaN(rg) && rg > 0) {
      return rg;
    }
    if (this.overallStats !== null) {
      const g: number = Number(this.overallStats.gpa);
      if (!Number.isNaN(g) && g > 0) {
        return g;
      }
    }
    return 0;
  }

  /** 学业总评成绩数值：官方体检单直出优先（officialOverall），其次计算值 overallScore，无则 -1 */
  private currentOverallScore(): number {
    if (this.overallStats === null) {
      return -1;
    }
    if (this.overallStats.officialOverall.length > 0) {
      const v: number = Number(this.overallStats.officialOverall);
      if (!Number.isNaN(v)) {
        return v;
      }
    }
    return this.overallStats.overallScore;
  }

  /** 学业总评是否来自官方体检单直出（false = 本机按校方公式估算） */
  private overallIsOfficial(): boolean {
    if (this.overallStats === null) {
      return false;
    }
    if (this.overallStats.officialOverall.length === 0) {
      return false;
    }
    return !Number.isNaN(Number(this.overallStats.officialOverall));
  }

  private overallSourceText(): string {
    return this.overallIsOfficial() ? T('官方直出') : T('本机估算');
  }

  /** 基于成绩明细（overallCourses，覆盖全部学期）统计真实修读情况。
   *  学业情况页（xsxyqk）南医大未开放，report 里的门数恒为 0，
   *  因此「已修/未通过」改用成绩明细统计，「未修/在读」无可靠数据源时回退 report。 */
  private gradeStats(): GradeStats {
    let passed: number = 0;
    let failed: number = 0;
    let totalCredit: number = 0;
    const scores: ScoreItem[] = this.uniqueOverallCourses();
    for (const s of scores) {
      const digits: string = JwApi.scoreDigitsText(s.scoreText);
      const num: number = digits.length > 0 ? Number(digits) : -1;
      const gradeText: string = s.scoreText.replace(/\s/g, '');
      const isFailed: boolean = gradeText.indexOf('不及格') >= 0 || gradeText.indexOf('不合格') >= 0;
      const isPass: boolean = gradeText.length > 0 && digits.length === 0 &&
        (gradeText.indexOf('优') >= 0 || gradeText.indexOf('良') >= 0 || gradeText.indexOf('中') >= 0 ||
          gradeText.indexOf('及格') >= 0 || gradeText.indexOf('合格') >= 0 || gradeText.indexOf('通过') >= 0 ||
          gradeText.indexOf('免修') >= 0 || gradeText.indexOf('缓考') >= 0);
      if (gradeText.length === 0) {
        continue; // 无成绩记录（在读/未出分），不计
      }
      if (digits.length > 0 && num >= 0 && num < 60) {
        failed++;
      } else if (isFailed) {
        failed++;
      } else {
        passed++;
        totalCredit += s.credit;
      }
    }
    return { passed: passed, failed: failed, totalCredit: totalCredit };
  }

  /** 未通过门数：四格卡统一走培养方案（与「已修/在读/未修」同源），
   *  保证「已修 + 在读 + 未修 + 未通过 = 计划总门数」恒成立；
   *  培养方案不可用时回退官方体检单「不及格课程 N 门」，再回退成绩明细。 */
  private failedCountOf(): number {
    if (this.planProgress !== null && this.planProgress.available) {
      return this.planProgress.failedCount;
    }
    if (this.overallStats !== null && this.overallStats.failedCount >= 0) {
      return this.overallStats.failedCount;
    }
    const g: GradeStats = this.gradeStats();
    if (this.overallCourses.length > 0) {
      return g.failed;
    }
    return this.report.failedCount;
  }

  /** 已修（通过）门数：同上，优先培养方案（计划内已修门数，与未修/在读同一口径），
   *  培养方案不可用时回退成绩明细（同一门课补考/重修只计一次），最后回退 report。 */
  private passedCountOf(): number {
    if (this.planProgress !== null && this.planProgress.available) {
      return this.planProgress.totalEarned;
    }
    const g: GradeStats = this.gradeStats();
    if (this.overallCourses.length > 0) {
      return g.passed;
    }
    return this.report.totalEarned;
  }

  /** 在读门数：优先用培养方案（教学执行计划）计算的真实值，回退 report */
  private studyingCountOf(): number {
    if (this.planProgress !== null && this.planProgress.available) {
      return this.planProgress.studyingCount;
    }
    return this.report.studyingCount;
  }

  /** 未修门数：优先用培养方案计算的真实值，回退 report */
  private unearnedCountOf(): number {
    if (this.planProgress !== null && this.planProgress.available) {
      return this.planProgress.unearnedCount;
    }
    return this.report.unearnedCount;
  }

  /** 判断某条成绩是否为「未通过」（百分制<60 或等级制不及格/不合格） */
  private isScoreFailed(s: ScoreItem): boolean {
    const digits: string = JwApi.scoreDigitsText(s.scoreText);
    const num: number = digits.length > 0 ? Number(digits) : -1;
    const gradeText: string = s.scoreText.replace(/\s/g, '');
    if (digits.length > 0 && num >= 0 && num < 60) {
      return true;
    }
    return gradeText.indexOf('不及格') >= 0 || gradeText.indexOf('不合格') >= 0;
  }

  /** 判断某条成绩是否为「已通过」（有成绩且非未通过、非无成绩） */
  private isScorePassed(s: ScoreItem): boolean {
    const digits: string = JwApi.scoreDigitsText(s.scoreText);
    const gradeText: string = s.scoreText.replace(/\s/g, '');
    if (gradeText.length === 0) {
      return false; // 无成绩记录（在读/未出分）
    }
    return !this.isScoreFailed(s);
  }

  /** 已通过课程列表（供点击弹窗展示） */
  private passedCourses(): ScoreItem[] {
    const out: ScoreItem[] = [];
    for (const s of this.uniqueOverallCourses()) {
      if (this.isScorePassed(s)) {
        out.push(s);
      }
    }
    return out;
  }

  /** 未通过课程列表（供点击弹窗展示） */
  private failedCourses(): ScoreItem[] {
    const out: ScoreItem[] = [];
    for (const s of this.uniqueOverallCourses()) {
      if (this.isScoreFailed(s)) {
        out.push(s);
      }
    }
    return out;
  }

  /**
   * 成绩明细按「课程」归并（同一门课的补考/重修记录只留一条最优的）。
   *
   * 为什么必须做：教务「总体成绩」明细里，补考/重修是**单独一行**，
   *   例：《医用高等数学》首修 58 分一行、《医用高等数学（补考）》62 分一行。
   *   按行统计时，「已修」会把同一门课数成两门（23 门），「未通过」又会把
   *   已被补考覆盖的 58 分继续算作不及格 —— 四格相加比计划总门数还多，
   *   同一屏里「已修 23」与培养方案的「已通过 22」直接打架。
   * 归并规则：去掉「（补考）/（重修）」后缀作为课程身份，同身份取 `scoreRank()` 更高的一条。
   */
  private uniqueOverallCourses(): ScoreItem[] {
    // 帧内 memo：这个方法在一帧里会被调用 8~10 次（四格数、分布、明细、导出、进度环…），
    // 每次都要遍历全部成绩并跑正则去后缀。overallCourses 只在网络回来后整体赋值
    // （没有就地 push/splice），所以拿引用做缓存键是安全的。
    if (this.memoUniqSrc === this.overallCourses && this.memoUniqOut !== null) {
      return this.memoUniqOut;
    }
    const out: ScoreItem[] = [];
    const idxOf: Record<string, number> = {};
    for (const s of this.overallCourses) {
      const base: string = s.courseName.replace(/（补考）/g, '').replace(/（重修）/g, '').trim();
      if (base.length === 0) {
        continue;
      }
      if (idxOf[base] === undefined) {
        idxOf[base] = out.length;
        out.push(s);
        continue;
      }
      const at: number = idxOf[base];
      if (this.scoreRank(s) > this.scoreRank(out[at])) {
        out[at] = s;
      }
    }
    this.memoUniqSrc = this.overallCourses;
    this.memoUniqOut = out;
    return out;
  }

  /** uniqueOverallCourses 的帧内缓存（引用键 + 结果） */
  private memoUniqSrc: ScoreItem[] | null = null;
  private memoUniqOut: ScoreItem[] | null = null;

  /** 记录优劣排序分：通过优先（1000+百分制分数），未通过次之（原分），无成绩最低 */
  private scoreRank(s: ScoreItem): number {
    const n: number = this.scoreNumber(s);
    if (this.isScorePassed(s)) {
      return n >= 0 ? 1000 + n : 1000;
    }
    if (this.isScoreFailed(s)) {
      return n >= 0 ? n : 0;
    }
    return -1;
  }

  /** 取某条成绩的百分制数值（等级制/无数字返回 -1） */
  private scoreNumber(s: ScoreItem): number {
    const digits: string = JwApi.scoreDigitsText(s.scoreText);
    return digits.length > 0 ? Number(digits) : -1;
  }

  /** 成绩分布档位：0=优(≥90) 1=良(≥80) 2=中(≥70) 3=及(≥60) 4=不及格(<60) -1=无法判定 */
  private scoreBand(s: ScoreItem): number {
    const n: number = this.scoreNumber(s);
    if (n < 0) {
      return -1;
    }
    if (n >= 90) {
      return 0;
    }
    if (n >= 80) {
      return 1;
    }
    if (n >= 70) {
      return 2;
    }
    if (n >= 60) {
      return 3;
    }
    return 4;
  }

  /** 按成绩档位返回课程列表（供成绩分布点击弹窗）
   *  必须用 uniqueOverallCourses()：分布计数（overallStats）在数据层已按课程名归并过，
   *  这里若拿未归并的明细，点「不及格 1 门」会看到「医用高等数学 58」和
   *  「医用高等数学（补考）62」两行 —— 弹窗门数与图例数字对不上。 */
  private bandCourses(band: number): ScoreItem[] {
    const out: ScoreItem[] = [];
    for (const s of this.uniqueOverallCourses()) {
      if (this.scoreBand(s) === band) {
        out.push(s);
      }
    }
    return out;
  }

  /** 按课程类别（kclbmc/courseType）返回课程列表（供课程分类点击弹窗） */
  private categoryCourses(name: string): ScoreItem[] {
    const out: ScoreItem[] = [];
    for (const s of this.overallCourses) {
      const cat: string = s.kclbmc.length > 0 ? s.kclbmc : s.courseType;
      if (cat === name) {
        out.push(s);
      }
    }
    return out;
  }

  /**
   * 必修未通过聚合（门数 + 学分）。
   *
   * 口径（三条都必须守住，否则门数/学分与成绩分布、学业页四格打架）：
   *  ① 只看必修：`courseType === '必修'` 或类别名含「必修」；
   *  ② 只看**有成绩记录**的行：成绩为空（未出分 / 在读）不算未通过 —— 在读课程本来就没分；
   *  ③ 等级制只有明确「不及格 / 不合格」才算未通过，「优/良/中/及格/合格/通过/免修/缓考」都算通过。
   *
   * 入参用 `uniqueOverallCourses()`（已按课程名归并取最优）：同一门课「首修 58 + 补考 62」
   * 若两行都算，等于一门课被记两次不及格、两次学分，红线判定会提前触发。
   */
  private requiredFailStats(): FailStats {
    let count: number = 0;
    let credit: number = 0;
    for (const s of this.uniqueOverallCourses()) {
      const isRequired: boolean = s.courseType === '必修' || s.kclbmc.indexOf('必修') >= 0;
      if (!isRequired) {
        continue;
      }
      const gradeText: string = s.scoreText.replace(/\s/g, '');
      if (gradeText.length === 0) {
        continue;
      }
      const digits: string = JwApi.scoreDigitsText(s.scoreText);
      const num: number = digits.length > 0 ? Number(digits) : -1;
      const numericFail: boolean = digits.length > 0 && !isNaN(num) && num >= 0 && num < 60;
      const gradeFail: boolean = gradeText.indexOf('不及格') >= 0 || gradeText.indexOf('不合格') >= 0;
      if (numericFail || gradeFail) {
        count++;
        credit += s.credit;
      }
    }
    return { count: count, credit: credit };
  }

  /**
   * 学业提醒规则表 —— 本页所有提醒的**唯一**产生点。
   *
   * 组织方式：一条规则 = 一个指标 + 一条参照线 + 一个后果。level 由规则自身给出
   * （见 `WarnRule` 注释），不再靠文案里有没有「留降级」这种字符串猜分类。
   *
   * 判定依据（均来自南京医科大学学籍管理规定与全国大学英语四六级考试）：
   *  · 必修课程累计未取得 ≥ 20 学分 → 不能修读下一学年课程（留降级）；
   *  · 必修课程累计 ≥ 8 门不及格 → 同上；
   *  · 核心课程平均学分绩点 < 2.0 → 不授予学士学位；
   *  · CET4 < 425 → 不满足学位外语要求；
   *  · CET6 / 计算机等级 → 非学位硬要求，仅作提示。
   *
   * 分级原则（用户要能一眼分出「必须处理」和「知道了」）：
   *  · 2 预警 —— 已经触碰红线，或按当前状态必然导致留降级/学位不授；
   *  · 1 关注 —— 未达要求但无即时后果，或距红线仍有距离；
   *  · 0 达标 —— 信息性，界面上默认折叠。
   */
  private warnRules(): WarnRule[] {
    // 帧内 memo：这一份规则在一帧里会被问 7~8 次（右上角两个计数、正文、达标计数、
    // 展开后的达标列表、导出图），每次都要遍历全部成绩算必修未通过。四个入参都是
    // 「整体替换」而非就地修改，所以拿引用做缓存键是安全的。
    if (this.memoWarnOut !== null
      && this.memoWarnCourses === this.overallCourses
      && this.memoWarnPlan === this.planProgress
      && this.memoWarnLevel === this.levelExams
      && this.memoWarnStats === this.overallStats) {
      return this.memoWarnOut;
    }
    const out: WarnRule[] = [];
    const fs: FailStats = this.requiredFailStats();

    // ── 规则 1：必修未取得学分 vs 20 学分红线 ──
    if (fs.credit > 0) {
      if (fs.credit >= 20) {
        out.push({
          id: 'fail_credit',
          level: 2,
          title: `必修未取得 ${fs.credit.toFixed(1)} 学分（红线 20）`,
          detail: '已触及留降级学分红线：按规定不能修读下一学年课程，请本学期内完成补考/重修。'
        });
      } else {
        out.push({
          id: 'fail_credit',
          level: 1,
          title: `必修未取得 ${fs.credit.toFixed(1)} 学分（红线 20）`,
          detail: `距红线还有 ${(20 - fs.credit).toFixed(1)} 学分，建议本学期补考/重修清掉。`
        });
      }
    }

    // ── 规则 2：必修不及格门数 vs 8 门红线 ──
    if (fs.count > 0) {
      if (fs.count >= 8) {
        out.push({
          id: 'fail_count',
          level: 2,
          title: `必修不及格 ${fs.count} 门（红线 8 门）`,
          detail: '已触及留降级门数红线：按规定不能修读下一学年课程，请尽快联系教务处理。'
        });
      } else {
        out.push({
          id: 'fail_count',
          level: 1,
          title: `必修不及格 ${fs.count} 门（红线 8 门）`,
          detail: `距红线还有 ${8 - fs.count} 门。`
        });
      }
    }

    // ── 规则 3：核心课程 GPA vs 2.0 学位线 ──
    if (this.overallStats !== null) {
      // 同样必须 `Number()` 兜底（见 levelCET4 的说明）：这里紧接着要 toFixed(2)，
      // 拿到字符串就是 TypeError。coreGpa 缺失/非法时才退回累计 GPA。
      let coreGpa: number = Number(this.overallStats.coreGpa);
      if (isNaN(coreGpa) || coreGpa <= 0) {
        coreGpa = Number(this.overallStats.gpa);
      }
      if (!isNaN(coreGpa) && coreGpa > 0) {
        if (coreGpa < 2.0) {
          out.push({
            id: 'degree_gpa',
            level: 2,
            title: `核心课程 GPA ${coreGpa.toFixed(2)}（学位线 2.0）`,
            detail: '低于学士学位授予要求，请优先重修核心课程把绩点拉回 2.0 以上。'
          });
        } else {
          out.push({
            id: 'degree_gpa',
            level: 0,
            title: `核心课程 GPA ${coreGpa.toFixed(2)}（学位线 2.0）`,
            detail: '已达学士学位授予要求。'
          });
        }
      }
    }

    // ── 规则 4：CET4 vs 425 ──
    const cet4: number = this.levelCET4();
    if (cet4 >= 0) {
      if (cet4 < 425) {
        out.push({
          id: 'cet4',
          level: 2,
          title: `CET4 ${cet4.toFixed(0)} 分（合格线 425）`,
          detail: '未满足学位外语要求，请报名下一次考试。'
        });
      } else {
        out.push({
          id: 'cet4',
          level: 0,
          title: `CET4 ${cet4.toFixed(0)} 分（合格线 425）`,
          detail: '已满足学位外语要求。'
        });
      }
    } else {
      out.push({
        id: 'cet4',
        level: 1,
        title: 'CET4 暂无成绩（合格线 425）',
        detail: '尚未参加或成绩未出，请留意学校报名通知。'
      });
    }

    // ── 规则 5：CET6（非学位硬要求，无记录不打扰）──
    const cet6: number = this.levelCET6();
    if (cet6 >= 0) {
      out.push({
        id: 'cet6',
        level: cet6 >= 425 ? 0 : 1,
        title: `CET6 ${cet6.toFixed(0)} 分（合格线 425）`,
        detail: cet6 >= 425 ? '已通过。' : '非学位硬性要求；考研或求职需要的话建议重考。'
      });
    }

    // ── 规则 6：计算机等级考试（非学位硬要求）──
    if (this.levelExams !== null && this.levelExams.hasData) {
      out.push({
        id: 'ncre',
        level: this.levelExams.computerPassed ? 0 : 1,
        title: this.levelExams.computerPassed
          ? `计算机等级已通过（${this.levelExams.computerName}）`
          : '计算机等级考试未通过',
        detail: this.levelExams.computerPassed
          ? '已满足计算机能力要求。'
          : '部分专业将其作为毕业/学位要求，请留意报名通知。'
      });
    } else {
      out.push({
        id: 'ncre',
        level: 0,
        title: '计算机等级考试暂无记录',
        detail: '部分专业为学位授予要求，可留意报名通知。'
      });
    }

    // ── 规则 7：计划内未通过（官方体检单直出，权威值）──
    // 只在必修统计为 0 时补充：否则与规则 1/2 讲的是同一件事，学生看到两条会以为是两个问题。
    const officialFailed: number = this.failedCountOf();
    if (officialFailed > 0 && fs.count === 0) {
      out.push({
        id: 'plan_failed',
        level: 1,
        title: `计划内 ${officialFailed} 门课程未通过`,
        detail: '多为非必修课，建议尽快补考/重修。'
      });
    }

    // ── 规则 8：培养方案修读进度（纯信息，恒为「达标」档）──
    // 「还有 N 门未修」不是违规：四年制学生的未修课本来就逐年减少，
    // 把它放进「关注」会让每个正常学生的提醒卡上永远挂着一条橙色条目，预警就不值钱了。
    if (this.planProgress !== null && this.planProgress.available) {
      const pp: PlanProgress = this.planProgress;
      out.push({
        id: 'plan_progress',
        level: 0,
        title: `培养方案已通过 ${pp.totalEarned} / ${pp.totalRequired} 门`,
        detail: pp.unearnedCount > 0
          ? `在读 ${pp.studyingCount} 门，未修 ${pp.unearnedCount} 门，按计划推进即可。`
          : (pp.studyingCount > 0
            ? `剩余 ${pp.studyingCount} 门在读中。`
            : '计划内课程已全部通过。')
      });
    }

    // ── 兜底：一条风险都没有时给一句结论，而不是一张空白卡 ──
    if (this.warnLevelCount(out, 2) === 0 && this.warnLevelCount(out, 1) === 0) {
      out.unshift({
        id: 'all_clear',
        level: 0,
        title: '各项学业要求均已达标',
        detail: '必修学分红线、学位绩点与外语要求均未触发，请保持。'
      });
    }

    // 预警在前、达标记在后：卡片从上往下读就是「要紧程度」顺序
    out.sort((a: WarnRule, b: WarnRule) => b.level - a.level);
    this.memoWarnCourses = this.overallCourses;
    this.memoWarnPlan = this.planProgress;
    this.memoWarnLevel = this.levelExams;
    this.memoWarnStats = this.overallStats;
    this.memoWarnOut = out;
    return out;
  }

  /** warnRules 的帧内缓存键（四个数据源全部为整体替换，引用作键安全） */
  private memoWarnCourses: ScoreItem[] | null = null;
  private memoWarnPlan: PlanProgress | null = null;
  private memoWarnLevel: LevelExamSummary | null = null;
  private memoWarnStats: OverallGradeStats | null = null;
  private memoWarnOut: WarnRule[] | null = null;

  /** 统计给定规则表里某一级别的条数（warnRules 内部用，避免调用 warnLevelCount 递归） */
  private warnLevelCount(list: WarnRule[], level: number): number {
    let n: number = 0;
    for (const r of list) {
      if (r.level === level) {
        n++;
      }
    }
    return n;
  }

  /** CET4 最优成绩：等级考试接口优先，其次官方体检单 cet4，无则 -1 */
  private levelCET4(): number {
    // ⚠ 必须过一遍 `Number()`：`levelExams` / `overallStats` 都是从磁盘 JSON 反序列化来的，
    //   `as` 断言不会把 "425" 变成 425，字段实际可能仍是字符串。后面规则里要 `.toFixed(0)`，
    //   字符串直接调 toFixed 会抛 TypeError（弹窗/卡片整块渲染失败）。
    const fromExam: number = this.levelExams !== null ? Number(this.levelExams.cet4) : NaN;
    if (!isNaN(fromExam) && fromExam >= 0) {
      return fromExam;
    }
    const fromStats: number = this.overallStats !== null ? Number(this.overallStats.cet4) : NaN;
    if (!isNaN(fromStats) && fromStats >= 0) {
      return fromStats;
    }
    return -1;
  }

  /** CET6 最优成绩（仅等级考试接口有，体检单不含 CET6），无则 -1 */
  private levelCET6(): number {
    const v: number = this.levelExams !== null ? Number(this.levelExams.cet6) : NaN;
    return !isNaN(v) && v >= 0 ? v : -1;
  }

  /** 等级考试单条成绩展示文本：CET 显示分数（去掉 .00），计算机显示"合格/良好"等原值，空显示"--" */
  private levelExamScoreText(it: LevelExamItem): string {
    if (it.score.length === 0) {
      return '--';
    }
    if (it.categoryCode === '05') {
      // CET：数字字符串"368.00"→ 去掉小数尾
      const num: number = Number(it.score);
      if (!isNaN(num)) {
        return `${num.toFixed(0)}`;
      }
    }
    return it.score;
  }

  /** 等级考试单条成绩颜色：通过→品牌色，未通过→警示色，无成绩→灰 */
  private levelExamPassedColor(it: LevelExamItem): ResourceColor {
    if (it.score.length === 0) {
      return $r('app.color.text_tertiary');
    }
    if (it.categoryCode === '05') {
      // CET ≥425 通过
      const num: number = Number(it.score);
      if (!isNaN(num)) {
        return num >= 425 ? $r('app.color.brand') : $r('app.color.state_danger');
      }
      return $r('app.color.text_primary');
    }
    if (it.categoryCode === '08') {
      // 计算机"合格"档即通过：合格/良好/优秀/中等/及格/通过 等非"不及格/不合格"
      const t: string = it.score.replace(/\s/g, '');
      const isFailed: boolean = t.indexOf('不及格') >= 0 || t.indexOf('不合格') >= 0;
      const isPass: boolean = t.length > 0 && !isFailed;
      return isPass ? $r('app.color.brand') : $r('app.color.state_danger');
    }
    return $r('app.color.text_primary');
  }

  /** 其他成绩列表：仅保留 四六级（CET）/ 计算机等级 / 普通话水平测试 结果 */
  private otherExamItems(): LevelExamItem[] {
    if (this.levelExams === null || !this.levelExams.hasData) {
      return [];
    }
    const out: LevelExamItem[] = [];
    for (const it of this.levelExams.items) {
      const key: string = `${it.categoryName}${it.name}`;
      if (key.indexOf('CET') >= 0 || key.indexOf('四') >= 0 || key.indexOf('六') >= 0 ||
          key.indexOf('计算机') >= 0 || key.indexOf('普通话') >= 0) {
        out.push(it);
      }
    }
    return out;
  }

  /** 各课程分类：优先基于成绩明细（overallCourses）的 kclbmc/courseType 统计
   *  （学业情况页 xsxyqk 南医大未开放，report.categories 恒为空，不可用）。
   *  返回分类名 + 已修学分（required 表示该分类总学分，此处无培养方案数据，用已修学分回填）。 */
  private categories(): CreditCategory[] {
    // 按成绩明细（overallCourses）的 kclbmc/courseType 归并统计：
    // 分类名来自教务成绩的「课程类别」（含 通识选修课A/B/C/D类 等真实类别），
    // 点击分类时用同名 kclbmc 过滤成绩明细，保证弹窗有数据。
    // 应修学分：用培养方案（教学执行计划 N153540 xdyq 页）的类别应修学分（jdkcxf）
    // 按名称匹配回填；匹配不上的分类 required=0（UI 只显示已修学分，不虚标应修）。
    if (this.overallCourses.length > 0) {
      const names: string[] = [];
      const credits: number[] = [];
      for (const s of this.overallCourses) {
        if (!this.isScorePassed(s)) {
          continue; // 只统计已通过课程学分
        }
        const cat: string = s.kclbmc.length > 0 ? s.kclbmc : s.courseType;
        const key: string = cat.length > 0 ? cat : '其他';
        let idx: number = names.indexOf(key);
        if (idx < 0) {
          names.push(key);
          credits.push(0);
          idx = names.length - 1;
        }
        credits[idx] += s.credit;
      }
      const out: CreditCategory[] = [];
      for (let i: number = 0; i < names.length; i++) {
        out.push({ name: names[i], required: 0, earned: credits[i] });
      }
      // 应修学分：培养方案类别（jdkcxf）按名称匹配（精确 / 归一化去空格 / 互相包含）
      if (this.planProgress !== null && this.planProgress.available) {
        for (const cat of out) {
          for (const pc of this.planProgress.categories) {
            if (pc.required <= 0) {
              continue;
            }
            const a: string = cat.name.replace(/\s/g, '');
            const b: string = pc.name.replace(/\s/g, '');
            if (a === b || (a.length > 1 && b.length > 1 && (a.indexOf(b) >= 0 || b.indexOf(a) >= 0))) {
              cat.required = pc.required;
              break;
            }
          }
        }
      }
      return out;
    }
    return this.report.categories;
  }

  /**
   * 分组标题：学期走势。
   *
   * ⚠ 两个 sectionXxx **都不带值参数**：`@Builder` 的值参数不参与响应式依赖，
   *   传进去的字符串在状态变化后不会重新求值（本项目「@Builder 值参数不随状态重建」那条）。
   *   `sectionStructure` 的说明文字依赖 `categoryHint()`（→ report.categories），
   *   必须是体内读 this，否则拉到新数据后小标题里的类别数会停在旧值。
   */
  @Builder
  sectionTrend() {
    Row() {
      Row()
        .width(3)
        .height(12)
        .borderRadius(2)
        .backgroundColor($r('app.color.brand'))
        .margin({ right: 7 })
      Text(T('学期走势'))
        .fontSize(13)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
      Text(T('看趋势，不看单点'))
        .fontSize(10)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .margin({ left: 8 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 2 })
    .margin({ top: this.gap() + 2, bottom: 2 })
  }

  /** 分组标题：课程与结构（右侧带类别数/应修学分） */
  @Builder
  sectionStructure() {
    Row() {
      Row()
        .width(3)
        .height(12)
        .borderRadius(2)
        .backgroundColor($r('app.color.brand'))
        .margin({ right: 7 })
      Text(T('课程与结构'))
        .fontSize(13)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
      Text(this.categoryHint())
        .fontSize(10)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .margin({ left: 8 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 2 })
    .margin({ top: this.gap() + 2, bottom: 2 })
  }

  /** 「课程与结构」分组说明：类别数与应修学分合计，没有数据时不写（不留一个空括号） */
  private categoryHint(): string {
    const list: CreditCategory[] = this.categories();
    if (list.length === 0) {
      return '';
    }
    let req: number = 0;
    for (const c of list) {
      if (c.required > 0) {
        req += c.required;
      }
    }
    return req > 0
      ? `${list.length} ${T('类')} · ${T('应修')} ${req.toFixed(0)} ${T('学分')}`
      : `${list.length} ${T('类')}`;
  }

  /**
   * 主数值字号：按窗口宽分四档，而不是按比例整体缩放。
   *
   * 为什么必须收着给：主数值这一行右侧还有「学分完成度」块（环 + 三行字，maxWidth 44%）。
   * 360vp 手机卡片内宽约 288vp，扣掉右侧 127 与 12 间距只剩 149 ——
   * 原 48vp 字号下 `86.74` 加 `/ 5.0` 要 170vp，会把右侧那块顶出卡片（Text 默认不换行就让位）。
   * 40vp 时 `86.74 分` 约 140vp，才在预算内；大屏上没有这个约束，逐档放大即可。
   */
  private heroFontSize(): number {
    const base: number = this.heroFontBase();
    // 矮屏（高 < 540）垂直空间比宽度更紧，而主数值这一行的横向预算本来就宽裕
    // （900×380 的手机横屏，卡片内宽 800 却只有 380 高）。收 4fp 少占一行高度。
    return this.uiDensity === 'compact' ? Math.max(32, base - 4) : base;
  }

  /** 主数值字号的宽度基准（不含矮屏收缩） */
  private heroFontBase(): number {
    if (this.uiWinW <= 0) {
      return 40;
    }
    if (this.uiWinW >= 1200) {
      return 58;
    }
    if (this.uiWinW >= 900) {
      return 52;
    }
    if (this.uiWinW >= 600) {
      return 44;
    }
    // 320vp 极窄直板（老机型 / 折叠屏外屏分屏）：
    // 卡片内宽 = 320 - 32(页边距) - 40(卡内边距) = 248，右块最多吃 44% = 109，
    // 左列只剩约 119 —— 40fp 的 `86.74` 加 ` 分` 约 125vp，仍会被挤成省略号。
    // 36fp 时约 112vp，配 12fp 后缀刚好落在预算内。
    if (this.uiWinW > 0 && this.uiWinW < 340) {
      return 36;
    }
    return 40;
  }

  /** 学分环直径：随主数值同步放大，两者视觉重量才匹配 */
  private ringSize(): number {
    const base: number = this.ringBaseSize();
    return this.uiDensity === 'compact' ? Math.max(38, base - 6) : base;
  }

  private ringBaseSize(): number {
    if (this.uiWinW <= 0) {
      return 48;
    }
    if (this.uiWinW >= 1200) {
      return 66;
    }
    if (this.uiWinW >= 900) {
      return 60;
    }
    if (this.uiWinW >= 600) {
      return 52;
    }
    // 与 heroFontSize 的 320 档同步收一档，否则环 + 三行字仍会把主数值挤掉
    if (this.uiWinW > 0 && this.uiWinW < 340) {
      return 42;
    }
    return 48;
  }

  @Builder
  gpaCard() {
    // MaterialCard 承载：材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时卡片底色/磨砂/亮边/阴影让出；
    // 原 20vp 内边距走 cardPadding、18vp 圆角走 cardRadius、左对齐走 cardAlignItems。
    MaterialCard({
      cardRadius: 20,
      cardPadding: this.cardPad() + 2,
      cardAlignItems: ItemAlign.Start,
      // 实底卡片：本页是数据密集型页面，卡片颜色必须由主题决定，不能由沉浸材质
      // 对壁纸的低分辨率采样决定（否则壁纸里一段强色相过渡会变成卡片上一条脏横带）。
      cardBg: GlassMaterial.homeCardBgKeep($r('app.color.bg_card')),
      cardBgKeep: true,
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle()
    }) {
    Column() {
      // ── 标题行：说明文字（左） + 导出（右）──
      // 指标切换不放在这一行：这里已经有「导出」胶囊，再塞两枚切换会让手机上的标题被压成
      // 三四个字 + 省略号。切换改放到主数值正上方，语义上它本来就在切换「下面这个数是什么」。
      Row() {
        Text(this.gpaCardMode === 'overall' ? T('学业总评成绩') : T('平均学分绩点'))
          .fontSize(13)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(T('导出'))
          .fontSize(11)
          .fontColor($r('app.color.brand'))
          .padding({ left: 9, right: 9, top: 4, bottom: 4 })
          .border({ width: 1, color: $r('app.color.brand') })
          .borderRadius(10)
          .maxLines(1)
          .onClick(() => {
            this.openExportStudio();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // ── 指标切换分段控件（GPA / 总评）──
      // 体内直接读 this.gpaCardMode，避免 @Builder 值参数不随状态刷新；
      // 选中态用主题色实底 + 白字，未选中态透明，整条包在 bg_chip 里形成"分段"语义。
      Row() {
        Text('GPA')
          .fontSize(11)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor(this.gpaCardMode === 'overall' ? $r('app.color.text_secondary') : this.onThemeText())
          .padding({ left: 12, right: 12, top: 4, bottom: 4 })
          .borderRadius(9)
          .backgroundColor(this.gpaCardMode === 'overall' ? Color.Transparent : Theme.colorOf(this.themeColor))
          .maxLines(1)
          .onClick(() => {
            this.setGpaCardMode('gpa');
          })
        Text(T('学业总评'))
          .fontSize(11)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor(this.gpaCardMode === 'overall' ? this.onThemeText() : $r('app.color.text_secondary'))
          .padding({ left: 12, right: 12, top: 4, bottom: 4 })
          .borderRadius(9)
          .backgroundColor(this.gpaCardMode === 'overall' ? Theme.colorOf(this.themeColor) : Color.Transparent)
          .maxLines(1)
          .onClick(() => {
            this.setGpaCardMode('overall');
          })
      }
      .padding(2)
      .borderRadius(11)
      .backgroundColor($r('app.color.bg_chip'))
      .margin({ top: 12 })

      // ── 主数值 + 右侧学分完成度 ──
      Row() {
        Column() {
          Row() {
            Text(SensitiveText.masked(
              this.gpaCardMode === 'overall'
                ? (this.currentOverallScore() >= 0 ? this.currentOverallScore().toFixed(2) : '--')
                // ⚠ GPA 模式原来直接 `currentGpa().toFixed(2)`，而 currentGpa() 没有数据时
                //   返回 0 —— 主数值位置会端端正正写着「0.00 / 5.0」，看起来像绩点真的是 0。
                //   总评那一支早就有 `>= 0` 守卫，GPA 这一支漏了。
                : (this.currentGpa() > 0 ? this.currentGpa().toFixed(2) : '--'),
              this.privacyRev))
              .fontSize(this.heroFontSize())
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
              .maxLines(1)
              .fontColor($r('app.color.brand'))
              // 主数值字号最大（可到 40vp+）：模糊半径随字号放大，否则方块还能读出来
              .blur(SensitiveText.blurOf(this.privacyRev) * 1.8)
            Text(this.gpaCardMode === 'overall' ? T('分')
              : (this.currentGpa() > 0 ? '/ 5.0' : ''))
              .fontSize(13)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
              .margin({ left: 5, bottom: 7 })
              .maxLines(1)
          }
          .alignItems(VerticalAlign.Bottom)

          // 来源标注：官方直出（绿）/ 本机估算（橙）。不标清楚，估算值与学校系统
          // 差几分就会被当成"算错了" —— 这正是最常被反馈的一类问题。
          if (this.gpaCardMode === 'overall' && this.currentOverallScore() >= 0) {
            Row({ space: 4 }) {
              Text(this.overallSourceText())
                .fontSize(10)
                .fontColor(this.overallIsOfficial()
                  ? $r('app.color.state_success') : $r('app.color.accent_orange'))
                .maxLines(1)
              if (!this.overallIsOfficial()) {
                Text(T('可能与该口径略有出入'))
                  .fontSize(10)
                  .fontColor($r('app.color.text_tertiary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
              }
            }
            .width('100%')
            .margin({ top: 2 })
          } else {
            Text(T('按学分加权 · 本校换算无绩点封顶'))
              .fontSize(10)
              .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 2 })
          }
        }
        .layoutWeight(1)
        .constraintSize({ minWidth: 0 })
        .alignItems(HorizontalAlign.Start)

        if (this.creditPercent() >= 0) {
          Row() {
            ProgressRing({
              percent: this.creditPercent(),
              ringSize: this.ringSize(),
              strokeWidth: 5.5,
              caption: `${this.creditPercent().toFixed(0)}%`
            })
            Column() {
              Text(T('学分完成度'))
                .fontSize(10)
                .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
                .maxLines(1)
              Text(`${this.earnedCredits().toFixed(1)} / ${this.requiredCredits().toFixed(1)}`)
                .fontSize(12)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .margin({ top: 3 })
              Text(this.remainCredits() > 0
                ? `${T('尚差')} ${this.remainCredits().toFixed(1)}`
                : T('已达标'))
                .fontSize(10)
                .fontColor(this.remainCredits() > 0 ? $r('app.color.accent_orange') : $r('app.color.state_success'))
                .maxLines(1)
                .margin({ top: 2 })
            }
            .alignItems(HorizontalAlign.Start)
            .margin({ left: 10 })
          }
          // 不用 layoutWeight：右块按内容自然宽（环 + 文字），
          // 只有真放不下时才靠 maxWidth 收窄并让文字省略，避免反过来把左列数字挤掉
          .constraintSize({ maxWidth: '44%' })
          .alignItems(VerticalAlign.Center)
          .margin({ left: 10 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Bottom)
      .margin({ top: 6 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    }
  }

  /** 切换主数值展示内容（GPA / 总评）并持久化，白名单归一 */
  private setGpaCardMode(m: string): void {
    const next: string = m === 'overall' ? 'overall' : 'gpa';
    if (this.gpaCardMode === next) {
      return;
    }
    this.gpaCardMode = next;
    DataStore.put(DataStore.KEY_GPA_CARD_MODE, next);
  }

  /** 成绩查询二级入口卡：学业总评/等级考试上移后，各学期成绩明细从这里进入 */
  @Builder
  scoreEntry() {
    MaterialCard({
      cardRadius: 18,
      cardPadding: Math.max(12, this.cardPad() - 4),
      // 实底卡片：本页是数据密集型页面，卡片颜色必须由主题决定，不能由沉浸材质
      // 对壁纸的低分辨率采样决定（否则壁纸里一段强色相过渡会变成卡片上一条脏横带）。
      cardBg: GlassMaterial.homeCardBgKeep($r('app.color.bg_card')),
      cardBgKeep: true,
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { top: this.gap() },
      cardOnClick: (): void => {
        AppState.stack.pushPath({ name: Const.ROUTE_SCORE });
      }
    }) {
    Row() {
      Column() {
        Text(T('成绩查询'))
          .fontSize(15)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
        Text(T('各学期成绩明细 · 绩点 · 排序与统计'))
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      ChevronRight({ iconSize: 13 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    }
  }

  @Builder
  overviewRow() {
    // 「计划修读进度」卡：把原先孤零零的四个门数，包进一个**有分母、有比例、可解释**的结构。
    // 改前的问题：用户看到「已修 22 / 在读 17 / 未修 29 / 未通过 1」，四个数各自成立，
    // 但没有任何地方告诉他这些数相对于什么（计划共 69 门），于是"22"看起来像进度很差。
    //
    // ⚠ 2.10.21 起本卡**不再画环形图**：
    //   门数完成率是一个"一次读完就够"的单一数字，用环占掉 96vp 的高度与宽度，
    //   换来的信息量还不如「已完成 31.9%」一行字；环留在学分完成度那边（那里比例更关键）。
    MaterialCard({
      cardRadius: 18,
      cardPadding: this.cardPad(),
      // 实底卡片：本页是数据密集型页面，卡片颜色必须由主题决定，不能由沉浸材质
      // 对壁纸的低分辨率采样决定（否则壁纸里一段强色相过渡会变成卡片上一条脏横带）。
      cardBg: GlassMaterial.homeCardBgKeep($r('app.color.bg_card')),
      cardBgKeep: true,
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: this.wide() ? { top: 0 } : { top: this.gap() },
      // 并排时铺满行高（单列模式父级高度由内容决定，matchParent 会自我循环），
      // 且上间距改由外层 Flex 的 padding 提供 —— margin 加在 matchParent 高度之外，
      // 会让卡片比行高多出一截，两张卡一起向下溢出，等高就白做了。
      cardFillParent: this.wide(),
      cardAlignItems: this.wide() ? ItemAlign.Start : ItemAlign.Center
    }) {
    Column() {
      Row() {
        Text(T('计划修读进度'))
          .fontSize(16)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        // 完成率：四格的"相对参照"，没有它四个门数只是一堆孤立数字
        if (this.coursePercent() >= 0) {
          Text(`${T('已完成')} ${this.coursePercent().toFixed(1)}%`)
            .fontSize(11)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor($r('app.color.brand'))
            .maxLines(1)
            .margin({ right: 8 })
        }
        // 计划总门数：四格的分母，必须显式写出来，否则四个数没有参照
        Text(this.planTotalText())
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .maxLines(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: this.gap() })

      this.statQuad()
      this.progressStackBar()

      // 结论行：四格数字回答"现在到哪了"，这一行回答"还差多少、什么时候能完"。
      // 并排时它还有个实际作用 —— 把左卡的高度补到与右卡（五行分布）接近，
      // 否则拉伸后底部会留出一大块空白，比不等高更显眼。
      if (this.planConcludeText().length > 0) {
        Text(this.planConcludeText())
          .fontSize(10)
          .lineHeight(15)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .width('100%')
          .maxLines(2)
          .margin({ top: 10 })
      }
    }
    .width('100%')
    }
  }

  /**
   * 「计划修读进度」卡的结论行：把剩余门数 / 剩余学期换算成一句人话。
   *
   * 只写能从现有数据直接算出来的东西，不推测毕业时间：
   *   · 未修 + 未通过 = 还没拿到的门数；
   *   · 剩余学期 = 计划总学期 − 已出成绩的学期数（数据不足时整句不显示）。
   */
  private planConcludeText(): string {
    const left: number = this.unearnedCountOf() + this.failedCountOf();
    if (left <= 0) {
      return this.stackTotal() > 0 ? T('计划内课程已全部取得') : '';
    }
    const total: number = this.stackTotal();
    const done: number = this.passedCountOf();
    if (total <= 0 || done < 0) {
      return '';
    }
    return `${T('还需修读')} ${left} ${T('门')} · ${T('已完成')} ${this.coursePercent().toFixed(1)}%`;
  }

  /** 四格门数（已修 / 在读 / 未修 / 未通过），保留原有点击查看明细的能力 */
  @Builder
  statQuad() {
    if (this.statTwoCol()) {
      // 窄屏 2×2：四格挤在一行时每格 72vp，「未通过」这种 3 字标签会换行，
      // 四格基线立刻参差；改两行后每格 144vp，数字与标签都居中清爽。
      Row() {
        StatCell({
          value: `${this.passedCountOf()}`,
          label: T('已修'),
          color: $r('app.color.brand'),
          onTap: (): void => { this.openStatSheet('passed', T('已修课程（通过）')); }
        })
        Divider()
          .vertical(true)
          .height(28)
          .color($r('app.color.divider'))
        StatCell({
          value: `${this.studyingCountOf()}`,
          label: T('在读'),
          color: $r('app.color.accent_blue'),
          onTap: (): void => { this.openStatSheet('studying', T('在读课程')); }
        })
      }
      .width('100%')
      Row() {
        StatCell({
          value: `${this.unearnedCountOf()}`,
          label: T('未修'),
          color: $r('app.color.accent_orange'),
          onTap: (): void => { this.openStatSheet('unearned', T('未修课程')); }
        })
        Divider()
          .vertical(true)
          .height(28)
          .color($r('app.color.divider'))
        StatCell({
          value: `${this.failedCountOf()}`,
          label: T('未通过'),
          color: this.failedCountOf() > 0 ? $r('app.color.state_danger') : $r('app.color.text_primary'),
          onTap: (): void => { this.openStatSheet('failed', T('未通过课程')); }
        })
      }
      .width('100%')
      .margin({ top: 12 })
    } else {
      Row() {
        StatCell({
          value: `${this.passedCountOf()}`,
          label: T('已修'),
          color: $r('app.color.brand'),
          onTap: (): void => { this.openStatSheet('passed', T('已修课程（通过）')); }
        })
      Divider()
        .vertical(true)
        .height(28)
        .color($r('app.color.divider'))
      StatCell({
        value: `${this.studyingCountOf()}`,
        label: T('在读'),
        color: $r('app.color.accent_blue'),
        onTap: (): void => { this.openStatSheet('studying', T('在读课程')); }
      })
      Divider()
        .vertical(true)
        .height(28)
        .color($r('app.color.divider'))
      StatCell({
        value: `${this.unearnedCountOf()}`,
        label: T('未修'),
        color: $r('app.color.accent_orange'),
        onTap: (): void => { this.openStatSheet('unearned', T('未修课程')); }
      })
      Divider()
        .vertical(true)
        .height(28)
        .color($r('app.color.divider'))
        StatCell({
          value: `${this.failedCountOf()}`,
          label: T('未通过'),
          color: this.failedCountOf() > 0 ? $r('app.color.state_danger') : $r('app.color.text_primary'),
          onTap: (): void => { this.openStatSheet('failed', T('未通过课程')); }
        })
      }
      .width('100%')
    }
  }

  /**
   * 门数构成条：四段按门数占比铺满一整条。
   *
   * 与上面四格的差别在于「一眼看出比重」：四格是并列数字，读不出"未修还剩多少"，
   * 这一条直接把 22:17:29:1 画成比例条，未修那一截有多长一目了然。
   * 四段之和恒等于计划总门数（数据层已保证，见 MockData.planBreakdown / JwApi 培养方案计算）。
   */
  @Builder
  progressStackBar() {
    if (this.stackTotal() > 0) {
      Column() {
        Row() {
          this.stackSeg('passed', $r('app.color.brand'))
          this.stackSeg('studying', $r('app.color.accent_blue'))
          this.stackSeg('unearned', $r('app.color.accent_orange'))
          this.stackSeg('failed', $r('app.color.state_danger'))
        }
        .width('100%')
        .height(6)
        .borderRadius(3)
        .clip(true)

        Row() {
          Text(this.planTotalText())
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .maxLines(1)
            .layoutWeight(1)
          Text(this.passedCountOf() + this.studyingCountOf() + this.unearnedCountOf()
            + this.failedCountOf() >= this.stackTotal() ? T('计划内课程已全覆盖') : '')
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .maxLines(1)
        }
        .width('100%')
        .margin({ top: 8 })
      }
      .width('100%')
      .margin({ top: this.gap() })
    }
  }

  /** 构成条单段：按门数占比分配权重。
   *  ⚠ 传 `kind` 常量而不是门数：`@Builder` 的**值参数不登记响应式依赖**，
   *    直接把 `passedCountOf()` 当参数传，标记已修后数字变了、比例条仍停在旧比例。
   *    门数在体内现算，才能让 `planProgress` 的变更真正驱动重绘。 */
  @Builder
  stackSeg(kind: string, color: ResourceColor) {
    Row()
      .layoutWeight(this.stackSegCount(kind) > 0 ? this.stackSegCount(kind) : 0.0001)
      .height(6)
      .backgroundColor(color)
  }

  /** stackSeg 各段的门数（0 时给极小权重，避免除零且不占视觉宽度） */
  private stackSegCount(kind: string): number {
    if (kind === 'passed') {
      return this.passedCountOf();
    }
    if (kind === 'studying') {
      return this.studyingCountOf();
    }
    if (kind === 'unearned') {
      return this.unearnedCountOf();
    }
    return this.failedCountOf();
  }

  /** 构成条分母：四桶之和（而不是读 totalRequired，防止上游某个桶漏算时整条不满） */
  private stackTotal(): number {
    return this.passedCountOf() + this.studyingCountOf() + this.unearnedCountOf() + this.failedCountOf();
  }

  /** 计划总门数文案：「计划共 69 门 · 覆盖 4 个学期」这类，缺数据时只写能写的 */
  private planTotalText(): string {
    const pp: PlanProgress | null = this.planProgress;
    if (pp !== null && pp.available && pp.totalRequired > 0) {
      return T('计划共 {0} 门', pp.totalRequired);
    }
    if (this.report.totalRequired > 0) {
      return T('计划共 {0} 门', this.report.totalRequired);
    }
    return T('计划门数未知');
  }

  /** 打开统计明细弹窗（按 kind 动态查询课程） */
  private openStatSheet(kind: string, title: string): void {
    this.statSheetKind = kind;
    this.statSheetTitle = title;
    this.statSheetHint = '';
    this.statSheetNames = [];
    // 在读/未修：优先用培养方案计算的真实课程名列表
    if (kind === 'studying' && this.planProgress !== null && this.planProgress.available) {
      this.statSheetNames = this.planProgress.studyingNames;
    } else if (kind === 'unearned' && this.planProgress !== null && this.planProgress.available) {
      this.statSheetNames = this.planProgress.unearnedNames;
    }
    this.statSheetList = this.statSheetCourses();
    this.showStatSheet = true;
  }

  /** 打开预置课程列表的弹窗（成绩分布档位 / 课程分类等，列表已预先计算） */
  private openListSheet(title: string, list: ScoreItem[], hint: string): void {
    this.statSheetKind = 'list';
    this.statSheetTitle = title;
    this.statSheetHint = hint;
    this.statSheetList = list;
    this.showStatSheet = true;
  }

  /** 课程是否已在手动已修白名单 */
  private isWhitelisted(name: string): boolean {
    return this.planWhitelist.indexOf(name) >= 0;
  }

  /** 标记课程为已修（加入白名单），并重新拉取培养方案统计刷新数字 */
  private markPassed(name: string): void {
    if (this.isWhitelisted(name)) {
      return;
    }
    this.planWhitelist = DataStore.addPlanPassCourse(name);
    Notify.ok(this.getUIContext(), T('已标记「{0}」为已修', name));
    // 重新计算培养方案统计（白名单变化会影响未修/已通过数字）
    this.reloadPlanProgress();
  }

  /** 取消课程已修标记（移出白名单） */
  private unmarkPassed(name: string): void {
    this.planWhitelist = DataStore.removePlanPassCourse(name);
    Notify.ok(this.getUIContext(), T('已取消「{0}」的已修标记', name));
    this.reloadPlanProgress();
  }

  /** 白名单变化后重新拉取培养方案统计（缓存会被新白名单覆盖） */
  private reloadPlanProgress(): void {
    // 清除缓存，强制重新计算（白名单变化会影响结果）
    DataStore.remove(DataStore.KEY_PLAN_PROGRESS);
    JwApi.getPlanProgress().then((pp: PlanProgress): void => {
      this.planProgress = pp;
    }).catch((): void => {
    });
  }

  /** 统计明细弹窗对应的课程列表 */
  private statSheetCourses(): ScoreItem[] {
    if (this.statSheetKind === 'failed') {
      return this.failedCourses();
    }
    if (this.statSheetKind === 'passed') {
      return this.passedCourses();
    }
    // 在读/未修：成绩明细无直接数据源，返回空（弹窗内展示说明）
    return [];
  }

  /** 统计明细半模态弹窗（已修/未通过的具体课程清单；在读/未修暂无数据源时给说明） */
  @Builder
  statSheet() {
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelFillHeight: false, panelTitle: this.statSheetTitle, panelShowClose: true, panelOnClose: (): void => { this.showStatSheet = false; } }) {
    Column() {
      if (this.statSheetKind === 'studying' || this.statSheetKind === 'unearned') {
        if (this.statSheetNames.length > 0) {
          // 有培养方案计算的真实课程名列表：展示课程清单，支持手动标记已修（写入本地白名单）
          Text(this.statSheetKind === 'unearned'
            ? T('以下为培养方案内尚未修读的课程。可点右侧「标记已修」手动记为已修（本地白名单，随时可取消）。')
            : T('以下为培养方案内正在修读的课程。可点右侧「标记已修」手动记为已修（本地白名单，随时可取消）。'))
            .fontSize(12)
            .lineHeight(18)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .width('100%')
            .padding({ left: 20, right: 20, top: 4, bottom: 8 })
          List() {
            ForEach(this.statSheetNames, (nm: string, idx: number) => {
              ListItem() {
                Row() {
                  Column()
                    .width(4)
                    .height(20)
                    .borderRadius(2)
                    .backgroundColor(this.statSheetKind === 'studying' ? $r('app.color.accent_blue') : $r('app.color.accent_orange'))
                  Text(nm)
                    .fontSize(14)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .margin({ left: 12 })
                    .layoutWeight(1)
                  // 「标记已修 / 取消」：用户自定义课程为已修（写入本地白名单，持久化）
                  Text(this.isWhitelisted(nm) ? T('已标记') : T('标记已修'))
                    .fontSize(12)
                    .fontColor(this.isWhitelisted(nm) ? $r('app.color.brand') : $r('app.color.text_secondary'))
                    .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                    .borderRadius(12)
                    .backgroundColor(this.isWhitelisted(nm) ? $r('app.color.brand_light') : $r('app.color.bg_chip'))
                    .margin({ left: 8 })
                    .onClick(() => {
                      if (this.isWhitelisted(nm)) {
                        this.unmarkPassed(nm);
                      } else {
                        this.markPassed(nm);
                      }
                    })
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
                .padding({ top: 9, bottom: 9 })
              }
            }, (nm: string, idx: number) => `${idx}_${nm}_${this.isWhitelisted(nm) ? 1 : 0}`)
          }
          .edgeEffect(EdgeEffect.Spring)
          .width('100%')
          .height(320)
          .scrollBar(BarState.Off)
          .divider({ strokeWidth: 0.5, color: $r('app.color.divider') })
          .padding({ left: 20, right: 20, bottom: 8 })
        } else {
          // 无数据源（培养方案未下发）：给说明
          Text(this.statSheetKind === 'studying'
            ? T('在读课程指本学期已选但尚未出成绩的课程；由于培养方案未下发，当前无法精确获取，请在教务系统课程表/选课界面查看。')
            : T('未修课程指培养方案内尚未修读的课程；由于培养方案未下发，当前无法精确获取，请在教务系统培养方案查看。'))
            .fontSize(13)
            .lineHeight(21)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .width('100%')
            .padding({ left: 20, right: 20, top: 4, bottom: 20 })
        }
      } else if (this.statSheetList.length === 0) {
        Text(this.statSheetHint.length > 0 ? this.statSheetHint : T('暂无相关课程记录'))
          .fontSize(13)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .width('100%')
          .padding({ left: 20, right: 20, top: 4, bottom: 20 })
      } else {
        List() {
          ForEach(this.statSheetList, (s: ScoreItem) => {
            ListItem() {
              Row() {
                Column()
                  .width(4)
                  .height(20)
                  .borderRadius(2)
                  .backgroundColor(this.statSheetKind === 'failed' ? $r('app.color.state_danger') : $r('app.color.brand'))
                Column() {
                  Text(s.courseName)
                    .fontSize(14)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Row() {
                    Text(`${ScoreMetricsCalc.numText(s.credit, 1)} ${T('学分')}`)
                      .fontSize(11)
                      .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                    Text(s.courseType.length > 0 ? ` · ${s.courseType}` : '')
                      .fontSize(11)
                      .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                  }
                  .margin({ top: 2 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Text(s.scoreText)
                  .fontSize(14)
                  .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                  .fontColor(this.statSheetKind === 'failed' ? $r('app.color.state_danger') : $r('app.color.text_primary'))
                  .margin({ left: 10 })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .padding({ top: 9, bottom: 9 })
            }
          }, (s: ScoreItem) => s.id)
        }
        .edgeEffect(EdgeEffect.Spring)
        .width('100%')
        .height(320)
        .scrollBar(BarState.Off)
        .divider({ strokeWidth: 0.5, color: $r('app.color.divider') })
        .padding({ left: 20, right: 20, bottom: 8 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  categorySection() {
    // MaterialCard 承载：原 18vp 内边距走 cardPadding、18vp 圆角走 cardRadius、14vp 上间距走 cardMargin
    MaterialCard({
      cardRadius: 18,
      cardPadding: this.cardPad(),
      // 实底卡片：本页是数据密集型页面，卡片颜色必须由主题决定，不能由沉浸材质
      // 对壁纸的低分辨率采样决定（否则壁纸里一段强色相过渡会变成卡片上一条脏横带）。
      cardBg: GlassMaterial.homeCardBgKeep($r('app.color.bg_card')),
      cardBgKeep: true,
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: this.cardWide() ? { top: 0 } : { top: this.gap() },
      cardFillParent: this.cardWide(),
      cardAlignItems: this.cardWide() ? ItemAlign.Start : ItemAlign.Center
    }) {
    Column() {
      Row() {
        Text(T('学分结构'))
          .fontSize(16)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        // 右上是「总完成率」，与下面每行的小进度条形成总分关系
        if (this.creditPercent() >= 0) {
          Text(T('总完成 {0}%', this.creditPercent().toFixed(0)))
            .fontSize(11)
            .fontColor(this.themeTextColor())
            .maxLines(1)
        }
      }
      .width('100%')
      .margin({ bottom: 12 })

      // 全类别合并的堆叠条：按「应修学分」给每个类别分一段，只表达**结构占比**。
      // 段与段之间留 1vp 缝：八个色相里最接近的一对（蓝/紫）ΔE 只有 19.5，
      // 两段直接贴在一起时交界处会糊成一片，读者分不清「这是两个类别还是一段画歪了」。
      // （是否需要"段内再表示已修"？不需要 —— 每行自己就有进度条，两条重复表达同一个数
      //   反而让人不知道该看哪条。这里只答"学分都去哪了"。）
      if (this.categoriesStackTotal() > 0) {
        Column() {
          Row({ space: 1 }) {
            ForEach(this.categories(), (item: CreditCategory, index: number) => {
              Row()
                .layoutWeight(item.required > 0 ? item.required : 0.0001)
                .height(10)
                .backgroundColor(this.categoryColor(index))
            }, (item: CreditCategory, index: number) => `catbg_${item.name}_${index}`)
          }
          .width('100%')
          .height(10)
          .borderRadius(5)
          .clip(true)
        }
        .width('100%')
        .margin({ bottom: this.gap() })
      }

      ForEach(this.categories(), (item: CreditCategory, index: number) => {
        Column() {
          Row() {
            // 类别色点：与上方堆叠条同色，便于对应
            Row()
              .width(8)
              .height(8)
              .borderRadius(4)
              .backgroundColor(this.categoryColor(index))
              .margin({ right: 7 })
            Text(item.name)
              .fontSize(13)
              .fontColor($r('app.color.text_primary'))
              // 右侧还有「已修 x / 应修 y 学分」和箭头，长类别名会把统计顶出卡片
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            // 学分数可能来自磁盘 JSON（旧缓存里是字符串）⇒ 走 numText 统一 Number()+NaN 守卫
            Text(item.required > 0
              ? `${ScoreMetricsCalc.numText(item.earned, 1)} / ${ScoreMetricsCalc.numText(item.required, 1)}`
              : `${ScoreMetricsCalc.numText(item.earned, 1)}`)
              .fontSize(12)
              .fontWeight(this.fwMode === 'follow'
                ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor($r('app.color.text_secondary'))
              .maxLines(1)
            if (item.required > 0) {
              Text(`  ${this.percent(item.earned, item.required)}%`)
                .fontSize(11)
                .fontColor(this.pctColor(this.percent(item.earned, item.required)))
                .maxLines(1)
            }
            // 箭头统一走 ChevronRight（SVG）：字体里的 '›' 在 CJK 字体下既宽又偏上，
            // 与其它页的箭头形状也不一致
            ChevronRight({ iconSize: 14 })
              .margin({ left: 6 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          // 学分完成进度条（应修 > 0 时展示：底条 + 已修部分，颜色按完成度分档）
          if (item.required > 0) {
            Stack({ alignContent: Alignment.Start }) {
              Row()
                .width('100%')
                .height(6)
                .borderRadius(3)
                .backgroundColor($r('app.color.divider'))
              Row()
                .width(`${this.percent(item.earned, item.required)}%`)
                .height(6)
                .borderRadius(3)
                .backgroundColor(this.pctColor(this.percent(item.earned, item.required)))
            }
            .width('100%')
            .height(6)
            .margin({ top: 8 })
          }
        }
        .width('100%')
        .padding({ top: 10, bottom: 10 })
        .onClick((): void => {
          const list: ScoreItem[] = this.categoryCourses(item.name);
          this.openListSheet(T('「{0}」课程（{1} 门）', item.name, list.length), list,
            this.emptyListHint());
        })
      }, (item: CreditCategory) => item.name)

      if (this.categories().length === 0) {
        Text(T('教务暂未提供学分类别数据'))
          .fontSize(12)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .width('100%')
          .padding({ top: 8, bottom: 8 })
      }
    }
    .width('100%')
    }
  }

  /** 各类别色（循环使用课程色板，与课表 8 色一致，避免另造一套颜色体系） */
  /**
   * 学分类别色（色点 / 堆叠条分段）。
   *
   * ⚠ 必须用 `course_fg_*`（前景色），不能用 `course_bg_*`。
   * `course_bg_*` 的定位是「课程块背景」——后面压深色文字，本身刻意做到极浅：
   * 对白卡 1.17、对深卡 1.09，当**图形填充**时八个色点加一条 10vp 堆叠条等于全白，
   * 8 个类别之间完全分不开（沙箱实测 1.03~1.19，远低于 WCAG 图形门槛 3:1）。
   * `course_fg_*` 是同色相族的前景色：白卡最低 4.93、深卡最低 6.92，
   * 两两最近邻 ΔE ≥19.5，既够亮又互相可分，且与课程表里的色系一一对应。
   */
  private categoryColor(index: number): ResourceColor {
    const colors: ResourceColor[] = [
      $r('app.color.course_fg_1'), $r('app.color.course_fg_2'), $r('app.color.course_fg_3'),
      $r('app.color.course_fg_4'), $r('app.color.course_fg_5'), $r('app.color.course_fg_6'),
      $r('app.color.course_fg_7'), $r('app.color.course_fg_8')
    ];
    return colors[index % colors.length];
  }

  /**
   * 主题色实底上的文字色。
   *
   * 原写法恒为 `brand_on`（白）。内建主题里南医蓝 6.79 / 中国红 5.76 / 紫罗兰 4.70 能过，
   * 但天空蓝 `#3B82F6` 只有 **3.68**、落日橙 `#E0603A` **3.56**；主题还允许用户填任意
   * `#RRGGBB`，填 `#FFEE00` 时白字只有 1.20 —— 选中的那一枚分段直接看不见。
   * `Theme.onColor()` 本来就是为这个场景写的（按亮度在深字/浅字间二选一），此前没用上。
   */
  private onThemeText(): string {
    return Theme.onColor(Theme.colorOf(this.themeColor));
  }

  /**
   * 卡片底上可读的主题色（用于"总完成率""展开全部"这类**整段文字就是主题色**的地方）。
   * 自定义浅色 hex 会被压暗到 ≥4.5:1，色相不变。
   */
  private themeTextColor(): string {
    const dark: boolean = AppStorage.get<boolean>('isDarkMode') === true;
    return Theme.readableOn(Theme.colorOf(this.themeColor),
      AppearanceStore.cardBackground(dark, this.themeColor));
  }

  /** 各类别应修学分总和（堆叠条分母）；为 0 时不画堆叠条 */
  private categoriesStackTotal(): number {
    let sum: number = 0;
    for (const c of this.categories()) {
      if (c.required > 0) {
        sum += c.required;
      }
    }
    return sum;
  }

  @Builder
  warningSection() {
    // MaterialCard 承载：原 18vp 内边距走 cardPadding、18vp 圆角走 cardRadius、14vp 上间距走 cardMargin；
    // 提醒条目里的序号圆圈（实色浅底）保留原写法（材质卡内部不再叠第二层材质）。
    MaterialCard({
      cardRadius: 18,
      cardPadding: this.cardPad(),
      // 实底卡片：本页是数据密集型页面，卡片颜色必须由主题决定，不能由沉浸材质
      // 对壁纸的低分辨率采样决定（否则壁纸里一段强色相过渡会变成卡片上一条脏横带）。
      cardBg: GlassMaterial.homeCardBgKeep($r('app.color.bg_card')),
      cardBgKeep: true,
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { top: this.gap() }
    }) {
    Column() {
      Row() {
        Text(T('学业提醒'))
          .fontSize(16)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        // 右上角汇总：几条预警几条关注，让用户不必逐条读完才知道有没有硬风险
        if (this.warnCount(2) > 0) {
          Text(T('{0} 条预警', this.warnCount(2)))
            .fontSize(10)
            .fontColor($r('app.color.state_danger'))
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            .borderRadius(8)
            .backgroundColor($r('app.color.bg_chip'))
            .margin({ right: 6 })
        }
        if (this.warnCount(1) > 0) {
          Text(T('{0} 条关注', this.warnCount(1)))
            .fontSize(10)
            .fontColor($r('app.color.state_warn'))
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            .borderRadius(8)
            .backgroundColor($r('app.color.bg_chip'))
            .margin({ right: 6 })
        }
        if (this.warnActiveCount() === 0) {
          Text(T('全部达标'))
            .fontSize(10)
            .fontColor($r('app.color.state_success'))
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            .borderRadius(8)
            .backgroundColor($r('app.color.bg_chip'))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 12 })

      // 分级渲染：预警（红条）/ 关注（橙条）/ 达标（灰条，默认折叠）。
      //
      // ⚠ 色条不能写成 `Column().height('100%')` 的子节点：
      //   外层 Row 的高度由「内容」决定（未定高），子节点再要 100% 就会退化成
      //   本列的最大可用高度 —— 结果是色条被拉到整屏高，整张卡异常长。
      //   改成给 Row 自己画左边框：高度天然等于行高，也不用多一个节点。
      if (this.warnActiveCount() === 0) {
        Row() {
          Column() {
            Text(T('各项学业要求均已达标'))
              .fontSize(13)
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(T('必修学分红线、学位绩点与外语要求均未触发，暂无需要处理的事项'))
              .fontSize(11)
              .lineHeight(17)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
              .width('100%')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 2 })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ left: 10, top: 8, bottom: 8, right: 0 })
        .border({ width: { left: 3 }, color: { left: $r('app.color.state_success') } })
        .borderRadius({ topLeft: 2, bottomLeft: 2 })
      } else {
        ForEach(this.activeWarnRules(), (w: WarnRule, index: number) => {
          Row() {
            Column() {
              Text(w.title)
                .fontSize(13)
                .lineHeight(19)
                .fontWeight(this.fwMode === 'follow'
                  ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor(w.level >= 2
                  ? $r('app.color.text_primary')
                  : GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
                .width('100%')
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              if (w.detail.length > 0) {
                Text(w.detail)
                  .fontSize(11)
                  .lineHeight(17)
                  .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                  .width('100%')
                  .maxLines(3)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ top: 2 })
              }
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .padding({ left: 10, top: 8, bottom: 8, right: 0 })
          .border({
            width: { left: 3 },
            color: { left: w.level >= 2 ? $r('app.color.state_danger') : $r('app.color.state_warn') }
          })
          .borderRadius({ topLeft: 2, bottomLeft: 2 })
        }, (w: WarnRule, index: number) => `warn_${w.id}`)
      }

      // ── 已达标项：默认折叠 ──
      // 达标项与预警项混排时，真正要紧的那条会被「CET4 已通过」这类正向信息稀释。
      if (this.passedWarnRules().length > 0) {
        Row() {
          Text(`${this.passedWarnRules().length} ${T('项已达标')}`)
            .fontSize(11)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .layoutWeight(1)
            .maxLines(1)
          Text(this.showPassedWarn ? T('收起') : T('展开'))
            .fontSize(11)
            .fontColor($r('app.color.brand'))
            .maxLines(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ top: 9, bottom: 7 })
        .onClick(() => {
          this.showPassedWarn = !this.showPassedWarn;
        })

        if (this.showPassedWarn) {
          ForEach(this.passedWarnRules(), (w: WarnRule, index: number) => {
            Row() {
              Column() {
                Text(w.title)
                  .fontSize(12)
                  .lineHeight(18)
                  .fontColor($r('app.color.text_secondary'))
                  .width('100%')
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (w.detail.length > 0) {
                  Text(w.detail)
                    .fontSize(11)
                    .lineHeight(16)
                    .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                    .width('100%')
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .margin({ top: 1 })
                }
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
            .padding({ left: 10, top: 6, bottom: 6, right: 0 })
            .border({ width: { left: 2 }, color: { left: $r('app.color.divider') } })
          }, (w: WarnRule, index: number) => `pass_${w.id}`)
        }
      }

      Text(T('判定依据：南京医科大学学籍管理规定（必修 20 学分 / 8 门留降级线、核心课 GPA 2.0 学位线）与全国大学英语四六级 425 分合格线'))
        .fontSize(10)
        .lineHeight(16)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .width('100%')
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 8 })
    }
    .width('100%')
    }
  }

  /** 预警 + 关注（level ≥ 1）：卡片正文显示的部分 */
  private activeWarnRules(): WarnRule[] {
    const out: WarnRule[] = [];
    for (const r of this.warnRules()) {
      if (r.level >= 1) {
        out.push(r);
      }
    }
    return out;
  }

  /** 达标项（level 0）：默认折叠，展开后按信息性列表显示 */
  private passedWarnRules(): WarnRule[] {
    const out: WarnRule[] = [];
    for (const r of this.warnRules()) {
      if (r.level === 0) {
        out.push(r);
      }
    }
    return out;
  }

  /** 预警 + 关注的总条数（0 表示全绿，界面给一句结论而不是空卡） */
  private warnActiveCount(): number {
    return this.warnCount(2) + this.warnCount(1);
  }

  /** 某一级别的提醒条数（卡片右上角汇总用） */
  private warnCount(level: number): number {
    return this.warnLevelCount(this.warnRules(), level);
  }

  /** 导出图用的提醒集：优先给预警/关注；全绿时给那条达标结论，避免导出图里出现空白段落 */
  private exportWarnRules(): WarnRule[] {
    const active: WarnRule[] = this.activeWarnRules();
    if (active.length > 0) {
      return active;
    }
    const passed: WarnRule[] = this.passedWarnRules();
    return passed.length > 0 ? [passed[0]] : [];
  }

  /** 可在导出面板里勾选的全部模块（顺序即展示顺序） */
  private exportModuleKeys(): string[] {
    return ['overview', 'detail', 'warning'];
  }

  /** 全选 / 清空（与成绩页同一套交互：一个按钮在两端之间切换） */
  private toggleExportAll(): void {
    this.exportModules = this.exportModules.length >= this.exportModuleKeys().length
      ? [] : this.exportModuleKeys();
    this.exportRev++;
  }

  /** 「全选/清空」按钮文案（全选状态显示清空） */
  private exportAllLabel(): string {
    return this.exportModules.length >= this.exportModuleKeys().length ? T('清空') : T('全选');
  }

  /** 工坊底部提示（页面只提供文案，位置与样式由 ExportStudio 统一） */
  private exportHint(): string {
    return this.exportModules.length === 0
      ? T('请至少选择一项')
      : T('已选 {0} 项 · 改完参数即时更新预览', this.exportModules.length);
  }

  /**
   * 导出工坊的参数面板：**只放参数行**。
   *
   * 面板外观、滚动、保存/分享按钮全部交给 `ExportStudio` —— 四个导出入口共用一套，
   * 不再各写一份 MaterialSheetPanel + 按钮。半模态也不再用了：工坊要"参数与预览同屏"，
   * bindSheet 会盖住下半屏且带拖动关闭，长图预览直接被压成一条。
   */
  @Builder
  exportParams() {
    Column() {
      Row() {
        Text(T('选择要放进图片里的内容'))
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.exportAllLabel())
          .fontSize(12)
          .fontColor($r('app.color.brand'))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .border({ width: 1, color: $r('app.color.brand') })
          .borderRadius(12)
          .margin({ left: 10 })
          .maxLines(1)
          .onClick(() => {
            this.toggleExportAll();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 4, right: 4, top: 2, bottom: 6 })

      ExportCheckRow({
        title: T('学业概览'),
        desc: T('GPA · 学业总评 · 已修/在读/未修/未通过 · 成绩分布'),
        checked: this.isExportModule('overview'),
        divider: true,
        onToggle: (): void => {
          this.toggleExportModule('overview');
        }
      })
      ExportCheckRow({
        title: T('课程明细'),
        desc: T('各学期课程成绩 · 学分 · 绩点'),
        checked: this.isExportModule('detail'),
        divider: true,
        onToggle: (): void => {
          this.toggleExportModule('detail');
        }
      })
      ExportCheckRow({
        title: T('学业提醒'),
        desc: T('留降级 · 学位 · CET 等预警提示'),
        checked: this.isExportModule('warning'),
        divider: false,
        onToggle: (): void => {
          this.toggleExportModule('warning');
        }
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 4, right: 4 })
  }

  /**
   * 走势图高度：手机上 150，平板/桌面放大一档。
   *
   * 为什么不再用固定的 72/126 那一套：原来柱高上限写死 72vp，纵轴上限写死 5.0/100，
   * 于是「93 分」和「96 分」两根柱子只差 2vp，走势看起来是平的。图上真正要读的是
   * **相对变化**，所以这里改成：先按当前数据算出可视区间（下界取整、上界取整），
   * 再把区间映射到整块画布高度 —— 4 个学期 84~89 能铺满 150vp，读得出趋势。
   */
  private plotHeight(): number {
    // 矮屏先判：手机横屏 / 折叠内屏横屏只有 380 出头高，168~190 的画布加上
    // 数值行（18）与学期行（20）会占掉半屏以上，一屏看不到第二张卡。
    if (this.uiDensity === 'compact') {
      return 124;
    }
    // ⚠ 档位按**正文实宽**分，不按窗口宽：正文被 contentWOf 限宽在 720/760/900/1040，
    //   窗口 900→1439 之间正文恒 900，按窗口宽分档会在同一列宽上反复跳变。
    //   目标是让「宽 : 高」稳定在 4.6 左右 —— 比例一被拉平，走势就读不出来了
    //   （1040 宽配 190 高是 5.5:1，柱与折线会像四条水平线）。
    const body: number = this.bodyWidth();
    if (body <= 0) {
      return 150;
    }
    if (body >= 980) {
      return 220;
    }
    if (body >= 800) {
      return 190;
    }
    if (body >= 560) {
      return 168;
    }
    return 150;
  }

  /**
   * 走势图字号补偿（vp）。
   *
   * 数值行与学期行的字号原本只按**点数**收缩（7 学期起 9fp），
   * 但那是按 320~400vp 的列宽定的：940vp 的绘图区上 8 个学期每列有 118vp，
   * 9fp 的数字只占 20vp，中间大片空白，白白浪费了大屏的辨识距离。
   * 所以宽正文按列宽回补 —— 但矮屏不回补：那时横向宽、纵向紧，字放大了只会更挤。
   */
  private trendFontBump(): number {
    if (this.uiDensity === 'compact') {
      return 0;
    }
    const body: number = this.bodyWidth();
    if (body >= 900) {
      return 2;
    }
    if (body >= 700) {
      return 1;
    }
    return 0;
  }

  /**
   * 纵轴吸附网格：总评 0.5 分一格 / GPA 0.1 一格。
   *
   * 为什么网格要这么细：网格同时决定了「刻度文案的小数位」和「柱高的最小可见差」。
   * 粗网格（2.5 分）会把 84.67→89.43 这 4.76 分的跨度吸附成 82.5~92.5，
   * 最高的柱子只占画布 69%，趋势反而更平；0.5 网格吸附后是 83.5~90.5，
   * 最高柱约 85%，既读得出差别，刻度也是 83.5 / 87.0 / 90.5 这种一眼能读的数。
   */
  private axisGrid(): number {
    return this.trendMetric === 'score' ? 0.5 : 0.1;
  }

  /** 数据极值：{lo, hi}，无点时给兜底区间 */
  private valueRange(): ValueRange {
    const pts: TermGpa[] = this.trendPoints();
    if (pts.length === 0) {
      return this.trendMetric === 'score'
        ? { lo: 70, hi: 95 } : { lo: 2.5, hi: 4.5 };
    }
    let lo: number = pts[0].gpa;
    let hi: number = pts[0].gpa;
    for (const p of pts) {
      if (p.gpa < lo) {
        lo = p.gpa;
      }
      if (p.gpa > hi) {
        hi = p.gpa;
      }
    }
    return { lo: lo, hi: hi };
  }

  /** 上下各留的余量：至少一格网格，跨度大时按 15% 放大（否则最低柱仍会贴底） */
  private axisPad(): number {
    const r: ValueRange = this.valueRange();
    const bySpan: number = (r.hi - r.lo) * 0.15;
    const grid: number = this.axisGrid();
    return bySpan > grid ? bySpan : grid;
  }

  /** 纵轴下界：吸附到网格；总评不低于 40，GPA 不低于 0 */
  private axisMin(): number {
    const r: ValueRange = this.valueRange();
    const g: number = this.axisGrid();
    const v: number = Math.floor((r.lo - this.axisPad()) / g) * g;
    const floor: number = this.trendMetric === 'score' ? 40 : 0;
    return v < floor ? floor : Math.round(v * 10) / 10;
  }

  /** 纵轴上界：吸附到网格；百分制封顶 100，GPA 封顶 5.0（本校无 4.5 封顶） */
  private axisMax(): number {
    const r: ValueRange = this.valueRange();
    const g: number = this.axisGrid();
    const v: number = Math.ceil((r.hi + this.axisPad()) / g) * g;
    const cap: number = this.trendMetric === 'score' ? 100 : 5.0;
    const top: number = v > cap ? cap : v;
    // 上下界撞在一起（同分且已顶格）时强制留两格，避免除零后被钳成一条平线
    const min: number = this.axisMin();
    return top <= min ? Math.min(cap, min + g * 2) : Math.round(top * 10) / 10;
  }

  /** 值 → 归一化比例（0 底 / 1 顶），越界钳住 */
  private axisRatio(v: number): number {
    const lo: number = this.axisMin();
    const hi: number = this.axisMax();
    if (hi <= lo) {
      return 0.5;
    }
    const r: number = (v - lo) / (hi - lo);
    return r < 0 ? 0 : (r > 1 ? 1 : r);
  }

  /**
   * 绘图区上下留白（vp）。
   *
   * 为什么必须有：折线的圆点与线宽、柱顶圆角都压在边界上，不给留白的话
   * ratio=1 的点会被画布边缘裁掉一半，最低柱会贴着学期标签。
   * 6% 是「看得出留白但不浪费高度」的折中（150 高约 9vp）。
   */
  private plotPad(): number {
    const p: number = Math.round(this.plotHeight() * 0.06);
    return p < 4 ? 4 : p;
  }

  /** 绘图区有效高度（去掉上下留白）—— 柱高与折线的映射基准 */
  private plotInnerH(): number {
    return this.plotHeight() - this.plotPad() * 2;
  }

  /**
   * 值 → 绘图区内的绝对纵坐标（vp，0 = 绘图区顶部）。
   *
   * ⚠ 这是**唯一**的纵坐标换算入口：柱高、折线点、圆点、均值线、左侧刻度
   *   全部从它派生。改前这四处各算各的（柱高按 plotHeight 满铺、折线按 viewPort
   *   留 6 个单位、刻度按 0~plotHeight），结果「柱顶」和「刻度」差 5~9vp，
   *   同一个数在图上和轴上对不上 —— 这是最伤图表可信度的一类错位。
   */
  private plotTop(v: number): number {
    return this.plotPad() + (1 - this.axisRatio(v)) * this.plotInnerH();
  }

  /** 柱高（vp）：ratio=1 时正好填满有效高度 */
  private trendBarHeight(v: number): number {
    const h: number = this.axisRatio(v) * this.plotInnerH();
    return h < 3 ? 3 : h;
  }

  /**
   * 顶部数值行高度（vp）—— 图上方「86.7」这一行。
   *
   * 单独抽出来是因为左侧刻度列的上边距要跟它相加才能对齐绘图区；
   * 原先刻度列写死 18、数值行实际 16，本身就差 2vp，再叠加上绘图区满铺的偏差，
   * 折线模式下刻度会整体偏下 7vp 左右。
   */
  private valueRowH(): number {
    return 18;
  }

  /** 学期标签行高度（vp） */
  private termRowH(): number {
    return 20;
  }

  /**
   * 绘图区宽度（vp）：优先用 `onAreaChange` 量到的实测值，首帧没量到时按正文宽估。
   *
   * 估算只影响画面头一帧，量到之后立刻换成实测值 —— 关键是折线与圆点**用的是同一个数**，
   * 而不是一个按 1000 虚拟单位缩放、一个按布局摆位。
   */
  private plotWv(): number {
    if (this.plotW > 0) {
      return this.plotW;
    }
    const est: number = this.trendPlotW();
    return est > 0 ? est : 320;
  }

  /** 路径坐标保留一位小数（vp 精度足够，字符串更短，重绘时 diff 更小） */
  private px(v: number): string {
    return (Math.round(v * 10) / 10).toString();
  }

  /** 各学期列中心 x（vp）：`(i + 0.5) * 列宽`，与数值行、学期行、圆点同源 */
  private trendXs(): number[] {
    const n: number = this.trendPoints().length;
    const w: number = this.plotWv();
    const out: number[] = [];
    for (let i: number = 0; i < n; i++) {
      out.push((i + 0.5) * w / n);
    }
    return out;
  }

  /** 各学期数据点的 y（vp）：直接走 plotTop，与网格线、刻度、柱顶同一套几何 */
  private trendYs(): number[] {
    const out: number[] = [];
    const pts: TermGpa[] = this.trendPoints();
    for (const p of pts) {
      out.push(this.plotTop(p.gpa));
    }
    return out;
  }

  /**
   * Catmull-Rom → 三次贝塞尔的路径片段。
   *
   * 为什么改成贝塞尔而不是"每段采样 8 个点连折线"：
   *  ① 采样折线在拐角处仍有肉眼可见的棱（点距只有几 vp，1.5vp 的线宽照样能看出来），
   *     而贝塞尔是真正的曲线，观感才是"平滑过渡"；
   *  ② 采样点在 `Shape.viewPort` 里按虚拟坐标缩放，与按布局摆放的圆点用的是两套坐标，
   *     一旦换算不一致就出现"线归线、点归点"；贝塞尔直接在 **vp** 里画，坐标即最终位置。
   *
   * 两个约束照旧不能破：
   *  ① **x 走等距线性**（每列中心），不做平滑 —— 平滑 x 会让曲线偏离列中心，
   *     与上面的数值、下面的学期标签错开；
   *  ② **控制点 y 钳在相邻两点区间内**：贝塞尔落在控制点凸包内，两端点与控制点都在
   *     [min(y1,y2), max(y1,y2)] 里，曲线就不可能越出去 ⇒ 既平滑又不会在尖峰处鼓出
   *     一个数据里不存在的峰值（这是 Catmull-Rom 最典型的 overshoot）。
   *
   * `withMove=false` 时开头不写 `M`，用来把同一条曲线接到面积多边形上。
   */
  private curveCommands(xs: number[], ys: number[], withMove: boolean): string {
    const n: number = xs.length;
    if (n < 2) {
      return '';
    }
    let d: string = withMove
      ? `M ${this.px(xs[0])} ${this.px(ys[0])}`
      : ` L ${this.px(xs[0])} ${this.px(ys[0])}`;
    for (let i: number = 0; i < n - 1; i++) {
      // 端点复制：i-1 越界用首点、i+2 越界用末点，否则首尾段会向内塌陷成平线
      const y0: number = ys[i > 0 ? i - 1 : 0];
      const y1: number = ys[i];
      const y2: number = ys[i + 1];
      const y3: number = ys[i + 2 < n ? i + 2 : n - 1];
      const lo: number = y1 < y2 ? y1 : y2;
      const hi: number = y1 < y2 ? y2 : y1;
      let c1: number = y1 + (y2 - y0) / 6;
      let c2: number = y2 - (y3 - y1) / 6;
      if (c1 < lo) {
        c1 = lo;
      } else if (c1 > hi) {
        c1 = hi;
      }
      if (c2 < lo) {
        c2 = lo;
      } else if (c2 > hi) {
        c2 = hi;
      }
      // 等距列下控制点 x 恰好是 1/3 与 2/3 处（(x2-x0)/6 = step/3）
      const dx: number = (xs[i + 1] - xs[i]) / 3;
      d += ` C ${this.px(xs[i] + dx)} ${this.px(c1)} ${this.px(xs[i + 1] - dx)} ${this.px(c2)}`
        + ` ${this.px(xs[i + 1])} ${this.px(ys[i + 1])}`;
    }
    return d;
  }

  /** 折线路径（vp） */
  private trendLinePath(): string {
    const pts: TermGpa[] = this.trendPoints();
    if (pts.length < 2) {
      return '';
    }
    return this.curveCommands(this.trendXs(), this.trendYs(), true);
  }

  /**
   * 折线下方面积多边形（vp）：基线 → 首点 → 同一条曲线 → 末点 → 基线，闭合。
   *
   * 为什么垫这层：小屏上一条 2.6vp 的线在浅底卡片上仍偏细，"涨了还是跌了"要盯好几秒；
   * 垫一层 14% 的面积，趋势方向一眼可见，又不抢数值标签的注意力。
   *
   * ⚠ 曲线段必须复用 `curveCommands()`（同一个函数、同一组点），
   *   否则面积上沿和折线会差出半条线宽 —— 看上去像"有两条重叠的线"。
   */
  private trendAreaPath(): string {
    const pts: TermGpa[] = this.trendPoints();
    if (pts.length < 2) {
      return '';
    }
    const xs: number[] = this.trendXs();
    const ys: number[] = this.trendYs();
    const base: number = this.plotTop(this.axisMin());
    return `M ${this.px(xs[0])} ${this.px(base)} L ${this.px(xs[0])} ${this.px(ys[0])}`
      + this.curveCommands(xs, ys, false)
      + ` L ${this.px(xs[xs.length - 1])} ${this.px(base)} Z`;
  }

  /** 折线线宽：正文越宽线越粗，大屏上 2.4vp 会被 220 高的画布"稀释"成细丝 */
  private trendStrokeW(): number {
    return this.bodyWidth() >= 800 ? 3 : 2.6;
  }

  // ───────────────────────── 折线/面积：Canvas 绘制 ─────────────────────────

  /** 状态变更回调：数据 / 指标 / 形态 / 深色 / 灰字广播任一变都要重画（Canvas 不自动重绘） */
  private onTrendRedraw(): void {
    this.drawTrend();
  }

  /**
   * 资源色 → `ctx.strokeStyle` 能吃的字符串。
   *
   * Canvas 的画笔只接受 string / number / CanvasGradient / CanvasPattern，**不接受 `$r()` 资源对象**；
   * 而本项目所有颜色都在 `resources/base|dark/element/color.json` 里（深色模式靠资源自动切换）。
   * 所以这里用 resourceManager 把资源解析成当前模式下的 ARGB 数值，再拼成 `rgb()`。
   * 解析失败（资源缺失 / 无 UI 上下文）时退回字面量，保证图不会整块消失。
   */
  private chartColor(res: Resource, fallback: string): string {
    try {
      const host = this.getUIContext().getHostContext();
      if (host === undefined || host === null) {
        return fallback;
      }
      const v: number = host.resourceManager.getColorSync(res.id);
      const r: number = (v >> 16) & 0xFF;
      const g: number = (v >> 8) & 0xFF;
      const b: number = v & 0xFF;
      return `rgb(${r}, ${g}, ${b})`;
    } catch (e) {
      return fallback;
    }
  }

  /** 值 → 画布内纵坐标：与左侧刻度、网格线、圆点同一条公式，只是高度取画布实测值 */
  private plotTopIn(h: number, v: number): number {
    let pad: number = Math.round(h * 0.06);
    if (pad < 4) {
      pad = 4;
    }
    const inner: number = h - pad * 2 > 0 ? h - pad * 2 : 0;
    return pad + (1 - this.axisRatio(v)) * inner;
  }

  /**
   * Catmull-Rom → 三次贝塞尔，逐段写进 ctx。
   *
   * 与旧的 `curveCommands()` 完全同一套控制点算法（x 等距、控制点 y 钳在相邻两点区间内），
   * 所以形状不变，变的是"往哪写"：字符串 → 画布路径。
   */
  private traceCurve(ctx: CanvasRenderingContext2D, xs: number[], ys: number[]): void {
    const n: number = xs.length;
    for (let i: number = 0; i < n - 1; i++) {
      const y0: number = ys[i > 0 ? i - 1 : 0];
      const y1: number = ys[i];
      const y2: number = ys[i + 1];
      const y3: number = ys[i + 2 < n ? i + 2 : n - 1];
      const lo: number = y1 < y2 ? y1 : y2;
      const hi: number = y1 < y2 ? y2 : y1;
      let c1: number = y1 + (y2 - y0) / 6;
      let c2: number = y2 - (y3 - y1) / 6;
      if (c1 < lo) {
        c1 = lo;
      } else if (c1 > hi) {
        c1 = hi;
      }
      if (c2 < lo) {
        c2 = lo;
      } else if (c2 > hi) {
        c2 = hi;
      }
      const dx: number = (xs[i + 1] - xs[i]) / 3;
      ctx.bezierCurveTo(xs[i] + dx, c1, xs[i + 1] - dx, c2, xs[i + 1], ys[i + 1]);
    }
  }

  /**
   * 重画折线 / 面积 / 均值虚线。
   *
   * 三条硬约束：
   *  ① 横坐标 = `(i + 0.5) * w / n`，w 取 **画布自身宽度** —— 与圆点 Row 的 layoutWeight 分列
   *     是同一个算式、同一个 w，所以圆心即曲线上该点；
   *  ② 纵坐标只走 `plotTopIn(h, v)`，与左侧刻度 / 网格线同源；
   *  ③ 面积上沿复用同一次 `traceCurve()`，否则与折线差半条线宽，看着像两条线。
   *
   * 非折线形态（柱状）直接清空返回：均值虚线也交给柱状那条 layout 路径去画，
   * 避免两种形态各留一条虚线。
   */
  private drawTrend(): void {
    const ctx: CanvasRenderingContext2D = this.trendCtx;
    const w: number = ctx.width;
    const h: number = ctx.height;
    if (w <= 0 || h <= 0) {
      return;
    }
    ctx.clearRect(0, 0, w, h);
    const isLine: boolean = this.trendStyle === 'line';
    const pts: TermGpa[] = this.trendPoints();
    const n: number = pts.length;
    const xs: number[] = [];
    const ys: number[] = [];
    if (isLine && n >= 2) {
      for (let i: number = 0; i < n; i++) {
        xs.push((i + 0.5) * w / n);
        ys.push(this.plotTopIn(h, pts[i].gpa));
      }
      const line: string = this.chartColor($r('app.color.chart_line'), '#0F6FD8');

      // ① 面积：基线 → 首点 → 同一条曲线 → 末点 → 基线，闭合后填 14%
      const base: number = this.plotTopIn(h, this.axisMin());
      ctx.beginPath();
      ctx.moveTo(xs[0], base);
      ctx.lineTo(xs[0], ys[0]);
      this.traceCurve(ctx, xs, ys);
      ctx.lineTo(xs[n - 1], base);
      ctx.closePath();
      ctx.globalAlpha = 0.14;
      ctx.fillStyle = line;
      ctx.fill();
      ctx.globalAlpha = 1;

      // ② 折线
      ctx.beginPath();
      ctx.moveTo(xs[0], ys[0]);
      this.traceCurve(ctx, xs, ys);
      ctx.lineWidth = this.trendStrokeW();
      ctx.lineCap = 'round';
      ctx.lineJoin = 'round';
      ctx.strokeStyle = line;
      ctx.stroke();
    }

    // ③ 均值基准线（虚线）：两种形态共用，压在图形之上、圆点之下
    //   alpha 0.85：0.6 时这条线在浅底上只有约 1.9:1，几乎看不见；虚线本身已是弱化层，
    //   再用透明度压它就等于没画（均值另有「均 x.xx」胶囊给准确值，这里只需要能看见位置）。
    const my: number = this.plotTopIn(h, this.trendAvg());
    ctx.beginPath();
    ctx.setLineDash([4, 4]);
    ctx.lineWidth = 1;
    ctx.globalAlpha = 0.85;
    ctx.strokeStyle = this.chartColor($r('app.color.text_tertiary'), '#7A8A9E');
    ctx.moveTo(0, my);
    ctx.lineTo(w, my);
    ctx.stroke();
    ctx.setLineDash([]);
    ctx.globalAlpha = 1;
  }

  /**
   * 绘图区画布：折线模式画「面积 + 曲线」，两种形态都画「均值虚线」。
   *
   * 尺寸与绘图区完全一致（100% × plotHeight），坐标单位 vp —— 与圆点 Row、
   * 左侧刻度同源，所以线头必然落在圆心、虚线必然落在两条刻度线之间。
   */
  @Builder
  trendLineCanvas() {
    Canvas(this.trendCtx)
      .width('100%')
      .height(this.plotHeight())
      .onReady(() => {
        // 初始化完成 / 画布尺寸变化都会回调 —— 尺寸变了坐标就得重算
        this.drawTrend();
      })
      .hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no')
  }

  /**
   * 绘图区参考线：上界 / 中值 / 基线三条水平线。
   *
   * 只有左侧三档刻度时，用户得把柱子"瞄"到左边去找对应刻度，中间值到底多少全靠猜；
   * 画上三条极淡的线，每个柱顶/折点都能就近落到某条线上，读数量级不用来回扫视。
   * 中线用虚线（与均值虚线的实心粗细区分开，避免两条虚线混为一谈）。
   */
  @Builder
  trendGuides() {
    // 上界
    Row()
      .width('100%')
      .height(1)
      .backgroundColor($r('app.color.chart_grid'))
      .opacity(0.8)
      .position({ x: 0, y: this.plotTop(this.axisMax()) })
      .hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no')
    // 中值：更淡一档（实线），与上下两条边界区分开
    Row()
      .width('100%')
      .height(1)
      .backgroundColor($r('app.color.chart_grid'))
      .opacity(0.55)
      .position({ x: 0, y: this.plotTop(this.axisMid()) })
      .hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no')
    // 基线（x 轴）：三条里最深，作为"零刻度"的锚；也是面积填充的落点，
    // 太淡会让人以为面积"没落到底"
    Row()
      .width('100%')
      .height(1)
      .backgroundColor($r('app.color.chart_grid'))
      .position({ x: 0, y: this.plotTop(this.axisMin()) })
      .hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no')
  }

  /**
   * 柱宽占单元格的百分比。
   *
   * 学期少（2~3 个）时给窄一点，否则两根柱子各占半屏，看起来像两根柱子撑起整张图；
   * 学期多（≥6）时给宽一点，否则柱子细成牙签，反而看不出高度差。
   */
  private barWidthPct(): number {
    const n: number = this.trendPoints().length;
    if (n <= 2) {
      return 34;
    }
    if (n <= 4) {
      return 44;
    }
    if (n <= 6) {
      return 52;
    }
    return 60;
  }

  /**
   * 柱宽上限（vp）。
   *
   * ⚠ 这是一个**兜底**，不是主要约束：柱宽的主约束是 `barWidthPct()`（柱宽占列宽的比例）。
   *   改前这里写死 40/48/56 三档绝对值，在大屏上是反效果 ——
   *   900~1180vp 时绘图区约 830vp、四列每列 208vp，44% 本该给 91vp，却被 48 卡住，
   *   柱宽只剩列宽的 23%，缝隙比柱子还宽，四根牙签立在图上，"高低差"反而更难读。
   *
   * 现在按绘图区实测宽推算「每列 1/2.2」，正常情况下永远碰不到（44% < 45% × 列宽）；
   * 只有 PC 全屏叠 2 个学期这种极端组合（每列 485vp、44% 要 213vp）才真正生效，
   * 避免两根柱子胖成两块砖。
   */
  private barMaxW(): number {
    const plotW: number = this.trendPlotW();
    if (plotW <= 0) {
      return 56;
    }
    const n: number = Math.max(2, this.trendPoints().length);
    const cap: number = Math.round(plotW / n / 2.2);
    return cap < 24 ? 24 : cap;
  }

  /**
   * 绘图区可用宽度（vp，仅用于柱宽上限这类相对换算）。
   *
   * 链路：正文宽（被 `DeviceForm.contentWOf` 限住）− 页边距 ×2 − 卡内边距 18×2 − 左侧刻度列 28 − 右间距 6。
   * 不能直接用 `uiWinW`：1920vp 的 PC 上正文其实只有 1040vp（限宽居中），
   * 按窗口宽算出来的上限会大出一截，等于没限。
   */
  private trendPlotW(): number {
    const body: number = this.bodyWidth();
    if (body <= 0) {
      return 0;
    }
    // 卡内左右 padding（随疏密档 14/18/20）+ 刻度列 28 + 右侧 6
    const inner: number = body - this.cardPad() * 2 - 34;
    return inner > 0 ? inner : 0;
  }

  /** 数值行字号：学期越多越小（8 个学期挤在 260vp 里，10fp 一定会被省略号吃掉） */
  private trendValueFont(): number {
    const n: number = this.trendPoints().length;
    return (n >= 7 ? 9 : (n >= 5 ? 9.5 : 10)) + this.trendFontBump();
  }

  /** 学期标签字号：同理，学期多时降到 8fp 保住完整学期编号 */
  private trendTickFont(): number {
    const n: number = this.trendPoints().length;
    return (n >= 7 ? 8 : 9) + this.trendFontBump();
  }

  /**
   * 折线圆点直径：点数多时缩小，避免相邻点连成一串珠子。
   *
   * 7/8 这一对是「线宽 2.6 + 2vp 描边」下的最小可读值：圆点直径不足线宽 2.5 倍时，
   * 看上去就是线自己打了个结，读者分不清"这是数据点"还是"线的拐角"。
   */
  private dotSize(): number {
    const n: number = this.trendPoints().length;
    return n >= 7 ? 7 : 8;
  }

  /** 单个圆点直径：当前学期放大 3vp 当"现在"的锚点（与学期行加粗同一语义） */
  private dotD(p: TermGpa): number {
    return this.dotSize() + (this.trendIsCurrent(p.termLabel) ? 3 : 0);
  }

  /**
   * 横轴学期标签：学期一多就要换更短的写法。
   *
   * `GpaStat.shortLabel` 给的是 `24-25-1`（7 字），360vp 屏上画布只剩约 218vp；
   * 6 个学期时每格 36vp、8 个学期时每格 27vp，7 个字在 8fp 下也要 28vp 上下，
   * 结果是每格都变成 `24-2…` —— 学期编号最关键的"第几学期"反而被切掉了。
   * 学期 ≥ 6 时压成 `24-1`（学年首年 + 学期号），首尾两个数字都保住。
   */
  private trendTermText(shortLabel: string): string {
    const n: number = this.trendPoints().length;
    if (n < 6) {
      return shortLabel;
    }
    const parts: string[] = shortLabel.split('-');
    if (parts.length >= 3) {
      return `${parts[0]}-${parts[parts.length - 1]}`;
    }
    return shortLabel;
  }

  /** 某个学期是否是「当前学期」（图表上给当前学期加粗，一眼知道站在哪） */
  private trendIsCurrent(shortLabel: string): boolean {
    // JwApi.term 是 private，页面侧统一走 AppState.term（与 ExamPage 的当前学期口径一致）
    const cur: string = AppState.term.id;
    if (cur.length === 0) {
      return false;
    }
    return GpaStat.shortLabel(cur) === shortLabel;
  }

  /**
   * 纵轴刻度文案（3 档：上界 / 中值 / 下界），统一一位小数。
   *
   * 为什么固定一位：网格是 0.5（总评）/ 0.1（GPA），上下界与中值都可能带半档，
   * 取整会出现「上界 90 / 中值 88 / 下界 83.5」这种位数不一致的读数；
   * 一律 `toFixed(1)` 后三档字宽一致，列右对齐才不会跳。
   */
  private axisLabel(v: number): string {
    return v.toFixed(1);
  }

  /**
   * 纵轴中间档数值。
   *
   * 不能直接取 `(min+max)/2`：上下界都吸附到网格了，但中点未必在同一族里。
   * 例：83.5~91.0 的中点是 87.25，刻度会显示「87.3」；而上下界是 83.5 / 91.0 ——
   * 三个数并列时中间那个既不是 .0 也不是 .5，读者会以为中间线代表某个真实阈值（如 87.3 的及格线），
   * 而它其实只是画布中点的换算值。
   *
   * 现在吸附到**网格整数倍**（0.5 网格 → .0/.5，0.1 网格 → .x），保证三档刻度同族、可速读；
   * 吸附后若越过上下界（区间只有一两格），退回原始中点 —— 那种情况下没有更好的选择，
   * 但区间这么窄时刻度本身也已经很接近了。
   */
  private axisMid(): number {
    const lo: number = this.axisMin();
    const hi: number = this.axisMax();
    if (hi <= lo) {
      return lo;
    }
    const g: number = this.axisGrid();
    const raw: number = (lo + hi) / 2;
    const snapped: number = Math.round(raw / g) * g;
    const fixed: number = Math.round(snapped * 100) / 100;
    // 必须严格落在两界之间，且与两界都留出至少半格，否则标签会压到上下界标签上
    if (fixed > lo + g * 0.5 - 1e-9 && fixed < hi - g * 0.5 + 1e-9) {
      return fixed;
    }
    return Math.round(raw * 100) / 100;
  }

  /**
   * 刻度标签的纵坐标（相对绘图区顶部）。
   *
   * = plotTop(值) 再上移半个字高，让**文字中心**压在网格线上而不是文字顶边压线。
   * 9fp 的行高约 12vp，减 6 正好把基线抬到线的中心。
   * 上边界会算出负数（plotPad 通常 9 > 6 时不会，但不保证），钳到 0 防止被裁。
   */
  private axisLabelY(v: number): number {
    const y: number = this.plotTop(v) - 6;
    return y < 0 ? 0 : y;
  }

  /** 均值的展示精度：GPA 两位 / 总评一位（图上空间有限，再多一位读不出来） */
  private trendAvgText(): string {
    return this.trendMetric === 'score' ? this.trendAvg().toFixed(1) : this.trendAvg().toFixed(2);
  }

  /** 单点数值文案：GPA 两位 / 总评一位 */
  private trendValueText(v: number): string {
    return this.trendMetric === 'score' ? v.toFixed(1) : v.toFixed(2);
  }

  /** 走势均值（与柱/线同口径，不做四舍五入，仅展示时格式化） */
  private trendAvg(): number {
    const pts: TermGpa[] = this.trendPoints();
    if (pts.length === 0) {
      return 0;
    }
    let sum: number = 0;
    for (const p of pts) {
      sum += p.gpa;
    }
    return sum / pts.length;
  }

  /** 走势口径说明（带估算提示） */
  private trendHint(): string {
    if (this.trendMetric !== 'score') {
      return T('必修口径 · 按学分加权');
    }
    const base: string = T('必修课学分加权（不含任选课），等级制按 优秀95/合格75 折算');
    return this.memoScoreEstimated ? `${base} · ${T('部分学期按加权均分估算')}` : base;
  }

  /** 切换走势指标并持久化（白名单归一，见 aboutToAppear） */
  private setTrendMetric(m: string): void {
    if (this.trendMetric === m) {
      return;
    }
    this.trendMetric = m;
    DataStore.put(DataStore.KEY_TREND_METRIC, m);
  }

  /** 切换走势形态并持久化 */
  private setTrendStyle(s: string): void {
    if (this.trendStyle === s) {
      return;
    }
    this.trendStyle = s;
    DataStore.put(DataStore.KEY_TREND_STYLE, s);
  }

  /**
   * 重新计算学期绩点走势，**内容没变就不写 state**。
   *
   * 两个目的：
   *  ① `JwApi.gpaTrend()` 每次调用都会新建数组（内部 `GpaStat.trend` 现算），
   *     无条件赋值 → 即使数据一模一样，`@State` 也会被判定变化并整页重建。
   *     首页 `refreshAll` 每完成一轮就发一次 `dataRefreshTick`，学业页跟着重绘一次，
   *     走势图（几十个 ForEach 节点 + 多条 Shape）是这一页最重的一块 —— 白重绘很贵。
   *  ② 缓存被清 / 读盘失败时 `gpaTrend()` 返回空数组，无条件赋值会把屏幕上
   *     已经画好的图抹成"需至少两个学期数据"（与 termScores 踩过的是同一个坑）。
   */
  private syncGpaTrend(): void {
    // 自己兜异常：`fillFromCache()` 的 try 会把这里抛出的异常当成「整个缓存回填失败」
    // （返回 false ⇒ 页面退回骨架屏）。而走势算错只是「图上少几个点」，
    // 不该把已经读出来的成绩、学分、分布一起盖掉。
    try {
      const fresh: TermGpa[] = JwApi.gpaTrend();
      if (fresh.length === 0 && this.gpaTrendList.length > 0) {
        return;
      }
      if (AcademicPage.sameTrend(fresh, this.gpaTrendList)) {
        return;
      }
      this.gpaTrendList = fresh;
    } catch (e) {
      LogStore.log('学业', '走势', '计算异常', LogStore.errorOf(e as Object));
    }
  }

  /** 两条走势序列是否完全相同（学期 + 数值逐项比对，数值按 1e-9 容差） */
  private static sameTrend(a: TermGpa[], b: TermGpa[]): boolean {
    if (a.length !== b.length) {
      return false;
    }
    for (let i: number = 0; i < a.length; i++) {
      if (a[i].termLabel !== b[i].termLabel || Math.abs(a[i].gpa - b[i].gpa) > 1e-9) {
        return false;
      }
    }
    return true;
  }

  /** 当前选中学期在点位里的下标；未选中 / 该学期已不在图上 → -1 */
  private trendSelIndex(): number {
    if (this.trendSelTerm.length === 0) {
      return -1;
    }
    const pts: TermGpa[] = this.trendPoints();
    for (let i: number = 0; i < pts.length; i++) {
      if (pts[i].termLabel === this.trendSelTerm) {
        return i;
      }
    }
    return -1;
  }

  /** 点选某一列：再点同一列取消（点击区整列可点，见 gpaTrendCard 的点击层） */
  private toggleTrendSel(label: string): void {
    this.trendSelTerm = this.trendSelTerm === label ? '' : label;
  }

  /**
   * 选中学期的详情文案（替换图例行，避免额外占一行高度、也避免点击时页面跳动）。
   *
   * 形态：`24-25-1 · 86.7 · 较均值 +1.2`
   * 差值带符号，比"高于/低于均值"少两套词条（9 种语言 × 2 条翻译，且各语言语序不同）。
   */
  private trendSelText(): string {
    const idx: number = this.trendSelIndex();
    const pts: TermGpa[] = this.trendPoints();
    if (idx < 0 || idx >= pts.length) {
      return '';
    }
    const diff: number = pts[idx].gpa - this.trendAvg();
    const signed: string = diff >= 0 ? `+${diff.toFixed(2)}` : diff.toFixed(2);
    return `${pts[idx].termLabel} · ${this.trendValueText(pts[idx].gpa)} · `
      + `${T('较均值')} ${signed} · ${T('再点关闭')}`;
  }

  /** 走势数据源：按当前指标取点（GPA 走 JwApi.gpaTrend，总评走本地学期均分） */
  private trendPoints(): TermGpa[] {
    return this.trendMetric === 'score' ? this.scoreTrend() : this.gpaTrendList;
  }

  /**
   * 学期「学业总评」走势（**与顶部总评同一份实现**）。
   *
   * 口径 = 必修课（不含任选课）学分加权，等级制按 优秀95 / 合格75 折算 ——
   * 实现直接复用 `JwApi.officialScoreParts()`，与顶部大数字、导出卡、学期档案
   * 是同一份代码，不可能再出现"同一页两个总评"。
   *
   * 某学期全是等级制以外无分（缓考/未出分）时该学期不出点：宁可少一根柱子，
   * 也不画一个凭空的数（`officialScoreParts().score` 为 -1）。
   */
  private scoreTrend(): TermGpa[] {
    if (this.memoScoreTrendSrc === this.overallCourses && this.memoScoreTrend !== null) {
      return this.memoScoreTrend;
    }
    const ids: string[] = [];
    const groups: ScoreItem[][] = [];
    for (const s of this.overallCourses) {
      const tid: string = s.termId === undefined ? '' : s.termId;
      if (tid.length === 0) {
        continue;
      }
      let at: number = ids.indexOf(tid);
      if (at < 0) {
        ids.push(tid);
        groups.push([]);
        at = ids.length - 1;
      }
      groups[at].push(s);
    }
    const order: number[] = [];
    for (let i: number = 0; i < ids.length; i++) {
      order.push(i);
    }
    order.sort((a: number, b: number) => ids[a] < ids[b] ? -1 : (ids[a] > ids[b] ? 1 : 0));
    const out: TermGpa[] = [];
    let anyEstimated: boolean = false;
    for (const i of order) {
      const parts: OfficialScoreParts = JwApi.officialScoreParts(groups[i]);
      if (parts.score >= 0) {
        if (parts.estimated) {
          anyEstimated = true;
        }
        out.push({
          termLabel: GpaStat.shortLabel(ids[i]),
          // 保留 2 位：图上标签按一位小数显示，但均值/基准线与导出图需要原始精度
          gpa: Math.round(parts.score * 100) / 100
        });
      }
    }
    this.memoScoreTrendSrc = this.overallCourses;
    this.memoScoreTrend = out;
    this.memoScoreEstimated = anyEstimated;
    return out;
  }

  private memoScoreTrendSrc: ScoreItem[] | null = null;
  private memoScoreTrend: TermGpa[] | null = null;
  /**
   * 走势里是否有学期用的是**兜底口径**（教务没给核心/必修标记）。
   *
   * 不是内部细节：兜底值（全部初修百分制加权）与官方口径能差好几分，
   * 用户拿去和学校系统对照就会认为"算错了"。所以卡片上必须能说清这一点。
   */
  private memoScoreEstimated: boolean = false;

  /** 走势卡片：标题 + 指标/形态切换 + 纵轴刻度 + 图形 + 脚注 */
  @Builder
  gpaTrendCard() {
    MaterialCard({
      cardRadius: 18,
      cardPadding: this.cardPad(),
      // 实底卡片：本页是数据密集型页面，卡片颜色必须由主题决定，不能由沉浸材质
      // 对壁纸的低分辨率采样决定（否则壁纸里一段强色相过渡会变成卡片上一条脏横带）。
      cardBg: GlassMaterial.homeCardBgKeep($r('app.color.bg_card')),
      cardBgKeep: true,
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { top: this.gap() }
    }) {
    Column() {
      // ── 标题行：标题 + 指标切换（GPA / 总评）──
      // 指标切换必须放在标题行而不是收起在设置里：它改变的是"这张图在讲什么"，
      // 用户看不到入口就不会知道还有另一种看法。
      Row() {
        Text(this.trendMetric === 'score' ? T('学业总评走势') : T('绩点走势'))
          .fontSize(16)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        // 分段控件（两枚胶囊）：体内直接读 this.trendMetric，避免 @Builder 值参数不刷新
        Row() {
          Text('GPA')
            .fontSize(11)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor(this.trendMetric === 'gpa' ? this.onThemeText() : $r('app.color.text_secondary'))
            .padding({ left: 10, right: 10, top: 3, bottom: 3 })
            .borderRadius(8)
            .backgroundColor(this.trendMetric === 'gpa' ? Theme.colorOf(this.themeColor) : Color.Transparent)
            .maxLines(1)
            .onClick(() => { this.setTrendMetric('gpa'); })
          Text(T('总评'))
            .fontSize(11)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor(this.trendMetric === 'score' ? this.onThemeText() : $r('app.color.text_secondary'))
            .padding({ left: 10, right: 10, top: 3, bottom: 3 })
            .borderRadius(8)
            .backgroundColor(this.trendMetric === 'score' ? Theme.colorOf(this.themeColor) : Color.Transparent)
            .maxLines(1)
            .onClick(() => { this.setTrendMetric('score'); })
        }
        .padding(2)
        .borderRadius(10)
        .backgroundColor($r('app.color.bg_chip'))
        .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.trendPoints().length < 2) {
        // 不足两个学期不画图：一个点连不成"走势"，画出来只会让人误读
        Column() {
          Text(this.trendMetric === 'score' ? T('学业总评走势需至少两个学期数据') : T('绩点走势需至少两个学期数据'))
            .fontSize(12)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(2)
            .textAlign(TextAlign.Center)
          Text(this.trendMetric === 'score'
            ? T('每个已出成绩的学期算一个点；学期总评见下方「学期档案」')
            : T('每个已出成绩的学期算一个点；学期档案里也能看到逐学期绩点'))
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .maxLines(2)
            .textAlign(TextAlign.Center)
            .margin({ top: 4 })
        }
        .width('100%')
        .padding({ top: 24, bottom: 24 })
      } else {
        // ── 概览行：均值 + 学期数（左） / 形态切换（右）──
        Row() {
          Text(`${T('均')} ${this.trendAvgText()}`)
            .fontSize(13)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
            .fontColor($r('app.color.brand'))
            .maxLines(1)
          Text(`${this.trendPoints().length} ${T('学期')}`)
            .fontSize(11)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .maxLines(1)
            .margin({ left: 8 })
          // 估算角标：教务没给核心/必修标记时口径退化为加权均分，必须让用户看见，
          // 否则拿它跟学校系统对照一定被当成"算错了"
          if (this.trendMetric === 'score' && this.memoScoreEstimated) {
            Text(T('估算'))
              .fontSize(10)
              .fontColor($r('app.color.accent_orange'))
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .borderRadius(7)
              .backgroundColor($r('app.color.bg_chip'))
              .margin({ left: 6 })
              .maxLines(1)
          }
          Blank()
          Row() {
            Text(T('柱状'))
              .fontSize(11)
              .fontColor(this.trendStyle === 'bar' ? $r('app.color.text_primary') : $r('app.color.text_tertiary'))
              .padding({ left: 9, right: 9, top: 3, bottom: 3 })
              .borderRadius(8)
              .backgroundColor(this.trendStyle === 'bar' ? $r('app.color.bg_chip') : Color.Transparent)
              .maxLines(1)
              .onClick(() => { this.setTrendStyle('bar'); })
            Text(T('折线'))
              .fontSize(11)
              .fontColor(this.trendStyle === 'line' ? $r('app.color.text_primary') : $r('app.color.text_tertiary'))
              .padding({ left: 9, right: 9, top: 3, bottom: 3 })
              .borderRadius(8)
              .backgroundColor(this.trendStyle === 'line' ? $r('app.color.bg_chip') : Color.Transparent)
              .maxLines(1)
              .onClick(() => { this.setTrendStyle('line'); })
          }
          .padding(2)
          .borderRadius(10)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 10 })

        // ── 图区：左侧纵轴刻度 + 右侧图形 ──
        Row() {
          // 纵轴三档刻度：上界 / 中值 / 下界。
          //
          // ⚠ 用绝对定位而不是 Column + Blank 均分：Blank 均分只保证"首尾贴边、中间等距"，
          //   而刻度必须落在 plotTop(值) 那三条网格线上。Column 里文字是顶对齐的，
          //   标签中心天然比网格线低半个字高（约 6vp），三档一起偏下 —— 读数会系统性偏高。
          //   改成 Stack + position 后，每个标签的字身中心精确压在线条上。
          Stack({ alignContent: Alignment.TopEnd }) {
            Text(this.axisLabel(this.axisMax()))
              .fontSize(9)
              // 刻度是要读的数，不是装饰：text_tertiary 在白卡上只有 3.12:1，
              // 9vp 下几乎糊掉；text_secondary 4.75:1 才够 4.5 门槛。
              .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
              .textAlign(TextAlign.End)
              .width('100%')
              .maxLines(1)
              .position({ x: 0, y: this.axisLabelY(this.axisMax()) })
            Text(this.axisLabel(this.axisMid()))
              .fontSize(9)
              // 刻度是要读的数，不是装饰：text_tertiary 在白卡上只有 3.12:1，
              // 9vp 下几乎糊掉；text_secondary 4.75:1 才够 4.5 门槛。
              .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
              .textAlign(TextAlign.End)
              .width('100%')
              .maxLines(1)
              .position({ x: 0, y: this.axisLabelY(this.axisMid()) })
            Text(this.axisLabel(this.axisMin()))
              .fontSize(9)
              // 刻度是要读的数，不是装饰：text_tertiary 在白卡上只有 3.12:1，
              // 9vp 下几乎糊掉；text_secondary 4.75:1 才够 4.5 门槛。
              .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
              .textAlign(TextAlign.End)
              .width('100%')
              .maxLines(1)
              .position({ x: 0, y: this.axisLabelY(this.axisMin()) })
          }
          .width(28)
          .height(this.plotHeight())
          .margin({ top: this.valueRowH(), right: 6 })

          // ── 图区主体：底层选中带 → 中层图形 → 顶层点击层 ──
          //
          // 为什么要三层而不是「给图加个 onClick」：
          //   · 点击要能落在**整列**（数值 + 绘图区 + 学期标签），只用绘图区的 onClick
          //     得到的是 x 像素，还得自己除以列宽 —— 列宽在 8 个学期时只有 27vp，
          //     拿窗口宽估算会偏，最后点第 5 根柱却选中第 4 列。按列切分点击区就没有换算误差。
          //   · 高亮必须有底色，但**不透明底色放在上层会盖住柱子**（Stack 后画的在上）。
          //     所以底色单独放在最底层，绘制层放中间，点击层放最上且保持全透明。
          Stack({ alignContent: Alignment.TopStart }) {
            // ① 底层：选中列高亮带。brand_light 正是"选中底"的用途（不当图形填充用，
            //    这里只托底、不承载数据，对比度门槛不适用）
            Row() {
              ForEach(this.trendPoints(), (p: TermGpa, idx: number) => {
                Column()
                  .layoutWeight(1)
                  .height('100%')
                  .borderRadius(8)
                  .backgroundColor(this.trendSelIndex() === idx
                    ? $r('app.color.brand_light') : Color.Transparent)
              }, (p: TermGpa, idx: number) => `sb_${this.trendMetric}_${p.termLabel}_${idx}_${this.trendSelIndex() === idx ? 's' : 'n'}`)
            }
            .width('100%')
            .height('100%')
            .hitTestBehavior(HitTestMode.None)
            .accessibilityLevel('no')

            // ② 中层：数值行 + 绘图区 + 学期行
            Column() {
            // ── 数值行：每个学期一个值，与下面的柱/点逐列对齐 ──
            // ⚠ 选中态必须进 `ForEach` 的 key：ArkUI 对已存在的 key **复用节点、不重跑生成器**，
            //   而强调色 / 字重是写在生成器里的表达式 —— key 不含选中态时，点一下只会刷新
            //   底部详情行，上面的数字与学期标签纹丝不动（正是"点了数字不刷新"的根因）。
            //   于是把 `s`/`n` 编进 key：只有被选中与取消选中的那两列会重建，其余列复用。
            // 点数多时逐档缩小字号（9 → 8），否则 8 个学期挤在 260vp 里会被省略号吃掉一半
            Row() {
              ForEach(this.trendPoints(), (p: TermGpa, idx: number) => {
                Text(this.trendValueText(p.gpa))
                  .fontSize(this.trendValueFont())
                  // 选中列强制走强调样式：低于均值的学期本来是灰字，选中后必须立刻"亮起来"，
                  // 否则点了一根矮柱，上面那行数值看起来没任何反应
                  .fontWeight(p.gpa >= this.trendAvg() || this.trendSelIndex() === idx
                    ? (this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                    : FontWeight.Normal)
                  // 低于均值的数值原来走 text_tertiary（3.12:1）——数字是主体信息，
                  // 不是脚注；抬到 text_secondary（4.75:1）后仍比 brand 那档轻，层级没丢。
                  .fontColor(p.gpa >= this.trendAvg() || this.trendSelIndex() === idx
                    ? $r('app.color.brand') : $r('app.color.text_secondary'))
                  .maxLines(1)
                  .layoutWeight(1)
                  .textAlign(TextAlign.Center)
              }, (p: TermGpa, idx: number) => `tv_${this.trendMetric}_${p.termLabel}_${idx}_${this.trendSelIndex() === idx ? 's' : 'n'}`)
            }
            .width('100%')
            .height(this.valueRowH())

            // ── 绘图区：网格线 / 均值虚线 / 柱或折线，全部落在同一套坐标系上 ──
            // ⚠ 这四层的纵坐标都只能从 plotTop() 派生。改前柱高按 plotHeight 满铺、
            //   折线在 viewPort 里另留 6 单位、刻度列写死 18 —— 同一个数在图上和轴上差 5~9vp。
            Stack({ alignContent: Alignment.TopStart }) {
              // ① 水平网格：上界 / 中值 / 基线。有网格才读得出"这根柱子大概多少分"，
              //    只有三条线的成本很低，却把图表从"看高低"变成"看数值"。
              this.trendGuides()

              // ② 柱状（折线形态由下面的画布负责，这里不排任何节点）
              if (this.trendStyle !== 'line') {
                // 柱底靠 padding bottom = plotPad 压到基线上，柱高按 plotInnerH 归一，
                // 柱顶与 plotTop(值) 精确重合；宽度给上限，超宽窗口下不会变成四块大板。
                Row() {
                  ForEach(this.trendPoints(), (p: TermGpa, idx: number) => {
                    Column() {
                      Column()
                        .width(`${this.barWidthPct()}%`)
                        .constraintSize({ maxWidth: this.barMaxW() })
                        .height(this.trendBarHeight(p.gpa))
                        // ⚠ 填充色不能用 brand_light：它的定位是"极浅底"（胶囊底、选中底），
                        //   当图形元素太淡 —— 白卡上对比度只有 1.18、深色 1.21，远低于
                        //   非文本图形的 3:1，低于均值的柱子会像"没数据"。
                        //   brand（南医蓝 #0A66C2）适合当**文字**色（6.79），当柱子则偏暗发闷，
                        //   所以图形统一走 chart_line / chart_dim 这一对数据色：
                        //   浅色 4.12 / 3.42，深色 8.75 / 3.98，且两者 ΔE 27.6 —— "高/低"两档
                        //   既过门槛又能一眼分开。
                        .backgroundColor(p.gpa >= this.trendAvg()
                          ? $r('app.color.chart_line') : $r('app.color.chart_dim'))
                        .borderRadius({ topLeft: 6, topRight: 6 })
                        // 当前学期：靠描边标出来。柱状图没有"圆点放大"这种手段，
                        // 只靠学期行的字重，图上看不出哪根柱子是现在。
                        //
                        // ⚠ 描边色有两个坑，都踩过：
                        //   ① 原来写 brand，而"高于均值的柱"填充本身就是主题蓝 —— 同色描边
                        //      等于没画，当前学期若是高分学期（最常见）完全看不出锚点；
                        //   ② 改成"反色"（低柱用主题蓝）只有 2.01 对比度，仍不到 3:1。
                        //   统一 bg_card（白 / 卡片深色）：对新数据色 4.12→5.9、3.42→4.5，
                        //   四个组合全部过门槛。宽度 2 不改高度，plotTop 几何不受影响。
                        .border({
                          width: this.trendIsCurrent(p.termLabel) ? 2 : 0,
                          color: $r('app.color.bg_card')
                        })
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Center)
                    .justifyContent(FlexAlign.End)
                    .padding({ bottom: this.plotPad() })
                  }, (p: TermGpa, idx: number) => `${p.termLabel}_${p.gpa}_${idx}`)
                }
                .width('100%')
                .height(this.plotHeight())
                .alignItems(VerticalAlign.Bottom)
                .hitTestBehavior(HitTestMode.None)
              }

              // ③ 折线 / 面积 / 均值虚线：全部交给画布画。
              //   之所以连均值虚线一起搬进来：它原来是一根两点 Path，同样受「commands 单位是 px」
              //   的坑，在密度 ≠ 1 的屏上会短一截、与柱子对不上；画布内一条 setLineDash 就没有这个问题。
              this.trendLineCanvas()

              // ④ 折线圆点：按 **plotTop(gpa)** 逐点定位 —— 与折线用的是同一个函数，
              //   所以圆心必定落在曲线上（曲线过控制点端点，t=0/1 处即数据点原值）。
              //   ⚠ 不能用 justifyContent(Center)：那会把所有点摆成一条水平线。
              if (this.trendStyle === 'line') {
                Row() {
                  ForEach(this.trendPoints(), (p: TermGpa, idx: number) => {
                    Column() {
                      Row()
                        .width(this.dotD(p))
                        .height(this.dotD(p))
                        .borderRadius(this.dotD(p) / 2)
                        .backgroundColor($r('app.color.chart_line'))
                        // 每个点都套一圈卡片底色描边：曲线从圆点**背后**穿过而不穿透，
                        // 视觉上才是"线串着点"；当前学期再加粗到 2.5 + 放大 3vp 当锚点。
                        //
                        // ⚠ 描边色不能用 brand_light（"极浅底"，对填充 1.18 = 没画），
                        //   统一 bg_card（白 / 卡片深色），与柱状的当前学期描边同一套语言。
                        .border({
                          width: this.trendIsCurrent(p.termLabel) ? 2.5 : 2,
                          color: $r('app.color.bg_card')
                        })
                        .margin({ top: Math.max(0, this.plotTop(p.gpa) - this.dotD(p) / 2) })
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Center)
                    .justifyContent(FlexAlign.Start)
                  }, (p: TermGpa, idx: number) => `pt_${p.termLabel}_${p.gpa}_${idx}`)
                }
                .width('100%')
                .height(this.plotHeight())
                .alignItems(VerticalAlign.Top)
                .hitTestBehavior(HitTestMode.None)
              }
            }
            .width('100%')
            .height(this.plotHeight())
            // 量绘图区实宽：折线要在 vp 坐标里画，必须知道真实宽度（正文宽只是估算，
            // 大屏限宽 + 卡片内边距 + 刻度列叠起来能差十几 vp，够让线头离开圆点）。
            // 只在变化超过 0.5vp 时写 state，否则每次布局都触发一次整页重绘。
            .onAreaChange((_oldArea: Area, newArea: Area) => {
              const w: number = Number.parseFloat(`${newArea.width}`);
              if (w > 0 && Math.abs(w - this.plotW) > 0.5) {
                this.plotW = w;
              }
            })

            // ── 学期行：短标签 + 当前学期加粗 + 选中学期变主题色 ──
            Row() {
              ForEach(this.trendPoints(), (p: TermGpa, idx: number) => {
                Text(this.trendTermText(p.termLabel))
                  .fontSize(this.trendTickFont())
                  .fontWeight(this.trendIsCurrent(p.termLabel) || this.trendSelIndex() === idx
                    ? (this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                    : FontWeight.Normal)
                  // 学期标签是"这根柱/这个点属于哪学期"的唯一线索，8~9vp 下必须读得出；
                  // 非当前学期同样抬到 text_secondary，当前学期靠字重区分（不再靠更淡的颜色）。
                  .fontColor(this.trendSelIndex() === idx
                    ? $r('app.color.brand')
                    : (this.trendIsCurrent(p.termLabel)
                      ? $r('app.color.text_primary') : $r('app.color.text_secondary')))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                  .textAlign(TextAlign.Center)
              }, (p: TermGpa, idx: number) => `tl_${this.trendMetric}_${p.termLabel}_${idx}_${this.trendSelIndex() === idx ? 's' : 'n'}`)
            }
            .width('100%')
            .height(this.termRowH())
            .margin({ top: 2 })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            // ③ 顶层：整列点击层。
            //   命中区 = 列宽 ×（数值行 + 绘图区 + 学期行）全高；8 个学期时也有 27×190vp，
            //   比"只能点柱顶"可靠得多。背景保持完全透明，不遮挡任何图形。
            //   点击区只做命中，不做任何自己的绘制，所以 hitTest 必须是 Default（能接收）。
            Row() {
              ForEach(this.trendPoints(), (p: TermGpa, idx: number) => {
                Column()
                  .layoutWeight(1)
                  .height('100%')
                  .backgroundColor(Color.Transparent)
                  .onClick(() => { this.toggleTrendSel(p.termLabel); })
                  .accessibilityText(`${this.trendTermText(p.termLabel)} ${this.trendValueText(p.gpa)}`)
              }, (p: TermGpa, idx: number) => `hit_${this.trendMetric}_${p.termLabel}_${idx}`)
            }
            .width('100%')
            .height('100%')
            .alignItems(VerticalAlign.Top)
          }
          .layoutWeight(1)
          .height(this.valueRowH() + this.plotHeight() + this.termRowH() + 2)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .margin({ top: 8 })

        // 图例 / 选中详情共用一行：选中时把图例换成该学期详情，**高度不变**
        // （点击导致页面重排会在滚动中抖，而这里恒定两行）
        Row() {
          Text(this.trendSelIndex() >= 0
            ? this.trendSelText()
            : (this.trendStyle === 'line'
              ? T('虚线 = 学期均值，折线 = 逐学期走势')
              : T('深蓝柱 = 高于/等于均值，中蓝柱 = 低于均值')))
            .fontSize(10)
            .fontWeight(this.trendSelIndex() >= 0
              ? (this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              : FontWeight.Normal)
            .fontColor(this.trendSelIndex() >= 0
              ? $r('app.color.text_secondary')
              : GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .layoutWeight(1)
            .maxLines(2)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .margin({ top: 8 })

        Text(this.trendHint())
          .fontSize(10)
          .lineHeight(15)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .width('100%')
          .maxLines(2)
          .margin({ top: 4 })
      }
    }
    .width('100%')
    }
  }

  @Builder
  overallCard() {
    // MaterialCard 承载：原 18vp 内边距走 cardPadding、18vp 圆角走 cardRadius、14vp 上间距走 cardMargin
    MaterialCard({
      cardRadius: 18,
      cardPadding: this.cardPad(),
      // 实底卡片：本页是数据密集型页面，卡片颜色必须由主题决定，不能由沉浸材质
      // 对壁纸的低分辨率采样决定（否则壁纸里一段强色相过渡会变成卡片上一条脏横带）。
      cardBg: GlassMaterial.homeCardBgKeep($r('app.color.bg_card')),
      cardBgKeep: true,
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { top: this.gap() }
    }) {
    Column() {
      Row() {
        Text(T('总体成绩'))
          .fontSize(16)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
          // 标题吃权重：右侧「其他成绩已隐藏 · 恢复」+「教务未提供」+「共 N 门」三枚胶囊
          // 在大字号/多语言下会把 4 字标题挤到看不见，也让最右的胶囊溢出卡片
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        // 学业总评成绩被隐藏时的常驻恢复入口（卡片隐藏后唯一的找回途径）
        if (!this.showOverallScore) {
          Text(T('其他成绩已隐藏 · 恢复'))
            .fontSize(11)
            .fontColor($r('app.color.brand'))
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .maxLines(1)
            .border({ width: 1, color: $r('app.color.brand') })
            .borderRadius(10)
            .margin({ right: 8 })
            .onClick(() => {
              this.showOverallScore = true;
              DataStore.put(DataStore.KEY_SHOW_OVERALL_SCORE, '1');
            })
        }
        // 教务未提供总体统计时给出说明，数值一律显示占位符，不编造
        if (this.overallStats === null) {
          Text(T('教务未提供'))
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .border({ width: 1, color: $r('app.color.divider') })
            .borderRadius(8)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .margin({ right: 6 })
        }
        Text(this.overallStats !== null && this.overallStats.courseCount > 0
          ? T('共 {0} 门', this.overallStats.courseCount) : T('暂无统计'))
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
      }
      .width('100%')
      .margin({ bottom: 12 })

      this.statGridPrimary()

      // 「已获」与「修读」不相等 = 有挂科未拿到学分，必须解释清楚差额，
      // 否则用户会以为两个数字打架（改前只有「已修学分」一格，取的是修读总学分，
      // 挂科那几门的学分明明没拿到却算进了已修）。
      if (this.lostCredits() > 0) {
        Text(T('修读 {0} 学分中，有 {1} 学分因未通过尚未获得',
          this.attemptedCreditsText(), this.lostCredits().toFixed(1)))
          .fontSize(10)
          .lineHeight(16)
          .fontColor($r('app.color.accent_orange'))
          .width('100%')
          .margin({ top: 8 })
      }

      // 分组分隔线：主指标（绩点/学分/门数）与次级指标（必修 GPA/任选学分/通过率）
      // 是两个层次，不加分隔时六格看起来一样重，读起来没有主次。
      Divider()
        .color($r('app.color.divider'))
        .margin({ top: 12, bottom: 10 })

      // 第二组：官方体检单直出的必修 GPA / 任选学分，加上由成绩明细现算的通过率与加权均分。
      // 四项都可能是 --（教务未提供），此时不给数字也不给估算值。
      this.statGridSecondary()

      // 排名单独一行：不是所有学校都公布排名，缺数据时整行不占位（不留一行 --）
      if (this.rankText().length > 0) {
        Row() {
          Text(T('班级排名'))
            .fontSize(11)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .maxLines(1)
          Blank()
          Text(this.rankText())
            .fontSize(12)
            .fontWeight(this.fwMode === 'follow'
              ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 12 })
      }
    }
    .width('100%')
    }
  }

  /** 班级排名文案：「8 / 42」；无排名数据返回 ''（调用方据此整行隐藏） */
  private rankText(): string {
    const r: AcademicReport = this.report;
    if (r.rank > 0 && r.classSize > 0) {
      return `${r.rank} / ${r.classSize}`;
    }
    if (r.rank > 0) {
      return `${r.rank}`;
    }
    return '';
  }

  /**
   * 主指标四格（累计绩点 / 已获学分 / 修读学分 / 总课程）。
   *
   * 窄屏排 2×2、宽屏排 1×4 —— 这是这张卡最实际的可读性改动：
   * 360vp 手机上卡片内宽约 288，四格各 72vp，`20vp` 字号下 `86.74` 恰好占满，
   * 再加上「已获学分」这类 4 字标签换行，四格高低立刻参差；两列后每格 144vp，一目了然。
   * 断点用 420（而不是 600）：400vp 级窄直板依然挤，420 以上四格才真放得下。
   */
  private statTwoCol(): boolean {
    return this.uiWinW > 0 && this.uiWinW < 420;
  }

  @Builder
  statGridPrimary() {
    if (this.statTwoCol()) {
      Row() {
        StatCell({
          value: SensitiveText.masked(this.gpaText(), this.privacyRev),
          label: T('累计绩点')
        })
        StatCell({
          value: SensitiveText.masked(this.creditsText(), this.privacyRev),
          label: T('已获学分')
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      Row() {
        StatCell({
          value: SensitiveText.masked(this.attemptedCreditsText(), this.privacyRev),
          label: T('修读学分')
        })
        StatCell({
          value: this.courseCountText(),
          label: T('总课程')
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .margin({ top: this.gap() })
    } else {
      Row() {
        StatCell({
          value: SensitiveText.masked(this.gpaText(), this.privacyRev),
          label: T('累计绩点')
        })
        StatCell({
          value: SensitiveText.masked(this.creditsText(), this.privacyRev),
          label: T('已获学分')
        })
        StatCell({
          value: SensitiveText.masked(this.attemptedCreditsText(), this.privacyRev),
          label: T('修读学分')
        })
        StatCell({
          value: this.courseCountText(),
          label: T('总课程')
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
    }
  }

  /** 次指标四格（必修 GPA / 加权均分 / 通过率 / 任选学分），断点与主指标一致 */
  @Builder
  statGridSecondary() {
    if (this.statTwoCol()) {
      Row() {
        StatCell({
          value: SensitiveText.masked(this.requiredGpaText(), this.privacyRev),
          label: T('必修GPA')
        })
        StatCell({
          value: SensitiveText.masked(this.avgScoreText(), this.privacyRev),
          label: T('加权均分')
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      Row() {
        StatCell({
          value: SensitiveText.masked(this.passRateText(), this.privacyRev),
          label: T('通过率')
        })
        StatCell({
          value: SensitiveText.masked(this.electiveCreditText(), this.privacyRev),
          label: T('任选学分')
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .margin({ top: this.gap() })
    } else {
      Row() {
        StatCell({
          value: SensitiveText.masked(this.requiredGpaText(), this.privacyRev),
          label: T('必修GPA')
        })
        StatCell({
          value: SensitiveText.masked(this.avgScoreText(), this.privacyRev),
          label: T('加权均分')
        })
        StatCell({
          value: SensitiveText.masked(this.passRateText(), this.privacyRev),
          label: T('通过率')
        })
        StatCell({
          value: SensitiveText.masked(this.electiveCreditText(), this.privacyRev),
          label: T('任选学分')
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
    }
  }

  /** 其他成绩卡片：四六级 / 计算机等级 / 普通话水平测试（原「学业总评成绩」卡，
   *  总评数值已上移至顶部 GPA 卡可切换展示，此卡只保留等级考试类结果） */
  @Builder
  overallScoreCard() {
    // MaterialCard 承载：原 18vp 内边距走 cardPadding、18vp 圆角走 cardRadius、14vp 上间距走 cardMargin
    MaterialCard({
      cardRadius: 18,
      cardPadding: this.cardPad(),
      // 实底卡片：本页是数据密集型页面，卡片颜色必须由主题决定，不能由沉浸材质
      // 对壁纸的低分辨率采样决定（否则壁纸里一段强色相过渡会变成卡片上一条脏横带）。
      cardBg: GlassMaterial.homeCardBgKeep($r('app.color.bg_card')),
      cardBgKeep: true,
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { top: this.gap() }
    }) {
    Column() {
      Row() {
        Text(T('其他成绩'))
          .fontSize(16)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
        Blank()
        // 隐藏按钮：点击后卡片整体隐藏，改由上方「总体成绩」卡内的常驻恢复入口重新显示
        Text(T('隐藏'))
          .fontSize(12)
          .fontColor($r('app.color.brand'))
          .onClick(() => {
            this.showOverallScore = false;
            DataStore.put(DataStore.KEY_SHOW_OVERALL_SCORE, '0');
          })
      }
      .width('100%')
      .margin({ bottom: 12 })

      if (this.otherExamItems().length > 0) {
          Row() {
            Text(T('等级考试'))
              .fontSize(11)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          }
          .width('100%')
          .margin({ top: this.gap(), bottom: 4 })

          ForEach(this.otherExamItems(), (it: LevelExamItem) => {
            Row() {
              Column() {
                Text(it.name.length > 0 ? it.name : T('等级考试'))
                  .fontSize(13)
                  .fontColor($r('app.color.text_primary'))
                if (it.examTime.length > 0) {
                  Text(it.examTime.length >= 10 ? it.examTime.substring(0, 10) : it.examTime)
                    .fontSize(10)
                    .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                    .margin({ top: 2 })
                }
                // 证书编号（zsbh）：仅计算机等级有，CET 教务不返回，此时不占位
                if (it.certNo.length > 0) {
                  Text(`${T('证书编号')} ${it.certNo}`)
                    .fontSize(10)
                    .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .margin({ top: 2 })
                }
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              Text(this.levelExamScoreText(it))
                .fontSize(14)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor(this.levelExamPassedColor(it))
                .margin({ left: 10 })
            }
            .width('100%')
            .padding({ top: 6, bottom: 6 })
          }, (it: LevelExamItem) => it.id.length > 0 ? it.id : `${it.name}-${it.examTime}`)

        Text(T('数据来源：教务系统「等级考试」报名成绩（四六级 / 计算机等级 / 普通话水平测试）'))
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .width('100%')
          .margin({ top: 12 })
      } else {
        // 无数据：提示
        Text(T('暂无四六级 / 计算机等级 / 普通话水平测试成绩记录'))
          .fontSize(12)
          .lineHeight(20)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .width('100%')
      }
    }
    .width('100%')
    }
  }

  /**
   * 成绩分布（优 ≥90 / 良 ≥80 / 中 ≥70 / 及 ≥60 / 不及格 <60）。
   *
   * 2.10.22 版式改造：
   *   · 旧版是「一条彩色分段条 + 五列图例」，图例里只有门数和百分比，**看不出每档的长度差**；
   *   · 新版改成五行横条：每行「档名（含分数区间） + 门数 + 占比 + 长度条」，
   *     行高一致、左对齐，五档直接纵向比长短，一眼即知分布形状；
   *   · 底色条用 divider（无数据时为 0 长），实色条用档位色，宽度按「占最大档的比例」
   *     归一 —— 若按占总数的比例，某档只有 2/48 时几乎看不见。
   */
  @Builder
  distributionSection() {
    MaterialCard({
      cardRadius: 18,
      cardPadding: this.cardPad(),
      // 实底卡片：本页是数据密集型页面，卡片颜色必须由主题决定，不能由沉浸材质
      // 对壁纸的低分辨率采样决定（否则壁纸里一段强色相过渡会变成卡片上一条脏横带）。
      cardBg: GlassMaterial.homeCardBgKeep($r('app.color.bg_card')),
      cardBgKeep: true,
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: this.wide() ? { top: 0 } : { top: this.gap() },
      cardFillParent: this.wide(),
      cardAlignItems: this.wide() ? ItemAlign.Start : ItemAlign.Center
    }) {
    Column() {
      Row() {
        Text(T('成绩分布'))
          .fontSize(16)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.overallStats === null) {
          Text(T('教务未提供'))
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .border({ width: 1, color: $r('app.color.divider') })
            .borderRadius(8)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .margin({ right: 6 })
        }
        // 分母写清楚：五档加起来是「有百分制分数的课程」，不含等级制与未出分
        Text(this.scoredCourseCount() > 0
          ? T('共 {0} 门有分数', this.scoredCourseCount()) : T('暂无统计'))
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .maxLines(1)
      }
      .width('100%')
      .margin({ bottom: this.gap() })

      if (this.scoredCourseCount() === 0) {
        Column() {
          Text(T('教务暂未提供百分制成绩，分布图无法绘制'))
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(2)
            .textAlign(TextAlign.Center)
          Text(T('等级制课程（优秀/合格等）与未出分课程不计入分布'))
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .maxLines(2)
            .textAlign(TextAlign.Center)
            .margin({ top: 4 })
        }
        .width('100%')
        .padding({ top: 12, bottom: 12 })
      } else {
        this.distRow(0)
        this.distRow(1)
        this.distRow(2)
        this.distRow(3)
        this.distRow(4)

        Text(T('等级制课程（优秀/合格等）与未出分课程不计入分布'))
          .fontSize(10)
          .lineHeight(15)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .width('100%')
          .maxLines(2)
          .margin({ top: 10 })
      }
    }
    .width('100%')
    }
  }

  /** 某档门数占「最大档」的比例（0-100）：条长按最大档归一，小的档才不会看不见 */
  private distRowWidth(band: number): number {
    let max: number = 0;
    for (let i: number = 0; i < 5; i++) {
      const c: number = this.distCount(i);
      if (c > max) {
        max = c;
      }
    }
    if (max <= 0) {
      return 0;
    }
    const v: number = (this.distCount(band) / max) * 100;
    return v < 2 ? (this.distCount(band) > 0 ? 2 : 0) : v;
  }

  /** 档位名（before 内联，@Builder 值参数不响应状态变化的坑见 sectionLabelBar 注释） */
  private distLabel(band: number): string {
    if (band === 0) {
      return T('优');
    }
    if (band === 1) {
      return T('良');
    }
    if (band === 2) {
      return T('中');
    }
    if (band === 3) {
      return T('及格');
    }
    return T('不及格');
  }

  /** 档位分数区间文案 */
  private distRange(band: number): string {
    if (band === 0) {
      return '90-100';
    }
    if (band === 1) {
      return '80-89';
    }
    if (band === 2) {
      return '70-79';
    }
    if (band === 3) {
      return '60-69';
    }
    return '<60';
  }

  /** 档位色（与页面其它图表共用同一套语义：优→主题/良→蓝/中→橙/及格→紫/不及格→红） */
  private distColor(band: number): ResourceColor {
    if (band === 0) {
      return $r('app.color.brand');
    }
    if (band === 1) {
      return $r('app.color.accent_blue');
    }
    if (band === 2) {
      return $r('app.color.accent_orange');
    }
    if (band === 3) {
      return $r('app.color.accent_purple');
    }
    return $r('app.color.state_danger');
  }

  /**
   * 档名列宽（vp）：按当前语言五档里**最长**的那个实测宽 + 一点余量。
   *
   * 中文「不及格」只占 36vp，德文 `Nicht bestanden` 要 96vp —— 差 2.7 倍。
   * 写死任何一个值都必然在某种语言下裁字，所以按语言算。
   * 上限 118：再长说明语言本身就长（德语长词），此时让它在左列内省略，
   * 也比把长条和右侧数字挤成一条缝好 —— 下方还有完整的分数区间兜底识别。
   */
  private distLabelColW(): number {
    const fs: number = 12;
    let w: number = 0;
    for (let b: number = 0; b < 5; b++) {
      const need: number = I18n.estimateW(this.distLabel(b), fs);
      if (need > w) {
        w = need;
      }
    }
    // 再和分数区间「90-100」比一比：短档名（优/中/可）时区间反而更宽
    const rangeW: number = I18n.estimateW('90-100', 9);
    if (rangeW > w) {
      w = rangeW;
    }
    const out: number = Math.ceil(w) + 6;
    if (out < 50) {
      return 50;
    }
    return out > 118 ? 118 : out;
  }

  /**
   * 分布单行：档名 + 区间 + 长条 + 门数/占比。
   *
   * 版式约束（手机 360vp 卡片内宽约 292）：
   *   左侧「档名 + 区间」按语言实测宽，长条 layoutWeight(1)，右侧「N · xx%」固定 56 右对齐。
   *   三块都用定宽或定权，中间的长条负责吃掉剩余空间 —— 这样在任何宽度下都不会溢出，
   *   也不会因为某个长文本把数字挤掉（行内 Text 的 flexShrink 默认是 0）。
   *
   * ⚠ 左列宽度不能写死。原先固定 50（按「不及格」3 字 ≈36vp 留了余量），
   *   但五档名是逐语言翻译的：德文 `Nicht bestanden` 需 96vp、意/葡 `Non superato`
   *   需 76vp、西语 `No superado` 需 69vp、法文 `Non validé` 需 63vp ——
   *   全都超过 50，被 `maxLines(1)` 裁成 `Nicht best…`，「哪一档」直接读不出来，
   *   而下面那行分数区间还完整显示着，反而更让人困惑。改成按当前语言实测取宽。
   */
  @Builder
  distRow(band: number) {
    Row() {
      Column() {
        Text(this.distLabel(band))
          .fontSize(12)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
        Text(this.distRange(band))
          .fontSize(9)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .maxLines(1)
          .margin({ top: 1 })
      }
      .width(this.distLabelColW())
      .alignItems(HorizontalAlign.Start)

      // 长条：底条（bg_chip）+ 实色条（宽度按最大档归一）
      Stack({ alignContent: Alignment.Start }) {
        Row()
          .width('100%')
          .height(10)
          .borderRadius(5)
          .backgroundColor($r('app.color.bg_chip'))
        Row()
          .width(`${this.distRowWidth(band)}%`)
          .height(10)
          .borderRadius(5)
          .backgroundColor(this.distColor(band))
      }
      .layoutWeight(1)
      .height(10)
      .margin({ left: 4, right: 4 })

      Row() {
        Text(`${this.distCount(band)}`)
          .fontSize(12)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor(this.distCount(band) > 0 ? $r('app.color.text_primary') : $r('app.color.text_tertiary'))
          .maxLines(1)
        Text(this.distTotal() > 0 ? ` · ${this.distPercent(band).toFixed(0)}%` : '')
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .maxLines(1)
      }
      .width(56)
      .justifyContent(FlexAlign.End)
      .alignItems(VerticalAlign.Center)

      // 五档行点击能展开该档课程，但此前与静态行完全一样 —— 补一个与「学分结构」同款的箭头。
      // 箭头不吃手势（hitTestBehavior 在组件内已设 None），点它等同点整行。
      ChevronRight({ iconSize: 14 })
        .margin({ left: 6 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 7, bottom: 7 })
    .onClick((): void => {
      this.openListSheet(T('{0}等课程（{1} 门）', this.distLabel(band), this.distCount(band)),
        this.bandCourses(band), this.emptyListHint());
    })
  }

  /** 弹层空态说明（多处共用，统一走词条，避免外文界面里蹦出中文） */
  private emptyListHint(): string {
    return this.overallCourses.length === 0 ? T('教务暂未提供课程修读数据，暂无课程清单可展示。') : '';
  }

  /** 课程明细（成绩/学分/绩点），默认显示前 8 条 */
  @Builder
  courseDetailSection() {
    // MaterialCard 承载：原 18vp 内边距走 cardPadding、18vp 圆角走 cardRadius、14vp 上间距走 cardMargin
    MaterialCard({
      cardRadius: 18,
      cardPadding: this.cardPad(),
      // 实底卡片：本页是数据密集型页面，卡片颜色必须由主题决定，不能由沉浸材质
      // 对壁纸的低分辨率采样决定（否则壁纸里一段强色相过渡会变成卡片上一条脏横带）。
      cardBg: GlassMaterial.homeCardBgKeep($r('app.color.bg_card')),
      cardBgKeep: true,
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: this.cardWide() ? { top: 0 } : { top: this.gap() },
      cardFillParent: this.cardWide(),
      cardAlignItems: this.cardWide() ? ItemAlign.Start : ItemAlign.Center
    }) {
    Column() {
      Row() {
        Text(T('课程明细'))
          .fontSize(16)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
        Blank()
        // 教务未提供课程修读数据时给出说明，不再用示例课程填充
        if (this.overallCourses.length === 0) {
          Text(T('教务未提供'))
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .border({ width: 1, color: $r('app.color.divider') })
            .borderRadius(8)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .margin({ right: 6 })
        }
        Text(this.uniqueOverallCourses().length > 0
          ? T('共 {0} 门 · {1} 个学期', this.uniqueOverallCourses().length, this.detailTermCount())
          : T('暂无课程数据'))
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
      }
      .width('100%')
      .margin({ bottom: 10 })

      if (this.overallCourses.length === 0) {
        // 空态：明示原因与下一步，避免空白卡片让人误以为加载失败。
        // ⚠ 离线时不能说「下拉刷新」—— 刷新必然失败，等于教用户做无用功；
        //   提示的"出现时机"与"可行性"必须一致。
        Column() {
          Text(this.netOnline ? T('教务暂未提供课程修读数据') : T('离线 · 本机还没有同步过成绩'))
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
          Text(this.netOnline ? T('下拉刷新可重新拉取成绩') : T('联网后会自动同步'))
            .fontSize(11)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .margin({ top: 4 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({ top: 18, bottom: 18 })
      }

      ForEach(this.detailList(), (item: ScoreItem) => {
          Row() {
            Column() {
              Text(item.courseName)
                .fontSize(13)
                .fontColor($r('app.color.text_primary'))
                .width('100%')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(`${this.termLabelOf(item.termId)}${item.kclbmc.length > 0 ? ` · ${item.kclbmc}` : (item.courseType.length > 0 ? ` · ${item.courseType}` : '')}`)
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                .width('100%')
                .margin({ top: 2 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            // 学分与绩点：窄屏只保留学分（一行里课名 + 学分 + 绩点 + 分数 四段，
            // 360vp 下课名只剩 90 出头，全被省略号吃掉）。绩点在「成绩查询」页里还有完整列表。
            Text(item.credit > 0 ? `${item.credit} ${T('学分')}` : '')
              .fontSize(11)
              .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
              .maxLines(1)
              .margin({ right: 10 })
            if (!this.statTwoCol()) {
              Text(item.gradePoint > 0 ? `${T('绩点')} ${item.gradePoint}` : '')
                .fontSize(11)
                .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
                .maxLines(1)
                .margin({ right: 10 })
            }
            Text(item.scoreText)
              .fontSize(14)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
              .fontColor(this.scoreTone(item.scoreText))
              .maxLines(1)
              .constraintSize({ minWidth: 34 })
              .textAlign(TextAlign.End)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .padding({ top: 7, bottom: 7 })
          // 展开/收起：新增行淡入下移、移除行淡出上收（配合点击处 animateTo）
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.translate({ y: 6 }))
            .animation({ duration: 260, curve: Curve.Friction }))
        }, (item: ScoreItem) => `${item.courseName}-${item.termId}`)

        if (this.overallCourses.length > 8) {
          // 展开/收起是纯文字链（原本就没有胶囊底），保持原写法不改为材质按钮
          Text(this.detailExpanded ? T('收起') : T('展开全部 {0} 门', this.overallCourses.length))
            .fontSize(12)
            .fontColor(this.themeTextColor())
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 10 })
            .onClick(() => {
              // 显式动画包裹状态切换：新增/收起的课程行按 .transition 播放淡入淡出，
              // 卡片高度变化也随动画平滑过渡（参照 WallpaperPage 数据增删同款模式）
              this.getUIContext().animateTo({ duration: 260, curve: Curve.Friction }, () => {
                this.detailExpanded = !this.detailExpanded;
              });
            })
        }
    }
    .width('100%')
    }
  }

  /** 累计绩点展示文本：教务未提供统计时显示占位符，不回落假数据 */
  private gpaText(): string {
    const s: OverallGradeStats | null = this.overallStats;
    if (s === null || s.gpa.length === 0) {
      return NO_DATA;
    }
    return s.gpa;
  }

  /** 已修学分展示文本 */
  private creditsText(): string {
    const s: OverallGradeStats | null = this.overallStats;
    if (s === null || s.credits.length === 0) {
      return NO_DATA;
    }
    return s.credits;
  }

  /** 修读总学分（含挂科未获得的部分）展示文本 */
  private attemptedCreditsText(): string {
    const s: OverallGradeStats | null = this.overallStats;
    if (s === null || s.attemptedCredits === undefined || s.attemptedCredits.length === 0) {
      return NO_DATA;
    }
    return s.attemptedCredits;
  }

  /** 因未通过而未获得的学分（修读 − 已获）；负数或缺失按 0 处理（不显示负差额） */
  private lostCredits(): number {
    const s: OverallGradeStats | null = this.overallStats;
    if (s === null || s.attemptedCredits === undefined) {
      return 0;
    }
    const a: number = Number(s.attemptedCredits);
    const e: number = Number(s.credits);
    if (isNaN(a) || isNaN(e)) {
      return 0;
    }
    const d: number = Math.round((a - e) * 10) / 10;
    return d > 0 ? d : 0;
  }

  /** 总课程数展示文本 */
  private courseCountText(): string {
    const s: OverallGradeStats | null = this.overallStats;
    if (s === null || s.courseCount <= 0) {
      return NO_DATA;
    }
    return `${s.courseCount}`;
  }

  /**
   * 成绩指标（通过率 / 必修 GPA / 任选学分 / 核心课门数 / 加权均分）。
   *
   * ⚠ 必须缓存，不能"现算更稳"。这个函数在 build 里被 6 个 Text 的参数各调一次
   * （必修 GPA、任选学分、通过率、核心课门数、加权均分、导出卡），而
   * `ScoreMetricsCalc.of` 是「遍历全部课程 + 每门两次正则（去空格 / 提数字）」——
   * 200 门课就是 6×200 次正则，且滚动中每帧都跑。改前每次进页面、每次滑动都在重复算同一份。
   *
   * memo 用引用比较是安全的：`overallCourses` / `overallStats` 只整体替换、从不原地改
   * （已核对全文件只有 fillFromCache 与 p4 两处赋值），所以引用变了内容必变。
   */
  private metricsNow(): ScoreMetrics {
    if (this.memoMetricsOut !== null
      && this.memoMetricsSrc === this.overallCourses
      && this.memoMetricsStats === this.overallStats) {
      return this.memoMetricsOut;
    }
    const out: ScoreMetrics = ScoreMetricsCalc.of(this.overallCourses, this.overallStats);
    this.memoMetricsSrc = this.overallCourses;
    this.memoMetricsStats = this.overallStats;
    this.memoMetricsOut = out;
    return out;
  }

  private memoMetricsSrc: ScoreItem[] | null = null;
  private memoMetricsStats: OverallGradeStats | null = null;
  private memoMetricsOut: ScoreMetrics | null = null;

  /** 必修 GPA 展示文本（官方体检单直出，缺失显示 --，绝不回退估算） */
  private requiredGpaText(): string {
    return ScoreMetricsCalc.numText(this.metricsNow().requiredGpa, 2);
  }

  /** 已获任选课学分展示文本 */
  private electiveCreditText(): string {
    return ScoreMetricsCalc.numText(this.metricsNow().electiveCredit, 1);
  }

  /** 通过率展示文本（'92.3%' / '--'） */
  private passRateText(): string {
    return ScoreMetricsCalc.passRateText(this.metricsNow());
  }

  // 备注：旧的 `trendMax()`（GPA 写死 4.5 / 总评 100）已删除。
  // 现在的纵轴改为按当前数据动态取区间（`axisMin()` / `axisMax()`），
  // 因为固定上限会让 93 分与 96 分只差 2vp，走势看起来是平的。

  /** 明细展示列表（默认前 8 条） */
  // 明细列表缓存（2.5.5）：原本每次 build 都 slice(0,8) 生成新数组，
  // 新引用会让 ForEach 整段 diff 重跑（展开状态每帧都在被问）。
  private memoDetailSrc: ScoreItem[] | null = null;
  private memoDetailExpanded: boolean = false;
  private memoDetailOut: ScoreItem[] = [];

  private detailList(): ScoreItem[] {
    // 源必须是归并后的列表：否则「共 23 门」下面却出现「医用高等数学」和
    // 「医用高等数学（补考）」两行，看起来像重复渲染的 bug。
    const src: ScoreItem[] = this.uniqueOverallCourses();
    // 展开时直接返回源数组，避免无意义的拷贝
    if (this.detailExpanded) {
      return src;
    }
    if (this.memoDetailSrc === src && this.memoDetailExpanded === this.detailExpanded) {
      return this.memoDetailOut;
    }
    const out: ScoreItem[] = src.slice(0, 8);
    this.memoDetailSrc = src;
    this.memoDetailExpanded = this.detailExpanded;
    this.memoDetailOut = out;
    return out;
  }

  /** 明细覆盖的学期数（证明"全部学期"） */
  private detailTermCount(): number {
    const ids: string[] = [];
    const src: ScoreItem[] = this.overallCourses;
    for (const c of src) {
      if (c.termId.length > 0 && ids.indexOf(c.termId) < 0) {
        ids.push(c.termId);
      }
    }
    return ids.length;
  }

  /** 学期 id → 学期名称（如 2024-2025-1 → 2024-2025学年 第一学期） */
  private termLabelOf(termId: string): string {
    if (termId.length === 0) {
      return T('学期未知');
    }
    if (this.termLabels.length === 0) {
      const terms: TermInfo[] = JwApi.buildLocalTerms();
      for (const t of terms) {
        this.termLabels.push(t);
      }
    }
    for (const t of this.termLabels) {
      if (t.id === termId) {
        return t.label;
      }
    }
    return termId;
  }

  /** 分布门数（0=优 1=良 2=中 3=及 4=不及格）；教务未提供统计时全部归零 */
  private distCount(index: number): number {
    const s: OverallGradeStats | null = this.overallStats;
    if (s === null || s === undefined) {
      return 0;
    }
    // ⚠ 必须逐档兜底：`failBand` 是 2.10.21 新增字段，而 overallStats 是从磁盘缓存
    //   （overallStats 的 JSON）反序列化出来的 —— 老版本写下的缓存里根本没有这个键，
    //   直接 return s.failBand 会得到 undefined，模板里 `${count}` 就渲染成 "undefined"。
    //   同理任何一档缺失都按 0 处理，绝不让 undefined 漏到 UI。
    if (index === 0) {
      return AcademicPage.numOr0(s.excellent);
    }
    if (index === 1) {
      return AcademicPage.numOr0(s.good);
    }
    if (index === 2) {
      return AcademicPage.numOr0(s.medium);
    }
    if (index === 3) {
      return AcademicPage.numOr0(s.pass);
    }
    return AcademicPage.numOr0(s.failBand);
  }

  /** 计数兜底：undefined / null / NaN / 负数 一律按 0（旧缓存缺字段的通用防线） */
  private static numOr0(v: number | undefined | null): number {
    if (v === undefined || v === null) {
      return 0;
    }
    const n: number = Number(v);
    if (isNaN(n) || n < 0) {
      return 0;
    }
    return n;
  }

  /** 成绩文本 → 颜色（≥90 品牌色 / ≥80 蓝 / ≥70 橙 / 其它 紫） */
  private scoreTone(text: string): ResourceColor {
    let digits: string = '';
    for (let i: number = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      if (ch >= '0' && ch <= '9') {
        digits += ch;
      }
    }
    const n: number = digits.length > 0 ? Number(digits) : -1;
    if (n >= 90) {
      return $r('app.color.brand');
    }
    if (n >= 80) {
      return $r('app.color.accent_blue');
    }
    if (n >= 70) {
      return $r('app.color.accent_orange');
    }
    if (n >= 60) {
      return $r('app.color.accent_purple');
    }
    return GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'));
  }

  private percent(earned: number, required: number): number {
    if (required <= 0) {
      return 0;
    }
    const p: number = Math.round(earned / required * 100);
    return p > 100 ? 100 : p;
  }

  // ═══════════════ 学分完成度（新增：把「进度」讲清楚，而不是只给四个门数）═══════════════

  /**
   * 应修总学分：优先取培养方案各类别应修之和（jdkcxf 真实值），
   * 取不到则用学业报告的 categories 兜底。都取不到返回 0（UI 不画进度环，只显示已修）。
   *
   * 为什么不能拿一个写死的数字：不同专业/年级培养方案差异很大，
   * 编一个 180 会让每个用户的「完成率」都是错的，这比不显示更糟。
   */
  private requiredCredits(): number {
    let sum: number = 0;
    const p: PlanProgress | null = this.planProgress;
    if (p !== null && p.available) {
      for (const c of p.categories) {
        if (c.required > 0) {
          sum += c.required;
        }
      }
    }
    if (sum > 0) {
      return Math.round(sum * 10) / 10;
    }
    for (const c of this.report.categories) {
      if (c.required > 0) {
        sum += c.required;
      }
    }
    return Math.round(sum * 10) / 10;
  }

  /**
   * 已获学分：优先官方体检单/索引页直出（credits，只算通过课程），
   * 缺失时按成绩明细累加**已通过**课程。
   *
   * ⚠ 绝不能退回落 `attemptedCredits`（修读总学分）：那是含挂科的口径，
   *   用它算完成率会把没拿到的学分算成已修，直接虚高。
   */
  private earnedCredits(): number {
    const s: OverallGradeStats | null = this.overallStats;
    // s.credits 同样来自磁盘反序列化，缺字段时是 undefined，先判存在再取 length
    if (s !== null && s !== undefined && s.credits !== undefined && s.credits !== null
      && s.credits.length > 0) {
      const v: number = Number(s.credits);
      if (!isNaN(v) && v > 0) {
        return Math.round(v * 10) / 10;
      }
    }
    let sum: number = 0;
    for (const c of this.uniqueOverallCourses()) {
      if (this.isScorePassed(c)) {
        sum += c.credit;
      }
    }
    return Math.round(sum * 10) / 10;
  }

  /** 学分完成率（0~100 整数）；应修未知返回 -1（调用方据此不画环） */
  private creditPercent(): number {
    const req: number = this.requiredCredits();
    if (req <= 0) {
      return -1;
    }
    const got: number = this.earnedCredits();
    const p: number = Math.round(got / req * 1000) / 10;
    return p > 100 ? 100 : (p < 0 ? 0 : p);
  }

  /**
   * 门数完成率（已修 / 计划总门数）。这是学业页最容易误解的一个数：
   * 「已修 22 门」看起来很少，但计划总门数 69 门、还剩 4 年在读，22/69 ≈ 32% 才是有意义的口径。
   */
  private coursePercent(): number {
    const total: number = this.planProgress !== null && this.planProgress.available
      ? this.planProgress.totalRequired : this.report.totalRequired;
    if (total <= 0) {
      return -1;
    }
    const p: number = Math.round(this.passedCountOf() / total * 1000) / 10;
    return p > 100 ? 100 : (p < 0 ? 0 : p);
  }

  /** 距毕业尚差学分（应修未知或已达标返回 -1） */
  private remainCredits(): number {
    const req: number = this.requiredCredits();
    if (req <= 0) {
      return -1;
    }
    const r: number = Math.round((req - this.earnedCredits()) * 10) / 10;
    return r < 0 ? 0 : r;
  }

  /** 加权平均分（百分制，学分加权；等级制课程不计入）。无百分制成绩返回 -1 */
  private avgScoreNow(): number {
    const m: ScoreMetrics = this.metricsNow();
    return m.avgScore;
  }

  /** 加权平均分展示文本 */
  private avgScoreText(): string {
    return ScoreMetricsCalc.numText(this.avgScoreNow(), 1);
  }

  /** 成绩分布总门数（五档之和，含不及格）：分段条与图例的分母 */
  private distTotal(): number {
    return this.distCount(0) + this.distCount(1) + this.distCount(2) + this.distCount(3) + this.distCount(4);
  }

  /** 某一档占全部分数课程的比例（0~100，一位小数）；无数据返回 0 */
  private distPercent(band: number): number {
    const total: number = this.distTotal();
    if (total <= 0) {
      return 0;
    }
    return Math.round(this.distCount(band) / total * 1000) / 10;
  }

  /** 分布里「有效分数课程」的总门数（各档之和），与 distTotal 同义，命名更直白供文案使用 */
  private scoredCourseCount(): number {
    return this.distTotal();
  }

  /**
   * 学分完成度分档色：<40 橙 / 40-70 赭 / 70-95 南医蓝 / ≥95 深绿。
   *
   * 原来后三档写的是裸 hex（#D98E04 / #0A66C2 / #0B6E3B），含义是"三档各有不同颜色"，
   * 实测两主题下**各坏两档**：浅色 #E58A2E 2.62、#D98E04 2.68；深色下 #0A66C2 2.51、
   * #0B6E3B 2.68 —— 而这一页绝大多数用户落在 70% 以上那两档，等于深色模式下
   * 「完成度百分比」和那条进度条同时消失。改成 base/dark 两套资源，四档均 ≥4.5:1，
   * 既够当 11fp 小字，也够当 6vp 进度条填充。
   */
  private pctColor(p: number): ResourceColor {
    if (p < 40) {
      return $r('app.color.pct_low');
    }
    if (p < 70) {
      return $r('app.color.pct_mid');
    }
    if (p < 95) {
      return $r('app.color.pct_high');
    }
    return $r('app.color.pct_full');
  }

  /** 学业情况导出卡片（挂载但离屏，供 getComponentSnapshot 快照生成图片）
   *  按导出面板勾选的模块渲染。 */
  /** 离屏导出卡：深蓝渐变头 + 白色主体（与考试导出卡同一视觉体系） */
  @Builder
  academicExportCard() {
    Column() {
      // 头部
      Column() {
        Row() {
          Column() {
            Text(T('学业情况'))
              .fontSize(21)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
            Text(T('GPA · 学分 · 课程明细'))
              .fontSize(10)
              .fontColor(this.exportTintSoft())
              .margin({ top: 3 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text(this.exportDate())
            .fontSize(10)
            .fontColor(this.exportTintSoft())
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .backgroundColor('rgba(255,255,255,0.16)')
            .borderRadius(9)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)

        if (AppState.profile !== null) {
          Text(`${AppState.profile.name} · ${AppState.profile.studentId} · ${AppState.profile.major}`)
            .fontSize(11)
            .fontColor(this.exportTintSoft())
            .margin({ top: 8 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }

        if (this.isExportModule('overview')) {
          Row() {
            // 导出的图片同样走打码开关：用户开了「敏感数值打码」却导出一张写着分数的图，
            // 等于把这个开关当成了摆设
            this.exportStatCell(SensitiveText.masked(
              this.currentGpa() > 0 ? this.currentGpa().toFixed(2) : '--', this.privacyRev), T('平均绩点'))
            Column().width(1).height(22).backgroundColor('rgba(255,255,255,0.18)')
            this.exportStatCell(SensitiveText.masked(this.currentOverallScore() >= 0 ? this.currentOverallScore().toFixed(2) : '--', this.privacyRev), T('学业总评'))
            Column().width(1).height(22).backgroundColor('rgba(255,255,255,0.18)')
            this.exportStatCell(`${this.passedCountOf()}`, T('已修'))
            Column().width(1).height(22).backgroundColor('rgba(255,255,255,0.18)')
            this.exportStatCell(`${this.failedCountOf()}`, T('未通过'))
          }
          .width('100%')
          .margin({ top: this.gap() })

          // 学分完成度：与页面内 gpaCard 同口径（已获只算通过课程）。
          // 导出图以前只有四格数字，用户拿到图看不出「离毕业还差多少」，
          // 而恰恰这是分享学业情况时最常被问的一项。
          if (this.creditPercent() >= 0) {
            Row() {
              Text(T('学分完成度'))
                .fontSize(10)
                .fontColor(this.exportTintSoft())
              Blank()
              Text(T('{0}%  ·  已获 {1} / 应修 {2}', this.creditPercent().toFixed(1),
                this.earnedCredits().toFixed(1), this.requiredCredits().toFixed(1)))
                .fontSize(10)
                .fontColor('#FFFFFF')
            }
            .width('100%')
            .margin({ top: 12 })

            Row() {
              Row()
                .width(`${Math.min(100, Math.max(0, this.creditPercent()))}%`)
                .height(5)
                .backgroundColor(this.exportTintAccent())
                .borderRadius(3)
            }
            .width('100%')
            .height(5)
            .backgroundColor('rgba(255,255,255,0.18)')
            .borderRadius(3)
            .margin({ top: 5 })
          }
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 20, bottom: 18 })
      .linearGradient({ angle: 135, colors: this.exportTintStops() })

      // 主体
      Column() {
        // 成绩分布：页面内是五档彩色条，导出图此前只有明细列表，
        // 分享出去的图完全没有「分数长什么样」的直观信息。
        if (this.isExportModule('overview') && this.distTotal() > 0) {
          Text(T('成绩分布'))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.exportTintOnLight())
            .width('100%')
            .margin({ bottom: 7 })
          Row() {
            if (this.distCount(0) > 0) {
              Row().layoutWeight(this.distCount(0)).height(7).backgroundColor('#2F6FDE')
            }
            if (this.distCount(1) > 0) {
              Row().layoutWeight(this.distCount(1)).height(7).backgroundColor('#3E9BE8')
            }
            if (this.distCount(2) > 0) {
              Row().layoutWeight(this.distCount(2)).height(7).backgroundColor('#E8892B')
            }
            if (this.distCount(3) > 0) {
              Row().layoutWeight(this.distCount(3)).height(7).backgroundColor('#7A5AD6')
            }
            if (this.distCount(4) > 0) {
              Row().layoutWeight(this.distCount(4)).height(7).backgroundColor('#D9483B')
            }
          }
          .width('100%')
          .height(7)
          .borderRadius(4)
          .clip(true)
          .margin({ bottom: 7 })
          Row() {
            this.exportDistLabel(T('优'), this.distCount(0), '#2F6FDE')
            this.exportDistLabel(T('良'), this.distCount(1), '#3E9BE8')
            this.exportDistLabel(T('中'), this.distCount(2), '#E8892B')
            this.exportDistLabel(T('及格'), this.distCount(3), '#7A5AD6')
            this.exportDistLabel(T('不及格'), this.distCount(4), '#D9483B')
          }
          .width('100%')
        }

        // 学期总评一览：导出图里最常被问的就是「每学期多少分」，
        // 页面内它在底部「学期档案」里，截图容易漏，这里补一条紧凑折线数据行。
        if (this.isExportModule('overview') && this.scoreTrend().length > 0) {
          Text(T('学期学业总评'))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.exportTintOnLight())
            .width('100%')
            .margin({ top: 12, bottom: 7 })
          Row() {
            ForEach(this.scoreTrend(), (p: TermGpa, idx: number) => {
              Column() {
                Text(p.gpa.toFixed(2))
                  .fontSize(13)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#101820')
                  .maxLines(1)
                Text(p.termLabel)
                  .fontSize(9)
                  .fontColor('#7A8A9E')
                  .maxLines(1)
                  .margin({ top: 2 })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Center)
            }, (p: TermGpa, idx: number) => `et_${p.termLabel}_${idx}`)
          }
          .width('100%')
        }

        if (this.isExportModule('detail')) {
          Text(T('课程明细'))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.exportTintOnLight())
            .width('100%')
            .margin({ bottom: 6 })
          Column() {
            ForEach(this.overallCourses.slice(0, 30), (it: ScoreItem, idx: number) => {
              Row() {
                Text(it.courseName)
                  .fontSize(11)
                  .fontColor('#101820')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                Text(`${ScoreMetricsCalc.numText(it.credit, 1)} ${T('学分')}`)
                  .fontSize(9)
                  .fontColor('#7A8A9E')
                  .margin({ left: 8, right: 8 })
                Text(it.scoreText)
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#1E9E5A')
              }
              .width('100%')
              .padding({ top: 5, bottom: 5 })
              .border({ width: { bottom: 1 }, color: '#F2F4F7' })
            }, (it: ScoreItem, idx: number) => `ae${idx}_${it.id}`)
          }
          .width('100%')
        }

        if (this.isExportModule('warning')) {
          Text(T('学业提醒'))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.exportTintOnLight())
            .width('100%')
            .margin({ top: this.isExportModule('detail') ? 14 : 0, bottom: 6 })
          Column() {
            // 导出图只放「指标 + 当前值 + 参照线」的标题行：分享出去的是结论，
            // 长句建议在外面的图里读起来太碎，也容易被截断。
            ForEach(this.exportWarnRules(), (w: WarnRule, idx: number) => {
              Row() {
                Text(`${idx + 1}`)
                  .fontSize(9)
                  .fontColor('#FFFFFF')
                  .width(14)
                  .height(14)
                  .lineHeight(14)
                  .textAlign(TextAlign.Center)
                  .backgroundColor(w.level >= 2 ? '#C0392B' : '#2F6FDE')
                  .borderRadius(7)
                Text(w.title)
                  .fontSize(10)
                  .lineHeight(16)
                  .fontColor('#3F4A57')
                  .margin({ left: 7 })
                  .layoutWeight(1)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
              .padding({ top: 4, bottom: 4 })
            }, (w: WarnRule, idx: number) => `aw${w.id}`)
          }
          .width('100%')
        }

        // 页脚：署名可关（ExportStyle）。关掉后仍保留右侧日期 ——
        // 日期是"这张图什么时候导的"，与署名不是同一件事，不能一起消失。
        Row() {
          if (this.exportSignOn) {
            Text(T('南依助手 · 学业情况'))
              .fontSize(9)
              .fontColor('#9AA6B4')
          }
          Blank()
          Text(this.exportDate())
            .fontSize(9)
            .fontColor('#9AA6B4')
        }
        .width('100%')
        .margin({ top: this.gap(), bottom: 2 })
      }
      .width('100%')
      .padding({ left: this.exportPadH(16), right: this.exportPadH(16), top: 14, bottom: 14 })
      .backgroundColor('#FFFFFF')
    }
    .width(360)
    .borderRadius(this.exportRadius(16))
    .clip(true)
  }

  /** 导出卡日期（紧凑） */
  private exportDate(): string {
    const d: Date = new Date();
    return `${d.getFullYear()}/${d.getMonth() + 1}/${d.getDate()}`;
  }

  /** 导出卡头部统计格 */
  @Builder
  exportStatCell(value: string, label: string) {
    Column() {
      Text(value)
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
        // 导出的图片同样要糊：只留一排方块，等于告诉别人"这里有几位数字"
        .blur(SensitiveText.blurOf(this.privacyRev) * 1.4)
      Text(label)
        .fontSize(9)
        // 压在主题色渐变上：必须跟随当前色标派生，不能写死浅蓝
        .fontColor(this.exportTintSoft())
        .margin({ top: 2 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  /** 导出卡成绩分布图例（小色点 + 档名 + 门数） */
  @Builder
  exportDistLabel(label: string, count: number, color: string) {
    Row() {
      Row()
        .width(6)
        .height(6)
        .borderRadius(3)
        .backgroundColor(color)
      Text(`${label} ${count}`)
        .fontSize(9)
        .fontColor('#5A6675')
        .margin({ left: 4 })
    }
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  /** 学业概览导出指标（卡片内小格） */
  @Builder
  academicExportMetric(label: string, value: string) {
    Column() {
      Text(value)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
      Text(label)
        .fontSize(10)
        .fontColor(this.exportTintSoft())
        .margin({ top: 2 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  /** 页面主体内容（NavDestination 与 tab 内嵌两种模式共用） */
  /** 学期档案（2.4.1 起并入学业情况页底部，原「我的 → 学期档案」独立二级页已删除） */
  @Builder
  archiveSection() {
    // cols 由父级算好传下去，别让组件自己读 uiWinW：它在 ≥1200 时会被放进半宽列（约 450vp），
    // 那时按窗口宽判断成"两列"，每张学年卡只剩 200 出头，一屏全是省略号。
    //
    // ⚠ 但「一直传 1」也是浪费：档案区在正文流里**恒占满宽**（不会被切成半宽列），
    //   平板横屏 900 / PC 1040 上每张学年卡被拉成 1000 多宽的横条，
    //   「学年 + GPA/学分/门数 + 学年总评」四段之间全是空白，而且学年一多就要滚很久。
    //   正文宽 ≥ 900 时给 2 列：每张约 430~490，正好是学期行（学期名 + GPA/学分/门数 + 总评）
    //   排得开的宽度，与结构区并排用同一条断点，拖动窗口时不会各自跳变。
    TermArchiveSection({ rev: this.archiveRev, popOnJump: !this.isTab, cols: this.bodyWidth() >= 898 ? 2 : 1 })
  }


  /**
   * 学业页依赖的缓存键：成绩 / 总成绩 / 等级考试 / 培养方案 / 学业报告。
   *
   * 离线提示条的"数据更新于"取这几个戳里**最新**的一个（见 NetState.cacheAgeDetail）：
   * 学业页是五路接口拼出来的，任何一个刚同步过都说明链路通，取最旧会误报"很久没更新"。
   */
  private academicKeys(): string[] {
    return [DataStore.KEY_TERM_SCORES, DataStore.KEY_OVERALL_GRADES, DataStore.KEY_LEVEL_EXAMS,
      DataStore.KEY_PLAN_PROGRESS, DataStore.KEY_ACADEMIC];
  }

  @Builder
  pageInner() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 二级页壁纸底层（无壁纸回 bg_page，不透下层）
      WallpaperFill()
      Column() {
        if (this.loading) {
          // 悬浮顶栏下垂直居中
          Column() {
            LoadingTip()
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        } else {
          Refresh({ refreshing: $$this.refreshing }) {
          Scroll() {
            Column() {
              // 顶栏让位 spacer（与成绩页同款：下拉刷新指示位置统一）
              Column()
                .width('100%')
                .height(this.getUIContext().px2vp(this.topInsetPx) + 60 + (this.barStyle === 'legacy' ? 14 : 0))
              // 离线提示（无网时唯一说明"为什么数字没变"的地方）
              if (!this.netOnline && !JwApi.USE_MOCK) {
                OfflineBar({
                  title: T('离线 · 显示上次同步的学业数据'),
                  detail: NetState.cacheAgeDetail(this.academicKeys(), T('学业数据')),
                  onAction: () => {
                    // 走 buttonRefresh 而不是裸 load(true)：它有单飞守卫 + finally 复位，
                    // 裸调用一旦抛异常就是一条没人接的 rejection
                    this.buttonRefresh();
                  }
                })
              }
              // ① 主数值（GPA / 学业总评，可切换）
              this.gpaCard()
              // ② 修读进度 + 成绩分布：大屏并排（两张卡同属"概览"，并排后一屏能全看完）
              //   ⚠ 必须用 Flex + ItemAlign.Stretch，不能用 Row + VerticalAlign.Top：
              //     Row 的交叉轴没有 Stretch 档，两张卡各按自己的内容高度排，
              //     左边四格 + 构成条、右边五行分布，高度天然差 40~90vp，
              //     底边一高一低看起来像"其中一张没加载完"。Flex 先把行高定成较高那张，
              //     两张卡再用 cardFillParent 铺满行高，底边齐平。
              if (this.wide()) {
                Flex({ direction: FlexDirection.Row, alignItems: ItemAlign.Stretch }) {
                  Column() {
                    this.overviewRow()
                  }
                  // Flex 里用 flexGrow 而不是 layoutWeight：layoutWeight 的语义是"按权重切主轴"，
                  // 而这里要的是"两列等宽铺满 + 交叉轴拉满"，flexGrow(1) + flexBasis(0) 才精确。
                  .flexGrow(1)
                  .flexShrink(1)
                  .flexBasis(0)
                  .constraintSize({ minWidth: 0 })
                  Column() {
                    this.distributionSection()
                  }
                  .flexGrow(1)
                  .flexShrink(1)
                  .flexBasis(0)
                  .constraintSize({ minWidth: 0 })
                  .margin({ left: this.gap() })
                }
                .width('100%')
                // 并排时卡片自己的上间距已被清零（否则会溢出 matchParent 高度），
                // 卡片组与上一张卡的 14vp 间距在这里补
                .padding({ top: this.gap() })
              } else {
                this.overviewRow()
                this.distributionSection()
              }
              // ③ 细分指标（累计绩点 / 学分 / 通过率…）
              this.overallCard()
              // ④ 趋势
              this.sectionTrend()
              this.gpaTrendCard()
              if (this.showOverallScore) {
                this.overallScoreCard()
              }
              // ⑤ 结构
              this.sectionStructure()
              // 同上：学分结构（类别多时会长）与课程明细（默认 8 行）高度差很大，
              // 两卡必须等高，否则底部留白分布不均，看起来像其中一张截断了。
              if (this.cardWide()) {
                Flex({ direction: FlexDirection.Row, alignItems: ItemAlign.Stretch }) {
                  Column() {
                    this.categorySection()
                  }
                  .flexGrow(1)
                  .flexShrink(1)
                  .flexBasis(0)
                  .constraintSize({ minWidth: 0 })
                  Column() {
                    this.courseDetailSection()
                  }
                  .flexGrow(1)
                  .flexShrink(1)
                  .flexBasis(0)
                  .constraintSize({ minWidth: 0 })
                  .margin({ left: this.gap() })
                }
                .width('100%')
                .padding({ top: this.gap() })
              } else {
                this.categorySection()
                this.courseDetailSection()
              }
              // ⑥ 提醒与档案：始终上下排。
              //   「学期档案」自身是一组卡片（累计卡 + 学年块），塞进半宽列后每张卡只剩 400 出头，
              //   学年块里的「GPA / 学分 / 门数」会被压成省略号；而且两侧高度差极大，
              //   并排只会留下大片空白，信息密度反而更低。
              this.warningSection()
              this.archiveSection()
              // ⑦ 入口：成绩查询放底部 —— 本页已有全量明细时它是"另一个视角"，
              // 放顶部会把真正要看的数据压到第二屏以下
              this.scoreEntry()
              Column()
                .height(this.getUIContext().px2vp(this.bottomInsetPx) + 24)
            }
            .width('100%')
            .padding({ left: this.sidePad(), right: this.sidePad() })
          }
          .scrollBar(BarState.Off)
          .layoutWeight(1)
          .align(Alignment.Top)
          .edgeEffect(EdgeEffect.Spring)
          // 沉浸导航：学业情况页以前没接，是五个 Tab 里唯一「滚到底栏纹丝不动」的页面
          .onScroll((_x: number, offY: number) => { NavImmersive.onScrollStep(offY); })
          .onScrollStop(() => { NavImmersive.onScrollStop(); })
          .onReachStart(() => { NavImmersive.revealFromEdge(); })
          }
          .layoutWeight(1)
          .height('100%')
          .pullToRefresh(false)
          .onRefreshing(() => { this.onRefresh(); })
        }
      }
      .width('100%')
      .height('100%')
        // 顶栏悬浮（最上层）：正文 Scroll 顶部已让位，上滑可滚入其渐变下层透出
        PageHeader({
          title: T('学业情况'),
          subtitle: AppState.profile !== null ? `${AppState.profile.major} · ${AppState.profile.grade}` : '',
          actionText: T('刷新'),
          actionTone: 'glass',
          showBack: !this.isTab,
          onAction: () => {
            this.buttonRefresh();
          },
          onBack: () => {
            AppState.stack.pop();
          }
        })

        AntiPeepOverlay()

        // 导出工坊（全屏层）：参数 + 实时预览同屏，盖住顶栏与所有面板。
        // 不再用 bindSheet —— 同一组件多次 bindSheet 只有最后一个生效（这里已有一个统计面板），
        // 而且半模态带拖动关闭，长图预览会被压成一条。
        if (this.showExportSheet) {
          ExportStudio({
            title: T('导出学业情况'),
            filePrefix: this.exportFilePrefix(),
            rev: this.exportRev,
            hint: this.exportHint(),
            disabled: this.exportModules.length === 0,
            // ⚠ 必须用箭头包一层：直接传 `this.exportParams` 是**未绑定**的方法引用，
            //   离屏快照时框架以无接收者调用 ⇒ 生成代码里 `this.observeComponentCreation2` 取到 undefined，
            //   真机报「Cannot read property observeComponentCreation2 of undefined」并闪退（2.10.25 报障）。
            //   箭头捕获页面 this ⇒ 体内 `this.exportParams()` 是正常方法调用，状态与事件都绑在页面上。
            params: (): void => {
              this.exportParams();
            },
            card: (): void => {
              this.academicExportCard();
            },
            onClose: (): void => {
              this.showExportSheet = false;
            }
          })
        }
      }
      .width('100%')
      .height('100%')
      // 全局壁纸：二级页根背景透明，透出主框架底层壁纸（无壁纸时由 MainView 底层纯色兜底）
      .backgroundColor(Color.Transparent)
  }

  build() {
    if (this.isTab) {
      // tab 内嵌模式：无 NavDestination 包裹，返回键隐藏，bindSheet 挂在容器上
      Column() {
        this.pageInner()
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.bg_page'))
      .bindSheet($$this.showStatSheet, this.statSheet(), {
        width: SheetUtil.sheetWidth(),
        preferType: SheetType.BOTTOM,
        height: SheetSize.FIT_CONTENT,
        dragBar: true,
        showClose: false,
        backgroundColor: Color.Transparent,
        blurStyle: sheetBlurStyle()
      })
    } else {
      NavDestination() {
        this.pageInner()
      }
      .backgroundColor($r('app.color.bg_page'))
      .hideTitleBar(true)
      .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
      .bindSheet($$this.showStatSheet, this.statSheet(), {
        width: SheetUtil.sheetWidth(),
        preferType: SheetType.BOTTOM,
        height: SheetSize.FIT_CONTENT,
        dragBar: true,
        showClose: false,
        backgroundColor: Color.Transparent,
        blurStyle: sheetBlurStyle()
      })
    }
  }
}