/**
 * 主框架：Navigation（承载二级页面）+ HdsTabs 内容区 + 悬浮胶囊底栏（双模式）。
 *
 * 底栏演进史（务必按顺序读，否则会重复踩坑）：
 *   · 2.5.0 之前：HdsTabs.barFloatingStyle 实现悬浮胶囊，沉浸隐藏用 `barBottomMargin: -160`
 *     （负 Length 属非法值），一次赋值即让悬浮样式永久失效 → 用户看到"悬浮导航栏失效"，
 *     且在低版本 ROM / 开源鸿蒙上整段配置被忽略，底栏退化成通栏。
 *   · 2.5.0：改为 `view/FloatingTabBar` 全自绘（胶囊 + 毛玻璃 + 主题色高亮块 + 平移隐藏），
 *     HdsTabs 只承载内容（barHeight=0），双端共用、不再分叉。
 *   · 2.10.12：**重新分叉**，原因见下。
 *
 * 为什么 2.10.12 又分叉（用户要求「用官方方式做滑动隐藏，不要自己瞎尝试」）：
 *   官方滚动隐藏底栏只有三条路径，且开篇硬警告 A 系与 C 不可同时使用——
 *     A. UIContext.bindTabsToScrollable(tabsController, scroller)（@since 13，需给每个滚动容器
 *        单独建 Scroller；本工程有 17 个滚动容器，改造面过大）
 *     B. HdsTabsController.applyHideAnimation(HdsAnimationMode.SCROLL_ANIMATION)（HDS 6.1/23+，
 *        见 @hms.hds.hdsBaseComponent.d.ets:5845）——**它自己驱动动画，不需要外部喂进度**
 *     C. TabsController.setTabBarTranslate / setTabBarOpacity（@since 13，@ohos.arkui.UIContext）
 *   三条路径**全部只作用于 Tabs 自己渲染的 bar 节点**，对 FloatingTabBar 这种自绘组件完全无效。
 *   所以要用官方能力，就只能让 Tabs 自己渲染底栏（barHeight > 0 + tabBar 自定义项）。
 *
 * 双模式实现（`common/TabBarMode.ets` 运行时判定，结果缓存）：
 *   · nativeBar = true  → Tabs tabBar 用 `@Builder tabItem()` + `barFloatingStyle()` 让胶囊浮起来，
 *     **隐藏走 C**：沿用已经调好的 NavImmersive 进度模型，经 `barSink` 推给
 *     `setTabBarTranslate({y}) + setTabBarOpacity(1-p)`。选 C 不选 B 的原因：
 *     B 完全接管动画，跟手程度由系统定，且与现有「下滑 150vp 推走 / 上滑 1.8 倍回显 /
 *     松手过半补 1」这套已经调好的手感对不上；C 只是把进度写到 bar 上，手感完全复用。
 *     （B 与 C 并非互斥关系——官方警告的是 A 系与 C，B 属 HDS 自己的封装，这里没用。）
 *   · nativeBar = false → 沿用 FloatingTabBar 自绘 + NavImmersive 跟手隐藏（OH / 低版本 ROM）
 *   判据为 API ≥ 26 且 canIUse('SystemCapability.UIDesign.HDSComponent.Core')，
 *   因此**开源鸿蒙版永远走自绘**（OH 无 UIDesignKit），这也是本文件留在
 *   `tools/sync-oh.py` KEEP_AS_IS 白名单里的原因——两版从这里开始必须不同。
 *   两种模式下 `NavHotZone`（底部 24vp 热区）都渲染，native 模式靠它把收起的底栏叫回来。
 *
 * 页面底色：由 `AppearanceStore.pageBackground()` 派生（内置主题色染色；
 * 自定义 hex 需开启「高权限自定义主题色」）——移植自参考项目 miha_hm 的页面底色染色。
 * 新增页面路由：BackgroundCropPage（背景裁剪）/ FontManagePage（字体管理）。
 */
import { DataStore } from '../common/DataStore';
import { LogStore } from '../common/LogStore';
import { HdsTabs, HdsTabsController, hdsMaterial, HdsTabsFloatingStyle } from '@kit.UIDesignKit';
import { AppState, ContinueSnap } from '../common/AppState';
import { AppearanceStore } from '../common/AppearanceStore';
import { Const } from '../common/Constants';
import { GlassMaterial } from '../common/GlassMaterial';
import { NavImmersive, NavProgressSink } from '../common/NavImmersive';
import { useNativeBar, tabBarModeReason } from '../common/TabBarMode';
import { Wallpaper } from '../common/Wallpaper';
import { WallpaperTone } from '../common/WallpaperTone';
import { AboutPage } from './AboutPage';
import { AcademicPage } from './AcademicPage';
import { ExamPage } from './ExamPage';
import { HomeView } from './HomeView';
import { KxjsPage } from './KxjsPage';
import { MineView } from './MineView';
import { NewsDetailPage } from './NewsDetailPage';
import { CollegeNoticePage } from './CollegeNoticePage';
import { NewsPage } from './NewsPage';
import { LogPage } from './LogPage';
import { SearchResultPage } from './SearchResultPage';
import { WebViewPage } from './WebViewPage';
import { WallpaperPage } from './WallpaperPage';
import { BackgroundCropPage } from './BackgroundCropPage';
import { FontManagePage } from './FontManagePage';
import { FloatingTabBar } from './FloatingTabBar';
import { NavHotZone } from './common/NavHotZone';
import { WechatOAPage } from './WechatOAPage';
import { NoticeDetailPage, NoticePage } from './NoticePage';
import { PrivacyPage } from './PrivacyPage';
import { TermsPage } from './TermsPage';
import { ScheduleView } from './ScheduleView';
import { ScorePage } from './ScorePage';
import { CloudClassPage } from './CloudClassPage';
import { TodaySchedulePage } from './TodaySchedulePage';
import { TeachingCalendarPage } from './TeachingCalendarPage';
import { LibraryPage } from './LibraryPage';
import { EcardPage } from './EcardPage';
import { NoticeCenterPage } from './NoticeCenterPage';
import { JwNoticeDetailPage } from './JwNoticeDetailPage';
import { ChangelogPage } from './ChangelogPage';
import { NotifySettingsPage } from './NotifySettingsPage';
import { PageProtectPage } from './PageProtectPage';
import { LanguagePage } from './LanguagePage';
import { CardManagePage } from './CardManagePage';
import { CardAppearancePage } from './CardAppearancePage';
import { CourseRawPage } from './CourseRawPage';
import { QuickSelectPage } from './QuickSelectPage';
import { ResponsiveUtil } from '../common/ResponsiveUtil';
import { DeviceForm } from '../common/DeviceForm';
import { AntiPeepManager } from '../common/AntiPeepManager';
import { AntiPeepOverlay } from './common/AntiPeepOverlay';
import { PrivacyShieldOverlay } from './common/PrivacyShieldOverlay';
import { T, I18n } from '../common/I18n';
import { Theme } from '../common/ThemeUtil';
import { LengthMetrics, ColorMetrics } from '@kit.ArkUI';
import { window } from '@kit.ArkUI';
import EntryAbility from '../entryability/EntryAbility';

