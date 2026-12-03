/**
 * 全局运行时状态（登录态、当前学期、路由栈、页面间传值）
 */
import { common } from '@kit.AbilityKit';
import { bundleManager } from '@kit.AbilityKit';
import { CourseItem, NoticeItem, TermInfo, UserProfile } from '../model/Models';
import { NoticeCardItem } from '../model/NoticeModels';
import { DateUtil } from './DateUtil';
import { TermBase } from './TermBase';
import { DataStore } from './DataStore';

/** 共享网页历史条目（title + url，应用级互通） */
export class SharedHistoryItem {
  title: string = '';
  url: string = '';
}

/**
 * 应用接续快照（多端流转用）。
 *
 * 只有「停在哪个 Tab + 打开着哪个二级页」这两个量。业务数据本身留在各设备本地缓存里，
 * 跨设备传大对象既慢又容易撞上参数序列化上限，得不偿失。
 */
export class ContinueSnap {
  /** 目标底部 Tab 序号（0..4） */
  tab: number = 0;
  /** 目标二级页面路由名（空串 = 停在 Tab 页） */
  route: string = '';
  /** 快照生成时间（毫秒时间戳） */
  at: number = 0;
}

export class AppState {
  /** 全局 Ability Context（EntryAbility 注入，供文件缓存等使用） */
  static context: common.Context | null = null;
  /** 应用真实版本号（启动时由 EntryAbility 从 bundleManager 读取并缓存，杜绝页面硬编码漏改） */
  static appVersion: string = '1.0.0';

  /**
   * 从 bundleManager 读取当前应用真实 versionName（如 1.9.9），读取失败回退 APP_VERSION_FALLBACK。
   * 供关于页「版本」文本与检查更新比对使用，发版只改 AppScope/app.json5 一处即可。
   */
  static resolveAppVersion(): void {
    try {
      if (AppState.context === null) {
        return;
      }
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      const vn: string = info.versionName ?? '';
      if (vn.length > 0) {
        AppState.appVersion = vn;
      }
    } catch (e) {
      // 读取失败保留 fallback 版本号
    }
  }

  /** 在系统浏览器中打开外部链接（隐私协议等 Web 内点击外链时使用） */
  static openExternalLink(url: string): void {
    if (AppState.context === null) {
      return;
    }
    try {
      (AppState.context as common.UIAbilityContext).openLink(url);
    } catch (e) {
      // 忽略：无可用浏览器时静默失败
    }
  }
  /**
   * 「卡片外观」编辑页当前操作的卡片（formId 与 form_config 里的 name）。
   *
   * 为什么不用路由参数：本项目所有二级页都是「无参构造 + 读 AppState」，
   * 没有任何一处调用 `getParamByName`。为单独一页引入参数传递会让
   * 「页面怎么拿到入参」出现两套写法，后面维护时很容易照着旧页写错。
   *
   * 空串 = 没指定（页面会退到"最近添加的那张卡"，再不行给一句明确提示）。
   */
  static formEditId: string = '';
  static formEditName: string = '';
  /** 全局路由栈，二级页面统一从这里 push/pop */
  static stack: NavPathStack = new NavPathStack();
  /** 当前学期（默认最新学年第一学期，首页/课程表/考试/成绩一致） */
  static term: TermInfo = TermBase.currentTerm();
  /**
   * term 是否已被显式设置（JwApi.setTerm / 用户切学期）。
   * 默认值来自 buildLatestTerm()（恒非 null），若直接用它判断"已就绪"，
   * 1~8 月会算出周次越界 → 提醒计划为空 → 撤销全部提醒。
   */
  static termExplicit: boolean = false;
  /** 功能浏览模式（USE_MOCK）下当前周次：>0 时首页/课程表用此值替代 DateUtil.weekOfTerm（让 mock 始终有数据） */
  static mockCurrentWeek: number = 0;
  /** 学期切换监听器（首页顶栏切换后广播，课程表/成绩页注册后自动同步，避免依赖 @Watch 触发） */
  private static termListenerKeys: string[] = [];
  private static termListeners: Array<() => void> = [];
  /**
   * 桌面卡片跳转意图（EntryAbility.onCreate/onNewWant 写入）。
   *  - 'home'      → 进入应用首页（不切换任何页面）
   *  - 'exam-pick' → 进入应用，自动切到"考试安排"页并弹出"选择要倒计时的考试"弹窗
   *  - 'schedule'  → 进入应用，自动切到"课程表"页（桌面课程预告卡片点击跳转）
   * 处理一次后清空，避免重复触发。
   */
  static openPageRequest: string = '';

