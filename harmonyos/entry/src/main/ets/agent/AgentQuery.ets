/**
 * 端 A2A 查询层（AgentQuery）
 *
 * 唯一职责：把用户的一句话，变成一段基于**本地缓存**的回答。
 *
 * ── 为什么单独成文件而不是塞进 ExtensionAbility ──
 *  1. Extension 在独立进程里被小艺拉起，那里没有登录态、没有验证码通道、也没有 UI，
 *     能拿到的只有 DataStore 里的缓存 —— 所以「查什么、怎么算」必须和 UI 无关；
 *  2. 这层是纯函数式（输入字符串 → 输出字符串），可以脱离 A2A 协议单独验证，
 *     真机上调不通时能立刻分清是「协议没通」还是「数据没读到」。
 *
 * ── 数据口径一律复用现有实现，不在这里另算一套 ──
 *   课表 → KEY_COURSES + CourseOverlay.apply + TermBase.currentTerm
 *   考试 → KEY_EXAMS   + ExamOverlay.applyActive
 *   成绩 → KEY_OVERALL_GRADES（结构是 `{stats, courses}`，不是 `ScoreItem[]`）
 *   学业 → KEY_ACADEMIC（`totalEarned` 是**门数**不是学分，见 academic 分支）
 *   作息 → SectionUtil.current（用户自定义作息照样生效）
 *
 * ── ⚠ 硬约束：这里**永远不发网络请求** ──
 *   教务会话在 App 主进程里，Extension 拿不到；强行请求只会拿到登录页 HTML。
 *   缓存没有就明确说「请先打开应用同步一次」，绝不用示例数据冒充真实数据。
 *
 * ── 2.10.46 的三处结构性改动 ──
 *  ① `loadScores()` 原来把 `{stats,courses}` 当 `ScoreItem[]` 用，
 *     对象没有 `.length` ⇒ 恒判空 ⇒ **所有成绩类问题都回「本机还没有成绩数据」**。
 *     现在统一走 `AgentCache.overall()`，按真实结构取 `.courses`。
 *  ② 意图从「8 段 if 按顺序抢」改成 `AgentIntent` 规则表打分，强弱分明。
 *  ③ 每次提问的同步 IO 从十几次降到 1~2 次：`AgentCache` 带 stamp 内存层，
 *     作息表循环外取一次，成绩只读一次（原来看两遍）。
 */
import { DateUtil } from '../common/DateUtil';
import { NextClass, NextClassInfo, NC_NONE, NC_ONGOING } from '../common/NextClass';
import { ScoreMetricsCalc } from '../common/ScoreMetrics';
import { CHANGELOG_ALL, ChangelogItem } from '../common/Changelog';
import { SectionTime } from '../common/Constants';
import {
  AcademicReport, CourseItem, CreditCategory, EmptyRoomCacheBox, EmptyRoomItem, ExamItem,
  LevelExamSummary, OverallGrades, PlanProgress, ScoreItem, UserProfile
} from '../model/Models';
import { DataStore } from '../common/DataStore';
import { EcardBundle, EcardTxn } from '../model/EcardModels';
import { AgentCache } from './AgentCache';
import { bar, fit, group, kv, numbered, pad, padLeft, pct } from './AgentFormat';
import {
  coverageText, dayKindText, holidayNameOf, HolidaySpan, nextHoliday, snapshot, spanDays,
  TermSnapshot
} from './AgentCalendar';
import {
  detect, expandAbbr, IntentMatch, isWeak, normalize, INTENT_ACADEMIC, INTENT_APP_INFO, INTENT_CALENDAR,
  INTENT_CHANGELOG, INTENT_CLOCK, INTENT_ECARD, INTENT_EMPTY_ROOM, INTENT_EXAM, INTENT_FREE_HALF,
  INTENT_GREETING, INTENT_HELP,
  INTENT_LEVEL_EXAM, INTENT_NAV, INTENT_NEXT_CLASS, INTENT_PLAN, INTENT_PROFILE, INTENT_SCHOOL,
  INTENT_SCORE, INTENT_SETTINGS, INTENT_THANKS, INTENT_TIMETABLE, INTENT_UNKNOWN, INTENT_UNSUPPORTED
} from './AgentIntent';
import { followUpOf, recall, remember } from './AgentMemo';
import {
  AgentVerify, KIND_ACADEMIC, KIND_ECARD, KIND_EXAM, KIND_LEVEL, KIND_PLAN, KIND_ROOM, KIND_SCORE,
  KIND_TIMETABLE
} from './AgentVerify';
import { KbEntry, kbFind, kbOutline, KB_CAT_APP, KB_CAT_SCHOOL } from './AgentKB';
import { capabilityText, diagnose, DiagResult, FeatureSpot, spotOf, unsupportedOf, UnsupportedItem } from './AgentNav';
import {
  askBack, dayText, freshSuffix, NO_DATA_COURSE, NO_DATA_ECARD, NO_DATA_EXAM, NO_DATA_LEVEL,
  NO_DATA_PLAN, NO_DATA_ROOM, NO_DATA_SCORE, relativeDay
} from './AgentPhrase';
import { DayTarget, dateOf, parseDayTarget, weekdayName, weekOf } from './AgentTime';

/** 单次回答最多列出的条目数：小艺对话流里塞 40 条课表没人看 */
const MAX_COURSES: number = 12;
/** 整周视图里单天最多列几门（一天一行，超过就把这行撑成小作文） */
const MAX_PER_DAY: number = 6;
const MAX_EXAMS: number = 10;
const MAX_SCORES: number = 12;
const MAX_ROOMS: number = 8;

/**
 * 课表类事实登记（整周 / 今天 / 下一节 / 空档 四个分支共用）。
 *
 * 特意抽成一个函数：这四处读的是**同一份** `KEY_COURSES`，戳也必须取同一个键，
 * 否则「整周课表说数据旧、下一节却说数据新」这种自相矛盾迟早出现。
 */
function markCourses(rows: number): void {
  AgentVerify.mark(KIND_TIMETABLE, rows, AgentCache.stampOf(DataStore.KEY_COURSES));
}

/** 分转元用的「未解析到」哨兵（与 `EcardApi.ECARD_FEN_NA` 同值，见 Constants 说明） */
const FEN_NA: number = -2147483647;

// ────────────────────────── 基础工具 ──────────────────────────

function round2(v: number): string {
  const n: number = Number(v);
  return Number.isNaN(n) ? '--' : `${Math.round(n * 100) / 100}`;
}

/** 中文课名的教师名截断（PBL 合班课会挂十多位老师，对话框会被撑爆） */
function briefTeacher(raw: string): string {
  if (raw.length === 0) {
    return '';
  }
  const names: string[] = raw.split('/');
  const flat: string[] = [];
  for (let i: number = 0; i < names.length; i++) {
    const seg: string[] = names[i].split(',');
    for (let j: number = 0; j < seg.length; j++) {
      const n: string = seg[j].trim();
      if (n.length > 0) {
        flat.push(n);
      }
    }
  }
  if (flat.length <= 2) {
    return raw;
  }
  return `${flat[0]}、${flat[1]} 等 ${flat.length} 位`;
}

/**
 * 一门课的展示文本。
 *
 * ⚠ 作息表**由调用方传入**：原来这里调 `SectionUtil.rangeTextCurrent()`，
 *   而那个方法每次都读一遍 `schedule_cfg`（`SectionUtil:139`），
 *   12 门课就是 12 次同步 IO。现在循环外取一次 `SectionTime[]` 传进来。
 */
function describeCourse(c: CourseItem, sections: SectionTime[]): string {
  let time: string = '';
  if (sections.length > 0) {
    const a: number = Math.max(1, Math.min(sections.length, Math.floor(c.startSection)));
    const b: number = Math.max(a, Math.min(sections.length, Math.floor(c.endSection)));
    time = `${sections[a - 1].start}-${sections[b - 1].end}`;
  }
  const room: string = c.location.length > 0 ? ` ${c.location}` : '';
  const t: string = briefTeacher(c.teacher);
  const teacher: string = t.length > 0 ? ` ${t}` : '';
  return `${c.name}${time.length > 0 ? ' ' + time : ''}${room}${teacher}`;
}

/** 某天（weekday + 周次）的课，按起始节次排序；周次越界返回空 */
function coursesOn(list: CourseItem[], weekday: number, week: number): CourseItem[] {
  const out: CourseItem[] = [];
  if (week < 1) {
    return out;
  }
  for (let i: number = 0; i < list.length; i++) {
    const c: CourseItem = list[i];
    if (c.noSchedule || c.weekday !== weekday || c.weeks.indexOf(week) < 0) {
      continue;
    }
    out.push(c);
  }
  if (out.length > 1) {
    out.sort((a: CourseItem, b: CourseItem) => a.startSection - b.startSection);
  }
  return out;
}

// ────────────────────────── 课表 ──────────────────────────

/** 某天有几节课 + 逐条（"今天有什么课"与"下周课表"共用） */
function dayBlock(list: CourseItem[], sections: SectionTime[], weekday: number, week: number): string[] {
  const rows: CourseItem[] = coursesOn(list, weekday, week);
  if (rows.length === 0) {
    return [];
  }
  const lines: string[] = [];
  const n: number = Math.min(rows.length, MAX_COURSES);
  for (let i: number = 0; i < n; i++) {
    lines.push(`${i + 1}. ${describeCourse(rows[i], sections)}`);
  }
  if (rows.length > n) {
    lines.push(`还有 ${rows.length - n} 节，完整课表看应用里的「课程表」`);
  }
  return lines;
}

/** 正午分界（节次时间的字符串比较用：HH:mm 定宽，字典序即时间序） */
const NOON: string = '12:00';

/**
 * 某天的课占掉了哪半天：返回被占的半天名（'上午' / '下午'）。
 *
 * 判据用**节次作息时间**而不是"第几节"：用户改过作息（比如下午第一节课 13:30 开始）时，
 * 按节次号硬编码 1-4 节=上午会算出错误答案。
 */
function busyHalves(rows: CourseItem[], sections: SectionTime[]): string[] {
  let am: boolean = false;
  let pm: boolean = false;
  for (let i: number = 0; i < rows.length; i++) {
    const c: CourseItem = rows[i];
    if (sections.length === 0) {
      // 没有作息表（极少数异常缓存）：退回按节次号粗判，总比答"全天没课"强
      if (c.startSection <= 4) {
        am = true;
      }
      if (c.endSection >= 5) {
        pm = true;
      }
      continue;
    }
    const a: number = Math.max(1, Math.min(sections.length, Math.floor(c.startSection)));
    const b: number = Math.max(a, Math.min(sections.length, Math.floor(c.endSection)));
    if (sections[a - 1].start < NOON) {
      am = true;
    }
    if (sections[b - 1].end > NOON) {
      pm = true;
    }
  }
  const out: string[] = [];
  if (am) {
    out.push('上午');
  }
  if (pm) {
    out.push('下午');
  }
  return out;
}