@Component
export struct MainView {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  /** 左右安全区（px）：横屏 / 折叠屏展开时系统栏在侧边，由 EntryAbility.publishInsets 广播 */
  @StorageProp('leftInsetPx') leftInsetPx: number = 0;
  @StorageProp('rightInsetPx') rightInsetPx: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 壁纸蒙版开关（关闭时不叠加可读性遮罩） */
  @StorageProp('wallpaperMask') wallpaperMask: boolean = true;
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 高权限自定义主题色开关（登记依赖：切换后页面底色即时刷新） */
  @StorageProp('customAccentFull') customAccentFull: boolean = false;
  /** 页面背景色（广播键）：沾色/主题/深色/高权限开关变化时由 AppearanceStore.broadcastDerived() 重写 */
  @StorageProp('pageBackground') pageBgBc: string = '';
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  /** 全局壁纸 id（'b1'..'b6' 预置 / 'c:<path>' 自定义 / 'none'=未启用） */
  @StorageProp('wallpaperId') wallpaperId: string = 'none';
  /** 壁纸亮度（自动对比度适配用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  /** 是否 PC 窗口化（非全屏/最大化）：窗口底部无系统安全区，底栏需额外留白 */
  @StorageProp('winFloating') winFloating: boolean = false;
  /**
   * 是否处于「电脑形态」（含 MatePad Edge 的电脑模式）。
   * 声明即订阅：用户切到电脑模式时底栏留白要立刻重算，不能等下次重启。
   */
  @StorageProp('uiPcMode') pcMode: boolean = false;
  /** 二级页面请求切换底部 Tab（如今日课表页的「查看完整课表」）：-1 表示无请求 */
  @Watch('onSwitchTabRequest') @StorageProp('switchTabRequest') switchTabReq: number = -1;
  @State currentIndex: number = 0;
  /** 接续恢复中的目标 Tab（-1 = 无恢复任务）：轮询驱动时用它做守卫与日志确认 */
  private restoringTab: number = -1;
  /** 接续恢复待打开的二级页路由（空 = 只切 Tab） */
  private pendingContinueRoute: string = '';
  /** 接续恢复的定时器句柄：组件销毁必须全停，否则闭包抓着已销毁的页面树继续跑（泄漏 + 乱跳） */
  private continueTimers: number[] = [];
  /** 接续恢复会话号：每次新恢复自增，旧轮询看到不一致立即自杀，避免两套恢复互相拉扯 */
  private continueSeq: number = 0;
  /**
   * 沉浸隐藏态（0.5 处翻转一次的布尔边沿，见 NavImmersive.KEY_HIDDEN）。
   * 只用于状态栏图标明暗：顶栏藏起来后状态栏直接压在壁纸上，深色壁纸配深色图标就看不见了。
   * 订阅它而不是 navProgress —— 窗口 API 是跨进程调用，绝不能每帧写。
   */
  @StorageProp('navHidden') @Watch('applyStatusBarTone') navHidden: boolean = false;
  /**
   * 滚动时自动隐藏悬浮底栏（设置里可关，默认开）。
   * 关掉后底栏恒在：`NavImmersive.attach(false)` 会把进度归零并且不再响应滚动。
   */
  @StorageProp('navAutoHide') @Watch('applyNavImmersion') navAutoHide: boolean = true;
  /**
   * 形态广播三兄弟 + 窗口高度：任何一个变了，都说明"屏幕换了"。
   *
   * 布局重排后原来的滚动内容可能已经不足一屏，这时底栏若还藏着就再没有手势能叫回来
   * （尤其折叠屏半折、平板分屏、PC 拖窗口这类"高度骤减"的场景）。
   * 所以这四项任一变化都直接归位，不做动画（避免和旋转/折叠的系统动画打架）。
   */
  @StorageProp('uiColumns') @Watch('onDeviceFormChanged') uiColumns: number = 1;
  @StorageProp('uiForm') @Watch('onDeviceFormChanged') uiForm: string = '';
  @StorageProp('uiSizeClass') @Watch('onDeviceFormChanged') uiSizeClass: string = '';
  @StorageProp('uiWinH') @Watch('onWinHeightChanged') uiWinH: number = 0;
  /** 上一次窗口高（判定"高度骤变"用；-1 = 还没记录） */
  private lastWinH: number = -1;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /**
   * 底栏高亮专用状态（与页面解耦）：点击 tab 时立即更新（图标/文字即时变色），
   * 页面切换只交给 changeIndex(index) 带动画执行；currentIndex 在 onChange
   * （动画完成）才同步。此前点击直接赋值 currentIndex → HdsTabs 的 index 参数瞬跳，
   * 外观设置的「页面平滑切换」动画被完全绕过（开关无效的根因）。
   */
  @State activeIndex: number = 0;
  /** 主页页面平滑切换（外观设置）：开启后页签切换带页面滑动过渡 */
  @StorageProp('smoothPageSwitch') smoothPageSwitch: boolean = true;
  private tabsController: HdsTabsController = new HdsTabsController();
  /**
   * 底栏模式（2.10.12）：满足条件时用官方 HdsTabs 悬浮 bar（滚动显隐走官方
   * `setTabBarTranslate` / `setTabBarOpacity`），否则回落自绘 FloatingTabBar。
   * 判定是纯函数 + 结果缓存，build 里可以放心读。
   */
  @State nativeBar: boolean = false;
  /** 原生 bar 的隐藏进度通道：NavImmersive 进度 → bar 位移/透明度 */
  private barSink: NavProgressSink | null = null;
  /**
   * `barFloatingStyle` 实例缓存：该方法在 build 里被调用，返回新对象会让 HDS
   * 重新下发整套官方材质（每帧重挂 = 发热 + 发糊）。按边距缓存，边距不变就复用同一实例。
   * 与 `attributeModifier` 实例变化触发 `systemMaterial` 重设是同一类坑。
   */
  private floatingStyleCache: HdsTabsFloatingStyle | null = null;
  private floatingStyleMargin: number = -1;
  onLogout: () => void = () => {
  };
  /** 前往登录页（不退出登录）：由 MineView 退出弹窗触发，向上传给 Index */
  onGotoLogin: () => void = () => {
  };

  /**
   * 悬浮底栏距窗口底部的距离（vp）。
   * - 常规（手机 / 平板 / PC 全屏、最大化）：仅让出系统导航条安全区，尽量贴底；
   * - PC 窗口化（浮动窗口）：窗口底部没有系统安全区，沿用"贴底"会显得过低，
   *   故保底留出 16vp，与全屏观感一致；
   * - 智慧屏：没有手势导航条，但遥控器操作需要更大的"停靠区"，保底 24vp。
   * 判定走 `this.pcMode`（订阅键）而不是每次现调 `DeviceForm.pcMode()`：
   * 后者不进依赖图，用户切换 MatePad Edge 模式后底栏不会重算。
   */
  private barBottomMargin(): number {
    const inset: number = this.getUIContext().px2vp(this.bottomInsetPx);
    const base: number = 4 + inset;
    if (DeviceForm.isTv()) {
      return Math.max(base, 24);
    }
    if (this.pcMode && this.winFloating) {
      return Math.max(base, 16);
    }
    return base;
  }

  /** Tab 序号 → 灰字活动页 key（每页/角色单独灰字色的生效上下文） */
  static tabPageKey(index: number): string {
    if (index === 1) {
      return 'schedule';
    }
    if (index === 2) {
      return 'score';
    }
    if (index === 3) {
      return 'news';
    }
    if (index === 4) {
      return 'mine';
    }
    return 'home';
  }