  /** 页面跳转请求的实时订阅（热启动时 MainView 已挂载，不会再走 aboutToAppear） */
  private static openPageCbs: Array<(p: string) => void> = [];

  /** 写入跳转请求并实时通知已挂载的页面 */
  static requestOpenPage(p: string): void {
    AppState.openPageRequest = p;
    for (const cb of AppState.openPageCbs) {
      try {
        cb(p);
      } catch (e) {
        // 订阅方已销毁时忽略
      }
    }
  }

  static setOpenPageListener(cb: (p: string) => void): void {
    AppState.openPageCbs = [cb];
  }

  static clearOpenPageListener(): void {
    AppState.openPageCbs = [];
  }

  /**
   * 主页"重登"按钮触发回调（Index 注入）。
   * HomeView 检测到校历为空时显示重登按钮，点击后调用此回调。
   * 回调内部负责：弹"真正重新登录"提示 + 重新登录 + 跳回主页。
   */
  static onForceRelogin: (() => void) | null = null;
  /** 注册学期切换监听器（key 去重，组件 aboutToAppear 注册） */
  static registerTermListener(key: string, listener: () => void): void {
    const idx: number = AppState.termListenerKeys.indexOf(key);
    if (idx >= 0) {
      AppState.termListeners[idx] = listener;
    } else {
      AppState.termListenerKeys.push(key);
      AppState.termListeners.push(listener);
    }
  }
  /**
   * 学期切换版本号：每次广播自增。
   * 异步请求在 await 之前记下版本号、回包后比对，不一致即说明期间切过学期，
   * 该回包属于旧学期，直接丢弃（否则旧学期数据会覆盖新学期的界面）。
   */
  static termRev: number = 0;
  /** 广播学期已切换（JwApi.setTerm 后由首页调用，同步课程表/成绩页） */
  static notifyTermSwitched(): void {
    AppState.termRev++;
    for (const l of AppState.termListeners) {
      l();
    }
  }

  // ───────────────────────── 业务数据变更广播 ─────────────────────────
  //
  // 为什么需要：DataStore.put() 只写盘，没有任何变更通知。各页面（首页/学业/课表）
  // 又都是 Tabs 保活的，切回 Tab 不会重跑 aboutToAppear —— 于是在考试页改完/删完一场考试、
  // 或者改了课程覆盖，回到首页仍然是旧数据，用户必须杀掉应用重进才看得到。
  //
  // 刻意**不做**成 DataStore 级别的自动广播：那会把每一次写盘（包括滚动中触发的缓存落盘）
  // 都变成页面重建，是卡顿的头号来源。这里只让真正的"用户改数据"动作显式广播一次。

  /** 考试增删改（ExamOverlay 写入后广播） */
  static readonly DATA_EXAM: string = 'exam';
  /** 课程覆盖（调课/停课/改教室/隐藏课程） */
  static readonly DATA_COURSE: string = 'course';
  /** 成绩 / GPA 重新拉取 */
  static readonly DATA_SCORE: string = 'score';
  /** 通知公告有新内容 */
  static readonly DATA_NOTICE: string = 'notice';

  private static dataListenerKeys: string[] = [];
  private static dataListeners: Array<(kind: string) => void> = [];
  /** 数据变更版本号：异步回包前记下、回包后比对，避免旧数据盖掉新界面 */
  static dataRev: number = 0;

