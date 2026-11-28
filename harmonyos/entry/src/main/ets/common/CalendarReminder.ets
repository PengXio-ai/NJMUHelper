/**
 * 课前提醒 —— 系统日历通道（可控设备上的**唯一可用**路径）
 *
 * 为什么需要这一层（2026-11-24 定论，别再改回去重踩）：
 *   `reminderAgentManager.publishReminder` 在**手机 / 平板 / PC** 上受"管控"，
 *   官方原文：「因管控限制，普通应用如果没有代理提醒的使用权限，视为这个普通应用
 *   提醒数量上限为 0」⇒ 真机现象就是**本应用 0 条提醒、发布第一条就抛 1700002**。
 *   权益不在 `permissions` / `acls` 里，而在 AGC「开放能力管理 → 代理提醒」申请通过后
 *   重新生成的 Profile 中，审核周期以工作日计 —— 用户在这期间一条提醒都收不到。
 *   官方给的替代路径第一条就是「用日历 Calendar Kit 替代代理提醒」，本文件即该路径。
 *
 * 与代理提醒通道的差异：
 *  - **没有条数配额**（代理提醒 API 26 上限 64 条）⇒ 窗口内所有课都可以写，
 *    不必再截到 KEEP=20，用户"整周不开应用"也不会漏；
 *  - 提醒由**系统日历服务**到点触发，应用进程被杀照样响；
 *  - 代价：事件会出现在系统日历里。为了可整体消除，写入**独立账户**
 *    （displayName「南依助手课表」），关开关即删掉整个账户，不碰用户主日历。
 *
 * 幂等对账（不做"先全删再全建"）：
 *  以**课程开始时刻**为事件的天然主键（同一天同一时刻不可能有两门课）。
 *  读本账户窗口内现有事件 → 多出来的删、缺的补 → 保留的完全不动，
 *  这样重复调用不会让日历里的日程"跳一下"。
 */
import { calendarManager } from '@kit.CalendarKit';
import { abilityAccessCtrl, common, PermissionRequestResult, Permissions } from '@kit.AbilityKit';
import { LogStore } from './LogStore';
import { Occurrence } from '../model/NotifyModels';
import { CoursePlan } from './CoursePlan';
import { DateUtil } from './DateUtil';
import { NotifySettings } from './NotifySettings';
import { T } from './I18n';

/** 日历读写权限（user_grant，首次需在 UI 上下文里弹框申请） */
const CAL_PERMS: Permissions[] = ['ohos.permission.READ_CALENDAR', 'ohos.permission.WRITE_CALENDAR'];

/**
 * 对账结果。
 *
 * ⚠ 必须声明在 class **外面**：ArkTS 不允许 `export interface` 出现在 class 体内，
 *   否则该 class 会被当成 namespace 使用而报 "only refers to a type"。
 */
export interface CalendarSyncResult {
  /** 窗口内**还没结束**的课数 */
  planned: number;
  /** 本次新写入的事件数 */
  published: number;
  /** 提醒时刻已过 / 已结束而未写的节数 */
  skipped: number;
  /** 本次删掉的过期或多余事件数 */
  removed: number;
  /** 对账后本账户内实际事件数（-1 = 读不到） */
  total: number;
  /** 写入失败条数 */
  failed: number;
  /** 最近一条失败的系统错误码（0 = 无失败） */
  lastErrCode: number;
  nextText: string;
  nextAt: number;
  /** 窗口内可排的节数 */
  wanted: number;
  /** 通道不可用（无权限 / 系统不支持 / 建账户失败） */
  unavailable: boolean;
  /** 不可用的原因是"缺日历权限"（调用方据此引导用户授权） */
  needAuth: boolean;
}

