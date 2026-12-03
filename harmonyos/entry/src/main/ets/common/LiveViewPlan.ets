/**
 * 实况窗「上哪张卡」的纯逻辑层（零平台依赖，可离线穷举验证）
 *
 * 为什么单独拆一层：
 *  `LiveViewGateway` 里混着 `@kit.LiveViewKit` 调用，任何选卡逻辑都只能靠真机试。
 *  把「谁该上卡 / 进度多少 / 还能活多久」抽出来之后，`tools/oneoff/liveview_state_check.py`
 *  可以对 48 小时逐分钟穷举，把「两张卡同时活跃」「进度条倒退」这类问题在装包前就抓出来。
 *
 * 本文件**不得** import 任何 `@kit.*`，只允许 `model/` 里的纯 interface。
 *
 * 时间轴设计（关键，别改回两段式）：
 *   一张卡从「提醒触发」活到「结束 + 保留」：
 *     timelineStart = 开课(开考) - leadMin
 *     timelineEnd   = 下课(收卷) + graceMin
 *     progress      = (now - timelineStart) / (timelineEnd - timelineStart) * 100
 *   进度单调递增。若拆成「课前倒计时」+「课中进度」两段，进度条会在上课瞬间从 ~50% 掉回 0，
 *   肉眼可见的 bug，所以必须用单条时间轴。
 */
import { ExamItem } from '../model/Models';
import { Occurrence } from '../model/NotifyModels';

/** 一天 1440 分钟 */
const DAY_MIN: number = 1440;
/** 考试时间解析失败时的兜底时长（分钟）：教务偶尔只给开始时间 */
const EXAM_FALLBACK_SPAN: number = 120;

/** `HH:mm-HH:mm` 解析结果 */
export interface TimeSpan {
  startMin: number;
  endMin: number;
  /** true = 原文只给了开始时间，结束时间按兜底时长推出来 */
  assumed: boolean;
}

/**
 * 一张待展示的实况窗。
 * 注意**不含任何文案**：文案由 Gateway 用 `T()` 现拼，避免本层被语言环境污染。
 */
export interface LiveTarget {
  /** 'course' / 'exam' */
  kind: string;
  /** 稳定标识（课程含周次/提前量，考试含日期/科目） */
  key: string;
  /** 实况窗 id（稳定数字，与代理提醒 id 同源算法但属不同命名空间） */
  id: number;
  name: string;
  location: string;
  /** 副信息：课程 = 「第1-2节」；考试 = 考试类型（期末/期中/补考） */
  detail: string;
  /** 座位号（仅考试，课程为空串） */
  seat: string;
  /** yyyy-MM-dd */
  day: string;
  /** 当日分钟数 */
  startMin: number;
  endMin: number;
  /** HH:mm */
  startText: string;
  endText: string;
  /** 提前量（分钟） */
  leadMin: number;
  /** 结束后保留（分钟）：课程取用户设置，考试恒 0（收卷即消失） */
  graceMin: number;
  /** 优先级：小者胜。0 考试进行中 / 1 考试待开考 / 2 课程进行中 / 3 课程待上课 */
  rank: number;
}

/** 卡片所处阶段（决定文案与胶囊形态） */
export enum LiveStage {
  BEFORE = 'before',
  DURING = 'during',
  ENDED = 'ended'
}

export class LiveViewPlan {
  static readonly KIND_COURSE: string = 'course';
  static readonly KIND_EXAM: string = 'exam';

  static readonly RANK_EXAM_DURING: number = 0;
  static readonly RANK_EXAM_BEFORE: number = 1;
  static readonly RANK_COURSE_DURING: number = 2;
  static readonly RANK_COURSE_BEFORE: number = 3;

  // ── 时间工具（不依赖 DateUtil，保证本层可独立跑）──

  static pad(n: number): string {
    return n < 10 ? `0${n}` : `${n}`;
  }

  /** yyyy-MM-dd */
  static dayOf(d: Date): string {
    return `${d.getFullYear()}-${LiveViewPlan.pad(d.getMonth() + 1)}-${LiveViewPlan.pad(d.getDate())}`;
  }

  /** 当日分钟数（0:00 起） */
  static minOf(d: Date): number {
    return d.getHours() * 60 + d.getMinutes();
  }

  /** 分钟数 → HH:mm（支持跨日/负数，用于兜底文案） */
  static textOf(min: number): string {
    const m: number = ((min % DAY_MIN) + DAY_MIN) % DAY_MIN;
    return `${LiveViewPlan.pad(Math.floor(m / 60))}:${LiveViewPlan.pad(m % 60)}`;
  }