/**
 * 「哪天有半天没课 / 什么时候有空」—— 给**空档结论**，不倒课表。
 *
 * 真机日志（2026-11-28）：「下周哪天有半天没课」被当成普通课表查询，
 * 回了整周 13 节的完整清单 —— 信息全对，但一个空档也没答。
 * 正确做法是把"有课/没课"折叠成结论：哪几天全天没课、哪几天只有半天课。
 */
function answerFreeHalf(input: string, snap: TermSnapshot, now: Date): string {
  const list: CourseItem[] | null = AgentCache.courses(snap.term);
  markCourses(list === null ? 0 : list.length);
  if (list === null || list.length === 0) {
    return NO_DATA_COURSE;
  }
  const sections: SectionTime[] = AgentCache.sectionTimes();
  const target: DayTarget = parseDayTarget(input, now);
  const week: number = target.matched ? weekOf(snap.term, now, target) : snap.week;
  if (week < 1 || week > snap.term.totalWeeks) {
    return `第 ${week} 周不在本学期范围内（共 ${snap.term.totalWeeks} 周），没有课。`;
  }
  const label: string = target.matched && target.label.length > 0 ? target.label : '本周';
  // 本周只从今天往后看：把已经过完的周一算成"上午没课"对用户没有意义
  const todayWd: number = DateUtil.weekdayOf(now);
  const from: number = week === snap.week ? todayWd : 1;

  const emptyDays: string[] = [];
  const halfDays: string[] = [];
  for (let wd: number = from; wd <= 7; wd++) {
    const rows: CourseItem[] = coursesOn(list, wd, week);
    if (rows.length === 0) {
      emptyDays.push(weekdayName(wd));
      continue;
    }
    const busy: string[] = busyHalves(rows, sections);
    if (busy.indexOf('上午') < 0) {
      halfDays.push(`${weekdayName(wd)}上午`);
    }
    if (busy.indexOf('下午') < 0) {
      halfDays.push(`${weekdayName(wd)}下午`);
    }
  }

  const head: string = `${label}（第 ${week} 周）`;
  if (emptyDays.length === 0 && halfDays.length === 0) {
    return `${head}每天上午下午都排满了，没有半天以上的空档。`;
  }
  // 结论先行：第一行就是「几个整天 + 几个半天」，明细在后面。
  // 旧写法把两句话平铺（「周三、周日整天没课 / 周一上午、周二下午…」），
  // 用户得自己数还有没有别的空档 —— 而他要的正是这个数。
  const parts: string[] = [];
  if (emptyDays.length > 0) {
    parts.push(`${emptyDays.length} 个整天`);
  }
  if (halfDays.length > 0) {
    parts.push(`${halfDays.length} 个半天`);
  }
  const lines: string[] = [group(`${head} 空档 ${parts.join(' + ')}`)];
  if (emptyDays.length > 0) {
    lines.push(`· 整天没课：${emptyDays.join('、')}`);
  }
  const cap: number = 8;
  if (halfDays.length > 0) {
    const shown: string[] = halfDays.slice(0, cap);
    const more: string = halfDays.length > cap ? `…等 ${halfDays.length} 个` : '';
    lines.push(`· 半天没课：${shown.join('、')}${more}`);
  }
  return lines.join('\n');
}

function answerTimetable(input: string, snap: TermSnapshot, now: Date): string {
  const list: CourseItem[] | null = AgentCache.courses(snap.term);
  markCourses(list === null ? 0 : list.length);
  if (list === null || list.length === 0) {
    return NO_DATA_COURSE;
  }
  const sections: SectionTime[] = AgentCache.sectionTimes();

  // ⓪ 先看是不是在问「某门课什么时候上 / 在哪上 / 谁教」——这类问法里也有时间词，
  //   但用户要的是那一门课的安排，不是普通课表。抽不出课名就返回 null，继续往下走。
  const sched: string | null = tryCourseSchedule(input, list, sections, snap, now, expandAbbr(input));
  if (sched !== null) {
    return sched;
  }

  // ⓪′ 「还剩/剩下」是在问**剩下的量**，起点是今天而不是周一，也和整周视图不同
  if (input.indexOf('还剩') >= 0 || input.indexOf('剩下') >= 0
    || input.indexOf('还有几节') >= 0 || input.indexOf('还有多少节') >= 0
    || input.indexOf('后面还有') >= 0) {
    return restOfWeek(list, sections, snap, now);
  }

  const target: DayTarget = parseDayTarget(input, now);

  // ① 整周：说了「这周/本周/整周/下周」但没指定星期几 ⇒ 逐天列
  // ⚠ 判据必须是 target.wholeWeek，**不能**用 `weekday === 0`：
  //   「今天/明天/后天」同样是 weekday=0，用 weekday 判断会把「今天有什么课」答成整周课表。
  if (target.matched && target.wholeWeek) {
    const week: number = weekOf(snap.term, now, target);
    return wholeWeek(list, sections, snap, week, target.label);
  }

  // ② 具体某天（含"下周三"这种）
  if (target.matched) {
    const week: number = weekOf(snap.term, now, target);
    if (week < 1 || week > snap.term.totalWeeks) {
      return `${target.label}不在本学期范围内（共 ${snap.term.totalWeeks} 周），没有课。`;
    }
    const wd: number = target.weekday > 0 ? target.weekday : DateUtil.weekdayOf(dateOf(now, target));
    const head: string = `${target.label}（第 ${week} 周 ${weekdayName(wd)}）`;
    const body: string[] = dayBlock(list, sections, wd, week);
    if (body.length === 0) {
      return `${head}没有课。`;
    }
    const count: number = coursesOn(list, wd, week).length;
    return `${head} ${count} 节：\n${body.join('\n')}`;
  }

  // ③ 没提时间 ⇒ 默认今天
  const week: number = snap.week;
  if (week < 1) {
    return `还没开学（${dayText(snap.startDate)}开始），现在没有课。`;
  }
  if (week > snap.term.totalWeeks) {
    return `本学期已经结束（共 ${snap.term.totalWeeks} 周），没有进行中的课表。`;
  }
  const wd: number = DateUtil.weekdayOf(now);
  const head: string = `今天（第 ${week} 周 ${weekdayName(wd)}）`;
  const body: string[] = dayBlock(list, sections, wd, week);
  if (body.length === 0) {
    return `${head}没有课。`;
  }
  const count: number = coursesOn(list, wd, week).length;
  return `${head} ${count} 节：\n${body.join('\n')}`;
}

/** 整周课表：按周一到周日逐天列，只列有课的天 */function wholeWeek(list: CourseItem[], sections: SectionTime[], snap: TermSnapshot, week: number, label: string): string {
  if (week < 1 || week > snap.term.totalWeeks) {
    return `${label}（第 ${week} 周）不在本学期范围内（共 ${snap.term.totalWeeks} 周）。`;
  }
  const lines: string[] = [];
  let total: number = 0;
  for (let wd: number = 1; wd <= 7; wd++) {
    const rows: CourseItem[] = coursesOn(list, wd, week);
    if (rows.length === 0) {
      continue;
    }
    total += rows.length;
    // 单天最多列 MAX_PER_DAY 门：整周是「一天一行」，一天 20 门会把这一行撑成小作文
    const n: number = Math.min(rows.length, MAX_PER_DAY);
    const dayLines: string[] = [];
    for (let i: number = 0; i < n; i++) {
      dayLines.push(describeCourse(rows[i], sections));
    }
    if (rows.length > n) {
      dayLines.push(`等 ${rows.length} 门`);
    }
    lines.push(`${weekdayName(wd)}：${dayLines.join('；')}`);
  }
  if (total === 0) {
    return `${label}（第 ${week} 周）整周没有课。`;
  }
  const head: string = group(`${label}（第 ${week} 周）一共 ${total} 节`);
  // ⚠ 不能按「总节数 > MAX_COURSES」拒答：整周是**按天合成行**的，
  //   一周 13 节只占 5 行（每天一行），完全放得下。实测事故：13 节被拒答成
  //   「课太多，逐天列会长到看不清」，用户问整周却什么都没拿到。
  //   真正怕撑爆的是**单天**一行的长度，所以只对每天的行数做截断。
  const out: string[] = [];
  for (let i: number = 0; i < lines.length; i++) {
    out.push(lines[i]);
  }
  // 尾行给一条「可照抄的下一步」：整周课表信息量大，用户往往接着问空档或某门课。
  // ⚠ 只加一行，别把追问提示变成新的噪声源。
  return `${head}\n${out.join('\n')}\n→ 问「哪天有半天没课」看空档`;
}

/**
 * 本周从今天起还剩几节（「今天还有几节课」「这周还剩几节」）。
 *
 * ⚠ 与整周视图不同：这里是「剩下的」，所以**起点是今天**而不是周一；
 *   今天已经上过的课也不该算进去 —— 用当前节次的结束时间比。
 */
function restOfWeek(list: CourseItem[], sections: SectionTime[], snap: TermSnapshot, now: Date): string {
  const week: number = snap.week;
  if (week < 1) {
    return `还没开学（${dayText(snap.startDate)}开始），现在没有课。`;
  }
  if (week > snap.term.totalWeeks) {
    return `本学期已经结束（共 ${snap.term.totalWeeks} 周）。`;
  }
  const todayWd: number = DateUtil.weekdayOf(now);
  const nowMin: number = now.getHours() * 60 + now.getMinutes();

  const lines: string[] = [];
  let left: number = 0;
  for (let wd: number = todayWd; wd <= 7; wd++) {
    const rows: CourseItem[] = coursesOn(list, wd, week);
    const kept: CourseItem[] = [];
    for (let i: number = 0; i < rows.length; i++) {
      // 只有「今天」需要按时间过滤已上过的；明天及以后全部算剩下
      if (wd === todayWd) {
        const endTxt: string = sectionEnd(rows[i], sections);
        const endMin: number = endTxt.length > 0 ? DateUtil.minutesOf(endTxt) : -1;
        if (endMin >= 0 && nowMin > endMin) {
          continue;
        }
      }
      kept.push(rows[i]);
    }
    if (kept.length === 0) {
      continue;
    }
    left += kept.length;
    const dayLabel: string = wd === todayWd ? `今天（${weekdayName(wd)}）` : weekdayName(wd);
    const items: string[] = [];
    const n: number = Math.min(kept.length, MAX_PER_DAY);
    for (let i: number = 0; i < n; i++) {
      items.push(describeCourse(kept[i], sections));
    }
    if (kept.length > n) {
      items.push(`等 ${kept.length} 门`);
    }
    lines.push(`${dayLabel}  ${kept.length} 节`);
    lines.push(`  ${items.join('；')}`);
  }

  if (left === 0) {
    return `本周（第 ${week} 周）的课都上完了，${todayWd === 7 ? '下周见' : '剩下的时间没课'}。`;
  }
  const head: string = group(`本周还剩 ${left} 节（第 ${week} 周）`);
  return `${head}\n${lines.join('\n')}`;
}

