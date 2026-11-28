/**
 * 会话预热 / 冷启动恢复 —— **唯一实现**。
 *
 * ── 为什么要单独抽一个（2026-11-04）──
 * 改前这条链在三个地方各写了一遍：
 *   · `pages/Index.ets` 冷启动分支（带缓存资料时）
 *   · `common/SessionRestorer.ets`（后台 WorkScheduler 用，注释自称"复刻 Index"）
 *   · `view/LoginView.ets` 的自动重登
 * 三份代码已经开始分叉：`JwApi.tryAutoRecoverSession()` 早就实现了
 * 「CASTGC 失败 → 账号密码直登」两段回退，但 Index 的冷启动分支**只试 CASTGC**，
 * 失败就放弃 —— CASTGC 有效期约 7 天，过期后即便存了账号密码也用不上，
 * 用户看到的就是「一打开就提示登录已过期，必须手动重登」。
 *
 * ── 另一个收益：把恢复提前到启动页 ──
 * 原来 Index 挂载后才发起 CAS 桥接（实测 1~3s），而首页 `waitSessionReady()`
 * 最多只等 8s，于是「启动页 0.9s + 桥接 3s」这段时间里首页一直是空档。
 * 现在 `Splash` 一挂载就 `start()`（不 await、不阻塞跳转），Index 拿到的是**同一个
 * Promise**（单飞），等于恢复过程被启动页那 0.9s 白赚了一段。
 *
 * ⚠ 单飞是硬要求，不是优化：启动页与 Index 同时发起桥接会**并发两次 CAS 登录**，
 * 后到的响应会把先到的 Cookie 覆盖掉，弱网下还会互相打断 —— 表现是
 * 「偶发登录态错乱、要重开一次才好」。所有调用方必须共用 `start()`。
 */
import { AppState } from './AppState';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DataStore } from './DataStore';
import { SecureCred } from './SecureCred';
import { CastgcKeeper } from './CastgcKeeper';
import { AuthLock } from './AuthLock';
import { LogStore } from './LogStore';
import { JwApi } from '../api/JwApi';
import { CasApi } from '../api/CasApi';
import { HttpClient } from '../api/HttpClient';
import { LoginResult, UserProfile } from '../model/Models';

/** CASTGC 静默桥接单项预算：正常 1~3s，10s 还没回来说明链路已坏，别让首页干等 */
const CAS_BUDGET_MS: number = 10000;
/** Cookie 探活预算：只判 HTTP 状态码，正常 <1s；3s 没回就当失效，别拖住恢复链 */
const PROBE_BUDGET_MS: number = 3000;
/** 账号密码直登单项预算：要过 RSA 加密 + 跳转，比桥接慢 */
const PWD_BUDGET_MS: number = 13000;
/** 结果复用窗口：完成后这段时间内再调用直接返回同一结果，避免重复登录 */
const RESULT_TTL_MS: number = 8000;

/** 恢复结果。`ok=true` 时 web-cookie 已探活；stale-cookie 档仍未经校验，会交由后续请求暴露 */
export interface WarmupResult {
  /** 是否拿到了"可以拿去做请求"的会话 */
  ok: boolean;
  /** 来源：web-cookie / cas / password / stale-cookie / none / mock / busy */
  source: string;
}

export class SessionWarmup {
  /** 单飞句柄：非 null 表示恢复正在进行，后到的调用直接复用 */
  private static inflight: Promise<WarmupResult> | null = null;
  /** 最近一次结果（配合 RESULT_TTL_MS 做短窗口复用） */
  private static cached: WarmupResult | null = null;
  private static cachedAt: number = 0;
  /** 强制重登：两次尝试之间的最小间隔（防止同一批失败请求各触发一次登录） */
  private static readonly RELOGIN_GAP_MS: number = 15000;
  private static reloginAt: number = 0;
  private static reloginResult: boolean = false;
  /** 强制重登进行中（单飞：并发调用直接复用同一个 Promise） */
  private static reloginInflight: Promise<boolean> | null = null;