  /** 注册数据变更监听（key 去重，组件 aboutToAppear 注册） */
  static registerDataListener(key: string, listener: (kind: string) => void): void {
    const idx: number = AppState.dataListenerKeys.indexOf(key);
    if (idx >= 0) {
      AppState.dataListeners[idx] = listener;
    } else {
      AppState.dataListenerKeys.push(key);
      AppState.dataListeners.push(listener);
    }
  }

  /** 注销监听（组件 aboutToDisappear 调用，避免持有已销毁的组件） */
  static unregisterDataListener(key: string): void {
    const idx: number = AppState.dataListenerKeys.indexOf(key);
    if (idx >= 0) {
      AppState.dataListenerKeys.splice(idx, 1);
      AppState.dataListeners.splice(idx, 1);
    }
  }

  /**
   * 广播某类业务数据已变。
   * @param kind AppState.DATA_EXAM / DATA_COURSE / DATA_SCORE / DATA_NOTICE
   */
  static notifyDataChanged(kind: string): void {
    AppState.dataRev++;
    // 先拷贝再遍历：回调里可能又注册/注销（例如回调里跳页），直接遍历下标会错位
    const snapshot: Array<(kind: string) => void> = AppState.dataListeners.slice();
    for (const l of snapshot) {
      try {
        l(kind);
      } catch (e) {
        // 订阅方已销毁时忽略：绝不能因为某个页面的回调异常打断广播链
      }
    }
  }
  /** 登录后的学生信息 */
  static profile: UserProfile | null = null;
  /** 登录账号 */
  static account: string = '';
  /** 通知详情页要展示的数据 */
  static currentNotice: NoticeItem | null = null;
  /** 新闻详情页要加载的 URL */
  static currentNewsUrl: string = '';
  /** 教务通知详情页要加载的条目（xwbh 是主键，标题做顶栏占位） */
  static currentJwNotice: NoticeCardItem | null = null;
  /** 搜索结果页要搜索的关键词 */
  static currentSearchKeyword: string = '';
  /** 应用内 WebView 要打开的网址与标题（网页版教务系统 / 找回密码 共用） */
  static webUrl: string = '';
  static webTitle: string = '';
  /** 应用级共享网页浏览历史（所有 WebSurface 场景互通：教务系统/新闻网页/外部链接） */
  static webHistory: SharedHistoryItem[] = [];
  /** 共享历史上限（超出移除最旧） */
  static readonly WEB_HISTORY_LIMIT: number = 100;
  /** 是否已从 DataStore 恢复历史（懒加载标记） */
  private static webHistoryLoaded: boolean = false;

  /** 确保历史已从本地恢复（首次访问时从 DataStore 加载，重启后保留） */
  private static ensureWebHistoryLoaded(): void {
    if (AppState.webHistoryLoaded) {
      return;
    }
    AppState.webHistoryLoaded = true;
    const raw: string = DataStore.loadWebHistoryJson();
    if (raw.length === 0) {
      return;
    }
    try {
      const parsed: SharedHistoryItem[] = JSON.parse(raw) as SharedHistoryItem[];
      if (Array.isArray(parsed)) {
        AppState.webHistory = parsed;
      }
    } catch (e) {
      // 解析失败保持空历史
    }
  }

  /** 获取共享网页历史（确保已从本地恢复） */
  static getWebHistory(): SharedHistoryItem[] {
    AppState.ensureWebHistoryLoaded();
    return AppState.webHistory;
  }