/** 一门课的结束时间（「14:00-15:30」的右半边）；作息表缺失返回空串 */
function sectionEnd(c: CourseItem, sections: SectionTime[]): string {
  if (sections.length === 0) {
    return '';
  }
  const b: number = Math.max(1, Math.min(sections.length, Math.floor(c.endSection)));
  return sections[b - 1].end;
}

/**
 * 从课表里猜用户说的是哪门课（与 `matchCourse` 同思路，但数据源是 `CourseItem`）。
 * 课表课名和成绩课名经常差一两个字（后缀序号、"（B）"），所以同样用字符重叠打分。
 */
function matchCourseItem(input: string, list: CourseItem[]): CourseItem | null {
  let best: CourseItem | null = null;
  let bestScore: number = 0;
  for (let i: number = 0; i < list.length; i++) {
    const name: string = list[i].name;
    if (name.length === 0 || list[i].noSchedule) {
      continue;
    }
    let hit: number = 0;
    let prev: string = '';
    for (let j: number = 0; j < input.length; j++) {
      const ch: string = input.charAt(j);
      if (ch === prev) {
        continue;
      }
      prev = ch;
      if (ch >= '\u4e00' && ch <= '\u9fa5' && name.indexOf(ch) >= 0) {
        hit++;
      }
    }
    if (hit > bestScore) {
      bestScore = hit;
      best = list[i];
    }
  }
  return bestScore >= 2 ? best : null;
}

/** 是否在问「某门课什么时候上 / 在哪上 / 谁教」——这类问题要给安排，不是给当天课表 */
function asksCourseSchedule(text: string): boolean {
  const keys: string[] = [
    '在哪上', '哪里上', '哪个教室', '哪间教室', '几号楼', '什么时候上', '啥时候上',
    '几点上', '几点的课', '谁教', '老师是', '哪个老师', '教师是', '上课地点', '上课时间'
  ];
  for (let i: number = 0; i < keys.length; i++) {
    if (text.indexOf(keys[i]) >= 0) {
      return true;
    }
  }
  return false;
}

/**
 * 某门课的上课安排（含下一次是哪天）。
 * 返回 null 表示「没问到课名」或「不是这类问法」，让调用方走原分支。
 */
function tryCourseSchedule(text: string, list: CourseItem[], sections: SectionTime[],
  snap: TermSnapshot, now: Date, expanded: string): string | null {
  if (!asksCourseSchedule(text)) {
    return null;
  }
  const hit: CourseItem | null = matchCourseItem(expanded, list);
  if (hit === null) {
    return null;
  }
  const week: number = snap.week;
  const todayWd: number = DateUtil.weekdayOf(now);
  // 本周内所有该课的时段（可能一周上两次）
  const slots: CourseItem[] = [];
  for (let i: number = 0; i < list.length; i++) {
    const c: CourseItem = list[i];
    if (c.noSchedule || c.name !== hit.name) {
      continue;
    }
    if (week >= 1 && c.weeks.indexOf(week) >= 0) {
      slots.push(c);
    }
  }
  slots.sort((a: CourseItem, b: CourseItem) => a.weekday !== b.weekday
    ? a.weekday - b.weekday : a.startSection - b.startSection);

  const lines: string[] = [];
  lines.push(group(hit.name));

  // 下一次：本周里排在今天之后（或今天还没下课）的第一个时段
  const nowMin: number = now.getHours() * 60 + now.getMinutes();
  let next: CourseItem | null = null;
  for (let i: number = 0; i < slots.length; i++) {
    const c: CourseItem = slots[i];
    if (c.weekday > todayWd) {
      next = c;
      break;
    }
    if (c.weekday === todayWd) {
      const endMin: number = DateUtil.minutesOf(sectionEnd(c, sections));
      if (endMin < 0 || nowMin <= endMin) {
        next = c;
        break;
      }
    }
  }
  if (next !== null) {
    const when: string = next.weekday === todayWd
      ? '今天'
      : (next.weekday === todayWd + 1 ? '明天' : weekdayName(next.weekday));
    lines.push(kv('下次上课', `${when} ${describeCourse(next, sections)}`, 10));
  } else if (slots.length > 0) {
    lines.push(kv('下次上课', '本周已经上完，下周同一时间', 10));
  } else {
    lines.push(kv('下次上课', '本周没有这门课', 10));
  }
  if (hit.teacher.length > 0) {
    lines.push(kv('教师', briefTeacher(hit.teacher), 10));
  }
  if (hit.location.length > 0) {
    lines.push(kv('教室', hit.location, 10));
  }

  if (slots.length > 0) {
    lines.push('');
    lines.push(group('本周时段'));
    for (let i: number = 0; i < slots.length; i++) {
      const c: CourseItem = slots[i];
      const time: string = sections.length > 0
        ? `${sectionStart(c, sections)}-${sectionEnd(c, sections)}`
        : `第 ${c.startSection}-${c.endSection} 节`;
      const room: string = c.location.length > 0 ? `  ${c.location}` : '';
      lines.push(numbered(i + 1, `${weekdayName(c.weekday)} ${time}${room}`));
    }
  }
  return lines.join('\n');
}

/** 一门课的开始时间（作息表缺失返回空串） */
function sectionStart(c: CourseItem, sections: SectionTime[]): string {
  if (sections.length === 0) {
    return '';
  }
  const a: number = Math.max(1, Math.min(sections.length, Math.floor(c.startSection)));
  return sections[a - 1].start;
}

// ────────────────────────── 下节课 ──────────────────────────

// ────────────────────────── 报时 ──────────────────────────

/**
 * 「今天几号 / 星期几 / 现在几点」。
 *
 * 数据零依赖（`new Date()`），但**必须顺带报第几周** —— 报时是小艺自己就能做的事，
 * 「今天是第 12 周周五」才是本应用能给的增量信息。
 *
 * ⚠ 用户可能问的是明天/后天（「明天几号」），所以统一走 `parseDayTarget` 取偏移，
 *   不要一律按今天算 —— 那会把「明天几号」答成今天的日期，是错答案。
 */
function answerClock(input: string, now: Date): string {
  const t: DayTarget = parseDayTarget(input, now);
  const dayOffset: number = t.matched ? t.dayOffset : 0;
  const d: Date = DateUtil.addDays(now, dayOffset);
  const wd: number = DateUtil.weekdayOf(d);
  const dateText: string = DateUtil.format(d);
  // 没命中时间词时按今天答；命中了就用它自己的叫法（「明天」「下周三」）
  const label: string = t.matched ? t.label : '今天';

  const lines: string[] = [];
  // 第一行必须是答案本身：日期 + 星期，两个问题一并答掉
  lines.push(`${label}是 ${dayText(dateText)}（${weekdayName(wd)}）`);

  // 第几周：本应用独有的信息。
  // ⚠ 必须按**目标日期**算周次，不能用 `snap.week`：问「周五几号」而今天周日时，
  //   目标已经跨进下一周，报「第 12 周」就是错答案。
  const snap: TermSnapshot = snapshot(now);
  const targetWeek: number = t.matched ? weekOf(snap.term, now, t) : snap.week;
  if (targetWeek >= 1 && targetWeek <= snap.term.totalWeeks) {
    const kind: string = dayKindText(dateText);
    const hname: string = holidayNameOf(dateText);
    const tail: string = hname.length > 0 ? `，${hname}假期` : (kind === '正常上课日' ? '' : `，${kind}`);
    lines.push(`第 ${targetWeek} 周（共 ${snap.term.totalWeeks} 周）${tail}`);
  } else if (targetWeek < 1) {
    lines.push(`还没开学（${dayText(snap.startDate)}开始，共 ${snap.term.totalWeeks} 周）`);
  } else {
    lines.push(`本学期已结束（共 ${snap.term.totalWeeks} 周）`);
  }

  // 问「几点」补当前时刻。只对今天成立 —— 「明天几点」没有唯一答案
  // （明天可能一整天没课，也可能有好几节），硬答一个时间就是编。
  const asksTime: boolean = input.indexOf('几点') >= 0 || input.indexOf('现在时间') >= 0;
  if (asksTime && dayOffset === 0) {
    const hh: string = DateUtil.pad(now.getHours());
    const mi: string = DateUtil.pad(now.getMinutes());
    lines.push(`现在是 ${hh}:${mi}`);
  }
  return lines.join('\n');
}

function answerNextClass(snap: TermSnapshot, now: Date): string {
  const list: CourseItem[] | null = AgentCache.courses(snap.term);
  markCourses(list === null ? 0 : list.length);
  if (list === null || list.length === 0) {
    return NO_DATA_COURSE;
  }
  if (snap.week < 1) {
    return `还没开学（${dayText(snap.startDate)}开始），现在没有课。`;
  }
  const info: NextClassInfo = NextClass.find(list, snap.term, now, 7);
  if (info.state === NC_NONE) {
    return '接下来七天没有排课。';
  }
  // ⚠ minutes 跨天是 d*1440+…（明天的课会是 1000+ 分钟）⇒ 只有今天才报分钟
  const when: string = info.dayOffset === 0
    ? (info.minutes > 0 ? `还有 ${info.minutes} 分钟` : '马上开始')
    : `${relativeDay(info.dayOffset, '')} ${info.startText}`;
  // 竖排比长句好扫：科目/时间/地点/倒计时各占一行，用户抬头就能抓到最关心的那条
  const lines: string[] = [];
  lines.push(group(info.state === NC_ONGOING ? '正在上课' : '下节课'));
  lines.push(kv('科目', info.name, 8));
  lines.push(kv('时间', `${when}  ${info.rangeText}`, 8));
  if (info.room.length > 0) {
    lines.push(kv('地点', info.room, 8));
  }
  if (info.state === NC_ONGOING && info.minutes > 0) {
    lines.push(kv('下课', `还有 ${info.minutes} 分钟`, 8));
  }
  return lines.join('\n');
}

// ────────────────────────── 校历 / 假期 ──────────────────────────

