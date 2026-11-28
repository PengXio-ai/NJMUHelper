/**
 * 应用入口：未登录 -> 登录页，已登录 -> 主框架
 */
import { JwApi } from '../api/JwApi';
import { HttpClient } from '../api/HttpClient';
import { DataStore } from '../common/DataStore';
import { SecureCred } from '../common/SecureCred';
import { AppState } from '../common/AppState';
import { DateUtil } from '../common/DateUtil';
import { TermBase } from '../common/TermBase';
import { LoginView } from '../view/LoginView';
import { MainView } from '../view/MainView';
import { OnboardingPage } from '../view/OnboardingPage';
import { PrivacyHosted } from '../common/PrivacyHosted';
import { TermInfo, UserProfile } from '../model/Models';
import { promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { DailyWallpaper } from '../common/DailyWallpaper';
import { NotifyLifecycle } from '../common/NotifyLifecycle';
import { NotifyScheduler } from '../common/NotifyScheduler';
import { AppearanceStore } from '../common/AppearanceStore';
import { LogStore } from '../common/LogStore';
import { SessionWarmup } from '../common/SessionWarmup';
import { T } from '../common/I18n';
import { ExportStudio } from '../view/common/ExportStudio';

@Entry
@Component
struct Index {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @State logged: boolean = false;
  /** 登录兜底定时器句柄（登录成功后必须清掉，否则回调会在已进主页后继续跑） */
  private loginTimers: number[] = [];
  @State autoRelogin: boolean = false;
  /** 前往登录页模式（不退出登录，仅跳转登录界面，可从登录页返回首页） */
  @State showLoginOnly: boolean = false;
  /** 系统深色模式（功能浏览水印颜色适配） */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /** 首启引导页：未同意隐私协议时覆盖全屏，依次展示 应用介绍→功能介绍 */
  @State privacyGate: boolean = false;
  /**
   * 系统隐私弹框的签署结果广播（EntryAbility 订阅公共事件后自增）。
   * 开启托管时华为会**自己弹**标准弹窗，用户在那里面点同意时我们的按钮回调不会跑，
   * 只能靠这个 tick 关掉引导层，否则「明明同意了还卡在引导页」。
   */
  @StorageProp('privacyAgreedTick') @Watch('onPrivacyAgreed') agreedTick: number = 0;

  /**
   * 系统侧签署完成：补写本地标记、关掉引导层，并把被推迟的联网动作补上。
   *
   * ⚠ 2.10.38：托管模式下 `privacyGate` 恒为 false（我们不显示自建引导层），
   *   旧写法 `if (!this.privacyGate) return;` 会把「系统弹窗里刚同意」这件事整个吞掉 ——
   *   本地标记不写、被推迟的壁纸下载永远不补做，用户会觉得"同意了但一直没网/没壁纸"。
   *   改为按「是否已经落过标记」判重，两种模式共用一条出口。
   */
  onPrivacyAgreed(): void {
    if (DataStore.isPrivacyAgreed()) {
      return; // 已经处理过（重复广播 / 我们自己写标记后事件回放）
    }
    DataStore.setPrivacyAgreed();
    this.privacyGate = false;
    this.autoRelogin = false;
    // 同意前排队的联网动作（每日壁纸）在这里补做；失败不影响启动
    try {
      DailyWallpaper.ensureToday(this.getUIContext().getHostContext() as common.UIAbilityContext);
    } catch (e) {
    }
  }

  /** 功能浏览模式水印已移除（用户要求去除模拟数据预览水印），保留空实现避免调用点改动 */
  private scheduleMockWatermark(): void {
  }

  /**
   * 系统返回键（@Entry 页面级回调 —— 只有在 `@Entry` 组件上写才生效）。
   *
   * 2026-11-04 修：隐私引导页原本自己写了 `onBackPress()`，但它是 `@Component`，
   * 那个方法**永远不会被系统调用**。结果是在引导第 2/3 步按返回 → 系统默认退栈 →
   * 栈里没有别的页面 → **应用直接被杀死**，用户得从头再看一遍三步引导。
   *
   * 现在由这里兜住：引导覆盖层开着时吞掉返回事件，并自增 `gateBackTick` 让引导页
   * 自己处理（关协议全文 / 回上一步）。其余情况返回 false，交还系统默认行为
   * （Navigation 退栈等）。
   */
  onBackPress(): boolean {
    if (this.privacyGate) {
      AppStorage.setOrCreate('gateBackTick', (AppStorage.get<number>('gateBackTick') ?? 0) + 1);
      return true;
    }
    // 全屏图片预览开着 → 只关预览。
    //   预览层挂在「公告详情」页内（ImagePreview），不是路由页：系统返回键默认会退栈，
    //   于是按一下就同时关掉预览**和**详情页，一次丢两层导航。
    //   链路与导出工坊同构：Index 判标志 → 自增 tick → ImagePreview @Watch 自己调 onClose。
    if (AppStorage.get<boolean>('imagePreviewOpen') === true) {
      AppStorage.setOrCreate('imagePreviewBackTick',
        (AppStorage.get<number>('imagePreviewBackTick') ?? 0) + 1);
      return true;
    }
    // 导出工坊开着 → 先关工坊，不要把整个页面 pop 掉。
    //   工坊是「页面内的全屏层」，不是路由页 —— 系统返回键默认会直接退栈，
    //   于是用户按一下返回就"工坊没了、页面也退了一层"，白丢一层导航。
    //   四个导出入口（学业/成绩/考试/课表）分处 Tab 页与二级页，页面侧都给不了
    //   `onBackPress`（只有 @Entry 才被回调），所以统一在这里兜。
    //   链路：Index.onBackPress → 自增 exportBackTick → ExportStudio @Watch 内部 handleBack()。
    //   为什么走 tick 而不在这里直接读状态：工坊的 busy 只有它自己知道
    //   （正在写相册时不能抽界面），真正的判定必须由工坊来做。
    if (AppStorage.get<boolean>(ExportStudio.KEY_OVERLAY) === true) {
      AppStorage.setOrCreate('exportBackTick', (AppStorage.get<number>('exportBackTick') ?? 0) + 1);
      return true;
    }
    // 「前往登录页」是**应用内跳转**（不是新路由），返回键必须回首页而不是退出应用。
    // 改前这里落到 `return false` → 系统退栈 → 栈里没有别的页面 → 进程被杀，
    // 用户在登录页按一下返回，整个 App 就没了。
    if (this.logged && this.showLoginOnly) {
      this.showLoginOnly = false;
      this.autoRelogin = false;
      return true;
    }
    return false;
  }

  /** 页面出现：初始化 AppStorage 兜底值并加载主界面 */
  aboutToDisappear(): void {
    for (const t of this.loginTimers) {
      clearTimeout(t);
    }
    this.loginTimers = [];
  }

  aboutToAppear(): void {
    // 首次启动引导：未同意 → 全屏覆盖引导页（应用介绍 → 功能介绍）。
    //
    // ★★ 华为隐私声明托管（官方硬约束，2026-11-21 AGC 驳回后按此改）：
    //   开通托管后，**系统在首次启动时会自己弹出**标准化隐私弹窗并承接同意动作。
    //   官方原文：「在应用和元服务的代码中，无需设置"首次启动时打开隐私弹窗"的代码」
    //          「隐私声明弹窗相关代码需要删除，防止应用首次打开时出现多次弹出隐私弹窗的情形」。
    //   本轮驳回正是「应用出现两个隐私弹窗」——系统一个 + 我们自建一个。所以这里必须分流：
    //     hosted  → 自建引导层整体不显示（同意由系统弹窗完成），只按"系统是否已签"决定能否联网；
    //     !hosted → 回落自建引导层（未接托管的设备 / 地区必须保留，否则用户无从同意）。
    //   ⚠ 判据必须用 `hostedActive()`（官方口径 getAppPrivacyMgmtInfo().type === FULL_MODE），
    //     不能用 `isAgreedInSystem()`——那只回答"签没签"，回答不了"该不该由我们弹"。
    const hostedOn: boolean = PrivacyHosted.hostedActive();
    if (!DataStore.isPrivacyAgreed() && PrivacyHosted.isAgreedInSystem()) {
      DataStore.setPrivacyAgreed();
    }
    const agreedNow: boolean = DataStore.isPrivacyAgreed();
    this.privacyGate = !agreedNow && !hostedOn;

    // 每日壁纸：已保存图像地址时，每天首次启动自动下载并应用新壁纸（静默，失败不影响启动）。
    // ⚠ 判据是 **agreedNow** 而不是 `!privacyGate`：托管模式下 privacyGate 恒为 false，
    //    用 `!privacyGate` 会在"系统还没同意"时就去联网下载 —— 正是工信部禁止的
    //    「用户同意隐私政策前不得发起任何网络请求、不得收集任何信息」。
    if (agreedNow) {
      try {
        DailyWallpaper.ensureToday(this.getUIContext().getHostContext() as common.UIAbilityContext);
      } catch (e) {
      }
    }

    // ★ 冷启动真实模式判定（关键修复）：
    //   USE_MOCK 是内存态、每次冷启动重置为 true，若直接用它判断「是否已登录」，
    //   会导致 cachedProfile 恒为 null → hasCache 恒 false → 「已登录秒开主页」分支永远不进，
    //   每次启动都被迫重新走登录流程（首页数据也因此反复从空缓存开始）。
    //   改为按「本地是否存在任何真实登录痕迹」判定：有缓存资料 / CASTGC / 会话 Cookie / 记住的账号密码。
    const probeProfile: UserProfile | null = DataStore.loadCachedProfile();
    const probeHasProfile: boolean = probeProfile !== null && probeProfile.name.length > 0
      && probeProfile.studentId !== 'demo';
    const probeHasCredentials: boolean =
      DataStore.get(DataStore.KEY_CAS_TGC).length > 0 ||
        DataStore.get(DataStore.KEY_SESSION_COOKIE).length > 0 ||
        (SecureCred.accountSync().length > 0 && SecureCred.pwdSync().length > 0);
    if (probeHasProfile || probeHasCredentials) {
      JwApi.USE_MOCK = false;
    }

    // 接续快照只有"本机能直接进主页"时才消费得到（MainView 挂载才会跑恢复逻辑）。
    // 本机没有任何登录痕迹 → 当场丢弃，否则它会一直躺在盘里，等用户几天后登录时
    // 突然把页面切到几天前那台设备的接续目标，看起来就是"应用自己乱跳"。
    if (AppState.hasContinuePending() && !(probeHasProfile || probeHasCredentials)) {
      AppState.dropContinueState();
      LogStore.log('流转', '接续丢弃', '本机未登录', '请先在本机登录后再接续');
      this.loginTimers.push(setTimeout(() => {
        try {
          this.getUIContext().getPromptAction().showToast({
            message: T('接续需要先在本机登录'), duration: 2600
          });
        } catch (e) {
          // 首帧窗口未就绪时忽略
        }
      }, 600));
    }

    // 功能浏览模式（USE_MOCK=true）：仅启用离线模式（禁止真实网络请求，避免误访教务系统）。
    // ⚠ 周次按**真实日期**推算（用户要求：日历/课表的日期定位必须是真实周次，不能固定演示值）；
    //   口径与真实模式一致（学期外 <1 时兜底第 1 周）。
    if (JwApi.USE_MOCK) {
      const mockW: number = DateUtil.weekOfTerm(AppState.term, new Date());
      AppState.mockCurrentWeek = mockW < 1 ? 1 : mockW;
      HttpClient.setOfflineMode(true);
    } else {
      HttpClient.setOfflineMode(false);
    }
    // 启动时恢复学期：优先用户上次选择的学期，否则当前默认学期（最新学年第一学期）。
    // ⚠ 必须统一经 JwApi.setTerm（内部 applyCustomStart）初始化——历史 bug：
    //   仅在「有历史学期 id」时才调 setTerm，从未切过学期的用户重启后自定义开学时间不生效（回到 9-01）。
    const termId: string = DataStore.get(DataStore.KEY_DS_TERM);
    const startTerms: TermInfo[] = JwApi.buildLocalTerms();
    let picked: TermInfo | null = null;
    for (const t of startTerms) {
      if (t.id === termId) {
        picked = t;
        break;
      }
    }
    // 兜底必须用"当前日期推算的学期"（如 2026-10 → 2026-2027-1），
    // 不能取列表第一个（历史学期或未来学期都会错），否则所有接口用错误 xnm 查询返回空数据。
    JwApi.setTerm(picked !== null ? picked : TermBase.currentTerm());
    // 学期就绪后补一次提醒排程：EntryAbility.onCreate 的 app-start 早于这里，
    // 不补的话 1~8 月（默认学期周次越界）会把提醒排空且本轮不再恢复
    NotifyScheduler.rescheduleAll('term-ready').catch(() => {
    });

    // ── 冷启动会话恢复 ──
    //  具体分档策略已全部收进 `common/SessionWarmup.ets`（web-cookie → CASTGC → 账号密码 → 旧 Cookie），
    //  这里只保留"有没有缓存资料 / 是否手动重登"两条判断。
    const autoAcct: string = DataStore.get(DataStore.KEY_AUTO_ACCOUNT);
    const autoPwd: string = SecureCred.pwdSync();
    const loginMode: string = DataStore.getLoginMode();
    const cachedProfile: UserProfile | null = JwApi.USE_MOCK ? null : DataStore.loadCachedProfile();
    const hasCache: boolean = cachedProfile !== null && cachedProfile.name.length > 0 && cachedProfile.studentId !== 'demo';

    // 已登录过（有缓存资料）：直接进主页（秒开，无闪登录页），后台静默恢复会话并刷新。
    if (hasCache && !JwApi.USE_MOCK) {
      AppState.profile = cachedProfile;
      AppState.account = cachedProfile!.studentId;
      this.logged = true;
      JwApi.USE_MOCK = false;
      // 清演示周次残留：演示周次会让首页按错误周次匹配真实课表，导致"下一节课"永远为空
      AppState.mockCurrentWeek = 0;
      HttpClient.setOfflineMode(false);
      // 注册主页"重登"按钮回调（HomeView 在 aboutToAppear 触发）
      AppState.onForceRelogin = () => {
        this.forceRelogin();
      };
      // 会话恢复中：首页数据加载须等待（防止用旧教务会话取数失败）。
      // ⚠ 但**已经有结论时不要打回 false**：启动页（Splash.prewarm）会提前发起恢复，
      //   等 Index 挂载时可能已经跑完了。无条件置 false 会让首页首帧白等一轮
      //   waitSessionReady()，等于把预热省下来的时间又还回去。
      AppState.sessionReady = SessionWarmup.isSettled();
      // 冷启动会话恢复：统一交给 SessionWarmup（**不再在这里内联实现**）。
      //  改前这段是「网页 Cookie / CASTGC / 账号密码 / 旧 Cookie」四档 if-else，而
      //  `SessionRestorer`（后台任务）与 `LoginView`（自动重登）各有一份几乎相同的副本，
      //  三份已经开始分叉 —— 最要命的是这里 CASTGC 失败时**不回退账号密码**，
      //  CASTGC 有效期约 7 天，过期后即使存了密码也只能靠用户手动点"重登"。
      //  SessionWarmup 同样可以被 Splash 提前发起（单飞复用），把恢复耗时藏进启动页。
      if (loginMode !== 'legacy') {
        SessionWarmup.startAndMark()
          .then((ok: boolean) => {
            if (ok) {
              JwApi.refreshAll().catch(() => {});
            }
          })
          .catch(() => {
            // 兜底：任何异常都不该把用户卡在"会话恢复中"，放行进首页（用缓存）
            AppState.sessionReady = true;
          });
      } else {
        // 手动重登：不自动刷新，直接放行（首页用缓存展示）
        AppState.sessionReady = true;
      }
      return;
    }

    // 无缓存资料：走账号+密码自动重登（弹登录页遮罩）或手动登录。
    if (autoAcct.length > 0 && autoPwd.length > 0 && loginMode !== 'legacy') {
      this.autoRelogin = true;
      // ── 自动登录超时：可续期，不再"10 秒一刀切" ──
      //  旧逻辑固定 10 秒后判定失败并进主页，但网页登录要「打开 authserver → 填账号密码 →
      //  点登录 → 跳转教务 → 抓 Cookie → 校验资料」，弱网/首次冷启动经常超过 10 秒，
      //  结果是「其实马上就好了，却被判失败」。现在按阶段判断：
      //    · 登录阶段在推进（JwApi.stage 变化 / 已进入 profile 收尾）→ 再等 15 秒，最多 3 轮；
      //    · 阶段完全没变化（真卡住）→ 才判失败。
      let lastStage: string = JwApi.stage();
      let renewLeft: number = 3;
      const watchdog = (): void => {
        if (this.logged) {
          return;
        }
        const cur: string = JwApi.stage();
        const moving: boolean = cur !== lastStage || cur === 'profile';
        lastStage = cur;
        if (moving && renewLeft > 0) {
          renewLeft -= 1;
          this.loginTimers.push(setTimeout(watchdog, 15000));
          return;
        }
        // 兜底：不打断已发起的登录，只是先把用户放进主页（有缓存就先用缓存），
        // 后台仍在跑；登录成功后 onSuccess 会再刷一次数据。
        this.getUIContext().getPromptAction().showToast({ message: '自动登录超时，已先进入首页', duration: 2000 });
        this.logged = true;
      };
      this.loginTimers.push(setTimeout(watchdog, 15000));
      AppState.onForceRelogin = () => {
        this.forceRelogin();
      };
      return;
    }
    // 无任何凭据：手动登录页（注册重登回调即可）
    AppState.onForceRelogin = () => {
      this.forceRelogin();
    };
  }

  /**
   * 主页"重登"按钮：弹"真正重新登录"确认对话框，
   * 用户确认后切换到 LoginView 自动重登模式（遮罩+静默登录），
   * 登录成功回到主页 + 刷新数据；登录失败/超时兜底回主页用缓存。
   */
  private forceRelogin(): void {
    // 两条登录系统（服务大厅 / 教务）的主操作都是登录页上那颗「登录」按钮，
    // 所以文案不再分叉 —— 分叉最容易出事：上一版这里还写着「可以直接选『网页登录』」，
    // 而那颗按钮早就改名叫「登录」了，用户照着找会找不到。
    const reloginMsg: string =
      T('接下来会进入登录页：点「登录」完成统一身份认证，也可以用已保存的账号登录。当前页面的数据会保留。');
    this.getUIContext().getPromptAction().showDialog({
      title: T('重新登录'),
      message: reloginMsg,
      buttons: [
        { text: T('取消'), color: $r('app.color.text_secondary') },
        { text: T('重新登录'), color: $r('app.color.brand') }
      ]
    }).then((r: promptAction.ShowDialogSuccessResponse) => {
      if (r.index !== 1) {
        return;
      }
      // 用户确认：**直接切到登录页**，由用户自己完成登录。
      //
      // 改前这里置 autoRelogin=true 走「静默重登」：本地存了账号密码就自动用它们登录
      // （用户看不到发生了什么），没存就直接 return、什么都不做，只留一层全屏黑遮罩
      // 空转 12~32 秒 —— 而"在网页里手输密码登录"正是推荐路径，本地必然没存凭据，
      // 于是这条路对多数用户等于死路。
      //
      // 静默恢复只属于「掉线」场景，由 JwApi.autoRecoverIfNeeded() 在检测到
      // sessionExpired 时触发；手动重登不再复用它。
      this.autoRelogin = false;
      this.showLoginOnly = true;
    }).catch(() => {
      // 弹窗失败时不做任何事
    });
  }

  /**
   * 页面转场：与启动页的 200ms 淡出叠成一次交叉淡化。
   *
   * 启动页末态是纯白 + 完成态徽记，Index 是壁纸首页。不写这段的话，replaceUrl 的
   * 默认转场会把两屏硬切，白底会"跳"一下；淡入则像是徽记化进了首页。
   * 本页的退出转场只会在应用被系统关闭时出现，给同一条曲线即可。
   */
  pageTransition() {
    PageTransitionEnter({ duration: 200, curve: Curve.EaseOut }).opacity(0)
    PageTransitionExit({ duration: 200, curve: Curve.EaseOut }).opacity(0)
  }

  build() {
    Stack() {
      if (this.logged) {
        if (this.showLoginOnly) {
          // 前往登录页（不退出）：登录页左上角显示返回按钮，可返回首页
          LoginView({
            showBack: true,
            // ★ 必须把 autoRelogin 真正传给 LoginView：此前硬编码 false，
            //   导致点「立即重登」后登录页不会自动登录，只留下全屏遮罩转圈（绿屏卡死）
            autoRelogin: this.autoRelogin,
            onBack: () => {
              this.showLoginOnly = false;
              this.autoRelogin = false;
            },
            onSuccess: () => {
              // 在登录页完成登录后返回主页
              this.showLoginOnly = false;
              this.autoRelogin = false;
              // 刚拿到新会话：清掉预热缓存，避免后续（切学期/下拉刷新）取到旧结果
              SessionWarmup.reset();
              this.scheduleMockWatermark();
              if (!JwApi.USE_MOCK) {
                HttpClient.setOfflineMode(false);
                JwApi.refreshAll().catch(() => {});
              } else {
                HttpClient.setOfflineMode(true);
              }
            }
          })
        } else {
          MainView({
            onLogout: () => {
              // 退出登录：撤销提醒、停实况窗、删快照（防止换账号后残留旧提醒/假新增）
              NotifyLifecycle.purge('logout').catch(() => {
              });
              // 清掉会话预热的短窗口缓存：否则下次冷启动的 8s 内会直接复用
              // "上一个账号恢复成功"的结果，等于换号后还带着旧 Cookie 取数
              SessionWarmup.reset();
              // 退出登录必须把"要不要自动重登"复位，否则 LoginView 拿到 autoRelogin=true
              // 会立刻用保存的账号密码登回去 —— 用户看到的就是"点了退出没反应"
              this.autoRelogin = false;
              this.logged = false;
            },
            onGotoLogin: () => {
              this.showLoginOnly = true;
            }
          })
        }
      } else {
        LoginView({
          autoRelogin: this.autoRelogin,
          onSuccess: () => {
            this.logged = true;
            this.autoRelogin = false;
            this.showLoginOnly = false;
            // 登录成功 → 预热缓存作废（下次恢复必须重新走真实链路）
            SessionWarmup.reset();
            this.scheduleMockWatermark();
            // 登录成功后：如果是真实登录（USE_MOCK=false）才开启网络、刷新数据
            if (!JwApi.USE_MOCK) {
              HttpClient.setOfflineMode(false);
              JwApi.refreshAll().then(() => {
                // 数据已刷新：若部分接口回退缓存，提示用户（获取状态提示）
                const st = AppStorage.get<Record<string, Object>>('dataRefreshStatus');
                if (st !== undefined && st !== null) {
                  const allFresh: boolean = st['allFresh'] === true;
                  const fromCacheCount: number = Number(st['fromCacheCount'] ?? 0);
                  if (!allFresh && fromCacheCount > 0) {
                    const totalCount: number = Number(st['totalCount'] ?? 0);
                    this.getUIContext().getPromptAction().showToast({
                      message: `部分数据获取失败，已展示上次获取的数据（${fromCacheCount}/${totalCount} 项）`,
                      duration: 2500
                    });
                  }
                }
              }).catch(() => {
                // 忽略
              });
            } else {
              // 功能浏览模式：确保离线模式开启
              HttpClient.setOfflineMode(true);
            }
          }
        })
      }
      // 功能浏览模式水印已移除（用户要求去除模拟数据预览水印）。
      // 说明：原先这里还有一层「正在重新登录…」全屏黑遮罩（含取消按钮）。
      // 它压在登录页之上，把登录卡片整个挡住，而解除条件只有一个超时 —— 用户看到的就是
      // 「点了重登，一直转圈」。手动重登现在直接进登录页，不再需要这层遮罩。
      // 首启引导页（覆盖在最顶层；未同意时才会显示，同意后关闭）
      // 2.10.34：三步「隐私指引 / 开发者声明 / 账号风控」→ 三步「应用介绍 / 功能介绍 / 隐私与同意」
      // 2.10.39：**删掉第 3 步「隐私与同意」**（与系统隐私托管弹窗职责重复），现为两步
      //          「应用介绍 / 功能介绍」；未接托管时的协议勾选并入第 2 步底部。
      if (this.privacyGate) {
        OnboardingPage({
          onDone: (agreed: boolean) => {
            this.privacyGate = false;
            // 若此前有自动重登挂起且用户暂不同意：取消自动重登，停留登录页手动操作
            if (!agreed && this.autoRelogin) {
              this.autoRelogin = false;
            }
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_page'))
  }
}
