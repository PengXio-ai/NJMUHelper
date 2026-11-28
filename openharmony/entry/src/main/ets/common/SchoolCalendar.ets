/**
 * 校历辅助：法定节假日 / 调休补班 —— 全工程唯一来源
 *
 * 为什么需要它：
 *   1. 校历 HTML（model/TeachingCalendar）只有日期网格，**不含节假日信息**，
 *      所以节假日只能内置。此前这份数据写死在 view/HomeView 里，
 *      校历页、调课覆盖层都要用，必须在 common 里给一份唯一来源；
 *   2. common/CourseOverlay 会拿它派生"节假日自动停课"，
 *      那次调用发生在桌面卡片的独立渲染进程里，所以本文件
 *      **只能依赖 model 与纯日期工具，禁止 import AppState / JwApi / ArkUI**。
 *
 * 数据来源：国务院办公厅 2026 年部分节假日安排通知。
 * 覆盖范围见 `coverage()`：超出后自动停课不再生效，UI 需提示用户手动停课。
 */

import { DateUtil } from './DateUtil';

/** 法定节假日（放假） */
export const SC_DAY_HOLIDAY: string = 'holiday';
/** 调休补班（周末上班日） */
export const SC_DAY_WORKDAY: string = 'workday';
/** 自然周末 */
export const SC_DAY_WEEKEND: string = 'weekend';
/** 普通工作日 */
export const SC_DAY_NORMAL: string = 'normal';

export class SchoolCalendar {
  /**
   * 法定节假日（放假，不含自然周末）——2026 国办通知，
   * 覆盖 2026 秋季学期 + 2027 春季学期常见假期。
   */
  static readonly HOLIDAYS: string[] = [
    // 中秋节 2026（9.25-9.27）
    '2026-09-25', '2026-09-26', '2026-09-27',
    // 国庆节 2026（10.1-10.7）
    '2026-10-01', '2026-10-02', '2026-10-03', '2026-10-04',
    '2026-10-05', '2026-10-06', '2026-10-07',
    // 元旦 2027（1.1-1.3）
    '2027-01-01', '2027-01-02', '2027-01-03',
    // 春节 2027（2.15-2.23，落在寒假）
    '2027-02-15', '2027-02-16', '2027-02-17', '2027-02-18', '2027-02-19',
    '2027-02-20', '2027-02-21', '2027-02-22', '2027-02-23'
  ];

  /** 调休补班（周末上班日）——2026 国办通知 */
  static readonly WORKDAYS: string[] = [
    '2026-09-20', // 国庆调休：周日上班
    '2026-10-10', // 国庆调休：周六上班
    '2027-01-04'  // 元旦调休：周日上班
  ];

  /**
   * dayType 结果缓存（2.5.5 性能）：日历一次构建会问 200+ 个日期，
   * 每次都要两次线性 indexOf + DateUtil.parse（字符串切分 + new Date）。
   * 日期类型是常量（HOLIDAYS/WORKDAYS 是 readonly 静态表），可安全缓存。
   * 上界保护：日期是有限域（一学期约 200 天），超过 512 条直接清空重来。
   */
  private static dayTypeMemo: Map<string, string> = new Map<string, string>();

  /** 日期类型：workday / holiday / weekend / normal */
  static dayType(date: string): string {
    if (date.length === 0) {
      return SC_DAY_NORMAL;
    }
    const hit: string | undefined = SchoolCalendar.dayTypeMemo.get(date);
    if (hit !== undefined) {
      return hit;
    }
    let kind: string = SC_DAY_NORMAL;
    // 调休补班优先：某天既可能是"周六"也可能被划为上班日
    if (SchoolCalendar.WORKDAYS.indexOf(date) >= 0) {
      kind = SC_DAY_WORKDAY;
    } else if (SchoolCalendar.HOLIDAYS.indexOf(date) >= 0) {
      kind = SC_DAY_HOLIDAY;
    } else {
      const d: Date = DateUtil.parse(date);
      const wd: number = d.getDay();
      kind = (wd === 0 || wd === 6) ? SC_DAY_WEEKEND : SC_DAY_NORMAL;
    }
    if (SchoolCalendar.dayTypeMemo.size > 512) {
      SchoolCalendar.dayTypeMemo.clear();
    }
    SchoolCalendar.dayTypeMemo.set(date, kind);
    return kind;
  }

  /** 是否法定放假日（不含自然周末） */
  static isHoliday(date: string): boolean {
    return date.length > 0 && SchoolCalendar.HOLIDAYS.indexOf(date) >= 0;
  }

  /** 是否调休补班日 */
  static isWorkday(date: string): boolean {
    return date.length > 0 && SchoolCalendar.WORKDAYS.indexOf(date) >= 0;
  }

  /**
   * 内置数据的有效期区间（用于 UI 提示"过期请手动停课"）。
   * 取 HOLIDAYS 与 WORKDAYS 的首末日期，避免手写字符串与实际数组脱节。
   */
  static coverage(): string {
    const all: string[] = SchoolCalendar.HOLIDAYS.concat(SchoolCalendar.WORKDAYS);
    if (all.length === 0) {
      return '';
    }
    let min: string = all[0];
    let max: string = all[0];
    for (let i = 1; i < all.length; i++) {
      if (all[i] < min) {
        min = all[i];
      }
      if (all[i] > max) {
        max = all[i];
      }
    }
    return `${min} ~ ${max}`;
  }
}
