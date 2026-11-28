/**
 * 南依助手 · 校历问答（AgentCalendar）
 *
 * 数据全部来自本地，零网络：
 *  · 学期基线（开学日 / 总周数 / 结束日）→ `TermBase.currentTerm` / `TermBase.resolve`
 *  · 今天是第几周                        → `DateUtil.weekOfTerm`
 *  · 某天是否放假 / 补班                 → `SchoolCalendar.dayType`
 *
 * ⚠ 为什么这里要自带一张「假期名称表」：
 *   `SchoolCalendar.HOLIDAYS` 只有**裸日期串**，名称（中秋/国庆/元旦/春节）原本只硬编码在
 *   `HomeView` 的一行 UI 文案里。用户问「国庆放几天」时，没有名称表就只能答「10 月 1 日到 7 日放假」，
 *   答不出「国庆」。所以在这里建一份 `{start, end, name}` 的映射，**只用于表述，不参与放假判定**
 *   —— 判定一律以 `SchoolCalendar` 为准，避免两套口径打架。
 *
 * ⚠ 覆盖期：`SchoolCalendar.coverage()` = 2026-09-20 ~ 2027-02-23。
 *   超出这个区间，`isHoliday` 恒 false，而课表的停课派生也不再发生。
 *   这时**必须明说**「内置假期表只到 2027-02-23，之后以学校通知为准」，
 *   绝不能沉默地答「那天要上课」—— 那是在编数据。
 */
import { DateUtil } from '../common/DateUtil';
import { SchoolCalendar, SC_DAY_HOLIDAY, SC_DAY_WORKDAY, SC_DAY_WEEKEND } from '../common/SchoolCalendar';
import { TermBaseline, TermBase } from '../common/TermBase';
import { TermInfo } from '../model/Models';

/** 一个假期区间（仅用于表述，不参与放假判定） */
export interface HolidaySpan {
  /** 起始日 yyyy-MM-dd */
  start: string;
  /** 结束日 yyyy-MM-dd（含） */
  end: string;
  /** 假期名 */
  name: string;
}

/**
 * 假期名称表 —— 与 `SchoolCalendar.HOLIDAYS` 的日期必须一致。
 * ⚠ 这里是**表述层**：改了 `SchoolCalendar.HOLIDAYS` 却不改这里，会出现「那天放假但没名字」，
 *   反之会出现「说有名字但没放假」。两处必须同步。
 */
const HOLIDAY_SPANS: HolidaySpan[] = [
  { start: '2026-09-25', end: '2026-09-27', name: '中秋' },
  { start: '2026-10-01', end: '2026-10-07', name: '国庆' },
  { start: '2027-01-01', end: '2027-01-03', name: '元旦' },
  { start: '2027-02-15', end: '2027-02-23', name: '春节' }
];

/** 学期状态 */
export const TERM_BEFORE: string = 'beforeTerm';
export const TERM_IN: string = 'inTerm';
export const TERM_AFTER: string = 'afterTerm';

/** 当前学期 + 当前周次 + 状态，一次取全（AgentQuery 里要连用好几次） */
export interface TermSnapshot {
  term: TermInfo;
  /** 第几周（1 起）；未开学为 0；已结束为超过 totalWeeks 的值 */
  week: number;
  /** 'beforeTerm' | 'inTerm' | 'afterTerm' */
  state: string;
  /** 开学日 yyyy-MM-dd */
  startDate: string;
  /** 结束日 yyyy-MM-dd */
  endDate: string;
  /** 总周数 */
  totalWeeks: number;
  /** 学期名，如「2026-2027学年 第一学期」 */
  label: string;
}

/** 取当前学期的完整快照 */
export function snapshot(now: Date): TermSnapshot {
  const term: TermInfo = TermBase.currentTerm(now);
  const week: number = DateUtil.weekOfTerm(term, now);
  let state: string = TERM_IN;
  try {
    state = TermBase.statusOf(term.id, now);
  } catch (e) {
    state = week < 1 ? TERM_BEFORE : (week > term.totalWeeks ? TERM_AFTER : TERM_IN);
  }
  let endDate: string = '';
  try {
    const base: TermBaseline = TermBase.resolve(term.id);
    endDate = base.endDate;
  } catch (e) {
    endDate = '';
  }
  const r: TermSnapshot = {
    term: term, week: week, state: state,
    startDate: term.startDate, endDate: endDate,
    totalWeeks: term.totalWeeks, label: term.label
  };
  return r;
}

/** 某天的日期类型（原样转出 SchoolCalendar 的口径） */
export function dayKind(dateText: string): string {
  try {
    return SchoolCalendar.dayType(dateText);
  } catch (e) {
    return '';
  }
}

/** 某天是哪种说法：放假 / 补班 / 周末 / 上课日 */
export function dayKindText(dateText: string): string {
  const k: string = dayKind(dateText);
  if (k === SC_DAY_HOLIDAY) {
    return '放假';
  }
  if (k === SC_DAY_WORKDAY) {
    return '调休补班（要上课）';
  }
  if (k === SC_DAY_WEEKEND) {
    return '周末';
  }
  return '正常上课日';
}

/** 某天所属的假期名（不在假期内返回空串） */
export function holidayNameOf(dateText: string): string {
  if (dateText.length === 0) {
    return '';
  }
  for (let i: number = 0; i < HOLIDAY_SPANS.length; i++) {
    const h: HolidaySpan = HOLIDAY_SPANS[i];
    if (dateText >= h.start && dateText <= h.end) {
      return h.name;
    }
  }
  return '';
}

/** 是否超出内置假期表的覆盖范围 */
export function outOfRange(dateText: string): boolean {
  const cov: string = SchoolCalendar.coverage();
  if (cov.length === 0 || dateText.length === 0) {
    return false;
  }
  // coverage() 形如 "2026-09-20 ~ 2027-02-23"
  const idx: number = cov.indexOf('~');
  if (idx < 0) {
    return false;
  }
  const from: string = cov.substring(0, idx).trim();
  const to: string = cov.substring(idx + 1).trim();
  return dateText < from || dateText > to;
}

/** 内置假期表的覆盖范围（给文案用） */
export function coverageText(): string {
  return SchoolCalendar.coverage();
}

/**
 * 找「下一个假期」：从 today 起（含当天）往后找第一个假期区间。
 * 找不到返回 null —— 调用方据此说「覆盖范围内没有别的假期了」，不要瞎猜。
 */
export function nextHoliday(today: string): HolidaySpan | null {
  for (let i: number = 0; i < HOLIDAY_SPANS.length; i++) {
    const h: HolidaySpan = HOLIDAY_SPANS[i];
    if (h.end < today) {
      continue;
    }
    return h;
  }
  return null;
}

/** 假期天数（含首尾） */
export function spanDays(h: HolidaySpan): number {
  const a: Date = DateUtil.parse(h.start);
  const b: Date = DateUtil.parse(h.end);
  return DateUtil.diffDays(a, b) + 1;
}