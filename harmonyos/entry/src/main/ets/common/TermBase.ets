/**
 * 学期基线（TermBase）—— 「第几周」的唯一事实来源
 *
 * 背景：项目里曾把开学日与总周数写死在 DateUtil 里（9-01 / 次年 3-01 / 19 周，仅对 2026-2027-1 特判），
 * 导致换学年后课表周次整体偏移，且卡片（FormExtensionAbility 独立进程）与页面各推各的周次。
 *
 * 本模块把「某学期从哪天开始、一共几周、学期是否在进行中」收敛为唯一解析器，优先级为：
 *   1. custom   —— 用户在「课表 → 设置 → 开学时间」里自定义的开学日（DataStore.custom_term_start）
 *   2. calendar —— 教务校历缓存（DataStore.cache_jwc_cal_v2，含教学周次行，取「第 1 周」那一列）
 *   3. table    —— 内置多学年映射表 + 本地可覆盖层（DataStore.term_baseline_table，新学年免发版补录）
 *   4. rule     —— 按学年规则推算（9-01 / 次年 3-01），周数取 DataStore.term_total_weeks_default
 *
 * 依赖方向：TermBase → DataStore / DateUtil / Models / TeachingCalendar。
 * 反向依赖会成环（DataStore 已 import DateUtil），因此 **DateUtil 不得 import 本模块**；
 * DateUtil 里的 buildCurrentTerm / defaultTermStart 等已标 @deprecated，新代码请用本模块。
 *
 * 适用进程：UIAbility 与 FormExtensionAbility（卡片）都可调用，前提是已 DataStore.init()。
 */
import { DataStore } from './DataStore';
import { DateUtil } from './DateUtil';
import { TermInfo } from '../model/Models';
import { TeachingCalendar } from '../model/TeachingCalendar';

const DAY_MS: number = 24 * 60 * 60 * 1000;

/** 周数合法区间（防止校历解析出 0 周或 60 周这类脏数据把课表撑爆） */
const MIN_WEEKS: number = 15;
const MAX_WEEKS: number = 30;

/** 基线来源，便于排查「周次为什么不对」 */
export type TermSource = 'custom' | 'calendar' | 'table' | 'rule';

/** 映射表条目 */
export interface TermTableEntry {
  startDate: string;
  endDate: string;
  totalWeeks: number;
}

/** 解析结果 */
export interface TermBaseline {
  id: string;
  label: string;
  startDate: string;
  endDate: string;
  totalWeeks: number;
  source: TermSource;
}

export class TermBase {
  /** 规则兜底周数（未设置且无校历时使用） */
  static readonly RULE_WEEKS: number = 19;

  /** 进程内记忆：同一学期反复解析（课表每帧都问周次）时避免重复读 Preferences */
  private static memo: Map<string, TermBaseline> = new Map<string, TermBaseline>();

  // ────────────────────────── 学期 id / 标签 ──────────────────────────

  /** 由日期推当前学期 id：9 月及以后为第一学期，其余为第二学期（与正方 xnm/xqm 口径一致） */
  static termIdOf(date: Date): string {
    const year: number = date.getFullYear();
    const month: number = date.getMonth() + 1;
    const first: boolean = month >= 9;
    const beginYear: number = first ? year : year - 1;
    return `${beginYear}-${beginYear + 1}-${first ? 1 : 2}`;
  }

  /** 2026-2027-1 -> 2026-2027学年 第一学期 */
  static labelOf(id: string): string {
    const parts: string[] = id.split('-');
    const beginYear: string = parts[0] ?? '';
    const endYear: string = parts[1] ?? '';
    const suffix: string = parts[parts.length - 1] ?? '1';
    return `${beginYear}-${endYear}学年 ${suffix === '2' ? '第二学期' : '第一学期'}`;
  }

  /** 学期后缀 '1' / '2' */
  private static suffixOf(id: string): string {
    const parts: string[] = id.split('-');
    return parts[parts.length - 1] ?? '1';
  }

  /** 该学期的起始学年（2026-2027-2 -> 2026） */
  private static beginYearOf(id: string): number {
    const parts: string[] = id.split('-');
    return Number.parseInt(parts[0] ?? '0', 10);
  }

  // ────────────────────────── 四个来源 ──────────────────────────

  /** 优先级 4：按学年规则推算开学日（原 DateUtil.defaultTermStart 逻辑） */
  static ruleStart(id: string): string {
    const y: number = TermBase.beginYearOf(id);
    return TermBase.suffixOf(id) === '2' ? `${y + 1}-03-01` : `${y}-09-01`;
  }