  /** 记录一条网页访问历史（同 url 去重置顶；title 为空时保留旧标题），变更后立即落盘 */
  static recordWebHistory(title: string, url: string): void {
    if (url.length === 0) {
      return;
    }
    AppState.ensureWebHistoryLoaded();
    const list: SharedHistoryItem[] = AppState.webHistory;
    const idx: number = list.findIndex((it: SharedHistoryItem) => it.url === url);
    if (idx >= 0) {
      const old: SharedHistoryItem = list[idx];
      old.title = title.length > 0 ? title : old.title;
      list.splice(idx, 1);
      list.unshift(old);
    } else {
      const item: SharedHistoryItem = new SharedHistoryItem();
      item.title = title.length > 0 ? title : '未命名页面';
      item.url = url;
      list.unshift(item);
    }
    if (list.length > AppState.WEB_HISTORY_LIMIT) {
      list.splice(AppState.WEB_HISTORY_LIMIT);
    }
    // 持久化：重启后历史保留
    DataStore.saveWebHistoryJson(JSON.stringify(list));
  }

  /** 清空共享网页历史（内存 + 本地） */
  static clearWebHistory(): void {
    AppState.ensureWebHistoryLoaded();
    AppState.webHistory = [];
    DataStore.saveWebHistoryJson('');
  }
  /** 是否以"网页版登录"方式打开 WebView（登录成功需自动进入主页） */
  static webLoginMode: boolean = false;
  /** 网页版登录目标：'hall'=服务大厅（已废弃，南医大无 CAS）
   *                  / 'jw'=教务系统直登（jwxt login_slogin）。默认教务系统直登。 */
  static webLoginTarget: string = 'jw';
  /** 网页版登录成功后的回调（由 LoginView 注入） */
  static onWebLogin: (() => void) | null = null;
  /** 网页登录打开前用户在登录页输入的账号：WebSurface 打开 authserver 后注入预填（不预填密码） */
  static webPrefillAccount: string = '';
  /** 网页登录打开前用户在登录页输入的密码：WebSurface 打开 authserver 后注入预填（明文，仅存内存不落盘） */
  static webPrefillPassword: string = '';
  /**
   * 图书馆网页版登录同步模式：WebView 完成统一认证、落地 meta 域后，
   * 把该域会话 Cookie 交给 LibApi（原生接口直接复用），无需再走原生 CAS 链路。
   */
  static webLibSync: boolean = false;
  /** 冷启动会话就绪标记：首页数据加载前必须为 true（false = 正在从服务大厅重新桥接新教务系统）。
   *  由 Index 冷启动流程置 false/true，HomeView.loadData 等待其就绪后再取数。 */
  static sessionReady: boolean = true;
  /** 教务会话已过期（接口被重定向到统一身份认证登录页）：界面据此显示「登录已过期 · 重登」入口 */
  static sessionExpired: boolean = false;
  /** 多端流转（应用接续）用：当前底部 Tab 序号（MainView 实时同步） */
  static currentTabIndex: number = 0;

  /** DataStore 键：接续快照（Tab / 页面 / 是否有待恢复状态 / 快照生成时间） */
  static readonly KEY_CONTINUE_TAB: string = 'continue_tab';
  static readonly KEY_CONTINUE_ROUTE: string = 'continue_route';
  static readonly KEY_CONTINUE_PENDING: string = 'continue_pending';
  /**
   * 快照生成时间戳（毫秒）。
   *
   * 只写 `pending='1'` 而不管时间是个坑：目标设备若停在登录页（MainView 没挂载），
   * 消费逻辑跑不到，pending 会一直躺在盘里 —— 用户几天后登录，突然被切到几天前那台设备
   * 停的页面，看起来就是"应用乱跳"。带上时间戳 + TTL 才能把这类陈旧快照识别出来丢掉。
   */
  static readonly KEY_CONTINUE_AT: string = 'continue_at';
  /**
   * 接续快照有效期。
   *
   * ⚠ 从 2 分钟放宽到 30 分钟，是因为 2 分钟对真实接续场景**系统性不够**：
   * 换设备接续时，目标设备很可能**还没登录**（新机、或 7 天免登录已过期）。
   * 用户在目标设备上完成「打开应用 → 登录 → 等教务系统回包」通常要 1~3 分钟，
   * 而旧 TTL 一到，`consumeContinueState()` 直接把快照判过期丢弃 ——
   * 用户辛苦登录完，却停在首页，看起来就是"接续丢了 / 没反应"。
   * 30 分钟仍能拦住"几天后才登录被乱跳"的那类陈旧快照（这正是 TTL 的初衷）。
   */
  static readonly CONTINUE_TTL_MS: number = 30 * 60 * 1000;

