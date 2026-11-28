/**
 * 后台刷新（业务体）
 *
 * 与 WorkScheduler 解耦：扩展能力只负责 init + 调用 run() + 立刻返回，
 * 这样同一套逻辑也能被前台（onForeground）复用，且便于单测。
 *
 * 硬约束：WorkSchedulerExtensionAbility.onWorkStart 有 **2 分钟**超时，
 * 因此这里只拉"成绩 + 公告"两类轻数据，每步都有超时预算，总预算 100s。
 */
import { DataStore } from './DataStore';
import { AppState } from './AppState';
import { ExamOverlay } from './ExamOverlay';
import { LogStore } from './LogStore';
import { JwApi } from '../api/JwApi';
import { HttpClient } from '../api/HttpClient';
import { NotifySettings } from './NotifySettings';
import { NotifySnapshot, Snapshot } from './NotifySnapshot';
import { PushNotifier } from './PushNotifier';
import { SessionRestorer } from './SessionRestorer';
import { CastgcKeeper } from './CastgcKeeper';
import { NotifyScheduler } from './NotifyScheduler';
import { NotifyPayload, NotifyLevel, RefreshResult } from '../model/NotifyModels';
import { DateUtil } from './DateUtil';
import { ExamItem, NoticeItem, TermScore } from '../model/Models';
import { I18n, T } from './I18n';
import { FormRefresh } from '../form/FormRefresh';

/** 单步网络预算（压低单步，给后续步骤留时间） */
const STEP_BUDGET_MS: number = 30000;
/** 整体预算：onWorkStart 硬上限 2 分钟，留 30s 余量 */
const TOTAL_BUDGET_MS: number = 90000;

export class BackgroundRefresh {
  /** 连续会话失败计数（进程内，用于"连续 3 次才提示登录过期"） */
  private static sessionFailCount: number = 0;
  /**
   * 取消标志。
   *
   * 系统调 `onWorkStop` 时任务可能正跑到一半（拉数、发通知、重排提醒），而扩展进程
   * 随后就会被回收 —— 不做任何事地继续跑，最坏的结果是在被回收前把一条半成品通知发出去。
   * 置位后各步骤在边界处提前收手，收尾仍走 `finally`（落盘不能省）。
   */
  private static canceled: boolean = false;

  /** 由 onWorkStop 调用：让正在跑的任务尽快结束 */
  static cancel(): void {
    BackgroundRefresh.canceled = true;
    LogStore.log('后台', '任务取消', '收到停止回调', '');
  }

  /**
   * 「保持登录态」段：只重建会话 + 滚动 CASTGC，**不发任何通知、不看推送开关**。
   *
   * 为什么独立成段：改前 `run()` 第一行就是 `!master() || !bgRefresh()` 早退，
   * 于是关掉消息推送的用户后台永不登录 —— 而那批用户恰恰最需要静默保活
   * （他们连通知都不看，更不可能主动开 App 维持会话）。
   * 登录态维护不发通知、不打扰，没有理由被推送开关掐断。
   *
   * @returns 会话是否可用（true 才可以继续拉数据）
   */
  private static async sessionPhase(reason: string): Promise<boolean> {
    if (!NotifySettings.autoRenew()) {
      LogStore.log('后台', '保活', '跳过', '用户关闭了「保持登录状态」');
      return false;
    }
    // 手动登录模式：用户明确要求"每次都要我自己登"，后台不得替他登
    if (DataStore.getLoginMode() === 'legacy') {
      LogStore.log('后台', '保活', '跳过', '当前为手动登录模式');
      return false;
    }
    BackgroundRefresh.canceled = false;
    try {
      SessionRestorer.restoreTerm();
      JwApi.USE_MOCK = false;
      HttpClient.setOfflineMode(false);
      // 预算要给足：SessionWarmup 内部是「CASTGC 10s → 账号密码 13s」两档串行兜底，
      // 最坏 23s。给 25s 会在两档都慢时被截断，于是"CASTGC 刚失败、账号密码正要成功"
      // 也被判成会话失败。32s 覆盖 23s + 网络抖动。
      const ok: boolean = await SessionRestorer.restoreSession(32000);
      if (ok) {
        // 会话刚被证明可用 ⇒ 归还自动恢复预算，否则一整天累积两次偶发失败后
        // 后台就再也不自动登录了（与前台 resetRecoverBudget 同一语义）
        JwApi.resetRecoverBudget();
      }
      if (BackgroundRefresh.canceled) {
        LogStore.log('后台', '保活', '已取消', reason);
      }
      // CASTGC 续期：内部自查「剩余 <3 天」+ 24h 节流 + AuthLock，重复调用无副作用
      await CastgcKeeper.renew('后台');
      return ok;
    } catch (e) {
      LogStore.log('后台', '保活', '异常', LogStore.errorOf(e as Object));
      return false;
    }
  }