function answerCalendar(input: string, snap: TermSnapshot, now: Date): string {
  const todayText: string = DateUtil.format(now);

  // 问假期名（国庆 / 中秋 / 元旦 / 春节 / 寒假）
  const names: string[] = ['中秋', '国庆', '元旦', '春节'];
  for (let i: number = 0; i < names.length; i++) {
    if (input.indexOf(names[i]) >= 0) {
      const h: HolidaySpan | null = nextHoliday(todayText);
      return holidayAnswer(names[i], h, todayText);
    }
  }

  // 问"什么时候放假"这种泛问
  if (input.indexOf('放假') >= 0 || input.indexOf('假期') >= 0 || input.indexOf('什么时候放假') >= 0) {
    const h: HolidaySpan | null = nextHoliday(todayText);
    if (h === null) {
      return `内置假期表只到 ${coverageText()}，之后以学校通知为准。`;
    }
    const days: number = DateUtil.diffDays(now, DateUtil.parse(h.start));
    const when: string = days <= 0 ? '已经在放' : `还有 ${days} 天`;
    return `下一个假期是${h.name}：${dayText(h.start)} 到 ${dayText(h.end)}，共 ${spanDays(h)} 天（${when}）。`;
  }

  // 问"第几周 / 周次"
  if (snap.week < 1) {
    return `还没开学。本学期 ${dayText(snap.startDate)} 开始，共 ${snap.term.totalWeeks} 周。`;
  }
  if (snap.week > snap.term.totalWeeks) {
    return `本学期已经结束（共 ${snap.term.totalWeeks} 周）。`;
  }
  const kind: string = dayKindText(todayText);
  const hname: string = holidayNameOf(todayText);
  const todayPart: string = hname.length > 0 ? `，今天是${hname}假期` : (kind === '正常上课日' ? '' : `，今天${kind}`);
  return `现在是第 ${snap.week} 周（${snap.label}，共 ${snap.term.totalWeeks} 周）${todayPart}。`;
}

function holidayAnswer(name: string, h: HolidaySpan | null, todayText: string): string {
  if (h === null) {
    return `内置假期表只到 ${coverageText()}，${name}的安排之后以学校通知为准。`;
  }
  if (h.name !== name) {
    // 用户问的假期已经过去了，最近的那个是别的 —— 如实说，不要把别的假期当答案
    return `${name}已经过了。下一个假期是${h.name}：${dayText(h.start)} 到 ${dayText(h.end)}，共 ${spanDays(h)} 天。`;
  }
  const days: number = DateUtil.diffDays(DateUtil.parse(todayText), DateUtil.parse(h.start));
  const tail: string = days > 0 ? `，还有 ${days} 天` : (days === 0 ? '，今天开始' : '，正在放假');
  return `${name}：${dayText(h.start)} 到 ${dayText(h.end)}，共 ${spanDays(h)} 天${tail}。`;
}

// ────────────────────────── 考试 ──────────────────────────

function answerExam(input: string, now: Date): string {
  const all: ExamItem[] = AgentCache.exams();
  AgentVerify.mark(KIND_EXAM, all.length, AgentCache.stampOf(DataStore.KEY_EXAMS));
  if (all.length === 0) {
    return NO_DATA_EXAM;
  }
  const upcoming: ExamItem[] = [];
  for (let i: number = 0; i < all.length; i++) {
    const d: Date = DateUtil.parse(all[i].date);
    // ⚠ 今天已经考完的场次不算待考：`diffDays >= 0` 会把上午考完的也算进去
    if (DateUtil.diffDays(now, d) < 0) {
      continue;
    }
    if (DateUtil.diffDays(now, d) === 0 && isExamOver(all[i], now)) {
      continue;
    }
    upcoming.push(all[i]);
  }
  if (upcoming.length === 0) {
    return '没有待考的科目了，之前的考试都已结束。';
  }
  upcoming.sort((a: ExamItem, b: ExamItem) =>
    DateUtil.parse(a.date).getTime() - DateUtil.parse(b.date).getTime());

  // 「下一场 / 最近一场」只要一个结果，倒计时才是重点
  const onlyNext: boolean = input.indexOf('下一场') >= 0 || input.indexOf('最近') >= 0
    || input.indexOf('接下来') >= 0 || input.indexOf('第一场') >= 0;
  if (onlyNext) {
    return examOne(upcoming[0], now, `下一场（共 ${upcoming.length} 场待考）`);
  }

  const n: number = Math.min(upcoming.length, MAX_EXAMS);
  const lines: string[] = [];
  lines.push(group(`待考 ${upcoming.length} 场`));
  // 最近一场单独提出来做「倒计时」，比埋在列表第一行更容易扫到
  const first: ExamItem = upcoming[0];
  const firstDays: number = DateUtil.diffDays(now, DateUtil.parse(first.date));
  lines.push(`最近：${fit(first.courseName, 30)}  ${dayText(first.date)}  ${countdownText(firstDays)}`);
  lines.push('');
  for (let i: number = 0; i < n; i++) {
    const e: ExamItem = upcoming[i];
    const days: number = DateUtil.diffDays(now, DateUtil.parse(e.date));
    const time: string = e.timeRange.length > 0 ? ` ${e.timeRange}` : '';
    const room: string = e.location.length > 0 ? ` ${fit(e.location, 20)}` : '';
    const seat: string = e.seat.length > 0 ? ` ${e.seat}号` : '';
    lines.push(numbered(i + 1, `${dayText(e.date)}${time}  ${fit(e.courseName, 30)}${room}${seat}  ${countdownText(days)}`));
  }
  if (upcoming.length > n) {
    lines.push(`还有 ${upcoming.length - n} 场未列出。`);
  }
  return lines.join('\n');
}

/** 「还有 13 天」/「今天」/「明天」—— 倒计时统一口径，别每处各写一遍 */
function countdownText(days: number): string {
  if (days === 0) {
    return '今天';
  }
  if (days === 1) {
    return '明天';
  }
  return `还有 ${days} 天`;
}

/** 单场考试的详情块（「下一场考试」用） */
function examOne(e: ExamItem, now: Date, title: string): string {
  const days: number = DateUtil.diffDays(now, DateUtil.parse(e.date));
  const lines: string[] = [];
  lines.push(group(title));
  lines.push(kv('科目', e.courseName, 8));
  lines.push(kv('日期', `${dayText(e.date)}（${countdownText(days)}）`, 8));
  if (e.timeRange.length > 0) {
    lines.push(kv('时间', e.timeRange, 8));
  }
  if (e.location.length > 0) {
    lines.push(kv('考场', e.location, 8));
  }
  if (e.seat.length > 0) {
    lines.push(kv('座位', `${e.seat} 号`, 8));
  }
  return lines.join('\n');
}

/** 今天的考试是否已经结束（`timeRange` 形如 "10:00-12:00"；解析不出来就当作没结束，宁可多提醒） */
function isExamOver(e: ExamItem, now: Date): boolean {
  const t: string = e.timeRange;
  if (t.length === 0) {
    return false;
  }
  const idx: number = t.indexOf('-');
  if (idx <= 0) {
    return false;
  }
  const end: string = t.substring(idx + 1).trim();
  const endMin: number = DateUtil.minutesOf(end);
  if (endMin < 0) {
    return false;
  }
  return now.getHours() * 60 + now.getMinutes() > endMin;
}

// ────────────────────────── 成绩 ──────────────────────────

function describeScore(s: ScoreItem): string {
  const gp: string = s.gradePoint > 0 ? `，绩点 ${round2(s.gradePoint)}` : '';
  const credit: string = s.credit > 0 ? `，${s.credit} 学分` : '';
  const kind: string = s.examType.length > 0 ? `（${s.examType}）` : '';
  return `${s.courseName}：${s.scoreText}${gp}${credit}${kind}`;
}

/**
 * 从输入里猜用户指的是哪门课。
 *
 * 不做分词 —— 用户说"高数"，课名是"高等数学"，任何严格匹配都会落空。
 * 这里用「输入中的汉字有多大比例出现在课名里」打分，命中 ≥2 个字才认，
 * 认不出来就返回 null 交给上层列全部成绩（宁可多给，不要答"查不到"）。
 *
 * ⚠ 调用方传入的 input **应当已经过 `AgentIntent.expandAbbr()`**：
 *   "高数多少分" 会变成 "高数多少分 高等数学"，
 *   于是「高」「等」「数」「学」四个字命中，在「数学分析」并存时也能选对。
 */
function matchCourse(input: string, list: ScoreItem[]): ScoreItem | null {
  if (list.length === 0) {
    return null;
  }
  let best: ScoreItem | null = null;
  let bestScore: number = 0;
  for (let i: number = 0; i < list.length; i++) {
    const name: string = list[i].courseName;
    if (name.length === 0) {
      continue;
    }
    let hit: number = 0;
    let prev: string = '';
    for (let j: number = 0; j < input.length; j++) {
      const ch: string = input.charAt(j);
      if (ch === prev) {
        continue; // 连续重复字只算一次，避免"分分分"刷分
      }
      prev = ch;
      if (ch >= '\u4e00' && ch <= '\u9fa5' && name.indexOf(ch) >= 0) {
        hit++;
      }
    }
    if (hit > bestScore) {
      bestScore = hit;
      best = list[i];
    }
  }
  // 2 个字是「能确定是这门课」的下限：1 个字在"大学英语"和"英语听力"之间分不开
  return bestScore >= 2 ? best : null;
}

/** 从成绩文本里取数值分数；取不到（合格/优秀/未出分）返回 -1 */
function scoreValue(s: ScoreItem): number {
  const t: string = s.scoreText.replace(/\s/g, '');
  if (t.length === 0) {
    return -1;
  }
  const m: RegExpMatchArray | null = t.match(/\d+(\.\d+)?/);
  if (m === null) {
    return -1;
  }
  const v: number = Number(m[0]);
  return Number.isFinite(v) ? v : -1;
}

/**
 * 「我哪门最差 / 最高分是哪门」。
 *
 * ⚠ 只比**数值分**：`合格`/`优秀` 这类等级制没有可比性，混进去会把「合格」当成 0 分。
 *   全部都是等级制时返回空串，让调用方退回完整列表并说明原因。
 */
