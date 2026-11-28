/**
 * 南依助手 · 时间词解析（AgentTime）
 *
 * 为什么单独抽出来：
 *  原来 `answerTimetable` 只认「明天」，其余一律按今天算 —— 用户问「下周一有什么课」
 *  会被答成**今天的课**，这是错答案，不是体验问题。而 `answerExam` 又自己写了一套
 *  「今天 / 明天 / 还有 N 天」，两处口径各写一遍，改一处忘一处。
 *  现在统一到这里：一句话 → 一个 `DayTarget`，谁要谁用。
 *
 * 覆盖的表达（口语优先级从高到低）：
 *   后天 / 明天 / 今天  →  下下周 / 下周 / 本周（这周）  →  周X / 下周X / 本周X
 *
 * ⚠ 硬约束：**周次由 `DateUtil.weekOfTerm` 决定（周一为一周首日）**，
 *   这里只负责把「说法」翻译成偏移量，绝不自己算周次 —— 否则会和课表/校历对不上。
 */
import { DateUtil } from '../common/DateUtil';
import { TermInfo } from '../model/Models';

const WEEK_CN: string[] = ['', '周一', '周二', '周三', '周四', '周五', '周六', '周日'];

/** 一句时间词解析出来的目标 */
export interface DayTarget {
  /**
   * 相对今天的自然日偏移：
   *  0 = 今天，1 = 明天，2 = 后天，-1 = 昨天，7 = 下周今天…
   * 由 `weekOffset` 与 `weekday` 推导，最终结果落在 `dayOffset` 上。
   */
  dayOffset: number;
  /** 周偏移：0 = 本周，1 = 下周，2 = 下下周，-1 = 上周 */
  weekOffset: number;
  /** 指定星期几（1=周一 … 7=周日）；0 = 没指定，按「今天 + dayOffset」算 */
  weekday: number;
  /**
   * 用户要的是**整周**（「这周课表」「下周」），而不是某一天。
   *
   * ⚠ 必须单独立字段，不能拿 `weekday === 0` 反推。
   *   「今天/明天/后天」这三种说法同样是 `weekday === 0`，用 `weekday === 0` 判整周
   *   会把「今天有什么课」答成整周课表（实测事故：问今天，回了「第 12 周一共 13 节」）。
   */
  wholeWeek: boolean;
  /** 人能读的标签，直接进文案：「今天」「下周三」 */
  label: string;
  /** 是否命中了任何时间词（false ⇒ 调用方按「今天」处理，但不要声称用户说了今天） */
  matched: boolean;
}

/** 空结果（没命中时间词） */
function none(): DayTarget {
  const r: DayTarget = {
    dayOffset: 0, weekOffset: 0, weekday: 0, wholeWeek: false, label: '', matched: false
  };
  return r;
}

/** 把「下周三」「礼拜二」这类说法里的星期几提出来（0 = 没提） */
function pickWeekday(text: string): number {
  // ⚠ 「第十一周」里含「一周」子串，会被误判成周一。带「第」的问句一定是在说周次，
  //   不是在说星期几（没人说「第周三」），直接放弃星期识别。
  if (text.indexOf('第') >= 0) {
    return 0;
  }
  // 「周三」「星期三」「礼拜三」都算；按汉字数字匹配，不用正则（ArkTS 里 new RegExp 开销不值得）
  const keys: string[] = ['一', '二', '三', '四', '五', '六', '日'];
  for (let i: number = 0; i < keys.length; i++) {
    const d: number = i + 1;
    if (text.indexOf(`周${keys[i]}`) >= 0
      || text.indexOf(`星期${keys[i]}`) >= 0
      || text.indexOf(`礼拜${keys[i]}`) >= 0) {
      return d;
    }
  }
  // 「周天」「星期天」= 周日
  if (text.indexOf('周天') >= 0 || text.indexOf('星期天') >= 0 || text.indexOf('礼拜天') >= 0) {
    return 7;
  }
  return 0;
}

/**
 * 解析一句话里的时间词。
 *
 * @param text 已归一化的问句
 * @param now  当前时间（测试可注入）
 */