  /** 规则兜底条目 */
  private static ruleEntry(id: string): TermTableEntry {
    const start: string = TermBase.ruleStart(id);
    const weeks: number = DataStore.termTotalWeeks();
    const e: TermTableEntry = {
      startDate: start,
      endDate: TermBase.endOfWeeks(start, weeks),
      totalWeeks: weeks
    };
    return e;
  }

  /** 内置多学年映射表（真实校历沉淀；缺失学年走 ruleEntry） */
  private static builtinTable(): Record<string, TermTableEntry> {
    const t: Record<string, TermTableEntry> = {};
    t['2024-2025-1'] = { startDate: '2024-09-02', endDate: '2025-01-12', totalWeeks: 19 };
    t['2024-2025-2'] = { startDate: '2025-02-24', endDate: '2025-07-06', totalWeeks: 19 };
    t['2025-2026-1'] = { startDate: '2025-09-01', endDate: '2026-01-18', totalWeeks: 19 };
    t['2025-2026-2'] = { startDate: '2026-03-02', endDate: '2026-07-12', totalWeeks: 19 };
    // 官方校历：9 月 5 日报到注册、9 月 7 日（周一）开始上课，18 周教学 + 考试周 → 19 周
    t['2026-2027-1'] = { startDate: '2026-09-07', endDate: '2027-01-15', totalWeeks: 19 };
    t['2026-2027-2'] = { startDate: '2027-03-01', endDate: '2027-07-11', totalWeeks: 19 };
    t['2027-2028-1'] = { startDate: '2027-09-06', endDate: '2028-01-16', totalWeeks: 19 };
    t['2027-2028-2'] = { startDate: '2028-02-28', endDate: '2028-07-09', totalWeeks: 19 };
    return t;
  }

  /** 优先级 3：映射表（内置 + 本地覆盖层） */
  static tableOf(id: string): TermTableEntry | null {
    const t: Record<string, TermTableEntry> = TermBase.builtinTable();
    // 本地覆盖层：{ "2027-2028-1": {"startDate":"...","endDate":"...","totalWeeks":19} }
    const raw: string = DataStore.get(DataStore.KEY_TERM_TABLE_JSON);
    if (raw.length > 0) {
      try {
        const over: Record<string, TermTableEntry> = JSON.parse(raw) as Record<string, TermTableEntry>;
        const keys: string[] = Object.keys(over);
        for (let i = 0; i < keys.length; i++) {
          const k: string = keys[i];
          const v: TermTableEntry = over[k];
          if (v !== null && v !== undefined && typeof v.startDate === 'string' && v.startDate.length === 10) {
            t[k] = {
              startDate: v.startDate,
              endDate: typeof v.endDate === 'string' ? v.endDate : '',
              totalWeeks: typeof v.totalWeeks === 'number' ? v.totalWeeks : 0
            };
          }
        }
      } catch (e) {
        // 覆盖层损坏 → 只用内置表，不影响主流程
      }
    }
    const hit: TermTableEntry | undefined = t[id];
    return hit === undefined ? null : hit;
  }

  /** 写本地覆盖层（校历学习结果 / 手动补录），并发写极少，直接整体重写 */
  static putTable(id: string, entry: TermTableEntry): void {
    let over: Record<string, TermTableEntry> = {};
    const raw: string = DataStore.get(DataStore.KEY_TERM_TABLE_JSON);
    if (raw.length > 0) {
      try {
        over = JSON.parse(raw) as Record<string, TermTableEntry>;
      } catch (e) {
        over = {};
      }
    }
    over[id] = entry;
    DataStore.put(DataStore.KEY_TERM_TABLE_JSON, JSON.stringify(over));
    TermBase.invalidate();
  }

  /** 读取校历缓存（结构：{sourceArticleUrl, sourcePdfUrl, data:'<TeachingCalendar JSON>'}） */
  static cachedCalendar(): TeachingCalendar | null {
    const raw: string = DataStore.loadJSON(DataStore.KEY_JWC_CAL);
    if (raw.length === 0) {
      return null;
    }
    try {
      const obj: Record<string, string> = JSON.parse(raw) as Record<string, string>;
      const data: string = obj['data'] ?? '';
      if (data.length === 0) {
        return null;
      }
      return JSON.parse(data) as TeachingCalendar;
    } catch (e) {
      return null;
    }
  }

