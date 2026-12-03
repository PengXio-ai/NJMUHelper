/**
 * 首页：学期概览 + 今日课程 + 快捷入口 + 近期考试
 * 头部：简约白卡头像（真实证件照）+ 学号/学院/班级
 *
 * 卡片外观接入（移植自参考项目 miha_hm `components/MaterialCard.ets` + `pages/AppearanceSettingsPage.ets`）：
 *  - 卡片统一用 `MaterialCard` 承载，层级照抄参考：材质承载层在卡片内部、位于内容之下，
 *    材质生效时卡片自身的底色/磨砂/边框/阴影一并让出，因此每张卡片只有一层视觉
 *    （就是沉浸光感材质本身），不会出现「材质盖住卡片」或两层卡片；
 *  - 卡片间距：卡片与卡片之间的间距走 `MaterialCard` 的 `cardMargin`（迁移前挂在卡片自身的 margin），
 *    区块与区块之间的间距仍由外层 Column 的 margin 承载（原样保留）；
 *  - 卡片沾色：材质生效时由 `MaterialCard` 内部在材质**之上**铺一层沾色（材质不采样同 Stack 兄弟节点，
 *    所以沾色必须独立成层），非材质场景由 `cardSurface()` 直接返回沾色底；
 *  - 主题色流光 / 卡片流光触感：由 MaterialCard **内置流光**承担（跟手光斑 + 溢出光晕，
 *    与参考项目 miha_hm 完全同源）；首页曾用页面级流光层（128vp 光斑画在页面根 Stack，
 *    不受卡片圆角裁切导致「范围错误」），已删除统一走卡内流光；
 *  - 卡片内的小卡片 / 小胶囊按钮同样接入材质（对应参考 README「按钮的沉浸光感」）：
 *    成排的快捷入口小卡用 `MaterialCard` + `cardMaterialShadow: false`（挨得近，投影会在卡间叠成暗带）；
 *    胶囊小按钮用公共组件 `MaterialButton`（Toggle 承载层 + 内容，普通 Button 直接挂材质真机不渲染）；
 *    半模态弹窗内容用 `MaterialSheetPanel`，且 `bindSheet` 必须显式 `backgroundColor: Color.Transparent`。
 */
import { KeyCode } from '@kit.InputKit';
import { SheetUtil } from '../common/SheetUtil';
import { mediaquery } from '@kit.ArkUI';
import { JwApi } from '../api/JwApi';
import { HttpClient } from '../api/HttpClient';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { DataStore } from '../common/DataStore';
import { DateUtil } from '../common/DateUtil';
import { TermBase } from '../common/TermBase';
import { SectionUtil } from '../common/SectionUtil';
import { LogStore } from '../common/LogStore';
import { NetState } from '../common/NetState';
import { Theme } from '../common/ThemeUtil';
import { WallpaperTone } from '../common/WallpaperTone';
import { Immersive } from './common/Immersive';
// 玻璃质感（GlassMaterial）：按钮=玻璃胶囊 GlassCapsule / 卡片=玻璃卡片 GlassCard
// 卡片容器统一走 MaterialCard（材质承载层在卡片内容之下，见 view/common/MaterialCard.ets）
import { MaterialCard, MaterialSheetPanel } from './common/MaterialCard';
import { materialActive, sheetBlurStyle } from '../common/SystemMaterial';
import { MaterialCardLayer } from './common/MaterialCarrier';
import { MaterialButton } from './common/MaterialButton';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { CourseItem, ExamItem, NoticeItem, QuickEntry, TermInfo, TodayCourse } from '../model/Models';
import { NoticeCardItem, NoticePageData } from '../model/NoticeModels';
import { NewsApi } from '../api/NewsApi';
import { ECARD_FEN_NA, EcardApi } from '../api/EcardApi';
import { EcardBundle } from '../model/EcardModels';
import { LibApi } from '../api/LibApi';
import { LibBundleV2, LibLoanV2 } from '../model/LibModels';
import { NoticeFeed } from '../api/NoticeFeed';
import { NoticeApi } from '../api/NoticeApi';
import { TeachingCalendar } from '../model/TeachingCalendar';
import { BarTitle, EmptyTip, LoadingTip, SectionHeader, TagChip } from './common/UiKit';
import { HomeTitleBar } from './common/TabTitleBar';
import { WebSurface } from './WebSurface';
import { CHANGELOG_ALL, ChangelogItem } from '../common/Changelog';
import { ResponsiveUtil } from '../common/ResponsiveUtil';
import { DeviceForm } from '../common/DeviceForm';
import { NavImmersive } from '../common/NavImmersive';
import { Interact } from './common/Interact';
import { SensitiveText } from '../common/PrivacyShield';
import { T } from '../common/I18n';
import { briefTitle } from '../common/NoticeText';
import { SchoolCalendar } from '../common/SchoolCalendar';
import { FormRefresh } from '../form/FormRefresh';
import { AgentEntry } from './common/AgentEntry';

/** 下一次非今日课的预告（首页课程无课时展示） */
/** 校园服务两张卡的间距（vp） */
const CAMPUS_GAP: number = 12;
/**
 * 校园服务单卡高度（vp）。
 *
 * 以前这两张卡是 `aspectRatio(1)` 的正方形，边长随屏宽浮动到 232 —— 里面只有三行字，
 * 上下大片留白，看着像没排完的占位块。改成固定高度的宽扁卡后：
 * 三行（图标标题 / 大数字 / 副说明）刚好各占一段，小屏 166×124 ≈ 1.34 : 1，
 * 视觉上从"方块"变成"卡片"，高度也不再随屏幕宽度膨胀。
 */
const CAMPUS_CARD_H: number = 124;
/**
 * 两张卡整组的最大宽度（vp）。640 是两张 314 的卡 + 间距：
 * 横屏两列时单列可达 616，不限宽的话卡片会被拉成又扁又长的条。
 */
const CAMPUS_ROW_MAX: number = 640;

interface NextFutureCourse {
  course: CourseItem;
  weekdayLabel: string;
  weekTag: string;
  timeRange: string;
  /** 月日（如 "8月12日"），用于卡片显示具体日期 */
  dateLabel: string;
  /** 相对今天的天数：0=今天（点击后今日课表停在今天） */
  dayOffset: number;
}

/**
 * 版本更新内容弹窗：正文**左对齐**（系统 showDialog 的消息居中，不满足需求，改自绘）。
 * 数据经 @Link 由宿主注入，open() 前赋值即可。
 *
 * 高度必须封顶：这个弹窗早期完全没有约束，条目一多（2.10.15 那条有 25 项）竖排下来
 * 比屏幕还高，`知道了` 按钮被顶到屏幕外 —— 弹窗关不掉，整台手机像被"填满"。
 * 现在正文走 Scroll + maxHeight，标题与按钮永远在屏内。
 */
@CustomDialog
struct UpdateContentDialog {
  /** 界面语言版本号：切换语言后重建，避免对话框文案滞后 */
  @StorageProp('langRev') langRev: number = 0;
  /** 主题色：更新按钮的实底走 Theme.colorOf（深色模式自动取深色档） */
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 窗口高度（vp）：正文上限按它算，平板/折叠屏摊开后不会浪费，小屏也不会溢出 */
  @StorageProp('uiWinH') uiWinH: number = 0;
  controller?: CustomDialogController;
  @Link titleText: string;
  @Link lines: string[];

  /**
   * 正文最大高度（vp）。
   * 留出标题行 + 「查看全部」+ 按钮 + 内外边距约 180~220vp，其余给正文；
   * 下限 140 保证极端小屏也至少能看 4~5 条（多了就滚）。
   */
  private bodyMax(): number {
    const h: number = this.uiWinH > 0 ? this.uiWinH : 780;
    return Math.max(140, Math.round(h * 0.62) - 200);
  }

