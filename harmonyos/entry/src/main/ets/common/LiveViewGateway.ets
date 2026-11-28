/**
 * 实况窗（Live View）
 *
 * 生命周期：
 *   开课(开考) - lead   创建，胶囊显示剩余时间 / 进度
 *   开课(开考)         切「上课中 / 考试中」
 *   下课(收卷)         课程再保留 grace 分钟，考试立刻收
 *
 * 选卡逻辑全部在 `LiveViewPlan`（纯逻辑，可离线穷举）；本文件只负责「把目标翻译成平台对象」。
 *
 * 能力事实（SDK d.ts 已逐条核实）：
 *  - **没有时间触发器**（`startLiveViewByTrigger` 只支持地理围栏）⇒ 应用不在运行时无法自建卡，
 *    准点由代理提醒保证，实况窗是「进程在时尽力」。
 *  - 不需要 manifest 权限，但需要 AGC 实况窗权益；未开通抛 `1003500005`，此时降级为常驻通知。
 *  - `lifeCycleMode = STOP_BY_APP`：进程结束不会自动结束实况窗，符合「下课后才消失」。
 *  - `stopLiveView` 必须带 `capsule.status = -1`，否则系统认为仍在展示。
 *  - `aliveTime ∈ [15, 28800]` 秒（8 小时硬上限）。
 *  - `LiveView.sequence` 不传：不传系统不校验；传了必须严格递增，进程重启计数器归零会直接更新失败。
 */
import { liveViewManager } from '@kit.LiveViewKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { wantAgent, WantAgent } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LogStore } from './LogStore';
import { BUNDLE_NAME } from './AppIdentity';
import { T } from './I18n';
import { DataStore } from './DataStore';
import { NotifySettings } from './NotifySettings';
import { Occurrence, NotifyLevel } from '../model/NotifyModels';
import { ExamItem } from '../model/Models';
import { PushNotifier } from './PushNotifier';
import { LiveStage, LiveTarget, LiveViewPlan } from './LiveViewPlan';

/**
 * 实况窗场景（`event`）。
 *
 * AGC「实况窗服务」开通的场景必须与这里**完全一致**，否则每次调用都抛 `1003500005`
 * 并全部降级成普通通知。官方场景里没有「课程/日程」类目：
 *   - `PROGRESS`：进度类（官方 subEvent 只有 UPLOAD/DOWNLOAD/IMPORT/EXPORT/BACKUP/RECOVER，
 *     但 `subEvent` 是可选的，不传即可）；模板是进度条。
 *   - `TIMER`：计时/倒计时类；模板是左右文字 + 倒计时胶囊。
 * 若真机日志持续出现 `1003500005`，只改这两个常量即可回退，业务层不动。
 */
const LIVE_EVENT: string = 'PROGRESS';
/** 模板风格：'progress'（进度条 + 百分比胶囊） / 'timer'（左右文字 + 倒计时胶囊） */
const LIVE_STYLE: string = 'progress';

/** 停止后在通知中心保留的秒数（让卡自然淡出） */
const KEEP_SECONDS: number = 60;
/** 不支持标记的有效期（7 天） */
const UNSUPPORTED_TTL_MS: number = 7 * 24 * 3600 * 1000;
/** 错误码：实况窗不存在（getActiveLiveView 查无此 id） */
const ERR_NOT_EXIST: number = 1003500009;
/**
 * 本地记录的分隔符。
 * ⚠ 历史 bug：旧实现用 `'|'` 拼 `'id|key'`，而 `Occurrence.key` 本身含 `|`
 *（`termId|date|section|min|name|L30`）⇒ 重启后 `parts[1]` 只拿到 termId，
 *   与当前课 key 永不相等 ⇒ 每次冷启动后首次 tick 都 stop + start 同一张卡。
 * 用控制字符 `\u0001`（任何业务 key 都不会含）彻底断开这个歧义。
 */
const ACTIVE_SEP: string = '\u0001';
/** 进度条刷新间隔（分钟）：太密会撞系统频控，5 分钟的视觉步进已经够细 */
const PROGRESS_REFRESH_MIN: number = 5;