export class CalendarReminder {
  /** 独立日历账户名（内部标识，改它会让老账户变成孤儿，不要再动） */
  private static readonly ACCOUNT: string = 'njmuhelper_course';
  /** 账户显示名（系统日历里看到的名字） */
  private static readonly DISPLAY: string = '南依助手课表';
  /** 账户颜色 */
  private static readonly COLOR: string = '#0A66C2';
  /** 一次对账最多写入的事件数（防御：课表数据异常时别把日历写爆） */
  private static readonly MAX_EVENTS: number = 200;
  /**
   * 一次对账最多改写的事件数。
   *
   * 6 太小：**换语言 / 批量换教室**时，几十条事件的标题与描述同时变，
   * 一轮只改 6 条要好几轮后台唤醒才补齐，用户中途看到的是一半旧文案一半新文案。
   * 24 覆盖一学期常规课量（15~25 节），又远小于 MAX_EVENTS，IPC 成本可控。
   */
  private static readonly MAX_UPDATES: number = 24;
  /**
   * 已确认「系统不回填标题/描述」的事件：startMs → 放弃时我们写进去的内容指纹。
   *
   * 防的是这种自伤：某些系统版本 `getEvents` 不回填 `description` / `title`，
   * 每轮对账都把「读回来的空内容」判成"不一致"，一轮重写 24 条 IPC，永远改不完。
   *
   * ⚠ 必须**按事件**降级，不能按"连续轮数"整体降级：
   *   整体降级后只要有一轮没写（因为已降级），收尾逻辑就会把计数清零并重新开启比对，
   *   于是变成"每 3 轮复写一遍"的振荡 —— 永远停不下来，比不降级更耗电。
   *   按事件记则是"哪一节课不动就放弃哪一节"，其余课照常同步内容。
   *
   * 自愈：用户改了这节课的教室/课名/语言 ⇒ 目标指纹与记录值不同 ⇒ 自动恢复该节的内容比对。
   */
  private static noEcho: Map<number, string> = new Map<number, string>();
  /**
   * 上一轮我们实际写进去的内容指纹（新建与改写都记）。
   * 下一轮读回来与它不一致 ⇒ 系统没把内容吃进去 ⇒ 记进 noEcho。
   */
  private static wroteSig: Map<number, string> = new Map<number, string>();
  private static ctx: common.Context | null = null;
  private static mgr: calendarManager.CalendarManager | null = null;

  /** 注入上下文（EntryAbility / BackgroundWorkAbility 各调一次） */
  static attach(ctx: common.Context): void {
    CalendarReminder.ctx = ctx;
    CalendarReminder.mgr = null;
  }

  static emptyResult(): CalendarSyncResult {
    return {
      planned: 0, published: 0, skipped: 0, removed: 0, total: -1, failed: 0,
      lastErrCode: 0, nextText: '', nextAt: 0, wanted: 0, unavailable: false, needAuth: false
    };
  }

  /** 两个日历权限是否都已授予（不弹框，可在后台调用） */
  static async hasPermission(): Promise<boolean> {
    try {
      const ctx: common.Context | null = CalendarReminder.ctx;
      if (ctx === null) {
        return false;
      }
      const at: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const tokenId: number = ctx.applicationInfo.accessTokenId;
      for (const p of CAL_PERMS) {
        const st: abilityAccessCtrl.GrantStatus = at.checkAccessTokenSync(tokenId, p);
        if (st !== abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
          return false;
        }
      }
      return true;
    } catch (e) {
      LogStore.log('提醒', '日历权限', '检查失败', LogStore.errorOf(e as Object));
      return false;
    }
  }

  /**
   * 运行时申请日历权限（**只能在 UI 上下文里调**，会弹系统授权框）。
   * @returns 是否全部授予
   */
  static async requestPermission(context: common.UIAbilityContext): Promise<boolean> {
    try {
      const at: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const r: PermissionRequestResult = await at.requestPermissionsFromUser(context, CAL_PERMS);
      for (const code of r.authResults) {
        if (code !== 0) {
          LogStore.log('提醒', '日历权限', '未授予', `authResults=${r.authResults.join(',')}`);
          return false;
        }
      }
      LogStore.log('提醒', '日历权限', '已授予', '');
      return true;
    } catch (e) {
      LogStore.log('提醒', '日历权限', '申请失败', LogStore.errorOf(e as Object));
      return false;
    }
  }