  /** 接续恢复请求的实时多播（热启动 onNewWant 路径用：MainView 已挂载，不会重走 aboutToAppear） */
  private static continueCbs: Array<() => void> = [];

  /**
   * 把当前界面状态落盘，供接续时读取。
   *
   * 不依赖 Ability 生命周期与 AppStorage 时序：onContinue 只需读 DataStore 即可。
   * `tab` / `route` 可显式传入（调用方刚切完页、状态比 AppState 里的更准）；
   * 不传则取 AppState 当前值。
   */
  static saveContinueState(tab: number = -1, route: string = ''): void {
    let t: number = tab;
    if (t < 0) {
      t = AppState.currentTabIndex;
    }
    let r: string = route;
    if (r.length === 0) {
      try {
        const names: string[] = AppState.stack.getAllPathName();
        r = names.length > 0 ? names[names.length - 1] : '';
      } catch (e) {
        // 栈未就绪：至少把 Tab 落盘，页面留空（恢复时只切 Tab，不会建出空 NavDestination）
        r = '';
      }
    }
    // 先写内存，再落盘：onContinue 立刻要用，而 DataStore.put 是异步合并落盘的，
    // 写入后马上 get 不保证读得到（尤其在 onContinue 这种短窗口里）。
    AppState.lastContinueTab = t;
    AppState.lastContinueRoute = r;
    DataStore.put(AppState.KEY_CONTINUE_TAB, `${t}`);
    DataStore.put(AppState.KEY_CONTINUE_ROUTE, r);
    DataStore.put(AppState.KEY_CONTINUE_AT, `${Date.now()}`);
  }

  /** 上一次 saveContinueState 的结果（内存态，供 onContinue 直接取，不依赖磁盘回读） */
  private static lastContinueTab: number = -1;
  private static lastContinueRoute: string = '';

  /**
   * 取当前应交给目标设备的 Tab：**优先内存态，取不到才回落磁盘**。
   *
   * 为什么不在 onContinue 里直接 `DataStore.get()`：`saveContinueState` 内部是
   * `DataStore.put`（异步合并落盘），紧接着同步 `get` 可能读到旧值或空串。
   * 表现就是接续过去停在首页 —— 而这恰好是历史上最难复现的一类"接续没反应"。
   */
  static continueTabNow(fallback: number): number {
    if (AppState.lastContinueTab >= 0) {
      return AppState.lastContinueTab;
    }
    const raw: number = Number.parseInt(DataStore.get(AppState.KEY_CONTINUE_TAB), 10);
    return Number.isNaN(raw) ? fallback : raw;
  }

  /** 同 continueTabNow，取二级页面路由（空串 = 停在 Tab 页） */
  static continueRouteNow(): string {
    if (AppState.lastContinueRoute.length > 0) {
      return AppState.lastContinueRoute;
    }
    return DataStore.get(AppState.KEY_CONTINUE_ROUTE);
  }

  /** 标记"有一份待恢复的接续快照"（EntryAbility 收到 CONTINUATION 时调用） */
  static markContinuePending(): void {
    DataStore.put(AppState.KEY_CONTINUE_PENDING, '1');
    DataStore.put(AppState.KEY_CONTINUE_AT, `${Date.now()}`);
  }