  /**
   * 是否值得在**启动页**就发起预热。
   *
   * 预热的价值只在"恢复完能直接进主页"时成立 —— 也就是本机有缓存的登录资料。
   * 没有缓存资料的用户会被 Index 送去登录页（自动重登会打开网页登录 WebView），
   * 那边**自己会发一次登录**；启动页再并行跑一次 CASTGC 桥接就是两次并发登录，
   * 谁的响应后到谁的 Cookie 生效 —— 南医大教务对频繁登录有风控，这种自伤不能留。
   */
  static shouldPrewarm(): boolean {
    if (JwApi.USE_MOCK) {
      return false;
    }
    if (DataStore.getLoginMode() === 'legacy') {
      return false;
    }
    try {
      const p: UserProfile | null = DataStore.loadCachedProfile();
      return p !== null && p.name.length > 0 && p.studentId !== 'demo';
    } catch (e) {
      return false;
    }
  }

  /**
   * 开始（或复用）一次会话恢复。
   *
   * 调用方**不需要**判断是否已经跑过 —— 单飞与短窗口复用都在内部处理。
   * 失败也只返回 `ok:false`，绝不抛异常（启动链路上任何一处崩都不该阻塞进主页）。
   */
  static start(): Promise<WarmupResult> {
    if (SessionWarmup.inflight !== null) {
      return SessionWarmup.inflight;
    }
    if (SessionWarmup.cached !== null && Date.now() - SessionWarmup.cachedAt < RESULT_TTL_MS) {
      return Promise.resolve(SessionWarmup.cached);
    }
    const task: Promise<WarmupResult> = SessionWarmup.run()
      .catch((e: Object): WarmupResult => {
        LogStore.log('登录', '会话预热', '异常', LogStore.errorOf(e));
        return { ok: false, source: 'none' } as WarmupResult;
      });
    SessionWarmup.inflight = task;
    task.then((r: WarmupResult): void => {
      SessionWarmup.cached = r;
      SessionWarmup.cachedAt = Date.now();
      SessionWarmup.inflight = null;
    });
    return task;
  }

  /** 清空缓存（退出登录 / 切换账号 / 手动重登成功后调用，让下次冷启动重新走一遍） */
  static reset(): void {
    SessionWarmup.inflight = null;
    SessionWarmup.cached = null;
    SessionWarmup.cachedAt = 0;
    SessionWarmup.reloginAt = 0;
    SessionWarmup.reloginResult = false;
    SessionWarmup.reloginInflight = null;
  }

