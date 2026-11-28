/**
 * CastgcKeeper —— CASTGC 的续期（把 14 天窗口滚起来）
 *
 * ── 为什么必须有它 ────────────────────────────────────────────────────
 * 2026-11-25 真网络实测（`docs/持久自动登录-实测结论.md` §6）：
 *   · CASTGC 有效期 **14.00 天**，不是仓库注释里一直写的"7天免登录"；
 *   · 拿 CASTGC 去 `login?service=` 换 ST，响应 `Set-Cookie` 里**只有 `happyVoyage`**，
 *     CASTGC 的 Expires 一动不动 ⇒ **换票不顺延**，"每天换票续命"这个说法不成立；
 *   · 唯一能让它续期的动作是**重新登录一次**（带 `rememberMe=true`）。
 *
 * 所以长久登录的真正发动机是：
 *   `密码 + MULTIFACTOR_BROWSER_FINGERPRINT` → 免 MFA 发票 → 新 CASTGC（又是 14 天）。
 * 指纹有效期 **400 天**，密码不变的前提下，这就是「理论无人值守期」的上限。
 *
 * ── 为什么是「剩余 < 3 天」而不是更频繁 ────────────────────────────────
 * 密码登录是**新的认证事件**，频率越高风控风险越大（本项目已被风控过一次）。
 * 3 天阈值给了 3 次冷启动的容错余量（用户不必每天都打开 App），
 * 又保证 14 天窗口不会被日常使用磨掉。
 *
 * ── 为什么不做成定时任务 ──────────────────────────────────────────────
 * 鸿蒙后台是「机会性执行」，WorkScheduler 不保证准时甚至不保证执行。
 * 把续期挂在「冷启动 + 后台任务的机会」上，比押注定时器可靠得多。
 */
import { DataStore } from './DataStore';
import { AuthLock } from './AuthLock';
import { LogStore } from './LogStore';
import { CasApi } from '../api/CasApi';
import { SecureCred } from './SecureCred';

/** 剩余天数低于这个值就续期（14 天窗口 → 留 3 天容错） */
const RENEW_THRESHOLD_DAYS: number = 3;
/**
 * `CasApi.tgcDaysLeft()` 用来表示「不知道票什么时候写的」的哨兵值。
 * 它与「已过期」（其它负数）必须分开处理，理由见 `shouldRenew`。
 */
const UNKNOWN_LEFT_DAYS: number = -1;
/** 两次续期尝试的最小间隔：24h。防止「用户在临界点点开十次」变成十次密码登录 */
const RENEW_GAP_MS: number = 24 * 60 * 60 * 1000;
/** 单次续期预算：登录页 + checkNeedCaptcha + 提交 + 收票，实测 2~5s，给到 15s */
const RENEW_BUDGET_MS: number = 15000;

export class CastgcKeeper {
  /** 单飞：前台冷启动与后台任务可能几乎同时触发 */
  private static inflight: Promise<boolean> | null = null;

  /**
   * 是否该续期。四个条件全满足才为 true：
   *   ① 手动登录模式不跑（尊重用户选择）
   *   ② 有记账时刻（-1 = 未知，不猜，交给下次登录回填）
   *   ③ 剩余 < 3 天
   *
   * ⚠⚠ 判据必须是 `left >= 0 && left < 3`，**不能**写成 `left < 3` 或 `left >= 0`：
   *   `tgcDaysLeft()` 用负数区分了两种完全不同的处境 ——
   *     `-1`       = 「不知道票什么时候写的」（老版本升级 / 刚清过账）→ 不猜；
   *     `-2`、`-10` = 「票确实已经过期」→ **必须续**。
   *   把两者合并的后果：一台设备连续两周没开 App，回来时票已过期，
   *   却被判成「未知/不需要续期」，于是永远不续，只能手动重登 —— 正是本功能要消灭的场景。
   *   反过来写成 `left < 3` 又会让「未知」也去续，对着一个可能刚登录的账号白刷一次密码登录。
   */
  static shouldRenew(): boolean {
    if (DataStore.getLoginMode() === 'legacy') {
      return false;
    }
    // 升级兼容：旧版本设备有票但没有记账 → 先按「现在」补记，否则永远判「未知」不续期。
    // 真机日志（平板 2.10.42）就是这个症状：整轮冷启动一条续期日志都没有。
    if (CasApi.backfillTgcBookkeeping()) {
      LogStore.log('登录', '续期', '补记账', '旧版本无 CASTGC 写入时刻，已按当前时刻起算');
    }
    const left: number = CasApi.tgcDaysLeft();
    if (left < 0 && left !== UNKNOWN_LEFT_DAYS) {
      // 已过期：本地票换不到 ST，必须重登一次（有指纹时才有意义，body 里再判）
      return true;
    }
    if (left === UNKNOWN_LEFT_DAYS) {
      return false;
    }
    return left < RENEW_THRESHOLD_DAYS;
  }

