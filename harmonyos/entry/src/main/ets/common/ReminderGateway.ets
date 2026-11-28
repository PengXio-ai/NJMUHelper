/**
 * 课前提醒（系统代理提醒）
 *
 * 为什么用 reminderAgentManager：
 *  它是"系统代理"——提醒由系统托管，**应用未运行也能准时触发**，
 *  这是本方案唯一能做到"课前 30 分钟准点"的本地能力（WorkScheduler 不保证准时）。
 *
 * 设计要点：
 *  - **排满未来两周，但不再让用户选天数**：所有落在窗口内、还没到提醒时刻的课
 *    各排一条（上限 20 条）。用户不需要理解"滚动窗口"这个概念，界面只报
 *    「下一条：明天 07:30 · 高等数学」。
 *  - ⚠ 为什么不是"只留 1 条"：`tools/oneoff/notify_single_check.py` 逐分钟穷举过
 *    （18 节课 / 14 天）。只留 1 条时，用户**只打开一次应用**的覆盖率是 1/18 ——
 *    这条响过之后系统就空了，而应用在后台时没有进程会把它换成下一条。
 *    排满两周则同一场景 18/18。牺牲一点"看起来简洁"换真能按时响，值得。
 *  - 幂等对账：先读 getAllValidReminders()，计划内已存在的跳过，计划外的撤销；
 *    **不做"先全删再全建"**（会重置已弹提醒、可能短暂丢提醒）。
 *  - 分组隔离：groupId = 'class_reminder'，与考试/其他提醒互不影响。
 */
import { reminderAgentManager } from '@kit.BackgroundTasksKit';
import { notificationManager } from '@kit.NotificationKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LogStore } from './LogStore';
import { BUNDLE_NAME } from './AppIdentity';
import { T } from './I18n';
import { Occurrence } from '../model/NotifyModels';
import { CoursePlan } from './CoursePlan';
import { DateUtil } from './DateUtil';

/**
 * 对账结果（诊断用）。
 *
 * 为什么不再只返回一个 number：调用方（设置页）要区分三种"0"——
 *   「计划本身就是 0 节」（课表空 / 假期）→ 不是故障，该提示用户原因；
 *   「计划有课但全被跳过」（今天的课都上完了）→ 也不是故障；
 *   「读不到已发布列表 / 发布失败」→ 这才是故障。
 * 旧实现把三者都压成 `0`，页面只能显示"0 条"，用户与开发者都无法判断是不是坏了。
 *
 * ⚠ 必须声明在 class **外面**：ArkTS 不允许 `export interface` 出现在 class 体内，
 *   否则该 class 会被当成 namespace 使用而报 "only refers to a type"。
 */
export interface SyncResult {
  /** 窗口内**还没结束**的课数（已上完的不算，否则界面永远显示"有 N 节待提醒"） */
  planned: number;
  /** 本次新发布成功（只留 1 条 ⇒ 0 或 1） */
  published: number;
  /** 因"提醒时刻已过"而未排的节数（当前正在上/马上要上的那节会落在这里） */
  skipped: number;
  /** 本轮撤销的旧提醒 */
  revoked: number;
  /** 对账后系统里实际存在、归属本模块的条数（-1 = 读取失败） */
  total: number;
  /** 读不到已发布列表（未做任何发布） */
  unreadable: boolean;
  /** 撞到系统上限 */
  limitHit: boolean;
  /** 发布失败的条数 */
  failed: number;
  /**
   * 最近一条失败的**系统错误码**（0 = 本轮没有失败）。
   *
   * ⚠ 必须有这个字段：`1700001`（通知未开启）与 `1700002`（提醒超限）是两回事，
   *   旧实现只认 1700002 会把「通知被系统关掉」也算进 `failed`，界面又优先显示
   *   `limitHit`，于是出现过「名额已满」配「0 条」这种自相矛盾的提示。
   *   透传原始码才能让界面说出真实原因，也让用户报障时能直接给出数字。
   */
  lastErrCode: number;
  /**
   * 下一条提醒的人类可读时间（如「11月24日 07:30」；'' = 窗口内没有可排的课）。
   *
   * 只留 1 条之后，"排没排上"这件事必须能一眼核对 —— 光说「已排程 1 条」
   * 用户无法判断排的是不是那节课，出错时也无从发现。
   */
  nextText: string;
  /**
   * 下一条提醒的**触发时刻**（epoch 毫秒；0 = 没有可排的课）。
   *
   * ⚠ 只留 1 条提醒时，这一条响过之后系统里就没有了 —— 必须在它响完的下一次
   *   tick / 后台唤醒里换到下一条。调用方靠这个数判断"是不是该滚动了"，
   *   不必每分钟去读一次系统列表（那是一次 IPC）。
   */
  nextAt: number;
  /**
   * 窗口内**可排**的节数（提醒时刻还没到的）。
   *
   * 它可能大于 `KEEP`：14 天里课多的时候（比如 25 节）只能排前 20 条，
   * 超出的 5 条要如实告诉用户"排不上"，否则用户以为全排好了。
   * 不能用 `planned` 减 —— `planned` 是"未结束"，含已响过/正在上的，会虚报缺口。
   */
  wanted: number;
}