  build() {
    Column({ space: 12 }) {
      Row() {
        Text(this.titleText)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.lines.length > 0) {
          Text(T('{0} 项', `${this.lines.length}`))
            .fontSize(10)
            .fontColor('#0A66C2')
            .backgroundColor('#0A66C21A')
            .height(18)
            .padding({ left: 6, right: 6 })
            .borderRadius(9)
            .textAlign(TextAlign.Center)
            .margin({ left: 8 })
            .flexShrink(0)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Scroll() {
        Column({ space: 6 }) {
          ForEach(this.lines, (line: string) => {
            Text(`· ${line}`)
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .textAlign(TextAlign.Start)
          }, (line: string) => line)
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }
      .width('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Auto)
      .scrollBarWidth(3)
      .edgeEffect(EdgeEffect.Spring)
      .constraintSize({ maxHeight: this.bodyMax() })

      // 只看最新一版不过瘾时给个入口（弹窗装不下全部历史，也不该装）
      Text(T('查看全部更新日志 ›'))
        .fontSize(12)
        .fontColor('#0A66C2')
        .width('100%')
        .textAlign(TextAlign.Center)
        .padding({ top: 2, bottom: 2 })
        .onClick(() => {
          this.controller?.close();
          AppState.stack.pushPath({ name: Const.ROUTE_CHANGELOG });
        })

      Button(T('知道了'))
        .fontSize(14)
        .fontColor(Theme.onBrand())
        .backgroundColor(Theme.colorOf(this.themeColor))
        .width('100%')
        .height(38)
        .borderRadius(10)
        .onClick(() => {
          this.controller?.close();
        })
    }
    .padding(20)
    .borderRadius(16)
    .backgroundColor($r('app.color.bg_card'))
    .width('82%')
  }
}

@Component
export struct HomeView {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  /** 灰字覆盖响应（grayTextMode/grayTextColor 变化时触发本页重渲染，取值经 GlassMaterial 读取） */
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  /** 灰字广播依赖登记：声明不进表达式=假订阅（实证），根容器 opacity 恒真表达式才真正登记 */
  @StorageProp('grayTick') grayTick: number = 0;
  /** 玻璃档位（weak/mid/strong）：仅用于档位切换时触发本页重渲染（取值经 GlassMaterial 静态方法） */
  @StorageProp('glassLevel') glassLevel: string = 'strong';
  /** 通透程度（0~100 滑条）：材质风格/磨砂与底色透明度联动（实时切换） */
  @StorageProp('glassStrength') glassStrength: number = 70;
  @StorageProp('subtitleColor') subtitleColor: string = '';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 壁纸亮度（顶栏文字自适应用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageLink('showAvatar') showAvatar: boolean = false;
  // ── 移植自参考项目的卡片外观开关（@StorageProp：开关变化即时触发本页重渲染）──
  /** 卡片沾色：卡片底色混入 10% 主题色 */
  @StorageProp('cardTint') cardTint: boolean = false;
  /** 主题色流光 / 卡片流光触感：由 MaterialCard 内部订阅（cardGlowTouch / immersivePressGlow），本页不再跟踪 */
  @State todayCourses: TodayCourse[] = [];
  @State nextClass: TodayCourse | null = null;
  @State exams: ExamItem[] = [];
  @State notices: NoticeItem[] = [];
  @State currentWeek: number = 0;
  @State loading: boolean = true;
  @State photo: string = '';
  @State isLandscape: boolean = false;
  /** 窗口档位（超宽窗口上限宽用）：订阅而非现测，拖动窗口宽度才会重排 */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  /** 窗口列数（平板竖屏 / 折叠展开也给两列）：变化时重算布局 */
  @StorageProp('uiColumns') @Watch('applyLayout') uiColumns: number = 1;
  /** 疏密档：矮屏（折叠内屏横屏、手机横屏）收紧垂直留白，阔直板/平板放宽 */
  @StorageProp('uiDensity') uiDensity: string = 'normal';
  @State teachingCal: TeachingCalendar | null = null;
  /**
   * 顶栏沉浸状态已迁走（2.10.13）：顶栏抽成 `view/common/TabTitleBar` 的 HomeTitleBar，
   * 它自己订阅 `navProgress` 跟手平移，本页不再持有 barHidden / homeBarsHidden。
   * 旧实现是「布尔 + animateTo 260ms」的跳变，与跟手的底栏两个速度，看着像卡了一下。
   */
  /** 日历月份 Swiper 当前页（自绘页码指示器用） */
  @State calPageIndex: number = 0;
  /**
   * 首页「通知公告」卡数据（四源归并：教务 + 学校官网 + 学工处 + 科研院，取最新 4 条）。
   * 与通知中心共用 NoticeFeed 的实现，但**各持一个实例** —— 首页只要 4 条，
   * 通知中心要往下翻很多页，共用实例会让首页的预取队列被翻页逻辑消费掉。
   */
  @State feedNotices: NoticeCardItem[] = [];
  private noticeFeed: NoticeFeed = new NoticeFeed();
  @State showWebSheet: boolean = false;

  /**
   * 防窥遮罩盖不住 bindSheet（SDK 层级：OverlayManager < BindSheet / Dialog / Toast），
   * 所以遮罩出现时要把敏感弹层收掉。这里只关「内嵌教务网页」这一个 ——
   * 日历编辑器 / 学期选择不含敏感数据，且用户可能正在输入，关掉会丢数据。
   */
  @StorageProp('peepHidden') @Watch('onPeepHidden') peepHidden: boolean = false;

  private onPeepHidden(): void {
    if (this.peepHidden) {
      this.showWebSheet = false;
    }
  }
  // 学期选择（首页顶栏 + 全局设置）
  @State terms: TermInfo[] = [];
  @State selectedTermIndex: number = 0;
  @State showTermSheet: boolean = false;
  // 日历：Swiper 左右滑动查看月份
  @State calDefaultMonth: number = 0;
  // 日历自定义：开学日（按学期存，与课程表共用同一份数据）/ 结束日 / 学期标题（空 = 用校历解析值）
  @State customTermStart: string = '';
  @State customTermEnd: string = '';
  @State customSemesterLabel: string = '';
  @State labelInput: string = '';
  @State showCalEditor: boolean = false;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖（静态函数内读 AppStorage 不登记），
   *  fwValue 声明即订阅（custom 模式调数值时触发本页重渲染） */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  // 课程无课时：随机鼓励文案 + 下次课预告
  @State randomRestText: string = '';
  @State nextFutureCourse: NextFutureCourse | null = null;
  /** 订阅 refreshAll 广播：登录后 refreshAll 完成会 setOrCreate 此值，触发本页从缓存重载数据
   *  （修复「首页不显示」：refreshAll 成功但 HomeView 的 loadData 已在缓存为空时跑完，数据没回填） */
  @Watch('onRefreshStatusChanged') @StorageProp('dataRefreshStatus') refreshStatus: Record<string, Object> = {};
  /** 会话过期标记（HttpClient 检测到登录页响应时置真）：驱动顶栏「登录已过期 · 重登」提示 */
  @StorageProp('sessionExpired') sessionExpiredFlag: boolean = false;
  /** 网络是否可用（EntryAbility 的网络监听维护；驱动"无网"与"会话过期"两种离线提示的区分） */
  @StorageProp('netOnline') netOnline: boolean = true;
  /**
   * 一卡通数据版本号（`EcardApi.loadAll` 写完缓存后自增）。
   * 首页与一卡通二级页共用同一份缓存：二级页里查完回来，首页余额卡必须立刻跟上，
   * 所以这里订阅版本号后从缓存重读，而不是各拉自己的数据（一卡通登录要人工作答验证码，
   * 首页**不该**自己发起登录/查询）。
   */
  @Watch('onEcardRev') @StorageProp('ecardRev') ecardRev: number = 0;
  /** 「隐藏敏感数字」开关版本号（余额/欠款打码，见 SensitiveText） */
  @StorageProp('privacyRev') privacyRev: number = 0;
  /** 在线保活定时器（前台每 8 分钟轻量请求一次，维持教务会话活跃） */
  private keepAliveTimer: number = -1;
  /** 下一节课倒计时的分钟级时钟（每分钟刷新一次，页面销毁时清理） */
  private clockTimer: number = -1;
  /** 「等待会话就绪」轮询的定时器句柄（-1 表示无） */
  private sessionTimer: number = -1;
  /** 组件是否已销毁：置位后所有在途回调直接退出，不再碰 @State */
  private disposed: boolean = false;
  /** 当前分钟数（0:00 起）：countdownText 读它，因此每分钟变化都会触发重渲染 */
  @State nowMin: number = DateUtil.minutesOfNow();
  @State refreshing: boolean = false;
  /**
   * 一卡通缓存整包（首页余额卡）。`null` = 还没查询过 → 卡片显示「点按查询」。
   * 整包替换而非改字段：`@State` 对深层属性赋值的通知不可靠（`this.bundle.hist = ...` 曾不刷新）。
   */
  @State ecardBundle: EcardBundle | null = null;
  /** 图书馆快照（首页方卡）：只留派生数字，不把整包（含几百条历史）塞进 @State */
  @State libReady: boolean = false;
  @State libLoanNum: number = 0;
  @State libOverdueNum: number = 0;
  /** 最近到期日（MM-DD，空串 = 没有未逾期的借阅）：图书馆卡第三行显示「11-20 到期」 */
  @State libDueDay: string = '';
  /**
   * 图书馆「缓存内容」版本号——只在 LibApi.saveCache / clearDataCache / clearCache 自增。
   * ⚠ 不能复用 `libRev`：图书馆页订阅它并会 refresh()，refresh 又写缓存，
   * 在 saveCache 里广播 libRev 就是「保存→广播→刷新→再保存」的死循环。
   */
  @Watch('onLibCardRev') @StorageProp('libCardRev') libCardRev: number = 0;
  onSwitchTab: (index: number) => void = () => {
  };
  private landscapeListener: mediaquery.MediaQueryListener | null = null;
  /** 窗口宽度断点监听（PC 窗口缩放时切换布局） */
  private wideListener: mediaquery.MediaQueryListener | null = null;
  /** 当前窗口是否横向 / 是否宽 ≥ 600vp（两者组合出布局判定） */
  private landscapeMq: boolean = false;
  private wideMq: boolean = false;

  /**
   * 卡片底色（作为 MaterialCard 的 cardBg 传入）：
   * - 沉浸光感材质生效 → **透明**（让卡片内部承载层的材质来渲染，材质优先级高于原有底色/模糊/边框）；
   * - 卡片沾色开启 → 混入 10% 主题色的卡片底（移植自参考项目「卡片沾色」）；
   * - 光感开启但材质不可用 → 半透明玻璃底（配 cardBlur 出毛玻璃）；
   * - 光感关闭 → 原纯色卡片（可读性优先）。
   *
   * 注：材质生效时 MaterialCard 会把该底色与磨砂一并让出（行内再判一次），
   * 这里返回透明只是保证「非材质分支」与承载层的取值一致。
   */
  private cardSurface(): ResourceColor {
    if (materialActive()) {
      // 材质生效：底色让出；沾色由 MaterialCard 承载层内部的「沾色层」压在材质之上呈现
      return Color.Transparent;
    }
    if (this.cardTint) {
      return AppearanceStore.cardBackground(this.isDarkMode, this.themeColor);
    }
    if (!this.immersiveEffect) {
      return $r('app.color.bg_card');
    }
    return GlassMaterial.cardSurface(this.isDarkMode);
  }

  /** 页面级触摸跟踪已删除：流光统一由 MaterialCard 内置实现（对齐参考项目） */

  /**
   * 卡片底色（作为 MaterialCard 的 cardBg 传入）。
   * 卡片阴影不再单独下发：MaterialCard 的 cardShadow 默认即「无阴影」（与原 cardShadow() 一致）。
   */
  private cardBgColor(): ResourceColor {
    return this.cardSurface();
  }

  /** 卡片内子层（子卡片/子块）底色：光感开启时同步半透明，避免不透明子块挡住毛玻璃 */
  private subBg(orig: ResourceColor): ResourceColor {
    if (!this.immersiveEffect) {
      return orig;
    }
    return GlassMaterial.surface(this.isDarkMode);
  }

  /** 页面出现：加载数据并监听横竖屏 */
  /** 版本更新弹窗数据（@Link 注入自绘弹窗） */
  @State updateTitle: string = '';
  @State updateLines: string[] = [];
  updateDialog: CustomDialogController = new CustomDialogController({
    builder: UpdateContentDialog({ titleText: $updateTitle, lines: $updateLines }),
    autoCancel: false,
    customStyle: true
  });

  aboutToAppear(): void {
    // 版本更新提示：每个版本在更新后**首次进首页**弹一次，内容直接引用更新日志最新一条
    // （无需随版本手动改弹窗文案）；弹过即记录版本号，之后不再打扰。
    // 自绘弹窗（正文左对齐，绿色按钮），替代消息居中的系统 showDialog。
    const latest: ChangelogItem = CHANGELOG_ALL[0];
    if (DataStore.getLastSeenVersion() !== latest.version) {
      DataStore.setLastSeenVersion(latest.version);
      this.updateTitle = `已更新到 v${latest.version}`;
      this.updateLines = latest.items;
      this.updateDialog.open();
    }
    // 功能浏览模式优先用 AppState.mockCurrentWeek > 0 指定的周次，确保所有功能有数据
    if (AppState.mockCurrentWeek > 0) {
      this.currentWeek = AppState.mockCurrentWeek;
    } else {
      this.currentWeek = DateUtil.weekOfTerm(AppState.term, new Date());
      // 兜底：学期边界（开学前/期末后）weekOfTerm 可能返回 0，周次 0 匹配不到任何课
      // → 首页误显"当前没课了"，故夹到 [1, 30]
      if (this.currentWeek < 1) {
        this.currentWeek = 1;
      } else if (this.currentWeek > 30) {
        this.currentWeek = 30;
      }
    }
    this.calDefaultMonth = this.computeCurrentMonth();
    this.calPageIndex = this.calInitialIndex();
    this.loadTermCustom();
    this.randomRestText = this.pickRestText();
    this.listenLandscape();
    this.startKeepAlive();
    this.startClock();
    this.disposed = false;
    // 别的页面改完数据（考试增删改 / 课程覆盖）→ 已挂载的首页立即跟着重算，
    // 不注册的话 Tabs 保活下 aboutToAppear 不会重跑，首页会一直显示旧数据。
    AppState.registerDataListener('home', (kind: string) => {
      if (kind === AppState.DATA_EXAM || kind === AppState.DATA_COURSE) {
        this.refreshFromCache();
      }
    });
    this.loadEcardCard();
    this.loadLibCard();
    this.loadData();
  }

  /** 页面消失：注销监听 */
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
    this.stopKeepAlive();
    this.stopClock();
    AppState.unregisterDataListener('home');
    // 标记已销毁并掐断"等待会话就绪"的轮询链
    this.disposed = true;
    if (this.sessionTimer !== -1) {
      clearTimeout(this.sessionTimer);
      this.sessionTimer = -1;
    }
  }

  /**
   * 启动在线保活：前台每 8 分钟轻量请求一次通知接口，维持教务/云课堂会话活跃，
   * 避免长时间停留首页后会话静默过期导致"点开就要求重登"。
   * 已过期时改为触发一次自动恢复（CASTGC → 账号密码），无感续期。
   */
  private startKeepAlive(): void {
    this.stopKeepAlive();
    this.keepAliveTimer = setInterval(() => {
      if (JwApi.USE_MOCK) {
        return;
      }
      if (AppState.sessionExpired) {
        HttpClient.resetNetworkCache();
        JwApi.autoRecoverIfNeeded();
        return;
      }
      // 轻量保活：只碰通知接口（缓存命中/单飞去重，开销小），失败静默
      HttpClient.resetNetworkCache();
      // force = true：保活的目的就是「碰一下服务器」，被 TTL 短路掉就失去意义了
      JwApi.getNotices(true).catch((_e: Object) => {
        // ignore
      });
    }, 8 * 60 * 1000);
  }

  private stopKeepAlive(): void {
    if (this.keepAliveTimer >= 0) {
      clearInterval(this.keepAliveTimer);
      this.keepAliveTimer = -1;
    }
  }

  /**
   * 分钟级时钟：让「下一节课 25 分钟后」这类文案自己走字，不用等下拉刷新。
   * 每分钟顺带重算一次 nextClass，保证"即将开始 → 进行中 → 已结束"的切换及时。
   */
  private startClock(): void {
    this.stopClock();
    this.nowMin = DateUtil.minutesOfNow();
    this.clockTimer = setInterval(() => {
      this.nowMin = DateUtil.minutesOfNow();
      if (this.todayCourses.length > 0) {
        this.nextClass = this.firstUnfinished(this.todayCourses);
      }
    }, 60 * 1000);
  }

  private stopClock(): void {
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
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

  /**
   * 两列判定。宽 ≥ 600vp 就两列，不再要求横向——
   * 平板竖屏（800×1280）与折叠屏展开态本该两列，旧口径把它们当手机单列，
   * 一屏只放得下两张卡且两侧空着。窗口未测量时退回 mediaquery 兜底。
   */
  private applyLayout(): void {
    if (this.uiColumns >= 2) {
      this.isLandscape = true;
      return;
    }
    this.isLandscape = this.wideMq;
  }

  /** 等待冷启动会话恢复完成（AppState.sessionReady；服务大厅登录时 Index 先桥接新教务系统再置 true）
   *  上限 8s：缓存/内置校历已在前置块秒开，网络数据晚到可后台覆盖，不必让用户等 15s */
  private waitSessionReady(): Promise<void> {
    return new Promise<void>((resolve) => {
      if (AppState.sessionReady || this.disposed) {
        resolve();
        return;
      }
      let waited: number = 0;
      const check: () => void = () => {
        if (this.disposed) {
          this.sessionTimer = -1;
          resolve();
          return;
        }
        waited += 200;
        if (AppState.sessionReady || waited > 8000) {
          this.sessionTimer = -1;
          resolve();
          return;
        }
        this.sessionTimer = setTimeout(() => {
          check();
        }, 200);
      };
      check();
    });
  }

  /**
   * 只读本地缓存重算首页卡片（不联网、不改 loading）。
   *
   * 用在「别的页面改了数据」的场景：考试增删改、课程调课/停课之后，首页的
   * 「今日课程 / 下一节课 / 近期考试」必须立刻跟着变。只读缓存是有意的 ——
   * 这类局部改动已经在写盘时写入缓存，再打一次网络既慢又会把界面刷成空档。
   */
  private refreshFromCache(): void {
    if (this.disposed) {
      return;
    }
    try {
      const courses: CourseItem[] = JwApi.loadCachedCourses();
      if (courses.length > 0) {
        this.todayCourses = this.pickToday(courses);
        this.nextClass = this.firstUnfinished(this.todayCourses);
        this.nextFutureCourse = this.findNextFutureCourse(courses, AppState.term);
      }
      this.exams = this.pickComingExams(JwApi.loadCachedExams());
    } catch (e) {
      LogStore.log('首页', '数据联动', '刷新失败', LogStore.errorOf(e as Object));
    }
  }

  private async loadData(waitSession: boolean = true, force: boolean = false): Promise<void> {
    // 学期版本快照：任何一次 await 之后都可能已被切走学期，回来先比对一次再写 @State
    const rev: number = AppState.termRev;
    // ★ 缓存秒开块放最前（不依赖任何异步等待）：课表/考试/消息/内置校历立即渲染，
    //   即使 waitSessionReady 卡 15s、getTerms 失败、任一接口挂起，首页也绝不白屏空转
    const cachedCourses: CourseItem[] = JwApi.loadCachedCourses();
    if (cachedCourses.length > 0) {
      this.todayCourses = this.pickToday(cachedCourses);
      this.nextClass = this.firstUnfinished(this.todayCourses);
      this.nextFutureCourse = this.findNextFutureCourse(cachedCourses, AppState.term);
      this.randomRestText = this.pickRestText();
    }
    // 考试与通知**不能**挂在「有没有课」上：寒暑假、新学期空课表、只补考不排课的时候，
    // 课表是空的但考试和公告都在。之前这两句被塞在上面的 if 里，课表一空，
    // 首页「近期考试 / 通知」就整块空白地等网络回来 —— 看着像数据丢了。
    this.exams = this.pickComingExams(JwApi.loadCachedExams());
    this.notices = JwApi.loadCachedNotices().slice(0, 3);
    if (this.teachingCal === null) {
      this.teachingCal = JwApi.builtinCal();
    }
    // 通知公告：先用教务落盘缓存顶上（冷启动第一帧就有内容，不必等四个源都回来）
    this.seedFeedFromCache();
    if (cachedCourses.length > 0 || this.teachingCal !== null) {
      this.loading = false;
    }
    // 头像：先读缓存，再独立拉取（不依赖课表/考试成功，避免被前面接口失败跳过）
    const cachedPhoto: string = JwApi.loadCachedPhoto();
    if (cachedPhoto.length > 0) {
      this.photo = cachedPhoto;
    }
    // 日志：记录缓存秒开结果（含下一节课是否命中，便于定位「下一节课不显示」）
    LogStore.log('首页', '缓存秒开', cachedCourses.length > 0 ? '命中' : '无缓存',
      `课表${cachedCourses.length}节 今日课${this.todayCourses.length}节 下一节=${this.nextClass !== null ? this.nextClass.course.name : '无'} 当前周=${this.currentWeek}`);
    // 冷启动会话恢复中（服务大厅登录：Index 正在用 CASTGC 重新桥接"新教务系统"）：
    // 等待就绪后再取数，避免用旧教务会话导致数据拉取失败（最多等 15s 兜底）。
    // 下拉刷新（waitSession=false）时跳过等待：会话早已就绪，再等 15s 只会让刷新圈空转。
    if (waitSession) {
      await this.waitSessionReady();
    }
    if (rev !== AppState.termRev || this.disposed) {
      // 等待期间切了学期或页面已销毁：本次请求链作废，由新的 loadData 接管
      return;
    }
    // ★ 学期列表 / 课表 / 考试 / 消息四接口**同时**发起（2.5.5）：
    // 原写法先 await getTerms() 再启动另外三个，等于白等一个 RTT。
    // 四者互不依赖（都只用 AppState.term.id），并行后总耗时≈最慢一个。各自容错，互不阻断。
    const taskTerms: Promise<TermInfo[]> = JwApi.getTerms()
      .catch((_e: Object): TermInfo[] => []);
    const taskCourses: Promise<CourseItem[]> = JwApi.getCoursesSmart(AppState.term.id, force)
      .catch((_e: Object): CourseItem[] => []);
    const taskExams: Promise<ExamItem[]> = JwApi.getExams(AppState.term.id)
      .catch((_e: Object): ExamItem[] => []);
    const taskNotices: Promise<NoticeItem[]> = JwApi.getNotices(force)
      .catch((_e: Object): NoticeItem[] => []);

    // 学期列表（顶栏选择用）：容错化，失败不再阻塞后续刷新链路
    try {
      const termList: TermInfo[] = await taskTerms;
      if (rev === AppState.termRev && !this.disposed) {
        this.terms = termList;
        for (let i: number = 0; i < termList.length; i++) {
          if (termList[i].id === AppState.term.id) {
            this.selectedTermIndex = i;
            break;
          }
        }
      }
    } catch (e) {
      LogStore.log('首页', '学期列表', '加载失败', LogStore.errorOf(e as Object));
    }
    // 日志调试：记录本地操作（先用缓存秒开）与实际反馈（网络刷新结果）
    LogStore.log('首页', '消息加载', '开始',
      `缓存课表${cachedCourses.length}节 考试${this.exams.length}门 通知${this.notices.length}条`);

    const courses: CourseItem[] = await taskCourses;
    if (rev !== AppState.termRev || this.disposed) {
      return;
    }
    // ★ 网络返回空时回退缓存兜底：首次真实登录时 refreshAll（登录回调）与 loadData（挂载）并发，
    //   getCoursesSmart 可能因 coursesFetchedToday 短路或时序竞态返回空，此时再读一次缓存确保首页有数据
    let finalCourses: CourseItem[] = courses;
    if (finalCourses.length === 0) {
      finalCourses = JwApi.loadCachedCourses();
    }
    if (finalCourses.length > 0) {
      this.todayCourses = this.pickToday(finalCourses);
      this.nextClass = this.firstUnfinished(this.todayCourses);
      this.nextFutureCourse = this.findNextFutureCourse(finalCourses, AppState.term);
      this.randomRestText = this.pickRestText();
      LogStore.log('首页', '课表', '刷新成功',
        `${finalCourses.length}节 今日课${this.todayCourses.length}节 下一节=${this.nextClass !== null ? this.nextClass.course.name : '无'}`);
    } else {
      LogStore.log('首页', '课表', '刷新失败', '返回空且无缓存');
    }
    const exams: ExamItem[] = await taskExams;
    if (exams.length > 0) {
      this.exams = this.pickComingExams(exams);
    } else {
      // 考试空 → 回退缓存（refreshAll 并发写入场景）
      const cachedExams2: ExamItem[] = JwApi.loadCachedExams();
      if (cachedExams2.length > 0) {
        this.exams = this.pickComingExams(cachedExams2);
      }
    }
    const notices: NoticeItem[] = await taskNotices;
    if (rev !== AppState.termRev || this.disposed) {
      return;
    }
    if (notices.length > 0) {
      this.notices = notices.slice(0, 3);
      LogStore.log('首页', '消息', '刷新成功', `${notices.length}条`);
    } else {
      // 消息空 → 回退缓存（refreshAll 并发写入场景）
      const cachedNotices2: NoticeItem[] = JwApi.loadCachedNotices();
      if (cachedNotices2.length > 0) {
        this.notices = cachedNotices2.slice(0, 3);
        LogStore.log('首页', '消息', '回退缓存', `${cachedNotices2.length}条`);
      }
    }
    // 获取状态提示：若课表仍为空（缓存无 + 网络失败），提示用户可稍后重试
    if (this.todayCourses.length === 0 && this.nextClass === null && cachedCourses.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: T('数据获取失败，请稍后下拉刷新重试'), duration: 2000 });
    }
    // ★ 校历 + 通知公告并行（原为串行两次 await，总耗时翻倍）；各自独立容错，互不阻塞
    const pCal: Promise<TeachingCalendar | null> = JwApi.getTeachingCalendar()
      .catch((_e: Object): TeachingCalendar | null => null);
    const pFeed: Promise<NoticeCardItem[]> = this.loadFeedNotices();
    const cal: TeachingCalendar | null = await pCal;
    if (cal !== null) {
      this.teachingCal = cal;
    }
    const fn: NoticeCardItem[] = await pFeed;
    if (rev !== AppState.termRev || this.disposed) {
      return;
    }
    if (fn.length > 0) {
      this.feedNotices = fn;
    }
    // 头像：不阻塞主链路（getPhoto 读超时 60s），后台静默拉取
    if (!JwApi.USE_MOCK) {
      JwApi.getPhoto().then((p: string) => {
        if (p.length > 0) {
          this.photo = p;
        }
      }).catch((_e: Object) => {
        // ignore
      });
    }
    // 解除首屏 loading（无缓存场景也依赖此行；有缓存时已在前置块提前解除）
    this.loading = false;
  }

  /** refreshAll 完成后广播回调：从缓存重载课表/考试/消息回填 UI（修复「首页不显示」） */
  private onRefreshStatusChanged(): void {
    // ★ 异常隔离：此回调由 AppStorage.setOrCreate 同步触发，抛出的异常会反向冒泡到
    //   refreshAll 的 catch（曾因节次越界导致每次刷新都被记为失败、首页永远填不上数据），
    //   故整体兜底，任何渲染期异常都不得影响数据层。
    try {
      this.refillFromCache();
    } catch (e) {
      LogStore.log('首页', '刷新广播', '回填异常', LogStore.errorOf(e as Object));
    }
  }

  /** 从缓存回填首页数据（课表/考试/消息/周次） */
  private refillFromCache(): void {
    // 周次兜底：异常场景下 currentWeek 可能为 0（周次 0 匹配不到任何课 → 误显"当前没课了"）
    if (this.currentWeek < 1) {
      this.currentWeek = DateUtil.weekOfTerm(AppState.term, new Date());
      if (this.currentWeek < 1) {
        this.currentWeek = 1;
      }
    }
    // 仅在当前无数据时才从缓存回填（避免覆盖用户正在进行的操作/最新网络结果）
    const cachedCourses: CourseItem[] = JwApi.loadCachedCourses();
    if (cachedCourses.length > 0) {
      this.todayCourses = this.pickToday(cachedCourses);
      this.nextClass = this.firstUnfinished(this.todayCourses);
      this.nextFutureCourse = this.findNextFutureCourse(cachedCourses, AppState.term);
      this.randomRestText = this.pickRestText();
    }
    const cachedExams: ExamItem[] = JwApi.loadCachedExams();
    if (cachedExams.length > 0) {
      this.exams = this.pickComingExams(cachedExams);
    }
    const cachedNotices: NoticeItem[] = JwApi.loadCachedNotices();
    if (cachedNotices.length > 0) {
      this.notices = cachedNotices.slice(0, 3);
    }
    this.loading = false;
    LogStore.log('首页', '刷新广播', '回填缓存',
      `课表${cachedCourses.length}节 今日课${this.todayCourses.length}节 消息${this.notices.length}条`);
  }

  /** 下拉刷新：重新加载首页全部数据 */
  private async onRefresh(): Promise<void> {
    // 下拉刷新会回滚到顶部：恢复顶栏/底栏显示
    this.restoreBars();
    // 用户主动刷新 → 重新探测网络（此前可能判定无网，恢复后应重新走网络）
    HttpClient.resetNetworkCache();
    try {
      // force = true：用户明确要刷新，课表也要绕过"当天已拉过"的短路
      await this.loadData(false, true);
      // 一卡通只读快照：有会话才静默重查，无会话直接跳过（不打断用户过验证码）
      await this.refreshEcardCard();
    } catch (e) {
      LogStore.log('首页', '下拉刷新', '异常', LogStore.errorOf(e as Object));
    } finally {
      // 兜底：无论成功失败、是否卡在会话等待，都确保刷新圈停止（修复下拉刷新一直转圈）
      this.refreshing = false;
    }
  }

  /** 今日所在自然月（yyyymm，用于日历默认展示） */
  private computeCurrentMonth(): number {
    const d: Date = new Date();
    return d.getFullYear() * 100 + (d.getMonth() + 1);
  }

  /** 课程无课时随机鼓励文案（三选一） */
  private pickRestText(): string {
    const opts: string[] = [T('好好休息吧~'), T('放松一下吧~'), T('做自己想做的事吧！')];
    return opts[Math.floor(Math.random() * opts.length)];
  }

  /**
   * 寻找今天之后最近的一节课（用于"无课时下次课预告"）。
   * 1) 当前周 weekday > 今天 weekday（今天的课已全部结束，视为"今天没课了"，从明天起找）
   * 2) 否则后续周 weekday 升序
   */
  private findNextFutureCourse(courses: CourseItem[], term: TermInfo): NextFutureCourse | null {
    const todayW: number = DateUtil.weekdayOf(new Date());
    // 周次兜底：学期边界 weekOfTerm 可能返回 0，此前会因 weeks.includes(0) 全 false 而永远查不到下次课
    const cwRaw: number = DateUtil.weekOfTerm(term, new Date());
    const cw: number = cwRaw < 1 ? (this.currentWeek > 0 ? this.currentWeek : 1) : cwRaw;
    const nowMin: number = DateUtil.minutesOfNow();
    // 1) 当前周，今天及之后
    for (let w: number = todayW; w <= 7; w++) {
      for (const c of courses) {
        if (c.weekday === w && c.weeks.includes(cw)) {
          // 今天的课必须还没结束；明天及之后的课直接命中
          if (w === todayW) {
            const endMin: number = SectionUtil.endMinCurrent(c.endSection);
            if (nowMin > endMin) {
              continue;
            }
          }
          const dt: Date = DateUtil.dateOfWeekDay(term, cw, w);
          return {
            course: c,
            weekdayLabel: Const.WEEK_SHORT[w - 1],
            weekTag: T('本周'),
            timeRange: SectionUtil.rangeTextCurrent(c.startSection, c.endSection),
            dateLabel: DateUtil.formatCn(dt),
            dayOffset: DateUtil.diffDays(new Date(), dt)
          };
        }
      }
    }
    for (let wk: number = cw + 1; wk <= term.totalWeeks; wk++) {
      for (let w: number = 1; w <= 7; w++) {
        for (const c of courses) {
          if (c.weekday === w && c.weeks.includes(wk)) {
            const dt: Date = DateUtil.dateOfWeekDay(term, wk, w);
            return {
              course: c,
              weekdayLabel: Const.WEEK_SHORT[w - 1],
              weekTag: `第 ${wk} 周`,
              timeRange: SectionUtil.rangeTextCurrent(c.startSection, c.endSection),
              dateLabel: DateUtil.formatCn(dt),
              dayOffset: DateUtil.diffDays(new Date(), dt)
            };
          }
        }
      }
    }
    return null;
  }

  /**
   * 切换学期（全局设置）。调用 JwApi.setTerm 同步 JwApi.term + AppState.term + 持久化，
   * 重新拉首页数据（currentWeek/今日/下次课/通知/校历）。其他页（课表/成绩/考试）下次进页时自动按新 term 加载。
   */
  private async selectTerm(index: number): Promise<void> {
    if (index < 0 || index >= this.terms.length || index === this.selectedTermIndex) {
      this.showTermSheet = false;
      return;
    }
    const term: TermInfo = this.terms[index];
    this.selectedTermIndex = index;
    this.showTermSheet = false;
    // 单次切换 + 单次广播：早先"临时切到另一学期再切回"的两连横跳会让课表页/成绩页
    // 各触发两轮重载（多花一倍请求，且中间态会闪一次空列表），此处不再需要。
    JwApi.setTerm(term);
    AppState.notifyTermSwitched();
    this.currentWeek = DateUtil.weekOfTerm(term, new Date());
    // 学期变更：重新读取该学期的自定义开学日等设置
    this.loadTermCustom();
    // 学期变更：清空旧数据并重新拉取
    this.todayCourses = [];
    this.nextClass = null;
    this.nextFutureCourse = null;
    this.exams = [];
    this.notices = [];
    // 通知公告与学期无关（四源都是按发布日期，不分学期），但沿用同一处清空以保持刷新语义一致
    this.feedNotices = [];
    this.noticeFeed.reset('');
    this.teachingCal = null;
    this.loading = true;
    await this.loadData();
  }

  /** 从课表中筛选今日课程并按节次排序 */
  private pickToday(courses: CourseItem[]): TodayCourse[] {
    const weekday: number = DateUtil.weekdayOf(new Date());
    const nowMin: number = DateUtil.minutesOfNow();
    const list: TodayCourse[] = [];
    for (const c of courses) {
      if (c.weekday === weekday && c.weeks.includes(this.currentWeek)) {
        // 节次取分钟统一走 DateUtil 夹取版本：课表存在第 16-17 节等超出作息表的课程，
        // 直接 Const.SECTIONS[c.startSection-1] 会取到 undefined 并在 @Watch 回填里抛异常，
        // 导致每次刷新都失败、首页数据永远填不上（日志实测 Cannot read property start of undefined）
        const startMin: number = SectionUtil.startMinCurrent(c.startSection);
        const endMin: number = SectionUtil.endMinCurrent(c.endSection);
        list.push({
          course: c,
          timeRange: SectionUtil.rangeTextCurrent(c.startSection, c.endSection),
          finished: nowMin > endMin,
          ongoing: nowMin >= startMin && nowMin <= endMin
        });
      }
    }
    list.sort((a: TodayCourse, b: TodayCourse) => a.course.startSection - b.course.startSection);
    return list;
  }

  /** 今日最早一节未结束的课程（进行中或尚未开始） */
  private firstUnfinished(list: TodayCourse[]): TodayCourse | null {
    for (const c of list) {
      if (!c.finished) {
        return c;
      }
    }
    return null;
  }

  /** 距离下一节课开始的倒计时文案 */
  private countdownText(item: TodayCourse): string {
    if (item.ongoing) {
      return T('进行中');
    }
    const startMin: number = SectionUtil.startMinCurrent(item.course.startSection);
    const diff: number = startMin - this.nowMin;
    if (diff <= 0) {
      return T('即将开始');
    }
    const h: number = Math.floor(diff / 60);
    const m: number = diff % 60;
    if (h <= 0) {
      return `${m} 分钟后`;
    }
    return `${h} 小时${m > 0 ? ` ${m} 分` : ''}后`;
  }

  /** 从考试列表中筛选近期（未来）考试 */
  private pickComingExams(exams: ExamItem[]): ExamItem[] {
    const today: Date = new Date();
    const list: ExamItem[] = [];
    for (const e of exams) {
      if (DateUtil.diffDays(today, DateUtil.parse(e.date)) >= 0) {
        list.push(e);
      }
    }
    list.sort((a: ExamItem, b: ExamItem) => DateUtil.parse(a.date).getTime() - DateUtil.parse(b.date).getTime());
    return list.slice(0, 2);
  }

  /** 根据当前时段返回问候语（早上好/下午好等） */
  private greeting(): string {
    const h: number = new Date().getHours();
    if (h < 6) {
      return T('夜深了');
    }
    if (h < 12) {
      return T('早上好');
    }
    if (h < 14) {
      return T('中午好');
    }
    if (h < 19) {
      return T('下午好');
    }
    return T('晚上好');
  }

  /** 快捷入口图标（按 key 分配，单色 SVG 随主题色渲染） */
  private quickEntryIcon(key: string): Resource {
    if (key === 'today') {
      return $r('app.media.calendar');
    }
    if (key === 'exam') {
      return $r('app.media.exam_arrange');
    }
    if (key === 'score') {
      return $r('app.media.doc_text_badge_magnifyingglass');
    }
    if (key === 'room') {
      return $r('app.media.map_badge_local');
    }
    if (key === 'cloud') {
      return $r('app.media.cloud_class');
    }
    // 一卡通 / 图书馆已不在快捷入口里（改为首页方卡，直接用 wallet / book 资源）
    return $r('app.media.data_icon');
  }

  /** 首页功能入口点击分发（跳转对应页面） */
  private onEntryTap(key: string): void {
    if (key === 'today') {
      AppState.stack.pushPath({ name: Const.ROUTE_TODAY_SCHEDULE });
    } else if (key === 'score') {
      // 成绩查询：学业情况页内的二级页面，直接推入
      AppState.stack.pushPath({ name: Const.ROUTE_SCORE });
    } else if (key === 'exam') {
      AppState.stack.pushPath({ name: Const.ROUTE_EXAM });
    } else if (key === 'room') {
      // 教室查询（空教室/空闲教室）
      AppState.stack.pushPath({ name: Const.ROUTE_EMPTY_ROOM });
    } else if (key === 'jw') {
      // 教务系统：应用内 WebView 打开（复用全局会话 Cookie）
      AppState.webUrl = Const.WEB_PORTAL_URL;
      AppState.webTitle = T('教务系统');
      AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
    } else if (key === 'cloud') {
      // 云课堂（智教云：我的课程 / 课堂实录 / 通知）
      AppState.stack.pushPath({ name: Const.ROUTE_CLOUD_CLASS });
    } else {
      // 兜底：Const.QUICK_ENTRIES 里的 key 必须都接上分支，
      // 新增入口忘了接会走到这里，提示而不是静默无反应
      this.getUIContext().getPromptAction().showToast({ message: T('该功能将在接入教务接口后开放') });
    }
  }

  /**
   * 首页滚动喂入（下滑推走顶栏与底栏，上滑拉回）。
   *
   * 参数是 `Scroll.onScroll` 的 yOffset —— 按 SDK 定义它是**相对上一帧的位移量**
   * （`scroll.d.ts`：`yOffset: Vertical offset relative to the previous frame`，
   * 正数＝内容往上翻），所以走 `onScrollStep()` 直接当增量用。
   * **千万不能送进 `onScrollOffset()`**（那是 List/Web 的绝对偏移入口）：
   * 每帧位移再求一次差＝二阶差分，进度原地摆动，顶栏和底栏只会抖、藏不起来（2.10.13 报障）。
   *
   * 竖屏一个 Scroll、横屏/平板是左右两列各一个，**都喂同一条增量通道即可**：
   * 增量天生与容器无关，不再需要各列各一个 key（同一时刻只有一列在滚）。
   *
   * 顶栏与底栏**共用同一个进度**（2.10.13 起）：顶栏组件自己订阅 `navProgress`
   * 跟手平移，本页一句话都不用写。此前是「底栏跟手、顶栏布尔 + 220ms 动画」，
   * 同一个手势两个速度，观感就是顶栏慢半拍。
   */
  private handleHomeScroll(dy: number): void {
    NavImmersive.onScrollStep(dy);
  }

  /** 退出首页/刷新时恢复顶栏与底栏显示 */
  private restoreBars(): void {
    NavImmersive.show(false);
  }

  /** 学期选择弹层（全局设置）—— 与课程表页 termPickerSheet 完全同构 */
  @Builder
  termPickerSheet() {
    // 弹窗内容套 MaterialSheetPanel：材质由 Toggle 承载层渲染，bindSheet 必须显式透明底（见外层选项）。
    // SheetSize.FIT_CONTENT（高度随内容）→ panelFillHeight: false；内层 20/8/24vp 内边距原样保留。
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelFillHeight: false, panelTitle: T('选择学年-学期'), panelShowClose: true, panelOnClose: (): void => { this.showTermSheet = false; } }) {
      Column() {
        if (this.terms.length === 0) {
          Text(T('暂无可选学期'))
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
            .backgroundColor(this.selectedTermIndex === index ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'))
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

  /**
   * 离线 / 会话过期提示条。
   *
   * 改版要点（2.10.21，原来是一条橙底+白字的单行胶囊）：
   *  ① 原来「离线」小标签 + 文案 + 按钮挤在一行，长文案（含数据年龄）会被压成两行，
   *     把按钮顶到边缘、整条高度忽高忽低；现在改成「色条 + 两行文字 + 右侧按钮」，
   *     文案区自己吃权重，按钮宽度固定，任何语种都不会互相挤。
   *  ② 原配色是整条实心橙/实心灰，压在壁纸与卡片之间非常抢眼（首页最重要的信息是课程）。
   *     现在改成浅底 + 1px 描边 + 左侧 3vp 状态色条：重量降到"提示"级别，但一眼仍能认出。
   *  ③ 两种状态（没网 / 会话过期）用标题与按钮文案区分，不再让用户读副文案才明白。
   */
  @Builder
  sessionBanner() {
    Row() {
      // 左侧状态色条：橙 = 要重登，灰 = 只要等网络
      Column()
        .width(3)
        .height(18)
        .borderRadius(2)
        .backgroundColor(this.netOnline ? $r('app.color.state_warn') : $r('app.color.text_tertiary'))
        .margin({ top: 2 })

      Column() {
        Text(this.bannerTitle())
          .fontSize(12)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor(this.netOnline ? $r('app.color.state_warn') : $r('app.color.text_secondary'))
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.bannerText())
          .fontSize(11)
          .lineHeight(15)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 10 })

      // 主行动按钮：真正的行动入口，必须始终完整可见（不参与任何挤压）
      Text(this.netOnline ? T('重新登录') : T('重试'))
        .fontSize(11)
        .fontColor($r('app.color.brand'))
        .padding({ left: 11, right: 11, top: 5, bottom: 5 })
        .border({ width: 1, color: $r('app.color.brand') })
        .borderRadius(11)
        .margin({ left: 10 })
        .onClick(() => {
          if (this.netOnline) {
            this.onReloginClick();
          } else {
            this.retryOnline();
          }
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 12, right: 10, top: 10, bottom: 10 })
    .borderRadius(12)
    .backgroundColor($r('app.color.bg_chip'))
    .border({ width: 1, color: $r('app.color.divider') })
    .margin({ bottom: 12 })
  }

  /** 离线条标题：一句话说清"现在是什么状态" */
  private bannerTitle(): string {
    return this.netOnline ? T('登录已过期') : T('当前处于离线状态');
  }

  /**
   * 离线提示的副文案。
   *
   * 必须区分"没网"和"会话过期"：两者的可行动作完全不同（一个等网络、一个重登），
   * 而且改前只有会话过期这一种提示，真断网时首页**什么都不显示**，
   * 用户看到的是空白列表，会以为应用坏了（见 common/NetState.ets 文件头）。
   */
  private bannerText(): string {
    // 首次安装 + 从没联过网：本机根本没有"上次同步的数据"，说"显示上次同步的数据"是假的
    // （用户会去找那份不存在的数据）。这种情况直接告诉他联网后会自动拉。
    if (!this.netOnline
      && NetState.neverSynced([DataStore.KEY_COURSES, DataStore.KEY_EXAMS, DataStore.KEY_TERM_SCORES])) {
      return T('联网后会自动获取课表、成绩与考试安排');
    }
    const base: string = this.netOnline
      ? T('点「重新登录」恢复同步，当前为上次同步的数据')
      : T('显示上次同步的数据，网络恢复后会自动刷新');
    const age: string = NetState.cacheAgeText();
    return age.length > 0 ? `${base} · ${T('数据更新于')} ${age}` : base;
  }

  /** 无网状态下点「重试」：重置网络探测缓存后强制重拉一轮（网络恢复监听也会自动触发一次） */
  private retryOnline(): void {
    HttpClient.resetNetworkCache();
    JwApi.lastRefreshReset();
    JwApi.refreshAll(true).catch(() => {
      // ignore
    });
  }

  @Builder
  avatarCard() {
    // 头像卡片（MaterialCard 承载：材质层是卡片内部底层，材质生效时卡片底色让出）：
    // showAvatar 仅控制圆形头像的显示/隐藏，姓名等其余信息始终显示
    MaterialCard({
      cardRadius: 16,
      cardBg: this.cardBgColor(),
      cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      cardBorderW: GlassMaterial.borderWidth(),
      cardBorderC: GlassMaterial.borderColor()
    }) {
      Row() {
        if (this.showAvatar) {
        if (this.photo.length > 0) {
          Image(AppState.photoDataUrl(this.photo))
            .width(52)
            .height(52)
            .borderRadius(26)
            .objectFit(ImageFit.Cover)
            .backgroundColor(this.subBg($r('app.color.bg_chip'))).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
        } else if (JwApi.USE_MOCK) {
          // 功能浏览模式：使用内置的演示头像（南小医）
          Image($r('app.media.mock_avatar'))
            .width(52)
            .height(52)
            .borderRadius(26)
            .objectFit(ImageFit.Cover)
            .backgroundColor(this.subBg($r('app.color.bg_chip'))).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
        } else {
          Text(AppState.avatarText())
            .fontSize(17)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor(Theme.colorOf(this.themeColor))
            .width(52)
            .height(52)
            .borderRadius(26)
            .backgroundColor(this.subBg($r('app.color.bg_chip'))).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
            .textAlign(TextAlign.Center)
        }
      }

      Column() {
        Text(`${AppState.displayName()}，${this.greeting()}`)
          .fontSize(17)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.subtitleText())
          .fontSize(12)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ top: 4 })
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .margin({ left: this.showAvatar ? 12 : 0 })
      .layoutWeight(1)

      Blank()

      // 南依助手入口：问候语右侧一个小圆图标。
      // ⚠ 视觉是我们的 SVG，**点击接收方是官方 `AgentEntry`**（内部 FunctionComponent）——
      //   官方组件的外形只有 CIRCLE / CAPSULE / ICON_ABOVE_TITLE 三档，换不掉它自己的图标，
      //   所以叠一层：底层 SVG 负责好看，上层官方组件负责「点一下由系统拉起小艺」。
      //   官方组件不可用（未配 agentId / 非手机平板 / 系统前置态不满足）时它自己不渲染，
      //   这时点击落到外层 Stack —— 只给一句说明，绝不假装能用。
      Stack() {
        Image($r('app.media.ic_agent'))
          .width(22)
          .height(22)
          .objectFit(ImageFit.Contain)
          .fillColor(Theme.colorOf(this.themeColor))
          .hitTestBehavior(HitTestMode.None)
        AgentEntry({ entryMode: 'icon' })
      }
      .width(40)
      .height(40)
      .borderRadius(20)
      .backgroundColor(this.subBg($r('app.color.bg_chip')))
      .alignContent(Alignment.Center)
      .margin({ left: 8 })
      .onClick(() => {
        // 正常路径点击被上层官方组件吃掉，走不到这里。能走到这里只有两种「进不去小艺」的局面：
        //  ① `Const.AGENT_ID` 为空 —— 还没从平台取到智能体 ID（2.10.46 起已填，属兜底）；
        //  ② 探测判定不可用 —— 非手机平板，或系统前置态不满足
        //     （未登录华为账号 / 未同意小艺隐私协议 / 无网）。
        // ② 里「无网」是可以再试一次的，所以文案区分开：别把可恢复的说成不可恢复。
        if (Const.AGENT_ID.length === 0) {
          this.getUIContext().getPromptAction().showToast({ message: T('南依助手智能体还没接通') });
          return;
        }
        this.getUIContext().getPromptAction().showToast({ message: T('小艺暂时打不开，请稍后再试') });
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding(16)
    }
  }

  /** 学生名字下方的副标题：学号 · 学院 · 班级（仅展示存在的字段） */
  private subtitleText(): string {
    const sid: string = AppState.studentId();
    const college: string = AppState.profile !== null ? AppState.profile.college : '';
    const cls: string = AppState.profile !== null ? AppState.profile.className : '';
    const parts: string[] = [];
    if (sid.length > 0) {
      parts.push(sid);
    }
    if (college.length > 0) {
      parts.push(college);
    }
    if (cls.length > 0) {
      parts.push(cls);
    }
    return parts.join(' · ');
  }

  @Builder
  todayCard() {
    Column() {
      Row() {
        Divider()
          .vertical(true)
          .strokeWidth(3)
          .color(Theme.colorOf(this.themeColor))
          .height(14)
          .margin({ right: 8 })
        Text(T('下一节课'))
          .fontSize(16)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
        Blank()
        if (this.todayCourses.length > 0) {
          Text(this.nextClass === null ? T('今日课程已结束') : T('今日 {0} 节', this.todayCourses.length))
            .fontSize(12)
            .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
        }
      }
      .width('100%')

      // 卡片主体（"下一节课"标题单独在卡片外显示）
      // MaterialCard 承载：材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时卡片底色让出
      MaterialCard({
        cardRadius: 18,
        cardBg: this.cardBgColor(),
        cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
        cardBorderW: GlassMaterial.borderWidth(),
        cardBorderC: GlassMaterial.borderColor(),
        // 标题行与卡片之间原有 12vp（迁移前挂在标题行上的 margin）→ 改由卡片的外边距承载
        cardMargin: { top: 12 }
      }) {
      Column() {
      if (this.todayCourses.length === 0) {
        // 无今日课时：当前没课了哦！ + 随机鼓励文案 + 下次课预告（点击跳课程表打开详情）
        Column() {
          // 两段之间留一个空格：中文「哦！」后面直接接文案没问题，西语/俄语的感叹号后必须断开
          Text(`${T('当前没课了哦！')} ${this.randomRestText.length > 0 ? this.randomRestText : T('好好休息吧~')}`)
            .fontSize(13)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .textAlign(TextAlign.Center)
            .width('100%')
          if (this.nextFutureCourse !== null) {
            // 下次课子卡（卡片内部的子卡）：同样接入材质承载（Toggle 承载层 + 内容）。
            // 关掉材质自带投影——小卡挨得近时投影会在卡间缝隙里叠成暗带（参考 README「卡片迁移约定」）
            MaterialCard({
              cardRadius: 16,
              cardDirection: FlexDirection.Row,
              cardMaterialShadow: false,
              cardBg: this.subBg($r('app.color.bg_chip')),
              cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
              cardBorderW: GlassMaterial.borderWidth(),
              cardBorderC: GlassMaterial.borderColor(),
              cardShadow: GlassMaterial.capsuleShadow(),
              // 标题内容与子卡之间原有 12vp 上边距 → 改由卡片外边距承载
              cardMargin: { top: 12 }
            }) {
            Row() {
              // 左侧竖条：下次课 三个字竖排
              Column() {
                Text('下').fontSize(13).fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium)).fontColor(Theme.colorOf(this.themeColor))
                Text('次').fontSize(13).fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium)).fontColor(Theme.colorOf(this.themeColor))
                Text('课').fontSize(13).fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium)).fontColor(Theme.colorOf(this.themeColor))
              }
              .padding(10)
              .backgroundColor(this.subBg(Theme.rgba(Theme.colorOf(this.themeColor), 0.12))).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)
              .borderRadius({ topLeft: 16, bottomLeft: 16 })

              // 右侧主体：课程名+地点 居中
              Column() {
                Text(this.nextFutureCourse.course.name)
                  .fontSize(18)
                  .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .textAlign(TextAlign.Center)
                  .width('100%')
                Text(this.nextFutureCourse.course.location)
                  .fontSize(11)
                  .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                  .textAlign(TextAlign.Center)
                  .width('100%')
                  .margin({ top: 6 })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Center)
              .padding({ left: 8, right: 8, top: 12, bottom: 12 })
              .border({ width: { right: 1 }, color: $r('app.color.divider') })

              // 最右侧：日期 + 时间（与桌面卡片"X月X日"对齐）
              Column() {
                Text(this.nextFutureCourse.dateLabel)
                  .fontSize(11)
                  .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                  .fontColor(Theme.colorOf(this.themeColor))
                  .textAlign(TextAlign.Center)
                Text(this.nextFutureCourse.timeRange)
                  .fontSize(11)
                  .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                  .fontColor($r('app.color.text_primary'))
                  .textAlign(TextAlign.Center)
                  .margin({ top: 3 })
              }
              .padding({ left: 10, right: 12 })
              .justifyContent(FlexAlign.Center)
            }
            .width('100%')
            // 点击「下次课」子卡：进今日课表并**直接翻到那一天**
            // （那节课不在今天，落在今天这一页只会显示"今日无课"，等于没跳）
            .onClick(() => {
              AppState.todayScheduleDayOffset = this.nextFutureCourse !== null
                ? this.nextFutureCourse.dayOffset : 0;
              AppState.stack.pushPath({ name: Const.ROUTE_TODAY_SCHEDULE });
            })
            }
          }
        }
        .width('100%')
      } else if (this.nextClass === null) {
        Column() {
          Row() {
            Text('🎉')
              .fontSize(26)
              .margin({ right: 12 })
            Column() {
              Text(T('今日课程已全部结束'))
                .fontSize(16)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor($r('app.color.text_primary'))
              Text(T('今天共 {0} 节课，辛苦啦', this.todayCourses.length))
                .fontSize(12)
                .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                .margin({ top: 4 })
            }
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .padding({ top: 8, bottom: 8 })
          if (this.nextFutureCourse !== null) {
            // 下次课子卡（与上一分支同款）：材质承载 + 关掉材质自带投影
            MaterialCard({
              cardRadius: 16,
              cardDirection: FlexDirection.Row,
              cardMaterialShadow: false,
              cardBg: this.subBg($r('app.color.bg_chip')),
              cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
              cardBorderW: GlassMaterial.borderWidth(),
              cardBorderC: GlassMaterial.borderColor(),
              cardShadow: GlassMaterial.capsuleShadow(),
              cardMargin: { top: 12 }
            }) {
            Row() {
              Column() {
                Text('下').fontSize(13).fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium)).fontColor(Theme.colorOf(this.themeColor))
                Text('次').fontSize(13).fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium)).fontColor(Theme.colorOf(this.themeColor))
                Text('课').fontSize(13).fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium)).fontColor(Theme.colorOf(this.themeColor))
              }
              .padding(10)
              .backgroundColor(this.subBg(Theme.rgba(Theme.colorOf(this.themeColor), 0.12))).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)
              .borderRadius({ topLeft: 16, bottomLeft: 16 })