  /**
   * 取走待恢复快照（一次性）。
   *
   * 无论校验成功与否都会清掉 pending —— 留着一个注定失败的标记只会让下次启动再失败一遍。
   * @returns 有效快照；无快照 / 已过期 / 数据损坏时返回 null
   */
  static consumeContinueState(): ContinueSnap | null {
    if (DataStore.get(AppState.KEY_CONTINUE_PENDING) !== '1') {
      return null;
    }
    // 先清标记，保证即使后续恢复失败也不会反复跳转
    DataStore.put(AppState.KEY_CONTINUE_PENDING, '0');
    const atRaw: number = Number.parseInt(DataStore.get(AppState.KEY_CONTINUE_AT), 10);
    const at: number = Number.isNaN(atRaw) ? 0 : atRaw;
    const age: number = at > 0 ? Date.now() - at : Number.MAX_SAFE_INTEGER;
    if (age > AppState.CONTINUE_TTL_MS || age < -5000) {
      // 无时间戳（老版本残留）或已过期：丢弃
      return null;
    }
    const snap: ContinueSnap = new ContinueSnap();
    const tabRaw: number = Number.parseInt(DataStore.get(AppState.KEY_CONTINUE_TAB), 10);
    snap.tab = Number.isNaN(tabRaw) ? 0 : Math.max(0, Math.min(4, tabRaw));
    snap.route = DataStore.get(AppState.KEY_CONTINUE_ROUTE);
    snap.at = at;
    return snap;
  }

  /** 主动丢弃快照（未登录 / 用户取消 / 恢复失败时调用，防止以后错跳） */
  static dropContinueState(): void {
    DataStore.put(AppState.KEY_CONTINUE_PENDING, '0');
    DataStore.put(AppState.KEY_CONTINUE_ROUTE, '');
  }

  /** 有快照在等恢复？（只读，不清标记） */
  static hasContinuePending(): boolean {
    return DataStore.get(AppState.KEY_CONTINUE_PENDING) === '1';
  }

  /** 请求已挂载的 MainView 立即尝试恢复（热启动接续路径） */
  static requestContinue(): void {
    for (const cb of AppState.continueCbs) {
      try {
        cb();
      } catch (e) {
        // 订阅方已销毁时忽略
      }
    }
  }

  static setContinueListener(cb: () => void): void {
    AppState.continueCbs = [cb];
  }

  static clearContinueListener(): void {
    AppState.continueCbs = [];
  }
  /** 7天免登录：网页版/服务大厅登录成功后是否持久化教务系统会话 Cookie 以便自动重登（默认开启） */
  static remember7d: boolean = true;
  /** 隐藏调试模式：功能浏览（USE_MOCK）下允许联网（关于页连点图标 5 次 + 密码 admin 开启）。
   *  用 AppStorage 存储，页面通过 @StorageProp('debugNetwork') 响应式监听（如 NewsPage 开调试后自动加载）。 */
  static get debugNetwork(): boolean {
    return AppStorage.get<boolean>('debugNetwork') ?? false;
  }
  static set debugNetwork(value: boolean) {
    AppStorage.setOrCreate('debugNetwork', value);
  }
  /** 日志调试模式（真实登录下开启）：开启后收集各功能模块使用日志，用于排查 bug。
   *  用 AppStorage 存储，页面可通过 @StorageProp('logEnabled') 响应式监听。
   *  持久化到 DataStore（用户手动开关后冷启动保留）。
   *  ⚠ **默认关闭**：上架审核（《审核指南》3.4）会把常驻的日志入口及其中的记录判为「测试数据」。
   *     开启方式收敛为隐藏入口：关于页/登录页连点图标 5 次 + 密码。 */
  static get logEnabled(): boolean {
    const v: boolean | undefined = AppStorage.get<boolean>('logEnabled');
    if (v !== undefined) {
      return v;
    }
    // 冷启动：从持久化读取，未设置过则默认关闭（正式版不暴露调试功能）
    const stored: string = DataStore.get('log_enabled');
    const on: boolean = stored.length === 0 ? false : stored === '1';
    AppStorage.setOrCreate('logEnabled', on);
    return on;
  }
  static set logEnabled(value: boolean) {
    AppStorage.setOrCreate('logEnabled', value);
    DataStore.put('log_enabled', value ? '1' : '0');
  }
  /** 首页"下次课"点击后，切到课程表要自动打开的课程（ScheduleView 打开详情后清空） */
  static pendingCourse: CourseItem | null = null;
  /**
   * 打开「今日课表」时先落到第几天：0=今天（首页点「下一节课」），
   * >0 = 未来第 N 天（首页「下次课」子卡，那节课不在今天）。
   * TodaySchedulePage 在 aboutToAppear 消费一次并复位为 0，
   * 避免下次从快捷入口进来时莫名停在上次看的那天。
   */
  static todayScheduleDayOffset: number = 0;
  /** 学期档案「查看该学期课表」跳转时指定的学期 id（ScheduleView 定位后清空） */
  static pendingTermId: string = '';
  /**
   * 学期档案「查看该学期成绩」跳转时指定的学期 id（ScoreView 定位后清空）。
   * 空串 = 不指定，成绩页按当前学期打开。
   */
  static pendingScoreTermId: string = '';

