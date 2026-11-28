/**
 * 主框架：Navigation（承载二级页面）+ 原生 Tabs 内容区 + 自绘悬浮胶囊底栏。
 *
 * OH 版没有 HDS（UIDesignKit 为华为专有），因此这里**只保留自绘底栏**这一条路径：
 *   - 原生 Tabs 只承载内容（barHeight=0），胶囊外观/高亮/沉浸隐藏全部由 view/FloatingTabBar 自绘
 *   - 2.10.12 起华为版新增了「HdsTabs 原生 bar + applyHideAnimation 官方滚动隐藏」的 native 模式，
 *     该模式依赖 HdsTabsController / hdsMaterial / HdsTabsFloatingStyle，OH 一律不可用；
 *     华为版通过 common/TabBarMode.ets 运行时判定（API≥26 且 canIUse(HDSComponent.Core)）才会启用，
 *     在 OH 上恒为 false。因此**两版从此在 MainView 处正式分叉**，本文件属于
 *     tools/sync-oh.py 的 KEEP_AS_IS 白名单（第 2 个），不参与覆盖。
 *   - 两版外观与行为保持一致，不出现"鸿蒙版胶囊、OH 版通栏"的分叉。
 *
 * 页面底色：由 `AppearanceStore.pageBackground()` 派生（内置主题色染色；
 * 自定义 hex 需开启「高权限自定义主题色」）——移植自参考项目 miha_hm 的页面底色染色。
 * 新增页面路由：BackgroundCropPage（背景裁剪）/ FontManagePage（字体管理）。
 */
import { DataStore } from '../common/DataStore';
import { LogStore } from '../common/LogStore';
import { AppState, ContinueSnap } from '../common/AppState';
import { AppearanceStore } from '../common/AppearanceStore';
import { Const } from '../common/Constants';
import { GlassMaterial } from '../common/GlassMaterial';
import { NavImmersive } from '../common/NavImmersive';
import { DeviceForm } from '../common/DeviceForm';
import { Theme } from '../common/ThemeUtil';
import { window } from '@kit.ArkUI';
import EntryAbility from '../entryability/EntryAbility';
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
import { PageProtectPage } from './PageProtectPage';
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
import { LanguagePage } from './LanguagePage';
import { CardManagePage } from './CardManagePage';
import { CourseRawPage } from './CourseRawPage';
import { QuickSelectPage } from './QuickSelectPage';
import { ResponsiveUtil } from '../common/ResponsiveUtil';
import { T } from '../common/I18n';
import { AntiPeepManager } from '../common/AntiPeepManager';
import { AntiPeepOverlay } from './common/AntiPeepOverlay';
import { PrivacyShieldOverlay } from './common/PrivacyShieldOverlay';

@Component
export struct MainView {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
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
  /** 二级页面请求切换底部 Tab（如今日课表页的「查看完整课表」）：-1 表示无请求 */
  @Watch('onSwitchTabRequest') @StorageProp('switchTabRequest') switchTabReq: number = -1;
  @State currentIndex: number = 0;
  /** 接续恢复中的目标 Tab（-1 = 无恢复任务）：仅用于日志确认切换是否真正生效 */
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
   * 滚动时自动隐藏顶栏与底栏（设置里可关，默认开）。
   * 关掉后两栏恒在：`NavImmersive.attach(false)` 会把进度归零并且不再响应滚动。
   */
  @StorageProp('navAutoHide') @Watch('applyNavImmersion') navAutoHide: boolean = true;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /**
   * 底栏高亮专用状态（与页面解耦）：点击 tab 时立即更新（图标/文字即时变色），
   * 页面切换只交给 changeIndex(index) 带动画执行；currentIndex 在 onChange
   * （动画完成）才同步。此前点击直接赋值 currentIndex → Tabs 的 index 参数瞬跳，
   * 外观设置的「页面平滑切换」动画被完全绕过（开关无效的根因）。
   */
  @State activeIndex: number = 0;
  /** 主页页面平滑切换（外观设置）：开启后页签切换带页面滑动过渡 */
  @StorageProp('smoothPageSwitch') smoothPageSwitch: boolean = true;
  private tabsController: TabsController = new TabsController();
  onLogout: () => void = () => {
  };
  /** 前往登录页（不退出登录）：由 MineView 退出弹窗触发，向上传给 Index */
  onGotoLogin: () => void = () => {
  };

