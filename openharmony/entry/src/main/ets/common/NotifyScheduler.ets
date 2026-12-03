/**
 * 提醒编排（统一入口）
 *
 * 所有会改变"该提醒什么"的事件都走这里：
 *  - 应用进入前台 / 后台
 *  - 后台任务唤醒
   *  - 用户改设置（开关、提前分钟、收起延迟）
   *  - 课表同步成功、作息变更
   *
   * 幂等设计：重复调用不会产生重复提醒（ReminderGateway 内部对账），
   * 但仍有 60s 节流，避免"前台反复切换"造成频繁的系统调用。
   */
  import { workScheduler } from '@kit.BackgroundTasksKit';
  import { BusinessError } from '@kit.BasicServicesKit';
  import { LogStore } from './LogStore';
  import { BUNDLE_NAME } from './AppIdentity';
  import { DataStore } from './DataStore';
  import { NotifySettings } from './NotifySettings';
  import { CoursePlan } from './CoursePlan';
import { ReminderGateway, SyncResult } from './ReminderGateway';
  import { CalendarReminder, CalendarSyncResult } from './CalendarReminder';
  import { LiveViewGateway } from './LiveViewGateway';
  import { JwApi } from '../api/JwApi';
  import { AppState } from './AppState';
  import { ScheduleConfig } from './ScheduleConfig';
  import { DateUtil } from './DateUtil';
  import { TermBase } from './TermBase';
import { Occurrence } from '../model/NotifyModels';
import { CourseItem, ExamItem, TermInfo } from '../model/Models';

/** 后台任务 workId（固定，便于 stopWork） */
const WORK_ID: number = 20261021;
/**
 * 重复周期：60 分钟（系统实际调度会更晚，这里只是"最小间隔"）。
 *
 * 从 30 分钟放宽到 60：后台一轮要跑会话恢复（最多 32s）+ 成绩 + 公告，
 * 半小时一次对"等成绩公布"这个场景已经完全够用，而实测系统唤醒本身就滞后，
 * 30 分钟设置下真实间隔常在 40~50 分钟 —— 拉长到 60 并不会明显推迟推送，
 * 却能实打实少一半唤醒与耗电。
 */
const REPEAT_MS: number = 60 * 60 * 1000;
/**
 * 已注册的周期（毫秒字符串）。
 *
 * 为什么必须记下来：`repeatCycleTime` 只在 startWork 那一刻生效，
 * 系统不会因为代码里改了常量就更新已存在的那条任务（而且再调 startWork 只会抛
 * 9700005「任务已存在」）。所以改周期必须**先 stopWork 再 startWork**，
 * 否则升级完的用户仍旧按旧周期跑，看代码还以为改生效了。
 */
const KEY_REGISTERED_CYCLE: string = 'bg_work_cycle';
/** 重排节流 */
const THROTTLE_MS: number = 60 * 1000;
/** startWork 重复注册的错误码（任务已存在，属正常） */
const ERR_ALREADY_ADDED: number = 9700005;

/**
 * 重排结果（供设置页显示真实条数与失败原因）
 *
 * ⚠ 必须声明在 class **外面**：ArkTS 不允许 `export interface` 出现在 class 体内，
 *   否则该 class 会被当成 namespace 使用而报 "only refers to a type"。
 */