  /**
   * **强制静默重登**（掉线后在需要数据时自动补齐会话）。
   *
   * 与 `start()` 的区别只有一条，但很关键：**跳过「网页登录 Cookie 直用」那一档**。
   * 那一档不做任何校验（把持久化的 jwglxt Cookie 装回内存就返回 ok），所以
   * 「Cookie 早就过期」时它会给出一个假的成功 —— 前台表现为横幅撤了数据还是空，
   * 后台表现为「恢复会话成功 → 连拉两轮全回退缓存 → 记一次会话失败」，下一轮重复。
   * 这里只走真正会**向服务端提交登录**的两档：
   *   ① CASTGC 桥接（服务端换 ST，无需密码，最快也最不敏感）
   *   ② 账号密码直登（`JwApi.login`，等价于用户在登录页点「登录」）
   *
   * ── 三条并发约束（都是硬要求）──
   *  · **单飞**：并发调用复用同一个 Promise，绝不并发敲统一认证（本项目被风控过一次）；
   *  · **与其它登录链路互斥**：与 `SessionWarmup.start` / `JwApi.autoRecoverIfNeeded`
   *    共用 `AuthLock`；拿不到锁就返回 false，让调用方下一轮再来，而不是排队硬等；
   *  · **冷却**：`RELOGIN_GAP_MS` 内的重复请求直接返回上次结果，避免"一批页面同时失败"
   *    触发多次登录。
   *
   * 失败只返回 false，不抛异常、不自行置 `sessionExpired`（由调用方决定要不要提示用户）。
   */
  static relogin(reason: string): Promise<boolean> {
    if (SessionWarmup.reloginInflight !== null) {
      return SessionWarmup.reloginInflight;
    }
    const now: number = Date.now();
    if (SessionWarmup.reloginAt > 0 && now - SessionWarmup.reloginAt < SessionWarmup.RELOGIN_GAP_MS) {
      return Promise.resolve(SessionWarmup.reloginResult);
    }
    if (JwApi.USE_MOCK) {
      return Promise.resolve(false);
    }
    // 手动模式（用户明确关掉自动登录）：静默重登一律不跑，尊重用户选择
    if (DataStore.getLoginMode() === 'legacy') {
      LogStore.log('登录', '静默重登', '跳过', `${reason}：当前为手动登录模式`);
      return Promise.resolve(false);
    }
    if (!AuthLock.begin('relogin')) {
      LogStore.log('登录', '静默重登', '跳过', `${reason}：其它登录链路正在占用（${AuthLock.currentOwner}）`);
      return Promise.resolve(false);
    }
    SessionWarmup.reloginAt = now;
    const task: Promise<boolean> = SessionWarmup.reloginBody(reason)
      .catch((e: Object): boolean => {
        LogStore.log('登录', '静默重登', '异常', LogStore.errorOf(e));
        return false;
      })
      .then((ok: boolean): boolean => {
        SessionWarmup.reloginResult = ok;
        SessionWarmup.reloginAt = Date.now();
        SessionWarmup.reloginInflight = null;
        if (ok) {
          // 重登成功 = 会话已换新：撤掉过期横幅、归还恢复预算、让下一次 start() 重新评估
          HttpClient.clearSessionExpired();
          JwApi.resetRecoverBudget();
          SessionWarmup.cached = null;
          SessionWarmup.cachedAt = 0;
        }
        // 租约只在真实登录动作结束后归还（与 autoRecoverIfNeeded 同一约定）
        AuthLock.end('relogin');
        return ok;
      });
    SessionWarmup.reloginInflight = task;
    return task;
  }

  /** 强制重登的实际登录动作：CASTGC → 账号密码，只有这两档是"真的去登录" */
  private static async reloginBody(reason: string): Promise<boolean> {
    const casTgc: string = DataStore.get(DataStore.KEY_CAS_TGC);
    if (casTgc.length > 0) {
      const ok: boolean = await SessionWarmup.withTimeout(
        JwApi.silentCasRelogin().catch((): boolean => false), CAS_BUDGET_MS, false);
      LogStore.log('登录', '静默重登', ok ? 'CASTGC 成功' : 'CASTGC 失败',
        ok ? reason : `${reason}：继续尝试账号密码`);
      if (ok) {
        return true;
      }
    }
    const acct: string = SecureCred.accountSync();
    const pwd: string = SecureCred.pwdSync();
    if (acct.length === 0 || pwd.length === 0) {
      // 这条日志是"需要用户手动重登"的唯一判据，别删
      LogStore.log('登录', '静默重登', '无法继续', `${reason}：本机没有可用的自动重登凭据`);
      return false;
    }
    const ok: boolean = await SessionWarmup.withTimeout(
      JwApi.login(acct, pwd, '', 'original').then((r: LoginResult): boolean => r.success)
        .catch((): boolean => false), PWD_BUDGET_MS, false);
    LogStore.log('登录', '静默重登', ok ? '账号直登成功' : '账号直登失败', reason);
    return ok;
  }

  /**
   * 恢复是否已经有结论（成功或失败都算）。
   *
   * 供 Index 判断「要不要把 sessionReady 打回 false」：启动页（`Splash.prewarm`）
   * 会提前发起恢复，等 Index 挂载时结论可能已经出来了。这时若无条件置 false，
   * 首页首帧就要白等一轮 `waitSessionReady()` —— 等于把预热省下的时间又还回去。
   */
  static isSettled(): boolean {
    return SessionWarmup.inflight === null && SessionWarmup.cached !== null;
  }