export class ReminderGateway {
  /** 本模块的提醒分组标识 */
  static readonly GROUP: string = 'class_reminder';
  /** 本应用包名（用于识别"是自己的、但 groupId 不是当前版本"的历史残留提醒） */
  private static readonly PKG: string = BUNDLE_NAME;
  /**
   * 系统里同时保留的提醒条数上限。
   *
   * 20 是**保守上限**，不是目标值：窗口（14 天）内的课通常 10~15 节，自然就排完了。
   * 之所以要上限：系统在 20 条附近会抛 1700002（日志里撞过），设上限比撞错再回退干净。
   */
  static readonly KEEP: number = 20;
  /** 超出上限的错误码 */
  private static readonly ERR_LIMIT: number = 1700002;
  /** 通知未开启的错误码（与「超限」必须分开，见 SyncResult.lastErrCode） */
  static readonly ERR_NOTIFY_OFF: number = 1700001;
  /** 本轮是否已撞到系统上限（撞到后不再继续发布） */
  private static limitHit: boolean = false;
  /** 本轮最近一条失败的系统错误码（0 = 无失败） */
  private static lastErrCode: number = 0;
  /** 本轮是否已尝试清理历史残留（每轮最多一次，避免反复删） */
  private static legacyCleaned: boolean = false;

  /** 空结果（未执行时用） */
  static emptyResult(): SyncResult {
    return { planned: 0, published: 0, skipped: 0, revoked: 0, total: -1, unreadable: false,
      limitHit: false, failed: 0, lastErrCode: 0, nextText: '', nextAt: 0, wanted: 0 };
  }

  /**
   * 系统是否具备代理提醒能力（`SystemCapability.Notification.ReminderAgent`）。
   *
   * 为什么先判能力再调 API：`PUBLISH_AGENT_REMINDER` 是 normal + system_grant 权限，
   * 装上就有，**真正会缺的是系统能力本身**（手表 / 精简设备 / 旧 ROM）。
   * 不判的话每一轮对账都会先撞一次 `801`（能力不支持）或 `201`（权限被收回），
   * 白白写一条失败日志，界面上还会显示「N 条提醒发布失败」——把「本机没有这功能」
   * 误报成「功能坏了」。
   *
   * @returns false = 本机不支持代理提醒，调用方应直接降级，不要发任何提醒请求
   */
  static capable(): boolean {
    try {
      return canIUse('SystemCapability.Notification.ReminderAgent');
    } catch (e) {
      return false;
    }
  }