  /**
   * 解析 `10:00-12:00`。
   *
   * 教务给的 `ExamItem.timeRange` 只有字符串，实际见过 `10:00-12:00`、`10:00~12:00`、
   * 全角冒号、以及**只有开始时间**这几种形态，所以这里全部兜住。
   * 解析不出来返回 null（调用方必须跳过，不能拿 0 当时间）。
   */
  static parseTimeRange(raw: string): TimeSpan | null {
    if (raw === undefined || raw === null) {
      return null;
    }
    let s: string = raw.trim();
    if (s.length === 0) {
      return null;
    }
    // 归一化分隔符（不用正则：ArkTS 下 String.replace 的字面量正则行为不一致）
    const colonVariants: string[] = ['：', '∶'];
    for (const v of colonVariants) {
      s = s.split(v).join(':');
    }
    const dashVariants: string[] = ['~', '—', '–', '－', '至', ' '];
    for (const v of dashVariants) {
      s = s.split(v).join('-');
    }
    const parts: string[] = s.split('-');
    const startMin: number = LiveViewPlan.hhmm(parts[0]);
    if (startMin < 0) {
      return null;
    }
    let endMin: number = parts.length > 1 ? LiveViewPlan.hhmm(parts[1]) : -1;
    if (endMin === startMin) {
      // 「10:00-10:00」这类脏数据：当没给结束时间
      endMin = -1;
    }
    let assumed: boolean = false;
    if (endMin < 0) {
      assumed = true;
      endMin = Math.min(DAY_MIN, startMin + EXAM_FALLBACK_SPAN);
    }
    if (endMin <= startMin) {
      return null; // 跨日的考试不接管，宁可不显示也不能显示错时间
    }
    return { startMin: startMin, endMin: endMin, assumed: assumed };
  }

  private static hhmm(t: string): number {
    const v: string[] = t.trim().split(':');
    if (v.length < 2) {
      return -1;
    }
    const h: number = Number.parseInt(v[0], 10);
    const m: number = Number.parseInt(v[1], 10);
    if (isNaN(h) || isNaN(m) || h < 0 || h > 24 || m < 0 || m > 59) {
      return -1;
    }
    const total: number = h * 60 + m;
    return total > DAY_MIN ? -1 : total;
  }

  /** 「第1节」/「第1-2节」（与 CoursePlan.sectionText 输出保持完全一致） */
  static sectionText(startSection: number, endSection: number): string {
    if (startSection === endSection) {
      return `第${startSection}节`;
    }
    return `第${startSection}-${endSection}节`;
  }

  /** 稳定数字 id（算法与 CoursePlan.stableId 一致：同一节课在任何入口都得到同一 id） */
  static stableId(key: string): number {
    let h: number = 0;
    for (let i: number = 0; i < key.length; i++) {
      h = (h * 31 + key.charCodeAt(i)) & 0x7fffffff;
    }
    return 10000 + (h % 990000);
  }

  // ── 目标构造 ──

  static courseOf(o: Occurrence, nowMin: number, leadMin: number, graceMin: number): LiveTarget {
    return {
      kind: LiveViewPlan.KIND_COURSE,
      key: o.key,
      id: LiveViewPlan.stableId(o.key),
      name: o.name,
      location: o.location,
      detail: LiveViewPlan.sectionText(o.startSection, o.endSection),
      seat: '',
      day: o.date,
      startMin: o.startMin,
      endMin: o.endMin,
      startText: o.startText,
      endText: o.endText,
      leadMin: leadMin,
      graceMin: graceMin,
      rank: nowMin >= o.startMin ? LiveViewPlan.RANK_COURSE_DURING : LiveViewPlan.RANK_COURSE_BEFORE
    };
  }

  /** 考试解析不出时间时返回 null（调用方跳过） */
  static examOf(e: ExamItem, nowMin: number, leadMin: number): LiveTarget | null {
    const span: TimeSpan | null = LiveViewPlan.parseTimeRange(e.timeRange);
    if (span === null) {
      return null;
    }
    const key: string = `exam|${e.date}|${e.courseName}`;
    return {
      kind: LiveViewPlan.KIND_EXAM,
      key: key,
      id: LiveViewPlan.stableId(key),
      name: e.courseName,
      location: e.location,
      detail: e.examType,
      seat: e.seat,
      day: e.date,
      startMin: span.startMin,
      endMin: span.endMin,
      startText: LiveViewPlan.textOf(span.startMin),
      endText: LiveViewPlan.textOf(span.endMin),
      leadMin: leadMin,
      // 考试结束后立刻收卡：考完还在通知栏挂着，用户会以为还有下一场
      graceMin: 0,
      rank: nowMin >= span.startMin ? LiveViewPlan.RANK_EXAM_DURING : LiveViewPlan.RANK_EXAM_BEFORE
    };
  }

  // ── 选卡 ──