/**
 * 实况窗状态（结构化返回，**不要**让界面去解析译文子串判断语气 ——
 * `T()` 返回当前语言译文，切语言后子串不存在，分支会恒假）。
 */
export interface LiveViewStatus {
  /** 'active' | 'fallback' | 'ready' | 'unsupported' | 'off' */
  state: string;
  /** 主文案（已翻译） */
  title: string;
  /** 副文案（已翻译，可能为空串） */
  detail: string;
}

export class LiveViewGateway {
  /** 当前已创建的卡（进程内标记，用于决定 update 还是 start） */
  private static activeKey: string = '';
  private static activeId: number = 0;
  /** 已降级为常驻通知（无实况窗） */
  private static fallbackOn: boolean = false;
  /** 上次渲染时的阶段 / 分钟 / 进度，用于判断是否值得再 update 一次 */
  private static lastStage: string = '';
  private static lastRenderMin: number = -1;
  private static lastProgress: number = -1;

  /** 能力探测结果缓存：tick 每分钟调一次，没必要每次走系统 IPC */
  private static probeOn: boolean = false;
  /**
   * 是否**做过**能力探测。
   *
   * ⚠ 必须与 `probeOn` 分开：`probeOn` 默认 false，若只看它，页面首次渲染
   *   （此时还没探测过）会把「没探测」误报成「本机不支持实况窗」。
   *   三态：未探测 → 乐观显示；探测过 → 按真实结果说话。
   */
  private static probed: boolean = false;
  private static probeAt: number = 0;
  private static readonly PROBE_TTL_MS: number = 60000;
  /**
   * 上次探测的**失败原因**（'' = 没失败过）。
   *
   * ⚠ 必须与 `probeOn` 分开记：`isLiveViewEnabled()` 返回 `false` 与**抛异常**是两件事——
   *   前者＝设备有实况窗服务、但本应用的实况窗总开关被关了（用户可自己打开）；
   *   后者＝设备/服务侧根本不可用（这一台平板就没有 LiveView 服务，SA 表里查不到）。
   *   旧实现把两者都折叠成一个 `false`，界面上只能统一说「本机未开通实况窗」，
   *   把「你去系统设置里打开就行」误报成「这台机器不支持」，用户无从下手。
   */
  private static probeReason: string = '';

  /**
   * 能力探测：结果缓存 60s。
   *
   * @returns true = 可用；false = 不可用（原因见 `probeReason` / 设置页的 detail）
   */
  static async probe(): Promise<boolean> {
    if (LiveViewGateway.recentlyUnsupported()) {
      LiveViewGateway.probeReason = 'unsupported';
      LiveViewGateway.probed = true;
      return false;
    }
    if (LiveViewGateway.probeAt > 0 && Date.now() - LiveViewGateway.probeAt < LiveViewGateway.PROBE_TTL_MS) {
      LiveViewGateway.probed = true;
      return LiveViewGateway.probeOn;
    }
    try {
      const on: boolean = await liveViewManager.isLiveViewEnabled();
      LiveViewGateway.probeOn = on;
      LiveViewGateway.probed = true;
      // ⚠ 用 warn 不用 info：release 包 info 级日志一条都不落缓冲区（实测），
      //   探测结论必须能从 hdc 取到，否则每次排查都要靠界面猜。
      hilog.warn(0x0000, 'LiveViewGateway', 'probe ok on=%{public}s syscap=%{public}s',
        String(on), String(canIUse('SystemCapability.LiveView.LiveViewService')));
      // 调用成功但返回 false ⇒ 服务在、开关关：这不是「不支持」，不能打 7 天标记，
      // 否则用户去设置里打开后仍要等标记过期（旧实现正是如此）
      LiveViewGateway.probeReason = on ? '' : 'switchOff';
      LiveViewGateway.probeAt = Date.now();
      if (!on) {
        LogStore.log('实况窗', '能力探测', '开关未开', '设备有服务，本应用实况窗被关闭');
      }
      return on;
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      const code: number = Number(err.code ?? 0);
      // 1003500003 = 连不上服务；这类是**设备侧没有实况窗服务**（平板/部分机型），
      // 才是真正该打「不支持」标记的情况
      hilog.warn(0x0000, 'LiveViewGateway', 'probe fail code=%{public}d msg=%{public}s syscap=%{public}s',
        code, String(err.message), String(canIUse('SystemCapability.LiveView.LiveViewService')));
      LiveViewGateway.markUnsupported(`probe:${code}`);
      LiveViewGateway.probeReason = `noService:${code}`;
      LiveViewGateway.probeOn = false;
      LiveViewGateway.probed = true;
      LiveViewGateway.probeAt = Date.now();
      return false;
    }
  }

