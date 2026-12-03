/**
 * 成绩查询：学年/学期选择 + 成绩明细（点击展开详情）
 * 不及格(<60) 红色，重修标蓝色，补考标橙色
 *
 * 说明：两个 bindSheet（成绩详情 / 选择学期）分别挂在不同的内层容器上，
 * 因为 ArkUI 同一组件上多次 .bindSheet 只有最后一个生效。
 *
 * 卡片外观接入（照首页 HomeView / 关于页 AboutPage 的写法推广）：
 *  - 卡片统一用 `MaterialCard` 承载（材质层在卡片内部、位于内容之下），材质生效时卡片自身的
 *    底色/磨砂/亮边/阴影一并让出，每张卡只有一层视觉；关闭光感回落为原来的纯色/毛玻璃卡片；
 *  - 原卡片上的 `.padding(...)` / `.borderRadius(...)` / `.margin(...)` / `.onClick(...)` 一律改走
 *    `cardPadding` / `cardRadius` / `cardMargin` / `cardOnClick`（尾随闭包初始化的自定义组件之后
 *    不能再链式加属性）；不对称的 padding（如 `{ top: 16, bottom: 16 }` 无法用 Length 表达）
 *    挂到内部内容容器上，间距与原值逐张对齐；
 *  - 弹窗内容套 `MaterialSheetPanel`，`bindSheet` 显式 `backgroundColor: Color.Transparent` +
 *    `blurStyle: sheetBlurStyle()`；网页弹层（WebSurface）是网页内容本身、不是材质面板，保持原样。
 */
import { SheetUtil } from '../common/SheetUtil';
import { JwApi } from '../api/JwApi';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { Immersive } from './common/Immersive';
import { ScoreItem, TermInfo, TermScore } from '../model/Models';
import { BarTitle, EmptyTip, LoadingTip, TagChip } from './common/UiKit';
import { OfflineBar } from './common/OfflineBar';
import { NetState } from '../common/NetState';
import { DataStore } from '../common/DataStore';
import { BackButton } from './common/BackButton';
import { AntiPeepOverlay } from './common/AntiPeepOverlay';
import { Interact } from './common/Interact';
import { DeviceForm } from '../common/DeviceForm';
import { AntiPeepManager } from '../common/AntiPeepManager';
import { WebSurface } from './WebSurface';
import { mediaquery } from '@kit.ArkUI';
import { ResponsiveUtil } from '../common/ResponsiveUtil';
import { ScoreMetricsCalc } from '../common/ScoreMetrics';
// 沉浸光感：卡片统一走 MaterialCard（材质承载层在卡片内容之下，材质生效时卡片底色/磨砂/亮边/阴影一并让出，
// 每张卡只剩一层视觉），胶囊小按钮走 MaterialButton，半模态弹窗内容走 MaterialSheetPanel
import { MaterialCard, MaterialSheetPanel } from './common/MaterialCard';
import { MaterialButton } from './common/MaterialButton';
import { ImmersiveShift } from './common/ImmersiveShift';
import { sheetBlurStyle } from '../common/SystemMaterial';
import { ImageExport, ExportResult } from '../common/ScoreImageExport';
import { Notify } from '../common/Notify';
import { ExportStudio } from './common/ExportStudio';
import { ExportStyle } from '../common/ExportStyle';
import { ExportCheckRow } from './common/ExportSheetKit';
import { WallpaperTone } from '../common/WallpaperTone';
import { common } from '@kit.AbilityKit';
import { SensitiveText } from '../common/PrivacyShield';
import { T } from '../common/I18n';
import { gpaOfScore } from '../common/GpaTable';
import { NavImmersive } from '../common/NavImmersive';

@Component
export struct ScoreView {
  /** 窗口档位：超宽窗口下横屏两列区收窄居中 */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 二级页面模式：显示返回按钮（tab 内嵌时不显示） */
  @Prop showBack: boolean = false;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  /** 响应式依赖：玻璃/灰字设置变化时触发本页重渲染（取值经 GlassMaterial 静态方法读取） */
  @StorageProp('glassStrength') glassStrength: number = 70;
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  /** 灰字广播依赖登记：根容器 opacity 恒真表达式登记依赖，广播时本页重算灰字色 */
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  @StorageProp('subtitleColor') subtitleColor: string = '';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 壁纸亮度（顶栏文字/图标自适应用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅（custom 调值触发重渲染） */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @State terms: TermInfo[] = [];
  @State selectedTermIndex: number = 0;
  @State termScores: TermScore[] = [];
  @State loading: boolean = true;
  /** 网络状态：无网时给离线提示条，恢复网络时自动重跑 load(keepTerm=true) */
  @StorageProp('netOnline') @Watch('onNetBack') netOnline: boolean = true;
  /** 后台刷新完成信号：成绩页常驻，只重读缓存（currentTermScore 会按学期号自己挑） */
  @StorageProp('dataRefreshTick') @Watch('onRefreshTick') refreshTick: number = 0;
  @State sortByScore: boolean = false;
  @State showSheet: boolean = false;
  /**
   * 防窥遮罩**盖不住 bindSheet**（SDK 原文：OverlayManager 在页面之上，但在 Dialog /
   * Popup / Menu / BindSheet / BindContentCover / Toast 之下），所以遮罩出现时若弹层还开着，
   * 旁人看到的就是那张没打码的弹层。这里在进入窥屏隐藏态的瞬间把弹层收掉。
   */
  @StorageProp('peepHidden') @Watch('onPeepHidden') peepHidden: boolean = false;
  /** 「隐藏敏感数字」开关版本号（分数打码，见 SensitiveText） */
  @StorageProp('privacyRev') privacyRev: number = 0;

  private onPeepHidden(): void {
    if (!this.peepHidden) {
      return;
    }
    this.showSheet = false;
    this.showTermSheet = false;
    this.showExportSheet = false;
  }