  /**
   * 选出当前唯一应展示的卡；无则 null。
   *
   * 存活窗口 = `[开课(开考) - lead, 下课(收卷) + grace)`。
   * ⚠ 历史 bug：旧实现把课程窗口写成 `[T-lead, min(T+grace, T_end))`，
   *   grace 默认 10 分钟 ⇒ 上课 10 分钟整张卡就被 stop 掉了，
   *   而 `render()` 的 `aliveTime` 又按「到下课」算，两处自相矛盾。
   *   现在统一到上面这条窗口，`grace` 的含义明确为「下课后保留」。
   */
  static pick(courses: Occurrence[], exams: ExamItem[], now: Date,
    courseLead: number, graceMin: number, examLead: number): LiveTarget | null {
    const day: string = LiveViewPlan.dayOf(now);
    const nowMin: number = LiveViewPlan.minOf(now);
    let best: LiveTarget | null = null;

    for (const o of courses) {
      if (o.date !== day) {
        continue;
      }
      if (nowMin < o.startMin - courseLead || nowMin >= o.endMin + graceMin) {
        continue;
      }
      best = LiveViewPlan.better(LiveViewPlan.courseOf(o, nowMin, courseLead, graceMin), best);
    }

    for (const e of exams) {
      if (e.date !== day) {
        continue;
      }
      const t: LiveTarget | null = LiveViewPlan.examOf(e, nowMin, examLead);
      if (t === null) {
        continue;
      }
      if (nowMin < t.startMin - examLead || nowMin >= t.endMin) {
        continue;
      }
      best = LiveViewPlan.better(t, best);
    }
    return best;
  }

  /**
   * 全序比较（最后一维 `key` 保证无并列）。
   * 没有全序的话，两个候选在同 rank/同分钟时会每 60s 交替胜出 ⇒ 卡片反复重建。
   */
  private static better(a: LiveTarget, b: LiveTarget | null): LiveTarget {
    if (b === null) {
      return a;
    }
    if (a.rank !== b.rank) {
      return a.rank < b.rank ? a : b;
    }
    if (a.day !== b.day) {
      return a.day < b.day ? a : b;
    }
    if (a.startMin !== b.startMin) {
      return a.startMin < b.startMin ? a : b;
    }
    if (a.id !== b.id) {
      return a.id < b.id ? a : b;
    }
    return a.key <= b.key ? a : b;
  }

  // ── 派生量 ──

  static stageOf(t: LiveTarget, nowMin: number): LiveStage {
    if (nowMin < t.startMin) {
      return LiveStage.BEFORE;
    }
    if (nowMin >= t.endMin) {
      return LiveStage.ENDED;
    }
    return LiveStage.DURING;
  }

  /** 时间轴起点（分钟，可能为负：早于当日 0 点的课前提醒） */
  static timelineStart(t: LiveTarget): number {
    return t.startMin - t.leadMin;
  }

  /** 时间轴终点（分钟） */
  static timelineEnd(t: LiveTarget): number {
    return t.endMin + t.graceMin;
  }

  /** 进度百分比 0~100（进度条与胶囊共用） */
  /**
   * 「这节课上到哪了」进度 0~100 —— 进度条与胶囊的唯一口径。
   *
   * ⚠ **不要退回时间轴进度**。时间轴进度 = `(now - (开始-提前量)) / ((结束+保留) - (开始-提前量))`，
   *   课前就会从 0 一路涨到 ~40%，而实况窗模板的进度条语义是「本事件完成度」：
   *   用户还没进教室就看到进度条跑了一小半，会以为这节课已经上过一段（真机反馈）。
   *   另一条路（拆成课前倒计时 + 课中进度两段）会让进度在上课瞬间从 50% 掉回 0，更糟。
   *
   * 现在的分段：课前恒 0（胶囊交给系统跑 indeterminate 动画）、课中按上课时长线性、
   * 课后满格。单调性仍然成立（0 → 0~100 → 100），`liveview_state_check.py`
   * 的「进度不得倒退」断言照旧有效。
   */
  static progressOf(t: LiveTarget, nowMin: number): number {
    if (nowMin <= t.startMin) {
      return 0;
    }
    if (nowMin >= t.endMin) {
      return 100;
    }
    const span: number = t.endMin - t.startMin;
    if (span <= 0) {
      return 100;
    }
    const p: number = Math.round(((nowMin - t.startMin) / span) * 100);
    return Math.max(0, Math.min(100, p));
  }

  /**
   * 时间轴进度 0~100（含课前提前量与课后保留）。
   *
   * 只用于诊断/日志口径（"这张卡活到时间轴的百分之几"），**不上屏**：
   * 课前它就在涨，当进度条用会误导。上屏一律用 `progressOf`。
   */
  static timelineProgressOf(t: LiveTarget, nowMin: number): number {
    const s: number = LiveViewPlan.timelineStart(t);
    const e: number = LiveViewPlan.timelineEnd(t);
    if (e <= s) {
      return 100;
    }
    const p: number = Math.round(((nowMin - s) / (e - s)) * 100);
    return Math.max(0, Math.min(100, p));
  }

  /**
   * 存活秒数，已夹到 SDK 允许的 `[15, 28800]`。
   * 28800 秒 = 8 小时是硬上限：考试提前量因此不能用 24h，
   * 否则卡会在半夜自己消失，用户早上出门就看不到。
   */
  static aliveSeconds(t: LiveTarget, nowMin: number): number {
    const s: number = Math.max(15, Math.min(28800, (LiveViewPlan.timelineEnd(t) - nowMin) * 60));
    return Math.round(s);
  }

  /** 距开始 / 距结束的分钟数（阶段不同含义不同，调用方按 stage 取） */
  static remainMinutes(t: LiveTarget, nowMin: number, stage: string): number {
    const target: number = stage === LiveStage.BEFORE ? t.startMin : t.endMin;
    return Math.max(0, target - nowMin);
  }
}