function extremeScore(list: ScoreItem[], lowest: boolean): string {
  let pick: ScoreItem | null = null;
  let best: number = lowest ? Number.MAX_VALUE : -Number.MAX_VALUE;
  let counted: number = 0;
  for (let i: number = 0; i < list.length; i++) {
    const v: number = scoreValue(list[i]);
    if (v < 0) {
      continue;
    }
    counted++;
    if (lowest ? v < best : v > best) {
      best = v;
      pick = list[i];
    }
  }
  if (pick === null || counted === 0) {
    return '';
  }
  const label: string = lowest ? '分数最低' : '分数最高';
  const lines: string[] = [];
  lines.push(group(lowest ? '最低分' : '最高分'));
  lines.push(numbered(1, describeScore(pick)));
  lines.push('');
  lines.push(`注：在 ${counted} 门有数值分（0~100）的课里比出来的；合格/优秀这类等级制不参与比较。`);
  return lines.join('\n');
}

function answerScore(input: string, list: ScoreItem[]): string {
  AgentVerify.mark(KIND_SCORE, list.length, AgentCache.stampOf(DataStore.KEY_OVERALL_GRADES));
  if (list.length === 0) {
    return NO_DATA_SCORE;
  }
  const hit: ScoreItem | null = matchCourse(input, list);
  if (hit !== null) {
    return describeScore(hit);
  }
  // ⚠ 必须在 matchCourse **之后**：「生理学出来了吗」问的是那一门，
  //   先判进度会把「已出分的课」答成「还有 3 门没出」，反而不给分数。
  if (asksScoreProgress(input)) {
    const prog: string | null = answerScoreProgress(list);
    if (prog !== null) {
      return prog;
    }
  }
  // 「最差/最高」是独立问法：用户不是要清单，是要那一个极值
  const wantLow: boolean = input.indexOf('最差') >= 0 || input.indexOf('最低') >= 0
    || input.indexOf('最烂') >= 0 || input.indexOf('最不好') >= 0 || input.indexOf('哪门差') >= 0;
  const wantHigh: boolean = input.indexOf('最高') >= 0 || input.indexOf('最好') >= 0
    || input.indexOf('最强') >= 0 || input.indexOf('哪门好') >= 0;
  if (wantLow || wantHigh) {
    const ex: string = extremeScore(list, wantLow && !wantHigh);
    if (ex.length > 0) {
      return ex;
    }
    // 全是等级制：说清楚为什么不给，再给清单
    return '你的成绩都是「合格/优秀」这类等级，没有可比的分数。完整清单：\n' + scoreListBody(list);
  }
  return scoreListBody(list);
}

/**
 * 「成绩出来了没 / 出了几门」—— 问的是**出分进度**，不是清单。
 *
 * 为什么必须单列：用户问「成绩单什么时候出」时，回一份 48 门清单等于没回答问题
 * —— 他想知道的是「还有几门没出」。而且这门课的分数**不在本机**（要联网拉教务），
 * 所以只能报本地快照的出分情况 + 明确说什么时候能拿到新的。
 *
 * @returns 非 null 表示已答复
 */
function answerScoreProgress(list: ScoreItem[]): string | null {
  let total: number = 0;
  let out: number = 0;
  const pending: string[] = [];
  for (let i: number = 0; i < list.length; i++) {
    const s: ScoreItem = list[i];
    if (s.courseName.length === 0) {
      continue;
    }
    total++;
    if (s.scoreText.replace(/\s/g, '').length > 0) {
      out++;
    } else if (pending.length < 5) {
      pending.push(s.courseName);
    }
  }
  if (total === 0) {
    return null;
  }
  const lines: string[] = [];
  if (out === total) {
    lines.push(`本机这份成绩里 ${total} 门全出分了。`);
  } else {
    lines.push(`本机这份成绩里 ${out} / ${total} 门已出分，还有 ${total - out} 门没出。`);
    if (pending.length > 0) {
      lines.push(`没出的：${pending.join('、')}${total - out > pending.length ? ' 等' : ''}`);
    }
  }
  lines.push('新分数要联网从教务拉，我这边不发请求 —— 打开南依助手拉一次，再问我就能看到。');
  return lines.join('\n');
}

/** 是否在问「出分进度」而不是「成绩是多少」 */
function asksScoreProgress(text: string): boolean {
  const keys: string[] = [
    '出来了吗', '出来了没', '出分', '出了没', '出了吗', '什么时候出', '啥时候出', '几号出',
    '还没出', '没出分', '出完了', '出了几门', '几门出了'
  ];
  for (let i: number = 0; i < keys.length; i++) {
    if (text.indexOf(keys[i]) >= 0) {
      return true;
    }
  }
  return false;
}

/** 成绩清单正文（「列出所有成绩」与「等级制兜底」共用） */
function scoreListBody(list: ScoreItem[]): string {
  const scored: ScoreItem[] = [];
  for (let i: number = 0; i < list.length; i++) {
    if (list[i].scoreText.replace(/\s/g, '').length > 0) {
      scored.push(list[i]);
    }
  }
  if (scored.length === 0) {
    return '有成绩记录，但一门都还没出分。';
  }
  const n: number = Math.min(scored.length, MAX_SCORES);
  const lines: string[] = [];
  lines.push(group(`成绩清单 · 共 ${scored.length} 门`));
  for (let i: number = 0; i < n; i++) {
    const s: ScoreItem = scored[i];
    // ⚠ 必须 `pad(fit(...))` 两步：只 fit 不 pad，短课名不会补空格，后面的分数列就歪了
    const name: string = pad(fit(s.courseName, 24), 24);
    const score: string = padLeft(s.scoreText.length > 0 ? s.scoreText : '--', 6);
    const gp: string = s.gradePoint > 0 ? `  绩点 ${padLeft(round2(s.gradePoint), 4)}` : '';
    const credit: string = s.credit > 0 ? `  ${s.credit} 学分` : '';
    lines.push(numbered(i + 1, `${name}${score}${gp}${credit}`));
  }
  if (scored.length > n) {
    lines.push(`还有 ${scored.length - n} 门未列出。`);
  }
  lines.push('');
  lines.push('注：说课名可查单科（如「高等数学多少分」）；完整明细看应用「成绩查询」。');
  return lines.join('\n');
}

// ────────────────────────── 学业（绩点 / 学分 / 排名） ──────────────────────────

function answerAcademic(): string {
  const rep: AcademicReport | null = AgentCache.academic();
  const og: OverallGrades | null = AgentCache.overall();
  if (rep === null && og === null) {
    return NO_DATA_SCORE;
  }
  const courses: ScoreItem[] = og !== null ? og.courses : AgentCache.scores();
  AgentVerify.mark(KIND_ACADEMIC, courses.length, AgentCache.stampOf(DataStore.KEY_ACADEMIC));
  const lines: string[] = [];
  // 学分进度条：分母优先用培养方案的总学分要求，没有就只给数字（不编一个假分母）
  const planTotal: number = answerPlanTotalCredit();

  // 绩点：官方学业报告优先（直接读教务页），没有就用成绩明细加权算
  let gpaText: string = '--';
  if (rep !== null && rep.gpa > 0) {
    gpaText = round2(rep.gpa);
  } else {
    // 与 `GpaStat` 同口径：只算必修 + credit>0，任选课不参与
    let sumW: number = 0;
    let sumC: number = 0;
    for (let i: number = 0; i < courses.length; i++) {
      const s: ScoreItem = courses[i];
      if (s.courseType.indexOf('任选') >= 0) {
        continue;
      }
      if (s.gradePoint > 0 && s.credit > 0 && s.scoreText.replace(/\s/g, '').length > 0) {
        sumW += s.gradePoint * s.credit;
        sumC += s.credit;
      }
    }
    if (sumC > 0) {
      gpaText = round2(sumW / sumC);
    }
  }

  // 已通过的学分（**自己算**）：`AcademicReport.totalEarned` 是**门数**不是学分，
  // 老版本把它当学分显示，于是学生看到「已获学分：68」（实际是 68 门）。
  const metrics = ScoreMetricsCalc.of(courses, og !== null ? og.stats : null);
  let earnedCredit: number = 0;
  for (let i: number = 0; i < courses.length; i++) {
    const s: ScoreItem = courses[i];
    if (s.credit <= 0 || s.scoreText.replace(/\s/g, '').length === 0) {
      continue;
    }
    if (!isFailedScore(s)) {
      earnedCredit += s.credit;
    }
  }

  // ── 竖排键值：一眼能扫，不用在句子里找数字 ──
  lines.push(group('学业总览'));
  lines.push(kv('平均学分绩点', gpaText, 14));
  if (earnedCredit > 0) {
    const earned: number = Math.round(earnedCredit * 10) / 10;
    if (planTotal > 0) {
      // 有培养方案分母时才画条：127/160 ■■■■■■■□□□ 79%
      lines.push(kv('已获学分', `${earned} / ${planTotal}  ${bar(earned, planTotal, 10)}  ${pct(earned, planTotal)}`, 14));
    } else {
      lines.push(kv('已获学分', `${earned}（必修 + 选修里通过的都算）`, 14));
    }
  }
  if (metrics.passed + metrics.failed > 0) {
    const rate: string = ScoreMetricsCalc.passRateText(metrics);
    lines.push(kv('通过率', `${rate}  ${bar(metrics.passed, metrics.passed + metrics.failed, 10)}  ${metrics.passed} 过 / ${metrics.failed} 挂`, 14));
  }
  const avg: string = ScoreMetricsCalc.numText(metrics.avgScore, 2);
  if (avg !== '--') {
    lines.push(kv('加权平均分', avg, 14));
  }
  // 门数：这里才是 totalEarned 的正确用法
  if (rep !== null && rep.totalEarned > 0) {
    const plan: string = rep.totalRequired > 0 ? ` / 计划 ${rep.totalRequired} 门` : '';
    lines.push(kv('已通过', `${rep.totalEarned} 门${plan}`, 14));
  }

  // ⚠ 排名：教务系统里真的没有（`TermScore.rank` 写死 0）。
  //   必须明确说查不到 —— 不能编、也不能糊一句「暂无数据」让用户以为再等就有。
  if (rep !== null && rep.rank > 0 && rep.classSize > 0) {
    lines.push(kv('专业排名', `${rep.rank} / ${rep.classSize}`, 14));
  }
  lines.push('');
  lines.push('注：必修课学分加权，任选课不计入绩点；补考重修取最高分。排名教务不提供。');
  return lines.join('\n');
}

/**
 * 培养方案要求的总学分（只用于给进度条找分母）。
 * 拿不到就返回 0 —— 调用方会退化成「只显示已获学分」，绝不拿一个猜的数当分母。
 *
 * ⚠ `PlanProgress` 上**没有** `requiredCredit` 字段，总学分在 `categories[].required`
 *   （注释原文：应修=计划总学分 jdkcxf）。求和前必须 `Number()`：磁盘 JSON 反序列化后
 *   数字可能是字符串，直接 `+` 会拼成字符串。
 */