  /** 拿到（必要时创建）本应用的独立日历账户 */
  private static async calendar(): Promise<calendarManager.Calendar | null> {
    const ctx: common.Context | null = CalendarReminder.ctx;
    if (ctx === null) {
      return null;
    }
    if (CalendarReminder.mgr === null) {
      CalendarReminder.mgr = calendarManager.getCalendarManager(ctx);
    }
    const mgr: calendarManager.CalendarManager = CalendarReminder.mgr;
    const account: calendarManager.CalendarAccount = {
      name: CalendarReminder.ACCOUNT,
      type: calendarManager.CalendarType.LOCAL,
      displayName: CalendarReminder.DISPLAY
    };
    try {
      return await mgr.getCalendar(account);
    } catch (e) {
      // 账户不存在（23900003）是正常首次路径；权限错误也会落到这里，由创建步骤暴露
    }
    try {
      const c: calendarManager.Calendar = await mgr.createCalendar(account);
      try {
        // enableReminder 必须为 true：账户级关掉提醒时，事件上的 reminderTime 不生效
        await c.setConfig({ enableReminder: true, color: CalendarReminder.COLOR });
      } catch (e2) {
        // 配置失败不影响写入，事件级 reminderTime 仍在
      }
      LogStore.log('提醒', '日历账户', '已创建', CalendarReminder.DISPLAY);
      return c;
    } catch (e) {
      LogStore.log('提醒', '日历账户', '创建失败', LogStore.errorOf(e as Object));
      return null;
    }
  }