  /**
   * 恢复链实际执行体。
   *
   * 顺序刻意如此（快 → 慢、免密码 → 需密码）：
   *  1) 网页登录：持久化的 jwglxt 会话 Cookie，同步装载，0 网络往返；
   *  2) CASTGC 静默桥接：教务会话不可持久化，这是服务大厅模式下唯一可靠的续期路径；
   *  3) 账号密码直登：**CASTGC 过期后的兜底**（改前缺的就是这一档）；
   *  4) 旧 Cookie：可能已过期，装上让后续请求去暴露（会置 sessionExpired → 首页显示"重登"）。
   */
  private static async run(): Promise<WarmupResult> {
    // 全局登录互斥：这条链路和「会话过期静默恢复」「用户手动登录」共用一个租约锁，
    // 否则三者会并发去敲统一认证（并发登录 = 风控触发点，本项目已被风控过一次）。
    if (!AuthLock.begin('warmup')) {
      return { ok: false, source: 'busy' } as WarmupResult;
    }
    try {
      const r: WarmupResult = await SessionWarmup.runBody();
      // 真机自查用（release 包只有 W/E 会落缓冲区）
      hilog.warn(0x0000, 'Warmup', 'RESULT ok=%{public}s source=%{public}s mode=%{public}s',
        `${r.ok}`, r.source, DataStore.getLoginMode());
      return r;
    } finally {
      AuthLock.end('warmup');
    }
  }

