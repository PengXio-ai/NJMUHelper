import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { display } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import { AppState } from '../common/AppState';
import { AntiPeepManager } from '../common/AntiPeepManager';
import { AppearanceStore } from '../common/AppearanceStore';
import { DataStore } from '../common/DataStore';
import { SecureCred } from '../common/SecureCred';
import { ExportStyle } from '../common/ExportStyle';
import { DeviceForm } from '../common/DeviceForm';
import { PrivacyShield } from '../common/PrivacyShield';
import { PrivacyHosted } from '../common/PrivacyHosted';
import { I18n } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';
import { NetState } from '../common/NetState';
import { LogStore } from '../common/LogStore';
import { CalendarReminder } from '../common/CalendarReminder';
import { NotifyScheduler } from '../common/NotifyScheduler';
import { PushNotifier } from '../common/PushNotifier';
import { PushToken } from '../common/PushToken';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperTone } from '../common/WallpaperTone';
import { Theme } from '../common/ThemeUtil';
import { NewsApi } from '../api/NewsApi';
import { connection } from '@kit.NetworkKit';
import { HttpClient } from '../api/HttpClient';
import { JwApi } from '../api/JwApi';
import { SessionWarmup } from '../common/SessionWarmup';
import { FormRefresh } from '../form/FormRefresh';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  /**
   * 主窗口引用（onWindowStageCreate 时写入）。
   *
   * 供页面侧调窗口级 API —— 目前只有一个用途：沉浸时按壁纸亮度调整状态栏图标明暗。
   * 顶栏滑走后状态栏直接压在壁纸上，深色壁纸配深色图标会彻底看不见。
   * 只在「沉浸跨 0.5」这个边沿调一次，绝不每帧（窗口 API 是跨进程调用）。
   * Ability 销毁时置 null，避免闭包抓住已失效的窗口对象。
   */
  static mainWindow: window.Window | null = null;
  /**
   * 是否还没经历过本进程的第一次 `onForeground`。
   *
   * 冷启动的事件顺序是 onCreate → onWindowStageCreate → onForeground → 页面挂载。
   * 也就是说「回前台补会话恢复」那段逻辑，在**冷启动时也会跑一遍** —— 而此时
   * 启动页的 `SessionWarmup` 还没发起，会话一定不可用。若照常在这里 force 刷新：
   *   · 一批请求全撞在未登录态上，白白消耗时间与配额；
   *   · 每个失败响应都会 `markSessionExpired` → 「登录已过期」横幅提前点亮，
   *     等预热真正成功再撤掉，用户看到的是一闪而过的错误提示。
   * 所以冷启动的第一次跳过，交给 SessionWarmup；之后的前后台切换照常补。
   */
  private static firstForeground: boolean = true;
  /** 网络可用监听（onDestroy 里必须反注册，否则 Ability 销毁后回调仍持有旧状态） */
  private netConn: connection.NetConnection | null = null;
  /**
   * 计算并广播"窗口化"状态到 AppStorage('winFloating')：
   * 非全屏 且 窗口矩形小于屏幕（PC 上拖动缩放的浮动窗口）→ true。
   * 全屏 / 最大化时窗口尺寸铺满屏幕，返回 false（底栏保持原有贴底样式）。
   *
   * @deprecated 已由 `DeviceForm.attach()` 接管：它同时监听 `windowSizeChange` 与
   * `windowStatusChange`，并额外产出设备形态 / 窗口档位 / PC 模式等判定。
   * 保留此方法仅为兼容旧调用点，新代码不要再调。
   */
  private static publishFloating(win: window.Window): void {
    try {
      const props: window.WindowProperties = win.getWindowProperties();
      const d = display.getDefaultDisplaySync();
      const smaller: boolean = props.windowRect.width < d.width || props.windowRect.height < d.height;
      AppStorage.setOrCreate('winFloating', !props.isFullScreen && smaller);
    } catch (err) {
      AppStorage.setOrCreate('winFloating', false);
    }
  }

  /** Ability 创建：初始化数据存储、头像开关、深色模式监听 */
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
    // 初始化本地持久化（历史账号 + 数据缓存），并保存全局 Context
    DataStore.init(this.context);
    AppState.context = this.context;
    // ── 密码预热（越早越好，但不阻塞生命周期）──
    // 密码已迁到系统密钥库（`common/SecureCred.ets`），而 asset 的 API 全是 Promise。
    // prime() 把它读进内存镜像，之后 pwdSync() 才是同步的。
    // ⚠ 这里不 await：onCreate 是同步生命周期，await 也拦不住页面创建（框架不等待）。
    //   prime 未完成时 `SecureCred.pwdSync()` 会回退读老编码键，不会误判成"没有凭据"。
    SecureCred.prime().catch((): void => {
      // prime 内部已兜住所有异常，这里只是防御
    });
    // ── 冷启动先把持久化的会话 Cookie 装回 HttpClient（2026-11-04）──
    // HttpClient.cookie 是**内存**状态，进程被杀后就没了。改前只有
    // `SessionWarmup`「网页登录」那一档会 setCookie，一旦用户当初是用密码直登
    // （loginMethod='pwd'），冷启动后的第一个请求就是裸奔：教务返回登录页 →
    // 全部接口回退缓存 → 界面挂上「登录已过期」，用户得手动重登一次。
    // 这里无条件装回（有值才装），后续任何链路（预热/刷新/探活）都能直接用。
    HttpClient.adoptStoredCookie();
    // 日志落盘 + 冷启动回灌：必须在任何业务调用之前，否则启动阶段的异常记不下来。
    // restore() 把上次会话（可能刚崩溃过）的日志读回内存。
    LogStore.attach(this.context);
    LogStore.restore();
    // 提醒的日历通道需要 Context（getCalendarManager 只能用 Ability 上下文拿）
    CalendarReminder.attach(this.context);
    // 卡片刷新需要 Context 才能读 formId 注册表（filesDir）
    FormRefresh.attach(this.context);
    // 界面语言：读取上次选择（默认跟随系统）→ 解析生效语言 → 同步系统资源语言。
    // 必须在 DataStore.init 之后、任何界面构建之前完成，否则首帧会先按默认值渲染再跳变。
    I18n.init();
    // 隐私弹框签署结果（华为托管）：用户在**系统标准弹窗**里点「同意」时发公共事件。
    // 这条链路必须先订阅、且不依赖任何网络：用户在系统弹窗上同意的那一刻，我们的按钮回调不会跑，
    // 不订阅就会「明明同意了，本地标记还是 false ⇒ 一直不联网」。未开托管时事件永不触发，无副作用。
    PrivacyHosted.subscribeConsent(() => {
      DataStore.setPrivacyAgreed();
      AppStorage.setOrCreate('privacyAgreedTick',
        (AppStorage.get<number>('privacyAgreedTick') ?? 0) + 1);
      LogStore.log('隐私', '系统弹框同意', '成功', '华为托管签署结果公共事件');
      // 同意的那一刻补一次 Push Token 取号（未同意时 ensure() 内部直接返回，不会联网）
      PushToken.ensure();
    });
    // 多端流转（应用接续）：从另一台设备接续过来时，恢复上次停留的 Tab 与二级页面
    this.acceptContinuation(want, launchParam);
    // 无感在线：网络恢复时立刻清掉"无网"缓存并自动重拉数据，
    // 用户从飞行模式/地铁断网恢复后无需手动下拉刷新
    try {
      const netConn: connection.NetConnection = connection.createNetConnection();
      this.netConn = netConn;
      // 网络状态广播：离线提示的唯一数据源（见 common/NetState.ets）。
      // 缺省按"有网"起步，避免首帧闪一下离线条；真正断网时下面的事件会立刻纠正。
      NetState.publish(true);
      netConn.on('netAvailable', () => {
        NetState.publish(true);
        HttpClient.resetNetworkCache();
        // ⚠ 注册监听后系统常会立刻回放一次「当前已联网」事件。若此时用户还没同意隐私协议，
        //    refreshAll 就是「未经同意先联网」—— 工信部明令禁止。这里守一道。
        if (!DataStore.isPrivacyAgreed()) {
          return;
        }
        if (!JwApi.USE_MOCK) {
          JwApi.lastRefreshReset();
          // 断网不是账号问题：把「连续失败 2 次」的恢复预算还回去，
          // 否则地铁里断一次网就能把当天剩余的自愈机会全部烧掉。
          JwApi.resetRecoverBudget();
          if (AppState.sessionExpired) {
            // 离线期间被判定"登录已过期"：联网后先静默重登（CASTGC 免密 → 账号密码），
            // 不必先发一轮注定失败的请求，也不用用户自己去点「重新登录」。
            SessionWarmup.relogin('网络恢复')
              .then((_ok: boolean) => {
                JwApi.refreshAll().catch(() => {
                });
              })
              .catch(() => {
                JwApi.refreshAll().catch(() => {
                });
              });
          } else {
            JwApi.refreshAll().catch(() => {
            });
          }
        }
      });
      // 断网：只广播状态，不发请求（此时发也只会失败并把会话判成过期）
      netConn.on('netLost', () => {
        NetState.publish(false);
      });
      netConn.on('netUnavailable', () => {
        NetState.publish(false);
      });
      netConn.register((err: Object) => {
        if (err !== undefined && err !== null) {
          hilog.warn(DOMAIN, 'EntryAbility', 'netAvailable 监听注册失败');
        }
      });
    } catch (e) {
      // 监听注册失败不影响主流程
    }
    // 读取真实版本号（供关于页版本显示与检查更新比对，杜绝硬编码漏改）
    AppState.resolveAppVersion();
    // 通知与提醒：建槽 + 首次排程（失败不阻断启动）
    PushNotifier.ensureSlot().then(() => {
      NotifyScheduler.rescheduleAll('app-start').catch(() => {
      });
    }).catch(() => {
    });
    // Push Token 取号：仅供实况窗「调测设备管理」加白用（见 common/PushToken.ets）。
    // 未同意隐私时 ensure() 内部直接 return，不会产生任何网络请求。
    PushToken.ensure();
    // 接续能力自检：日志里若始终没有「接续保存」，说明系统未回调 onContinue（设备/账号/开关条件不满足）
    try {
      const ver: string = AppState.appVersion;
      LogStore.log('流转', '能力自检', '完成',
        `continuable=已声明 v${ver}（若接续无反应，请检查两端同华为账号 + 应用接续开关 + 同签名包）`);
    } catch (e) {
      // ignore
    }
    // 处理桌面卡片跳转意图（params.open = 'home' | 'exam-pick'）
    const open: string = (want.parameters?.['open'] as string) ?? '';
    if (open.length > 0) {
      AppState.requestOpenPage(open);
    }
    // 头像显示开关（默认关闭，仅影响圆形头像）
    const showAvatar: boolean = DataStore.get(DataStore.KEY_SHOW_AVATAR) === '1';
    AppStorage.setOrCreate('showAvatar', showAvatar);
    // 2.10.19 的默认值迁移：沉浸光感与底栏自动隐藏改为默认开。
    // 必须在下面两个 setOrCreate 之前跑，否则 AppStorage 拿到的还是旧值。
    DataStore.applyUiDefaultsOnce();
    // 2.10.41：把「被选登录系统顺手改成手动重登」的账号迁回自动重登。
    // 必须在读取 loginMode 的任何逻辑（Splash 预热 / Index / 后台任务）之前跑完。
    DataStore.migrateLoginModeOnce();
    // 滚动时自动隐藏悬浮底栏（默认开；「我的 → 设置」里可以关）
    AppStorage.setOrCreate('navAutoHide', DataStore.navAutoHide());
    // 顶栏是否跟随滚动隐藏（默认关：只躲底栏、标题栏常显；「外观设置 → 交互」里可以打开）
    AppStorage.setOrCreate('topBarHide', DataStore.topBarHide());
    // 全局壁纸 id（'b1'..'b6' 预置 / 'c:<path>' 自定义 / 'none'=未启用；默认不启用保持原观感）
    const wp: string = DataStore.loadWallpaper();
    AppStorage.setOrCreate('wallpaperId', wp.length > 0 ? wp : 'none');
    // 恢复顶栏主题色（中国红/天空蓝/南医蓝/自定义 #RRGGBB）
    Theme.restore();
    // 恢复应用内字体缩放（外观设置页可调；1.0 = 标准）
    try {
      this.context.getApplicationContext().setFontSizeScale(DataStore.loadFontScale());
    } catch (e) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set fontSizeScale. Cause: %{public}s', JSON.stringify(e));
    }
    // 通透程度滑条（外观设置页可调：0~100 连续控制毛玻璃模糊强度与透明度）
    AppStorage.setOrCreate('glassStrength', DataStore.loadGlassStrength());
    // 灰色字体颜色覆盖（default/white/black/custom）
    AppStorage.setOrCreate('grayTextMode', DataStore.loadGrayMode());
    AppStorage.setOrCreate('grayTextColor', DataStore.loadGrayCustom());
    // 深色模式：默认为浅色（isDarkOn 返回 false 即表示浅色）
    AppStorage.setOrCreate('isDarkMode', DataStore.isDarkOn());
    // 顶栏样式：新版渐变（默认）/ 旧版实色
    AppStorage.setOrCreate('barStyle', DataStore.barStyle());
    // 顶栏副标题颜色（空=自动）
    AppStorage.setOrCreate('subtitleColor', DataStore.subtitleColor());
    // 全局沉浸光感（外观设置主开关，外观设置页可切换）：从持久化恢复，默认开启
    AppStorage.setOrCreate('immersiveEffect', DataStore.immersiveOn());
    // 壁纸蒙版开关（默认为开）
    AppStorage.setOrCreate('wallpaperMask', DataStore.wallpaperMaskOn());
    // 新闻封面缩略图开关（默认开启）
    AppStorage.setOrCreate('newsThumb', DataStore.newsThumbOn());
    // 新闻内容背景大卡片开关（默认开启）
    AppStorage.setOrCreate('newsBgCard', DataStore.newsBgCardOn());
    // 壁纸明暗（对比度自动适配用，-1=未分析）
    AppStorage.setOrCreate('wallpaperTone', WallpaperTone.load());
    // 导出工坊的外观偏好（留白档 / 底部署名 / 圆角）：从盘上恢复。
    //   必须在页面构建之前 —— 各页导出卡用 @StorageProp 读这三个键，晚一步就先用默认值渲染，
    //   用户在上一轮调好的「紧凑 + 无署名 + 直角」会当场失效（表现为"设置又回去了"）。
    ExportStyle.restore();

    // ── 外观设置恢复（移植自参考项目：卡片沾色 / 主题色流光 / 卡片流光触感 /
    //    高权限自定义主题色 / 字体管理与自定义字体注册）──
    // 对应参考文件：miha_hm `pages/AppearanceSettingsPage.ets` + `utils/CustomFonts.ets`
    // 在 DataStore.init + AppState.context 之后调用，保证自定义字体可读沙箱目录并完成注册。
    AppearanceStore.init();
    // 灰体文本覆盖启动恢复：模式/自定义色先回 AppStorage（此前冷启动会丢失设置），
    // 再载入每页单独色 map、文字样式，并广播（含灰字调用的页面订阅 grayTick，见 GlassMaterial.broadcastGray）
    AppStorage.setOrCreate('grayTextMode', DataStore.loadGrayMode());
    AppStorage.setOrCreate('grayTextColor', DataStore.loadGrayCustom());
    GlassMaterial.loadTextStyle();
    GlassMaterial.loadTextGlowColor();
    AppearanceStore.loadPageBgTint();
    AppearanceStore.loadCardFallback();
    GlassMaterial.loadGrayPageMap();
    GlassMaterial.broadcastGray();
    // 「自动」灰字色：按壁纸亮度计算对比度更高的颜色（1.5s 防抖，壁纸刚变化时先静止再切换）
    GlassMaterial.scheduleAutoGray();
    try {
      this.context.getApplicationContext()
        .setColorMode(DataStore.isDarkOn() ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
          : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
  }

  /** 应用回到前台：重新应用当前颜色模式，并让窗口隐私模式回到用户设置 */
  onForeground(): void {
    // 先结算「离开时自动遮挡」：离开 ≥30s 就把遮罩打开（同步写 AppStorage，
    // 因为紧接着的首帧就要用到这个状态），再对账窗口隐私模式（幂等，设置没变不跨进程）。
    PrivacyShield.onForeground();
    PrivacyShield.apply();
    // 防窥：用户可能刚从系统设置里改过防窥开关（点了「防窥保护」那一行就会跳走），
    // 回前台强制复核一次；probing 中的并发调用会在 refresh 内部被挡掉。
    AntiPeepManager.refresh();
    // 沉浸态归位：离开时顶栏与底栏可能正被推走，回前台若不复位，
    // 用户看到的就是「底栏不见了」——而页面还没有滚动，唤不回来。
    // 顶栏现在与底栏共用同一个进度，这一句同时覆盖两者。
    NavImmersive.show(false);
    // 设备形态重测：MatePad Edge 切「电脑模式 / 平板模式」时应用可能正在后台，
    // 监听回调未必触发 → 回前台补一次测量，保证布局与 PC 特性立刻对齐当前形态。
    DeviceForm.measure();
    // 通知与提醒：回到前台立即重排（补齐后台期间错过的提醒/实况窗）
    NotifyScheduler.markForeground(true);
    NotifyScheduler.rescheduleAll('foreground').catch(() => {
    });
    // 桌面卡片跟随应用回到前台刷新一次（内部 1.5s 节流，无卡片时直接返回）。
    // ⚠ 未同意隐私协议前一律不跑：它会读取课表/成绩并推送，属于「同意前收集信息」。
    const consented: boolean = DataStore.isPrivacyAgreed();
    if (consented) {
      FormRefresh.refreshAll('foreground').catch(() => {
      });
    }
    // Push Token 兜底补号：冷启动无网 / 首次取号失败时，每次回前台补一次
    // （ensure 内部有 5 分钟冷却 + 已有 token 直接返回，不会频繁申请）
    PushToken.ensure();
    // ── 回前台立即补一次会话恢复（2026-11-04）──
    // 教务会话约 30 分钟过期，而 HomeView 的 8 分钟保活定时器**在后台会被系统挂起**。
    // 于是「切出去一小时再回来」的典型场景是：会话早就没了，但保活还要等满 8 分钟
    // 才发现，这段时间里用户点任何功能都是空的，只能看到"登录已过期 · 重登"。
    // 这里在回前台的瞬间就补一次（fire-and-forget，不阻塞界面），成功则顺手重拉数据。
    //
    // ⚠ 只在 sessionExpired 已置位时触发：`autoRecoverIfNeeded()` 每进程最多 2 次，
    //   且内部严格串行（CASTGC → 账号密码），不会造成"频繁登录"触发教务风控。
    if (consented && !JwApi.USE_MOCK) {
      // ② 冷启动的第一次 onForeground：会话还没预热，任何刷新都必然失败
      //    （见 firstForeground 字段注释）。这里只做「接管已落盘的 Cookie」这一件
      //    不联网的事，剩下的交给启动页的 SessionWarmup（它成功后会自己 refreshAll）。
      const coldStart: boolean = EntryAbility.firstForeground;
      EntryAbility.firstForeground = false;
      if (coldStart) {
        HttpClient.adoptStoredCookie();
      } else {
        // ① 先接管后台进程可能刷新的新 Cookie：后台刷新成功会把 Cookie 落盘，
        //    但那是**另一个进程**的内存，前台这里的 HttpClient.cookie 还是旧的。
        //    不接管的话，会出现"后台刚刷新成功、前台却说登录已过期"的鬼故事。
        const adopted: boolean = HttpClient.adoptStoredCookie();
        if (adopted) {
          // 接管到新 Cookie = 后台已经验证过会话 → 直接撤掉过期横幅、归还恢复预算，
          // 然后用 force 重拉一轮（force 会跳过 2s 节流与数据 TTL）
          HttpClient.clearSessionExpired();
          JwApi.resetRecoverBudget();
          HttpClient.resetNetworkCache();
          JwApi.lastRefreshReset();
          JwApi.refreshAll(true).catch(() => {
          });
        } else if (AppState.sessionExpired) {
          HttpClient.resetNetworkCache();
          JwApi.autoRecoverIfNeeded();
        }
      }
    }
    try {
      this.context.getApplicationContext()
        .setColorMode(DataStore.isDarkOn() ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
          : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
    } catch (e) {
      // ignore
    }
  }

  /** Ability 已存在时再次被拉起（桌面卡片点击） */
  /**
   * 多端流转（应用接续）：把当前使用状态交给目标设备（手机 / 平板 / 2in1）。
   * 返回 AGREE 表示接受接续；目标设备 onCreate 收到 LaunchReason.CONTINUATION 后按 wantParam 恢复。
   * 只传轻量状态（Tab 序号 + 二级页面路由名），业务数据仍走各自本地缓存/接口，避免跨设备传大对象。
   */
  onContinue(wantParam: Record<string, Object>): AbilityConstant.OnContinueResult {
    // 无论发生什么都返回 AGREE：抛错会让"再次接续"直接失败
    try {
      AppState.saveContinueState();
      // 从内存态取（不读磁盘）：DataStore.put 是异步合并落盘，紧接着 get 可能拿到旧值，
      // 那会让接续过去停在首页 —— 这是历史上最难复现的一类"接续没反应"。
      const tab: string = `${AppState.continueTabNow(0)}`;
      const route: string = AppState.continueRouteNow();
      wantParam['continueTab'] = tab;
      wantParam['continueRoute'] = route;
      // `continueAt` 不在接收侧读取（接收侧用本地 `markContinuePending()` 重新打时间戳）：
      // 跨设备时钟可能不同步，用源设备的绝对时间算 TTL 会误判过期。
      // 保留这个键只为日志可读，接收侧不要拿它做判断。
      wantParam['continueAt'] = `${Date.now()}`;
      // 用 LogStore：hilog 只在系统日志里，App 内日志页看不到（此前"日志没有相关显示"的原因）
      LogStore.log('流转', '接续保存', 'AGREE', `tab=${tab} route=${route.length > 0 ? route : '-'}`);
      hilog.info(DOMAIN, 'EntryAbility', '接续保存 tab=%{public}s route=%{public}s', tab, route);
    } catch (e) {
      LogStore.log('流转', '接续保存', '异常降级AGREE', LogStore.errorOf(e as Object));
      try {
        wantParam['continueTab'] = '0';
        wantParam['continueRoute'] = '';
      } catch (e2) {
        // ignore
      }
    }
    return AbilityConstant.OnContinueResult.AGREE;
  }

  /**
   * 应用接续：目标设备被 CONTINUATION 拉起时落盘快照并通知界面。
   *
   * **两个入口都必须走** —— 这是此前接续"换个场景就失效"的真根因之一：
   *  · 目标设备进程已被回收（冷启动）→ 系统走 onCreate
   *  · 目标设备应用还在后台（换设备继续用时最常见）→ 系统走 onNewWant，**不会**再调 onCreate
   * 只挂 onCreate 时，第二类场景就是静默失败：目标设备停在自己原来的页面，
   * 用户看到的现象是"接续没反应 / 状态没跟过来"，而日志里连一条记录都不会有。
   *
   * @returns 是否命中接续（命中后调用方不应再按桌面卡片意图处理）
   */
  private acceptContinuation(want: Want, launchParam: AbilityConstant.LaunchParam): boolean {
    const params: Record<string, Object> = (want.parameters ?? {}) as Record<string, Object>;
    // 判定"这是接续"有两条独立证据，任一成立即可：
    //  ① launchParam.launchReason === CONTINUATION —— 官方口径；
    //     但部分 ROM 在 onNewWant 路径下给的是 UNKNOWN / 上一次的旧值，
    //     只认它会把"换设备接着用"（热启动，最常见）整条漏掉，且日志里一条都不留；
    //  ② want 里带着源设备写进 wantParam 的 continueTab / continueRoute ——
    //     这两个键只在 onContinue 里塞过，普通拉起（桌面卡片、通知）不会带。
    let isContinuation: boolean = false;
    try {
      isContinuation = launchParam.launchReason === AbilityConstant.LaunchReason.CONTINUATION;
    } catch (e) {
      isContinuation = false;
    }
    if (!isContinuation) {
      isContinuation = (params['continueTab'] !== undefined && params['continueTab'] !== null)
        || (params['continueRoute'] !== undefined && params['continueRoute'] !== null);
      if (isContinuation) {
        // 记一条：以后排查"接续为什么没反应"时能区分是系统没给 launchReason 还是链路断了
        LogStore.log('流转', '接续识别', '按wantParam兜底判定', 'launchReason 非 CONTINUATION');
      }
    }
    if (!isContinuation) {
      return false;
    }
    try {
      const tabRaw: number = Number.parseInt(String(params['continueTab'] ?? '-1'), 10);
      const routeRaw: string = String(params['continueRoute'] ?? '');
      const tab: number = Number.isNaN(tabRaw) ? 0 : Math.max(0, Math.min(4, tabRaw));
      // 先写 Tab/route，再打 pending 标记：顺序反了会出现"标记已置、数据还没写"的空档，
      // MainView 恰好在这几十微秒里挂载就会读到空值、恢复成首页。
      DataStore.put(AppState.KEY_CONTINUE_TAB, `${tab}`);
      DataStore.put(AppState.KEY_CONTINUE_ROUTE, routeRaw);
      AppState.markContinuePending();
      LogStore.log('流转', '接续接收', 'CONTINUATION',
        `tab=${tab} route=${routeRaw.length > 0 ? routeRaw : '-'}`);
      hilog.info(DOMAIN, 'EntryAbility', '接续接收 tab=%{public}d route=%{public}s', tab, routeRaw);
      // 热启动路径：MainView 早已挂载，aboutToAppear 不会再跑 → 必须主动通知它一次
      AppState.requestContinue();
      return true;
    } catch (e) {
      LogStore.log('流转', '接续接收', '解析失败', LogStore.errorOf(e as Object));
      return false;
    }
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // 接续优先：命中就不要再按桌面卡片跳转处理（两者语义冲突，先到先得）
    if (this.acceptContinuation(want, launchParam)) {
      return;
    }
    const open: string = (want.parameters?.['open'] as string) ?? '';
    if (open.length > 0) {
      AppState.requestOpenPage(open);
    }
  }

  /** Ability 销毁回调 */
  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
    // 反注册网络监听，避免销毁后回调仍触发 refreshAll
    try {
      if (this.netConn !== null) {
        this.netConn.unregister((err: Object) => {
          if (err !== undefined && err !== null) {
            hilog.warn(DOMAIN, 'EntryAbility', 'netAvailable 监听反注册失败');
          }
        });
        this.netConn = null;
      }
    } catch (e) {
      // ignore
    }
    // 防抖队列立即落盘，避免销毁时丢缓存
    DataStore.flushNow();
    // 清理南医新闻图片缓存
    NewsApi.clearCache();
    // 删除空闲教室导出 Excel 临时文件（含解压目录）
    try {
      const cacheDir: string = this.context.cacheDir;
      const files: string[] = [
        `${cacheDir}/kxcdlb_export.xlsx`,
        `${cacheDir}/kxcdlb_xlsx`
      ];
      for (let i = 0; i < files.length; i++) {
        try {
          if (fileIo.accessSync(files[i])) {
            if (fileIo.statSync(files[i]).isDirectory()) {
              fileIo.rmdirSync(files[i]);
            } else {
              fileIo.unlinkSync(files[i]);
            }
          }
        } catch (e) {
          // 单文件清理失败可忽略
        }
      }
    } catch (e) {
      // ignore
    }
  }

  /**
   * 汇总并广播顶部 / 左右安全区。
   *
   * 改前只广播了 `topInsetPx = TYPE_SYSTEM.topRect.height` 一个值，三个真实场景会出问题：
   *   · **挖孔 / 刘海屏竖屏**：缺口比状态栏高一点点，页面按 topInset+60 让位仍会被切一条；
   *   · **横屏 / 折叠屏展开**：系统栏或挖孔可能落在左右两侧（SYSTEM/CUTOUT 的 leftRect/rightRect），
   *     改前完全没取，内容顶着侧边栏画，右侧按钮点不到 —— 正是"操作不可达"；
   *   · **挖孔机横屏**：缺口转到侧边，此时 `cutout.topRect.height` 为 0，`leftRect.width` 才有值。
   *
   * 做法：**按轴向分开**取——顶部的只管顶部，侧边的只管侧边。
   *   · topInsetPx = max(SYSTEM.topRect, CUTOUT.topRect)
   *   · leftInsetPx / rightInsetPx = max(SYSTEM 侧边, CUTOUT 侧边)
   *
   * ⚠ 不能像初版那样把 `cutout.leftRect.width` 也算进 `topInsetPx`：挖孔机横屏时缺口在侧边、
   *   顶部缺口为 0，取三者的 max 会让顶栏凭空多出 30~40px 空白（"顶栏下面莫名其妙空一截"）。
   *   侧边量必须只走侧边键。
   * ⚠ 也不能相加：状态栏与挖孔在竖屏下是重叠的，相加同样会多出一截。
   */
  private static publishInsets(system: window.AvoidArea, cutout: window.AvoidArea): void {
    // 顶部：系统状态栏与顶部挖孔取大者（两者竖屏时重叠）
    const nextTop: number = Math.max(system.topRect.height, cutout.topRect.height);
    // 侧边：系统侧栏（三键导航横屏 / 折叠屏）与侧边挖孔取大者
    const nextLeft: number = Math.max(system.leftRect.width, cutout.leftRect.width);
    const nextRight: number = Math.max(system.rightRect.width, cutout.rightRect.width);
    const changed: boolean = (AppStorage.get<number>('topInsetPx') ?? 0) !== nextTop
      || (AppStorage.get<number>('leftInsetPx') ?? 0) !== nextLeft
      || (AppStorage.get<number>('rightInsetPx') ?? 0) !== nextRight;
    AppStorage.setOrCreate('topInsetPx', nextTop);
    AppStorage.setOrCreate('leftInsetPx', nextLeft);
    AppStorage.setOrCreate('rightInsetPx', nextRight);
    // 左右安全区会吃掉窗口的可用宽度：窗口档位 / 列数 / 正文限宽都按「可用宽」算，
    // 必须让 DeviceForm 重新测量一次，否则页面会按未扣减的宽度判"放得下两列"，
    // 实际却被 Navigation 的 padding 挤掉 —— 表现是四段文字全变省略号。
    if (changed) {
      DeviceForm.measure();
    }
  }

  /** 窗口创建：加载主页面并设置沉浸式状态栏 */
  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    // 沉浸式：内容延伸到状态栏，并把状态栏/导航条高度存入 AppStorage 供页面避让
    try {
      const mainWindow: window.Window = windowStage.getMainWindowSync();
      mainWindow.setWindowLayoutFullScreen(true);
      // 供页面侧调窗口级 API（状态栏图标明暗）。只在沉浸跨阈值时用，不会每帧调。
      EntryAbility.mainWindow = mainWindow;
      const topArea: window.AvoidArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const cutout0: window.AvoidArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      EntryAbility.publishInsets(topArea, cutout0);
      const bottomArea: window.AvoidArea =
        mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      AppStorage.setOrCreate('bottomInsetPx', bottomArea.bottomRect.height);
      mainWindow.on('avoidAreaChange', (data) => {
        if (data.type === window.AvoidAreaType.TYPE_SYSTEM) {
          EntryAbility.publishInsets(data.area,
            mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT));
        } else if (data.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
          AppStorage.setOrCreate('bottomInsetPx', data.area.bottomRect.height);
        } else if (data.type === window.AvoidAreaType.TYPE_CUTOUT) {
          EntryAbility.publishInsets(
            mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM), data.area);
        }
      });
      // 设备形态 / 窗口档位 / PC 模式：绑定主窗口并开始监听尺寸与状态变化。
      // 同时覆盖三件事：PC 拖动窗口、MatePad Edge 在「平板模式 ↔ 电脑模式」间切换、
      // 智慧屏的固定大窗口。测量结果写 AppStorage（uiForm / uiSizeClass / uiPcMode / winFloating…）。
      DeviceForm.attach(mainWindow);
      // 应用内隐私：窗口隐私模式（截屏/录屏黑屏、任务切换器快照留白）。
      // 只靠公开 API 就能用，不依赖 DLP 的 ACL 权限，所以它在现网包里是真生效的。
      PrivacyShield.attach(mainWindow);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set full screen. Cause: %{public}s', JSON.stringify(err));
    }

    windowStage.loadContent('pages/Splash', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });

    try {
      // 应用当前深色模式设置
      this.context.getApplicationContext()
        .setColorMode(DataStore.isDarkOn() ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
          : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
  }

  /** 窗口销毁回调 */
  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
    PrivacyShield.detach();
  }

  /** 应用进入后台回调 */
  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
    // 会话 Cookie 必须先落盘再 flush：后台可能随即被系统回收，
    // 下一次 WorkScheduler 在**另一个进程**里跑，接管的必须是刚用过的这份会话。
    HttpClient.persistCookieNow();
    // 切后台时立即落盘，避免防抖队列中的数据因进程挂起而丢失
    DataStore.flushNow();
    // 记下"最后一次在前台"的时刻：启动页据此判断要不要走速览动效
    DataStore.put(DataStore.KEY_LAST_ACTIVE, `${Date.now()}`);
    // 日志同理：进程随时可能在后台被回收，待写队列必须马上刷盘
    LogStore.flush();
    // 用户离开应用时把最新数据推给桌面卡片：回到桌面看到的就是刚看过的内容，
    // 不必等系统 30 分钟定时或手动点一下卡片
    FormRefresh.refreshAll('background').catch((_e: Object) => {
    });
    // 通知与提醒：进入后台收敛一次（实况窗该建就建），并停止前台心跳
    NotifyScheduler.markForeground(false);
    // 防窥/快照：窗口隐私模式**不再在切后台那一刻临时开启**。
    // 原写法是 onBackground 里 setPrivacyMode(true)：这个 API 是异步的，而系统截取
    // 任务快照发生在 onBackground 之后极短时间内，Promise 往往还没回来 ——
    // 快照已经在"未保护"状态下生成完，等于白设。现在由 PrivacyShield 常驻开启
    // （进后台时窗口早已处于隐私模式，快照天然是空白），这里只做幂等对账。
    PrivacyShield.engage('background');
    PrivacyShield.apply();
    // 防窥监听同时收敛：后台不需要逐帧跟进，更要紧的是把「隐藏态」复位 ——
    // 否则用户在后台时被判成非机主，回前台第一帧就是整屏蒙层，看起来像应用坏了。
    // 回前台 onForeground 的 refresh() 会重新探测并接回监听。
    AntiPeepManager.suspend();
  }

}