export function parseDayTarget(text: string, now: Date): DayTarget {
  const wd: number = pickWeekday(text);

  // ① 明确周偏移
  let weekOffset: number = 0;
  let hasWeekWord: boolean = false;
  if (text.indexOf('下下周') >= 0) {
    weekOffset = 2;
    hasWeekWord = true;
  } else if (text.indexOf('下周') >= 0 || text.indexOf('下个周') >= 0) {
    weekOffset = 1;
    hasWeekWord = true;
  } else if (text.indexOf('本周') >= 0 || text.indexOf('这周') >= 0 || text.indexOf('这个周') >= 0
    || text.indexOf('这一周') >= 0) {
    weekOffset = 0;
    hasWeekWord = true;
  } else if (text.indexOf('上周') >= 0 || text.indexOf('上个周') >= 0) {
    weekOffset = -1;
    hasWeekWord = true;
  }

  // ② 周X（带偏移）优先于「今天/明天」：用户说「下周三」时，"下" 是主语义
  if (wd > 0 && hasWeekWord) {
    const todayWd: number = DateUtil.weekdayOf(now);
    // 目标 = 本周一 + weekOffset*7 + (wd-1) - 今天在本周内的位置
    const dayOffset: number = weekOffset * 7 + (wd - todayWd);
    const label: string = weekOffset === 0
      ? `本周${WEEK_CN[wd]}`
      : weekOffset === 1 ? `下周${WEEK_CN[wd]}`
        : weekOffset === 2 ? `下下周${WEEK_CN[wd]}`
          : `上周${WEEK_CN[wd]}`;
    const r: DayTarget = {
      dayOffset: dayOffset, weekOffset: weekOffset, weekday: wd, wholeWeek: false, label: label, matched: true
    };
    return r;
  }

  // ③ 只说了周X，没说第几周 ⇒ 按「本周内的下一次」（已过则算下周）
  if (wd > 0) {
    const todayWd: number = DateUtil.weekdayOf(now);
    let off: number = wd - todayWd;
    let label: string = WEEK_CN[wd];
    if (off < 0) {
      // 本周的这个星期几已经过去了，就近理解为下周
      off += 7;
      label = `下${WEEK_CN[wd]}`;
    } else if (off === 0) {
      label = `今天（${WEEK_CN[wd]}）`;
    }
    const r: DayTarget = {
      dayOffset: off, weekOffset: off >= 7 ? 1 : 0, weekday: wd, wholeWeek: false, label: label, matched: true
    };
    return r;
  }

  // ④ 只说了周偏移，没指定星期几 ⇒ 同一天的下周（「下周课表」= 下周整周，由调用方处理）
  if (hasWeekWord) {
    const label: string = weekOffset === 0 ? '本周'
      : weekOffset === 1 ? '下周'
        : weekOffset === 2 ? '下下周' : '上周';
    const r: DayTarget = {
      dayOffset: weekOffset * 7, weekOffset: weekOffset, weekday: 0, wholeWeek: true, label: label, matched: true
    };
    return r;
  }

  // ⑤ 相对日
  if (text.indexOf('后天') >= 0) {
    const r: DayTarget = { dayOffset: 2, weekOffset: 0, weekday: 0, wholeWeek: false, label: '后天', matched: true };
    return r;
  }
  if (text.indexOf('明天') >= 0 || text.indexOf('明日') >= 0) {
    const r: DayTarget = { dayOffset: 1, weekOffset: 0, weekday: 0, wholeWeek: false, label: '明天', matched: true };
    return r;
  }
  if (text.indexOf('昨天') >= 0 || text.indexOf('昨日') >= 0) {
    const r: DayTarget = { dayOffset: -1, weekOffset: 0, weekday: 0, wholeWeek: false, label: '昨天', matched: true };
    return r;
  }
  if (text.indexOf('今天') >= 0 || text.indexOf('今日') >= 0 || text.indexOf('现在') >= 0) {
    const r: DayTarget = { dayOffset: 0, weekOffset: 0, weekday: 0, wholeWeek: false, label: '今天', matched: true };
    return r;
  }
  return none();
}

/** 该目标落在哪个周次（1 起；越界原样返回，由调用方判断是否超学期） */
export function weekOf(term: TermInfo, now: Date, target: DayTarget): number {
  const day: Date = DateUtil.addDays(now, target.dayOffset);
  return DateUtil.weekOfTerm(term, day);
}

/** 该目标对应的具体日期 */
export function dateOf(now: Date, target: DayTarget): Date {
  return DateUtil.addDays(now, target.dayOffset);
}

/** 目标落在第几周的星期几（1..7） */
export function weekdayOfTarget(now: Date, target: DayTarget): number {
  if (target.weekday > 0) {
    return target.weekday;
  }
  return DateUtil.weekdayOf(DateUtil.addDays(now, target.dayOffset));
}

/** 星期几的中文 */
export function weekdayName(w: number): string {
  return w >= 1 && w <= 7 ? WEEK_CN[w] : '';
}

/**
 * 「还有多久」的人话。
 *
 * ⚠ 只对同一天报分钟数：`NextClass.minutes` 跨天是 `d*1440 + …`，
 *   明天的课会是 1000+ 分钟，直接说「还有 1020 分钟」很怪。
 */
export function hurryText(minutes: number, dayOffset: number): string {
  if (minutes < 0) {
    return '';
  }
  if (dayOffset > 0) {
    return '';
  }
  if (minutes === 0) {
    return '就是现在';
  }
  if (minutes < 60) {
    return `还有 ${minutes} 分钟`;
  }
  const h: number = Math.floor(minutes / 60);
  const m: number = minutes % 60;
  return m === 0 ? `还有 ${h} 小时` : `还有 ${h} 小时 ${m} 分钟`;
}