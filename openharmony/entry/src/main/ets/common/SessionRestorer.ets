/**
 * 无 UI 进程下的会话恢复（供 WorkScheduler 后台任务使用）
 *
 * ⚠ 2026-11-04 起**不再自己实现恢复链**，全部委托给 `SessionWarmup`。
 *  改前这里是一份"Index 的复刻"（注释也这么写），三份副本已经开始分叉：
 *  Index 那份 CASTGC 失败后不回退账号密码，这份会回退 —— 同一台手机，
 *  前台和后台对"能不能自动登录"给出不同答案。现在只有 SessionWarmup 一处实现。
 *
 *  与前台的区别只剩"要不要动 UI 状态"：这里只取 `ok`，绝不置 `sessionExpired`，
 *  因为后台进程没有界面，改了只会污染下次前台的显示。
 */
import { LogStore } from './LogStore';
import { JwApi } from '../api/JwApi';
import { TermBase } from './TermBase';
import { TermInfo } from '../model/Models';
import { DataStore } from './DataStore';
import { SessionWarmup, WarmupResult } from './SessionWarmup';

export class SessionRestorer {
  /** 恢复学期（与 Index 相同的选择顺序：用户上次选择 → 当前日期推算） */
  static restoreTerm(): void {
    try {
      const termId: string = DataStore.get(DataStore.KEY_DS_TERM);
      const terms: TermInfo[] = JwApi.buildLocalTerms();
      let picked: TermInfo | null = null;
      for (const t of terms) {
        if (t.id === termId) {
          picked = t;
          break;
        }
      }
      JwApi.setTerm(picked !== null ? picked : TermBase.currentTerm());
    } catch (e) {
      LogStore.log('后台', '恢复学期', '失败', LogStore.errorOf(e as Object));
    }
  }

  /** 恢复会话；返回是否可用。总共不超过 timeoutMs */
  static async restoreSession(timeoutMs: number = 45000): Promise<boolean> {
    try {
      const fallback: WarmupResult = { ok: false, source: 'timeout' } as WarmupResult;
      const r: WarmupResult = await SessionWarmup.withTimeout<WarmupResult>(
        SessionWarmup.start(), timeoutMs, fallback);
      LogStore.log('后台', '恢复会话', r.ok ? `成功·${r.source}` : `失败·${r.source}`, '');
      return r.ok;
    } catch (e) {
      LogStore.log('后台', '恢复会话', '异常', LogStore.errorOf(e as Object));
      return false;
    }
  }

  /**
   * 后台**强制**静默重登（跳过"直接复用旧 Cookie"那一档）。
   *
   * 用途：后台刷新中途掉线 —— 此时 `restoreSession` 早就返回过 ok（复用旧 Cookie 不校验），
   * 不能再用它判断"会话到底还行不行"，必须真的去服务端登一次。
   */
  static async relogin(timeoutMs: number = 30000): Promise<boolean> {
    try {
      const ok: boolean = await SessionWarmup.withTimeout<boolean>(
        SessionWarmup.relogin('后台刷新'), timeoutMs, false);
      LogStore.log('后台', '静默重登', ok ? '成功' : '失败', '');
      return ok;
    } catch (e) {
      LogStore.log('后台', '静默重登', '异常', LogStore.errorOf(e as Object));
      return false;
    }
  }

  /** 给 Promise 加超时（后台任务有 2 分钟硬上限，必须能主动放弃） */
  static async withTimeout<T>(p: Promise<T>, ms: number, fallback: T): Promise<T> {
    return SessionWarmup.withTimeout<T>(p, ms, fallback);
  }
}