export interface RescheduleResult {
  /** 本次是否真的执行了对账（被节流/总开关关闭时为 false） */
  ran: boolean;
  /** 计划是否算得出来（数据未就绪为 false） */
  planReady: boolean;
  /** 窗口内还没结束的课数（不是"要排几条"—— 只排下一条，见 ReminderGateway.KEEP） */
  planned: number;
  /** 新发布 */
  published: number;
  /**
   * 因"提醒时刻已过"未排的节数。
   *
   * ⚠ 必须有这个字段：`published === 0 && total === 0` 有两种完全不同的解释——
   *   「今天的课都上完了，正常跳过」与「系统不接受排程，真排不上」。
   *   少了它，界面只能一律报后者，用户在晚上打开设置页就被吓一跳。
   */
  skipped: number;
  /** 系统内实际存在的本模块提醒条数（-1 = 未知） */
  total: number;
  /** 总开关关闭 */
  masterOff: boolean;
  /** 读不到已发布列表 */
  unreadable: boolean;
  /** 撞到系统上限 */
  limitHit: boolean;
  /** 发布失败条数 */
  failed: number;
  /** 最近一条失败的系统错误码（0 = 无失败；1700001 通知被关，1700002 超限） */
  lastErrCode: number;
  /**
   * 系统里属于本应用的提醒**总数**（不按 groupId 过滤；-1 = 读取失败）。
   *
   * 与 `total` 并列才有诊断价值：真机上出现过 `total=0` 却抛 1700002，
   * 说明配额被「读不出 groupId 的旧提醒」占着，此时 `all` 会明显大于 `total`。
   */
  totalAll: number;
  /** 课前提醒开关关闭 */
  classOff: boolean;
  /**
   * 下一条提醒的触发时间文案（'' = 没有可排的课）。
   *
   * 只留 1 条之后，界面必须能一眼核对"排的是哪一条"——
   * 光说「已排程 1 条」既不能确认排对了，出错时也无从发现。
   */
  nextText: string;
  /** 下一条提醒的触发时刻（epoch 毫秒；0 = 没有可排的课），供"响过即补排"判断 */
  nextAt: number;
  /** 窗口内可排的节数（可能大于上限，超出的如实报"排不上"；见 ReminderGateway.wanted） */
  wanted: number;
  /**
   * 本轮实际生效的提醒通道：'proxy'（系统代理提醒）/ 'calendar'（系统日历）。
   *
   * 界面必须知道走的是哪条：同样是"已排程 8 条"，一条是"系统到点弹代理提醒"，
   * 另一条是"课程已写进你的系统日历"，用户对这两件事的预期完全不同
   * （后者会真的出现在日历应用里，需要能一眼看出并知道怎么去掉）。
   */
  channel: string;
  /** 日历通道缺权限（调用方引导用户去授权；代理通道恒 false） */
  needCalAuth: boolean;
}

export class NotifyScheduler {
  private static lastRunAt: number = 0;
  private static running: boolean = false;
  /** 重入时挂起的请求（跑完当前轮后补跑一次，不丢弃） */
  private static pending: string = '';
  /** 这些原因不受 60s 节流限制（用户改设置/学期就绪/手动） */
  private static readonly FORCE: string[] = ['settings', 'term-ready', 'manual', 'retry', 'roll'];
  private static foreground: boolean = false;
  /** 前台心跳（每分钟检查一次实况窗窗口） */
  private static tickTimer: number = -1;
  /** "数据未就绪"时的补排次数与定时器（冷启动早期课表/学期还没进内存） */
  private static retryCount: number = 0;
  private static retryTimer: number = -1;
  /**
   * 当前系统里那一条提醒的触发时刻（epoch 毫秒；0 = 没有）。
   * 只用于 tick 里的整数比较 —— 每分钟去读一次系统列表会白打一次 IPC。
   */
  private static lastNextAt: number = 0;

  /** 前台/后台切换（EntryAbility 调用） */
  static markForeground(on: boolean): void {
    NotifyScheduler.foreground = on;
    if (on) {
      NotifyScheduler.startTick();
    } else {
      NotifyScheduler.stopTick();
      // 进后台前做一次状态收敛（实况窗该建就建、该停就停）
      NotifyScheduler.onTick().catch(() => {
      });
    }
  }

  private static startTick(): void {
    if (NotifyScheduler.tickTimer > 0) {
      return;
    }
    NotifyScheduler.tickTimer = setInterval(() => {
      NotifyScheduler.onTick().catch(() => {
      });
    }, 60 * 1000);
  }

  private static stopTick(): void {
    if (NotifyScheduler.tickTimer > 0) {
      clearInterval(NotifyScheduler.tickTimer);
      NotifyScheduler.tickTimer = -1;
    }
  }