              Column() {
                Text(this.nextFutureCourse.course.name)
                  .fontSize(18)
                  .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .textAlign(TextAlign.Center)
                  .width('100%')
                Text(this.nextFutureCourse.course.location)
                  .fontSize(11)
                  .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                  .textAlign(TextAlign.Center)
                  .width('100%')
                  .margin({ top: 6 })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Center)
              .padding({ left: 8, right: 8, top: 12, bottom: 12 })
              .border({ width: { right: 1 }, color: $r('app.color.divider') })

              Column() {
                Text(this.nextFutureCourse.dateLabel)
                  .fontSize(11)
                  .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                  .fontColor(Theme.colorOf(this.themeColor))
                  .textAlign(TextAlign.Center)
                Text(this.nextFutureCourse.timeRange)
                  .fontSize(11)
                  .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                  .fontColor($r('app.color.text_primary'))
                  .textAlign(TextAlign.Center)
                  .margin({ top: 3 })
              }
              .padding({ left: 10, right: 12 })
              .justifyContent(FlexAlign.Center)
            }
            .width('100%')
            // 点击「下次课」子卡：进今日课表并直接翻到那节课所在的那天（同上一分支）
            .onClick(() => {
              AppState.todayScheduleDayOffset = this.nextFutureCourse !== null
                ? this.nextFutureCourse.dayOffset : 0;
              AppState.stack.pushPath({ name: Const.ROUTE_TODAY_SCHEDULE });
            })
            }
          }
        }
        .width('100%')
      } else {
        Row() {
          Column() {
            Text(this.nextClass!.timeRange.split('-')[0])
              .fontSize(14)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor($r('app.color.text_primary'))
            Text(this.nextClass!.timeRange.split('-')[1])
              .fontSize(11)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
              .margin({ top: 2 })
          }
          .width(48)
          .alignItems(HorizontalAlign.Start)

          Column() {
            Circle()
              .width(8)
              .height(8)
              .fill(this.nextClass!.ongoing ? Theme.colorOf(this.themeColor) : Const.COURSE_FG[this.nextClass!.course.colorIndex])
          }
          .width(20)
          .margin({ top: 6 })

          Column() {
            Row() {
              Text(this.nextClass!.course.name)
                .fontSize(18)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              if (this.nextClass!.ongoing) {
                TagChip({ text: T('进行中'), color: $r('app.color.brand_on'), bg: Theme.colorOf(this.themeColor) })
              } else {
                TagChip({
                  text: this.countdownText(this.nextClass!),
                  color: $r('app.color.accent_orange'),
                  bg: $r('app.color.bg_chip')
                })
              }
            }
            .width('100%')

            Row() {
              // 上课地点：地图定位图标（南医蓝）
              Image($r('app.media.map_badge_local'))
                .width(13)
                .height(13)
              Text(this.nextClass!.course.location)
                .fontSize(12)
                .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                .margin({ left: 4 })
                .constraintSize({ maxWidth: '32%' })
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              // 授课教师：人像图标（南医蓝）
              Image($r('app.media.portrait'))
                .width(13)
                .height(13)
                .margin({ left: 12 })
              Text(this.nextClass!.course.teacher)
                .fontSize(12)
                .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                .margin({ left: 4 })
                // 多教师（逗号分隔）常见 20+ 字：吃掉剩余宽度并省略，右侧「第 x-y 节」保持贴边
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Blank()
              Text(T('第 {0}-{1} 节', this.nextClass!.course.startSection, this.nextClass!.course.endSection))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .width('100%')
            .margin({ top: 6 })
          }
          .layoutWeight(1)
          .padding({ left: 6 })
        }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          // 点击「下一节课」主体：进今日课表（这节就是今天那一页里正在上 / 即将上的课），
          // 不再切到整周课表弹详情 —— 用户想看的首先是"今天剩下什么课"。
          .onClick(() => {
            AppState.todayScheduleDayOffset = 0;
            AppState.stack.pushPath({ name: Const.ROUTE_TODAY_SCHEDULE });
          })
        }
      }
      .width('100%')
      .padding(16)
      }
    }
    .width('100%')
  }

  @Builder
  quickEntries() {
    Column() {
      SectionHeader({ title: T('快捷入口'), action: '', onAction: () => {} })
      // 快捷入口卡（实色底）
      // MaterialCard 承载：材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时卡片底色让出
      MaterialCard({
        cardRadius: 18,
        cardBg: this.cardBgColor(),
        cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
        cardBorderW: GlassMaterial.borderWidth(),
        cardBorderC: GlassMaterial.borderColor()
      }) {
      Column() {
      Grid() {
        ForEach(Const.QUICK_ENTRIES, (item: QuickEntry) => {
          GridItem() {
            Column() {
              // 快捷入口小卡（成排）：材质承载 + 内容，与首页大卡同源。
              // 挨得近的小卡必须关掉材质自带投影（cardMaterialShadow: false），
              // 否则投影会在卡间缝隙里叠成一条暗带（参考 README「卡片迁移约定」）。
              MaterialCard({
                cardWidth: '94%',
                cardRadius: 14,
                cardDirection: FlexDirection.Row,
                cardMaterialShadow: false,
                cardBg: this.subBg($r('app.color.bg_chip')),
                cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
                cardBorderW: GlassMaterial.borderWidth(),
                cardBorderC: GlassMaterial.borderColor(),
                cardOnClick: () => {
                  this.onEntryTap(item.key);
                }
              }) {
                Row() {
                  // 快捷入口图标（单色 SVG，随主题色渲染）：按 key 分配
                  Image(this.quickEntryIcon(item.key))
                    .width(22)
                    .height(22)
                    .objectFit(ImageFit.Contain)
                    .fillColor(Theme.colorOf(this.themeColor))
                  Text(item.title)
                    .fontSize(14)
                    .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                    .fontColor($r('app.color.text_primary'))
                    .margin({ left: 8 })
                    // 四列网格在 360vp 屏上每格仅 ~76vp（图标 22 + 间距 8 已吃掉 30），
                    // 「教室查询」这类四字标签没有上限就会被卡片右边缘硬切
                    .constraintSize({ maxWidth: '62%' })
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .width('100%')
                // 最小高度而非固定高度：德语/俄语等长文案可换行而不被裁掉
                .constraintSize({ minHeight: 48 })
                .justifyContent(FlexAlign.Center)
              }
            }
          }
          // 智慧屏/键盘：快捷入口可获焦，遥控器「确定」直接打开
          .focusable(true)
          .focusOnTouch(false)
          // 焦点框：不加这一行，遥控器按方向键时屏幕上没有任何变化，
          // 用户根本不知道"现在选中的是哪个入口"（focusable 只负责能获焦，不负责画出来）
          .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
          .onKeyEvent((event: KeyEvent) => {
            if (event.type === KeyType.Down &&
              (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_DPAD_CENTER)) {
              this.onEntryTap(item.key);
              return true;
            }
            return false;
          })
        }, (item: QuickEntry) => item.key)
      }
        .columnsTemplate('1fr 1fr')
        .width('100%')
        .padding({ top: 6, bottom: 6 })
      }
      .width('100%')
      // 行高交给内容（列模板决定列数），下界 176 保持三行观感：
      // 原先写死 176 + rowsTemplate '1fr 1fr 1fr'，长语言下文案会被压成一行的省略号
      .constraintSize({ minHeight: 176 })
      .padding({ left: 16, right: 16 })
      }
    }
    .width('100%')
  }

  // ─────────────────────── 一卡通（首页余额卡）───────────────────────

  /** 从缓存读一卡通整包（秒开；没有缓存就保持 null → 卡片显示「点按查询」） */
  private loadEcardCard(): void {
    // null 也照写：「清除缓存」后卡片要退回「点按查询」，不能继续挂着旧数字
    this.ecardBundle = EcardApi.loadCached();
  }

  /** 一卡通数据版本号变化（二级页查完/清缓存）：从缓存重读，不重复发请求 */
  private onEcardRev(): void {
    this.loadEcardCard();
  }

  /**
   * 下拉刷新：有会话就静默重查一次；无会话/失败直接返回，不弹任何提示。
   *
   * 首页**绝不**在这里触发一卡通登录：老系统登录要人工作答算术验证码，
   * 放在下拉刷新里必然打断用户。登录只发生在二级页（用户明确点「登录并查询」时）。
   */
  private async refreshEcardCard(): Promise<void> {
    try {
      const b: EcardBundle | null = await EcardApi.refreshSilently();
      if (b !== null) {
        this.ecardBundle = b;
      }
    } catch (e) {
      LogStore.log('首页', '一卡通刷新', '失败', LogStore.errorOf(e as Object));
    }
  }

  private openEcard(): void {
    AppState.stack.pushPath({ name: Const.ROUTE_ECARD });
  }

  private ecardBalanceText(): string {
    const b: EcardBundle | null = this.ecardBundle;
    if (b === null || b.balance === null) {
      return '—';
    }
    return EcardApi.yuanText(b.balance.mainFen);
  }

  /** 今日支出合计（分）：只累计负向流水（补助/充值不是支出，不能混进「今日消费」） */
  private ecardTodaySpendFen(): number {
    const b: EcardBundle | null = this.ecardBundle;
    if (b === null) {
      return 0;
    }
    let sum: number = 0;
    for (let i: number = 0; i < b.today.length; i++) {
      const a: number = b.today[i].amountFen;
      if (a !== ECARD_FEN_NA && a < 0) {
        sum += -a;
      }
    }
    return sum;
  }

  private ecardTodaySpendText(): string {
    if (this.ecardBundle === null) {
      return '—';
    }
    return EcardApi.yuanText(this.ecardTodaySpendFen());
  }

  /** 缓存里的「当日流水」是不是今天抓的 */
  private ecardFreshToday(): boolean {
    const b: EcardBundle | null = this.ecardBundle;
    if (b === null || b.at <= 0) {
      return false;
    }
    const d: Date = new Date(b.at);
    const n: Date = new Date();
    return d.getFullYear() === n.getFullYear() && d.getMonth() === n.getMonth() && d.getDate() === n.getDate();
  }

  /** `MM-DD HH:mm`：缓存不是今天的时候，告诉用户这个数字停在哪一天 */
  private ecardStamp(at: number): string {
    const d: Date = new Date(at);
    const m: number = d.getMonth() + 1;
    const day: number = d.getDate();
    const md: string = `${m < 10 ? '0' : ''}${m}-${day < 10 ? '0' : ''}${day}`;
    return `${md} ${EcardApi.updatedText(at)}`;
  }

  /** 方卡小字：「今日消费 ¥x / N 笔」；无缓存给引导 */
  private ecardSubLine(): string {
    const b: EcardBundle | null = this.ecardBundle;
    if (b === null || b.balance === null) {
      return T('点按查看');
    }
    // 缓存是几天前抓的：`today` 里躺的是**那一天**的流水，照原样拼「今日消费」会报错数，
    // 改成报「更新于 10-29 08:30」——余额本身仍然有效，只是当日信息过期了。
    if (!this.ecardFreshToday()) {
      return `${T('更新于')} ${this.ecardStamp(b.at)}`;
    }
    const n: number = b.today.length;
    if (n === 0) {
      return T('今日暂无消费');
    }
    // 有流水但没有一笔是支出（今天只领了补助 / 只充过值）：
    // 直接拼「今日消费 ¥0.00 / 3 笔」会自相矛盾，改成说清「有 N 笔流水、但没花钱」
    if (this.ecardTodaySpendFen() === 0) {
      return `${T('今日无支出')} · ${T('{0} 笔流水', n)}`;
    }
    return `${T('今日消费')} ¥${this.ecardTodaySpendText()} / ${T('{0} 笔', n)}`;
  }

  // ─────────────────────── 图书馆（首页方卡）───────────────────────

  /** 从缓存读图书馆快照（只读，不建会话；没缓存 → 卡片显示「—」+「点按查看」） */
  private loadLibCard(): void {
    // ⚠ 这里**不能**用 `if (this.disposed) return`：disposed 由 `aboutToDisappear` 置真，
    // 而首页在 tab 切换里并不一定销毁重建 —— 一旦置真就再没有地方复位，
    // 于是"去图书馆页登录完返回，首页卡片还是 —"（真机 bug）。
    // 读缓存纯内存、无副作用，任何时刻调用都安全。
    const b: LibBundleV2 | null = LibApi.loadCached();
    if (b === null) {
      this.libReady = false;
      this.libLoanNum = 0;
      this.libOverdueNum = 0;
      this.libDueDay = '';
      return;
    }
    // 口径与 LibraryPage.applyBundle 一致：服务端统计优先，缺失时用列表长度兜底
    this.libLoanNum = b.stats !== null && b.stats.loanCount > 0 ? b.stats.loanCount : b.loans.length;
    // 逾期数用 loanStatus 兜底后取大（服务端 expireCount 可能只统计当前页）
    let od: number = 0;
    let earliest: string = '';
    const loans: LibLoanV2[] = b.loans;
    for (let i: number = 0; i < loans.length; i++) {
      if (loans[i].loanStatus === 'overdue') {
        od++;
        continue;
      }
      // dueDay 形如 2026-11-20；字符串直接比大小即可（同格式定长）
      const d: string = loans[i].dueDay !== undefined ? loans[i].dueDay : '';
      if (d.length >= 10 && (earliest === '' || d < earliest)) {
        earliest = d;
      }
    }
    this.libDueDay = earliest.length >= 10 ? earliest.substring(5) : '';
    const sc: number = b.stats !== null ? b.stats.expireCount : 0;
    this.libOverdueNum = sc > od ? sc : od;
    this.libReady = true;
  }

  private onLibCardRev(): void {
    this.loadLibCard();
  }

  private openLibrary(): void {
    AppState.stack.pushPath({ name: Const.ROUTE_LIBRARY });
  }

  /** 方卡大字：在借册数（未查过显示占位符） */
  private libBigText(): string {
    return this.libReady ? `${this.libLoanNum}` : '—';
  }

  /** 方卡小字：逾期提示 / 全部正常 / 引导 */
  private libSubLine(): string {
    if (!this.libReady) {
      return T('点按查看');
    }
    if (this.libOverdueNum > 0) {
      return `${T('逾期')} ${this.libOverdueNum} ${T('册')}`;
    }
    // 没有逾期就报最近到期日，比一句「全部正常」多给一条有用信息
    return this.libDueDay.length > 0 ? `${this.libDueDay} ${T('到期')}` : T('全部正常');
  }

  // ── 校园卡取值（kind 为常量：0 = 一卡通，1 = 图书馆）──
  //
  // ⚠ 这些值必须**在 @Builder 体内调用**，不能当成 @Builder 的参数传进去。
  //   按值传递的参数不进入状态追踪：`libReady` / `libLoanNum` / 余额变了，
  //   @Builder 内部那段文字不会刷新（ArkUI 文档「按值传递参数」一节）。
  //   传个 kind 进去、在体内读 this.xxx，属性就绑到了状态上，数据到了自然会变。

  private campusLabel(kind: number): string {
    return kind === 0 ? T('一卡通') : T('图书馆');
  }

  private campusPre(kind: number): string {
    return kind === 0 ? '¥' : '';
  }

  private campusBig(kind: number): string {
    // 首页两张卡的大数字都可能是"钱"（一卡通余额 / 图书馆欠款）→ 统一在这里打码，
    // 而不是在两个展示点各写一遍（漏一处就等于没开）
    const raw: string = kind === 0 ? this.ecardBalanceText() : this.libBigText();
    return SensitiveText.masked(raw, this.privacyRev);
  }

  /** 卡宽约 166（360vp 屏）：27 号只装得下 5~6 个字符，再长就降一档 */
  private campusBigSize(kind: number): number {
    return this.campusBig(kind).length > 6 ? 19 : 27;
  }

  private campusPost(kind: number): string {
    return kind === 0 ? '' : T('册');
  }

  private campusSub(kind: number): string {
    return kind === 0 ? this.ecardSubLine() : this.libSubLine();
  }

  /** 只有图书馆卡有告警态（有书逾期） */
  private campusAlert(kind: number): boolean {
    return kind === 1 && this.libOverdueNum > 0;
  }

  /** 主数值颜色：告警橙 / 正文色 */
  private campusValueColor(kind: number): ResourceColor {
    return this.campusAlert(kind) ? $r('app.color.accent_orange') : $r('app.color.text_primary');
  }

  /** 副说明颜色：告警时整行转橙，否则用三级灰 */
  private campusSubColor(kind: number): ResourceColor {
    return this.campusAlert(kind)
      ? $r('app.color.accent_orange')
      : GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'));
  }

  private campusIcon(kind: number): Resource {
    return kind === 0 ? $r('app.media.wallet') : $r('app.media.book');
  }

  private campusGoto(kind: number): void {
    if (kind === 0) {
      this.openEcard();
    } else {
      this.openLibrary();
    }
  }

  /**
   * 校园服务卡（一卡通 / 图书馆各一张，并排）。
   *
   * 形状：**固定高度的宽扁卡**（见 `CAMPUS_CARD_H`），不再是正方形。
   * 三行内容各占一段、用 `SpaceBetween` 撑开：
   *   ① 图标（主题色淡底圆角块）+ 名称 + 右侧箭头
   *   ② 主数值（¥ 符号与单位字号减一档，数字才是主角）
   *   ③ 一行副说明（今日消费 / 最近到期日）
   * 固定高度而不是 `aspectRatio`，卡片高度就不会随屏幕宽窄乱变。
   */
  @Builder
  campusCard(kind: number) {
    MaterialCard({
      cardWidth: '100%',
      cardRadius: 18,
      cardPadding: 14,
      cardBg: this.cardBgColor(),
      cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      cardBorderW: GlassMaterial.borderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      // 智慧屏/键盘可达：整卡可点，必须给焦点框
      cardFocusable: true,
      cardOnClick: (): void => {
        this.campusGoto(kind);
      }
    }) {
      Stack({ alignContent: Alignment.BottomEnd }) {
        // 装饰水印：把同一枚图标放大铺在右下角。只在视觉上，不参与布局、不吃触摸。
        // 卡片里只有三行字时，右下角空着会显得"没排满"，一个极淡的大图标就把重量补上了。
        //
        // ⚠ 偏移必须留在 `cardPadding`(14) 以内：MaterialCard 外壳**刻意不设 clip**
        //   （要让溢出光晕漏到卡片外面），超出去就会有一角淡淡的图形贴在圆角外面。
        //   现在右边距 10、下边距 8，整块仍落在圆角矩形内部。
        Image(this.campusIcon(kind))
          .width(76)
          .height(76)
          .objectFit(ImageFit.Contain)
          .fillColor(this.campusAlert(kind) ? '#FF9800' : Theme.colorOf(this.themeColor))
          .opacity(0.07)
          .offset({ x: 4, y: 6 })
          .hitTestBehavior(HitTestMode.None)

        Column() {
          // ① 图标 + 名称 + 箭头
          Row() {
            // 图标套主题色淡底：纯线条图标直接贴在玻璃卡上会显得"飘"，给个底就落住了
            Row() {
              Image(this.campusIcon(kind))
                .width(15)
                .height(15)
                .objectFit(ImageFit.Contain)
                .fillColor(Theme.colorOf(this.themeColor))
            }
            .width(28)
            .height(28)
            .borderRadius(9)
            .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.12))
            .justifyContent(FlexAlign.Center)
            .alignItems(VerticalAlign.Center)

            Text(this.campusLabel(kind))
              .fontSize(12)
              .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
              .margin({ left: 8 })

            Image($r('app.media.chevron_right'))
              .width(11)
              .height(11)
              .fillColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          // ② 主数值：¥ / 单位用小字，避免和数字抢视线
          Row() {
            if (this.campusPre(kind).length > 0) {
              Text(this.campusPre(kind))
                .fontSize(13)
                .fontColor(Theme.colorOf(this.themeColor))
                .margin({ right: 1, bottom: 2 })
            }
            Text(this.campusBig(kind))
              .fontSize(this.campusBigSize(kind))
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
              .fontColor(this.campusValueColor(kind))
              // 27vp 大字：模糊半径按 1.8 倍放大，否则方块还能数出位数
              .blur(SensitiveText.blurOf(this.privacyRev) * 1.8)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (this.campusPost(kind).length > 0) {
              Text(this.campusPost(kind))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                .margin({ left: 2, bottom: 2 })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Bottom)

          // ③ 副说明：前面加一个小圆点当引导，比干巴巴一行小字更像"状态"
          Row() {
            Column()
              .width(5)
              .height(5)
              .borderRadius(3)
              .backgroundColor(this.campusAlert(kind) ? '#FF9800' : Theme.colorOf(this.themeColor))
              .opacity(0.75)
              .margin({ right: 5 })

            Text(this.campusSub(kind))
              .fontSize(11)
              .fontColor(this.campusSubColor(kind))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .height(CAMPUS_CARD_H)
        .justifyContent(FlexAlign.SpaceBetween)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
    }
  }

  /**
   * 校园服务：一卡通 + 图书馆两张卡并排。
   *
   * 数据都来自**只读缓存**，首页永不触发登录（一卡通要人工过验证码、图书馆要 CAS）。
   */
  @Builder
  campusCards() {
    Column() {
      SectionHeader({ title: T('校园服务'), action: '', onAction: () => {} })
      Row({ space: CAMPUS_GAP }) {
        // 每张卡包一层 Column：MaterialCard 的 cardWidth 是 '100%'，
        // 直接放进 Row 会各自撑满整行，必须由 layoutWeight 先定宽
        Column() {
          this.campusCard(0)
        }
        .layoutWeight(1)

        Column() {
          this.campusCard(1)
        }
        .layoutWeight(1)
      }
      .width('100%')
      // 整组限宽：宽屏/横屏单列很宽时，两张卡会被拉成又扁又长的条
      .constraintSize({ maxWidth: CAMPUS_ROW_MAX })
      .alignItems(VerticalAlign.Top)
    }
    .width('100%')
    // 必须 Center 而不是 Start：constraintSize 只是把 Row 从 100% 收到 640，
    // 对齐仍由父 Column 决定 —— 写 Start 的话宽屏上整组会贴着左边、右边空一大块
    .alignItems(HorizontalAlign.Center)
    .margin({ top: 18 })
  }

  @Builder
  examSection() {
    Column() {
      SectionHeader({
        title: T('近期考试'), action: T('全部'), onAction: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_EXAM });
        }
      })
      if (this.exams.length === 0) {
        // MaterialCard 承载：材质层是卡片内部底层，材质生效时卡片底色让出
        MaterialCard({
          cardRadius: 18,
          cardBg: this.cardBgColor(),
          cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
          cardBorderW: GlassMaterial.borderWidth(),
          cardBorderC: GlassMaterial.borderColor()
        }) {
          EmptyTip({ ico: $r('app.media.exam_arrange'), text: T('近期没有考试安排') })
        }
      } else {
        ForEach(this.exams, (item: ExamItem) => {
          // 成排卡片：卡片之间的 10vp 由 MaterialCard 的 cardMargin 承载
          // （迁移前是挂在卡片自身的 .margin({ bottom: 10 })；尾随闭包之后不能再链式加属性）
          MaterialCard({
            cardRadius: 16,
            cardBg: this.cardBgColor(),
            cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
            cardBorderW: GlassMaterial.borderWidth(),
            cardBorderC: GlassMaterial.borderColor(),
            cardMargin: { bottom: 10 },
            cardOnClick: () => {
              AppState.stack.pushPath({ name: Const.ROUTE_EXAM });
            }
          }) {
            Row() {
              Column() {
                Text(`${DateUtil.parse(item.date).getMonth() + 1}/${DateUtil.parse(item.date).getDate()}`)
                  .fontSize(15)
                  .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                  .fontColor($r('app.color.accent_orange'))
                Text(DateUtil.relativeDay(DateUtil.parse(item.date)))
                  .fontSize(10)
                  .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                  .margin({ top: 2 })
              }
              .width(54)
              .padding({ top: 8, bottom: 8 })
              .backgroundColor(this.subBg($r('app.color.bg_chip'))).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
              .borderRadius(10)

              Column() {
                Text(item.courseName)
                  .fontSize(15)
                  .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(`${item.timeRange} · ${item.location} · ${item.seat} 号座`)
                  .fontSize(12)
                  .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                  .margin({ top: 5 })
                  // 考场名常常是「博学楼A座301」这类长串，加上类型胶囊后本列只剩一半宽：
                  // 不限行会折成两行，同屏几张考试卡高度就参差不齐（且会把右侧 TagChip 挤走）。
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              .margin({ left: 12 })

              TagChip({
                text: item.examType,
                color: $r('app.color.accent_orange'),
                bg: $r('app.color.bg_chip')
              })
            }
            .width('100%')
            .padding(14)
          }
        }, (item: ExamItem) => `${item.id}_${item.date}_${item.timeRange}_${item.location}_${item.examType}`)
      }
    }
    .width('100%')
    .margin({ top: 18 })
  }

  /** 首页消息卡（v1.0.0 原样恢复）：教务消息汇总，查看更多进消息页，点击进消息详情页 */
  @Builder
  messageSection() {
    Column() {
      SectionHeader({
        title: T('消息'), action: T('查看更多'), onAction: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_NOTICE });
        }
      })
      if (this.notices.length === 0) {
        // MaterialCard 承载：材质层是卡片内部底层，材质生效时卡片底色让出
        MaterialCard({
          cardRadius: 18,
          cardBg: this.cardBgColor(),
          cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
          cardBorderW: GlassMaterial.borderWidth(),
          cardBorderC: GlassMaterial.borderColor()
        }) {
          EmptyTip({ ico: $r('app.media.doc_text_badge_magnifyingglass'), text: T('暂无消息') })
        }
      } else {
        MaterialCard({
          cardRadius: 18,
          cardBg: this.cardBgColor(),
          cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
          cardBorderW: GlassMaterial.borderWidth(),
          cardBorderC: GlassMaterial.borderColor()
        }) {
        Column() {
          ForEach(this.notices.slice(0, 3), (item: NoticeItem, index: number) => {
            Column() {
              Row() {
                if (!item.read) {
                  Circle()
                    .width(7)
                    .height(7)
                    .fill($r('app.color.state_danger'))
                    .margin({ right: 8 })
                }
                // 与「消息」列表、详情共用同一套标题规则（NoticeText.briefTitle）：
                // 教务消息的标题常常就是整段正文，首页三张卡直接铺开会让卡片高矮不一
                Text(briefTitle(item.title.length > 0 ? item.title : item.summary))
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
              }
              .width('100%')

              Row() {
                // 来源吃掉剩余宽度并允许省略：Row 子组件 flexShrink 默认 0，
                // 长来源名（如「南京医科大学教务处」）会把右侧「详情 ›」整块顶出卡片右边界裁掉
                Text(item.source)
                  .fontSize(11)
                  .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(' · ')
                  .fontSize(11)
                  .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                Text(item.date)
                  .fontSize(11)
                  .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                  .maxLines(1)
                Text(T('详情 ›'))
                  .fontSize(11)
                  .fontColor(Theme.colorOf(this.themeColor))
                  .maxLines(1)
                  .margin({ left: 8 })
              }
              .width('100%')
              .margin({ top: 6 })

              if (index < Math.min(this.notices.length, 3) - 1) {
                Divider()
                  .color($r('app.color.divider'))
                  .margin({ top: 12, bottom: 12 })
              }
            }
            .width('100%')
            .onClick(() => {
              AppState.currentNotice = item;
              AppState.stack.pushPath({ name: Const.ROUTE_NOTICE_DETAIL });
            })
          }, (item: NoticeItem) => item.id)
        }
        .width('100%')
        .padding(16)
        }
      }
    }
    .width('100%')
    .margin({ top: 18 })
  }

  /** 首页通知公告：四源归并取最新 4 条（单源失败不影响其它源，返回值可能少于 4 条） */
  private async loadFeedNotices(): Promise<NoticeCardItem[]> {
    // 浏览模式不再提前返回空 —— NoticeFeed.next() 内部已切演示数据，
    // 在这里拦会让首页通知卡变成「暂无通知」，与通知中心满列表自相矛盾。
    try {
      this.noticeFeed.reset('');
      const list: NoticeCardItem[] = await this.noticeFeed.next(4);
      LogStore.log('首页', '通知公告', list.length > 0 ? '刷新成功' : '为空', `${list.length}条`);
      return list;
    } catch (e) {
      LogStore.log('首页', '通知公告', '加载失败', LogStore.errorOf(e as Object));
      return [];
    }
  }

  /**
   * 冷启动秒开：先用教务列表缓存顶上。
   * 只有教务源有落盘缓存（博达源是 10 分钟内存缓存，冷启动时必然是空的），
   * 所以这里只断言「至少有东西可显示」，刷新完成后会被四源真实结果替换。
   */
  private seedFeedFromCache(): void {
    if (this.feedNotices.length > 0) {
      return;
    }
    const cached: NoticePageData | null = NoticeApi.loadListCache(1);
    if (cached !== null && cached.items.length > 0) {
      this.feedNotices = cached.items.slice(0, 4);
    }
  }

  /** 点击首页通知：教务走原生通知详情（能看附件），博达站走新闻详情，站外走 WebView */
  private openFeedItem(item: NoticeCardItem): void {
    // 浏览模式：`demo:` 前缀的演示条目允许点开（详情页已有演示正文），
    // 非演示条目仍然拦住 —— 那些 url 指向真实站点，点开会真的发请求。
    if (JwApi.USE_MOCK && !AppState.debugNetwork && item.id.indexOf('demo:') !== 0) {
      this.getUIContext().getPromptAction().showToast({ message: T('当前模式禁止使用') });
      return;
    }
    if (item.sourceKey === 'jw' && item.xwbh.length > 0) {
      // 点开即已读：内存标记 + 持久化已读集合（列表缓存 10 分钟就过期，
      // 服务端 sfyd 只在详情**真发请求**时才置 1 ⇒ 只改内存会导致红点过一会儿复活）
      item.isUnread = false;
      NoticeApi.markReadLocal(item.xwbh);
      this.feedNotices = this.feedNotices.slice(0);
      AppState.currentJwNotice = item;
      AppState.stack.pushPath({ name: Const.ROUTE_JW_NOTICE_DETAIL });
      return;
    }
    // 演示条目（mock://）：其它三个来源没有原生详情页，复用新闻详情页展示演示正文
    if (item.url.indexOf('mock://') === 0) {
      AppState.currentNewsUrl = item.url;
      AppState.stack.pushPath({ name: Const.ROUTE_NEWS_DETAIL });
      return;
    }
    if (item.url.length === 0) {
      return;
    }
    if (NewsApi.isLocalUrl(item.url)) {
      AppState.currentNewsUrl = item.url;
      AppState.stack.pushPath({ name: Const.ROUTE_NEWS_DETAIL });
    } else {
      AppState.webUrl = item.url;
      AppState.webTitle = T('通知公告');
      AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
    }
  }

  /**
   * 首页「通知公告」卡：四源归并（教务 / 学校官网 / 学工处 / 科研院）最新 4 条，带来源角标。
   *
   * 与下方「消息」卡的分工（这两张卡长得很像，别当成重复而合并掉）：
   *   · 消息     = 教务系统内部站内信，有已读态，详情在 App 内
   *   · 通知公告 = 各职能部门对外公开发文，无已读态，落点是原文（或原生排版页）
   * 内容源完全不重叠，合并会丢掉一类信息。
   */
  @Builder
  noticeSection() {
    Column() {
      SectionHeader({ title: T('通知公告'), action: T('全部'), onAction: () => {
        AppState.stack.pushPath({ name: Const.ROUTE_NOTICE_CENTER });
      } })
      if (this.feedNotices.length === 0) {
        // MaterialCard 承载：材质层是卡片内部底层，材质生效时卡片底色让出
        MaterialCard({
          cardRadius: 18,
          cardBg: this.cardBgColor(),
          cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
          cardBorderW: GlassMaterial.borderWidth(),
          cardBorderC: GlassMaterial.borderColor()
        }) {
          EmptyTip({ ico: $r('app.media.doc_text_badge_magnifyingglass'), text: T('暂无通知') })
        }
      } else {
        MaterialCard({
          cardRadius: 18,
          cardBg: this.cardBgColor(),
          cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
          cardBorderW: GlassMaterial.borderWidth(),
          cardBorderC: GlassMaterial.borderColor()
        }) {
        Column() {
          ForEach(this.feedNotices, (item: NoticeCardItem, index: number) => {
            Column() {
              // 分隔线画在「本条之上」（index>0）而不是「上一条之下」：
              // 通知流整体刷新时，前后两批的 id 若部分重合，重合项 key 不变不会重建，
              // 原来作为末条的那一项就补不上分隔线，卡片中间会缺一道线。
              if (index > 0) {
                Divider()
                  .color($r('app.color.divider'))
                  .margin({ top: 12, bottom: 12 })
              }
              Row() {
                // 未读点：教务处发布人会在 xwck 里标 sfyd，博达站无此字段恒为 false，
                // 所以这个红点实际只会在教务源出现（符合预期，不硬凑）
                if (item.isUnread) {
                  Circle()
                    .width(7)
                    .height(7)
                    .fill($r('app.color.state_danger'))
                    .margin({ right: 8 })
                }
                Text(item.title)
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
              }
              .width('100%')

              Row() {
                // 来源角标：四源混排后只看标题分不清出处，必须显式标出来
                Text(item.badge)
                  .fontSize(10)
                  .fontColor(Theme.colorOf(this.themeColor))
                  .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                  .borderRadius(4)
                  .backgroundColor($r('app.color.bg_chip'))
                  .margin({ right: 6 })
                  // 角标文案来自各通知源名，长度不可控：不限宽会把「查看 ›」顶出卡片
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .constraintSize({ maxWidth: '46%' })
                Text(item.date)
                  .fontSize(11)
                  .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                  .maxLines(1)
                Text(T('查看 ›'))
                  .fontSize(11)
                  .fontColor(Theme.colorOf(this.themeColor))
                  .maxLines(1)
                  .margin({ left: 8 })
                  .layoutWeight(1)
                  .textAlign(TextAlign.End)
              }
              .width('100%')
              .margin({ top: 6 })

            }
            .width('100%')
            .onClick(() => { this.openFeedItem(item); })
            // key 含未读态：未读红点由 item.isUnread 决定，而本行内容走的是值参数，
          // 只写 item.id 的话点开详情再返回，红点不会消失（ForEach 复用节点不重跑生成器）
          }, (item: NoticeCardItem) => `${item.id}_${item.isUnread ? 1 : 0}`)
        }
        .width('100%')
        .padding(16)
        }
      }
    }
    .width('100%')
    .margin({ top: 18 })
  }

  /**
   * 设备当前日期（yyyy-MM-dd），优先于校历内置 todayDate，避免缓存/预置数据过期。
   *
   * 2.5.5 性能：日历格子渲染里一帧要问它 1500 次左右（252 格 × 每格 6 处比较），
   * 原来每次都是 `new Date()` + DateUtil.format 字符串拼接。日期本身一天才变一次，
   * 这里按 30 秒时间窗缓存：跨日之后最多 30 秒内跟上，代价是每帧省下上千次日期构造。
   */
  private memoTodayStr: string = '';
  private memoTodayAt: number = 0;

  private effectiveToday(): string {
    const now: number = Date.now();
    if (this.memoTodayStr.length > 0 && now - this.memoTodayAt < 30000) {
      return this.memoTodayStr;
    }
    const s: string = DateUtil.format(new Date());
    this.memoTodayStr = s;
    this.memoTodayAt = now;
    return s;
  }

  /** 今日所属教学周次（开学后返回对应周次；未开学返回 0）。自定义开学日时按自定义日推算 */
  private todayTeachingWeek(): number {
    const cal: TeachingCalendar | null = this.teachingCal;
    if (cal === null) {
      return 0;
    }
    const today: string = this.effectiveToday();
    if (this.customTermStart.length > 0) {
      const d: number = DateUtil.diffDays(DateUtil.parse(this.customTermStart), DateUtil.parse(today));
      if (d < 0) {
        return 0;
      }
      return Math.floor(d / 7) + 1;
    }
    for (let r: number = 0; r < cal.rows.length; r++) {
      const dates: string[] = cal.rows[r].dates;
      for (let c: number = 0; c < dates.length; c++) {
        if (dates[c] === today) {
          return cal.weekNumbers[c] !== undefined ? cal.weekNumbers[c] : 0;
        }
      }
    }
    return 0;
  }

  /** 是否已开学（今日 >= 有效开学日，支持自定义） */
  private isTermStarted(): boolean {
    const start: string = this.effStart();
    if (start.length === 0) {
      return false;
    }
    return DateUtil.parse(start).getTime() <= new Date().getTime();
  }

  /**
   * 是否在顶栏显示"重登"胶囊。
   * 条件：会话已过期（任意登录方式，最高优先级）或（手动重登模式 + 校历为空）；
   *      须已加载完 + 真实登录（非功能浏览）。
   */
  private shouldShowRelogin(): boolean {
    if (JwApi.USE_MOCK) {
      return false;
    }
    // 会话过期（接口被重定向到统一身份认证登录页）：任何登录方式都提示重登
    if (AppState.sessionExpired) {
      return true;
    }
    if (this.loading) {
      return false;
    }
    if (DataStore.getLoginMode() !== 'legacy') {
      return false;
    }
    return this.teachingCal === null;
  }

  /** 内容顶部「离线 · 登录已过期」提示条的显示条件。
   *  顶栏那枚橙色胶囊已移除，这里成为**唯一**的重登入口，所以两种场景都要覆盖：
   *  ①接口被重定向到统一身份认证（sessionExpired）②legacy 模式校历没拿到、需手动重登。
   *  加载中不显示（避免每次下拉刷新都闪一下）。 */
  private showSessionBanner(): boolean {
    // 真断网也要提示（改前只有 sessionExpired，断网时页面一片空白却毫无说明）；
    // 功能浏览模式（USE_MOCK）不联网，不该冒出"无网络"提示
    const offlineByNet: boolean = !this.netOnline && !JwApi.USE_MOCK;
    return offlineByNet || this.sessionExpiredFlag || this.shouldShowRelogin();
  }

  /** 点击"重登"胶囊：调用 Index 注册的回调（弹"真正重新登录"确认 + 全局遮罩重登） */
  private onReloginClick(): void {
    if (AppState.onForceRelogin !== null) {
      AppState.onForceRelogin();
    } else {
      this.getUIContext().getPromptAction().showToast({ message: T('重登功能暂不可用') });
    }
  }

  // ── 日历派生数据缓存（2.5.5 性能）──────────────────────────────────────
  // Swiper 里 ForEach 会把整个学期的月份**全部**构建（不是只建当前页），
  // 而 calMonthList/monthGrid 每次 build 都重算：monthGrid 每月 new 30+ 个 Date 对象，
  // 一帧下来上千次 Date 分配 + 格式化。两者都是纯函数，直接缓存。
  /** 自然月列表缓存键（"起|止"）与结果 */
  private memoCalKey: string = '';
  private memoCalMonths: number[] = [];
  /** 月历格子缓存：键 "yyyy-M" → 6×7 字符串矩阵（纯函数，学期内月份固定） */
  private static gridCache: Map<string, string[][]> = new Map<string, string[][]>();

  /** 校历覆盖的自然月列表：[年份*100+月份, ...]（如 202608 ~ 202702），采用有效起止（自定义优先） */
  private calMonthList(): number[] {
    const s: string = this.effStart();
    const e: string = this.effEnd();
    const key: string = `${s}|${e}`;
    if (this.memoCalKey === key) {
      return this.memoCalMonths;
    }
    const out: number[] = HomeView.calcMonths(s, e);
    this.memoCalKey = key;
    this.memoCalMonths = out;
    return out;
  }

  /** 计算自然月列表（纯函数） */
  private static calcMonths(s: string, e: string): number[] {
    if (s.length === 0 || e.length === 0) {
      return [];
    }
    const sy: number = Number(s.slice(0, 4));
    const sm: number = Number(s.slice(5, 7));
    const ey: number = Number(e.slice(0, 4));
    const em: number = Number(e.slice(5, 7));
    if (sy === 0 || sm === 0 || ey === 0 || em === 0) {
      return [];
    }
    if (sy > ey || (sy === ey && sm > em)) {
      return [];
    }
    const out: number[] = [];
    let y: number = sy;
    let m: number = sm;
    while (y < ey || (y === ey && m <= em)) {
      out.push(y * 100 + m);
      m++;
      if (m > 12) {
        m = 1;
        y++;
      }
    }
    return out;
  }

  /** 某自然月的月历格子（缓存版）：每行 7 格（周一~周日），值为 yyyy-MM-dd 或 ''（空位补齐） */
  private monthGrid(year: number, month: number): string[][] {
    const key: string = `${year}-${month}`;
    const hit: string[][] | undefined = HomeView.gridCache.get(key);
    if (hit !== undefined) {
      return hit;
    }
    const rows: string[][] = HomeView.calcGrid(year, month);
    HomeView.gridCache.set(key, rows);
    return rows;
  }

  /** 计算某月格子（纯函数） */
  private static calcGrid(year: number, month: number): string[][] {
    const rows: string[][] = [];
    const first: Date = new Date(year, month - 1, 1);
    const daysInMonth: number = new Date(year, month, 0).getDate();
    const lead: number = (first.getDay() + 6) % 7; // 周一=0
    let cur: string[] = [];
    for (let i = 0; i < lead; i++) {
      cur.push('');
    }
    for (let d = 1; d <= daysInMonth; d++) {
      cur.push(DateUtil.format(new Date(year, month - 1, d)));
      if (cur.length === 7) {
        rows.push(cur);
        cur = [];
      }
    }
    if (cur.length > 0) {
      while (cur.length < 7) {
        cur.push('');
      }
      rows.push(cur);
    }
    // 固定补足到 6 行（31 天大小），保证各月份高度一致，滑动时不会上下抽动
    while (rows.length < 6) {
      rows.push(['', '', '', '', '', '', '']);
    }
    return rows;
  }

  /** 日期类型：用于日历格子的工作日/节假日/调休标注（数据源见 common/SchoolCalendar） */
  private dayType(day: string): string {
    return SchoolCalendar.dayType(day);
  }

  /** 日期是否属于校历中的节假日（法定放假日，非周末） */
  private isCalHoliday(date: string): boolean {
    return SchoolCalendar.isHoliday(date);
  }

  /** 日期是否为调休补班（周末上班日） */
  private isMakeupWorkday(date: string): boolean {
    return SchoolCalendar.isWorkday(date);
  }

  /**
   * 某日期所属教学周（1 起；不在学期内返回 0，按有效开学日推算）。
   * 2.5.5：日历一帧要为 252 个格子算周次，每次都是 2 次日期解析 + 差值计算。
   * 缓存键带上开学日（学期一换，键自然失效），学期内每个日期只算一次。
   */
  private memoWeekIdx: Map<string, number> = new Map<string, number>();

  private weekIndex(day: string): number {
    const start: string = this.effStart();
    if (start.length === 0 || day.length === 0) {
      return 0;
    }
    const key: string = `${start}|${day}`;
    const hit: number | undefined = this.memoWeekIdx.get(key);
    if (hit !== undefined) {
      return hit;
    }
    const d: number = DateUtil.diffDays(DateUtil.parse(start), DateUtil.parse(day));
    const out: number = d < 0 ? 0 : Math.floor(d / 7) + 1;
    if (this.memoWeekIdx.size > 512) {
      this.memoWeekIdx.clear();
    }
    this.memoWeekIdx.set(key, out);
    return out;
  }

  /** 周次配色（同周同色，8 色循环；低透明度以保持文字可读） */
  /** 周次色带调色板（常量：原来每次调用都新建 8 元素数组，日历一帧 252 次） */
  private static readonly WEEK_PALETTE: string[] = [
    '#332E7AFF', '#3322A06B', '#33E8833A', '#339B59C9',
    '#33D94F70', '#3300A6B8', '#33C9A227', '#33546E7A'
  ];

  private weekColor(idx: number): string {
    if (idx <= 0) {
      return '#00000000';
    }
    return HomeView.WEEK_PALETTE[(idx - 1) % HomeView.WEEK_PALETTE.length];
  }

  /** 载入日历自定义设置（开学日按学期存，结束日与标题为全局） */
  private loadTermCustom(): void {
    this.customTermStart = DataStore.getCustomTermStart(AppState.term.id);
    this.customTermEnd = DataStore.get(DataStore.KEY_CUSTOM_TERM_END);
    this.customSemesterLabel = DataStore.get(DataStore.KEY_SEMESTER_LABEL);
    this.labelInput = this.customSemesterLabel;
  }

  /** 有效开学日（自定义优先，回落校历解析值） */
  private effStart(): string {
    if (this.customTermStart.length > 0) {
      return this.customTermStart;
    }
    if (this.teachingCal === null) {
      return '';
    }
    return this.teachingCal!.startDate;
  }

  /** 有效结束日（自定义优先，回落校历解析值） */
  private effEnd(): string {
    if (this.customTermEnd.length > 0) {
      return this.customTermEnd;
    }
    if (this.teachingCal === null) {
      return '';
    }
    return this.teachingCal!.endDate;
  }

  /** 有效学期标题（自定义优先，回落校历解析值） */
  private effLabel(): string {
    if (this.customSemesterLabel.length > 0) {
      return this.customSemesterLabel;
    }
    if (this.teachingCal === null) {
      return '';
    }
    return this.teachingCal!.semesterLabel;
  }

  /** 自定义起止变化后重算当前月与页码（避免停留在已被排除的空白月份） */
  private refreshCalendarState(): void {
    this.calDefaultMonth = this.computeCurrentMonth();
    this.calPageIndex = this.calInitialIndex();
  }

  /**
   * 自定义开学日变化后统一同步：基线记忆失效 → 重设当前学期（触发 currentTermId 广播）→ 首页周次立即跟上。
   * 之前这里只写 DataStore、不改 AppState.term，导致「首页改了开学日，周次和课表纹丝不动」。
   */
  private syncTermStart(): void {
    TermBase.invalidate();
    JwApi.setTerm(AppState.term);
    const w: number = DateUtil.weekOfTerm(AppState.term, new Date());
    this.currentWeek = w < 1 ? 1 : w;
    // 开学日一变，卡片里的「第 N 周 / 距开学」全部要跟着变，立刻推一次
    FormRefresh.refreshAll('term-start').catch((_e: Object) => {
    });
  }

  /** 打开「开学日」选择器（立即生效；与课程表共用同一份数据，周次同步变化） */
  private openStartPicker(): void {
    const base: string = this.effStart();
    const sel: Date = base.length > 0 ? DateUtil.parse(base) : new Date();
    DatePickerDialog.show({
      start: new Date(2000, 0, 1),
      end: new Date(2035, 11, 31),
      selected: sel,
      onAccept: (value: DatePickerResult) => {
        const y: number = value.year ?? 2000;
        const m: number = value.month ?? 0;
        const d: number = value.day ?? 1;
        const date: string = DateUtil.format(new Date(y, m, d));
        this.customTermStart = date;
        DataStore.setCustomTermStart(AppState.term.id, date);
        // 用户显式选日期 → 视为自定义生效（否则 auto 模式下写了也不生效，是个隐蔽坑）
        DataStore.setTermStartMode('custom');
        this.syncTermStart();
        this.refreshCalendarState();
      }
    });
  }

  /** 打开「结束日」选择器 */
  private openEndPicker(): void {
    const base: string = this.effEnd();
    const sel: Date = base.length > 0 ? DateUtil.parse(base) : new Date();
    DatePickerDialog.show({
      start: new Date(2000, 0, 1),
      end: new Date(2035, 11, 31),
      selected: sel,
      onAccept: (value: DatePickerResult) => {
        const y: number = value.year ?? 2000;
        const m: number = value.month ?? 0;
        const d: number = value.day ?? 1;
        const date: string = DateUtil.format(new Date(y, m, d));
        this.customTermEnd = date;
        DataStore.put(DataStore.KEY_CUSTOM_TERM_END, date);
        this.refreshCalendarState();
      }
    });
  }

  /** 保存自定义学期标题（留空 = 恢复校历原标题） */
  private saveCalLabel(): void {
    this.customSemesterLabel = this.labelInput.trim();
    DataStore.put(DataStore.KEY_SEMESTER_LABEL, this.customSemesterLabel);
    this.getUIContext().getPromptAction().showToast({
      message: this.customSemesterLabel.length > 0 ? T('已保存') : T('已恢复默认标题')
    });
  }

  /** 恢复校历基线：清自定义起止日并回到「跟随教务系统」来源 */
  private restoreCalDates(): void {
    this.customTermStart = '';
    this.customTermEnd = '';
    DataStore.setCustomTermStart(AppState.term.id, '');
    DataStore.put(DataStore.KEY_CUSTOM_TERM_END, '');
    DataStore.setTermStartMode('auto');
    this.syncTermStart();
    this.refreshCalendarState();
    this.getUIContext().getPromptAction().showToast({ message: T('已恢复校历日期') });
  }

  /** 日历设置面板：学期标题 + 开学日 / 结束日自定义 */
  @Builder
  calEditorSheet() {
    // 补上沉浸光感：面板内自绘「日历设置」标题 + 关闭按钮（此前是系统 title 的普通弹层）
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelFillHeight: false, panelTitle: T('日历设置'), panelShowClose: true, panelOnClose: (): void => { this.showCalEditor = false; } }) {
    Column() {
      Text(T('学期标题'))
        .fontSize(13)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
        .fontColor($r('app.color.text_primary'))
        .width('100%')
      // 学期标题输入框：TextInput 属表单控件，不能走 Toggle 承载层 → Stack 兄弟结构：
      // MaterialCardLayer 纯视觉承载层画沉浸光感（受全局开关控制），输入框自身透明底；
      // 材质关闭时回落原 comp_background_tertiary 实色底。原 top:6 间距由外壳 margin 承担。
      Stack() {
        if (materialActive()) {
          MaterialCardLayer({ layerRadius: $r('sys.float.corner_radius_level12'), layerShadow: false })
        }
        TextInput({ placeholder: T('留空则显示校历原标题'), text: this.labelInput })
          .height(48)
          .enterKeyType(EnterKeyType.Done)
          .borderRadius($r('sys.float.corner_radius_level12'))
          .fontSize($r('sys.float.Body_L'))
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Regular : AppearanceStore.fontWeight(FontWeight.Regular))
          .backgroundColor(materialActive() ? Color.Transparent : $r('sys.color.comp_background_tertiary'))
          .caretStyle({ color: $r('sys.color.font_emphasize') })
          .type(InputType.Normal)
          .fontColor(Theme.colorOf(this.themeColor))
          .placeholderFont({ size: $r('sys.float.Body_L'), weight: FontWeight.Regular })
          .onChange((v: string) => {
            this.labelInput = v;
          })
      }
      .width('100%')
      .margin({ top: 6 })
      .borderRadius($r('sys.float.corner_radius_level12'))
      Row() {
        Text(T('保存标题'))
          .fontSize(13)
          .fontColor(Theme.onColor(Theme.colorOf(this.themeColor)))
          .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .backgroundColor(Theme.colorOf(this.themeColor))
          .borderRadius(10)
          .onClick(() => {
            this.saveCalLabel();
          })
        Text(T('恢复默认标题'))
          .fontSize(13)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .backgroundColor(this.subBg($r('app.color.bg_chip'))).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
          .borderRadius(10)
          .margin({ left: 10 })
          .onClick(() => {
            this.labelInput = '';
            this.saveCalLabel();
          })
      }
      .width('100%')
      .margin({ top: 10 })

      Row() {
        Text(T('开学日期'))
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text(this.effStart().length > 0 ? this.effStart() : T('未设置'))
          .fontSize(13)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ right: 10 })
        Text(T('修改'))
          .fontSize(12)
          .fontColor(Theme.colorOf(this.themeColor))
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .backgroundColor(this.subBg($r('app.color.bg_chip'))).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
          .borderRadius(10)
      }
      .width('100%')
      .height(46)
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.openStartPicker();
      })

      Row() {
        Text(T('结束日期'))
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text(this.effEnd().length > 0 ? this.effEnd() : T('未设置'))
          .fontSize(13)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ right: 10 })
        Text(T('修改'))
          .fontSize(12)
          .fontColor(Theme.colorOf(this.themeColor))
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .backgroundColor(this.subBg($r('app.color.bg_chip'))).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
          .borderRadius(10)
      }
      .width('100%')
      .height(46)
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.openEndPicker();
      })

      Text(T('恢复默认日期'))
        .fontSize(13)
        .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .padding({ left: 16, right: 16, top: 8, bottom: 8 })
        .backgroundColor(this.subBg($r('app.color.bg_chip'))).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
        .borderRadius(10)
        .margin({ top: 10 })
        .onClick(() => {
          this.restoreCalDates();
        })

      Text(T('提示：修改开学时间会同时影响课程表的周次推算；学期标题留空即恢复校历原标题。'))
        .fontSize(11)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .width('100%')
        .margin({ top: 12 })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 14, bottom: 26 })
    }
  }

  /** 学期日历信息小标签（胶囊小按钮：材质走 MaterialButton 的 Toggle 承载层） */
  @Builder
  infoChip(text: string, color: ResourceColor) {
    MaterialButton({
      btnRadius: 10,
      btnMargin: { right: 8 },
      btnBg: this.subBg($r('app.color.bg_chip')),
      btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      btnBorderW: GlassMaterial.borderWidth(),
      btnBorderC: GlassMaterial.borderColor()
    }) {
      Text(text)
        .fontSize(11)
        .fontColor(color)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
        .padding({ left: 10, right: 10, top: 5, bottom: 5 })
    }
  }

  /** 日期是否在有效学期范围内（有效开学日 ~ 有效结束日），范围外灰色显示 */
  private isInTerm(day: string): boolean {
    const s: string = this.effStart();
    const e: string = this.effEnd();
    if (s.length === 0 || e.length === 0) {
      return true;
    }
    return day >= s && day <= e;
  }

  /** Swiper 初始页索引（默认当月，不在校历覆盖月份则第一月） */
  private calInitialIndex(): number {
    const all: number[] = this.calMonthList();
    const idx: number = all.indexOf(this.calDefaultMonth);
    return idx >= 0 ? idx : 0;
  }

  /** 日历（正常日历样式）：Swiper 左右滑动查看月份；按自然月分块的月历（周一~周日），今日/节假日高亮，学期范围外灰色；底部附校历说明。数据运行时解析，不写死 */
  @Builder
  calendar() {
    Column() {
      SectionHeader({ title: T('日历'), action: T('完整校历'), onAction: () => {
        AppState.stack.pushPath({ name: Const.ROUTE_TEACHING_CALENDAR });
      } })

      // 卡片主体（标题"日历"单独在卡片外，样式对齐"近期考试"）
      // MaterialCard 承载：材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时卡片底色让出
      MaterialCard({
        cardRadius: 18,
        cardBg: this.cardBgColor(),
        cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
        cardBorderW: GlassMaterial.borderWidth(),
        cardBorderC: GlassMaterial.borderColor()
      }) {
      if (this.teachingCal === null) {
        // "加载日历"占位卡：固定高度（不再套 padding，避免卡片被撑高）
        Column() {
          LoadingTip({ text: T('加载日历…') })
        }
          .width('100%')
          .height(140)
          .justifyContent(FlexAlign.Center)
      } else {
        // else 分支内容自带 padding（padding 必须挂在卡片内部的内容容器上，承载层才能铺满整张卡片）
        Column() {
        // 学期标题：点击可自定义（留空恢复校历原标题）
        Text(this.effLabel())
          .fontSize(13)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
          .width('100%')
          .margin({ bottom: 8 })
          .onClick(() => {
            this.labelInput = this.customSemesterLabel;
            this.showCalEditor = true;
          })

        Row() {
          // 未开学不显示周次，显示"未开学"
          if (this.isTermStarted()) {
            this.infoChip(`第 ${this.todayTeachingWeek()} 周`, Theme.colorOf(this.themeColor))
          } else {
            this.infoChip(T('未开学'), $r('app.color.accent_orange'))
          }
          if (this.effStart().length > 0) {
            // 开生日胶囊小按钮（点击改期）：材质走 MaterialButton 的 Toggle 承载层
            MaterialButton({
              btnRadius: 10,
              btnMargin: { right: 8 },
              btnBg: this.subBg($r('app.color.bg_chip')),
              btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
              btnBorderW: GlassMaterial.borderWidth(),
              btnBorderC: GlassMaterial.borderColor(),
              btnOnClick: () => {
                this.openStartPicker();
              }
            }) {
              Text(`开学 ${this.effStart().slice(5)}`)
                .fontSize(11)
                .fontColor($r('app.color.accent_blue'))
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            }
          }
          if (this.effEnd().length > 0) {
            // 结束日胶囊小按钮（点击改期）：同上，材质走 MaterialButton 的 Toggle 承载层
            MaterialButton({
              btnRadius: 10,
              btnMargin: { right: 8 },
              btnBg: this.subBg($r('app.color.bg_chip')),
              btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
              btnBorderW: GlassMaterial.borderWidth(),
              btnBorderC: GlassMaterial.borderColor(),
              btnOnClick: () => {
                this.openEndPicker();
              }
            }) {
              Text(`结束 ${this.effEnd().slice(5)}`)
                .fontSize(11)
                .fontColor($r('app.color.accent_orange'))
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            }
          }
        }
        .width('100%')
        .margin({ bottom: 10 })

        // 月份 Swiper：左右滑动查看其他月份
        Swiper() {
          ForEach(this.calMonthList(), (ym: number) => {
            Column() {
              Text(`${ym % 100}月 ${Math.floor(ym / 100)}`)
                .fontSize(13)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                .fontColor($r('app.color.text_primary'))
                .width('100%')
                .margin({ top: 6, bottom: 6 })

              Row() {
                ForEach(Const.WEEK_SHORT, (d: string) => {
                  Text(d)
                    .fontSize(10)
                    .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                    .textAlign(TextAlign.Center)
                    .layoutWeight(1)
                }, (d: string) => d)
              }
              .width('100%')
              .padding({ bottom: 4 })

              ForEach(this.monthGrid(Math.floor(ym / 100), ym % 100), (row: string[]) => {
                Row() {
                  ForEach(row, (day: string, di: number) => {
                    Column() {
                      if (day.length > 0) {
                        // 日期数字：今日白字高亮；节假日橙红；调休补班蓝；周末灰；普通按学期内/过去判断
                        Text(day.slice(-2))
                          .fontSize(11)
                          .fontColor(
                            day === this.effectiveToday()
                              ? Color.White
                              : (this.dayType(day) === 'holiday'
                                ? $r('app.color.accent_orange')
                                : (this.dayType(day) === 'workday'
                                  ? $r('app.color.accent_blue')
                                  : (this.dayType(day) === 'weekend'
                                    ? GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))
                                    : (this.isInTerm(day)
                                      ? (day < this.effectiveToday()
                                        ? GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))
                                        : $r('app.color.text_primary'))
                                      : GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))))))
                          )
                          .fontWeight(this.fwMode === 'follow' ? (day === this.effectiveToday() ? FontWeight.Bold : FontWeight.Normal) : AppearanceStore.fontWeight(day === this.effectiveToday() ? FontWeight.Bold : FontWeight.Normal))
                          .width('100%')
                          .height(20)
                          .textAlign(TextAlign.Center)
                        // 节假日/调休角标：休=橙红小字，班=蓝小字，普通日期留空
                        if (this.dayType(day) === 'holiday' || this.dayType(day) === 'workday') {
                          Text(this.dayType(day) === 'holiday' ? '休' : '班')
                            .fontSize(7)
                            .fontColor(this.dayType(day) === 'holiday' ? $r('app.color.accent_orange') : $r('app.color.accent_blue'))
                            .width('100%')
                            .height(8)
                            .textAlign(TextAlign.Center)
                        }
                      }
                    }
                    .layoutWeight(1)
                    .height(28)
                    .justifyContent(FlexAlign.Center)
                    // 色带两端圆角（周一到周日为一条，两头收角）
                    .borderRadius({
                      topLeft: di === 0 ? 10 : 0,
                      bottomLeft: di === 0 ? 10 : 0,
                      topRight: di === row.length - 1 ? 10 : 0,
                      bottomRight: di === row.length - 1 ? 10 : 0
                    })
                    // 背景铺满整格 → 同一周（行内 7 天）连成一条色带；已过去的日期/周次显示为灰色
                    .backgroundColor(
                      day.length === 0
                        ? Color.Transparent
                        : (day === this.effectiveToday()
                          ? Theme.colorOf(this.themeColor)
                          : (day < this.effectiveToday()
                            ? 'rgba(128,138,136,0.22)'
                            : (this.isInTerm(day) ? this.weekColor(this.weekIndex(day)) : Color.Transparent)))
                    )
                  }, (day: string, di: number) => `${di}-${day}`)
                }
                .width('100%')
                .height(32)
                .margin({ bottom: 2 })
              }, (row: string[], ri: number) => `${ri}-${row.length}`)
            }
            .width('100%')
            .padding({ top: 6, bottom: 8 })
          }, (ym: number) => `${ym}`)
        }
        .index(this.calInitialIndex())
        .loop(false)
        .indicator(false)
        // 只保留当前月前后各一页的布局（2.5.5）：默认值偏保守，学期跨 6 个月时
        // 会多留几页的排版结果，滑动时才重建
        .cachedCount(1)
        .onChange((index: number) => {
          this.calPageIndex = index;
        })
        .width('100%')

        // 页码指示器（自绘）：位于月份内容下方，位置可精确控制，不遮挡日期
        // 彩色指示条加沉浸光感：材质承载层常驻，色条改半透明叠在材质上（彩色玻璃观感）
        Row({ space: 6 }) {
          ForEach(this.calMonthList(), (ym: number, i: number) => {
            Stack() {
              if (GlassMaterial.immSupported()) {
                MaterialCardLayer({ layerRadius: 3, layerShadow: false, layerForce: true })
              }
              Column()
                .width(i === this.calPageIndex ? 14 : 6)
                .height(6)
                .borderRadius(3)
                .backgroundColor(i === this.calPageIndex
                  ? Theme.rgba(Theme.colorOf(this.themeColor), 0.62)
                  : '#33000000')
            }
          }, (ym: number, i: number) => `caldot${i}`)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ top: 2, bottom: 2 })

        // 校历说明（来自校历 PDF 说明区）
        Column() {
          Text(T('校历说明'))
            .fontSize(11)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .width('100%')
          Text(T('第一学期 2026年9月7日至2027年1月15日，共19周，寒假5周。2026年9月5日报到注册，9月7日上课，新生另定。'))
            .fontSize(11)
            .lineHeight(18)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .width('100%')
            .margin({ top: 6 })
          Text(T('节假日：中秋 9.25-9.27、国庆 10.1-10.7（9.20/10.10 补班）、元旦 1.1-1.3（1.4 补班）。日历中「休」为放假日，「班」为调休上班日。'))
            .fontSize(11)
            .lineHeight(18)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .width('100%')
            .margin({ top: 4 })
        }
        .width('100%')
        .padding(12)
          .backgroundColor(this.subBg($r('app.color.bg_chip'))).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
          .borderRadius(12)
          .margin({ top: 6 })
        }
        .width('100%')
        .padding(16)
      }
      }
    }
    .width('100%')
    .margin({ top: 18 })
    // 日历设置面板（挂日历卡片外框；与根 Column / Scroll 上的其它弹层分属不同组件，避免冲突）
    .bindSheet($$this.showCalEditor, this.calEditorSheet(), {
      // 宽度对齐其他半模态面板（用户要求：平板/横屏下不再默认超宽）
      width: SheetUtil.sheetWidth(),
      height: SheetSize.FIT_CONTENT,
      // 关闭按钮/标题改由面板内 MaterialSheetPanel 自绘；显式透明底 + 材质模糊补上沉浸光感
      showClose: false,
      preferType: SheetType.BOTTOM,
      backgroundColor: Color.Transparent,
      blurStyle: sheetBlurStyle()
    })
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
    Column() {
    // 顶栏（2.10.13 起抽成独立组件）：它自己订阅 navProgress 并平移，
    // 不再由本页 @Builder 承担 —— 首页 3400 行，顶栏若留在这里做每帧刷新会拖垮整页。
    HomeTitleBar({
      // 走 T('第 {0} 周') 而不是拼串：顶栏是首页唯一常驻的字，切成 English 后
      // 这里曾是整屏唯一的中文（「第 8 周」），要杀掉进程重进也还是中文。
      weekLabel: this.isTermStarted() ? T('第 {0} 周', this.todayTeachingWeek()) : T('未开学'),
      termLabel: this.terms.length > 0 && this.selectedTermIndex < this.terms.length
        ? this.terms[this.selectedTermIndex].label
        : AppState.term.label,
      onTapTerm: (): void => {
        this.showTermSheet = true;
      }
    })
    if (this.isLandscape) {
      this.homeLandscape()
    } else {
    // 中间内容：可滚动；横屏/平板下内容限宽 720vp 并居中（一多适配）
    Row() {
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll() {
          Column() {
            // 顶栏占位（随内容滚走）：固定高度，位于悬浮渐变标题栏下方
            Column()
              .width('100%')
              .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
            // 头像卡片（始终显示；圆形头像由 showAvatar 开关控制）
            if (this.showSessionBanner()) {
              this.sessionBanner()
            }
            this.avatarCard()

            Column() {
              this.todayCard()
            }
            .margin({ top: 12 })

            Column() {
              this.quickEntries()
            }
            .margin({ top: 18 })

            // 近期考试在一卡通方卡之上（考试是"这周要发生的事"，比余额更该先看到）
            this.examSection()
            // 一卡通 + 图书馆并排方卡
            this.campusCards()
            this.messageSection()
            this.noticeSection()
            // 日历放最后：它是"查一下"的工具，不是每天要看的动态
            this.calendar()
            Column() {
              Text(T('数据来源: 南京医科大学教务系统')).fontSize(11)
                .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
              Text(T('南京医科大学教务处')).fontSize(11)
                .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
                .margin({ top: 3 })
              Text(T('"功能浏览"模式为本地模拟数据')).fontSize(11)
                .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
                .margin({ top: 3 })
            }
            .width('100%')
            .margin({ top: 20, bottom: 24 })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: this.uiDensity === 'compact' ? 8 : 12, bottom: this.uiDensity === 'compact' ? 76 : 100 }) // 底部预留悬浮底栏高度，避免内容被遮挡
          // 学期选择弹层（与根 Column 的通知弹层/Scroll 的网页弹层分置不同组件，避免同组件多 bindSheet 冲突）
          .bindSheet($$this.showTermSheet, this.termPickerSheet(), {
            width: SheetUtil.sheetWidth(),
            preferType: SheetType.BOTTOM,
            height: SheetSize.FIT_CONTENT,
            // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
            showClose: false,
            dragBar: true,
            // 必须显式透明：不透明底（默认白/bg_card）会把 MaterialSheetPanel 的材质整块盖住
            backgroundColor: Color.Transparent,
            blurStyle: sheetBlurStyle()
          })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
        .edgeEffect(EdgeEffect.Spring)
        // 沉浸浏览：滚动方向检测 → 跟手推走/拉回底栏，顶栏过半跟随
        .onScroll((_x: number, y: number) => {
          this.handleHomeScroll(y);
        })
        // 松手后收尾：过半藏到底，否则全露（否则会停在半透明状态）
        .onScrollStop(() => {
          // 收尾目标交给顶栏：底栏最终停在 0/1，顶栏必须跟着停在同一个状态
          NavImmersive.onScrollStop();
        })
        // 通知文章页（教务处官网）挂在内层 Scroll，与根组件的通知弹层分离（同组件多 bindSheet 仅最后一个生效）
        .bindSheet($$this.showWebSheet, this.webSheet(), {
          width: SheetUtil.sheetWidth(),
          preferType: SheetType.BOTTOM,
          height: SheetSize.LARGE,
          dragBar: false,
          backgroundColor: Color.Transparent,
          blurStyle: sheetBlurStyle()
        })
      }
      .onRefreshing(() => { this.onRefresh(); })
      }
      .width(DeviceForm.contentWOf(this.uiSizeClass))
      .constraintSize({ maxWidth: '100%' })
      .height('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center) // 横屏/平板下 Scroll 水平居中
    }
    }
    .width('100%')
    .height('100%')
    // 壁纸功能：页面根背景透明，让主框架底层的全局壁纸透出（无壁纸时由 MainView 底层 bg_page 兜底）
    .backgroundColor(Color.Transparent)
    }
    .width('100%')
    .height('100%')
    // 灰字广播依赖登记：grayTick 变化触发整页重算 graySecondary/grayTertiary 文本色（恒真不改变视觉）
    .opacity(this.grayTick >= 0 ? 1 : 1)
    /**
     * 重新变得可见时补读一次两张卡的缓存。
     *
     * 这是「去图书馆/一卡通页登录完返回，首页卡片还是 —」的第二道保险：
     * tab 切换里首页不一定重建，`aboutToAppear` 不会重跑，只能靠可见性变化兜住。
     * 顺带把 `disposed` 复位 —— 能触发这个回调说明组件活着，之前那次置真已经不成立。
     */
    .onVisibleAreaChange([0.0, 1.0], (isVisible: boolean, ratio: number): void => {
      if (!isVisible || ratio <= 0) {
        return;
      }
      this.disposed = false;
      this.loadEcardCard();
      this.loadLibCard();
    })
  }

  /**
   * 横屏两列区的最大宽度（vp）；0 = 不限制。
   * 两列各占一半时，PC 全屏 2560 宽会让每列 1280 —— 卡片被拉成横条，读起来很累。
   * 这里给整块两列区一个上限，父级 Column 默认水平居中，于是自动居中收窄。
   */
  private landscapeCap(): number {
    const s: string = this.uiSizeClass;
    if (s === DeviceForm.HUGE) {
      return 1600;
    }
    if (s === DeviceForm.EXPANDED) {
      return 1280;
    }
    return 0;
  }

  @Builder
  homeLandscape() {
    Row() {
      // 左列：头像 / 今日课程 / 校历 / 快捷入口
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll() {
          Column() {
            // 顶栏占位（随内容滚走）：固定高度，与左/右列保持一致
            Column()
              .width('100%')
              .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
            if (this.showSessionBanner()) {
              this.sessionBanner()
            }
            this.avatarCard()
            Column() {
              this.todayCard()
            }
            .margin({ top: 12 })
            Column() {
              this.quickEntries()
            }
            .margin({ top: 12 })
            this.campusCards()
          }
          .width('100%')
          .padding({ left: 16, right: 8, top: this.uiDensity === 'compact' ? 8 : 12, bottom: this.uiDensity === 'compact' ? 76 : 100 })
        }
        .layoutWeight(1)
        .height('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
        .edgeEffect(EdgeEffect.Spring)
        // 横屏/平板是两列各自独立滚动：这两列以前**完全没接沉浸**，
        // 所以在平板横屏、PC 上首页怎么滑底栏都不动（竖屏正常）。
        // 喂的是每帧位移量（Scroll 语义），两列共用增量通道，不再需要各自的 key
        .onScroll((_x: number, offY: number) => { this.handleHomeScroll(offY); })
        .onScrollStop(() => { NavImmersive.onScrollStop(); })
        .onReachStart(() => { NavImmersive.revealFromEdge(); })
        .bindSheet($$this.showTermSheet, this.termPickerSheet(), {
          width: SheetUtil.sheetWidth(),
          preferType: SheetType.BOTTOM,
          height: SheetSize.FIT_CONTENT,
          // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
          showClose: false,
          dragBar: true,
          backgroundColor: Color.Transparent,
          blurStyle: sheetBlurStyle()
        })
      }
      .layoutWeight(1)
      .height('100%')
      .onRefreshing(() => { this.onRefresh(); })

      // 右列：考试 / 消息 / 通知
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll() {
          Column() {
            // 顶栏占位（随内容滚走）
            Column()
              .width('100%')
              .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
            this.examSection()
            this.messageSection()
            this.noticeSection()
            // 日历在右列最末（全局最后一块内容）
            this.calendar()
            Column() {
              Text(T('数据来源: 南京医科大学教务系统')).fontSize(11)
                .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
              Text(T('南京医科大学教务处')).fontSize(11)
                .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
                .margin({ top: 3 })
              Text(T('"功能浏览"模式为本地模拟数据')).fontSize(11)
                .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
                .margin({ top: 3 })
            }
            .width('100%')
            .margin({ top: 20, bottom: 24 })
          }
          .width('100%')
          .padding({ left: 8, right: 16, top: this.uiDensity === 'compact' ? 8 : 12, bottom: this.uiDensity === 'compact' ? 76 : 100 })
        }
        .layoutWeight(1)
        .height('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
        .edgeEffect(EdgeEffect.Spring)
        // 右列同理（每帧位移量，与左列共用增量通道）
        .onScroll((_x: number, offY: number) => { this.handleHomeScroll(offY); })
        .onScrollStop(() => { NavImmersive.onScrollStop(); })
        .onReachStart(() => { NavImmersive.revealFromEdge(); })
        .bindSheet($$this.showWebSheet, this.webSheet(), {
          width: SheetUtil.sheetWidth(),
          preferType: SheetType.BOTTOM,
          height: SheetSize.LARGE,
          dragBar: false,
          backgroundColor: Color.Transparent,
          blurStyle: sheetBlurStyle()
        })
      }
      .layoutWeight(1)
      .height('100%')
      .onRefreshing(() => { this.onRefresh(); })
    }
    .width('100%')
    .layoutWeight(1)
    .align(Alignment.Top)
    // 超宽窗口限宽（父级 Column 默认水平居中，限宽后自动居中）
    .constraintSize({ maxWidth: this.landscapeCap() > 0 ? this.landscapeCap() : '100%' })
  }

  @Builder
  webSheet() {
    // 网页弹层也走沉浸光感面板：标题进面板（AppState.webTitle 动态传入）
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelTitle: AppState.webTitle, panelShowClose: true, panelOnClose: (): void => { this.showWebSheet = false; } }) {
      WebSurface()
    }
  }
}