  /** 用户在设置页重新打开实况窗时清掉探测缓存，避免要等一分钟才生效 */
  static invalidateProbe(): void {
    LiveViewGateway.probeAt = 0;
  }

  /**
   * 清掉「7 天不支持」标记并立刻重探一次。
   * 用途：AGC 刚开通权益 / 用户刚在系统设置里打开实况窗时，
   * 不必干等 7 天标记过期（旧实现没有这个入口，属于死路）。
   */
  static resetCapability(): void {
    DataStore.put(DataStore.KEY_NOTIFY_LV_UNSUPPORTED, '');
    LiveViewGateway.probeAt = 0;
    LiveViewGateway.probeOn = false;
    LiveViewGateway.probed = false;
    LogStore.log('实况窗', '能力重置', '手动', '清空不支持标记');
  }

  /** 本机是否被标记为不支持（设置页要显示原因） */
  static unsupported(): boolean {
    return LiveViewGateway.recentlyUnsupported();
  }

  private static recentlyUnsupported(): boolean {
    const raw: string = DataStore.get(DataStore.KEY_NOTIFY_LV_UNSUPPORTED);
    if (raw.length === 0) {
      return false;
    }
    const at: number = Number.parseInt(raw, 10);
    if (isNaN(at)) {
      return false;
    }
    return Date.now() - at < UNSUPPORTED_TTL_MS;
  }

  private static markUnsupported(reason: string): void {
    DataStore.put(DataStore.KEY_NOTIFY_LV_UNSUPPORTED, `${Date.now()}`);
    LogStore.log('实况窗', '标记不支持', reason, '7 天内不再尝试（可在设置页重新检测）');
  }