  /** 每分钟 tick：驱动实况窗状态机；顺手把"已响过的提醒"清掉补排 */
  static async onTick(): Promise<void> {
    await LiveViewGateway.runPendingStop();
    // ① 已响过的那条要从系统里清掉，并把窗口内剩下的课补排上。
    //    不清的话 revoked 统计会一直含它，且"已排程 N 条"里混着过期条目；
    //    不补排则一旦应用长时间不开，排在后面的课响完就再也不会有人接手。
    await NotifyScheduler.rollIfFired();
    // ② 实况窗关闭时后面的链路无需运行（每分钟省掉一次课表展开）
    if (!NotifySettings.master() || !NotifySettings.liveView()) {
      return;
    }
    // tick 只关心"今天这一节"，用 1 天窗口（提醒侧用的是 PLAN_DAYS 的完整窗口）
    const list: Occurrence[] | null = NotifyScheduler.buildPlan(1);
    if (list === null) {
      return; // 未就绪：不改动现有实况窗
    }
    await LiveViewGateway.syncForNow(list, NotifyScheduler.buildExamList(), new Date());
  }

  /**
   * 最近一条提醒已过点 → 重排一次（把过期的撤掉、把后面的补上）。
   *
   * 为什么不能省：提醒是"排满两周"的，但用户可能整周不开应用。
   * 排在最前面的那些响完就过期了，若没人补排，窗口尾部会逐渐变空。
   * 判据用内存里的 `lastNextAt`，每分钟只做一次整数比较，只有真过点才打 IPC。
   */
  private static async rollIfFired(): Promise<void> {
    if (!NotifySettings.master() || !NotifySettings.classReminder()) {
      return;
    }
    // 日历通道是"窗口内的课一次全写进日历"，不存在"响过就没了"的问题
    // ⇒ 不需要滚动补排，也就省掉这每分钟一次的 IPC
    if (NotifySettings.effectiveChannel() === NotifySettings.CH_CALENDAR) {
      return;
    }
    if (NotifyScheduler.lastNextAt <= 0) {
      return; // 当前没有待响的提醒：无课，或数据未就绪（下一轮重排会重新填）
    }
    // 留 60s 余量：系统触发提醒本身有几秒抖动，别在 07:29:59 就把它撤掉
    if (Date.now() < NotifyScheduler.lastNextAt + 60 * 1000) {
      return;
    }
    const r: RescheduleResult = await NotifyScheduler.rescheduleAll('roll');
    if (r.ran) {
      LogStore.log('提醒', '滚动', r.nextAt > 0 ? '已补排' : '窗口内已无课',
        r.nextText.length > 0 ? r.nextText : '—');
    }
  }

  /**
   * 计划算不出来时补排（最多 3 次，6s / 15s / 30s）。
   * 只在"数据未就绪"时触发，成功一次就清零计数。
   */
  private static scheduleRetry(reason: string): void {
    if (NotifyScheduler.retryTimer > 0 || NotifyScheduler.retryCount >= 3) {
      return;
    }
    const delays: number[] = [6000, 15000, 30000];
    const delay: number = delays[NotifyScheduler.retryCount];
    NotifyScheduler.retryCount++;
    LogStore.log('提醒', '补排', '已安排', `${delay / 1000}s 后重试（原因 ${reason}）`);
    NotifyScheduler.retryTimer = setTimeout(() => {
      NotifyScheduler.retryTimer = -1;
      NotifyScheduler.rescheduleAll('retry').catch(() => {
      });
    }, delay);
  }

  /** 挂起：停心跳、清状态（退出登录/清缓存时调用，防止实况窗与提醒"复活"） */
  static suspend(reason: string): void {
    NotifyScheduler.stopTick();
    if (NotifyScheduler.retryTimer > 0) {
      clearTimeout(NotifyScheduler.retryTimer);
      NotifyScheduler.retryTimer = -1;
    }
    NotifyScheduler.retryCount = 0;
    NotifyScheduler.foreground = false;
    NotifyScheduler.running = false;
    NotifyScheduler.pending = '';
    NotifyScheduler.lastRunAt = 0;
    LogStore.log('提醒', '挂起', '完成', reason);
  }