function answerPlanTotalCredit(): number {
  const p: PlanProgress | null = AgentCache.planProgress();
  AgentVerify.mark(KIND_PLAN, p === null || !p.available ? 0 : 1,
    AgentCache.stampOf(DataStore.KEY_PLAN_PROGRESS));
  if (p === null || !p.available) {
    return 0;
  }
  const cats: CreditCategory[] = p.categories;
  if (cats === undefined || !Array.isArray(cats)) {
    return 0;
  }
  let sum: number = 0;
  for (let i: number = 0; i < cats.length; i++) {
    const v: number = Number(cats[i].required);
    if (Number.isFinite(v) && v > 0) {
      sum += v;
    }
  }
  return sum;
}

/** 只问「排名」本身（不要那一堆绩点/学分） */
function asksRankOnly(text: string): boolean {
  // ⚠ 判据必须是「排名是句子的**主语**」，不是「句子里有排名」。
  //   「排名怎么算」问的是口径 ⇒ 仍走总览；「我排第几」问的是名次 ⇒ 走这里。
  const keys: string[] = [
    '我的排名', '我排名', '排名多少', '班级排名', '专业排名多少', '年级排名',
    '排第几', '排第几名', '我第几', '名次', '排名呢', '还有排名', '排名怎么看',
    '排名在哪', '排名怎么查', '排名查不到'
  ];
  for (let i: number = 0; i < keys.length; i++) {
    if (text.indexOf(keys[i]) >= 0) {
      return true;
    }
  }
  // 仅一句「排名」两个字的极短问法：整句归一后长度就是 2
  return text === '排名';
}

/**
 * 「排名」的直答。
 *
 * ⚠ 口径依据（项目内已核）：教务系统 `TermScore.rank` 写死 0，**真的没有排名**；
 *   真源是自助打印平台 tydy 生成的成绩单（带专业排名）。
 *   所以这里既不能说「暂无数据」（让人以为再等等就有），也不能编一个数。
 */
function answerRankOnly(): string {
  const lines: string[] = [];
  lines.push('排名教务系统里不提供，我这儿查不到。');
  lines.push('带专业排名的成绩单要在自助打印平台出：tydy.njmu.edu.cn（浏览器登录后自己打一份）。');
  lines.push('应用没接这个平台，所以不会自动帮你拿到名次。');
  return lines.join('\n');
}

/** 一门课是否挂了（与 ScoreMetricsCalc 同口径） */
function isFailedScore(s: ScoreItem): boolean {
  const t: string = s.scoreText.replace(/\s/g, '');
  if (t.length === 0) {
    return false; // 未出分不算挂
  }
  if (t.indexOf('不及格') >= 0 || t.indexOf('不合格') >= 0) {
    return true;
  }
  const m: RegExpMatchArray | null = s.scoreText.match(/\d+(\.\d+)?/);
  if (m === null) {
    return false;
  }
  return Number(m[0]) < 60;
}

// ────────────────────────── 四六级 / 计算机等级 ──────────────────────────

function answerLevelExam(input: string): string {
  const lv: LevelExamSummary | null = AgentCache.levelExams();
  AgentVerify.mark(KIND_LEVEL, lv === null || !lv.hasData ? 0 : 1,
    AgentCache.stampOf(DataStore.KEY_LEVEL_EXAMS));
  if (lv === null || !lv.hasData) {
    return NO_DATA_LEVEL;
  }
  const askCet4: boolean = input.indexOf('四级') >= 0 || input.indexOf('cet4') >= 0;
  const askCet6: boolean = input.indexOf('六级') >= 0 || input.indexOf('cet6') >= 0;
  const askPc: boolean = input.indexOf('计算机') >= 0;
  const lines: string[] = [];

  if (askCet4 || (!askCet6 && !askPc)) {
    lines.push(lv.cet4 > 0
      ? `四级：${lv.cet4} 分，${lv.cet4Passed ? '已通过' : '未过 425'}`
      : '四级：还没有成绩记录');
  }
  if (askCet6 || (!askCet4 && !askPc)) {
    lines.push(lv.cet6 > 0
      ? `六级：${lv.cet6} 分，${lv.cet6Passed ? '已通过' : '未过 425'}`
      : '六级：还没有成绩记录');
  }
  if (askPc || (!askCet4 && !askCet6)) {
    lines.push(lv.computerName.length > 0
      ? `计算机：${lv.computerName}，${lv.computerPassed ? '已合格' : '未合格'}`
      : '计算机等级：还没有成绩记录');
  }
  return lines.join('\n');
}

// ────────────────────────── 培养方案 ──────────────────────────

function answerPlan(): string {
  const p: PlanProgress | null = AgentCache.planProgress();
  if (p === null || !p.available) {
    return NO_DATA_PLAN;
  }
  const lines: string[] = [];
  // 门数进度：条比数字直观，一眼看出「还差多少」
  if (p.totalRequired > 0) {
    lines.push(group('培养方案进度'));
    lines.push(kv('已通过', `${p.totalEarned} / ${p.totalRequired} 门  ${bar(p.totalEarned, p.totalRequired, 10)}  ${pct(p.totalEarned, p.totalRequired)}`, 10));
    lines.push(kv('在读', `${p.studyingCount} 门`, 10));
    lines.push(kv('还没修', `${p.unearnedCount} 门`, 10));
  }
  if (p.failedCount > 0) {
    lines.push(kv('计划内未通过', `${p.failedCount} 门`, 10));
  }
  // 学分类别：修满的只提一句，没修满的逐条给条 —— 用户只关心缺的
  const todo: CreditCategory[] = [];
  const done: string[] = [];
  for (let i: number = 0; i < p.categories.length; i++) {
    const c: CreditCategory = p.categories[i];
    const req: number = Number(c.required);
    const got: number = Number(c.earned);
    if (!Number.isFinite(req) || req <= 0) {
      continue;
    }
    // ⚠ 已修学分缺失（NaN）时**绝不能**落到下面的 else：`NaN < req` 恒为 false，
    //   它会被塞进 done，界面上就出现「已修满：XX」而实际这一分都没修 —— 假达标。
    //   宁可整类不提，也不能给错误结论。
    if (!Number.isFinite(got)) {
      continue;
    }
    if (got < req) {
      todo.push(c);
    } else {
      done.push(c.name);
    }
  }
  if (todo.length > 0) {
    lines.push('');
    lines.push(group('还差学分的类别'));
    for (let i: number = 0; i < todo.length; i++) {
      const c: CreditCategory = todo[i];
      const req: number = Number(c.required);
      const got: number = Number(c.earned);
      lines.push(kv(c.name, `${got} / ${req}  ${bar(got, req, 10)}  还差 ${Math.round((req - got) * 10) / 10}`, 18));
    }
  }
  if (done.length > 0) {
    lines.push('');
    lines.push(`已修满：${done.join('、')}`);
  }
  if (p.outsideCount > 0) {
    lines.push(`另有 ${p.outsideCount} 门是计划外通过的课（不计入计划进度）。`);
  }
  return lines.join('\n');
}

// ────────────────────────── 个人信息 ──────────────────────────

function answerProfile(): string {
  const p: UserProfile | null = AgentCache.profile();
  if (p === null || p.name.length === 0) {
    return '本机还没有你的个人信息。打开南依助手登录一次就会同步。';
  }
  const lines: string[] = [`${p.name}（${p.studentId}）`];
  if (p.className.length > 0) {
    lines.push(`班级：${p.className}`);
  }
  if (p.major.length > 0) {
    lines.push(`专业：${p.major}`);
  }
  if (p.college.length > 0) {
    lines.push(`学院：${p.college}`);
  }
  if (p.counselor.length > 0) {
    lines.push(`辅导员：${p.counselor}`);
  }
  return lines.join('\n');
}

// ────────────────────────── 空教室 ──────────────────────────

/**
 * 空闲教室。
 *
 * ⚠ 这是全应用唯一「无法本地推算」的功能：一次请求就是全部数据，没缓存就只能说没有。
 * 所以回答**必须带上 `cond`（查询条件摘要）与 `at`（落盘时间）** ——
 * 用户看到"明达楼 309 空着"却不知道那是上周三的条件，会当成实时结果用，这是事故。
 */
function answerEmptyRoom(): string {
  const box: EmptyRoomCacheBox | null = AgentCache.emptyRooms();
  AgentVerify.mark(KIND_ROOM,
    box === null || box.rooms === undefined ? 0 : box.rooms.length,
    AgentCache.stampOf(DataStore.KEY_EMPTY_ROOMS));
  if (box === null || box.rooms === undefined || box.rooms.length === 0) {
    return NO_DATA_ROOM;
  }
  const cond: string = box.cond !== undefined && box.cond.length > 0 ? box.cond : '上次查询的条件';
  const at: string = box.at !== undefined && box.at.length > 0 ? box.at : '';
  const head: string = at.length > 0
    ? `按「${cond}」查出 ${box.rooms.length} 间空教室（${at} 的结果）：`
    : `按「${cond}」查出 ${box.rooms.length} 间空教室：`;
  const lines: string[] = [head];
  const n: number = Math.min(box.rooms.length, MAX_ROOMS);
  for (let i: number = 0; i < n; i++) {
    const r: EmptyRoomItem = box.rooms[i];
    const where: string = `${r.xqmc}${r.jxlmc}${r.lch.length > 0 ? r.lch + '层' : ''}`;
    const seat: string = r.sjzws.length > 0 ? ` ${r.sjzws}座` : '';
    lines.push(`${i + 1}. ${r.cdmc}（${where}${seat}）`);
  }
  if (box.rooms.length > n) {
    lines.push(`还有 ${box.rooms.length - n} 间没列出。`);
  }
  lines.push('⚠ 这是上次查询的结果，不是实时空位。要查指定时段请打开应用重新查。');
  return lines.join('\n');
}

// ────────────────────────── 一卡通 ──────────────────────────

/** 分转元；FEN_NA 是「未解析到」哨兵 */
function fenText(fen: number): string {
  const f: number = Number(fen);
  if (f === FEN_NA || Number.isNaN(f)) {
    return '—';
  }
  const neg: boolean = f < 0;
  const abs: number = Math.abs(f);
  const yuan: number = Math.floor(abs / 100);
  const cent: number = abs % 100;
  return `${neg ? '-' : ''}${yuan}.${cent < 10 ? '0' + cent : cent}`;
}

