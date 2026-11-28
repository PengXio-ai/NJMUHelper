/**
 * 下一节课（NextClass）—— 首页倒计时横幅与「下一节课」桌面卡片共用同一份计算
 *
 * 为什么单独抽出来：
 *  - 之前首页用 `firstUnfinished()` 自己算、卡片各算各的，两处口径（是否算已下课、是否跨周）不一致；
 *  - 作息必须走 SectionUtil 的「当前生效作息」（用户可自定义），不能用硬编码 Const.SECTIONS。
 *
 * 口径：
 *  - 正在上的课优先（state=ongoing，minutes=距下课分钟数）
 *  - 否则取最近一节未开始的课（state=upcoming，minutes=距上课分钟数）
 *  - horizonDays 内都没有 → state=none
 */
import { CourseItem, TermInfo } from '../model/Models';
import { DateUtil } from './DateUtil';
import { SectionUtil } from './SectionUtil';
import { SectionTime } from './Constants';

/** 下一节课状态 */
export const NC_ONGOING: string = 'ongoing';
export const NC_UPCOMING: string = 'upcoming';
export const NC_NONE: string = 'none';

export interface NextClassInfo {
  state: string;
  name: string;
  room: string;
  /** 起始节次 */
  section: number;
  /** 08:00 */
  startText: string;
  /** 09:40 */
  endText: string;
  /** 08:00-09:40 */
  rangeText: string;
  /** 距上课（upcoming）或距下课（ongoing）的分钟数；none 为 -1 */
  minutes: number;
  /** 相对今天的天数：0=今天 1=明天 …；none 为 -1 */
  dayOffset: number;
  /** 该课所在周的周次（用于调试与展示） */
  week: number;
}

export class NextClass {
  /** 空结果（none） */
  static empty(): NextClassInfo {
    const r: NextClassInfo = {
      state: NC_NONE, name: '', room: '', section: 0,
      startText: '', endText: '', rangeText: '', minutes: -1, dayOffset: -1, week: 0
    };
    return r;
  }

  /**
   * 找从 now 开始的第一节课。
   * @param horizonDays 向后看几天（首页传 7，卡片传 7 即可；传 0 表示只看今天）
   */
  static find(courses: CourseItem[], term: TermInfo, now: Date, horizonDays: number): NextClassInfo {
    if (courses.length === 0) {
      return NextClass.empty();
    }
    const sections: SectionTime[] = SectionUtil.current();
    if (sections.length === 0) {
      return NextClass.empty();
    }
    const base: Date = DateUtil.startOfDay(now);
    const nowMin: number = now.getHours() * 60 + now.getMinutes();
    // 先找"正在上"的课（只看今天）
    const ongoing: NextClassInfo | null = NextClass.findOngoing(courses, term, base, nowMin, sections);
    if (ongoing !== null) {
      return ongoing;
    }
    // 再找最近一节未开始的课
    const limit: number = horizonDays < 1 ? 1 : horizonDays;
    for (let d: number = 0; d < limit; d++) {
      const day: Date = DateUtil.addDays(base, d);
      const week: number = DateUtil.weekOfTerm(term, day);
      if (week < 1 || week > term.totalWeeks) {
        continue;
      }
      const weekday: number = DateUtil.weekdayOf(day);
      let best: NextClassInfo | null = null;
      let bestMin: number = Number.MAX_SAFE_INTEGER;
      for (let i = 0; i < courses.length; i++) {
        const c: CourseItem = courses[i];
        if (c.noSchedule || c.weekday !== weekday || c.weeks.indexOf(week) < 0) {
          continue;
        }
        const s: number = NextClass.startMin(sections, c.startSection);
        if (d === 0 && s <= nowMin) {
          continue; // 今天已经开课的（含已下课）跳过
        }
        if (s < bestMin) {
          bestMin = s;
          best = NextClass.build(c, sections, d, week, s, NextClass.endMin(sections, c.endSection));
        }
      }
      if (best !== null) {
        // 距上课分钟数要跨天累加：之前只减了 nowMin，明天的课会算成"还有 480 分钟"（实为 1000+ 分钟）
        best.minutes = d * 1440 + bestMin - nowMin;
        return best;
      }
    }
    return NextClass.empty();
  }

  /** 今天正在上的课（now 落在 [开始, 下课) 内） */
  private static findOngoing(courses: CourseItem[], term: TermInfo, day: Date,
    nowMin: number, sections: SectionTime[]): NextClassInfo | null {
    const week: number = DateUtil.weekOfTerm(term, day);
    if (week < 1 || week > term.totalWeeks) {
      return null;
    }
    const weekday: number = DateUtil.weekdayOf(day);
    let best: NextClassInfo | null = null;
    for (let i = 0; i < courses.length; i++) {
      const c: CourseItem = courses[i];
      if (c.noSchedule || c.weekday !== weekday || c.weeks.indexOf(week) < 0) {
        continue;
      }
      const s: number = NextClass.startMin(sections, c.startSection);
      const e: number = NextClass.endMin(sections, c.endSection);
      if (nowMin >= s && nowMin < e) {
        const info: NextClassInfo = NextClass.build(c, sections, 0, week, s, e);
        info.minutes = e - nowMin;
        // 连堂课取最早结束的那节，避免一直显示"上课中"到很晚
        if (best === null || info.minutes < best.minutes) {
          best = info;
        }
      }
    }
    return best;
  }

  private static build(c: CourseItem, sections: SectionTime[], dayOffset: number, week: number,
    startMin: number, endMin: number): NextClassInfo {
    const a: number = Math.max(1, Math.min(sections.length, Math.floor(c.startSection)));
    const b: number = Math.max(a, Math.min(sections.length, Math.floor(c.endSection)));
    const st: SectionTime = sections[a - 1];
    const et: SectionTime = sections[b - 1];
    const info: NextClassInfo = {
      state: NC_UPCOMING,
      name: c.name,
      room: c.location,
      section: c.startSection,
      startText: st.start,
      endText: et.end,
      rangeText: `${st.start}-${et.end}`,
      minutes: startMin,
      dayOffset: dayOffset,
      week: week
    };
    return info;
  }

  private static startMin(sections: SectionTime[], section: number): number {
    const i: number = Math.max(1, Math.min(sections.length, Math.floor(section))) - 1;
    return DateUtil.minutesOf(sections[i].start);
  }

  private static endMin(sections: SectionTime[], section: number): number {
    const i: number = Math.max(1, Math.min(sections.length, Math.floor(section))) - 1;
    return DateUtil.minutesOf(sections[i].end);
  }
}