  /**
   * 优先级 2：教务校历。
   * 关键点：校历首列常是「报到/预备周」（weekNumbers 为 0），直接拿 cal.startDate 会让周次整体偏移。
   * 这里改取「教学周次 = 1」那一列对应的周一日期；周数取 weekNumbers 的最大值。
   */
  static calendarOf(id: string): TermTableEntry | null {
    const cal: TeachingCalendar | null = TermBase.cachedCalendar();
    if (cal === null) {
      return null;
    }
    const start: string = TermBase.calendarStart(cal);
    if (start.length !== 10 || !TermBase.calendarMatches(id, start)) {
      return null; // 缓存的是别的学期 → 不用，避免串期
    }
    let maxWeek: number = 0;
    for (let i = 0; i < cal.weekNumbers.length; i++) {
      const w: number = cal.weekNumbers[i];
      if (w > maxWeek) {
        maxWeek = w;
      }
    }
    const weeks: number = maxWeek >= MIN_WEEKS && maxWeek <= MAX_WEEKS
      ? maxWeek
      : TermBase.weeksBetween(start, cal.endDate);
    const e: TermTableEntry = {
      startDate: start,
      endDate: cal.endDate.length === 10 ? cal.endDate : TermBase.endOfWeeks(start, weeks),
      totalWeeks: TermBase.clampWeeks(weeks)
    };
    return e;
  }

  /** 校历里「第 1 教学周」的周一日期（找不到则退回 cal.startDate） */
  private static calendarStart(cal: TeachingCalendar): string {
    const idx: number = cal.weekNumbers.indexOf(1);
    if (idx >= 0 && cal.rows.length > 0) {
      const dates: string[] = cal.rows[0].dates;
      if (idx < dates.length) {
        const d: string = dates[idx];
        if (d.length === 10) {
          return d;
        }
      }
    }
    return cal.startDate;
  }

  /** 校历是否属于该学期：第一学期开学应在 7~12 月，第二学期应在 1~5 月 */
  private static calendarMatches(id: string, start: string): boolean {
    if (start.length !== 10) {
      return false;
    }
    const d: Date = DateUtil.parse(start);
    const y: number = d.getFullYear();
    const m: number = d.getMonth() + 1;
    const beginYear: number = TermBase.beginYearOf(id);
    if (TermBase.suffixOf(id) === '2') {
      return y === beginYear + 1 && m >= 1 && m <= 5;
    }
    return y === beginYear && m >= 7 && m <= 12;
  }

  /** 校历拉取成功后回写映射表，这样即使缓存被清也不丢基线 */
  static rememberCalendar(cal: TeachingCalendar, id: string): void {
    const start: string = TermBase.calendarStart(cal);
    if (start.length !== 10 || !TermBase.calendarMatches(id, start)) {
      return;
    }
    let maxWeek: number = 0;
    for (let i = 0; i < cal.weekNumbers.length; i++) {
      if (cal.weekNumbers[i] > maxWeek) {
        maxWeek = cal.weekNumbers[i];
      }
    }
    const weeks: number = maxWeek > 0 ? TermBase.clampWeeks(maxWeek) : TermBase.weeksBetween(start, cal.endDate);
    const e: TermTableEntry = {
      startDate: start,
      endDate: cal.endDate.length === 10 ? cal.endDate : TermBase.endOfWeeks(start, weeks),
      totalWeeks: weeks
    };
    // 与已有条目一致则跳过写入（getTeachingCalendar 每次进首页都会调用，避免无谓 IO）
    const old: TermTableEntry | null = TermBase.tableOf(id);
    if (old !== null && old.startDate === e.startDate && old.endDate === e.endDate && old.totalWeeks === e.totalWeeks) {
      return;
    }
    TermBase.putTable(id, e);
  }

  // ────────────────────────── 主入口 ──────────────────────────