  /**
   * 对账：让系统里的提醒集合等于"窗口内还没到提醒时刻的课"（幂等）。
   *
   * @param wanted 完整计划（按时间升序）
   * @returns 对账结果（含总条数，调用方可直接用来刷新界面计数）
   */
  static async sync(wanted: Occurrence[]): Promise<SyncResult> {
    // 能力守卫前置：本机没有 ReminderAgent 时整条代理提醒链路直接停用。
    // 降级范围**只到代理提醒**：普通通知（Notify）与实况窗降级卡照常发，
    // 所以 planned 记全量、skipped 记全量、failed 恒 0 —— 界面不该出现红色失败。
    if (!ReminderGateway.capable()) {
      LogStore.log('提醒', '能力', '本机无 ReminderAgent（降级：不发代理提醒）',
        `计划${wanted.length}节`);
      const r0: SyncResult = ReminderGateway.emptyResult();
      r0.planned = wanted.length;
      r0.skipped = wanted.length;
      return r0;
    }
    const existing: reminderAgentManager.ReminderInfo[] | null = await ReminderGateway.listOurs();
    if (existing === null) {
      // 读不到已发布列表时**不发布**：否则会把已有提醒当不存在，重复发布直到触发系统上限
      LogStore.log('提醒', '对账', '跳过（读不到已发布列表）', `计划${wanted.length}节`);
      const r: SyncResult = ReminderGateway.emptyResult();
      r.planned = wanted.length;
      r.unreadable = true;
      return r;
    }
    const ours: Map<number, number> = new Map<number, number>(); // notificationId -> reminderId
    for (const info of existing) {
      const req: reminderAgentManager.ReminderRequest | undefined = info.reminderReq;
      if (req === undefined || req === null || req.groupId !== ReminderGateway.GROUP) {
        continue;
      }
      ours.set(req.notificationId ?? 0, info.reminderId);
    }

    // 分出三类：已结束（不排也不算待提醒）、提醒时刻已过（不排但算 skipped）、要排的
    // ⚠ 判据用 `remindMin`（提前量算出的提醒时刻）而不是 `startMin`：
    //   08:00 的课、提前 30 分钟，07:30 就该响了；用 startMin 会在 07:30~08:00
    //   之间仍认为"还没开始"，于是排一条已经响过的提醒。
    // ⚠⚠ 必须是**严格小于**。旧实现写的是 `remindMin <= nowMin + 1`，等于把
    //   「还有 1 分钟才响」和「正在响的那一分钟」都当成"已过期"→ 撤销。
    //   后果：用户 07:29 打开应用，07:30 的课前提醒被当场撤掉，永远收不到；
    //   后台唤醒恰好落在提醒那一分钟也一样（已用 tools/oneoff/notify_single_check.py
    //   逐分钟穷举复现：4/18 节课因此丢失）。只有真过点才该撤。
    const now: Date = new Date();
    const today: string = DateUtil.format(now);
    const nowMin: number = DateUtil.minutesOfNow();
    let pending: number = 0;
    let skipped: number = 0;
    /** 窗口内可排的节数（提醒时刻还没到的）—— 它可能大于 KEEP，超出的会被上限截掉 */
    let want: number = 0;
    const toPublish: Occurrence[] = [];
    for (const o of wanted) {
      const isToday: boolean = o.date === today;
      const ended: boolean = isToday ? o.endMin <= nowMin : o.date < today;
      if (!ended) {
        pending++;
      }
      const remindPassed: boolean = isToday ? o.remindMin < nowMin : o.date < today;
      if (remindPassed) {
        skipped++;
        continue;
      }
      want++;
      if (toPublish.length < ReminderGateway.KEEP) {
        toPublish.push(o);
      }
    }

    const keep: Set<number> = new Set<number>();
    for (const o of toPublish) {
      keep.add(CoursePlan.stableId(o.key));
    }

    // 第一阶段：撤销计划外的（含老版本按天铺开留下的、已响过的），先腾位置再发布，
    // 否则"先发后撤"在接近上限时必然撞 1700002（日志里出现过）
    let revoked: number = 0;
    for (const nid of ours.keys()) {
      if (keep.has(nid)) {
        continue;
      }
      const rid: number = ours.get(nid) ?? -1;
      if (rid > 0) {
        await ReminderGateway.cancel(rid);
        revoked++;
      }
    }

    // 第二阶段：发布缺的（撞系统上限就停，剩下的都在更远的将来）
    ReminderGateway.limitHit = false;
    ReminderGateway.legacyCleaned = false;
    ReminderGateway.lastErrCode = 0;
    let published: number = 0;
    let blocked: number = 0;
    let failed: number = 0;
    for (const o of toPublish) {
      if (ReminderGateway.limitHit) {
        blocked++;
        continue;
      }
      const nid: number = CoursePlan.stableId(o.key);
      if (ours.has(nid)) {
        continue; // 已存在，无需重发（幂等）
      }
      if (await ReminderGateway.publishOne(o, nid)) {
        published++;
      } else if (!ReminderGateway.limitHit) {
        failed++;
      }
    }

    // 「下一条」＝ toPublish 的第一条（已按时间升序），界面用它给用户核对
    const next: Occurrence | null = toPublish.length > 0 ? toPublish[0] : null;

    // ⚠ 模板字符串里再嵌三元会解析失败（报 "':' expected"，本行实测踩过）：
    //   先把三元算成变量，再拼进模板。
    const nextHint: string = next === null ? '无' : ReminderGateway.nextTextOf(next);
    const blockPart: string = blocked > 0 ? ` 超限未排${blocked}` : '';
    const failPart: string = failed > 0 ? ` 失败${failed}` : '';
    LogStore.log('提醒', '对账', '完成',
      `待提醒${pending} 可排${want} 下一条${nextHint} 新增${published} 跳过${skipped} 撤销${revoked}`
        + blockPart + failPart);

    // 发布后再读一次真实条数：这才是界面该显示的"已排程 N 条"。
    // 不能拿 published 当总数 —— 本来就排好了的时候 published = 0，
    // 界面会显示"新增 0"，看起来就像重建没生效。
    const after: number = await ReminderGateway.count();
    return {
      planned: pending,
      published: published,
      skipped: skipped,
      revoked: revoked,
      total: after,
      unreadable: false,
      limitHit: ReminderGateway.limitHit,
      failed: failed,
      lastErrCode: ReminderGateway.lastErrCode,
      nextText: next === null ? '' : ReminderGateway.nextTextOf(next),
      nextAt: next === null ? 0 : ReminderGateway.fireAtOf(next),
      wanted: want
    };
  }