  /** 页面出现：处理桌面卡片点击跳转（AppState.openPageRequest）+ 多端流转恢复 */
  /**
   * 应用接续可恢复的二级页白名单。
   *
   * 为什么要白名单：接续快照来自**另一台设备**，可能停在旧版本才有的页面；直接
   * `pushPath({name})` 一个没注册的名字，Navigation 会建出一个空 NavDestination
   * （白屏、底栏还在，用户完全不知道发生了什么）。白名单把这类脏数据挡在外面。
   * 需要入参的页面（新闻详情 / WebView）故意不在列表里 —— 没有 id/url 恢复出来也是空的。
   *
   * ⚠ 2.10.37 把两个详情页移出白名单：`ROUTE_NOTICE_DETAIL` / `ROUTE_JW_NOTICE_DETAIL`
   *   之前虽然在白名单里，但它们**都依赖 AppState.currentNotice** 取内容（页面本身不收参数）。
   *   接续只恢复路由名、不恢复那个对象，于是目标设备上 `currentNotice === null`，
   *   页面拿 `EMPTY_NOTICE` 渲染 —— 用户看到的就是"接续过去是空白的通知详情"，
   *   正好和这条注释的约定自相矛盾。宁可停在上层列表页，也不要开一个空白详情。
   */
  private static readonly CONTINUE_ROUTES: string[] = [
    Const.ROUTE_EXAM, Const.ROUTE_NOTICE, Const.ROUTE_ACADEMIC,
    Const.ROUTE_SCORE, Const.ROUTE_ABOUT, Const.ROUTE_CHANGELOG, Const.ROUTE_NOTIFY_SETTINGS,
    Const.ROUTE_LANGUAGE, Const.ROUTE_CARD_MANAGE, Const.ROUTE_COURSE_RAW, Const.ROUTE_QUICK_SELECT,
    Const.ROUTE_EMPTY_ROOM, Const.ROUTE_LOG, Const.ROUTE_SEARCH, Const.ROUTE_WALLPAPER,
    Const.ROUTE_FONT_MANAGE, Const.ROUTE_WECHAT_OA, Const.ROUTE_COLLEGE_NOTICE, Const.ROUTE_CLOUD_CLASS,
    Const.ROUTE_TODAY_SCHEDULE, Const.ROUTE_TEACHING_CALENDAR, Const.ROUTE_LIBRARY,
    Const.ROUTE_ECARD, Const.ROUTE_NOTICE_CENTER, Const.ROUTE_BG_CROP,
    Const.ROUTE_PAGE_PROTECT
  ];

  /** 路由名过白名单（不在列表里一律当作"没有二级页"） */
  private static safeContinueRoute(route: string): string {
    if (route.length === 0) {
      return '';
    }
    return MainView.CONTINUE_ROUTES.indexOf(route) >= 0 ? route : '';
  }

  /** 停掉当前接续恢复的全部定时器，并让在途轮询失效 */
  private stopContinueRestore(): void {
    this.continueSeq++;
    for (const t of this.continueTimers) {
      clearTimeout(t);
    }
    this.continueTimers = [];
    this.restoringTab = -1;
    this.pendingContinueRoute = '';
  }

  /**
   * 应用接续恢复（轮询状态机，替代原来的 700/1200/1400ms 三段魔法延时）。
   *
   * 原实现有四个实际问题：
   *  1. `currentIndex` 与 `changeIndex` 双写驱动 —— HdsTabs 的 index 属性一变就重排，
   *     与 controller 的动画切页互相打架，实测会抖一下才到位；
   *  2. 固定 700ms 等 controller 就绪，慢设备上不够（切页被吞），快设备上白等；
   *  3. 二级页固定 1400ms push，与 Tab 重试（最长 700+1200+900=2800ms）不同步 ——
   *     Tab 还没到位就把详情页压上去了，表现为"详情页下面是错的 Tab"；
   *  4. 失败弹「接续恢复未完成」——接续是背景行为，弹窗只会让用户以为应用坏了。
   *
   * 现在改成：只调 changeIndex 并**轮询确认**（onChange 会把 currentIndex 写回），
   * Tab 到位后再串行 push 二级页；全程只记日志，静默失败。
   */
  private restoreContinueState(): void {
    const snap: ContinueSnap | null = AppState.consumeContinueState();
    if (snap === null) {
      return;
    }
    this.stopContinueRestore();
    const seq: number = this.continueSeq;
    const tab: number = snap.tab;
    const route: string = MainView.safeContinueRoute(snap.route);
    AppState.currentTabIndex = tab;
    this.restoringTab = tab;
    this.pendingContinueRoute = route;
    if (snap.route.length > 0 && route.length === 0) {
      LogStore.log('流转', '接续恢复', '路由已过滤', `${snap.route}（不在可恢复白名单）`);
    }
    LogStore.log('流转', '接续恢复', '开始', `tab=${tab} route=${route.length > 0 ? route : '-'}`);
    // 首帧先让 HdsTabs 完成挂载：下一轮宏任务再开始驱动，避免 aboutToAppear 里同步改被吞
    this.continueTimers.push(setTimeout(() => {
      this.driveContinueTab(seq, tab, 0);
    }, 60));
  }

  /**
   * 阶段 1 的轮询间隔：**前密后疏**。
   *
   * 改前是固定 80ms：controller 通常在 1~2 轮（<200ms）就绪，而慢设备上要 40 轮（3.2s）。
   * 固定间隔对两头都不合适 —— 快设备白等、慢设备总时长过长。
   * 现在 12 次以内用 50ms（覆盖绝大多数"一次就到位"的情况，感知更快），
   * 之后退到 100ms（慢设备上减少无效唤醒，总时长仍封顶约 3.4s）。
   */
  private static continuePollDelay(tries: number): number {
    return tries < 12 ? 50 : 100;
  }

  /** 阶段 1：反复下发 changeIndex 直到 onChange 把 currentIndex 写回目标值（上限 40 轮） */
  private driveContinueTab(seq: number, tab: number, tries: number): void {
    if (seq !== this.continueSeq) {
      return;
    }
    if (this.currentIndex === tab) {
      this.afterContinueTab(seq, tab);
      return;
    }
    if (tries > 40) {
      LogStore.log('流转', '接续恢复', '放弃', `目标tab=${tab} 实际tab=${this.currentIndex}`);
      this.stopContinueRestore();
      return;
    }
    try {
      // 只走 controller：HdsTabs 的 index 参数保持初值，由它带动内容与动画，不会出现双写打架
      this.tabsController.changeIndex(tab);
    } catch (e) {
      // controller 尚未绑定：这一轮无效，下一轮再试
    }
    this.continueTimers.push(setTimeout(() => {
      this.driveContinueTab(seq, tab, tries + 1);
    }, MainView.continuePollDelay(tries)));
  }

  /** 阶段 2：Tab 已到位，补齐高亮/灰字页 key/沉浸归位，再决定是否叠二级页 */
  private afterContinueTab(seq: number, tab: number): void {
    if (seq !== this.continueSeq) {
      return;
    }
    this.activeIndex = tab;
    this.restoringTab = -1;
    AppState.currentTabIndex = tab;
    GlassMaterial.setTabPage(MainView.tabPageKey(tab));
    try {
      NavImmersive.releaseAnchor();
      NavImmersive.show(true);
    } catch (e) {
      // 沉浸控制器未就绪时忽略
    }
    LogStore.log('流转', '接续恢复', 'Tab已到位', `tab=${tab}`);
    const route: string = this.pendingContinueRoute;
    if (route.length === 0) {
      LogStore.log('流转', '接续恢复', '完成', `tab=${tab}（无二级页）`);
      this.stopContinueRestore();
      return;
    }
    // 给内容区一帧渲染余量：NavDestination 建在"还没内容"的 Tab 上会被后续渲染顶掉
    this.continueTimers.push(setTimeout(() => {
      this.pushContinueRoute(seq, route, 0);
    }, 160));
  }