  @State selectedItem: ScoreItem | null = null;
  @State showTermSheet: boolean = false;
  @State showWeb: boolean = false;
  @State isLandscape: boolean = false;
  @State refreshing: boolean = false;
  /** 导出工坊：是否显示 */
  @State showExportSheet: boolean = false;
  /** 导出选中课程 id 集合（ScoreItem.id）；空=导出全部 */
  @State exportSelectedIds: string[] = [];
  /** 导出面板"全选"状态 */
  @State exportSelectAll: boolean = true;
  /**
   * 导出参数版本号：工坊观察不到本页 @State，改参数后必须 +1 才会重画预览。
   * ⚠ 任何影响导出内容的开关（含未来新增的）改完都要 `this.exportRev++`。
   */
  /**
   * 导出图外观（工坊里拨的，见 common/ExportStyle）：卡内直接读，值变即重画。
   *
   * ⚠ 键**必须写字面量**：`@StorageProp('exportStyleSign')` 这种"类常量当装饰器参数"
   *   编译能过、也不报警，但装饰器参数在**类定义那一刻**求值，拿不到运行时的静态字段
   *   （跨模块初始化顺序 + 可能的循环引用），订阅键可能落到 `undefined` ——
   *   表现为 AppStorage 明明写了新值，页面却一直拿旧值：「留白 / 底部署名 / 圆角拨了没反应」。
   */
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
  private landscapeListener: mediaquery.MediaQueryListener | null = null;
  /** 窗口宽度断点监听（PC 窗口缩放时切换布局） */
  private wideListener: mediaquery.MediaQueryListener | null = null;
  /** 当前窗口是否横向 / 是否宽 ≥ 600vp（两者组合出布局判定） */
  private landscapeMq: boolean = false;
  private wideMq: boolean = false;

  // ── 派生数据缓存（2.5.5 性能）──────────────────────────────────────────
  // currentTermScore 每次线性搜索 + sortedItems 每次 slice(0)+sort，
  // 而两者在单次 build 里被调用十几次（列表、均价、图表、导出面板各要一份）。
  // 成绩条数几十到上百，排序每次都全量重排，且返回新数组会让 ForEach diff 全跑。
  private memoTermsRef: TermInfo[] | null = null;
  private memoScoresRef: TermScore[] | null = null;
  private memoTermIdx: number = -1;
  private memoTermScore: TermScore | null = null;
  private memoSortedScore: TermScore | null = null;
  private memoSortedDesc: boolean = false;
  private memoSorted: ScoreItem[] = [];

  /** 加权平均分 = ∑(百分制成绩×学分) / ∑学分（仅计百分制课程） */
  private calcAvgScore(items: ScoreItem[]): number {
    let sum: number = 0;
    let credits: number = 0;
    for (const s of items) {
      if (s.score > 0) {
        sum += s.score * s.credit;
        credits += s.credit;
      }
    }
    return credits > 0 ? sum / credits : 0;
  }

  /** 平均学分绩点 GPA = ∑(换算绩点×学分) / ∑学分（依据 kcjxf 方法，百分制课程） */
  private calcGpa(items: ScoreItem[]): number {
    let sum: number = 0;
    let credits: number = 0;
    for (const s of items) {
      if (s.score > 0) {
        sum += gpaOfScore(s.score) * s.credit;
        credits += s.credit;
      }
    }
    return credits > 0 ? sum / credits : 0;
  }