  /**
   * 对账：让本账户里的事件集合等于"窗口内还没结束的课"。
   *
   * @param wanted 完整计划（按时间升序）
   */
  static async sync(wanted: Occurrence[]): Promise<CalendarSyncResult> {
    const res: CalendarSyncResult = CalendarReminder.emptyResult();
    if (!await CalendarReminder.hasPermission()) {
      res.needAuth = true;
      res.unavailable = true;
      res.planned = wanted.length;
      LogStore.log('提醒', '日历对账', '跳过（缺日历权限）', `计划${wanted.length}节`);
      return res;
    }
    const cal: calendarManager.Calendar | null = await CalendarReminder.calendar();
    if (cal === null) {
      res.unavailable = true;
      res.planned = wanted.length;
      return res;
    }

    const now: Date = new Date();
    const today: string = DateUtil.format(now);
    const nowMin: number = DateUtil.minutesOfNow();
    // 目标集合：按"课程开始时刻"建索引
    const target: Map<number, Occurrence> = new Map<number, Occurrence>();
    const order: Occurrence[] = [];
    let skipped: number = 0;
    for (const o of wanted) {
      const isToday: boolean = o.date === today;
      const ended: boolean = isToday ? o.endMin <= nowMin : o.date < today;
      if (ended) {
        skipped++; // 已上完的课不该留在日历里当"待提醒"
        continue;
      }
      res.planned++;
      // 提醒时刻已过（正上课/马上上课）仍要留事件：用户今天可能还要看一眼教室
      const remindPassed: boolean = isToday ? o.remindMin < nowMin : false;
      if (remindPassed) {
        res.skipped++;
        continue;
      }
      res.wanted++;
      if (target.size >= CalendarReminder.MAX_EVENTS) {
        continue;
      }
      const startMs: number = CoursePlan.dateAt(o, o.startMin).getTime();
      // ⚠ 同一开始时刻只写一条：两门课撞点（或补课叠课）时 startMs 完全相同，
      //   order 里若出现两次就会 create 出两份同时间的事件；而下一轮 exist 是 Map
      //   （同键只留读到的最后一个 id）⇒ 多出来的那条永远删不掉，白占日历配额。
      if (target.has(startMs)) {
        res.skipped++;
        continue;
      }
      target.set(startMs, o);
      order.push(o);
    }

    // 读本账户窗口内现有事件：从昨天到窗口末尾 +2 天（多留一点是为了把"已过期但没删"的捞出来）
    const winStart: number = DateUtil.startOfDay(now).getTime() - 86400000;
    const winEnd: number = winStart + (NotifySettings.PLAN_DAYS + 4) * 86400000;
    let events: calendarManager.Event[] = [];
    try {
      events = await cal.getEvents(calendarManager.EventFilter.filterByTime(winStart, winEnd));
    } catch (e) {
      // 读不到就**不写**：否则会把已有事件当不存在重复写，日历里出现两份
      res.lastErrCode = Number((e as BusinessErrorLike).code ?? 0);
      LogStore.log('提醒', '日历对账', '跳过（读不到现有事件）', LogStore.errorOf(e as Object));
      res.unavailable = true;
      return res;
    }

    const exist: Map<number, number> = new Map<number, number>(); // startMs -> eventId
    /** startMs -> 该事件上已设的提前量（-1 = 没设提醒） */
    const existLead: Map<number, number> = new Map<number, number>();
    /**
     * startMs -> 该事件当前的内容指纹（标题 + 描述 + 地点）。
     *
     * 为什么要它：对账主键是**开始时刻**，所以"改了教室/课名但时间没变"这种情况
     * 在旧实现里会命中「已存在 → 跳过」，日历里永远停在旧内容。
     * 用户改完课表打开日历发现还是老教室，会认定"同步坏了"。
     */
    const existSig: Map<number, string> = new Map<number, string>();
    for (const ev of events) {
      const id: number = ev.id ?? 0;
      if (id > 0) {
        exist.set(ev.startTime, id);
        const rt: number[] | undefined = ev.reminderTime;
        existLead.set(ev.startTime, rt !== undefined && rt !== null && rt.length > 0 ? rt[0] : -1);
        existSig.set(ev.startTime, CalendarReminder.sigOfEvent(ev));
      }
    }

    // ① 先删多余的（腾出日历空间，也让"已上完的课"不再躺在日历里）
    const toRemove: number[] = [];
    for (const key of exist.keys()) {
      if (!target.has(key)) {
        const id: number = exist.get(key) ?? 0;
        if (id > 0) {
          toRemove.push(id);
        }
      }
    }
    if (toRemove.length > 0) {
      try {
        await cal.deleteEvents(toRemove);
        res.removed = toRemove.length;
      } catch (e) {
        // 一条条退让：批量删除失败时逐条删，尽量不留垃圾
        for (const id of toRemove) {
          try {
            await cal.deleteEvent(id);
            res.removed++;
          } catch (e2) {
            // 已被用户手动删掉等，忽略
          }
        }
      }
    }

    // ② 再补缺的；已存在但**提前量或内容对不上**的要改写
    //   ⚠ 提前量这条不能省：事件按"开始时刻"匹配，用户把提前量从 30 分钟改成 60 分钟时
    //     startTime 没变 ⇒ 只走"已存在就跳过"的话，改设置永远不会生效，
    //     用户会以为"改了没用"（代理提醒每次重建，所以没这个问题）。
    //   ⚠ 内容这条同理：改教室 / 改课名 / 换语言时 startTime 也不变，
    //     不比对内容日历里就永远停在旧文案。
    const lead: number = NotifySettings.leadMinutes();
    let updLeft: number = CalendarReminder.MAX_UPDATES;
    /** 本轮写进去的内容指纹（收尾时整体顶替 wroteSig） */
    const nextWrote: Map<number, string> = new Map<number, string>();
    /** 本轮新判定为"系统不回填"的条数（只用于日志） */
    let bodyGaveUp: number = 0;
    for (const o of order) {
      const startMs: number = CoursePlan.dateAt(o, o.startMin).getTime();
      const tgtSig: string = CalendarReminder.bodySigOf(o);
      // ① 上一轮写过这一节、这一轮读回来还是旧内容 ⇒ 系统没把内容吃进去，按事件降级
      const wrotePrev: string | undefined = CalendarReminder.wroteSig.get(startMs);
      if (wrotePrev !== undefined && wrotePrev === tgtSig && exist.has(startMs)
        && (existSig.get(startMs) ?? '') !== tgtSig
        && !CalendarReminder.noEcho.has(startMs)) {
        CalendarReminder.noEcho.set(startMs, tgtSig);
        bodyGaveUp++;
      }
      // ② 目标内容变了（用户改教室/课名/换语言）⇒ 恢复这一节的比对（自愈）
      const gaveUpAt: string | undefined = CalendarReminder.noEcho.get(startMs);
      if (gaveUpAt !== undefined && gaveUpAt !== tgtSig) {
        CalendarReminder.noEcho.delete(startMs);
      }
      if (exist.has(startMs)) {
        const id: number = exist.get(startMs) ?? 0;
        const curLead: number = existLead.get(startMs) ?? -1;
        const curSig: string = existSig.get(startMs) ?? '';
        const bodyStale: boolean = !CalendarReminder.noEcho.has(startMs) && curSig !== tgtSig;
        if (id > 0 && (curLead !== lead || bodyStale)) {
          if (updLeft <= 0) {
            continue; // 留给下一轮，避免一轮打一堆 IPC
          }
          updLeft--;
          if (await CalendarReminder.updateOne(cal, o, startMs, id, lead)) {
            res.published++;
            nextWrote.set(startMs, tgtSig);
          } else {
            res.failed++;
          }
        }
        continue;
      }
      const ok: boolean = await CalendarReminder.addOne(cal, o, startMs);
      if (ok) {
        res.published++;
        // 新建的也记指纹：下一轮就能判断系统到底有没有回填，不必先白改一次
        nextWrote.set(startMs, tgtSig);
      } else {
        res.failed++;
      }
    }

    // 收尾：本轮指纹顶替上一轮（只留本轮真写过的）；
    // 降级记录里那些已经不在计划中的事件一并清掉，避免 Map 无限增长
    CalendarReminder.wroteSig = nextWrote;
    if (CalendarReminder.noEcho.size > 0) {
      const keep: Map<number, string> = new Map<number, string>();
      CalendarReminder.noEcho.forEach((v: string, k: number) => {
        if (target.has(k)) {
          keep.set(k, v);
        }
      });
      CalendarReminder.noEcho = keep;
    }
    if (bodyGaveUp > 0) {
      LogStore.log('提醒', '日历对账', '内容比对降级',
        `本轮${bodyGaveUp}节改写后系统未回填标题/描述，这些课改为只同步提醒时间（共${CalendarReminder.noEcho.size}节）`);
    }

    res.total = await CalendarReminder.count();
    const next: Occurrence | null = order.length > 0 ? order[0] : null;
    if (next !== null) {
      res.nextText = CalendarReminder.nextTextOf(next);
      res.nextAt = CoursePlan.dateAt(next, next.remindMin).getTime();
    }
    LogStore.log('提醒', '日历对账', '完成',
      `待提醒${res.planned} 可排${res.wanted} 新增${res.published} 删除${res.removed} `
        + `跳过${res.skipped} 实存${res.total}条`);
    return res;
  }

