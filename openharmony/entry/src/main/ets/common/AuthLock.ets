import { LogStore } from './LogStore';

/**
 * 登录动作的进程内互斥锁（带租约）。
 *
 * ── 为什么必须要有 ────────────────────────────────────────────────────
 *  三条链路都可能去敲统一认证：
 *    1. `SessionWarmup.run()`（启动页预热 / 冷启动 Index）
 *    2. `JwApi.autoRecoverIfNeeded()`（会话过期后的静默恢复 / 回前台补恢复）
 *    3. `LoginView` 用户手动点「登录」
 *  三者原先各有各的单飞（SessionWarmup 的 inflight、JwApi.recovering），**互不相通**。
 *  实测场景：用户回到前台那一刻 autoRecover 正在跑 CASTGC 桥接，用户同时点了登录 →
 *  两个并发 CAS 认证 → 统一认证直接按"异常并发登录"拦下，轻则这轮全失败，
 *  重则账号进风控名单（本项目已经被风控过一次，代价是几天登不进教务）。
 *
 * ── 为什么用"租约"而不是简单布尔 ──────────────────────────────────────
 *  持锁方可能因为异常/进程被挂起而不释放。纯布尔的后果是**永久锁死**，用户只能重装。
 *  租约到期（默认 90s）自动作废，最长卡一个认证周期。
 *
 * 用法：
 * ```ts
 * if (!AuthLock.begin('warmup')) { return; }   // 有人在登录，本轮直接放弃
 * try { ... } finally { AuthLock.end('warmup'); }
 * ```
 */
export class AuthLock {
  /** 当前持锁者（空串 = 无人持锁） */
  private static owner: string = '';
  /** 持锁起始时刻 */
  private static since: number = 0;
  /**
   * 租约时长：90s。
   * 依据：最坏一次自动恢复 = CASTGC 10s + 账号密码 13s + 外层超时 32s，
   * 再加手动登录可能的人机耗时（验证码），90s 足够覆盖，又不会让"崩了没释放"卡太久。
   */
  private static readonly LEASE_MS: number = 90000;

  /** 尝试取锁。同一 owner 重入视为成功（避免自己在嵌套调用里把自己锁住） */
  static begin(owner: string): boolean {
    const now: number = Date.now();
    if (AuthLock.owner.length > 0) {
      if (AuthLock.owner === owner) {
        return true;
      }
      if (now - AuthLock.since < AuthLock.LEASE_MS) {
        LogStore.log('登录', '互斥', '已被占用',
          `持锁方=${AuthLock.owner} 已持续${Math.round((now - AuthLock.since) / 1000)}s，本次(${owner})放弃`);
        return false;
      }
      // 租约过期：上一个持锁方大概率已经异常退出，接管
      LogStore.log('登录', '互斥', '租约过期接管', `${AuthLock.owner} → ${owner}`);
    }
    AuthLock.owner = owner;
    AuthLock.since = now;
    return true;
  }

  /** 释放锁（非持锁方调用无效，防止误释放别人的锁） */
  static end(owner: string): void {
    if (AuthLock.owner !== owner) {
      return;
    }
    AuthLock.owner = '';
    AuthLock.since = 0;
  }

  /** 是否有人正在登录（供 UI 显示"正在恢复会话…"） */
  static get busy(): boolean {
    if (AuthLock.owner.length === 0) {
      return false;
    }
    if (Date.now() - AuthLock.since >= AuthLock.LEASE_MS) {
      return false;
    }
    return true;
  }

  /** 当前持锁方（日志/诊断用） */
  static get currentOwner(): string {
    return AuthLock.busy ? AuthLock.owner : '';
  }
}