  /** 当前用户显示名（姓+名，缺省返回"同学"） */
  static displayName(): string {
    return AppState.profile !== null ? AppState.profile.name : '同学';
  }

  /** 头像占位字符（取姓名第一个字符） */
  static avatarText(): string {
    const name: string = AppState.displayName();
    return name.length > 0 ? name.substring(name.length - 2) : '同学';
  }

  /**
   * 把证件照 base64 拼成可直接渲染的 data URL。
   * 教务返回的照片格式不定（jpg/png），通过 base64 头部魔数探测 MIME，
   * 避免硬编码 jpeg 前缀拼到 png 数据导致解码失败（头像显示空白）。
   */
  static photoDataUrl(base64: string): string {
    if (base64.length === 0) {
      return '';
    }
    const head: string = base64.substring(0, 12);
    if (head.indexOf('/9j/') >= 0) {
      return 'data:image/jpeg;base64,' + base64;
    }
    if (head.indexOf('iVBOR') >= 0) {
      return 'data:image/png;base64,' + base64;
    }
    if (head.indexOf('R0lGOD') >= 0 || head.indexOf('R0lGO') >= 0) {
      return 'data:image/gif;base64,' + base64;
    }
    if (head.indexOf('UklGR') >= 0) {
      return 'data:image/webp;base64,' + base64;
    }
    // 无法识别时默认按 jpeg（教务照片绝大多数为 jpeg）
    return 'data:image/jpeg;base64,' + base64;
  }

  /** 当前登录学号，未登录返回空串 */
  static studentId(): string {
    return AppState.profile !== null ? AppState.profile.studentId : AppState.account;
  }

  /** 清空全局状态（退出登录/清空数据时调用） */
  static clear(): void {
    AppState.profile = null;
    AppState.account = '';
    AppState.currentNotice = null;
    AppState.webLibSync = false;
    AppState.webLoginMode = false;
    AppState.webPrefillAccount = '';
    AppState.webPrefillPassword = '';
    // ── 页面栈必须一起清（2026-11-04）──
    // `AppState.stack` 是**全局静态**的 NavPathStack，MainView 卸载它不会消失。
    // 不清理的话，退出登录 → 重新登录 → MainView 重新绑同一个栈，
    // 用户会直接落在上一次打开的那个二级页面（例如半年前的成绩详情），
    // 看起来就像"登录后被带到了某个不相干的页面"。
    try {
      AppState.stack.clear();
    } catch (e) {
      // 栈未绑定 Navigation 时 clear 可能抛异常，不影响退出流程
    }
    // 会话标记复位：退出后不该把"上次会话已过期"带进下一次登录，
    // 否则新账号一进首页就挂着"重登"按钮。
    AppState.sessionReady = true;
    AppState.sessionExpired = false;
    try {
      AppStorage.setOrCreate<boolean>('sessionExpired', false);
    } catch (e) {
      // 非 UI 线程（后台任务）调用时忽略
    }
  }
}