  /**
   * 执行一次后台刷新。
   * @param reason 触发来源（bg-work / foreground / manual），仅用于日志
   */
  static async run(reason: string): Promise<RefreshResult> {
    const result: RefreshResult = { ok: false, reason: reason, newScores: 0, newNotices: 0 };
    // ── 先做「保持登录态」段（独立于任何通知开关）──
    const sessionOk: boolean = await BackgroundRefresh.sessionPhase(reason);
    // ── 再做「拉数据发通知」段（尊重通知开关）──
    if (!NotifySettings.master() || !NotifySettings.bgRefresh()) {
      result.reason = sessionOk ? 'session-only' : 'disabled';
      return result;
    }
    const s: Snapshot = NotifySnapshot.load();
    s.lastRunAt = Date.now();
    NotifySnapshot.save(s);

    const t0: number = Date.now();
    try {
      // 会话已在 sessionPhase 里恢复过（同一轮，结果直接复用）。
      // 若 sessionPhase 因「手动登录模式 / 无凭据 / 用户关了保活」返回 false，
      // 就不能再拉一次性数据 —— 那只会拿到登录页 HTML，然后被当"会话失败"刷告警。
      if (!sessionOk) {
        BackgroundRefresh.sessionFailCount++;
        result.reason = 'session';
        BackgroundRefresh.saveError(s, 'session', '0');
        await BackgroundRefresh.maybeAlertSession();
        NotifySnapshot.save(s);
        return result;
      }

      if (Date.now() - t0 > TOTAL_BUDGET_MS) {
        result.reason = 'budget';
        BackgroundRefresh.saveError(s, 'budget', `${Date.now() - t0}`);
        NotifySnapshot.save(s);
        LogStore.log('后台', '刷新', '预算耗尽', `${Date.now() - t0}ms`);
        return result;
      }
      if (BackgroundRefresh.canceled) {
        result.reason = 'canceled';
        LogStore.log('后台', '刷新', '已取消（会话就绪前）', `${Date.now() - t0}ms`);
        return result;
      }
      // null = 本次没拿到（超时/异常），与"确实没有数据"区分开，避免污染基线
      let scores: TermScore[] | null = await BackgroundRefresh.fetchOrNull<TermScore>(JwApi.getTermScores());
      // force = true：后台刷新的产出是「通知快照 + 新消息提醒」，被 TTL 短路成缓存就等于
      // 拿上一轮的旧列表当「刚拉到」写进 NotifySnapshot 基线，从此再也不会有新消息提醒。
      let notices: NoticeItem[] | null =
        await BackgroundRefresh.fetchOrNull<NoticeItem>(JwApi.getNotices(true));

      // ── 中途掉线：静默重登 + 重试一次（2026-11-07）──
      // 上面 `restoreSession` 走的是"复用持久化 Cookie"那一档，**不做任何校验**：
      // Cookie 过期时它照样返回 ok，于是这两轮拉取全在未登录态下打到教务，
      // 各接口内部回退缓存并正常返回 → 本次被记成"会话失败"，30 分钟后的下一轮
      // 又原样重演一遍。用户的体感是「后台推送永远停在几天前」。
      // 这里检测到过期就真的去服务端登一次（CASTGC → 账号密码），成功则重试一轮取数。
      // 重试**只做一次**：登录刚失败还接着重试等于帮教务刷登录次数，是风控触发点。
      if (AppState.sessionExpired) {
        const relogged: boolean = await SessionRestorer.relogin(30000);
        LogStore.log('后台', '刷新', relogged ? '掉线重登成功，重试取数' : '掉线重登失败', reason);
        if (relogged) {
          HttpClient.resetNetworkCache();
          scores = await BackgroundRefresh.fetchOrNull<TermScore>(JwApi.getTermScores());
          notices = await BackgroundRefresh.fetchOrNull<NoticeItem>(JwApi.getNotices(true));
        }
      }

      if (scores === null && notices === null) {
        result.reason = 'timeout';
        BackgroundRefresh.saveError(s, 'timeout', '0');
        NotifySnapshot.save(s);
        return result;
      }
      // 取数已完成、通知还没发：这是最该检查取消的边界 —— 此刻多发一条通知就收不回来了
      if (BackgroundRefresh.canceled) {
        result.reason = 'canceled';
        LogStore.log('后台', '刷新', '已取消（取数后、通知前）', `${Date.now() - t0}ms`);
        return result;
      }
      // ★ 会话中途失效必须在这里抓出来：JwApi 的 getTermScores / getNotices 在会话过期时
      //   会**内部回退缓存并正常返回**，于是 fetchOrNull 拿到的是旧数据而非 null，
      //   一路被当成「刷新成功」→ sessionFailCount 被清零 → 「登录已过期」提醒永远发不出去。
      //   HttpClient 已置 AppState.sessionExpired，这是唯一可靠的判据。
      try {
        if (AppState.sessionExpired) {
          BackgroundRefresh.sessionFailCount++;
          result.reason = 'session';
          BackgroundRefresh.saveError(s, 'session', '0');
          await BackgroundRefresh.maybeAlertSession();
          NotifySnapshot.save(s);
          LogStore.log('后台', '刷新', '会话失效', `连续第${BackgroundRefresh.sessionFailCount}次（数据来自缓存）`);
          return result;
        }
      } catch (e) {
        // ignore
      }
      BackgroundRefresh.sessionFailCount = 0;

      const newScoreFp: string[] = scores !== null ? NotifySnapshot.scoreFpOf(scores) : [];
      const newNoticeFp: string[] = notices !== null ? NotifySnapshot.noticeFpOf(notices) : [];

      // 首次运行：只落基线，绝不推送（防止整学期成绩被当成"新增"）
      if (NotifySnapshot.shouldBaseline(s, newScoreFp, newNoticeFp)) {
        s.initialized = true;
        if (scores !== null) {
          s.scoreFp = newScoreFp;
        }
        if (notices !== null) {
          s.noticeFp = newNoticeFp;
        }
        s.lastOkAt = Date.now();
        s.lastError = '';
        NotifySnapshot.save(s);
        result.ok = true;
        result.reason = 'baseline';
        LogStore.log('后台', '刷新', '基线', `成绩${newScoreFp.length} 公告${newNoticeFp.length}`);
        return result;
      }

      const addS: string[] = scores !== null ? NotifySnapshot.added(s.scoreFp, newScoreFp) : [];
      const addN: string[] = notices !== null ? NotifySnapshot.added(s.noticeFp, newNoticeFp) : [];

      if (addS.length > 0 && NotifySettings.score()) {
        const names: string[] = NotifySnapshot.scoreNames(addS);
        // 明细会原样显示在锁屏上：默认只给门数，正文让用户进应用看（见 NotifySettings.detail）
        const scoreText: string = NotifySettings.detail()
          ? names.join(I18n.listSep()) + (addS.length > names.length ? T(' 等 {0} 项', addS.length) : '')
          : T('打开应用查看具体科目');
        const payload: NotifyPayload = {
          id: PushNotifier.ID_BASE_SCORE,
          group: 'score',
          title: T('有 {0} 门成绩公布了', addS.length),
          text: scoreText,
          open: 'score',
          level: NotifyLevel.NORMAL
        };
        await PushNotifier.push(payload);
        result.newScores = addS.length;
      }
      if (addN.length > 0 && NotifySettings.notice()) {
        const titles: string[] = NotifySnapshot.noticeTitles(addN);
        const noticeText: string = NotifySettings.detail()
          ? titles.join(I18n.listSep()) + (addN.length > titles.length ? T(' 等 {0} 条', addN.length) : '')
          : T('打开应用查看通知详情');
        const payload: NotifyPayload = {
          id: PushNotifier.ID_BASE_NOTICE,
          group: 'notice',
          title: T('教务处有新通知'),
          text: noticeText,
          open: 'notice',
          level: NotifyLevel.NORMAL
        };
        await PushNotifier.push(payload);
        result.newNotices = addN.length;
      }

      // 考试临近（T-7 / T-3 / T-1，每场每档只提醒一次）
      if (NotifySettings.exam()) {
        const examFp: string[] = await BackgroundRefresh.checkExams(s.examFp);
        s.examFp = examFp;
      }

      if (scores !== null) {
        s.scoreFp = newScoreFp;
      }
      if (notices !== null) {
        s.noticeFp = newNoticeFp;
      }
      s.lastOkAt = Date.now();
      s.lastError = '';
      NotifySnapshot.save(s);
      result.ok = true;
      result.reason = reason;
      LogStore.log('后台', '刷新', '成功', `新增成绩${addS.length} 新增公告${addN.length}`);

      // 数据变了 → 桌面卡片同步（后台进程里 FormRefresh 未必有 Context，内部自行 no-op）
      FormRefresh.refreshAll(`bg-${reason}`).catch((_e: Object) => {
      });

      // 续排课前提醒（预算不足或已被喊停则跳过：重排要算全学期，跑一半被回收会留下半套提醒）
      if (Date.now() - t0 < TOTAL_BUDGET_MS && !BackgroundRefresh.canceled) {
        await NotifyScheduler.rescheduleAll(`bg-${reason}`);
      } else {
        LogStore.log('后台', '续排', '跳过（预算耗尽或已取消）', `${Date.now() - t0}ms`);
      }
    } catch (e) {
      result.reason = 'network';
      BackgroundRefresh.saveError(s, 'network', '0');
      LogStore.log('后台', '刷新', '异常', LogStore.errorOf(e as Object));
    } finally {
      // 后台扩展进程随时可能被回收，而 DataStore 的落盘是 120ms 防抖 ——
      // 不主动 flush 的话，这次刚拉到的数据可能还在内存里就随进程一起没了。
      DataStore.flushNow();
    }
    return result;
  }