  /**
   * 「11月24日 07:30 · 高等数学」：人一眼能核对的"下一条"。
   *
   * 只给条数的话用户无从核对排得对不对；报出具体时间与课名，
   * 排错了能当场发现，排对了也就放心了。
   */
  private static nextTextOf(o: Occurrence): string {
    const d: Date = DateUtil.parse(o.date);
    return `${DateUtil.relativeDay(d)} ${CoursePlan.textOf(o.remindMin)} · ${o.name}`;
  }

  /** 下一条提醒的触发时刻（epoch 毫秒） */
  private static fireAtOf(o: Occurrence): number {
    return CoursePlan.dateAt(o, o.remindMin).getTime();
  }

  /**
   * 发布单条。
   *
   * 撞到系统上限（1700002）时**不做"删旧的腾地方"**：
   * 计划按时间升序发布，先发的就是最近要上的课，删掉它们去换靠后的课是反向优化。
   * 正确做法是给上层一个信号，让本轮停止继续发布（剩下的都在更远的将来）。
   */
  static async publishOne(o: Occurrence, notificationId: number): Promise<boolean> {
    try {
      await reminderAgentManager.publishReminder(ReminderGateway.build(o, notificationId));
      return true;
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      const code: number = Number(err.code ?? 0);
      // 记下原始码：界面要靠它区分「通知被关」与「真超限」，见 SyncResult.lastErrCode
      ReminderGateway.lastErrCode = code;
      if (code !== ReminderGateway.ERR_LIMIT) {
        LogStore.log('提醒', '发布', '失败', `${code} ${LogStore.errorOf(e as Object)}`);
        return false;
      }
      // 名额被占：先清一次"本应用的历史残留"（旧版本没写 groupId 的提醒），
      // 清出名额就立刻重试这条；清不出来才认定真到上限。
      //
      // ⚠⚠ `1700002` 有两种完全不同的语义，必须先分清再动手（官方文档 + 真机实证）：
      //   ① **配额为 0**：服务权益没有下发到本机。
      //      ⚠ 2026-11-26 真机实证订正：原先这里归因于"没开通 / 没重新下载 Profile"，
      //      用 `hap-sign-tool verify-app` 反解装机包后确认 profile 里
      //      `com.huawei.service.notification.agentreminder` 就在，能力声明齐全，
      //      系统仍判 0 条 —— 所以别再指向 Profile，那只会让人白重打包一轮。
      //      此时本应用在系统里是 0 条，发布第一条就报 1700002 —— 本地怎么清都无效。
      //   ② **真到条数上限**：本应用已有若干条把名额占满。
      //   旧实现一律当 ② 处理，于是「权益没下发」被误报成「名额已满」，
      //   用户反复点重建永远修不好。判据就是"本应用现有条数是否为 0"。
      const mine: number = await ReminderGateway.countAll();
      if (mine === 0) {
        ReminderGateway.limitHit = true;
        LogStore.log('提醒', '发布', '配额未生效',
          `0条仍报1700002 ⇒ 服务权益未下发到本机（包内profile已含agentreminder能力，本应用提醒数=${mine}）`);
        return false;
      }
      if (!ReminderGateway.legacyCleaned) {
        ReminderGateway.legacyCleaned = true;
        const freed: number = await ReminderGateway.cleanupLegacy();
        LogStore.log('提醒', '清理历史', freed > 0 ? '成功' : '无可清理', `释放${freed}个名额`);
        if (freed > 0) {
          return await ReminderGateway.publishOne(o, notificationId);
        }
      }
      ReminderGateway.limitHit = true;
      LogStore.log('提醒', '发布', '达到系统上限', `nid=${notificationId}`);
      return false;
    }
  }