  /** 阶段 3：把二级页叠上去（失败重试 6 次，每次 120ms） */
  private pushContinueRoute(seq: number, route: string, tries: number): void {
    if (seq !== this.continueSeq) {
      return;
    }
    if (tries > 6) {
      LogStore.log('流转', '接续恢复', '失败', `route=${route} 重试超限`);
      this.stopContinueRestore();
      return;
    }
    try {
      if (AppState.stack.size() > 0) {
        // 栈里已经有页面（异常残留）：不重复压栈，视为已恢复
        LogStore.log('流转', '接续恢复', '完成', `route=${route}（栈已有${AppState.stack.size()}页）`);
        this.stopContinueRestore();
        return;
      }
      AppState.stack.pushPath({ name: route });
      LogStore.log('流转', '接续恢复', '完成', `route=${route}`);
      this.stopContinueRestore();
    } catch (e) {
      LogStore.log('流转', '接续恢复', '路由重试', `${route} 第${tries + 1}次 ${LogStore.errorOf(e as Object)}`);
      this.continueTimers.push(setTimeout(() => {
        this.pushContinueRoute(seq, route, tries + 1);
      }, 120));
    }
  }

  /** 处理外部跳转请求（冷启动 aboutToAppear 与热启动订阅共用） */
  private handleOpen(req: string): void {
    if (req.length === 0) {
      return;
    }
    // 外部跳转＝绝对定位，必须先清掉栈里的二级页。
    // 反例（2026-11-25 真机实测）：先跳「一卡通」留下一个 NavDestination，
    // 再跳「校园新闻」只改了 Tab index —— 页面被栈顶的一卡通整层盖住，用户看到的还是旧页。
    // 桌面卡片那种"叠加"语义是历史行为，外部入口（小艺意图）必须能从任何位置一律落到位。
    try {
      AppState.stack.clear();
    } catch (e) {
      // 栈尚未绑定 Navigation 时 clear 可能抛异常（冷启动首帧），忽略即可
    }
    // 小艺意图：校园新闻本身就是 Tab 3，必须**先于**下面「先回首页」那段处理，
    // 否则会先切到 Tab 0 再切回 Tab 3，用户看到一次无谓的闪动。
    if (req === 'news') {
      AppState.openPageRequest = '';
      if (this.currentIndex !== 3) {
        this.activeIndex = 3;
        this.currentIndex = 3;
        this.tabsController.changeIndex(3);
      }
      return;
    }
    // 先切到首页 Tab（无论哪种 open，都以此为入口）
    if (this.currentIndex !== 0) {
      this.currentIndex = 0;
      this.activeIndex = 0;
      this.tabsController.changeIndex(0);
    }
    if (req === 'exam-pick') {
      // 跳转到「考试安排」页。⚠ 这里**不能**清 openPageRequest：
      // ExamPage.aboutToAppear 要靠它认领「卡片/意图进来」这个事实（置 enterFromCard）后自动弹选择框，
      // 提前清掉会让弹窗永远不出现（2026-11-25 真机踩过）。由 ExamPage 消费后自清。
      AppState.stack.pushPath({ name: Const.ROUTE_EXAM });
    } else if (req === 'exam') {
      // 通知点击：直达考试安排页
      AppState.openPageRequest = '';
      AppState.stack.pushPath({ name: Const.ROUTE_EXAM });
    } else if (req === 'score') {
      // 通知点击：直达成绩页
      AppState.openPageRequest = '';
      AppState.stack.pushPath({ name: Const.ROUTE_SCORE });
    } else if (req === 'notice') {
      // 通知点击：直达通知页
      AppState.openPageRequest = '';
      AppState.stack.pushPath({ name: Const.ROUTE_NOTICE });
    } else if (req === 'today') {
      // 桌面「今日课程 / 课程预告」卡片点击：直接进今日课表二级页。
      // 注意顺序：必须先于下面的课表 Tab 分支判断，否则 req='today' 会落到 else 只回首页。
      AppState.openPageRequest = '';
      AppState.stack.pushPath({ name: Const.ROUTE_TODAY_SCHEDULE });
    } else if (req === 'schedule' || req === 'weekly' || req === 'next-class') {
      // 通知/实况窗/桌面卡片点击：切到课表 Tab（weekly、next-class 是新卡片的入口）
      AppState.openPageRequest = '';
      if (this.currentIndex !== 1) {
        this.activeIndex = 1;
        this.currentIndex = 1;
        this.tabsController.changeIndex(1);
      }
    } else if (req === 'academic') {
      // 桌面「学业成绩」卡片点击：直接打开学业情况页
      AppState.openPageRequest = '';
      AppState.stack.pushPath({ name: Const.ROUTE_ACADEMIC });
    } else if (req === 'empty-room' || req === 'calendar' || req === 'library' || req === 'ecard') {
      // 小艺「跳转 App 功能页」意图（insightintents/JumpPageExecutor.ets）与「我的」页共用同一批二级页。
      // 单独走一组分支而不是并进上面几处：这四页都是无入参的独立页面，
      // 与通知/卡片跳转的语义不同，混在一起以后改一处容易误伤另一处。
      AppState.openPageRequest = '';
      if (req === 'empty-room') {
        AppState.stack.pushPath({ name: Const.ROUTE_EMPTY_ROOM });
      } else if (req === 'calendar') {
        AppState.stack.pushPath({ name: Const.ROUTE_TEACHING_CALENDAR });
      } else if (req === 'library') {
        AppState.stack.pushPath({ name: Const.ROUTE_LIBRARY });
      } else {
        AppState.stack.pushPath({ name: Const.ROUTE_ECARD });
      }
    } else {
      // 'home' 或其它：仅回到首页
      AppState.openPageRequest = '';
    }
  }

  aboutToDisappear(): void {
    AppState.clearOpenPageListener();
    // 接续恢复订阅与在途定时器必须收干净：闭包持有 this（连同 tabsController 与整棵页面树）
    AppState.clearContinueListener();
    this.stopContinueRestore();
    // 防窥：本页是全应用唯一登记点，卸载必须注销，否则监听一直挂在系统里
    AntiPeepManager.release('shell');
    // 静态字段是进程级的，会活过本组件实例。统一交给 NavImmersive.detach() 收尾：
    // 停定时器、原生 bar 归位、进度归零并广播。不这么做的话，旧闭包会一直抓着
    // 已销毁的 MainView（连同 tabsController 与整棵页面树）→ 泄漏，
    // 且下次挂载时底栏会"一进来就是藏着的"。
    this.barSink = null;
    NavImmersive.detach();
  }