  /**
   * 考试临近提醒：读考试缓存，找"距今天 7/3/1 天"的考试，合并成一条通知。
   * @param oldFp 已提醒过的指纹（courseName|date|N天）
   * @returns 新的指纹集合（含本次提醒的）
   */
  private static async checkExams(oldFp: string[]): Promise<string[]> {
    try {
      const raw: string = DataStore.loadJSON(DataStore.KEY_EXAMS);
      if (raw.length === 0) {
        return oldFp;
      }
      // 叠加用户覆盖层：用户补录的考试也要按 7/3/1 天提醒，删掉的考试不该再响
      const exams: ExamItem[] = ExamOverlay.applyActive(JSON.parse(raw) as ExamItem[]);
      const now: Date = new Date();
      const today: Date = new Date(now.getFullYear(), now.getMonth(), now.getDate());
      const hitFp: string[] = [];
      const lines: string[] = [];
      for (const e of exams) {
        const d: Date = DateUtil.parse(e.date);
        if (isNaN(d.getTime())) {
          continue;
        }
        const examDay: Date = new Date(d.getFullYear(), d.getMonth(), d.getDate());
        const days: number = Math.round((examDay.getTime() - today.getTime()) / 86400000);
        if (days !== 7 && days !== 3 && days !== 1) {
          continue;
        }
        const fp: string = `${e.courseName}|${e.date}|${days}`;
        if (oldFp.indexOf(fp) >= 0) {
          continue;
        }
        hitFp.push(fp);
        const when: string = days === 1 ? T('明天') : T('{0} 天后', days);
        lines.push(`${when} ${e.courseName}（${e.timeRange}${e.location.length > 0 ? ' · ' + e.location : ''}）`);
      }
      if (lines.length > 0) {
        // 考试提醒原本把「课程名 + 时间段 + 考场」整条写进通知正文，等于在锁屏上报出考场座位
        const examText: string = NotifySettings.detail()
          ? lines.slice(0, 3).join(I18n.listSep()) + (lines.length > 3 ? T(' 等 {0} 场', lines.length) : '')
          : T('有 {0} 场考试临近，打开应用查看', lines.length);
        await PushNotifier.push({
          id: PushNotifier.ID_BASE_EXAM,
          group: 'exam',
          title: T('考试临近提醒'),
          text: examText,
          level: NotifyLevel.URGENT,
          open: 'exam'
        });
        LogStore.log('后台', '考试提醒', '已发送', `${lines.length} 场`);
      }
      // 指纹保留最近 30 天内的，避免无限增长
      const keep: string[] = oldFp.filter((fp: string) => {
        const parts: string[] = fp.split('|');
        const d: Date = parts.length > 1 ? DateUtil.parse(parts[1]) : new Date(0);
        return !isNaN(d.getTime()) && (today.getTime() - d.getTime()) < 30 * 86400000;
      });
      return keep.concat(hitFp);
    } catch (e) {
      LogStore.log('后台', '考试提醒', '失败', LogStore.errorOf(e as Object));
      return oldFp;
    }
  }