  /** run 的实际执行体（互斥包裹在此之外，见 run） */
  private static async runBody(): Promise<WarmupResult> {
    if (JwApi.USE_MOCK) {
      return { ok: false, source: 'mock' } as WarmupResult;
    }
    // 手动重登模式：用户明确关掉了自动登录，任何一档都不能跑（Splash 会无条件调 start()，
    // 所以这个判断必须放在这里，不能只放在调用方）
    if (DataStore.getLoginMode() === 'legacy') {
      return { ok: false, source: 'manual' } as WarmupResult;
    }
    const loginMethod: string = DataStore.getLoginMethod();
    const loginSystem: string = DataStore.get(DataStore.KEY_LOGIN_SYSTEM);
    const cookie: string = DataStore.get(DataStore.KEY_SESSION_COOKIE);
    const casTgc: string = DataStore.get(DataStore.KEY_CAS_TGC);
    const autoAcct: string = SecureCred.accountSync();
    const autoPwd: string = SecureCred.pwdSync();

    // ── 0) 凭据清点（每次冷启动一条，永久保留）──
    // 为什么需要它：持久登录的全部分支都挂在几个布尔值上（有没有票、有没有指纹、
    // 票剩几天），而它们**全都只存在本地存储里**，真机上没有别的办法看到。
    // 没有这条日志时，「续期为什么不跑」只能靠猜 —— 2026-11-25 平板实测就卡在这里：
    // 整轮冷启动一条 `续期` 日志都没有，无法区分「票还新鲜」和「判据永远为假」。
    // 这条日志把 shouldRenew 的三个入参（模式 / 剩余天数 / 指纹）一次写全。
    // ⚠ 顺序要紧：`shouldRenew()` 内部会调 `backfillTgcBookkeeping()` 补记账，
    //   必须先调它再读 `tgcDaysLeft()`，否则日志会打出「剩余=未知 该续期=是」这种
    //   自相矛盾的内容（前者是补记前的旧值、后者是补记后的判断）。
    const willRenew: boolean = CastgcKeeper.shouldRenew();
    const leftDays: number = CasApi.tgcDaysLeft();
    const leftText: string = leftDays === -1 ? '未知' : (leftDays < 0 ? '已过期' : `${leftDays.toFixed(1)}天`);
    const hasFp: boolean = CasApi.hasFingerprint();
    const hasPwd: boolean = autoAcct.length > 0 && autoPwd.length > 0;
    LogStore.log('登录', '凭据清点', '入参',
      `模式=${DataStore.getLoginMode()} 入口=${loginMethod}/${loginSystem} ` +
        `会话Cookie=${cookie.length} 票=${casTgc.length > 0 ? '有' : '无'} ` +
        `剩余=${leftText} 指纹=${hasFp ? '有' : '无'} ` +
        `账密=${hasPwd ? '有' : '无'} 该续期=${willRenew ? '是' : '否'}`);

    // ── 1) 网页登录：复用持久化的会话 Cookie ──
    // ⚠⚠ 这一档**必须探活，不能看到 cookie 非空就 return ok**。
    //   改前是 `if (loginMethod === 'web' && cookie.length > 0) { return ok }`，
    //   2026-11-25 真机日志（平板 2.10.42）暴露了这个致命后果：
    //     `登录/会话预热 网页会话 复用本地 Cookie` → 直接返回 ok:true
    //     → 第 2 档（CASTGC 桥接）与第 3 档（账号密码直登）**永远不执行**
    //     → 紧接着业务请求全部 `网络/会话 已过期` → 首页挂「登录已过期」横幅，
    //       而且**永远不会自愈**（每次冷启动都走这条"看起来成功"的路）。
    //   也就是：应用有一整套凭据 + 设备指纹，却因为第一档"乐观返回"全废掉了。
    //   现在改为：装上 Cookie 后真发一个轻请求探活，活了才认 web-cookie，
    //   死了就往下走 CASTGC / 账号密码——那才是长久登录真正的发动机。
    if (loginMethod === 'web' && cookie.length > 0) {
      HttpClient.setCookie(cookie);
      const alive: boolean = await SessionWarmup.withTimeout(
        JwApi.probeSessionAlive().catch((): boolean => false), PROBE_BUDGET_MS, false);
      if (alive) {
        LogStore.log('登录', '会话预热', '网页会话', 'Cookie 探活通过，直接复用');
        return { ok: true, source: 'web-cookie' } as WarmupResult;
      }
      LogStore.log('登录', '会话预热', '网页 Cookie 已失效',
        '探活失败 → 继续尝试 CASTGC / 账号密码重建（不再乐观返回）');
    }

    // ── 2) CASTGC 静默桥接 ──
    //     CasApi 内部走独立的 rcp.Session，**没有任何超时配置**（见 silentRelogin），
    //     弱网下可能挂很久，所以这里必须自己兜一层超时，否则 sessionReady 永不置位，
    //     首页每次刷新入口都要再等满 8s 兜底。
    // ⚠ 门禁不能夹 `loginSystem === 'service'`：票在本地就是票，跟"用户当年选的是哪个
    //   登录入口"无关。夹了会让 `loginSystem='original'` 的设备明明有 CASTGC 也不去桥接。
    //   唯一该排除的是「教务密码直登且从没用过 CAS」—— 那种情况本来就没有票，
    //   `casTgc.length > 0` 已经把它挡掉了。
    if (casTgc.length > 0) {
      const ok: boolean = await SessionWarmup.withTimeout(
        JwApi.silentCasRelogin().catch((): boolean => false), CAS_BUDGET_MS, false);
      LogStore.log('登录', '会话预热', ok ? 'CASTGC 桥接成功' : 'CASTGC 桥接失败', ok ? '' : '继续尝试账号密码');
      if (ok) {
        return { ok: true, source: 'cas' } as WarmupResult;
      }
    }

    // ── 3) 账号密码登录 ──
    // ⚠⚠ 这里**不能**按 `loginSystem` 只试一条路，必须 CAS 与教务 RSA 都试。
    //   真机日志 2026-11-25 抓到的死锁：设备上存的是 `loginSystem='original'`（用户当年
    //   选了「教务系统」），于是一直只走教务 RSA 直登 —— 而那条链路现在必失败
    //   （`账号直登失败 方式=教务RSA` 每次冷启动都出现），CAS 这条**唯一能出票**的路
    //   压根没被尝试过。用户的账号密码是对的，却永远自动登录不上。
    //
    //   顺序：先 CAS（现在唯一能出票），失败再退教务 RSA（保底，万一哪天恢复）。
    //   任一条成功就更新 `loginSystem`，让下次直接走对的那条。
    if (autoAcct.length > 0 && autoPwd.length > 0) {
      const tried: string[] = [];
      // ① 服务大厅（CAS）——带设备指纹时免 MFA，是长久登录的发动机
      let casNeedMfa: boolean = false;
      const viaCas: boolean = await SessionWarmup.withTimeout(
        JwApi.login(autoAcct, autoPwd, '', 'service')
          .then((res: LoginResult): boolean => res.success)
          .catch((e: Object): boolean => {
            // `CasReauthRequiredError` = 服务端判新设备要 MFA（真机实测 Location 带
            // `isMultifactor=true`）。这不是"换个入口就能绕"的问题：设备指纹缺失时，
            // 任何密码登录都撞同一堵墙，再试教务 RSA 只会多刷一次登录额度（风控敏感）。
            casNeedMfa = (e as Error).name === 'CasReauthRequiredError';
            return false;
          }), PWD_BUDGET_MS, false);
      tried.push(`CAS=${viaCas ? '成功' : (casNeedMfa ? '需要MFA' : '失败')}`);
      if (viaCas) {
        DataStore.put(DataStore.KEY_LOGIN_SYSTEM, 'service');
        DataStore.setLoginMethod('service');
        LogStore.log('登录', '会话预热', '账号直登成功', '方式=CAS（已纠正 loginSystem）');
        return { ok: true, source: 'password' } as WarmupResult;
      }
      // ② 教务 RSA 直登（历史链路，多数情况已失效，保留为保底）
      if (casNeedMfa) {
        LogStore.log('登录', '会话预热', '账号直登失败',
          `${tried.join(' ')}；设备缺受信指纹 → 跳过教务RSA（同一堵墙，重试无益）。` +
            '需在网页登录里过一次验证以领到 MULTIFACTOR_BROWSER_FINGERPRINT');
      } else {
        const viaRsa: boolean = await SessionWarmup.withTimeout(
          JwApi.login(autoAcct, autoPwd, '', 'original')
            .then((res: LoginResult): boolean => res.success)
            .catch((): boolean => false), PWD_BUDGET_MS, false);
        tried.push(`教务RSA=${viaRsa ? '成功' : '失败'}`);
        if (viaRsa) {
          DataStore.put(DataStore.KEY_LOGIN_SYSTEM, 'original');
          DataStore.setLoginMethod('pwd');
          LogStore.log('登录', '会话预热', '账号直登成功', '方式=教务RSA（回退链路）');
          return { ok: true, source: 'password' } as WarmupResult;
        }
        LogStore.log('登录', '会话预热', '账号直登失败',
          `${tried.join(' ')}；两档均未拿到会话`);
      }
    }

    // ── 4) 兜底：旧 Cookie ──
    if (cookie.length > 0) {
      HttpClient.setCookie(cookie);
      LogStore.log('登录', '会话预热', '旧会话兜底', '未校验，交由后续请求暴露过期');
      return { ok: true, source: 'stale-cookie' } as WarmupResult;
    }
    LogStore.log('登录', '会话预热', '无可用凭据', '');
    return { ok: false, source: 'none' } as WarmupResult;
  }