  /**
   * 重排全部（提醒 + 实况窗 + 后台任务）。幂等、带节流。
   *
   * @returns 对账结果。**必须返回真实结果**：旧实现返回 void，
   *   设置页只能「等一会儿再读一次」，在异步发布完成前就读 ⇒ 永远显示 0 条。
   */
  static async rescheduleAll(reason: string): Promise<RescheduleResult> {
    const res: RescheduleResult = {
      ran: false, planReady: false, planned: 0, published: 0, skipped: 0, total: -1,
      masterOff: false, unreadable: false, limitHit: false, failed: 0, lastErrCode: 0, totalAll: -1,
      classOff: false, nextText: '', nextAt: 0, wanted: 0, channel: '', needCalAuth: false
    };
    if (NotifyScheduler.running) {
      NotifyScheduler.pending = reason; // 不丢弃：当前轮结束后补跑
      return res;
    }
    const now: number = Date.now();
    if (now - NotifyScheduler.lastRunAt < THROTTLE_MS && NotifyScheduler.FORCE.indexOf(reason) < 0) {
      // 被节流：这时候返回"未执行"，让调用方知道不能拿 0 当真
      return res;
    }
    NotifyScheduler.running = true;
    NotifyScheduler.lastRunAt = now;
    res.ran = true;
    try {
      if (!NotifySettings.master()) {
        await ReminderGateway.cancelAllOurs();
        await CalendarReminder.cancelAll();
        await LiveViewGateway.stopAll();
        // ⚠ 总开关关闭**不等于**要摘掉后台任务：任务现在承载两件事 ——
        //   「拉数据发通知」（跟随通知总开关）与「保持登录态」（独立开关 autoRenew）。
        //   无条件 cancel 会让关推送的用户永久失去续期（本次要修的缺陷）。
        if (NotifySettings.autoRenew()) {
          await NotifyScheduler.ensureBackgroundWork();
        } else {
          await NotifyScheduler.cancelBackgroundWork();
        }
        res.masterOff = true;
        // ⚠ 必须给出真实值，不能留 -1：撤销后系统里通常就是 0 条。
        //   留 -1 会让设置页走"未知（读取失败）"分支，用户关掉总开关后仍看到旧的 N 条，
        //   还被标成红色失败态 —— 明明是正常关闭，却像坏了。
        //   这里真读一次而不是写死 0：撤销可能部分失败，写死等于撒谎。
        try {
          res.total = await ReminderGateway.count();
        } catch (e) {
          res.total = 0;
        }
        LogStore.log('提醒', '重排', '跳过（总开关关闭）', reason);
        return res;
      }
      // 先算计划，但"关闭"分支不依赖计划：数据未就绪时关开关也必须立即撤销，
      // 否则用户关掉课前提醒后旧提醒还在（曾表现为"点了没反应"）
      const list: Occurrence[] | null = NotifyScheduler.buildPlan();
      res.planReady = list !== null;
      // ⚠ 这里的 planned 是"窗口内总节数"，只作兜底；sync 之后会被覆盖成
      //   "还没结束的节数"（见 ReminderGateway.sync）。界面用后者才有意义 ——
      //   否则晚上打开会一直显示"有 N 节待提醒"，而它们其实都上完了。
      res.planned = list === null ? 0 : list.length;
      if (list === null) {
        // 冷启动时 Index 还没把 profile/学期/课表放进内存，本轮算不出计划。
        // 之前直接跳过后就不再重试，导致"打开应用但一条提醒都没排上"（19:51 日志）。
        NotifyScheduler.scheduleRetry(reason);
      } else {
        NotifyScheduler.retryCount = 0;
      }
      if (NotifySettings.classReminder()) {
        if (list === null) {
          LogStore.log('提醒', '重排', '跳过提醒（数据未就绪）', reason);
          // 数据未就绪时也读一次当前条数：界面至少能显示"系统里还剩几条"，而不是 0
          res.total = await ReminderGateway.count();
          res.channel = NotifySettings.effectiveChannel();
        } else {
          await NotifyScheduler.syncReminders(list, res);
        }
      } else {
        await ReminderGateway.cancelAllOurs();
        await CalendarReminder.cancelAll();
        res.classOff = true;
        res.total = 0;
        res.channel = NotifySettings.effectiveChannel();
      }
      if (NotifySettings.liveView()) {
        if (list !== null) {
          await LiveViewGateway.syncForNow(list, NotifyScheduler.buildExamList(), new Date());
        }
      } else {
        LiveViewGateway.markPendingStop();
        await LiveViewGateway.stopAll();
      }
      if (NotifySettings.bgRefresh() || NotifySettings.autoRenew()) {
        await NotifyScheduler.ensureBackgroundWork();
      } else {
        await NotifyScheduler.cancelBackgroundWork();
      }
      // ⚠ 模板字符串里不能再嵌三元（报 "':' expected"，本项目实测踩过）：先算成变量
      const chText: string = res.channel === NotifySettings.CH_CALENDAR ? '日历' : '代理';
      LogStore.log('提醒', '重排', '完成',
        `${reason} 通道${chText} `
          + `待提醒${res.planned} 下一条${res.nextText.length > 0 ? res.nextText : '无'} `
          + `新增${res.published} 跳过${res.skipped} 实存${res.total}条`);
      return res;
    } catch (e) {
      LogStore.log('提醒', '重排', '失败', LogStore.errorOf(e as Object));
      return res;
    } finally {
      NotifyScheduler.running = false;
      const next: string = NotifyScheduler.pending;
      NotifyScheduler.pending = '';
      if (next.length > 0) {
        // 延后一拍，避免在 finally 里同步递归
        setTimeout(() => {
          NotifyScheduler.rescheduleAll(next).catch(() => {
          });
        }, 0);
      }
    }
  }