  aboutToAppear(): void {
    // 防窥：整个应用只需要在这里登记一次 —— 蒙层挂在 build() 根 Stack 的最上层，
    // 覆盖 5 个 Tab 与全部二级页，不必每个页面各写一遍 acquire/AntiPeepOverlay。
    // （学业页与成绩页内部还各留了一层，属冗余保险，视觉上完全重合，不影响观感）
    AntiPeepManager.acquire('shell');
    // 多端流转（应用接续）：从 DataStore 读取快照并驱动恢复。
    // 关键点：
    //  1) 状态来自持久化，不依赖 AppStorage 在 Ability.onCreate 阶段的写入时序；
    //  2) 必须等 TabsController 与 Navigation 栈就绪后再切换，否则 index 改了但页面不渲染（空白）；
    //  3) 消费后立刻清 pending，避免下次普通启动又跳到接续页。
    this.restoreContinueState();
    // 热启动接续：目标设备应用还在后台时系统走 onNewWant，本页不会重新挂载，
    // 所以必须订阅一个实时通道，由 EntryAbility 主动通知过来再恢复一次。
    AppState.setContinueListener(() => {
      this.restoreContinueState();
    });
    // 底栏模式：满足官方能力条件就用 HdsTabs 原生悬浮 bar，否则自绘（见 common/TabBarMode）
    this.nativeBar = useNativeBar();
    // 跟手沉浸：先绑定 UIContext —— 自绘通道的收尾补间走官方 animateTo（渲染层插值）
    NavImmersive.bind(this.getUIContext());
    this.attachBarSink();
    this.applyNavImmersion();
    // 导出工坊（全屏层）打开时，原生 bar 也得让位（自绘版在 FloatingTabBar 内部自己判）
    this.syncOverlayBar();
    this.watchStackReturn();
    // 灰字高级调整：初始活动页 = 当前 Tab（默认首页）；同时记录 Tab key 供路由页退出后恢复
    GlassMaterial.setTabPage(MainView.tabPageKey(this.currentIndex));
    AppState.setOpenPageListener((p: string) => {
      this.handleOpen(p);
    });
    this.handleOpen(AppState.openPageRequest);
  }


  /**
   * 把「是否允许随滚动自动隐藏」同步给沉浸控制器。
   *
   * 两个否决条件：智慧屏（遥控器没有连续滚动手势，滑走就叫不回来）、
   * 用户在设置里关掉了这个行为。关掉时 attach(false) 会把进度归零，底栏恒在。
   */
  private applyNavImmersion(): void {
    NavImmersive.attach(this.navAutoHide && !DeviceForm.isTv());
  }

  /** 原生 bar 的总高（含上下内边距），位移量按它算 */
  private nativeBarHeight(): number {
    return ResponsiveUtil.tabItemHeight() + 14;
  }

  /**
   * 原生悬浮 bar 的样式。
   *
   * `systemMaterialEffect` 是 HDS 自己的材质体系（`hdsMaterial`），**不是** `uiMaterial` 的
   * 五档 `ImmersiveStyle` —— 它只有 EXQUISITE / GENTLE / SMOOTH / ADAPTIVE 四档，
   * 传 ADAPTIVE 表示"交给系统按设备算力决定"。所以外观设置里的"底栏档位"对原生 bar 不生效，
   * 那边要给用户标清楚，否则会以为是设置没起作用。
   *
   * 注意：`barBottomMargin` 必须是**非负**值。历史上传过 -160 想用它做隐藏，
   * 结果悬浮样式永久失效（负 Length 属非法值），这个坑不能再踩。
   *
   * **实例必须按边距缓存**：`barFloatingStyle(...)` 收到新实例就会重新下发整套官方材质，
   * 而本方法在 build 里被调用，每次重建对象等于每帧重挂材质（发热 + 发糊）。
   * 与 `attributeModifier` 实例变化触发 `systemMaterial` 重设是同一类坑。
   */
  private floatingStyle(): HdsTabsFloatingStyle {
    const margin: number = this.barBottomMargin();
    const cached: HdsTabsFloatingStyle | null = this.floatingStyleCache;
    if (cached !== null && this.floatingStyleMargin === margin) {
      return cached;
    }
    const style: HdsTabsFloatingStyle = {
      barSideMargin: 16,
      barBottomMargin: margin,
      systemMaterialEffect: {
        materialType: hdsMaterial.MaterialType.ADAPTIVE,
        materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
      }
    };
    this.floatingStyleCache = style;
    this.floatingStyleMargin = margin;
    return style;
  }

  /** 原生 bar 的图标（与自绘版同一套资源，避免两套底栏图标不一致） */
  private tabIcon(index: number): Resource {
    if (index === 1) {
      return $r('app.media.calendar');
    }
    if (index === 2) {
      return $r('app.media.data_icon');
    }
    if (index === 3) {
      return $r('app.media.list_square_bill');
    }
    if (index === 4) {
      return $r('app.media.person');
    }
    return $r('app.media.house');
  }

  /** 原生 bar 的未选中色（壁纸/深浅自适应） */
  private tabIdleColor(): string {
    if (this.isDarkMode) {
      return '#FFFFFF';
    }
    return '#000000';
  }

  /**
   * 原生悬浮 bar 的单个页签。
   *
   * 说明：`TabContent.tabBar()` 是**逐项声明**的，做不出自绘版那种「跨项滑动的胶囊指示块」，
   * 所以原生模式的样子是系统规范外观：图标 + 文字 + 选中态主题色。
   * 这是选 native 模式的既定代价（见计划文档「已知取舍」）。
   *
   * ⚠ **必须自己接 onClick**：`tabBar(CustomBuilder)` 只是**渲染**用的自定义内容，
   * 系统**不会**替它处理切页 —— 官方示例里也是 builder 内部自己调 index 切换。
   * 漏了这一步的表现是「底栏画得好好的，但怎么点都不动」（只在 native 模式的机型上出现，
   * 自绘模式完全正常，极难从现象反推）。同理必须补 `focusable` + `focusBox`，
   * 否则智慧屏 / 键盘用户在原生模式下无法用焦点操作底栏。
   *
   * @param index 页签序号
   */
  @Builder
  tabItem(index: number) {
    Column() {
      Image(this.tabIcon(index))
        .width(ResponsiveUtil.tabIconSize())
        .height(ResponsiveUtil.tabIconSize())
        .fillColor(this.activeIndex === index ? Theme.colorOf(this.themeColor) : this.tabIdleColor())
      Text(I18n.tabLabels()[index])
        .fontSize(ResponsiveUtil.tabFontSize())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .fontWeight(this.activeIndex === index ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.activeIndex === index ? Theme.colorOf(this.themeColor) : this.tabIdleColor())
        .margin({ top: 3 })
    }
    .width('100%')
    .height(ResponsiveUtil.tabItemHeight())
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .accessibilityText(I18n.tabLabels()[index])
    // 焦点：智慧屏是唯一操作方式，必须看得见焦点在哪（focusable 单独没用，要配 focusBox）
    .focusable(true)
    .focusOnTouch(false)
    .focusBox({
      margin: LengthMetrics.vp(-6),
      strokeWidth: LengthMetrics.vp(DeviceForm.isTv() ? 3 : 2),
      strokeColor: ColorMetrics.resourceColor(Theme.colorOf(this.themeColor))
    })
    .defaultFocus(DeviceForm.isTv() && this.activeIndex === index)
    .onClick(() => {
      // 与自绘版同一套语义：先点先亮，切页交给 controller 带动画
      if (this.activeIndex !== index) {
        this.activeIndex = index;
        this.onTabSelect(index);
      }
    })
  }

  /**
   * 导出工坊（全屏层）打开时，让**原生 bar** 也让位。
   *
   * 自绘版在 `FloatingTabBar.hideProgress()` 里自己读这个键；
   * 原生悬浮 bar **不支持** translate/opacity（见 `attachBarSink` 的真机结论），
   * 所以这里只保证：不会去调那些会被系统拒绝的接口。
   * 全屏层自身是全屏覆盖的，底栏被盖住即可，不需要它位移。
   */
  @StorageProp('exportOverlayOpen') @Watch('onOverlayChanged') overlayOpen: boolean = false;