  /**
   * 悬浮底栏距窗口底部的距离（vp）。
   * - 常规（手机 / 平板 / PC 全屏、最大化）：仅让出系统导航条安全区，尽量贴底；
   * - PC 窗口化（浮动窗口）：窗口底部没有系统安全区，沿用"贴底"会显得过低，
   *   故保底留出 16vp，与全屏观感一致。
   */
  /**
   * 把「是否允许随滚动自动隐藏」同步给沉浸控制器。
   *
   * 两个否决条件：智慧屏（遥控器没有连续滚动手势，滑走就叫不回来）、
   * 用户在设置里关掉了这个行为。关掉时 attach(false) 会把进度归零，两栏恒在。
   */
  private applyNavImmersion(): void {
    NavImmersive.attach(this.navAutoHide && !DeviceForm.isTv());
  }

  /**
   * 导航跳转后归位（顶栏 + 底栏一起）。
   *
   * 缺了这段会出现两种"叫不回来"：在长文章里滚到底（progress=1）后点进另一个二级页，
   * 新页一打开顶栏就是藏着的、而它自己还没滚动过；以及 anchorOffset 带着上一页的偏移
   * 过去，新页第一次 onScroll 会算出一段不存在的增量。
   */
  private watchStackReturn(): void {
    try {
      AppState.stack.setInterception({
        didShow: (from: NavDestinationContext | NavBar, to: NavDestinationContext | NavBar,
                  operation: NavigationOperation, isAnimated: boolean) => {
          NavImmersive.releaseAnchor();
          NavImmersive.show(false);
        }
      });
    } catch (e) {
      // 低版本无 setInterception：退回「切页归位」的旧行为，不影响其他功能
    }
  }