  /** 构造一条日历型提醒（课前 leadMin 分钟） */
  private static build(o: Occurrence, notificationId: number): reminderAgentManager.ReminderRequestCalendar {
    const base: Date = DateUtil.parse(o.date);
    // 提前量可能跨到前一天（如 08:00 课提前 60 分钟 → 07:00，正常；
    // 但凌晨课可能算出负数）：负值交给 Date 自动回退到前一天，同时 clamp 到 0 点前不超过 6 小时
    const remindMin: number = Math.max(o.remindMin, -360);
    const dayShift: number = remindMin < 0 ? -1 : 0;
    const minOfDay: number = ((remindMin % 1440) + 1440) % 1440;
    const remind: Date = new Date(base.getFullYear(), base.getMonth(), base.getDate() + dayShift,
      Math.floor(minOfDay / 60), minOfDay % 60, 0, 0);
    const end: Date = new Date(base.getFullYear(), base.getMonth(), base.getDate(),
      Math.floor(o.endMin / 60), o.endMin % 60, 0, 0);
    const req: reminderAgentManager.ReminderRequestCalendar = {
      reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR,
      dateTime: {
        year: remind.getFullYear(),
        month: remind.getMonth() + 1,
        day: remind.getDate(),
        hour: remind.getHours(),
        minute: remind.getMinutes(),
        second: 0
      },
      title: T('{0} 即将上课', o.name),
      content: `${o.startText} · ${o.location.length > 0 ? o.location : T('地点待定')} · ${CoursePlan.sectionText(o)}`,
      expiredContent: `${o.name} 已开始`,
      notificationId: notificationId,
      groupId: ReminderGateway.GROUP,
      slotType: notificationManager.SlotType.SERVICE_INFORMATION,
      tapDismissed: true,
      // 下课后自动清理该提醒，避免堆积
      autoDeletedTime: end.getTime(),
      wantAgent: {
        pkgName: BUNDLE_NAME,
        abilityName: 'EntryAbility',
        parameters: { 'open': 'schedule' }
      }
    };
    return req;
  }

  /**
   * 列出本模块已发布的提醒。
   * 读失败返回 **null**（而不是空数组）：空数组会被上层当成"一条都没有"，
   * 进而把已存在的提醒全部重发一遍，直接撞上系统上限。
   */
  static async listOurs(): Promise<reminderAgentManager.ReminderInfo[] | null> {
    try {
      const all: reminderAgentManager.ReminderInfo[] = await reminderAgentManager.getAllValidReminders();
      return all.filter((it: reminderAgentManager.ReminderInfo) => {
        const req: reminderAgentManager.ReminderRequest | undefined = it.reminderReq;
        return req !== undefined && req !== null && req.groupId === ReminderGateway.GROUP;
      });
    } catch (e) {
      LogStore.log('提醒', '读取列表', '失败', LogStore.errorOf(e as Object));
      return null;
    }
  }

  /**
   * 清理本应用的历史残留提醒：groupId 不是当前组、但 wantAgent 指向本应用的。
   * 只清自己的（pkgName 必须匹配），绝不碰其他应用。
   * @returns 释放的条数
   */
  static async cleanupLegacy(): Promise<number> {
    try {
      const all: reminderAgentManager.ReminderInfo[] = await reminderAgentManager.getAllValidReminders();
      let freed: number = 0;
      for (const info of all) {
        const req: reminderAgentManager.ReminderRequest | undefined = info.reminderReq;
        if (req === undefined || req === null) {
          continue;
        }
        const gid: string = req.groupId === undefined || req.groupId === null ? '' : `${req.groupId}`;
        if (gid === ReminderGateway.GROUP) {
          continue; // 当前版本发布的，保留
        }
        const wa: reminderAgentManager.WantAgent | undefined = req.wantAgent;
        if (wa === undefined || wa === null || wa.pkgName !== ReminderGateway.PKG) {
          continue; // 不是本应用的，绝不碰
        }
        await ReminderGateway.cancel(info.reminderId);
        freed++;
      }
      return freed;
    } catch (e) {
      LogStore.log('提醒', '清理历史', '读取失败', LogStore.errorOf(e as Object));
      return 0;
    }
  }