  private onOverlayChanged(): void {
    this.syncOverlayBar();
  }

  private syncOverlayBar(): void {
    // 悬浮态无可用通道；自绘态由 FloatingTabBar 自己订阅 exportOverlayOpen。
    // 保留这个钩子用于「将来官方放开、或换回自定义通道」时一处接上。
    if (!this.nativeBar || !this.floatingBarSupportsHide()) {
      return;
    }
    try {
      const travel: number = this.nativeBarHeight() + 48;
      const p: number = this.overlayOpen ? 1 : NavImmersive.value();
      this.tabsController.setTabBarTranslate({ y: travel * p });
      this.tabsController.setTabBarOpacity(1 - p);
    } catch (e) {
      // 控制器未就绪：忽略
    }
  }

  /**
   * 给 NavImmersive 装上「原生 bar 通道」。
   *
   * native 模式下进度不再写 AppStorage，而是直接推给 bar —— 官方
   * `TabsController.setTabBarTranslate()` / `setTabBarOpacity()` 就是干这个的。
   * custom 模式传 null，回到原来的 AppStorage 广播路径。
   *
   * ⚠⚠ **真机实测结论（2026-11-20，MatePad Edge / API 26）：一旦启用 `barFloatingStyle()`，
   * 系统就禁止再调 `setTabBarTranslate`**，每次调用都打一条
   *   `HDS_tabs: HandleOnTabBarTranslate not allowed for floating style`
   * 并且**位移不生效**。也就是说：悬浮底栏形态下，官方的滚动隐藏通道根本关不掉、也藏不了。
   * 旧实现每帧都调（滚动时 setInterval 推进），于是滚一下刷几百条 E 级日志，底栏还纹丝不动。
   *
   * 现在的策略：native 模式**不再装 barSink**，进度只走 AppStorage。
   * 底栏的隐藏改由 `barFloatingStyle` 自身的透明度通道 + 全屏层让位承担；
   * 滚动隐藏这条在悬浮态直接放弃（官方不支持），换来的是：
   *   · 不再刷错误日志（之前滚动一次就是几百条 E 级日志，本身也是性能负担）
   *   · 不再有"代码说隐藏了、屏幕上没动"的假象
   * 真正需要滚动隐藏时用户可以把「外观设置」切到自绘底栏，那条链路（FloatingTabBar）一直是好的。
   */
  private attachBarSink(): void {
    // 原生 bar 的归位钩子：NavImmersive 在退回自绘通道时调它。
    // 保留但**只在非悬浮形态**下有效（见上：悬浮态禁止 translate）。
    NavImmersive.nativeResetHook = null;
    this.barSink = null;
    NavImmersive.setBarSink(null);
  }

  /**
   * 悬浮底栏是否支持"滚动隐藏"。
   *
   * 悬浮样式（barFloatingStyle）下系统拒绝 setTabBarTranslate，因此一律不支持。
   * 保留成方法而不是直接删，是为了让调用点语义清楚、也方便将来官方放开时一处改回。
   */
  private floatingBarSupportsHide(): boolean {
    return false;
  }

  /** 形态变化（旋转 / 折叠 / 分屏 / 切窗口模式）：内容整体重排，顶栏与底栏先归位再说 */
  private onDeviceFormChanged(): void {
    NavImmersive.releaseAnchor();
    NavImmersive.show(false);
  }

  /**
   * 沉浸隐藏态翻转时调整状态栏图标明暗。
   *
   * 为什么需要：`setWindowLayoutFullScreen(true)` 之后内容铺到状态栏底下，但工程从来没有
   * 设置过 `statusBarContentColor`（全工程 grep 为 0），图标明暗一直由系统按深浅色模式决定。
   * 顶栏在时状态栏压在顶栏的**主题色渐变**上（见 Theme.barGradient，'new' 档顶部就是纯主题色），
   * 浅色主题配深色图标、深色主题配浅色图标才看得清；顶栏一滑走，状态栏就直接压在
   * 壁纸/页面底色上 —— 此时必须换一套取色规则，否则深色壁纸配深色图标等于隐形。
   *
   * 只在 `navHidden` 翻转时调一次（这是 0.5 处的布尔边沿，不是每帧进度）：
   * `setWindowSystemBarProperties` 是窗口级、跨进程调用，每帧写会把 JS 线程拖死。
   *
   * 两个字段的关系（@ohos.window.d.ts:456-469）：`statusBarContentColor` 一旦设置，
   * `isStatusBarLightIcon` 即失效。这里两者都传，取值保持一致，避免不同 ROM 上行为分叉。
   */
  private applyStatusBarTone(): void {
    try {
      const win: window.Window | null = EntryAbility.mainWindow;
      if (win === null) {
        return;
      }
      // 顶栏藏着 → 露出的是壁纸（或页面底色）：按壁纸亮度取反色
      // 顶栏在 → 压在主题色渐变上：按主题色亮度取反色
      const bg: string = this.navHidden
        ? WallpaperTone.onWallpaper(this.wallpaperTone >= 0 ? this.wallpaperTone : (this.isDarkMode ? 0.1 : 0.9),
          this.isDarkMode)
        : Theme.colorOf(this.themeColor);
      // onColor 返回的是"该背景上最可读的文字色"：白字 → 浅色图标，深字 → 深色图标
      const lightIcon: boolean = Theme.onColor(bg) === '#FFFFFF';
      win.setWindowSystemBarProperties({
        statusBarContentColor: lightIcon ? '#FFFFFF' : '#101413',
        isStatusBarLightIcon: lightIcon
      }).catch(() => {
      });
    } catch (e) {
      // 窗口已销毁 / 低版本无该能力：保持系统默认，不影响其它功能
    }
  }

  /**
   * 窗口高度骤变。
   *
   * 不能只看 uiColumns：折叠屏半折、平板分屏、PC 拖窗口都只改高度不改列数。
   * 阈值 100vp 是为了滤掉软键盘弹收（通常 300+，反而该归位）与状态栏抖动；
   * 手机上高度基本只有旋转才会变，所以这条在手机上是"旋转即归位"。
   */
  private onWinHeightChanged(): void {
    const h: number = this.uiWinH;
    if (this.lastWinH > 0 && Math.abs(h - this.lastWinH) > 100) {
      this.onDeviceFormChanged();
    }
    this.lastWinH = h;
  }