  /**
   * 把计划写进"当前生效的通道"。
   *
   * 通道选择见 `NotifySettings.effectiveChannel()`：代理提醒（系统托管，体验最好）
   * 优先；被管控时自动降级到系统日历，并把结论记下来，后续不再做注定失败的尝试。
   */
  private static async syncReminders(list: Occurrence[], res: RescheduleResult): Promise<void> {
    if (NotifySettings.effectiveChannel() === NotifySettings.CH_CALENDAR) {
      await NotifyScheduler.syncByCalendar(list, res);
      return;
    }
    const r: SyncResult = await ReminderGateway.sync(list);
    // 代理提醒被管控的判定：系统里**0 条**、**一条都没发出去**、却撞了"超限"。
    // 官方文档原文：普通应用没有代理提醒权益时，数量上限被视为 0。
    // 这不是"名额被历史提醒占满"，点多少次"重建"都没用 ⇒ 直接换通道。
    const blocked: boolean = r.limitHit && r.published === 0 && r.total === 0;
    if (blocked && NotifySettings.channel() === NotifySettings.CH_AUTO) {
      NotifySettings.setChannelFixed(NotifySettings.CH_CALENDAR);
      LogStore.log('提醒', '通道', '代理提醒被管控，改用系统日历', `err=${r.lastErrCode}`);
      await NotifyScheduler.syncByCalendar(list, res);
      return;
    }
    res.planned = r.planned;
    res.published = r.published;
    res.skipped = r.skipped;
    res.total = r.total;
    res.unreadable = r.unreadable;
    res.limitHit = r.limitHit;
    res.lastErrCode = r.lastErrCode;
    res.nextText = r.nextText;
    res.nextAt = r.nextAt;
    res.wanted = r.wanted;
    res.failed = r.failed;
    res.channel = NotifySettings.CH_PROXY;
    // tick 靠这个数判断"该不该滚到下一条"，必须与系统里那一条同步更新
    NotifyScheduler.lastNextAt = r.nextAt;
    // 撞到上限时才去读"不分组"总数：正常情况这一个 IPC 没必要多打一次
    res.totalAll = r.limitHit ? await ReminderGateway.countAll() : -1;
  }

  /** 日历通道对账（结果字段名不同，在这里统一映射） */
  private static async syncByCalendar(list: Occurrence[], res: RescheduleResult): Promise<void> {
    // 两条通道不能同时生效，否则同一节课会响两次
    await ReminderGateway.cancelAllOurs();
    const r: CalendarSyncResult = await CalendarReminder.sync(list);
    res.planned = r.planned;
    res.published = r.published;
    res.skipped = r.skipped;
    res.total = r.total;
    res.unreadable = r.unavailable && !r.needAuth;
    res.limitHit = false;
    res.lastErrCode = r.lastErrCode;
    res.nextText = r.nextText;
    res.nextAt = r.nextAt;
    res.wanted = r.wanted;
    res.failed = r.failed;
    res.needCalAuth = r.needAuth;
    res.channel = NotifySettings.CH_CALENDAR;
    NotifyScheduler.lastNextAt = r.nextAt;
  }