  /** 打开绩点计算方法网页（教务处官网 kcjxf，在"外部链接"页面中访问） */
  private openCalcWeb(): void {
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      this.getUIContext().getPromptAction().showToast({ message: T('当前模式禁止使用') });
      return;
    }
    AppState.webUrl = Const.JWC_KJXF_URL;
    AppState.webTitle = T('课程及学分 · 绩点计算方法');
    AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
  }

  /** 顶部统计卡：按学校「课程及学分」方法自动计算的平均分与 GPA */
  @Builder
  statsCard() {
    // MaterialCard 承载：材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时卡片底色/磨砂/亮边/阴影让出；
    // 原卡片上的 18vp 圆角走 cardRadius、12vp 下间距走 cardMargin；上下 16vp 内边距无法用 Length 表达，
    // 挂到内部内容容器上（承载层才能铺满含 padding 的整块卡片）。
    MaterialCard({
      cardRadius: 18,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { bottom: 12 }
    }) {
    Row() {
      Column() {
        Text(this.calcAvgScore(this.sortedItems()).toFixed(2))
          .fontSize(28)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.brand'))
          .maxLines(1)
        Text(T('平均分'))
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ top: 4 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)

      Column()
        .width(1)
        .height(36)
        .backgroundColor($r('app.color.divider'))

      Column() {
        Text(this.calcGpa(this.sortedItems()).toFixed(2))
          .fontSize(28)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.brand'))
          .maxLines(1)
        Text(T('平均学分绩点 GPA'))
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ top: 4 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)

      Column()
        .width(1)
        .height(36)
        .backgroundColor($r('app.color.divider'))

      Column() {
        Text(`${this.currentTermScore()?.items.length ?? 0}`)
          .fontSize(28)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.accent_orange'))
          .maxLines(1)
        Text(T('已修课程'))
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ top: 4 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      // 前两列都是 layoutWeight(1)，第三列漏写 → 两条分隔线不等分，右边留白过大
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .padding({ top: 16, bottom: 16 })
    }
  }

  /** 绩点计算方法说明入口（网页） */
  @Builder
  calcInfoEntry() {
    // MaterialCard 承载：原 14vp 内边距走 cardPadding、上下 12/16vp 间距走 cardMargin、
    // 整卡点击走 cardOnClick（尾随闭包之后不能再链式写 .onClick）。
    MaterialCard({
      cardRadius: 14,
      cardPadding: 14,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { top: 12, bottom: 16 },
      cardOnClick: () => {
        this.openCalcWeb();
      }
    }) {
    Row() {
      Text(T('GPA 按学校「课程及学分」办法计算，仅供参考'))
        .fontSize(12)
        .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .layoutWeight(1)
      Text(T('查看 ›'))
        .fontSize(12)
        .fontColor($r('app.color.brand'))
    }
    .width('100%')
    }
  }

  /** 页面出现：加载成绩数据 */
  aboutToAppear(): void {
    // 注册全局学期切换监听（首页顶栏切换后立即同步本页）
    AppState.registerTermListener('score', () => {
      this.onTermSwitched();
    });
    this.load();
    this.listenLandscape();
    // 启动防窥保护监听
    AntiPeepManager.acquire('score');
  }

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
    AntiPeepManager.release('score');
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

  /** 首页顶栏切换学期后：同步选中学期并重新加载成绩 */
  private async onTermSwitched(): Promise<void> {
    // 同步 selectedTermIndex 到 AppState.term.id
    for (let i: number = 0; i < this.terms.length; i++) {
      if (this.terms[i].id === AppState.term.id) {
        this.selectedTermIndex = i;
        break;
      }
    }
    // 清空旧学期成绩（避免与新学期混在一起）
    this.termScores = [];
    this.loading = true;
    try {
      await this.load();
    } catch (e) {
      // 网络异常时保持缓存
    }
    this.loading = false;
  }

  /** 后台刷新完成：把磁盘上的新成绩读进来（不重置学期选择，不发请求） */
  private onRefreshTick(): void {
    const cached: TermScore[] = JwApi.loadCachedTermScores();
    if (cached.length === 0) {
      return;
    }
    this.termScores = cached;
    this.loading = false;
  }

  /** 网络恢复：重跑 load（保留学期选择，不强制绕过 TTL） */
  private onNetBack(): void {
    if (!this.netOnline) {
      return;
    }
    this.load(true);
  }

  private async load(keepTerm: boolean = false, force: boolean = false): Promise<void> {
    // ⚠ `loading` 不在这里无条件置 true：它的语义是「没有任何东西可显示」，
    //   也是骨架屏的唯一开关。等下面确认目标学期确实没有缓存再置，
    //   否则有缓存也要先闪一帧骨架屏（就是"进成绩页先空一下"）。
    // 刷新时记录当前选中的学期 id，重建学期列表后找回原选择（不重置到当前学期）
    let targetTermId: string = '';
    if (keepTerm && this.selectedTermIndex >= 0 && this.selectedTermIndex < this.terms.length) {
      targetTermId = this.terms[this.selectedTermIndex].id;
    }
    // 学期档案「查看该学期成绩」指定了学期：优先于一切默认值，读完即清（只生效一次）
    if (targetTermId === '' && AppState.pendingScoreTermId.length > 0) {
      targetTermId = AppState.pendingScoreTermId;
      AppState.pendingScoreTermId = '';
    }
    // 本地生成年学期列表（保证学年学期选择一定可用）
    this.terms = await JwApi.getTerms();
    // 优先找回刷新前选中的学期；首次加载默认选中当前学期
    if (targetTermId === '') {
      targetTermId = AppState.term.id;
    }
    // 匹配不上时必须显式重置：保留上一个索引会把「别的学期」当成目标学期显示
    let matched: number = -1;
    for (let i = 0; i < this.terms.length; i++) {
      if (this.terms[i].id === targetTermId) {
        matched = i;
        break;
      }
    }
    this.selectedTermIndex = matched >= 0 ? matched : 0;
    // 先用缓存秒开 —— 但**只回填目标学期那一条**。
    // 回填全部的话，从「学期档案 → 查看该学期成绩」跳到历史学期时，
    // 会先闪一下当前学期的分数再跳变（看起来像点错了）。
    const cached: TermScore[] = JwApi.loadCachedTermScores();
    const cachedForTerm: TermScore[] = cached.filter((t: TermScore) => t.termId === targetTermId);
    if (cachedForTerm.length > 0 && cachedForTerm[0].items.length > 0) {
      this.termScores = cachedForTerm;
      this.loading = false;
    } else {
      this.loading = true;
    }
    try {
      await this.fetchSelectedTerm(force);
    } catch (e) {
      // 网络异常时保持缓存
    }
    this.loading = false;
  }

  /** 下拉刷新：强制重新拉取当前学期成绩（保留学期选择，不清空已上屏内容） */
  private async onRefresh(): Promise<void> {
    // ★ 不再先 `this.termScores = []`：load() 内要先 `await JwApi.getTerms()`，
    //   中间至少一帧会显示「尚未发布」空态。结果由 load(force=true) 覆盖即可。
    // ★ finally：getTerms() 在 try 之外，抛异常时刷新圈会永挂。
    try {
      // force=true：即使本地已有该学期成绩也要真的发一次请求，否则下拉刷新形同虚设
      await this.load(true, true);
    } finally {
      this.refreshing = false;
    }
  }
  private async fetchSelectedTerm(force: boolean = false): Promise<void> {
    if (this.selectedTermIndex < 0 || this.selectedTermIndex >= this.terms.length) {
      return;
    }
    const term: TermInfo = this.terms[this.selectedTermIndex];
    // ★ 这里原来只看 termId 命中就早退，导致「当前学期 + items 为空」的缓存永远挡住真实请求：
    //   getTermScoresInner 无论有没有成绩都会写 KEY_TERM_SCORES，开学初拉一次就把空壳落盘，
    //   之后每次进成绩页都命中空壳 → 一直显示「尚未发布」，下拉刷新（force=true）也被
    //   同一份缓存填回来，用户只能清缓存才能恢复。
    //   （数据层已同步加「scores.length > 0 才落盘」的闸门，这里保留双保险。）
    //   现在：命中但没成绩 → 仍然发一次请求，拿到数据后用新结果**替换**（不是追加，
    //   否则 currentTermScore 会取到前面那个空壳）。
    let hit: number = -1;
    for (let i = 0; i < this.termScores.length; i++) {
      if (this.termScores[i].termId === term.id) {
        hit = i;
        break;
      }
    }
    if (!force && hit >= 0 && this.termScores[hit].items.length > 0) {
      return;
    }
    // 先把该学期的**本地缓存**上屏：切到历史学期 / 弱网时立刻有内容，
    // 网络结果回来后再整条覆盖。历史学期自 2.10.43 起也有独立缓存键
    // （见 JwApi.termScoresKey），所以离线翻往年成绩不再是空白。
    const cachedTerm: TermScore[] = JwApi.loadCachedTermScores(term.id);
    if (cachedTerm.length > 0 && cachedTerm[0].items.length > 0) {
      const seeded: TermScore[] = this.termScores.filter((t: TermScore) => t.termId !== term.id);
      for (const s of cachedTerm) {
        seeded.push(s);
      }
      this.termScores = seeded;
    }
    const scores: TermScore[] = await JwApi.getTermScores(term.id);
    if (scores.length === 0) {
      return;
    }
    const kept: TermScore[] = this.termScores.filter((t: TermScore) => t.termId !== term.id);
    for (const s of scores) {
      kept.push(s);
    }
    this.termScores = kept;
  }

  private async selectTerm(index: number): Promise<void> {
    this.selectedTermIndex = index;
    this.showTermSheet = false;
    this.loading = true;
    try {
      await this.fetchSelectedTerm();
    } catch (e) {
      // ignore
    } finally {
      this.loading = false;
    }
  }

  /** 当前学期成绩（按 terms 索引从 termScores 查） */
  private currentTermScore(): TermScore | null {
    // 三键（terms 引用 / termScores 引用 / 选中学期）都没变时直接复用上次结果
    if (this.memoTermsRef === this.terms
      && this.memoScoresRef === this.termScores
      && this.memoTermIdx === this.selectedTermIndex) {
      return this.memoTermScore;
    }
    let found: TermScore | null = null;
    if (this.terms.length > 0 && this.selectedTermIndex >= 0 && this.selectedTermIndex < this.terms.length) {
      // 索引失效时不再回落到 termScores[0]：那可能是别的学期，会把 A 学期的分数
      // 顶着 B 学期的标题显示出来（宁可空态）
      const targetId: string = this.terms[this.selectedTermIndex].id;
      for (let i = 0; i < this.termScores.length; i++) {
        if (this.termScores[i].termId === targetId) {
          found = this.termScores[i];
          break;
        }
      }
    }
    this.memoTermsRef = this.terms;
    this.memoScoresRef = this.termScores;
    this.memoTermIdx = this.selectedTermIndex;
    this.memoTermScore = found;
    return found;
  }

  /** 当前学期展示文案 */
  private currentTermLabel(): string {
    if (this.terms.length === 0 || this.selectedTermIndex >= this.terms.length) {
      return '';
    }
    return this.terms[this.selectedTermIndex].label;
  }

  /** 按绩点排序（开启时降序）后的成绩列表 */
  private sortedItems(): ScoreItem[] {
    const term: TermScore | null = this.currentTermScore();
    if (term === null) {
      return [];
    }
    // 按 (学期对象引用, 排序开关) 失效：列表滚动时不重排、不产生新数组引用
    if (this.memoSortedScore === term && this.memoSortedDesc === this.sortByScore) {
      return this.memoSorted;
    }
    const list: ScoreItem[] = term.items.slice(0);
    if (this.sortByScore) {
      list.sort((a: ScoreItem, b: ScoreItem) => b.gradePoint - a.gradePoint);
    }
    this.memoSortedScore = term;
    this.memoSortedDesc = this.sortByScore;
    this.memoSorted = list;
    return list;
  }

  /** 当前要导出的课程列表（按导出选择面板的勾选结果） */
  private exportItems(): ScoreItem[] {
    const all: ScoreItem[] = this.sortedItems();
    if (this.exportSelectAll || this.exportSelectedIds.length === 0) {
      return all;
    }
    const out: ScoreItem[] = [];
    for (const it of all) {
      if (this.exportSelectedIds.indexOf(it.id) >= 0) {
        out.push(it);
      }
    }
    return out;
  }

  /**
   * 点击导出：打开工坊（参数 + 实时预览同屏）。
   *
   * 每次打开都重置为"全选"：上一次的勾选留在那里，下次进来会莫名其妙少几门课。
   */
  private openExportSheet(): void {
    const items: ScoreItem[] = this.sortedItems();
    if (items.length === 0) {
      Notify.warn(this.getUIContext(), T('暂无成绩数据，无法导出'));
      return;
    }
    this.exportSelectAll = true;
    this.exportSelectedIds = [];
    this.exportRev++;
    this.showExportSheet = true;
  }

  /** 切换导出选择面板里的单门课程勾选 */
  private toggleExportItem(id: string): void {
    const idx: number = this.exportSelectedIds.indexOf(id);
    if (idx >= 0) {
      this.exportSelectedIds.splice(idx, 1);
    } else {
      this.exportSelectedIds.push(id);
    }
    this.exportSelectedIds = this.exportSelectedIds.slice(0);
    this.exportSelectAll = this.exportSelectedIds.length === 0 || this.exportSelectedIds.length >= this.sortedItems().length;
    this.exportRev++;
  }

  /** 全选/取消全选 */
  private toggleExportAll(): void {
    this.exportSelectAll = !this.exportSelectAll;
    if (this.exportSelectAll) {
      this.exportSelectedIds = [];
    } else {
      const ids: string[] = [];
      for (const it of this.sortedItems()) {
        ids.push(it.id);
      }
      this.exportSelectedIds = ids;
    }
    this.exportRev++;
  }

  /** 导出文件名前缀（落盘与分享标题共用） */
  private exportFilePrefix(): string {
    return `成绩单_${this.currentTermLabel()}`;
  }

  /** 工坊底部提示 */
  private exportHint(): string {
    return this.exportItems().length === 0
      ? T('请至少选择一门课程')
      : T('已选 {0} 项 · 改完参数即时更新预览', this.exportItems().length);
  }

  /** 学生信息副标题（学号 · 姓名） */
  private studentSubtitle(): string {
    if (AppState.profile !== null && AppState.profile.name.length > 0) {
      return `${AppState.profile.name} · ${AppState.profile.studentId}`;
    }
    return AppState.studentId();
  }

  /** 成绩文本颜色（及格绿/不及格红） */
  private scoreColor(item: ScoreItem): Resource {
    if (item.score < 0) {
      return $r('app.color.brand');
    }
    if (item.score < 60) {
      return $r('app.color.state_danger');
    }
    if (item.score >= 90) {
      return $r('app.color.state_success');
    }
    if (item.score >= 80) {
      return $r('app.color.brand');
    }
    if (item.score >= 70) {
      return $r('app.color.accent_blue');
    }
    return $r('app.color.state_warn');
  }

  /** 考试性质标签颜色 */
  private examTypeColor(item: ScoreItem): Resource {
    if (item.examType.indexOf('重修') >= 0) {
      return $r('app.color.accent_blue');
    }
    if (item.examType.indexOf('补考') >= 0) {
      return $r('app.color.accent_orange');
    }
    return $r('app.color.brand');
  }

  @Builder
  topBar() {
    // 顶栏（保留新版效果）：主题色渐变（新版）/实色（旧版 1.3.1），占位式不悬浮
    Stack({ alignContent: Alignment.TopStart }) {
      Column()
        .width('100%')
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .linearGradient({
          angle: 180,
          colors: Theme.barGradient(this.themeColor, this.barStyle)
        })
        .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
      Row() {
        if (this.showBack) {
          BackButton({
            onBack: () => {
              AppState.stack.pop();
            }
          })
        }
        Column() {
          // 统一标题组件（大标题固定高 28，副标题独立行）
          BarTitle({
            title: T('成绩查询'),
            subtitle: this.currentTermLabel(),
            showChevron: true,
            onSubtitleTap: () => { this.showTermSheet = true; }
          })
        }
        .alignItems(HorizontalAlign.Start)
        // 标题组必须吃权重：Row 子组件 flexShrink 默认 0，学期文案一长就不会让位，
        // 右侧「导出」胶囊会被顶出顶栏右边界裁成半截
        .layoutWeight(1)
        .onClick(() => {
          this.showTermSheet = true;
        })

        // 导出成绩图片按钮
        Text(T('导出'))
          .fontSize(13)
          .fontColor(this.subtitleColor.length > 0 ? this.subtitleColor : WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .border({ width: 1, color: 'rgba(255,255,255,0.5)' })
          .borderRadius(12)
          .maxLines(1)
          .margin({ left: 8 })
          .onClick(() => {
            this.openExportSheet();
          })
      }
      .width('100%')
      .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
      .padding({ left: 16, right: 16, bottom: 12, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
      .alignItems(VerticalAlign.Top)
    }
    .width('100%')
    // 悬浮顶栏：内容上滑可穿入渐变下层透出
    .position({ x: 0, y: 0 })
    .zIndex(2)
  }

  @Builder
  scoreRow(item: ScoreItem) {
    Row() {
      Column() {
        Text(item.courseName)
          .fontSize(15)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Row() {
          TagChip({
            text: item.courseType,
            color: item.courseType === '必修' ? $r('app.color.brand') : $r('app.color.accent_blue'),
            bg: $r('app.color.bg_chip')
          })
          if (item.examType !== '正常考试') {
            TagChip({
              text: item.examType,
              color: this.examTypeColor(item),
              bg: $r('app.color.bg_chip')
            })
              .margin({ left: 6 })
          }
          // 核心课程（CC）：参与学业总评的加权，学生看成绩单时需要一眼认出来
          if (item.isCore) {
            TagChip({
              text: T('核心'),
              color: $r('app.color.brand'),
              bg: $r('app.color.bg_chip')
            })
              .margin({ left: 6 })
          }
          Text(`${item.credit} 学分`)
            .fontSize(11)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .margin({ left: 8 })
        }
        .width('100%')
        .margin({ top: 7 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Column() {
        Text(SensitiveText.masked(item.scoreText, this.privacyRev))
          .fontSize(20)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor(this.scoreColor(item))
          .blur(SensitiveText.blurOf(this.privacyRev))
        Text(`绩点 ${ScoreMetricsCalc.numText(item.gradePoint, 1)}`)
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ top: 3 })
      }
      .alignItems(HorizontalAlign.End)
      .margin({ left: 12 })
    }
    .width('100%')
    .padding({ top: 14, bottom: 14 })
    .onClick(() => {
      this.selectedItem = item;
      this.showSheet = true;
    })
  }

  @Builder
  detailSheet() {
    // 弹窗内容套 MaterialSheetPanel：bindSheet 自身的 systemMaterial 挂在面板上、内容区不生效，
    // 由 MaterialSheetPanel 的 Toggle 承载层渲染材质。配套硬要求（见 build 里的 bindSheet）：
    // 显式 backgroundColor: Color.Transparent，否则默认白底会把材质整块盖住。
    // 本弹窗高度随内容（SheetSize.FIT_CONTENT）→ panelFillHeight: false；
    // 原内容的 20/8/24vp 内边距原样留在内层 Column 上（panelPadding: 0，间距不变）。
    // 关闭按钮由面板自绘（沉浸光感），替代系统 showClose。
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelFillHeight: false,
      panelTitle: T('成绩详情'), panelShowClose: true, panelOnClose: (): void => { this.showSheet = false; } }) {
    Column() {
      if (this.selectedItem !== null) {
        Row() {
          Text(this.selectedItem.courseName)
            .fontSize(19)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
            // 弹窗标题：最多两行，不能让课程名把右侧 28fp 的分数挤成多行
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(SensitiveText.masked(this.selectedItem.scoreText, this.privacyRev))
            .fontSize(28)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
            .fontColor(this.scoreColor(this.selectedItem))
            .blur(SensitiveText.blurOf(this.privacyRev) * 1.4)
            .maxLines(1)
        }
        .width('100%')
        .margin({ bottom: 14 })

        this.detailRow(T('课程名称'), this.selectedItem.courseName, this.courseAttrColor(this.selectedItem.courseType))
        // 课程属性：显示为符号标签（必修=绿色、选修=蓝色，与成绩卡片一致）+ 学分
        Row() {
          Column()
            .width(6)
            .height(6)
            .borderRadius(3)
            .backgroundColor(this.courseAttrColor(this.selectedItem.courseType))
            .margin({ right: 10 })
          Text(T('课程属性'))
            .fontSize(13)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .width(72)
          Row() {
            TagChip({
              text: this.selectedItem.courseType,
              color: this.selectedItem.courseType === '必修' ? $r('app.color.brand') : $r('app.color.accent_blue'),
              bg: $r('app.color.bg_chip')
            })
            Text(`${this.selectedItem.credit} 学分`)
              .fontSize(13)
              .fontColor($r('app.color.text_primary'))
              .margin({ left: 8 })
          }
          .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ top: 7, bottom: 7 })
        this.detailRow(T('任课教师'), this.selectedItem.teacher.length > 0 ? this.selectedItem.teacher : T('暂未公布'),
          this.courseAttrColor(this.selectedItem.courseType))
        this.detailRow('成绩', `${this.selectedItem.scoreText}（绩点 ${ScoreMetricsCalc.numText(this.selectedItem.gradePoint, 1)}）`,
          this.courseAttrColor(this.selectedItem.courseType))
        this.detailRow(T('考试性质'), this.selectedItem.examType, this.courseAttrColor(this.selectedItem.courseType))
        this.detailRow(T('所属学期'), this.currentTermLabel(), this.courseAttrColor(this.selectedItem.courseType))

        // 关闭按钮：材质走 MaterialButton 的 Toggle 承载层（普通 Button 直接挂材质真机不渲染）；
        // 底部矩形关闭按钮改红色（与考试页底部关闭按钮同款）：
        // 红底 + 沉浸光感（开启呈红玻璃观感）+ 文本系统黑白自适应。
        MaterialButton({
          btnRadius: 12,
          btnBg: '#DB5252',
          btnBlur: this.immersiveEffect ? BlurStyle.Thin : BlurStyle.NONE,
          btnBorderW: 1,
          btnBorderC: 'rgba(255,255,255,0.28)',
          btnMargin: { top: 18 },
          btnOnClick: () => {
            this.showSheet = false;
          }
        }) {
          Text(T('关闭'))
            .fontSize(15)
            // 红底上的文字黑白自适应（系统 font_primary 随深浅色切换）
            .fontColor($r('sys.color.font_primary'))
            .width('100%')
            .height(44)
            .textAlign(TextAlign.Center)
        }
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 24 })
    }
  }

  /** 课程属性配色（互不冲突）：必修=南医蓝 / 选修=天空蓝 / 实践=橙 / 其他=灰 */
  private courseAttrColor(courseType: string): string {
    if (courseType === '必修') {
      return '#0A66C2';
    }
    if (courseType === '选修') {
      return '#3B82F6';
    }
    if (courseType === '实践') {
      return '#FF9800';
    }
    return '#9E9E9E';
  }

  @Builder
  detailRow(label: string, value: string, dotColor: string) {
    Row() {
      // 课程属性色小圆点（与课程详情弹层风格一致）
      Column()
        .width(6)
        .height(6)
        .borderRadius(3)
        .backgroundColor(dotColor)
        .margin({ right: 10 })
      Text(label)
        .fontSize(13)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .width(72)
      Text(value)
        .fontSize(13)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 7, bottom: 7 })
  }

  @Builder
  termPickerSheet() {
    // 弹窗内容套 MaterialSheetPanel（同 detailSheet）：材质由 Toggle 承载层渲染，配套要求 bindSheet 显式透明底。
    // 高度随内容（FIT_CONTENT）→ panelFillHeight: false；内层 Column 的 20/8/24vp 内边距原样保留。
    // 关闭按钮由面板自绘（沉浸光感），替代系统 showClose。
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelFillHeight: false,
      panelTitle: T('选择学年-学期'), panelShowClose: true, panelOnClose: (): void => { this.showTermSheet = false; } }) {
    Column() {
      if (this.terms.length === 0) {
        Text(T('暂无可查询的学期'))
          .fontSize(13)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .width('100%')
          .textAlign(TextAlign.Center)
      } else {
        Scroll() {
          Column() {
            ForEach(this.terms, (term: TermInfo, index: number) => {
              // 学期行保留实色底：选中态完全靠实色背景（选中=品牌色 / 未选中=浅灰）表达，
              // 而沉浸光感材质会让出底色、把选中态吃掉，故此处不改为材质按钮。
              Row() {
                Text(term.label)
                  .fontSize(14)
                  .fontColor(this.selectedTermIndex === index ? $r('app.color.brand_on') : $r('app.color.text_primary'))
                  .layoutWeight(1)
                if (this.selectedTermIndex === index) {
                  Image($r('app.media.checkmark_circle'))
                    .width(16)
                    .height(16)
                    .fillColor($r('app.color.brand_on'))
                }
              }
              .width('100%')
              .height(46)
              .padding({ left: 16, right: 16 })
              .backgroundColor(this.selectedTermIndex === index ? $r('app.color.brand') : $r('app.color.bg_chip'))
              .borderRadius(10)
              .margin({ bottom: 8 })
              .onClick(() => {
                this.selectTerm(index);
              })
              // 智慧屏：学期行可获焦，否则遥控器换不了学期（成绩页就等于只有当前学期）
              .focusable(true)
              .focusOnTouch(false)
              .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
            }, (term: TermInfo) => term.id)
          }
          .width('100%')
        }
        .scrollBar(BarState.Off)
        .constraintSize({ maxHeight: 360 })
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 24 })
    }
  }

  /**
   * 工坊参数面板：逐门勾选要导出的课程。
   *
   * 用 Column + ForEach 而不是 List：面板外面已经有一层 Scroll（工坊提供），
   * List 套 Scroll 会抢滚动、还得写死高度（原来 height(320)，课程多少都是这个高度）。
   */
  @Builder
  exportParams() {
    Column() {
      Row() {
        Text(T('选择要放进图片里的课程'))
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.exportSelectAll ? T('清空') : T('全选'))
          .fontSize(12)
          .fontColor($r('app.color.brand'))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .border({ width: 1, color: $r('app.color.brand') })
          .borderRadius(12)
          .margin({ left: 10 })
          .maxLines(1)
          .onClick(() => { this.toggleExportAll(); })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 4, right: 4, top: 2, bottom: 6 })

      ForEach(this.sortedItems(), (item: ScoreItem) => {
        ExportCheckRow({
          title: item.courseName,
          desc: `${Number(item.credit).toFixed(1)}${T('学分')}${item.courseType.length > 0 ? ` · ${item.courseType}` : ''}`,
          trailing: SensitiveText.masked(item.scoreText, this.privacyRev),
          checked: this.isExportChecked(item.id),
          divider: true,
          onToggle: (): void => {
            this.toggleExportItem(item.id);
          }
        })
        // key 必须带勾选态：ArkUI 对已存在的 key 复用节点、不重跑生成器，
        // 而 `checked: this.isExportChecked(...)` 写在生成器里 ⇒ key 不含状态就永远显示旧勾选
      }, (item: ScoreItem) => `${item.id}_${this.isExportChecked(item.id) ? 'y' : 'n'}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 4, right: 4 })
  }

  /** 某门课程是否在导出勾选中（全选时视为已选） */
  private isExportChecked(id: string): boolean {
    if (this.exportSelectAll) {
      return true;
    }
    return this.exportSelectedIds.indexOf(id) >= 0;
  }

  build() {
    Stack() {
      Column() {
      ImmersiveShift({ shiftH: this.getUIContext().px2vp(this.topInsetPx) + 60, shiftZ: 2 }) {
        this.topBar()
      }
      if (this.isLandscape) {
        if (this.loading) {
          LoadingTip()
        } else if (this.currentTermScore() === null || this.currentTermScore()!.items.length === 0) {
          // 横屏空态：顶部让位顶栏 + 空态卡限宽 720vp 居中（平板/大屏横屏下不铺满整屏，与内容区一多适配一致）
          Column() {
            Column()
              .width('100%')
              .height(this.getUIContext().px2vp(this.topInsetPx) + 72)
            // MaterialCard 承载：宽度由外层限宽容器控制、18vp 圆角走 cardRadius；
            // 上下 40vp 内边距挂内部内容容器（承载层铺满整块卡片）。
            Column() {
              MaterialCard({
                cardWidth: '100%',
                cardRadius: 18,
                cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
                cardBlur: GlassMaterial.cardBlur(),
                cardBorderW: GlassMaterial.cardBorderWidth(),
                cardBorderC: GlassMaterial.borderColor(),
                cardShadow: GlassMaterial.cardShadowStyle()
              }) {
              Column() {
                EmptyTip({
                  ico: $r('app.media.data_icon'),
                  text: NetState.emptyText('本学期成绩尚未发布\n期末考试结束两周后可查询',
                    [DataStore.KEY_TERM_SCORES])
                })
              }
              .width('100%')
              .padding({ top: 40, bottom: 40 })
              }
            }
            .width('100%')
            .constraintSize({ maxWidth: 720 })
            .padding({ left: 16, right: 16 })
          }
          .width('100%')
          .height('100%')
          .backgroundColor(Color.Transparent)
        } else {
          this.scoreLandscape()
        }
      } else {
      // 成绩详情弹层挂在内层容器，与外层"选择学期"弹层分离（ArkUI 同组件多 bindSheet 只有最后一个生效）
      // 横屏/平板下内容限宽 720vp 并居中（一多适配）
      Column() {
        if (this.loading) {
          LoadingTip()
        } else {
          Row() {
            Refresh({ refreshing: $$this.refreshing }) {
            Scroll() {
              Column() {
                // 顶栏让位（随内容滚走）：初始内容位于悬浮渐变顶栏下方
                Column()
                  .width('100%')
                  .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
                // 离线提示：成绩是最"看起来应该实时"的一块，缺这条提示用户会以为
                // 「新出的分没同步过来」，或者把空态理解成"还没出分"
                if (!this.netOnline && !JwApi.USE_MOCK) {
                  OfflineBar({
                    detail: NetState.cacheAgeDetail([DataStore.KEY_TERM_SCORES], T('成绩')),
                    onAction: () => {
                      this.load(true);
                    }
                  })
                }
                if (this.currentTermScore() === null || this.currentTermScore()!.items.length === 0) {
                  // MaterialCard 承载：材质层在卡片内部底层，材质生效时卡片底色/磨砂/亮边/阴影让出；
                  // 原卡片上的 18vp 圆角走 cardRadius（原卡片无内边距，EmptyTip 自带留白）。
                  MaterialCard({
                    cardRadius: 18,
                    cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
                    cardBlur: GlassMaterial.cardBlur(),
                    cardBorderW: GlassMaterial.cardBorderWidth(),
                    cardBorderC: GlassMaterial.borderColor(),
                    cardShadow: GlassMaterial.cardShadowStyle()
                  }) {
                    EmptyTip({
                  ico: $r('app.media.data_icon'),
                  text: NetState.emptyText('本学期成绩尚未发布\n期末考试结束两周后可查询',
                    [DataStore.KEY_TERM_SCORES])
                })
                  }
              } else {
                this.statsCard()
                Row() {
                  Text(`共 ${this.currentTermScore()!.items.length} 门`)
                    .fontSize(16)
                    .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                  Text(this.sortByScore ? T('按绩点排序 ⇅') : T('默认排序 ⇅'))
                    .fontSize(12)
                    .fontColor($r('app.color.brand'))
                    .maxLines(1)
                    // 排序入口吃掉剩余宽度并右对齐：左侧门数文案在多语言下变长时，
                    // 不能让排序按钮被顶出卡片（Row 子组件 flexShrink 默认 0）
                    .layoutWeight(1)
                    .textAlign(TextAlign.End)
                    .onClick(() => {
                      this.sortByScore = !this.sortByScore;
                    })
                }
                .width('100%')
                .margin({ top: 4, bottom: 6 })

                // MaterialCard 承载：材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时卡片底色让出；
                // 原卡片上的 18vp 圆角走 cardRadius；左右 16vp 内边距（不对称）挂内部内容容器，间距不变。
                MaterialCard({
                  cardRadius: 18,
                  cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
                  cardBlur: GlassMaterial.cardBlur(),
                  cardBorderW: GlassMaterial.cardBorderWidth(),
                  cardBorderC: GlassMaterial.borderColor(),
                  cardShadow: GlassMaterial.cardShadowStyle()
                }) {
                Column() {
                  ForEach(this.sortedItems(), (item: ScoreItem, index: number) => {
                    Column() {
                      // 分隔线画在「本条之上」：按绩点/默认排序切换时列表会整体重排，
                      // 依赖「我是不是最后一条」判断会让同一门课在不同排序下缺线/多线。
                      if (index > 0) {
                        Divider()
                          .color($r('app.color.divider'))
                      }
                      this.scoreRow(item)
                    }
                  }, (item: ScoreItem) => item.id)
                }
                .width('100%')
                .padding({ left: 16, right: 16 })
                }

                this.calcInfoEntry()
              }
              // 底部预留悬浮底栏高度，避免最后一项成绩被遮挡
              Column()
                .height(100)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14 })
            }
            .width(DeviceForm.contentWOf(this.uiSizeClass))
            .constraintSize({ maxWidth: '100%' })
            .height('100%')
            .scrollBar(BarState.Off)
            .align(Alignment.Top)
            // 沉浸：顶栏跟着成绩列表滑走（key 唯一）
            .onScroll((_x: number, y: number) => { NavImmersive.onScrollStep(y); })
            .onScrollStop(() => { NavImmersive.onScrollStop(); })
            .onReachStart(() => { NavImmersive.revealFromEdge(); })
            .edgeEffect(EdgeEffect.Spring)
            // 中间层透明：不遮挡底层壁纸（卡片与文字为最上层）
            .backgroundColor(Color.Transparent)
            // 绩点计算方法网页挂在内层 Scroll（同组件多 bindSheet 仅最后一个生效，故与其他弹层分离）
            .bindSheet($$this.showWeb, this.webSheet(), {
              width: SheetUtil.sheetWidth(),
              preferType: SheetType.BOTTOM,
              height: SheetSize.LARGE,
              dragBar: false,
              backgroundColor: $r('app.color.bg_page'),
              title: { title: AppState.webTitle }
            })
            }
            .width(DeviceForm.contentWOf(this.uiSizeClass))
            .constraintSize({ maxWidth: '100%' })
            .height('100%')
            .onRefreshing(() => { this.onRefresh(); })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center) // 横屏/平板下成绩列表居中
        }
      }
      .width('100%')
      .layoutWeight(1)
      // 悬浮底栏模式下 Scroll 内容区延伸到屏幕底部，靠内容自身 bottom 预留空间
      // （网页弹层仍用不透明 bg_page——它承载的是 WebSurface 网页内容，不是材质面板，故不套 MaterialSheetPanel）
      .bindSheet($$this.showSheet, this.detailSheet(), {
        width: SheetUtil.sheetWidth(),
        preferType: SheetType.BOTTOM,
        height: SheetSize.FIT_CONTENT,
        dragBar: true,
        // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
        showClose: false,
        // 必须显式透明：BindOptions.backgroundColor 默认是 Color.White，
        // 而沉浸光感的视觉层级位于 backgroundColor **之下**，白底会把 MaterialSheetPanel 的材质整块盖住。
        backgroundColor: Color.Transparent,
        blurStyle: sheetBlurStyle()
      })
    }
    }
    .width('100%')
    .height('100%')
    // 背景透明：跟随全局壁纸/主题底色（与其它 Tab 一致）
    .backgroundColor(Color.Transparent)
    .bindSheet($$this.showTermSheet, this.termPickerSheet(), {
      width: SheetUtil.sheetWidth(),
      preferType: SheetType.BOTTOM,
      height: SheetSize.FIT_CONTENT,
      dragBar: true,
      // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
      showClose: false,
      // 同 detailSheet：显式透明底 + 材质模糊，否则默认白底会盖住 MaterialSheetPanel 的材质
      backgroundColor: Color.Transparent,
      blurStyle: sheetBlurStyle()
    })

      AntiPeepOverlay()

      // 导出工坊（全屏层）：参数 + 实时预览同屏，盖住顶栏与所有面板。
      // 不再用 bindSheet —— 本组件已有学期/详情两个 sheet，第三个会被"只有最后一个生效"吃掉。
      if (this.showExportSheet) {
        ExportStudio({
          title: T('导出成绩单'),
          filePrefix: this.exportFilePrefix(),
          rev: this.exportRev,
          hint: this.exportHint(),
          disabled: this.exportItems().length === 0,
          // 箭头包一层：未绑定的方法引用在离屏快照里 this 为 undefined（见 AcademicPage 同款注释）
          params: (): void => {
            this.exportParams();
          },
          card: (): void => {
            this.scoreExportCard();
          },
          onClose: (): void => {
            this.showExportSheet = false;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    // 灰字广播依赖登记：grayTick 变化触发整页重算 graySecondary/grayTertiary 文本色（恒真不改变视觉）
    .opacity(this.grayTick >= 0 ? 1 : 1)
  }

  /** 成绩导出卡片（挂载但离屏，供 getComponentSnapshot 快照生成图片）
   *  内容按导出选择面板勾选的课程渲染（默认全部）。 */
  @Builder
  scoreExportCard() {
    Column() {
      Text(this.currentTermLabel())
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
      Text(this.studentSubtitle())
        .fontSize(12)
        .fontColor(this.exportTintSoft())
        .margin({ top: 4 })
      Text(`平均分 ${this.calcAvgScore(this.exportItems()).toFixed(2)} · GPA ${this.calcGpa(this.exportItems()).toFixed(2)}`)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.exportTintAccent())
        .margin({ top: 12 })

      Divider()
        .color(this.exportTintLine())
        .margin({ top: 14, bottom: 10 })

      Column() {
        ForEach(this.exportItems(), (it: ScoreItem, idx: number) => {
          Row() {
            Text(it.courseName)
              .fontSize(13)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(`${ScoreMetricsCalc.numText(it.credit, 1)}学分`)
              .fontSize(11)
              .fontColor(this.exportTintSoft())
              .margin({ left: 8, right: 8 })
            Text(this.scoreDisplayText(it))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(it.score >= 0 && it.score < 60 ? '#FF9A9A' : '#8FF0C0')
          }
          .width('100%')
          .padding({ top: 6, bottom: 6 })
        }, (it: ScoreItem, idx: number) => `se${idx}_${it.id}`)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      // 底部署名：外观参数可关（ExportStyle），关掉后整行不渲染 ——
      // 用 if 而不是 opacity(0)：离屏渲染里透明节点仍占布局，会在底部留一条空白
      // ⚠ 判断用 exportSignOn（派生 getter），不要写 `if (this.exportSignRaw)` ——
      //   那是字符串，关掉时值是 '0'，非空字符串恒为真 ⇒ 开关怎么拨署名都在。
      if (this.exportSignOn) {
        Text(T('南依助手 · 成绩单'))
          .fontSize(10)
          .fontColor(this.exportTintFaint())
          .margin({ top: 14 })
      }
    }
    .width(360)
    .padding(this.exportPadH(20))
    .backgroundColor(this.exportTintBase())
    .borderRadius(this.exportRadius(16))
  }

  /** 成绩单展示文本（百分制取整，等级取原值） */
  private scoreDisplayText(it: ScoreItem): string {
    if (it.score >= 0) {
      return `${it.score.toFixed(0)}`;
    }
    return it.scoreText.length > 0 ? it.scoreText : '--';
  }

  /**
   * 超宽窗口的内容最大宽度；返回 '100%' 表示不限制。
   * 必须真读一次 this.uiSizeClass —— 静态值不在响应式依赖图里，不读就不重排。
   */
  private contentCap(): Length {
    const s: string = this.uiSizeClass;
    const cap: number = DeviceForm.contentMaxWidth();
    return cap > 0 ? cap : '100%';
  }

  @Builder
  scoreLandscape() {
    Column() {
      Row() {
        // 左列：统计卡随列一起滚动（修：统计卡固定占位过高时平板横屏下方列表区被挤没、整页无法滑动）
        Refresh({ refreshing: $$this.refreshing }) {
          Scroll() {
            Column() {
              this.statsCard()
              this.scoreListColumn(this.sortedItems().filter((_item: ScoreItem, i: number) => i % 2 === 0))
            }
            .width('100%')
            // 顶栏让位随内容滚走（与竖屏一致），底部预留悬浮底栏高度
            .padding({ left: 16, right: 8, top: this.getUIContext().px2vp(this.topInsetPx) + 86, bottom: 100 })
          }
          .layoutWeight(1)
          .height('100%')
          .scrollBar(BarState.Off)
          .align(Alignment.Top)
          .edgeEffect(EdgeEffect.Spring)
          .bindSheet($$this.showSheet, this.detailSheet(), {
            width: SheetUtil.sheetWidth(),
            preferType: SheetType.BOTTOM,
            height: SheetSize.FIT_CONTENT,
            dragBar: true,
            // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
            showClose: false,
            // 同竖屏成绩详情弹层：显式透明底 + 材质模糊（MaterialSheetPanel 才能透出材质）
            backgroundColor: Color.Transparent,
            blurStyle: sheetBlurStyle()
          })
        }
        .layoutWeight(1)
        .height('100%')
        .onRefreshing(() => { this.onRefresh(); })

        // 右列
        Refresh({ refreshing: $$this.refreshing }) {
          Scroll() {
            Column() {
              this.scoreListColumn(this.sortedItems().filter((_item: ScoreItem, i: number) => i % 2 === 1))
              this.calcInfoEntry()
            }
            .width('100%')
            .padding({ left: 8, right: 16, top: this.getUIContext().px2vp(this.topInsetPx) + 86, bottom: 100 })
          }
          .layoutWeight(1)
          .height('100%')
          .scrollBar(BarState.Off)
          .align(Alignment.Top)
          .edgeEffect(EdgeEffect.Spring)
        }
        .layoutWeight(1)
        .height('100%')
        .onRefreshing(() => { this.onRefresh(); })
      }
      .layoutWeight(1)
      .align(Alignment.Top)
    }
    .width('100%')
    .layoutWeight(1)
    .align(Alignment.Top)
    // 超宽窗口：两列各 layoutWeight(1) 平分全宽，2560 下每列 ~1280 → 收窄居中。
    // 竖屏分支自有 Scroll.width(720) + 外层 Row 居中，不受影响。
    .constraintSize({ maxWidth: this.contentCap() })
  }

  @Builder
  scoreListColumn(items: ScoreItem[]) {
    // MaterialCard 承载（横屏左右列各一张）：原 18vp 圆角走 cardRadius，左右 16vp 内边距挂内部内容容器。
    MaterialCard({
      cardRadius: 18,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle()
    }) {
    Column() {
      ForEach(items, (item: ScoreItem, idx: number) => {
        Column() {
          // 同上：分隔线压在「本条之上」，不依赖是否末条
          if (idx > 0) {
            Divider().color($r('app.color.divider'))
          }
          this.scoreRow(item)
        }
      }, (item: ScoreItem) => item.id)
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
    }
  }

  @Builder
  webSheet() {
    WebSurface()
  }
}