  /**
   * 从二级页面返回时把沉浸态归位。
   *
   * 为什么需要：底栏的隐藏进度是 NavImmersive 里的全局值。用户下滑把底栏推走 →
   * 点开一条新闻 → 返回，进度仍停在 1（完全移出屏幕），而列表也还停在原来的滚动位置，
   * 没有"往上滑"的内容可以让它回来——底栏就这么消失了，只剩底部 24vp 热区能点回来。
   *
   * 这里用 NavPathStack 的导航拦截：didShow 在每次跳转（含 pop）后触发，
   * 栈空了说明已经回到 Tab 根页，此时统一归位。
   * 顶栏（首页标题栏）用的是布尔广播，由 HomeView 自己监听并复位本地状态。
   */
  private watchStackReturn(): void {
    try {
      AppState.stack.setInterception({
        didShow: (from: NavDestinationContext | NavBar, to: NavDestinationContext | NavBar,
                  operation: NavigationOperation, isAnimated: boolean) => {
          // ── 任何跳转都要归位，不再只在"栈空"时归位（2.10.13）──
          //
          // 早先只在 `size() === 0`（回到 Tab 根页）时归位。加入顶栏跟随后这条规则不够了：
          // 进度是全局值，在长文章里滚到底（progress=1）后点进另一个二级页
          // （NoticeCenter → JwNoticeDetail），新页**一打开顶栏就是藏着的**，
          // 而它自己还没滚动过，用户看到的是"这页没有标题栏"。
          //
          // 顺带解决另一个老问题：`anchorOffset` 带着上一页的偏移过去，
          // 新页第一次 onScroll 会算出一段不存在的增量。所以先 releaseAnchor 再归位。
          NavImmersive.releaseAnchor();
          NavImmersive.show(false);
        }
      });
    } catch (e) {
      // 低版本无 setInterception：退回「切页归位」的旧行为，不影响其他功能
    }
  }

  /** 底栏点击：高亮即时更新（activeIndex），页面切换交给 changeIndex 带动画 */
  private onTabSelect(index: number): void {
    this.activeIndex = index;
    this.tabsController.changeIndex(index);
  }

  @Builder
  pageMap(name: string) {
    if (name === Const.ROUTE_EXAM) {
      ExamPage()
    } else if (name === Const.ROUTE_NOTICE) {
      NoticePage()
    } else if (name === Const.ROUTE_NOTICE_DETAIL) {
      NoticeDetailPage()
    } else if (name === Const.ROUTE_ACADEMIC) {
      AcademicPage()
    } else if (name === Const.ROUTE_SCORE) {
      ScorePage()
    } else if (name === Const.ROUTE_PRIVACY) {
      PrivacyPage()
    } else if (name === Const.ROUTE_TERMS) {
      TermsPage()
    } else if (name === Const.ROUTE_ABOUT) {
      AboutPage()
    } else if (name === Const.ROUTE_CHANGELOG) {
      ChangelogPage()
    } else if (name === Const.ROUTE_NOTIFY_SETTINGS) {
      NotifySettingsPage()
    } else if (name === Const.ROUTE_PAGE_PROTECT) {
      PageProtectPage()
    } else if (name === Const.ROUTE_LANGUAGE) {
      LanguagePage()
    } else if (name === Const.ROUTE_CARD_MANAGE) {
      CardManagePage()
    } else if (name === Const.ROUTE_CARD_APPEARANCE) {
      CardAppearancePage()
    } else if (name === Const.ROUTE_COURSE_RAW) {
      CourseRawPage()
    } else if (name === Const.ROUTE_QUICK_SELECT) {
      QuickSelectPage()
    } else if (name === Const.ROUTE_EMPTY_ROOM) {
      KxjsPage()
    } else if (name === Const.ROUTE_NEWS_DETAIL) {
      NewsDetailPage()
    } else if (name === Const.ROUTE_LOG) {
      LogPage()
    } else if (name === Const.ROUTE_SEARCH) {
      SearchResultPage()
    } else if (name === Const.ROUTE_WEB_PAGE) {
      WebViewPage()
    } else if (name === Const.ROUTE_WALLPAPER) {
      WallpaperPage()
    } else if (name === Const.ROUTE_BG_CROP) {
      BackgroundCropPage()
    } else if (name === Const.ROUTE_FONT_MANAGE) {
      FontManagePage()
    } else if (name === Const.ROUTE_WECHAT_OA) {
      WechatOAPage()
    } else if (name === Const.ROUTE_COLLEGE_NOTICE) {
      CollegeNoticePage()
    } else if (name === Const.ROUTE_CLOUD_CLASS) {
      CloudClassPage()
    } else if (name === Const.ROUTE_TODAY_SCHEDULE) {
      TodaySchedulePage()
    } else if (name === Const.ROUTE_TEACHING_CALENDAR) {
      TeachingCalendarPage()
    } else if (name === Const.ROUTE_LIBRARY) {
      LibraryPage()
    } else if (name === Const.ROUTE_ECARD) {
      EcardPage()
    } else if (name === Const.ROUTE_NOTICE_CENTER) {
      NoticeCenterPage()
    } else if (name === Const.ROUTE_JW_NOTICE_DETAIL) {
      JwNoticeDetailPage()
    } else {
      // 未注册的路由名（漏注册 / 旧缓存里的路由）：宁可给一句明确的话，也不要空 NavDestination
      this.routeFallback()
    }
  }