  /** 写入单条日程（带课前提前量提醒） */
  private static async addOne(cal: calendarManager.Calendar, o: Occurrence, startMs: number): Promise<boolean> {
    try {
      await cal.addEvent(CalendarReminder.buildEvent(o, startMs, NotifySettings.leadMinutes()));
      return true;
    } catch (e) {
      LogStore.log('提醒', '日历写入', '失败', LogStore.errorOf(e as Object));
      return false;
    }
  }

  /** 改写已存在日程的提前量（开始时刻不变，只换 reminderTime） */
  private static async updateOne(cal: calendarManager.Calendar, o: Occurrence, startMs: number,
    id: number, lead: number): Promise<boolean> {
    try {
      const ev: calendarManager.Event = CalendarReminder.buildEvent(o, startMs, lead);
      ev.id = id;
      await cal.updateEvent(ev);
      return true;
    } catch (e) {
      LogStore.log('提醒', '日历改写', '失败', LogStore.errorOf(e as Object));
      return false;
    }
  }

  /**
   * 事件内容指纹（标题 + 描述 + 地点）。
   *
   * 只用对用户可见的三项，**不掺 ID / 时间**：时间变了会走"删旧建新"，
   * 掺进去反而会让每一轮都被判成"变了"。
   * 用 `\u0001` 做分隔符（不可打印、不会出现在课名里），避免"甲|乙"和"甲乙"撞车。
   */
  private static bodySigOf(o: Occurrence): string {
    const place: string = o.location.length > 0 ? o.location : T('地点待定');
    const title: string = T('{0} 即将上课', o.name);
    const desc: string = `${o.startText}-${o.endText} · ${place} · ${CoursePlan.sectionText(o)}`;
    return `${title}\u0001${desc}\u0001${o.location}`;
  }