  /**
   * 取数并加超时：失败/超时返回 null（区分"没拿到"与"确实为空"）。
   * 内部把 Promise 的 rejection 先转成 null，避免 withTimeout 抱到异常。
   */
  private static async fetchOrNull<T>(p: Promise<T[]>): Promise<T[] | null> {
    try {
      const safe: Promise<T[] | null> = p.then((v: T[]) => v).catch(() => null);
      return await SessionRestorer.withTimeout<T[] | null>(safe, STEP_BUDGET_MS, null);
    } catch (e) {
      return null;
    }
  }

  /**
   * 记录失败原因。
   * 必须改**当前内存快照**再落盘：之前这里重新 load 一份再 save，调用方随后又 save 自己那份旧快照，
   * 会把 lastError 覆盖回旧值（诊断页显示的失败原因因此常年不更新）。
   */
  private static saveError(s: Snapshot, reason: string, code: string): void {
    s.lastError = `${reason}|${code}|${Date.now()}`;
    NotifySnapshot.save(s);
    DataStore.put(DataStore.KEY_NOTIFY_LAST_ERROR, s.lastError);
  }

  /** 连续 3 次会话失败 → 每天最多提示 1 次"登录已过期" */
  private static async maybeAlertSession(): Promise<void> {
    if (BackgroundRefresh.sessionFailCount < 3) {
      return;
    }
    const today: string = BackgroundRefresh.todayKey();
    if (DataStore.get(DataStore.KEY_NOTIFY_SESSION_DATE) === today) {
      return;
    }
    DataStore.put(DataStore.KEY_NOTIFY_SESSION_DATE, today);
    await PushNotifier.push({
      id: PushNotifier.ID_BASE_SESSION,
      group: 'session',
      title: T('登录已过期'),
      text: T('后台同步已暂停，打开应用重新登录即可恢复'),
      level: NotifyLevel.URGENT,
      open: 'home'
    });
    LogStore.log('后台', '会话提示', '已发送', today);
  }

  private static todayKey(): string {
    const d: Date = new Date();
    return `${d.getFullYear()}-${d.getMonth() + 1}-${d.getDate()}`;
  }
}