  /**
   * 生成未来的上课计划（按时间升序的完整列表）。
   *
   * ⚠ 这里返回的是**整段窗口**，不是"要排几条"：
   *   `ReminderGateway.sync()` 只会从中挑出下一条发布，其余用于判断"还有没有课"。
   *   窗口固定 14 天（`NotifySettings.PLAN_DAYS`），必须够长才能跨过国庆/寒假这类空档，
   *   否则空档期里算不出下一条课，会把提醒全撤销掉。
   *
   * 假期/学期外返回空数组（进而撤销全部提醒，避免假期乱弹）。
   */
  static buildPlan(daysOverride: number = 0): Occurrence[] | null {
    try {
      // 未登录（退出登录后 tick 仍在跑）不再生成计划，避免旧账号提醒"复活"
      if (AppState.profile === null || AppState.profile === undefined) {
        return null;
      }
      const term: TermInfo | null = NotifyScheduler.resolveTerm();
      if (term === null) {
        return null; // 数据未就绪：调用方必须跳过，不能按空计划撤销已有提醒
      }
      const week: number = DateUtil.weekOfTerm(term, new Date());
      if (week < 1 || week > term.totalWeeks) {
        return []; // 假期/学期外：确实应该清空
      }
      // 走 JwApi 内存层：tick 每分钟调用，不能每次都 JSON.parse 上百条课表
      const courses: CourseItem[] = JwApi.loadCachedCourses();
      if (courses.length === 0) {
        return null; // 课表未缓存：同样视为未就绪
      }
      const cfg: ScheduleConfig = ScheduleConfig.load();
      const lead: number = NotifySettings.leadMinutes();
      const days: number = daysOverride > 0 ? daysOverride : NotifySettings.PLAN_DAYS;
      return CoursePlan.expand(courses, term, cfg, new Date(), days, lead);
    } catch (e) {
      LogStore.log('提醒', '生成计划', '失败', LogStore.errorOf(e as Object));
      return null;
    }
  }

  /**
   * 取当前学期的考试列表（实况窗用）。
   *
   * 与 `buildPlan()` 的区别：这里**从不返回 null**。考试是可有可无的附加场景，
   * 拿不到就当「今天没考试」，不能因为考试缓存缺失把已经建好的课程卡也一起判成"未就绪"。
   * 时间解析交给 `LiveViewPlan.parseTimeRange()`，解析不出来的单条在那边被跳过。
   */
  static buildExamList(): ExamItem[] {
    try {
      if (AppState.profile === null || AppState.profile === undefined) {
        return [];
      }
      const term: TermInfo | null = NotifyScheduler.resolveTerm();
      if (term === null) {
        return [];
      }
      return JwApi.loadCachedExams(term.id);
    } catch (e) {
      LogStore.log('提醒', '读取考试', '失败', LogStore.errorOf(e as Object));
      return [];
    }
  }

  /**
   * 解析当前学期：进程内 AppState 优先，缺失时从 DataStore 恢复。
   * 后台扩展进程与冷启动早期 AppState.term 可能未初始化（Index 才设），
   * 若不兜底会算出空计划，把已有提醒全撤销。
   */
  private static resolveTerm(): TermInfo | null {
    try {
      const now: Date = new Date();
      const cands: TermInfo[] = [];
      // ① 已显式设置的学期（JwApi.setTerm 内置标记；默认值不算）
      if (AppState.termExplicit && AppState.term !== null && AppState.term !== undefined) {
        cands.push(AppState.term);
      }
      // ② 持久化的上次选择
      const termId: string = DataStore.get(DataStore.KEY_DS_TERM);
      if (termId.length > 0) {
        const terms: TermInfo[] = JwApi.buildLocalTerms();
        for (const t of terms) {
          if (t.id === termId) {
            cands.push(JwApi.applyCustomStart(t));
            break;
          }
        }
      }
      // ③ 按当前日期推算（1~8 月为第二学期）+ ④ 寒假仍在第一学期
      cands.push(TermBase.currentTerm());
      cands.push(DateUtil.buildPrevFirstTerm(now));
      // 取"今天确实落在该学期周次内"的第一个候选
      for (const t of cands) {
        const w: number = DateUtil.weekOfTerm(t, now);
        if (w >= 1 && w <= t.totalWeeks) {
          return t;
        }
      }
      // 全部越界 = 真假期：返回当前推算学期，交给 buildPlan 返回 []（此时确实该清空）
      return TermBase.currentTerm();
    } catch (e) {
      LogStore.log('提醒', '解析学期', '失败', LogStore.errorOf(e as Object));
      return null;
    }
  }