  /** 从系统事件算出同样的指纹（读不到就当空串，与目标不符即触发改写） */
  private static sigOfEvent(ev: calendarManager.Event): string {
    const t: string = (ev.title === undefined || ev.title === null) ? '' : ev.title;
    const d: string = (ev.description === undefined || ev.description === null) ? '' : ev.description;
    let l: string = '';
    const loc: calendarManager.Location | undefined = ev.location;
    if (loc !== undefined && loc !== null && loc.location !== undefined && loc.location !== null) {
      l = loc.location;
    }
    return `${t}\u0001${d}\u0001${l}`;
  }

  /** 构造一条课程日程（含课前 lead 分钟提醒） */
  private static buildEvent(o: Occurrence, startMs: number, lead: number): calendarManager.Event {
    const endMs0: number = CoursePlan.dateAt(o, o.endMin).getTime();
    const endMs: number = endMs0 > startMs ? endMs0 : startMs + 45 * 60 * 1000;
    const place: string = o.location.length > 0 ? o.location : T('地点待定');
    const ev: calendarManager.Event = {
      type: calendarManager.EventType.NORMAL,
      title: T('{0} 即将上课', o.name),
      startTime: startMs,
      endTime: endMs,
      isAllDay: false,
      isLunar: false,
      description: `${o.startText}-${o.endText} · ${place} · ${CoursePlan.sectionText(o)}`,
      reminderTime: [lead],
      location: o.location.length > 0 ? { location: o.location } : undefined
    };
    return ev;
  }

  /** 「明天 07:30 · 高等数学」：人一眼能核对"下一条" */
  private static nextTextOf(o: Occurrence): string {
    const d: Date = DateUtil.parse(o.date);
    return `${DateUtil.relativeDay(d)} ${CoursePlan.textOf(o.remindMin)} · ${o.name}`;
  }

  /** 本账户当前事件数（诊断用）；-1 = 读不到 */
  static async count(): Promise<number> {
    if (!await CalendarReminder.hasPermission()) {
      return -1;
    }
    const cal: calendarManager.Calendar | null = await CalendarReminder.calendar();
    if (cal === null) {
      return -1;
    }
    try {
      const now: number = Date.now();
      const list: calendarManager.Event[] =
        await cal.getEvents(calendarManager.EventFilter.filterByTime(now - 7 * 86400000, now + 30 * 86400000));
      return list.length;
    } catch (e) {
      return -1;
    }
  }

  /**
   * 撤销全部：**删掉整个独立账户**（连带其中所有事件）。
   *
   * 为什么不是逐条删：账户是我们独占的，删账户一步到位且不会漏；
   * 逐条删在"用户手改过事件"的情况下容易留下残渣，日后又要写清理逻辑。
   */
  static async cancelAll(): Promise<void> {
    const ctx: common.Context | null = CalendarReminder.ctx;
    if (ctx === null) {
      return;
    }
    if (!await CalendarReminder.hasPermission()) {
      LogStore.log('提醒', '日历撤销', '跳过（缺日历权限）', '');
      return;
    }
    try {
      if (CalendarReminder.mgr === null) {
        CalendarReminder.mgr = calendarManager.getCalendarManager(ctx);
      }
      const account: calendarManager.CalendarAccount = {
        name: CalendarReminder.ACCOUNT,
        type: calendarManager.CalendarType.LOCAL,
        displayName: CalendarReminder.DISPLAY
      };
      const cal: calendarManager.Calendar = await CalendarReminder.mgr.getCalendar(account);
      await CalendarReminder.mgr.deleteCalendar(cal);
      LogStore.log('提醒', '日历撤销', '完成', '已删除独立日历账户');
    } catch (e) {
      // 账户本来就不存在属正常
    }
  }
}

/** 只取 code 的最小错误类型（避免 import BusinessError 造成的类型耦合） */
interface BusinessErrorLike {
  code?: number;
}