  /**
   * 清空**本应用**的全部提醒（系统接口 cancelAllReminders 只作用于本应用）。
   * 用途：名额被无法识别的历史提醒占满时的兜底手段，清完由调用方重排。
   */
  static async resetAll(): Promise<void> {
    try {
      await reminderAgentManager.cancelAllReminders();
      LogStore.log('提醒', '重建', '已清空全部', '等待重排');
    } catch (e) {
      LogStore.log('提醒', '重建', '清空失败', LogStore.errorOf(e as Object));
    }
  }

  /** 撤销本模块全部提醒（关开关/退出登录/假期） */
  static async cancelAllOurs(): Promise<void> {
    const ours: reminderAgentManager.ReminderInfo[] | null = await ReminderGateway.listOurs();
    if (ours === null) {
      LogStore.log('提醒', '撤销全部', '失败', '读不到已发布列表，本轮未撤销');
      return;
    }
    for (const it of ours) {
      await ReminderGateway.cancel(it.reminderId);
    }
    if (ours.length > 0) {
      LogStore.log('提醒', '撤销全部', '完成', `${ours.length} 条`);
    }
  }

  private static async cancel(reminderId: number): Promise<void> {
    try {
      await reminderAgentManager.cancelReminder(reminderId);
    } catch (e) {
      // 已失效的提醒忽略
    }
  }

  /** 当前本模块提醒条数（诊断用）；-1 = 读取失败/未知 */
  static async count(): Promise<number> {
    const ours: reminderAgentManager.ReminderInfo[] | null = await ReminderGateway.listOurs();
    return ours === null ? -1 : ours.length;
  }

  /**
   * 系统里**本应用**的提醒总数（不按 groupId 过滤）；-1 = 读取失败。
   *
   * 为什么需要单独的「不分组」计数：
   *   真机上出现过「本应用 0 条，却报 1700002 超限」——唯一的解释是系统里还留着
   *   本应用**读不出 groupId** 的旧提醒（老版本发布的、或系统未回填字段），
   *   它们照样占配额却不被 `listOurs()` 统计。只显示 0 条时这个矛盾无从判断，
   *   所以把两个数并列出来：`ours` 与 `all` 差得多，就是残留占位。
   */
  static async countAll(): Promise<number> {
    try {
      const all: reminderAgentManager.ReminderInfo[] = await reminderAgentManager.getAllValidReminders();
      let mine: number = 0;
      for (const it of all) {
        const req: reminderAgentManager.ReminderRequest | undefined = it.reminderReq;
        if (req === undefined || req === null) {
          continue;
        }
        const wa: reminderAgentManager.WantAgent | undefined = req.wantAgent;
        const pkg: string = wa === undefined || wa === null || wa.pkgName === undefined ? '' : `${wa.pkgName}`;
        if (pkg === ReminderGateway.PKG) {
          mine++;
        }
      }
      return mine;
    } catch (e) {
      return -1;
    }
  }

  /**
   * 配额被"读不出来的旧提醒"占满时的兜底：清空本应用全部提醒。
   *
   * `cancelAllReminders()` 的语义是「清空当前应用的全部提醒」（SDK 原文
   * "Cancels all the reminders of current application"），不会波及其他应用，
   * 因此在「0 条却说超限」这种自相矛盾的状态下是安全且唯一有效的自救手段。
   *
   * @returns 是否真的执行了（只在矛盾态才动手，正常有人排队时不要清）
   */
  static async clearGhostReminders(): Promise<boolean> {
    const ours: number = await ReminderGateway.count();
    const all: number = await ReminderGateway.countAll();
    // 只有「我们认得的很少，但系统里属于本应用的很多」才是残留占位
    if (ours < 0 || all <= ours) {
      return false;
    }
    LogStore.log('提醒', '清理残留', '执行', `认得${ours}条 / 实际${all}条`);
    await ReminderGateway.resetAll();
    return true;
  }
}