  /** 解析某学期基线（带进程内记忆，改设置后请先 invalidate） */
  static resolve(id: string): TermBaseline {
    const hit: TermBaseline | undefined = TermBase.memo.get(id);
    if (hit !== undefined) {
      return hit;
    }
    const table: TermTableEntry | null = TermBase.tableOf(id);
    const seed: TermTableEntry = table !== null ? table : TermBase.ruleEntry(id);
    let startDate: string = seed.startDate;
    let endDate: string = seed.endDate;
    let totalWeeks: number = seed.totalWeeks > 0 ? TermBase.clampWeeks(seed.totalWeeks) : TermBase.RULE_WEEKS;
    let source: TermSource = table !== null ? 'table' : 'rule';

    // 校历优先于映射表（校历更新更及时）
    const cal: TermTableEntry | null = TermBase.calendarOf(id);
    if (cal !== null) {
      startDate = cal.startDate;
      endDate = cal.endDate;
      totalWeeks = TermBase.clampWeeks(cal.totalWeeks);
      source = 'calendar';
    }

    // 用户自定义开学日优先级最高（但周数仍沿用校历/映射表）
    if (DataStore.termStartMode() === 'custom') {
      const custom: string = DataStore.getCustomTermStart(id);
      if (custom.length === 10) {
        startDate = custom;
        source = 'custom';
      }
    }

    if (endDate.length !== 10) {
      endDate = TermBase.endOfWeeks(startDate, totalWeeks);
    }
    const b: TermBaseline = {
      id: id,
      label: TermBase.labelOf(id),
      startDate: startDate,
      endDate: endDate,
      totalWeeks: totalWeeks,
      source: source
    };
    TermBase.memo.set(id, b);
    return b;
  }

  /** 按当前日期解析当前学期（默认以系统时间为准） */
  static resolveCurrent(now?: Date): TermBaseline {
    const d: Date = now === undefined ? new Date() : now;
    return TermBase.resolve(TermBase.termIdOf(d));
  }

  /** 基线 -> 页面/接口使用的 TermInfo */
  static toTermInfo(b: TermBaseline): TermInfo {
    const t: TermInfo = { id: b.id, label: b.label, startDate: b.startDate, totalWeeks: b.totalWeeks };
    return t;
  }

  /** 当前学期 TermInfo（最常用的一行） */
  static currentTerm(now?: Date): TermInfo {
    return TermBase.toTermInfo(TermBase.resolveCurrent(now));
  }

  /** 套用用户自定义开学日（等价于原 JwApi.applyCustomStart，供其委托） */
  static applyCustom(term: TermInfo): TermInfo {
    if (DataStore.termStartMode() !== 'custom') {
      return term;
    }
    const custom: string = DataStore.getCustomTermStart(term.id);
    if (custom.length !== 10) {
      return term;
    }
    const out: TermInfo = { id: term.id, label: term.label, startDate: custom, totalWeeks: term.totalWeeks };
    return out;
  }

  /** 清空记忆（改开学日 / 改来源 / 清缓存 / 拉到新校历后必须调用） */
  static invalidate(): void {
    TermBase.memo.clear();
  }

  /** 当前学期是否在进行中（配合 weekOfTerm 使用） */
  static statusOf(id: string, now?: Date): string {
    const b: TermBaseline = TermBase.resolve(id);
    const d: Date = now === undefined ? new Date() : now;
    const week: number = DateUtil.weekOfTerm(TermBase.toTermInfo(b), d);
    if (week < 1) {
      return 'beforeTerm';
    }
    if (week > b.totalWeeks) {
      return 'afterTerm';
    }
    return 'inTerm';
  }

  // ────────────────────────── 小工具 ──────────────────────────

  static clampWeeks(n: number): number {
    if (!(n > 0)) {
      return TermBase.RULE_WEEKS;
    }
    const v: number = Math.round(n);
    return v < MIN_WEEKS ? MIN_WEEKS : (v > MAX_WEEKS ? MAX_WEEKS : v);
  }

  /** 开学日所在自然周的周一 */
  static mondayOf(date: string): Date {
    const d: Date = DateUtil.parse(date);
    const w: number = DateUtil.weekdayOf(d);
    return DateUtil.addDays(d, 1 - w);
  }

  /** 从开学日与周数推最后一天（第 N 周的周日） */
  static endOfWeeks(start: string, weeks: number): string {
    const monday: Date = TermBase.mondayOf(start);
    return DateUtil.format(new Date(monday.getTime() + (weeks * 7 - 1) * DAY_MS));
  }

  /** 两日期之间的教学周数（含头含尾，向上取整） */
  static weeksBetween(start: string, end: string): number {
    if (start.length !== 10 || end.length !== 10) {
      return TermBase.RULE_WEEKS;
    }
    const monday: Date = TermBase.mondayOf(start);
    const last: Date = DateUtil.startOfDay(DateUtil.parse(end));
    const days: number = Math.round((last.getTime() - monday.getTime()) / DAY_MS);
    if (days < 0) {
      return TermBase.RULE_WEEKS;
    }
    return TermBase.clampWeeks(Math.floor(days / 7) + 1);
  }
}