  /**
   * 未注册路由的兜底页。
   *
   * 为什么必须有：`pushPath({name})` 一个没在 `pageMap` 里注册的名字时，Navigation 会
   * **建出一个空的 NavDestination** —— 表现就是"点进去一片空白、底栏还在"，用户完全
   * 不知道发生了什么，日志里也没有任何错误。（本项目已经踩过一次：OH 端 MainView 是
   * 手工同步的，漏了一条 ROUTE_PAGE_PROTECT 分支，页面代码本身没问题却怎么点都白屏。）
   * 有了这个兜底，同一类事故会显示成"页面暂时打不开"，一眼能定位到路由缺失。
   */
  @Builder
  routeFallback() {
    NavDestination() {
      Column() {
        Text(T('页面暂时打不开'))
          .fontSize(15)
          .fontColor($r('app.color.text_primary'))
        Text(T('请返回上一页重试'))
          .fontSize(12)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 6 })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.bg_page'))
    }
    .hideTitleBar(true)
  }

  /** 二级页面请求切换 Tab（如今日课表页「查看完整课表」）：消费后复位标记 */
  private onSwitchTabRequest(): void {
    const idx: number = this.switchTabReq;
    if (idx < 0 || idx > 4) {
      return;
    }
    AppStorage.setOrCreate<number>('switchTabRequest', -1);
    // 等二级页 pop 动画结束再切，避免动画叠加
    setTimeout(() => {
      this.activeIndex = idx;
      this.tabsController.changeIndex(idx);
      AppState.currentTabIndex = idx;
    }, 220);
  }

  build() {
    Stack() {
      // 页面底色：无壁纸时的默认底色（五个 Tab 页根背景已透明，由本层兜底）。
      // 底色经 AppearanceStore 派生：内置主题色始终染色；自定义 hex 需开启「高权限自定义主题色」。
      // 走广播键订阅：开关/主题/深色变化时即时刷新（广播未写入前回落静态派生兜底）。
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(this.pageBgBc.length > 0
          ? this.pageBgBc
          : AppearanceStore.pageBackground(this.isDarkMode, this.themeColor))
        .hitTestBehavior(HitTestMode.None)
      // 全局壁纸（'none'=未启用不渲染）。壁纸始终清晰显示；
      // 可读性遮罩仅壁纸启用时叠加，避免默认观感变化。
      if (this.wallpaperId.startsWith('c:')) {
        Image(Wallpaper.src(this.wallpaperId))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .hitTestBehavior(HitTestMode.None)
        if (this.wallpaperMask) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(this.wallpaperTone >= 0
              ? WallpaperTone.overlay(this.wallpaperTone, this.isDarkMode)
              : (this.isDarkMode ? 'rgba(8,10,10,0.38)' : 'rgba(255,255,255,0.18)'))
            .hitTestBehavior(HitTestMode.None)
        }
      }
      Navigation(AppState.stack) {
        // 内容 + 自绘悬浮底栏：Stack(Bottom) 保证底栏浮在页面上方；
        // 二级页（NavDestination）仍整体覆盖本层，底栏不会跟着漂到二级页上。
        Stack({ alignContent: Alignment.Bottom }) {
          // scrollable=false 见下方属性链：禁止左右滑动切换页面——课程表页的横向滑动用于切换周次，二者冲突
          HdsTabs({ barPosition: BarPosition.End, index: this.currentIndex, controller: this.tabsController }) {
            TabContent() {
              HomeView({
                onSwitchTab: (index: number) => {
                  // 与底栏点击同一路径：高亮即时更新，切换走 changeIndex(index) 带动画
                  // （直接赋值 currentIndex 会瞬跳、绕过平滑切换动画）
                  if (this.activeIndex !== index) {
                    this.activeIndex = index;
                    this.tabsController.changeIndex(index);
                  }
                }
              })
            }
            .tabBar(this.nativeBar ? this.tabItem(0) : '')

            TabContent() {
              ScheduleView()
            }
            .tabBar(this.nativeBar ? this.tabItem(1) : '')

            TabContent() {
              AcademicPage({ isTab: true })
            }
            .tabBar(this.nativeBar ? this.tabItem(2) : '')

            // 南医新闻（占位页）：位于"成绩"和"我的"之间
            TabContent() {
              NewsPage()
            }
            .tabBar(this.nativeBar ? this.tabItem(3) : '')

            TabContent() {
              MineView({
                onLogout: () => {
                  this.onLogout();
                },
                onGotoLogin: () => {
                  this.onGotoLogin();
                }
              })
            }
            .tabBar(this.nativeBar ? this.tabItem(4) : '')
          }
          // 手势左右滑动固定禁用（scrollable 不在 HdsTabsOptions 中，只能走属性链）；
          // smoothPageSwitch 仅控制点击切页的滑动动画时长，不再控制手势
          .scrollable(false)
          .animationDuration(this.smoothPageSwitch ? 240 : 0) // 平滑切换：开启时页面滑动过渡（移植自参考项目）
          .barMode(BarMode.Fixed)
          // 底栏两种形态（2.10.12）：
          //  · native —— 官方 HdsTabs 悬浮 bar：barOverlap 让它浮在内容之上，
          //    barFloatingStyle 下发官方沉浸材质，滚动显隐走 setTabBarTranslate/Opacity。
          //    历史教训：绝不能再给 barBottomMargin 传负值（负 Length 属非法值，
          //    一次赋值就会让悬浮样式永久失效 —— 2.5.0 的"底栏消失"就是这么来的）。
          //  · custom —— 系统 bar 高度归零，视觉底栏交给 FloatingTabBar 自绘。
          // barHeight 只给"内容高"：底部间距由 barFloatingStyle.barBottomMargin 负责，
          // 两边都算会让 bar 凭空高一截、悬浮位置偏上。
          .barHeight(this.nativeBar ? this.nativeBarHeight() : 0)
          .barOverlap(this.nativeBar)
          .barBackgroundColor(Color.Transparent)
          .barBackgroundBlurStyle(BlurStyle.NONE)
          .barFloatingStyle(this.nativeBar ? this.floatingStyle() : undefined)
          .width('100%')
          .height('100%')
          .onChange((index: number) => {
            if (index === this.currentIndex) {
              return;
            }
            // 瞬时切换（无淡入淡出）：避免整页透明度 0→1 造成切换闪烁。
            // onChange 在切换（含滑动）完成后触发：currentIndex 同步给 HdsTabs 的 index 参数，
            // activeIndex 同步让底栏高亮跟上手势滑动（点击路径已在 onClick 里先行更新）。
            this.currentIndex = index;
            this.activeIndex = index;
            // 多端流转：同步当前 Tab（接续到另一台设备时按此恢复），并顺手刷新快照。
            // 只在切页时写一次（DataStore 内部防抖合并落盘），比"只在 onContinue 时读内存态"稳：
            // 系统判定可接续的时机不一定给足 onContinue 的调用窗口。
            AppState.currentTabIndex = index;
            AppState.saveContinueState(index);
            // 切页恢复顶栏与底栏（沉浸状态只在当前页滚动时生效）。
            // 沉浸状态由 NavImmersive 持有，这里只让它归位，不直接写 AppStorage：
            // 直接写会绕过它的内部进度，底栏会卡在半透明状态。
            // releaseAnchor 必须一起做：另一个 Tab 的滚动位置完全不同，
            // 锚点留着会让新页第一帧算出一段假增量，把刚归位的顶栏又推走。
            NavImmersive.releaseAnchor();
            NavImmersive.show(true);
            // 灰字高级调整：同步活动页面 key（常驻 Tab 页的每页单独灰字色随切换生效）
            GlassMaterial.setTabPage(MainView.tabPageKey(index));
          })

          // 沉浸态唤出热区：滚到页面底部后没有内容可上滑，靠这块贴底透明区把底栏点回来。
          // 两种模式都要 —— native 模式下 bar 一旦滑出屏就同样没有手势能叫回来。
          // 热区只在「进度过半」时才有高度，bar 显示时它是 0 高，不会挡住 Tab 点击。
          NavHotZone({ bottomMargin: this.barBottomMargin() })

          if (!this.nativeBar) {
            FloatingTabBar({
              activeIndex: this.activeIndex,
              // 底栏显隐已完全交给 NavImmersive 的 navProgress 跟手驱动，
              // 这里不再传布尔值（否则 MainView 会成为该状态的订阅者，每帧跟着重建）。
              hidden: false,
              bottomMargin: this.barBottomMargin(),
              isDark: this.isDarkMode,
              themeColor: this.themeColor,
              wallpaperTone: this.wallpaperTone,
              fwMode: this.fwMode,
              onSelect: (index: number) => {
                this.onTabSelect(index);
              }
            })
          }
        }
        .width('100%')
        .height('100%')
      }
      .hideTitleBar(true)
      .backgroundColor(Color.Transparent)
      .mode(NavigationMode.Stack)
      .navDestination(this.pageMap)
      .width('100%')
      .height('100%')
      // 左右安全区：横屏 / 折叠屏展开时系统栏可能落在侧边（EntryAbility.publishInsets 广播）。
      // 挂在 Navigation 这一层，五个 Tab 与全部二级页一次覆盖 —— 不必逐页各加一份边距。
      // 竖屏手机 / 平板这两个值恒为 0，观感与改动前完全一致。
      .padding({ left: this.getUIContext().px2vp(this.leftInsetPx),
        right: this.getUIContext().px2vp(this.rightInsetPx) })
      // 防窥蒙层：根 Stack 的最后一个子节点 = 全应用最上层。
      // 挂在这里而不是逐页挂，是因为原先只有学业页与成绩页各写了一份，
      // 而首页（考试/成绩卡片）、我的页（姓名/学号/头像）、考试页（考场时间）
      // 同样是敏感内容，却什么都没挡。全局一层覆盖 5 个 Tab 与全部二级页。
      AntiPeepOverlay()
      // 应用内隐私遮挡（「离开时自动遮挡」）：不依赖 DLP 权限，现网包里真正会生效的那层。
      // 放在 AntiPeepOverlay 之后 = 层级更高：两者同时出现时以"离开回来"为准
      // （此时用户根本还没看屏幕，先挡住更稳妥）。
      PrivacyShieldOverlay()
    }
    .width('100%')
    .height('100%')
  }
}