  /**
   * 把恢复结果落到全局状态。
   *
   * 单独抽出来是因为调用方（Index / 后台任务）对"失败"的处置不同：
   * 前台要把 `sessionExpired` 置起来让首页显示"重登"按钮，
   * 后台只关心能不能发请求，不该改前台 UI 状态。
   */
  static async startAndMark(): Promise<boolean> {
    // ⚠⚠ 先等密码从系统密钥库读进内存：`run()` 内部有多处 `SecureCred.pwdSync()`，
    //   而 asset 只有 Promise API。不等的话，冷启动最快的那条路径（Splash 预热）
    //   会在 prime 落地前就读密码 → 读空 → 判「本机没有自动重登凭据」→ 白白放弃恢复。
    //   `ready()` 幂等且不抛，正常情况下 EntryAbility 早已发起，这里只是汇合。
    await SecureCred.ready();
    const r: WarmupResult = await SessionWarmup.start();
    if (r.ok) {
      AppState.sessionReady = true;
      // 恢复成功 = 会话已可用，必须把「登录已过期」横幅撤掉、恢复预算归还。
      // 改前只有 web-cookie / stale-cookie 两档清了网络缓存，cas / password 两档
      // （也就是真正重登成功的两档）什么都不做 → 横幅赖着不走，用户以为没恢复。
      if (r.source === 'web-cookie' || r.source === 'stale-cookie') {
        HttpClient.resetNetworkCache();
      }
      HttpClient.clearSessionExpired();
      JwApi.resetRecoverBudget();
      // ── CASTGC 续期（14 天窗口滚动）──
      // 必须延后一拍：此刻 `SessionWarmup.run()` 还持着 `warmup` 租约
      // （AuthLock.begin('warmup') 在 run() 里，finally 才 end），
      // 立刻调 renew 会被自己的锁挡住 → 静默失败。2000ms 足够 finally 走完。
      // fire-and-forget：用户不该为"票快过期了"多等一帧。
      setTimeout((): void => {
        CastgcKeeper.renew('冷启动').catch((): void => {
          // 续期失败不影响本轮会话（旧票还有效），不报错
        });
      }, 2000);
      return true;
    }
    AppState.sessionReady = true;
    // 手动重登 / 浏览模式：本来就不该自动登录，不能诬告"登录已过期"
    if (r.source === 'manual' || r.source === 'mock') {
      return false;
    }
    // 刚手动登录成功：这条预热结果是"登录前"的旧账，不能拿它把刚建立的有效会话翻成过期。
    // 冷启动预热是 fire-and-forget 的，结果晚于手动登录返回是常态而非例外。
    if (JwApi.isRecentManualLogin()) {
      return false;
    }
    // 凭据全部失效：标记过期，首页/我的页据此显示"重登"而不是静默用缓存装作正常
    AppState.sessionExpired = true;
    AppStorage.setOrCreate<boolean>('sessionExpired', true);
    // ⚠⚠ 失败路径**也必须**尝试续期，这是先有鸡还是先有蛋的问题：
    //   CASTGC 过期 → 第 2 档换不到 ST → 第 3 档 CAS 密码登录也失败（或没指纹被判新设备）
    //   → 本轮判失败 → 如果只把续期挂在成功分支上，就**永远没有机会**去刷新那张过期票。
    //   而 CastgcKeeper 内部正是「剩余天数 <= 0 → 必须续」，且自带节流与 AuthLock，
    //   重复调用无副作用，失败也只是安静的 false。
    setTimeout((): void => {
      CastgcKeeper.renew('恢复失败兜底').catch((): void => {
        // 失败不改变本轮结论（本轮已判过期），只是给下一轮留个新票
      });
    }, 2000);
    return false;
  }

  /** 给 Promise 加超时（后台任务与冷启动都必须能主动放弃） */
  static async withTimeout<T>(p: Promise<T>, ms: number, fallback: T): Promise<T> {
    let timer: number = -1;
    const timeout: Promise<T> = new Promise<T>((resolve: (v: T) => void) => {
      timer = setTimeout(() => {
        resolve(fallback);
      }, ms);
    });
    try {
      return await Promise.race([p, timeout]);
    } finally {
      if (timer > 0) {
        clearTimeout(timer);
      }
    }
  }
}