/** 一卡通余额 + 最近几笔消费。只读缓存，绝不发起请求（Extension 里没有登录态） */
function answerEcard(): string {
  const b: EcardBundle | null = AgentCache.ecard();
  // ⚠ 一卡通走 `put` 写的键，没有分键戳 ⇒ stamp 恒 0，只参与 R3（空数据）校验
  AgentVerify.mark(KIND_ECARD, b === null || b.balance === null || b.balance === undefined ? 0 : 1, 0);
  if (b === null || b.balance === null || b.balance === undefined) {
    return NO_DATA_ECARD;
  }
  const main: number = Number(b.balance.mainFen);
  if (main === FEN_NA) {
    return '一卡通余额没能解析出来。打开南依助手 →「一卡通」刷新一次。';
  }
  const lines: string[] = [`一卡通余额：${fenText(main)} 元`];
  // 子账户（电费/网费）只有开通了才有，有就一并给出
  const accs = b.balance.accounts;
  if (accs !== undefined && accs.length > 1) {
    const extra: string[] = [];
    for (let i: number = 0; i < accs.length; i++) {
      if (Number(accs[i].balanceFen) !== main) {
        extra.push(`${accs[i].name} ${fenText(accs[i].balanceFen)} 元`);
      }
    }
    if (extra.length > 0) {
      lines.push(`其他账户：${extra.join('，')}`);
    }
  }
  // 最近几笔**消费**：⚠ 必须过滤掉「存款 / 补助」这类正数进账，
  // 老版本把它们也列在「最近消费」下面，标题和内容对不上，用户会以为钱莫名多/少了。
  const txns = b.today !== undefined && b.today.length > 0 ? b.today : b.hist;
  if (txns !== undefined && txns.length > 0) {
    const spends: EcardTxn[] = [];
    for (let i: number = 0; i < txns.length; i++) {
      if (Number(txns[i].amountFen) < 0) {
        spends.push(txns[i]);
      }
    }
    if (spends.length > 0) {
      lines.push('最近消费：');
      const n: number = Math.min(spends.length, 3);
      for (let i: number = 0; i < n; i++) {
        const t: EcardTxn = spends[i];
        const place: string = t.subsystem.length > 0 ? t.subsystem : t.kind;
        lines.push(`${i + 1}. ${t.time.substring(5, 16)} ${place} ${fenText(t.amountFen)} 元`);
      }
    } else {
      lines.push('最近没有消费记录（只有进账）。');
    }
  }
  const stamp: string = freshSuffix(Number(b.at));
  if (stamp.length > 0) {
    lines.push(stamp);
  }
  return lines.join('\n');
}

// ────────────────────────── 更新日志 ──────────────────────────

function answerChangelog(): string {
  const all: ChangelogItem[] = CHANGELOG_ALL;
  if (all.length === 0) {
    return '暂时读不到更新日志。';
  }
  const cur: ChangelogItem = all[0];
  const lines: string[] = [`当前版本 ${cur.version}（${cur.date}）：`];
  const n: number = Math.min(cur.items.length, 3);
  for (let i: number = 0; i < n; i++) {
    lines.push(`· ${cur.items[i]}`);
  }
  if (cur.items.length > n) {
    lines.push(`还有 ${cur.items.length - n} 条，完整清单在「我的」→「关于应用」→「更新日志」。`);
  }
  return lines.join('\n');
}

// ────────────────────────── 知识库（南医大 / 南依助手常识） ──────────────────────────

/**
 * 一条知识成文：段头 `▍标题` + 正文。
 *
 * ⚠ 正文**不加工、不改写**：里面是反复核对过的精确信息（域名、备案号、绩点口径），
 *   任何"润色"都可能把 `authserver.njmu.edu.cn` 这类写错。排版层只加段头。
 */
function kbRender(hit: KbEntry): string {
  return `▍${hit.title}\n${hit.body}`;
}

/**
 * 知识库问答。
 *
 * @param text 已归一化（且已纠错）的句子
 * @param cat  限定分类；空串＝两类都找（用户问「你都知道些什么」时用）
 */
function answerKB(text: string, cat: string): string {
  const hit: KbEntry | null = kbFind(text, 2);
  if (hit !== null) {
    return kbRender(hit);
  }
  // 没命中具体条目，但确实在问「你知道什么」⇒ 列提纲，别答"没听懂"
  const asksOutline: boolean = text.indexOf('知道') >= 0 || text.indexOf('能回答') >= 0
    || text.indexOf('能查') >= 0 || text.indexOf('知识库') >= 0 || text.indexOf('会什么') >= 0;
  if (asksOutline) {
    return kbOutline(cat);
  }
  // 落到这里说明意图判定命中了「学校/应用」类关键词，但知识库里没有这一条：
  // 给分类提纲 + 明确说不知道，比假装懂强
  return `这个我这儿没有确切说法，不瞎猜。\n我能确定回答的：\n${kbOutline(cat)}`;
}

/**
 * 知识库"抢答"：句子里出现**数据类永远答不了的动作**时，先走知识库。
 *
 * 为什么需要这道闸（两个真机级别的答非所问）：
 *   · 「一卡通怎么充值」→ 意图判成 ecard，回了余额和最近消费。
 *     用户要充值，应用根本没有支付能力 —— 答余额完全是答非所问。
 *   · 「成绩单在哪打印」→ 意图判成 score，回了 48 门成绩清单。
 *     用户要打印成绩单（tydy 平台，带专业排名），根本不在教务里。
 *
 * 判据是**动作词**而不是主题词：「充值」「圈存」「打印」「盖章」这些动作，
 * 应用一个都做不到，无论前面挂的是什么主题（一卡通/成绩/学籍）都该指向说明。
 * 反过来「余额」「成绩」这类主题词不放进来 —— 它们是数据类的主场。
 *
 * 返回非空即"已答复"，调用方直接 return。
 */
function kbPreempt(text: string): string | null {
  const actions: string[] = [
    // 钱：应用没有任何支付能力
    '充值', '圈存', '缴费', '转账', '交费',
    // 纸质材料：应用不能生成也不能盖章
    '打印', '盖章', '开证明', '开成绩单',
    // ⚠ 「成绩单」只作为**动作**出现时才抢答：原文是「成绩单在哪打印」。
    //   裸放「成绩单」会把「成绩单什么时候出」「成绩单有几门」也抢走 ——
    //   那两句问的是进度和数据，属于 score 的主场，答「去 tydy 打印」是答非所问。
    '成绩单在哪', '成绩单怎么打', '成绩单打印'
  ];
  let hitAction: boolean = false;
  for (let i: number = 0; i < actions.length; i++) {
    if (text.indexOf(actions[i]) >= 0) {
      hitAction = true;
      break;
    }
  }
  if (!hitAction) {
    return null;
  }
  // 只认 ≥2 字的条目（这一层不做长词限制：能命中动作词就说明用户真在问那件事）
  const hit: KbEntry | null = kbFind(text, 2);
  if (hit === null) {
    return null;
  }
  return kbRender(hit);
}

// ────────────────────────── 入口 ──────────────────────────

export class AgentQuery {
  /**
   * 本轮最终采用的意图（`answer` 收尾时交给 `AgentMemo` 落盘）。
   * 承接判断要读它 —— 上一句是「课表」才可能把「那明天呢」接成课表。
   */
  private static lastIntent: string = '';

  /**
   * 本轮会话 id。
   *
   * ⚠ 不在 `dispatch` 的形参里：闸门 `verify_agent_query.py` 用正则
   *   `private static dispatch\(text: string\)` 定位函数体做分流顺序断言，
   *   改签名会让它整段失效（.py 校验的是源码先后位置，不是仿真结果）。
   *   所以用静态字段从 `answer` 带进来，`dispatch` 保持单参。
   */
  private static ctx: string = '';

  /** 正在跑「承接改写」的第二趟：防止改写句再次被判 unknown 时来回递归 */
  private static following: boolean = false;

  /**
   * 主入口：一句话 → 一段回答。永不抛异常（协议层拿到异常会直接判任务失败）。
   *
   * @param input 用户原话
   * @param contextId 会话 id（`RequestContext.getContextId()`）；空串 = 不支持承接
   */
  static answer(input: string, contextId: string = ''): string {
    let text: string = '';
    AgentQuery.ctx = contextId === undefined || contextId === null ? '' : contextId;
    // 每轮清空自检事实：上一轮登记过什么，绝不能漏到这一轮（会误判「数据陈旧」）
    AgentVerify.reset();
    try {
      const raw: string = input === undefined || input === null ? '' : input;
      text = normalize(raw);
      const out: string = AgentQuery.dispatch(text);
      // 记语境：下一句「那明天呢」要知道上一句在说哪件事。
      // ⚠ 放在 dispatch 之后：此时 lastIntent 已经是**最终**采用的那个（含承接改写后的）。
      remember(AgentQuery.ctx, AgentQuery.lastIntent);
      // 自检放在最后：此时答复已成形，登记的也是最终那一趟的事实（承接改写会覆盖）
      return AgentVerify.audit(out).text;
    } catch (e) {
      return '查询时出错了。打开南依助手确认数据正常，再问我。';
    }
  }

  /**
   * 本轮自检命中的规则码（`INTERNAL_LEAK` / `STALE_DATA` / `EMPTY_FABRICATED`）。
   * 扩展层拿它写埋点 —— 幻觉率就是拿这个统计的，不额外做一套。
   */
  static verifyCodes(): string {
    return AgentVerify.codes();
  }