  /** 剩余天数（日志/UI 诊断用；-1 = 未知） */
  static daysLeft(): number {
    return CasApi.tgcDaysLeft();
  }

  /** 剩余天数的可读文案（日志用）：-1=未知，其它负数=已过期 */
  static daysText(): string {
    const left: number = CasApi.tgcDaysLeft();
    if (left === UNKNOWN_LEFT_DAYS) {
      return '未知';
    }
    if (left < 0) {
      return '已过期';
    }
    return `${left.toFixed(1)}天`;
  }

  /**
   * 尝试续期。调用方**不需要**先判断 —— 内部自查 shouldRenew / 节流 / 锁。
   *
   * @returns true = 真的换了新票；false = 不需要 / 被挡 / 失败（三种都对调用方等价）
   */
  static renew(reason: string): Promise<boolean> {
    if (CastgcKeeper.inflight !== null) {
      return CastgcKeeper.inflight;
    }
    if (!CastgcKeeper.shouldRenew()) {
      // 静默返回是**故意**的（不该续期是常态，一天冷启动几十次不该刷屏），
      // 但完全不留痕会让排查卡死：2026-11-25 平板实测就是"整轮一条续期日志都没有"，
      // 无法区分「票还新鲜」与「判据永远为假」。这里补一条只含结论的短日志。
      const fpText: string = CasApi.hasFingerprint() ? '有' : '无';
      LogStore.log('登录', '续期', '不需要',
        `${reason}：剩余${CastgcKeeper.daysText()} 指纹=${fpText}`);
      return Promise.resolve(false);
    }
    const last: number = Number.parseInt(DataStore.get(DataStore.KEY_CAS_RENEW_AT), 10);
    if (!isNaN(last) && last > 0 && Date.now() - last < RENEW_GAP_MS) {
      LogStore.log('登录', '续期', '节流',
        `${reason}：${Math.round((Date.now() - last) / 3600000)}h 前刚试过，未满 24h`);
      return Promise.resolve(false);
    }
    // 与预热 / 恢复 / 手动登录共用一把锁：并发敲统一认证是风控触发点
    if (!AuthLock.begin('renew')) {
      LogStore.log('登录', '续期', '跳过', `${reason}：其它登录链路正在占用（${AuthLock.currentOwner}）`);
      return Promise.resolve(false);
    }
    DataStore.put(DataStore.KEY_CAS_RENEW_AT, `${Date.now()}`);
    const left: number = CasApi.tgcDaysLeft();
    const task: Promise<boolean> = CastgcKeeper.body(reason)
      .catch((e: Object): boolean => {
        LogStore.log('登录', '续期', '异常', LogStore.errorOf(e));
        return false;
      })
      .then((ok: boolean): boolean => {
        CastgcKeeper.inflight = null;
        AuthLock.end('renew');
        LogStore.log('登录', '续期', ok ? '成功' : '失败',
          ok ? `${reason}：剩余${left.toFixed(1)}天 → 已换新票` : `${reason}：剩余${left.toFixed(1)}天，保持旧票`);
        return ok;
      });
    CastgcKeeper.inflight = task;
    return task;
  }

  /**
   * 续期实际动作：走一次完整的统一认证密码登录，只取 CASTGC。
   *
   * 关键点：**必须带指纹**。没有指纹时密码登录会被判新设备，302 回
   * `reAuthLoginView.do?isMultifactor=true`，只发半张不可换票的 TGT ——
   * 也就是"看起来成功了，实际换不到 ST"。回放逻辑在
   * `CasApi.casLoginInSession` 之上的 `restoreAuthCookies` 里，此处只需确保
   * `KEY_CAS_AUTH_COOKIES` 里有指纹（由 CasApi.persistAuthCookies 保证）。
   */
  private static async body(reason: string): Promise<boolean> {
    const acct: string = SecureCred.accountSync();
    const pwd: string = SecureCred.pwdSync();
    if (acct.length === 0 || pwd.length === 0) {
      LogStore.log('登录', '续期', '无法继续', '本机没有保存的账号密码');
      return false;
    }
    const hasFp: boolean = CasApi.hasFingerprint();
    if (!hasFp) {
      // 没有指纹 → 密码登录必被弹 MFA → 半张票，换了等于白换，还多刷一次登录
      // 记一条日志让排查者知道"为什么没自动续期"，而不是看到"续期失败"去查网络
      LogStore.log('登录', '续期', '跳过', '缺少设备受信指纹：密码登录会被判新设备并触发 MFA');
      return false;
    }
    const guard: Promise<boolean> = new Promise<boolean>((resolve: (v: boolean) => void) => {
      setTimeout(() => {
        resolve(false);
      }, RENEW_BUDGET_MS);
    });
    const work: Promise<boolean> = CasApi.renewCastgc(acct, pwd);
    return await Promise.race([work, guard]);
  }
}