  /** 点击跳转（进入课程表） */
  private static async clickAgent(): Promise<WantAgent | undefined> {
    try {
      return await wantAgent.getWantAgent({
        wants: [{
          bundleName: BUNDLE_NAME,
          abilityName: 'EntryAbility',
          parameters: { 'open': 'schedule' }
        }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 1,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
    } catch (e) {
      return undefined;
    }
  }

  /**
   * 根据当前时间同步实况窗状态（幂等，可高频调用）。
   *
   * @param courses 今日及未来的课程实例（`CoursePlan.expand` 产出）
   * @param exams   考试列表（可空数组）
   */
  static async syncForNow(courses: Occurrence[], exams: ExamItem[], now: Date): Promise<void> {
    if (!NotifySettings.master() || !NotifySettings.liveView()) {
      return;
    }
    await LiveViewGateway.ensureRestore();
    const courseLead: number = NotifySettings.leadMinutes();
    const examLead: number = NotifySettings.examLeadMinutes();
    const grace: number = NotifySettings.liveViewGrace();
    const nowMin: number = LiveViewPlan.minOf(now);
    const target: LiveTarget | null = LiveViewPlan.pick(courses, exams, now, courseLead, grace, examLead);

    if (target === null) {
      if (LiveViewGateway.activeId > 0) {
        await LiveViewGateway.stop(LiveViewGateway.activeId);
      } else if (LiveViewGateway.fallbackOn) {
        await LiveViewGateway.clearFallback();
      }
      return;
    }

    const stage: string = LiveViewPlan.stageOf(target, nowMin);
    const sameCard: boolean = LiveViewGateway.activeId > 0 && LiveViewGateway.activeKey === target.key;
    if (!sameCard && LiveViewGateway.fallbackOn && LiveViewGateway.activeKey === target.key) {
      // 降级态：文案只在阶段变化时更新，不要每分钟重推一条通知
      if (stage === LiveViewGateway.lastStage) {
        return;
      }
    }
    if (sameCard) {
      const progress: number = LiveViewPlan.progressOf(target, nowMin);
      const stale: boolean = nowMin - LiveViewGateway.lastRenderMin >= PROGRESS_REFRESH_MIN;
      if (stage === LiveViewGateway.lastStage && progress === LiveViewGateway.lastProgress) {
        return;
      }
      if (stage === LiveViewGateway.lastStage && !stale) {
        return;
      }
    } else if (LiveViewGateway.activeId > 0) {
      await LiveViewGateway.stop(LiveViewGateway.activeId); // 换卡：先停旧的
    }
    await LiveViewGateway.render(target, nowMin, stage);
  }

  /** 实际渲染（创建或更新） */
  private static async render(target: LiveTarget, nowMin: number, stage: string): Promise<void> {
    const supported: boolean = await LiveViewGateway.probe();
    if (!supported) {
      await LiveViewGateway.fallbackOngoing(target, nowMin, stage);
      return;
    }
    const alive: number = LiveViewPlan.aliveSeconds(target, nowMin);
    const progress: number = LiveViewPlan.progressOf(target, nowMin);
    const where: string = target.location.length > 0 ? target.location : T('地点待定');
    const suffix: string = LiveViewGateway.suffixOf(target, nowMin, stage);

    const primary: liveViewManager.PrimaryData = {
      title: LiveViewGateway.titleOf(target, stage),
      content: [{ text: `${suffix} · ${LiveViewGateway.lineOf(target, where)}` }],
      keepTime: KEEP_SECONDS,
      aliveTime: alive,
      clickAction: await LiveViewGateway.clickAgent(),
      layoutData: LiveViewGateway.layoutOf(target, progress, where)
    };

    const lv: liveViewManager.LiveView = {
      id: target.id,
      event: LIVE_EVENT,
      lifeCycleMode: liveViewManager.LifeCycleMode.STOP_BY_APP,
      isMute: true,
      liveViewData: {
        primary: primary,
        capsule: LiveViewGateway.capsuleOf(target, nowMin, stage, progress, suffix)
      }
    };

    try {
      if (LiveViewGateway.activeId === target.id) {
        await liveViewManager.updateLiveView(lv);
        LogStore.log('实况窗', '更新', stage, `${target.name} ${progress}%`);
      } else {
        await liveViewManager.startLiveView(lv);
        LogStore.log('实况窗', '创建', '成功', `${target.name} 存活${Math.round(alive / 60)}分`);
      }
      LiveViewGateway.activeId = target.id;
      LiveViewGateway.activeKey = target.key;
      LiveViewGateway.fallbackOn = false;
      LiveViewGateway.lastStage = stage;
      LiveViewGateway.lastRenderMin = nowMin;
      LiveViewGateway.lastProgress = progress;
      DataStore.put(DataStore.KEY_NOTIFY_LV_ACTIVE, `${target.id}${ACTIVE_SEP}${target.key}`);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      LogStore.log('实况窗', '创建', '失败降级', `${err.code ?? ''} ${LogStore.errorOf(e as Object)}`);
      if (err.code === 1003500005 || err.code === 1003500004 || err.code === 801) {
        // 场景不匹配 / 权益未开通 / 系统不支持：标记 7 天，避免每分钟重试刷日志
        LiveViewGateway.markUnsupported(`code=${err.code}`);
      }
      await LiveViewGateway.fallbackOngoing(target, nowMin, stage);
    }
  }

  // ── 文案组装（全部走 T()，且**禁止拼句子**）──

  private static titleOf(t: LiveTarget, stage: string): string {
    const isExam: boolean = t.kind === LiveViewPlan.KIND_EXAM;
    if (stage === LiveStage.DURING) {
      return isExam ? T('{0}（考试中）', t.name) : T('{0}（上课中）', t.name);
    }
    if (stage === LiveStage.ENDED) {
      return isExam ? T('{0}（已结束）', t.name) : T('{0}（已下课）', t.name);
    }
    return isExam ? T('{0} {1} 开考', t.name, t.startText) : T('{0} {1} 上课', t.name, t.startText);
  }

  private static lineOf(t: LiveTarget, where: string): string {
    let s: string = `${t.startText}-${t.endText} · ${where}`;
    if (t.detail.length > 0) {
      s += ` · ${t.detail}`;
    }
    if (t.seat.length > 0) {
      s += ` · ${T('座位 {0}', t.seat)}`;
    }
    return s;
  }

  private static suffixOf(t: LiveTarget, nowMin: number, stage: string): string {
    if (stage === LiveStage.ENDED) {
      return T('已结束');
    }
    const n: number = LiveViewPlan.remainMinutes(t, nowMin, stage);
    if (stage === LiveStage.DURING) {
      return t.kind === LiveViewPlan.KIND_EXAM ? T('考试剩余 {0} 分钟', n) : T('剩余 {0} 分钟', n);
    }
    return T('还有 {0} 分钟', n);
  }

  private static layoutOf(t: LiveTarget, progress: number, where: string):
    liveViewManager.ProgressLayout | liveViewManager.FlightLayout {
    if (LIVE_STYLE === 'timer') {
      return {
        layoutType: liveViewManager.LayoutType.LAYOUT_TYPE_FLIGHT,
        firstTitle: t.startText,
        firstContent: where,
        lastTitle: t.endText,
        lastContent: t.detail
      };
    }
    // 进度条：颜色必须是 #AARRGGBB 八位（六位会被静默忽略）
    return {
      layoutType: liveViewManager.LayoutType.LAYOUT_TYPE_PROGRESS,
      progress: progress,
      color: '#FF3E7BFA',
      backgroundColor: '#1A3E7BFA',
      indicatorType: liveViewManager.IndicatorType.INDICATOR_TYPE_UNDISPLAYED
    };
  }

  private static capsuleOf(t: LiveTarget, nowMin: number, stage: string, progress: number, suffix: string):
    liveViewManager.ProgressCapsule | liveViewManager.TimerCapsule {
    if (LIVE_STYLE === 'timer') {
      const remain: number = LiveViewPlan.remainMinutes(t, nowMin, stage);
      // ⚠ `TimerCapsule` **没有** `capsuleCountdownPreset`（那是 `LiveViewTimer` 的字段，
      //   只对 PICKUP 模板里的 `${placeholder.timer}` 生效），所以这里不能指望
      //   进程被杀后胶囊自己翻牌 —— 真实行为是倒计时停在最后一次更新的时刻。
      const cap: liveViewManager.TimerCapsule = {
        type: liveViewManager.CapsuleType.CAPSULE_TYPE_TIMER,
        status: 1,
        content: stage === LiveStage.DURING
          ? (t.kind === LiveViewPlan.KIND_EXAM ? T('距收卷') : T('距下课'))
          : T('距上课 {0}', t.startText),
        time: Math.max(0, remain * 60000),
        isCountdown: true
      };
      return cap;
    }
    const cap: liveViewManager.ProgressCapsule = {
      type: liveViewManager.CapsuleType.CAPSULE_TYPE_PROGRESS,
      status: 1,
      max: 100,
      progress: progress,
      indeterminate: true,
      // 非空且 <128 字符，否则整条实况窗参数校验失败
      content: suffix.length > 0 ? suffix : T('进行中')
    };
    return cap;
  }

  /** 降级：常驻通知（同样保留到时间轴结束） */
  private static async fallbackOngoing(target: LiveTarget, nowMin: number, stage: string): Promise<void> {
    const stopMin: number = Math.max(LiveViewPlan.timelineEnd(target), nowMin + 1);
    // ── 等级分配（2.10.38 修正 2.10.37 的过度降级）──
    // 这张卡是实况窗不可用时的**唯一降级载体**，而「课前提醒」属于不能被遗漏的那类。
    // 真正的重复打扰有两层：
    //  ① `ReminderGateway` 已经排了课前提醒（受「课前提醒」开关控制）⇒ 常驻卡再响一次就是双份；
    //  ② 同一张常驻卡的反复刷新（每次 reschedule 都重推同 id）⇒ 由 `isAlertOnce` 抑制。
    // 所以：课前提醒已由别处负责 ⇒ 常驻卡全程只当看板，SILENT；
    //      课前提醒被关 ⇒ 常驻卡成了唯一载体，课前首次必须 URGENT 响一次。
    // 考试降级**恒 SILENT**：响铃职责在「考试提醒」写进系统日历的那三条里。
    const isExam: boolean = target.kind === LiveViewPlan.KIND_EXAM;
    const reminderOn: boolean = NotifySettings.classReminder();
    const alert: boolean = !isExam && stage === LiveStage.BEFORE && !reminderOn
      && LiveViewGateway.fallbackAlertKey !== target.key;
    if (alert) {
      LiveViewGateway.fallbackAlertKey = target.key;
    }
    const dayAt: Date = LiveViewGateway.dateOf(target.day);
    await PushNotifier.push({
      id: PushNotifier.ID_BASE_CLASS_ONGOING,
      group: 'class',
      title: LiveViewGateway.titleOf(target, stage),
      text: `${LiveViewGateway.suffixOf(target, nowMin, stage)} · ${LiveViewGateway.lineOf(target,
        target.location.length > 0 ? target.location : T('地点待定'))}`,
      open: 'schedule',
      ongoing: true,
      level: alert ? NotifyLevel.URGENT : NotifyLevel.SILENT,
      autoDeletedTime: new Date(dayAt.getTime() + stopMin * 60000).getTime()
    });
    LiveViewGateway.fallbackOn = true;
    LiveViewGateway.activeId = 0;
    LiveViewGateway.activeKey = target.key;
    LiveViewGateway.lastStage = stage;
    LiveViewGateway.lastRenderMin = nowMin;
    LogStore.log('实况窗', '降级', '常驻通知',
      `${target.name} level=${alert ? 'urgent（课前唯一载体）' : 'silent'}`);
  }

  /** 'yyyy-MM-dd' → 当日 0 点 */
  private static dateOf(day: string): Date {
    const parts: string[] = day.split('-');
    if (parts.length < 3) {
      return new Date();
    }
    const y: number = Number.parseInt(parts[0], 10);
    const m: number = Number.parseInt(parts[1], 10);
    const d: number = Number.parseInt(parts[2], 10);
    if (isNaN(y) || isNaN(m) || isNaN(d)) {
      return new Date();
    }
    return new Date(y, m - 1, d, 0, 0, 0, 0);
  }

  /** 已经用 URGENT 提示过的课次 key（只在「课前提醒开关关闭」时用于"只响一次"） */
  private static fallbackAlertKey: string = '';

  private static async clearFallback(): Promise<void> {
    await PushNotifier.cancel(PushNotifier.ID_BASE_CLASS_ONGOING);
    LiveViewGateway.fallbackOn = false;
    LiveViewGateway.activeKey = '';
    LiveViewGateway.lastStage = '';
    LiveViewGateway.lastRenderMin = -1;
    LiveViewGateway.lastProgress = -1;
    // 一并清掉"已响过"的标记：同一个 key 下次仍可正常提示（跨天/重排时不会误判为已提示）
    LiveViewGateway.fallbackAlertKey = '';
    LogStore.log('实况窗', '降级撤销', '完成', '常驻通知已清除');
  }

  /** 结束载荷：`capsule.status` 必须是 -1，否则系统认为仍在展示，卡不会消失 */
  private static stopPayload(id: number): liveViewManager.LiveView {
    // 用显式类型的局部变量而不是直接在联合类型位置写对象字面量：
    // ArkTS 对「联合类型 + 对象字面量」的额外属性检查很严（会报某字段不属于该联合），
    // 先按具体接口类型声明再返回，等价且能过编译。
    let capsule: liveViewManager.ProgressCapsule | liveViewManager.TimerCapsule;
    if (LIVE_STYLE === 'timer') {
      const t: liveViewManager.TimerCapsule = {
        type: liveViewManager.CapsuleType.CAPSULE_TYPE_TIMER,
        status: -1,
        content: '',
        time: 0,
        isCountdown: false
      };
      capsule = t;
    } else {
      const p: liveViewManager.ProgressCapsule = {
        type: liveViewManager.CapsuleType.CAPSULE_TYPE_PROGRESS,
        status: -1,
        max: 100,
        progress: 0,
        indeterminate: true,
        content: ''
      };
      capsule = p;
    }
    return {
      id: id,
      event: LIVE_EVENT,
      liveViewData: {
        primary: { title: '', content: [], keepTime: 0 },
        capsule: capsule
      }
    };
  }

  /** 停止指定 id 的实况窗 */
  static async stop(id: number): Promise<void> {
    try {
      await liveViewManager.stopLiveView(LiveViewGateway.stopPayload(id));
      LogStore.log('实况窗', '停止', '成功', `id=${id}`);
    } catch (e) {
      const code: number = Number((e as BusinessError).code ?? 0);
      // 1003500009 = 本就不存在，属正常（用户手动清掉了）
      if (code !== ERR_NOT_EXIST) {
        LogStore.log('实况窗', '停止', '失败', LogStore.errorOf(e as Object));
      }
    }
    await PushNotifier.cancel(PushNotifier.ID_BASE_CLASS_ONGOING);
    LiveViewGateway.fallbackOn = false;
    DataStore.put(DataStore.KEY_NOTIFY_LV_ACTIVE, '');
    LiveViewGateway.activeId = 0;
    LiveViewGateway.activeKey = '';
    LiveViewGateway.lastStage = '';
    LiveViewGateway.lastRenderMin = -1;
    LiveViewGateway.lastProgress = -1;
    // 已提示标记随课次一起失效：下一节课应重新判断要不要响
    LiveViewGateway.fallbackAlertKey = '';
  }

  /**
   * 进程重启后接管上次的实况窗（避免 startLiveView 报「已存在」→ 降级出两份）。
   * 会向系统核实一遍：进程被杀期间卡片可能已被用户/系统清掉，
   * 只信本地记录会导致后续一直走 updateLiveView 且永远失败。
   */
  private static async ensureRestore(): Promise<void> {
    if (LiveViewGateway.activeId > 0) {
      return;
    }
    const raw: string = DataStore.get(DataStore.KEY_NOTIFY_LV_ACTIVE);
    if (raw.length === 0) {
      return;
    }
    const parts: string[] = raw.split(ACTIVE_SEP);
    const id: number = Number.parseInt(parts[0], 10);
    if (isNaN(id) || id <= 0) {
      DataStore.put(DataStore.KEY_NOTIFY_LV_ACTIVE, '');
      return;
    }
    let alive: boolean = true;
    try {
      await liveViewManager.getActiveLiveView(id);
    } catch (e) {
      const code: number = Number((e as BusinessError).code ?? 0);
      if (code === ERR_NOT_EXIST) {
        alive = false;
      }
      // 其它错误（服务未起等）保持乐观，交给 start/update 自己兜
    }
    if (!alive) {
      DataStore.put(DataStore.KEY_NOTIFY_LV_ACTIVE, '');
      LogStore.log('实况窗', '恢复', '已失效', `id=${id} 系统侧不存在`);
      return;
    }
    LiveViewGateway.activeId = id;
    LiveViewGateway.activeKey = parts.length > 1 ? parts[1] : '';
    LogStore.log('实况窗', '恢复', '接管上次', `id=${id}`);
  }

  /** 停止当前所有（关开关/退出登录） */
  static async stopAll(): Promise<void> {
    await LiveViewGateway.ensureRestore();
    if (LiveViewGateway.activeId > 0) {
      await LiveViewGateway.stop(LiveViewGateway.activeId);
    } else {
      await PushNotifier.cancel(PushNotifier.ID_BASE_CLASS_ONGOING);
      DataStore.put(DataStore.KEY_NOTIFY_LV_ACTIVE, '');
      LiveViewGateway.fallbackOn = false;
      LiveViewGateway.activeKey = '';
      LiveViewGateway.lastStage = '';
      LiveViewGateway.lastRenderMin = -1;
      LiveViewGateway.lastProgress = -1;
    }
  }

  /** 进程不在时记录的"待停止"（下次前台补执行） */
  static markPendingStop(): void {
    DataStore.put(DataStore.KEY_NOTIFY_PENDING_STOP, '1');
  }

  static async runPendingStop(): Promise<void> {
    if (DataStore.get(DataStore.KEY_NOTIFY_PENDING_STOP) !== '1') {
      return;
    }
    DataStore.put(DataStore.KEY_NOTIFY_PENDING_STOP, '0');
    await LiveViewGateway.stopAll();
  }

  /**
   * 状态摘要（设置页顶部 / 诊断区共用）。
   * 返回 `state` 供界面选语气，**不要**让界面去匹配 `title` 里的译文子串。
   */
  static status(): LiveViewStatus {
    if (LiveViewGateway.recentlyUnsupported()) {
      // 同样是"不支持"，原因不同，用户能做的事也不同：
      //   · 设备/服务侧没有实况窗（平板、部分机型）→ 无解，只能说明清楚；
      //   · 权益未开通（AGC 场景不匹配 / 权益没通过）→ 开发侧要处理，不是用户能修的。
      const noService: boolean = LiveViewGateway.probeReason.indexOf('noService') === 0;
      return {
        state: 'unsupported',
        title: noService ? T('本机未提供实况窗服务') : T('实况窗权益未开通'),
        detail: noService ? T('已降级为常驻通知，提醒功能不受影响') : T('开通后重新检测即可生效')
      };
    }
    if (LiveViewGateway.activeId > 0) {
      return { state: 'active', title: T('正在展示'), detail: '' };
    }
    if (LiveViewGateway.fallbackOn) {
      // ⚠ 降级原因必须说清是"设备没有服务"还是"开关被关"，否则用户不知道能不能自救
      return {
        state: 'fallback',
        title: T('已降级为通知'),
        detail: LiveViewGateway.probeReason === 'switchOff'
          ? T('实况窗开关已关闭，可在系统设置中为「南依助手」打开')
          : T('本机未提供实况窗服务，已用常驻通知代替')
      };
    }
    if (!NotifySettings.master() || !NotifySettings.liveView()) {
      return { state: 'off', title: T('未开启'), detail: '' };
    }
    // ⚠ 关键：开关都开着 ≠ 实况窗能用。
    //   真机实测（MatePad Edge / ADY-AL00 两台均无实况窗系统服务）：
    //   探测抛 1003500003 后 `recentlyUnsupported()` 为真，但旧实现走到这里
    //   仍然无条件返回「已就绪」，用户看到绿灯却永远等不到卡片 —— 假阳性。
    //   三态：没探测过就乐观显示「已就绪」；探测过且不通，就如实说清。
    if (LiveViewGateway.probed && !LiveViewGateway.probeOn) {
      const noService: boolean = LiveViewGateway.probeReason.indexOf('noService') === 0
        || LiveViewGateway.probeReason === 'unsupported';
      return {
        state: 'unsupported',
        title: noService ? T('本机未提供实况窗服务') : T('实况窗开关已关闭'),
        detail: noService ? T('已降级为常驻通知，提醒功能不受影响')
          : T('实况窗开关已关闭，可在系统设置中为「南依助手」打开')
      };
    }
    return { state: 'ready', title: T('已就绪'), detail: '' };
  }
}