  /** 是否已确认注册过后台任务（避免每次重排都去调一次 startWork，日志被 9700005 刷屏） */
  private static bgRegistered: boolean = false;

  /** 确保后台延迟任务已注册（持久化，重启后仍在） */
  static async ensureBackgroundWork(): Promise<void> {
    if (NotifyScheduler.bgRegistered) {
      return;
    }
    try {
      // 周期变了（升级后常量改动）→ 先摘掉旧任务再重注册，否则新周期不会生效
      NotifyScheduler.rescheduleIfCycleChanged();
      const info: workScheduler.WorkInfo = {
        workId: WORK_ID,
        bundleName: BUNDLE_NAME,
        abilityName: 'BackgroundWorkAbility',
        isPersisted: true,
        networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY,
        repeatCycleTime: REPEAT_MS,
        isRepeat: true,
        batteryLevel: 20
      };
      workScheduler.startWork(info);
      NotifyScheduler.bgRegistered = true;
      DataStore.put(KEY_REGISTERED_CYCLE, `${REPEAT_MS}`);
      LogStore.log('后台', '注册任务', '成功', `workId=${WORK_ID} 周期${REPEAT_MS / 60000}分`);
    } catch (e) {
      // code 可能是字符串（'9700005'），严格 === 数字会判不中，统一转数值
      const code: number = Number((e as BusinessError).code ?? 0);
      if (code === ERR_ALREADY_ADDED) {
        NotifyScheduler.bgRegistered = true;
        // ⚠ 这里**不能**记周期：能走到这个分支说明 rescheduleIfCycleChanged 的
        // stopWork 没成功（否则不会"已存在"），内存里的周期仍是旧的。
        // 记成新周期会导致下次启动认为"周期已一致"、再也不会重排 → 永远跑旧周期。
        // 9700005 = 任务已存在。startWork 是幂等的，重复调用必然抛这个，
        // 之前记成"失败"会误导排查（2026-10-23 日志里就出现过）
        LogStore.log('后台', '注册任务', '已存在', `workId=${WORK_ID}`);
      } else {
        LogStore.log('后台', '注册任务', '失败', `${code} ${LogStore.errorOf(e as Object)}`);
      }
    }
  }

  /**
   * 周期常量变了就摘掉旧任务（下一次 startWork 会按新周期重建）。
   * 只做 stopWork，不在这里 startWork —— 调用方紧接着就会注册。
   */
  private static rescheduleIfCycleChanged(): void {
    const prev: string = DataStore.get(KEY_REGISTERED_CYCLE);
    const want: string = `${REPEAT_MS}`;
    if (prev.length === 0 || prev === want) {
      return;
    }
    try {
      workScheduler.stopWork({
        workId: WORK_ID,
        bundleName: BUNDLE_NAME,
        abilityName: 'BackgroundWorkAbility'
      }, true);
      NotifyScheduler.bgRegistered = false;
      LogStore.log('后台', '重排任务', '周期变更',
        `${Number(prev) / 60000}分 → ${REPEAT_MS / 60000}分`);
    } catch (e) {
      // 未注册时 stopWork 会失败，属正常，继续走 startWork
    }
  }

  /** 取消后台任务 */
  static async cancelBackgroundWork(): Promise<void> {
    try {
      workScheduler.stopWork({
        workId: WORK_ID,
        bundleName: BUNDLE_NAME,
        abilityName: 'BackgroundWorkAbility'
      }, true);
      LogStore.log('后台', '取消任务', '成功', `workId=${WORK_ID}`);
    } catch (e) {
      // 未注册时忽略
    }
    NotifyScheduler.bgRegistered = false;
  }
}