  /**
   * 沉浸隐藏态翻转时调整状态栏图标明暗。
   *
   * 顶栏在时状态栏压在主题色渐变上（见 Theme.barGradient，'new' 档顶部就是纯主题色）；
   * 顶栏一滑走就直接压在壁纸/页面底色上 —— 深色壁纸配深色图标等于隐形。
   *
   * 只在 `navHidden` 翻转时调一次（0.5 处的布尔边沿，不是每帧进度）：
   * `setWindowSystemBarProperties` 是窗口级、跨进程调用，每帧写会把 JS 线程拖死。
   */
  private applyStatusBarTone(): void {
    try {
      const win: window.Window | null = EntryAbility.mainWindow;
      if (win === null) {
        return;
      }
      const bg: string = this.navHidden
        ? WallpaperTone.onWallpaper(this.wallpaperTone >= 0 ? this.wallpaperTone : (this.isDarkMode ? 0.1 : 0.9),
          this.isDarkMode)
        : Theme.colorOf(this.themeColor);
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

  private barBottomMargin(): number {
    const inset: number = this.getUIContext().px2vp(this.bottomInsetPx);
    const base: number = 4 + inset;
    if (ResponsiveUtil.isDesktop() && this.winFloating) {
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

  /** 可接续恢复的二级页白名单 */
  private static readonly CONTINUE_ROUTES: string[] = [
    Const.ROUTE_EXAM, Const.ROUTE_NOTICE, Const.ROUTE_NOTICE_DETAIL, Const.ROUTE_ACADEMIC,
    Const.ROUTE_SCORE, Const.ROUTE_ABOUT, Const.ROUTE_CHANGELOG, Const.ROUTE_NOTIFY_SETTINGS,
    Const.ROUTE_LANGUAGE, Const.ROUTE_CARD_MANAGE, Const.ROUTE_COURSE_RAW, Const.ROUTE_QUICK_SELECT,
    Const.ROUTE_EMPTY_ROOM, Const.ROUTE_LOG, Const.ROUTE_SEARCH, Const.ROUTE_WALLPAPER,
    Const.ROUTE_FONT_MANAGE, Const.ROUTE_WECHAT_OA, Const.ROUTE_COLLEGE_NOTICE, Const.ROUTE_CLOUD_CLASS,
    Const.ROUTE_TODAY_SCHEDULE, Const.ROUTE_TEACHING_CALENDAR, Const.ROUTE_LIBRARY,
    Const.ROUTE_ECARD, Const.ROUTE_NOTICE_CENTER, Const.ROUTE_JW_NOTICE_DETAIL, Const.ROUTE_BG_CROP,
    Const.ROUTE_PAGE_PROTECT
  ];

  /**
   * 校验接续带来的路由名。
   *
   * 快照来自**另一台设备**，可能停在旧版本才有的页面名；`pushPath` 一个未注册的名字
   * 会建出空 NavDestination（白屏、底栏还在），比不恢复更糟。
   * 需要入参的页面（NewsDetailPage / WebViewPage）也不能进白名单 ——
   * 它们的 id / url 不在快照里，恢复出来也是空的。
   */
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
   * 老实现的问题：延时是"猜"出来的 —— 慢设备上不够（切页被吞），快设备上白等；
   * 二级页固定 1400ms push 与 Tab 重试（最长 700+1200+900=2800ms）不同步，
   * Tab 还没到位就把详情页压上去，表现为"详情页下面是错的 Tab"；
   * 失败还弹「接续恢复未完成」——接续是背景行为，弹窗只会让用户以为应用坏了。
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
    // 首帧先让 Tabs 完成挂载：下一轮宏任务再开始驱动，避免 aboutToAppear 里同步改被吞
    this.continueTimers.push(setTimeout(() => {
      this.driveContinueTab(seq, tab, 0);
    }, 80));
  }

  /** 阶段 1：下发切页并确认没被首帧布局拽回去（80ms 一轮，最多 41 轮） */
  private driveContinueTab(seq: number, tab: number, tries: number): void {
    if (seq !== this.continueSeq) {
      return;
    }
    if (tries > 40) {
      LogStore.log('流转', '接续恢复', '放弃', `目标tab=${tab} 实际tab=${this.currentIndex}`);
      this.stopContinueRestore();
      return;
    }
    // 原生 Tabs 是受控模式（index: this.currentIndex），必须两个都写：
    // 只写 index 会瞬跳没有过渡；只写 changeIndex 会在下次重建时被 index 拽回旧页。
    this.currentIndex = tab;
    this.activeIndex = tab;
    try {
      this.tabsController.changeIndex(tab);
    } catch (e) {
      // controller 尚未绑定：下一轮再试
    }
    this.continueTimers.push(setTimeout(() => {
      if (seq !== this.continueSeq) {
        return;
      }
      // 前两轮再确认一次：首帧布局期间 Tabs 会把 index 拉回默认值
      if (this.currentIndex !== tab || tries < 2) {
        this.driveContinueTab(seq, tab, tries + 1);
        return;
      }
      this.afterContinueTab(seq, tab);
    }, 80));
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
    // 先切到首页 Tab（无论哪种 open，都以此为入口）
    if (this.currentIndex !== 0) {
      this.currentIndex = 0;
      this.activeIndex = 0;
      this.tabsController.changeIndex(0);
    }
    if (req === 'exam-pick') {
      // 跳转到「考试安排」页，ExamPage 内部通过 AppState.pickExam 触发选择弹窗
      AppState.openPageRequest = '';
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
    } else {
      // 'home' 或其它：仅回到首页
      AppState.openPageRequest = '';
    }
  }

  aboutToDisappear(): void {
    AppState.clearOpenPageListener();
    AppState.clearContinueListener();
    this.stopContinueRestore();
    AntiPeepManager.release('shell');
    // 静态字段是进程级的，会活过本组件实例。统一交给 NavImmersive.detach() 收尾：
    // 停定时器、进度归零并广播。不这么做的话，旧闭包会一直抓着已销毁的 MainView
    // （连同 tabsController 与整棵页面树）→ 泄漏，且下次挂载时底栏"一进来就是藏着的"。
    NavImmersive.detach();
  }

  aboutToAppear(): void {
    // 防窥：整个应用只需要在这里登记一次 —— 蒙层挂在 build() 根 Stack 的最上层，
    // 覆盖 5 个 Tab 与全部二级页，不必每个页面各写一遍 acquire/AntiPeepOverlay。
    AntiPeepManager.acquire('shell');
    // 多端流转（应用接续）：从 DataStore 读取快照并延迟应用。
    // 关键点（修复接续后空白 / 二次接续失败）：
    //  1) 状态来自持久化，不依赖 AppStorage 在 Ability.onCreate 阶段的写入时序；
    //  2) 必须等 TabsController 与 Navigation 栈就绪后再切换，否则 index 改了但页面不渲染（空白）；
    //  3) 消费后立刻清 pending，避免下次普通启动又跳到接续页。
    this.restoreContinueState();
    // 热启动接续：目标设备应用还在后台时系统走 onNewWant，本页不会重新挂载，
    // 所以必须订阅一个实时通道，由 EntryAbility 主动通知过来再恢复一次。
    AppState.setContinueListener(() => {
      this.restoreContinueState();
    });
    // 跟手沉浸：先绑定 UIContext —— 自绘通道的收尾补间走官方 animateTo（渲染层插值）
    NavImmersive.bind(this.getUIContext());
    this.applyNavImmersion();
    this.watchStackReturn();
    // 灰字高级调整：初始活动页 = 当前 Tab（默认首页）；同时记录 Tab key 供路由页退出后恢复
    GlassMaterial.setTabPage(MainView.tabPageKey(this.currentIndex));
    AppState.setOpenPageListener((p: string) => {
      this.handleOpen(p);
    });
    this.handleOpen(AppState.openPageRequest);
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
    } else if (name === Const.ROUTE_PAGE_PROTECT) {
      PageProtectPage()
    } else if (name === Const.ROUTE_TERMS) {
      TermsPage()
    } else if (name === Const.ROUTE_ABOUT) {
      AboutPage()
    } else if (name === Const.ROUTE_CHANGELOG) {
      ChangelogPage()
    } else if (name === Const.ROUTE_NOTIFY_SETTINGS) {
      NotifySettingsPage()
    } else if (name === Const.ROUTE_LANGUAGE) {
      LanguagePage()
    } else if (name === Const.ROUTE_CARD_MANAGE) {
      CardManagePage()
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
        // 内容 + 自绘悬浮底栏（与华为版共用 view/FloatingTabBar，不再各自实现）
        Stack({ alignContent: Alignment.Bottom }) {
          // scrollable=false 见下方属性链
          Tabs({ barPosition: BarPosition.End, index: this.currentIndex, controller: this.tabsController }) {
            TabContent() {
              HomeView({
                onSwitchTab: (index: number) => {
                  if (this.activeIndex !== index) {
                    this.activeIndex = index;
                    this.tabsController.changeIndex(index);
                  }
                }
              })
            }

            TabContent() {
              ScheduleView()
            }

            TabContent() {
              AcademicPage({ isTab: true })
            }

            // 南医新闻（占位页）：位于"成绩"和"我的"之间
            TabContent() {
              NewsPage()
            }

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
          }
          // 手势左右滑动固定禁用（scrollable 只能走属性链）
          .scrollable(false)
          .animationDuration(this.smoothPageSwitch ? 240 : 0)
          .barMode(BarMode.Fixed)
          // 系统底栏隐藏（height=0）：底栏视觉交给自绘 FloatingTabBar，
          // 与华为版保持完全一致的胶囊外观与沉浸隐藏行为
          .barHeight(0)
          .barBackgroundColor(Color.Transparent)
          .barBackgroundBlurStyle(BlurStyle.NONE)
          .width('100%')
          .height('100%')
          .onChange((index: number) => {
            if (index === this.currentIndex) {
              return;
            }
            this.currentIndex = index;
            this.activeIndex = index;
            AppState.currentTabIndex = index;
            // 顺手刷新接续快照：用户刚切完页，此刻的状态比 onContinue 时才去读栈更准
            AppState.saveContinueState(index);
            // 切 Tab 归位：先丢锚点再显示，否则新 Tab 的第一次 onScroll
            // 会拿上一个 Tab 的偏移算出一段不存在的增量（页面一跳进来两栏就抖一下）
            NavImmersive.releaseAnchor();
            NavImmersive.show(true);
            GlassMaterial.setTabPage(MainView.tabPageKey(index));
          })

          // 沉浸态唤出热区：滚到页面底部后没有内容可上滑，靠这块贴底透明区把底栏点回来。
          // 只在「进度过半」时才有高度，两栏显示时它是 0 高，不会挡住 Tab 点击。
          NavHotZone({ bottomMargin: this.barBottomMargin() })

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
        .width('100%')
        .height('100%')
      }
      .hideTitleBar(true)
      .backgroundColor(Color.Transparent)
      .mode(NavigationMode.Stack)
      .navDestination(this.pageMap)
      .width('100%')
      .height('100%')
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