  private static dispatch(text: string): string {
    const now: Date = new Date();

    // 空输入 = 小艺的 PerceptionSuggest（用户还没说话）⇒ 给能力清单
    if (text.length === 0) {
      return capabilityText();
    }

    const m: IntentMatch = detect(text);
    AgentQuery.lastIntent = m.id;

    // ── 承接上一句 ──
    // 只有「规则表判不出东西」的半句追问才改写（「那明天呢」「换成下周」「还有呢」）。
    // ⚠ 不能对所有句子都改写：「那成绩呢」是完整的换话题，改写成「明天有什么课」就是答错。
    //   所以门槛放在 `unknown / 弱意图` 上 —— 这两类本来就是"没听懂"，猜一猜只会更好。
    if (!AgentQuery.following && (m.id === INTENT_UNKNOWN || isWeak(m))) {
      const rewritten: string = followUpOf(text, recall(AgentQuery.ctx));
      if (rewritten.length > 0) {
        AgentQuery.following = true;
        try {
          // 改写句一定能被判出意图；万一不行，第二趟会被 following 挡住，自然落兜底
          return AgentQuery.dispatch(normalize(rewritten));
        } finally {
          AgentQuery.following = false;
        }
      }
    }
    // 课名缩写只扩展给成绩分支用；其余分支拿到原始句（避免「英语」把导航词带偏）
    const expanded: string = expandAbbr(text);

    // ── 知识库抢答：「充值 / 打印成绩单」这类动作应用做不到，别拿主题数据硬答 ──
    // 必须放在所有数据分支之前：一旦 ecard/score 先分流，用户就听不到"要去哪办"了。
    const pre: string | null = kbPreempt(text);
    if (pre !== null) {
      return pre;
    }

    // ── 展示形式：端 A2A 只能回纯文字 ──
    // 「表格卡片形式展示」这类要求以前会落到兜底，被回一屏能力清单（真机日志 2026-11-28）。
    // 做不到的事要直说 + 给出可行的替代，而不是装作没听见。
    if (asksRichFormat(text)) {
      return RICH_FORMAT_REPLY;
    }

    // ── 身份类 ──
    if (m.id === INTENT_HELP) {
      return capabilityText();
    }
    if (m.id === INTENT_GREETING) {
      return '我是南依助手。想查课表、成绩、绩点、考试、空教室还是校园卡余额？问一句就行。';
    }
    if (m.id === INTENT_THANKS) {
      // 语音场景里「谢谢」极常见，回一句短的就行；不趁机再列一遍能力清单
      return '不客气。想接着看别的，直接问一句。';
    }
    if (m.id === INTENT_CHANGELOG) {
      return answerChangelog();
    }
    if (m.id === INTENT_UNSUPPORTED) {
      const u: UnsupportedItem | null = unsupportedOf(text);
      if (u !== null) {
        return u.why;
      }
      return '这个功能应用里没有。我可以帮你查课表、成绩、考试、空教室和校园卡余额。';
    }

    // ── 南医大常识 / 南依助手自身：答案在 AgentKB，不需要读缓存 ──
    // 放在数据类之前不会抢答：这两条的权重只有 6~7，只要句子里有「成绩 / 课表 / 考试」
    // 这类实体，`detect` 已经判给数据类了，根本走不到这里。
    if (m.id === INTENT_SCHOOL) {
      return answerKB(text, KB_CAT_SCHOOL);
    }
    if (m.id === INTENT_APP_INFO) {
      return answerKB(text, KB_CAT_APP);
    }

    // ── 校历 / 下节课：必须早于课表（都含「课」字，且只有一个正确答案） ──
    if (m.id === INTENT_CLOCK) {
      return answerClock(text, now);
    }
    if (m.id === INTENT_CALENDAR) {
      return answerCalendar(text, snapshot(now), now);
    }
    if (m.id === INTENT_NEXT_CLASS) {
      return answerNextClass(snapshot(now), now);
    }

    // ── 设置排查：用户描述的是症状，不是功能名 ──
    if (m.id === INTENT_SETTINGS) {
      const snap: TermSnapshot = snapshot(now);
      const d: DiagResult = diagnose(text, snap.term.id);
      if (d.title.length > 0) {
        return `${d.title}\n${d.fix}`;
      }
      // 症状没识别出来，退回功能位置（至少给一条可走的路）
      const spot: FeatureSpot | null = spotOf(text);
      if (spot !== null) {
        return spot.where;
      }
    }

    // ── 个人信息 ──
    if (m.id === INTENT_PROFILE) {
      return answerProfile();
    }

    // ── 四六级 / 计算机 ──
    if (m.id === INTENT_LEVEL_EXAM) {
      return answerLevelExam(text);
    }

    // ── 培养方案 ──
    if (m.id === INTENT_PLAN) {
      return answerPlan();
    }

    // ── 数据类 ──
    if (m.id === INTENT_EXAM) {
      return answerExam(text, now);
    }
    if (m.id === INTENT_EMPTY_ROOM) {
      return answerEmptyRoom();
    }
    if (m.id === INTENT_ECARD) {
      return answerEcard();
    }
    if (m.id === INTENT_ACADEMIC) {
      // ⚠ 「排名」必须单独出口：真机日志里用户只问「排名」，却收到一整份学业总览
      //   （绩点/学分/通过率/加权平均），末尾才附一句「排名教务不提供」。
      //   他要的是「有没有、在哪查」这一个答案，不是四行无关数字。
      //   ⚠ 不能整句含「排名」就抢：`answerAcademic` 自己的注脚里就有「排名」，
      //     而「专业排名多少」这类**确实要数字**的问法必须仍走总览（真有 rank 时会给）。
      if (asksRankOnly(text)) {
        return answerRankOnly();
      }
      return answerAcademic();
    }
    if (m.id === INTENT_SCORE) {
      // ⚠ 成绩只读一次：老版本这里读一次、`matchCourse` 兜底再读一次，一次提问 4 次 loadJSON
      const list: ScoreItem[] = AgentCache.scores();
      return answerScore(expanded, list);
    }
    // ⚠ 空档查询排在课表之前：两者都命中「课」，但答案完全不同
    //   （「下周哪天有半天没课」要的是空档结论，不是把整周课表念一遍）
    if (m.id === INTENT_FREE_HALF) {
      return answerFreeHalf(text, snapshot(now), now);
    }
    if (m.id === INTENT_TIMETABLE) {
      return answerTimetable(text, snapshot(now), now);
    }
    if (m.id === INTENT_NAV) {
      const spot: FeatureSpot | null = spotOf(text);
      if (spot !== null) {
        return spot.where;
      }
      return '这个功能我记不清在哪一页了。可以告诉我功能名，或者去「我的」页往下滑看看。';
    }

    // ── 弱意图 + 只有时间词 ⇒ 按课表理解（「今天」「下周三」这种半句话） ──
    if (isWeak(m) || m.id === INTENT_UNKNOWN) {
      const snap: TermSnapshot = snapshot(now);
      // 「生理学在哪上」这种既不命中 timetable 关键词、也不带时间词的问法：
      // 必须在查成绩之前拦下 —— 否则 matchCourse 会命中同名课，回一个分数，答非所问。
      const courseList: CourseItem[] | null = AgentCache.courses(snap.term);
      if (courseList !== null && courseList.length > 0) {
        const sched: string | null = tryCourseSchedule(
          text, courseList, AgentCache.sectionTimes(), snap, now, expanded);
        if (sched !== null) {
          return sched;
        }
      }
      const target: DayTarget = parseDayTarget(text, now);
      if (target.matched) {
        return answerTimetable(text, snap, now);
      }
      // 兜底：可能是直接甩了一个课名（「高等数学」）
      const list: ScoreItem[] = AgentCache.scores();
      const hit: ScoreItem | null = matchCourse(expanded, list);
      if (hit !== null) {
        return describeScore(hit);
      }

      // ⚠ 知识库兜底（`minKeyLen = 3`）：意图层与知识库层各有一份关键词表，
      //   历史实现要求两边都写对才能答 —— 用户问「学校有哪些学院」，意图层没这个词
      //   就落到兜底，而 `AgentKB.sce-college` 里明明写着答案。
      //   这里用**只认长词**（≥3 字）的查找兜住它：长词几乎不可能误伤数据类问题
      //   （「校区」「校训」「学院设置」都不会出现在「明天有什么课」里），
      //   所以放在数据类的所有尝试**之后**是安全的。
      //   而 2 字的短词（「备份」「收费」）故意留给意图层 —— 这些正是容易抢答的词。
      const kbHit: KbEntry | null = kbFind(text, 3);
      if (kbHit !== null) {
        return kbRender(kbHit);
      }
    }

    return fallbackText(text, now);
  }
}

/**
 * 用户是不是在要求「换个展示形式」（表格 / 卡片 / 图文 / 排版）。
 *
 * ⚠ 必须排除「桌面卡片 / 服务卡片 / 小组件 / 锁屏」：那些是在问应用功能（归 appinfo），
 *   不排除的话「桌面卡片不显示怎么弄」会被答成"我只会回文字"。
 */
function asksRichFormat(text: string): boolean {
  const cardish: boolean = text.indexOf('卡片') >= 0
    && text.indexOf('桌面') < 0 && text.indexOf('服务卡片') < 0
    && text.indexOf('小组件') < 0 && text.indexOf('锁屏') < 0;
  const tablish: boolean = text.indexOf('表格') >= 0 || text.indexOf('图文') >= 0
    || text.indexOf('排版') >= 0;
  if (!cardish && !tablish) {
    return false;
  }
  return text.indexOf('展示') >= 0 || text.indexOf('显示') >= 0 || text.indexOf('形式') >= 0
    || text.indexOf('格式') >= 0 || text.indexOf('弄成') >= 0 || text.indexOf('做成') >= 0;
}

/**
 * 「要表格/卡片」的固定回答。
 *
 * 端 A2A 的 artifact 只支持 `text/plain`（见 NjmuAgentExtAbility 里 Part 的 mediaType），
 * 我们不能凭空画出表格 —— 硬装作能做到，用户只会觉得"它没反应"。所以直说限制 + 给替代路径。
 */
const RICH_FORMAT_REPLY: string = '我这边只能回纯文字，画不了表格卡片。\n'
  + '要表格样式看应用里的「课程表」「成绩查询」页；只要结论就问得具体点，'
  + '比如「下周哪天有半天没课」「这周还剩几节」。';

/**
 * 猜不出意图时的兜底。
 *
 * 一律回 HELP_TEXT 的老问题：用户问「今天啥课」这种只差一个字的问题，
 * 也会被甩一份长长的能力清单 —— 真机日志里连着三次，体验极差。
 * 现在改成：能猜到方向就给一条**可照抄的句子**，猜不到才列全表。
 */
function fallbackText(text: string, now: Date): string {
  if (text.length === 0) {
    return capabilityText();
  }
  const snap: TermSnapshot = snapshot(now);
  const week: number = snap.week;
  const todayCount: number = AgentQuery_count(now, snap);
  // 有课的日子，把「今天几节课」直接当答案给出来 —— 这几乎总是用户想问的
  if (week >= 1 && week <= snap.term.totalWeeks && todayCount > 0) {
    return `没太听懂你问什么。今天有 ${todayCount} 节课，要听具体安排就说「今天有什么课」。`;
  }
  if (text.indexOf('课') >= 0 || text.indexOf('节') >= 0 || text.indexOf('上') >= 0) {
    return askBack('今天有什么课');
  }
  if (text.indexOf('分') >= 0 || text.indexOf('绩') >= 0 || text.indexOf('考') >= 0 || text.indexOf('学') >= 0) {
    return askBack('我成绩怎么样');
  }
  return capabilityText();
}

/** 今天有几节课（兜底文案用；读不到就当 0，不抛错） */
function AgentQuery_count(now: Date, snap: TermSnapshot): number {
  try {
    const list: CourseItem[] | null = AgentCache.courses(snap.term);
    if (list === null || snap.week < 1) {
      return 0;
    }
    return coursesOn(list, DateUtil.weekdayOf(now), snap.week).length;
  } catch (e) {
    return 0;
  }
}