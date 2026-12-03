/**
 * 卡片数据装配（FormDataBuilder）
 *
 * 从 EntryFormAbility 抽出来的纯数据逻辑：两个进程都能 import
 * （不 import @kit.FormKit、不 import AppState，因此在 UIAbility 进程里也能安全调用）。
 *
 * 数据来源全部是本地缓存（DataStore），卡片不发网络请求。
 * 学期基线统一走 TermBase（自定义 > 校历 > 映射表 > 规则），修掉「卡片周次与课表错开」。
 */
import { DataStore } from '../common/DataStore';
import { ExamOverlay } from '../common/ExamOverlay';
import { DateUtil } from '../common/DateUtil';
import { TermBase } from '../common/TermBase';
import { CourseOverlay } from '../common/CourseOverlay';
import { SectionUtil } from '../common/SectionUtil';
import { NextClass, NextClassInfo, NC_NONE } from '../common/NextClass';
import { I18n } from '../common/I18n';
import { AcademicReport, CourseItem, ExamItem, TermInfo } from '../model/Models';
import { FormBuildOptions, FormPayload, TERM_IN, TERM_BEFORE, TERM_AFTER, rowsOf } from './FormModel';
import { applyLabels, weekLabelOf, dateLabelOf, refreshLabelOf, examDaysLabelOf, nextClassLabelOf,
  scoreTermLabelOf } from './FormText';
// 色值工具（纯函数，无 @kit 依赖）—— 两个进程都能安全 import
import { normHex } from '../widgets/CardKit';

/**
 * 单日下发的最大课程条数。
 * 卡片翻页需要的总条数也按它算（超出的课即使翻了页也取不到，屏数按实际可用条数算才不会翻到空白页）。
 */
const DAY_MAX_ITEMS: number = 10;

/**
 * 各卡片真正消费的数据块（按 widgets/pages/*.ets 里的 @LocalStorageProp 核对过）。
 * 一张卡只装配它订阅的那一块：点击箭头 → updateForm 是同步链路上最耗时的一环，
 * 少解析两三个大 JSON 就能把「点一下要愣一下」变成「点了就走」。
 *
 * ⚠⚠ 这三组名单是**白名单**，漏一张卡的后果不是"少点数据"，而是**整张卡全空**：
 *   三组都不命中 ⇒ need* 全 false ⇒ 课表/考试/成绩一个字段都不填，
 *   卡片页读到的全是默认值（0 条课、`weeklyEmpty=true`），用户看到的就是"卡片不显示"。
 *   2.10.44 就是这么炸的：拆卡新增的 6 张 `*_solid_*` 与 2 张 `*_lock_*` 全部漏在名单外。
 *   以后新增卡片**必须同步这里**，闸门 `tools/oneoff/verify_card_payload.py` 会拿
 *   form_config.json 反查覆盖情况，漏了直接失败。
 */
const COURSE_CARDS: string[] = [
  // 透明 2x2 / 2x4 / 4x4
  'class_preview_2x2', 'today_schedule_2x2', 'weekly_grid_4x4', 'next_class_2x2',
  // 不透明变体（同一套 .ets，只靠 name 区分 solid）
  'class_preview_solid_2x2', 'today_schedule_solid_2x2', 'weekly_grid_solid_4x4',
  'next_class_solid_2x2',
  // 锁屏卡（1x1 / 1x2）：订阅 nextClass* 那一组，属课程块
  'next_class_lock_1x1', 'next_class_lock_1x2'
];
const EXAM_CARDS: string[] = ['exam_countdown_2x2', 'exam_countdown_solid_2x2'];
const SCORE_CARDS: string[] = ['score_overview_2x2', 'score_solid_2x2'];

/** 一天的课程（并行数组，按下节次排序） */
class DayRow {
  names: string[] = [];
  times: string[] = [];
  rooms: string[] = [];
  colors: number[] = [];
  starts: number[] = [];
  /** 开始/结束的当日分钟数：卡片侧据此高亮「正在上」的课并画进度条（-1 = 未知） */
  sms: number[] = [];
  ems: number[] = [];

  empty(): boolean {
    return this.names.length === 0;
  }
}

/** 下次有课日的查找结果（找不到时 date 为 null） */
class NextDayResult {
  row: DayRow = new DayRow();
  date: Date | null = null;
}

/** 课程名 djb2 hash → 0-7（与课表配色一致；无 colorIndex 时兜底） */
function hashColor(name: string): number {
  const key: string = (name ?? '').trim();
  if (key.length === 0) {
    return 0;
  }
  let hash: number = 5381;
  for (let i: number = 0; i < key.length; i++) {
    hash = ((hash << 5) + hash + key.charCodeAt(i)) & 0x7FFFFFFF;
  }
  return hash % 8;
}

/** 课程颜色索引：优先用课表算好的 colorIndex，非法值回退 hash */
function colorOf(c: CourseItem): number {
  const v: number = c.colorIndex;
  if (v >= 0 && v <= 7) {
    return Math.floor(v);
  }
  return hashColor(c.name);
}

/**
 * 某天（weekday + 周次）的课程。周次越界（学期外）一律返回空：
 * 卡片此时走空态，不显示「没开学却今天有课」。
 */
function coursesOf(list: CourseItem[], weekday: number, week: number): DayRow {
  const out: DayRow = new DayRow();
  if (week < 1) {
    return out;
  }
  for (let i: number = 0; i < list.length; i++) {
    const c: CourseItem = list[i];
    if (c.noSchedule || c.weekday !== weekday || c.weeks.indexOf(week) < 0) {
      continue;
    }
    out.names.push(c.name);
    out.starts.push(c.startSection);
    out.times.push(SectionUtil.rangeTextCurrent(c.startSection, c.endSection));
    out.rooms.push(c.location);
    out.colors.push(colorOf(c));
    out.sms.push(SectionUtil.startMinCurrent(c.startSection));
    out.ems.push(SectionUtil.endMinCurrent(c.endSection));
  }
  if (out.names.length <= 1) {
    return out;
  }
  // 按起始节次排序（同步移动其它并行数组）
  const idx: number[] = out.starts.map((_: number, i: number) => i).sort((a: number, b: number) => out.starts[a] - out.starts[b]);
  const sorted: DayRow = new DayRow();
  for (let i: number = 0; i < idx.length; i++) {
    const k: number = idx[i];
    sorted.names.push(out.names[k]);
    sorted.starts.push(out.starts[k]);
    sorted.times.push(out.times[k]);
    sorted.rooms.push(out.rooms[k]);
    sorted.colors.push(out.colors[k]);
    sorted.sms.push(out.sms[k]);
    sorted.ems.push(out.ems[k]);
  }
  return sorted;
}

/** "HH:MM" → 当日分钟数；非法返回 -1（卡片侧用它自行重算倒计时） */
function minutesOfText(t: string): number {
  const p: string[] = t.split(':');
  if (p.length < 2) {
    return -1;
  }
  const h: number = Number.parseInt(p[0], 10);
  const m: number = Number.parseInt(p[1], 10);
  if (isNaN(h) || isNaN(m)) {
    return -1;
  }
  return h * 60 + m;
}

/** 转义 JSON 字符串里的引号与反斜杠 */
function esc(s: string): string {
  return s.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
}

/** 一天 → [{"n","t","r","c","s"}, ...]（最多 max 条） */
function buildDayJson(day: DayRow, max: number): string {
  const parts: string[] = [];
  const n: number = Math.min(day.names.length, max);
  for (let i: number = 0; i < n; i++) {
    // sm/em：当日分钟数，卡片侧据此判断「正在上」并画剩余进度（-1 表示未知，卡片会跳过）
    parts.push(`{"n":"${esc(day.names[i])}","t":"${esc(day.times[i])}",` +
      `"r":"${esc(day.rooms[i])}","c":${day.colors[i]},"s":${day.starts[i]},` +
      `"sm":${day.sms[i]},"em":${day.ems[i]}}`);
  }
  return `[${parts.join(',')}]`;
}

/** 7 天 → {"w":8,"days":[[...]×7]}（每天最多 maxPerDay 条） */
function buildWeekJson(days: DayRow[], week: number, maxPerDay: number): string {
  const dayStrs: string[] = [];
  for (let d: number = 0; d < days.length; d++) {
    dayStrs.push(buildDayJson(days[d], maxPerDay));
  }
  return `{"w":${week},"days":[${dayStrs.join(',')}]}`;
}

/** 从某个偏移开始找「下一次有课」的日期（默认跳过今天与明天） */
function findNextDay(list: CourseItem[], term: TermInfo, now: Date, skipDays: number, horizon: number): NextDayResult {
  const res: NextDayResult = new NextDayResult();
  const base: Date = DateUtil.startOfDay(now);
  for (let d: number = skipDays; d < skipDays + horizon; d++) {
    const day: Date = DateUtil.addDays(base, d);
    const week: number = DateUtil.weekOfTerm(term, day);
    if (week < 1 || week > term.totalWeeks) {
      continue;
    }
    const row: DayRow = coursesOf(list, DateUtil.weekdayOf(day), week);
    if (!row.empty()) {
      res.row = row;
      res.date = day;
      return res;
    }
  }
  return res;
}

/**
 * 课表类数据：今日 / 明日 / 下次有课日 / 本周课表 / 下一节课 + 课程预告卡的翻屏位置。
 *
 * 只有 4 张课程相关卡片消费它（见文件头 COURSE_CARDS）。抽成函数是为了让
 * 「点一下卡片箭头」只装配本卡需要的部分 —— 这段里有 116 条课表反序列化、
 * 7 天格子、14 天找下次有课日、7 天找下一节课，全是白算。
 */
function fillCourses(p: FormPayload, term: TermInfo, week: number, inTerm: boolean,
  now: Date, o: FormBuildOptions): void {
  // ── 课程（学期外不填，卡片走空态） ──
  let list: CourseItem[] = [];
  try {
    const raw: string = DataStore.get(DataStore.KEY_COURSES);
    if (raw.length > 0) {
      list = JSON.parse(raw) as CourseItem[];
    }
  } catch (e) {
    list = [];
  }
  // 卡片进程是独立进程，拿不到 JwApi，只能自己应用覆盖层。
  // 这里是 FormDataBuilder 唯一绕过 JwApi 的课表读取点，漏了就会「课表改了卡片没改」。
  list = CourseOverlay.apply(list, term.id);

  if (inTerm && list.length > 0) {
    const todayW: number = DateUtil.weekdayOf(now);
    const tomorrow: Date = DateUtil.addDays(now, 1);
    const tomorrowWeek: number = DateUtil.weekOfTerm(term, tomorrow);
    const tomorrowRow: DayRow = coursesOf(list, DateUtil.weekdayOf(tomorrow), tomorrowWeek);

    const todayRow: DayRow = coursesOf(list, todayW, week);
    p.todayJson = buildDayJson(todayRow, DAY_MAX_ITEMS);
    p.tomorrowJson = buildDayJson(tomorrowRow, DAY_MAX_ITEMS);
    p.todayCount = todayRow.names.length;
    p.tomorrowCount = tomorrowRow.names.length;

    // 下次有课日（跳过今天与明天）
    const nd: NextDayResult = findNextDay(list, term, now, 2, 14);
    if (nd.date !== null) {
      p.nextDayJson = buildDayJson(nd.row, DAY_MAX_ITEMS);
      p.nextDayCount = nd.row.names.length;
      p.nextDayLabel = dateLabelOf(nd.date);
    }

    // 本周课表（4*4 周视图消费）
    const weekDays: DayRow[] = [];
    let weekEmpty: boolean = true;
    for (let d: number = 1; d <= 7; d++) {
      const row: DayRow = coursesOf(list, d, week);
      if (!row.empty()) {
        weekEmpty = false;
      }
      weekDays.push(row);
    }
    p.weeklyJson = buildWeekJson(weekDays, week, 4);
    p.weeklyEmpty = weekEmpty;

    // 下一节课
    const nc: NextClassInfo = NextClass.find(list, term, now, 7);
    p.nextClassState = nc.state;
    p.nextClassLabel = nextClassLabelOf(nc.state, nc.minutes, nc.dayOffset, nc.startText);
    if (nc.state !== NC_NONE) {
      // sm/em 为当日分钟数：卡片侧按"当前时间"重算「还有 N 分钟」，
      // 两次系统刷新之间也不会显示过期的分钟数
      p.nextClassJson = `{"n":"${esc(nc.name)}","r":"${esc(nc.room)}","s":"${esc(nc.startText)}",` +
        `"e":"${esc(nc.endText)}","m":${nc.minutes},"d":${nc.dayOffset},` +
        `"sm":${minutesOfText(nc.startText)},"em":${minutesOfText(nc.endText)}}`;
    }
  } else {
    // 空态也要给下一节课一个明确的 none，避免卡片显示旧数据
    p.nextClassState = NC_NONE;
    p.nextClassLabel = nextClassLabelOf(NC_NONE, -1, -1, '');
    p.weeklyEmpty = true;
  }
  p.hasCourses = p.todayCount > 0 || p.tomorrowCount > 0 || p.nextDayCount > 0;

  // ── 课程预告卡的「第几屏」──
  // 一天课多于一屏（2*2 两条 / 2*4 六条）时，之前直接 slice(0, rows) 把后面的课丢掉了，
  // 用户看不到第 7 节课。现在按当前日期档的条数算出屏数，把注册表里的 page 夹回合法范围下发给卡片。
  {
    const perPage: number = rowsOf(o.size);
    let curCount: number = p.todayCount;
    // 注意：这里读 o.view 而不是 p.view。view 是**多张卡共用的字段**——
    // 课程预告卡是「今天/明天/下次有课日」三档，考试卡是「第几场」（可到 20），
    // 所以在 buildFormData 里对 view 做全局取模会直接把考试卡翻场砍到前 3 场。
    // 取模只能发生在各自的消费者内部（课程卡在 ClassPreviewCard.v()，考试卡在 examIndex 计算处）。
    if (o.view === 1) {
      curCount = p.tomorrowCount;
    } else if (o.view === 2) {
      curCount = p.nextDayCount;
    }
    // buildDayJson 每天最多下发 10 条，超出部分本来就到不了卡片，屏数按实际条数算
    curCount = Math.min(curCount, DAY_MAX_ITEMS);
    const pageCount: number = perPage > 0 ? Math.max(1, Math.ceil(curCount / perPage)) : 1;
    const rawPage: number = Math.floor(o.page === undefined ? 0 : o.page);
    p.page = ((rawPage % pageCount) + pageCount) % pageCount;
    p.pageCount = pageCount;
  }
}

/**
 * 考试倒计时：待考列表（按日期升序，用户在应用里选中的那场排最前）+ 当前显示第几场。
 * view 由调用方传（Ability 侧来自注册表，App 侧来自 FormRecord），本函数不读 FormBuildOptions。
 */
function fillExams(p: FormPayload, now: Date, view: number): void {
  // ── 考试：待考列表 + 当前显示的那一场 ──
  // 设计：先算出「还没考的」全部场次（升序），用户在应用里显式选中的那场排到最前，
  // 当前显示第几场由卡片自己的 view 决定（左右滑动/箭头 → Ability 改 view）。
  // 这样「2*4 列出多场」「2*2 翻页看某一场」共用同一份数据，不用两套逻辑。
  try {
    const rawEx: string = DataStore.get(DataStore.KEY_EXAMS);
    if (rawEx.length > 0) {
      // 叠加用户覆盖层：桌面卡片的倒计时必须跟页面里看到的一致，
      // 否则「在 App 里删掉的考试还在卡片上倒数」
      const all: ExamItem[] = ExamOverlay.applyActive(JSON.parse(rawEx) as ExamItem[]);
      const upcoming: ExamItem[] = [];
      for (let i: number = 0; i < all.length; i++) {
        const d: number = DateUtil.diffDays(now, DateUtil.parse(all[i].date));
        if (d >= 0) {
          upcoming.push(all[i]);
        }
      }
      upcoming.sort((a: ExamItem, b: ExamItem) => DateUtil.parse(a.date).getTime() - DateUtil.parse(b.date).getTime());
      // 用户显式选中的那场排最前：它是「我要盯的那一场」，view=0 即指向它
      const pickedId: string = DataStore.getPickedExamId();
      if (pickedId.length > 0) {
        for (let i: number = 0; i < upcoming.length; i++) {
          if (upcoming[i].id === pickedId) {
            const one: ExamItem = upcoming[i];
            upcoming.splice(i, 1);
            upcoming.unshift(one);
            break;
          }
        }
      }
      // 上限 20 场：够用且 payload 不会被撑大（卡片的 examJson 与 examCount 必须等长，
      // 否则 view 取模后可能指到不存在的下标 → 卡片空白）
      const count: number = Math.min(upcoming.length, 20);
      p.examCount = count;
      if (count > 0) {
        // 一律按 view 取模 —— 不要再对「刚选过考试」做特判。
        // 旧写法是 `pickedFound ? 0 : view % count`，只要 pickedExamId 非空（用户选中过某一场，
        // 且该场还在待考列表里），examIndex 就被永久钉成 0：卡片点了 ‹ › 后 Ability 确实把 view
        // 改了、payload 也推了，但这里又把下标强制读回 0 —— 表现就是「点切换没反应」。
        // 选中那场已经在上面 unshift 到列表最前，view=0 天然指向它，
        // 「选完立刻看到它」由 ExamPage 侧把卡片 view 归零来保证，不靠这里开洞。
        const idx: number = ((Math.floor(view) % count) + count) % count;
        p.examIndex = idx;
        const parts: string[] = [];
        for (let i: number = 0; i < count; i++) {
          const e: ExamItem = upcoming[i];
          const d: number = DateUtil.diffDays(now, DateUtil.parse(e.date));
          parts.push(`{"n":"${esc(e.courseName)}","d":${d},"dl":"${esc(examDaysLabelOf(d))}",` +
            `"dt":"${esc(e.date)}","tt":"${esc(e.timeRange)}","l":"${esc(e.location)}"}`);
        }
        p.examJson = `[${parts.join(',')}]`;
        const chosen: ExamItem = upcoming[idx];
        const days: number = DateUtil.diffDays(now, DateUtil.parse(chosen.date));
        p.hasExam = true;
        p.examName = chosen.courseName;
        p.examTime = chosen.timeRange.length > 0 ? `${chosen.date} ${chosen.timeRange}` : chosen.date;
        p.examLocation = chosen.location;
        p.examDays = days;
        p.examDaysLabel = examDaysLabelOf(days);
      }
    }
  } catch (e) {
    // 考试缓存损坏 → 走示例态
  }
  if (!p.hasExam) {
    p.isDemoExam = true;
    p.examName = '';
    p.examTime = '';
    p.examLocation = '';
    p.examDays = 25;
    p.examDaysLabel = examDaysLabelOf(25);
  }
}

/** 学业成绩（只读本地缓存，不发请求） */
function fillScore(p: FormPayload): void {
  // ── 学业成绩（读本地缓存，无需联网） ──
  try {
    const rawAc: string = DataStore.loadJSON(DataStore.KEY_ACADEMIC);
    if (rawAc.length > 0) {
      const rep: AcademicReport = JSON.parse(rawAc) as AcademicReport;
      if (rep.gpa > 0) {
        p.hasScore = true;
        p.scoreGpa = `${Math.round(rep.gpa * 100) / 100}`;
        p.scoreRank = rep.rank > 0 && rep.classSize > 0 ? `${rep.rank}/${rep.classSize}` : '--';
        p.scoreCredit = rep.totalEarned > 0 ? `${rep.totalEarned}` : '--';
        p.scoreTerm = scoreTermLabelOf(rep.totalEarned, rep.totalRequired);
        p.scorePercent = rep.totalRequired > 0
          ? Math.max(0, Math.min(100, Math.round(rep.totalEarned / rep.totalRequired * 100)))
          : 0;
      }
    }
  } catch (e) {
    // 成绩缓存损坏 → 卡片显示暂无数据
  }
}

/** 装配卡片数据 */
export function buildFormData(o: FormBuildOptions): FormPayload {
  const p: FormPayload = new FormPayload();
  const now: Date = o.now === undefined ? new Date() : o.now;
  p.formSize = o.size;
  p.isDark = o.isDark;
  p.view = o.view;
  // 反色只透传：Ability 没拿到就留空串，卡片页据此退回不透明卡底
  p.textColor = o.textColor === undefined ? '' : o.textColor;
  // 外观同样只透传：脏值（非法色串）在这里就清掉，别让它进到卡片的 backgroundColor
  p.cardBg = normHex(o.cardBg === undefined ? '' : o.cardBg);
  p.solid = o.solid === true;
  p.refreshLabel = refreshLabelOf(now);
  p.dateLabel = dateLabelOf(now);
  p.todayWeekday = DateUtil.weekdayOf(now);

  // ── 学期基线 ──
  const term: TermInfo = TermBase.currentTerm(now);
  const week: number = DateUtil.weekOfTerm(term, now);
  const inTerm: boolean = week >= 1 && week <= term.totalWeeks;
  let status: string = TERM_IN;
  let daysToStart: number = 0;
  if (week < 1) {
    status = TERM_BEFORE;
    daysToStart = DateUtil.diffDays(now, DateUtil.parse(term.startDate));
  } else if (week > term.totalWeeks) {
    status = TERM_AFTER;
  }
  p.status = status;
  p.week = inTerm ? week : 0;
  p.totalWeeks = term.totalWeeks;
  p.daysToStart = daysToStart;
  p.weekLabel = weekLabelOf(status, p.week, daysToStart);

  // ── 按卡片类型裁剪数据块 ──
  // 每张卡在 widgets/pages/*.ets 里只订阅自己的那几个字段，而 updateForm 每次都要重算整份
  // payload：不裁的话点一次箭头会连着把课表、周课表、下一节课、成绩报告全算一遍。
  // cardName 未传（自测 / 旧调用）时走全量装配，行为与裁剪前一致。
  // 空串 == 没传。Ability 侧读不到卡片名（注册表缺字段 / rec 为 null）时会传 ''，
  // 若把空串当成「一张不认识的卡」，三个 need* 全是 false —— 推下去的 payload 一个数据字段都没有，
  // 卡片直接白掉。宁可多算，不能少算。
  const cn: string = o.cardName === undefined ? '' : o.cardName;
  const anyCard: boolean = cn.length === 0;
  const needCourses: boolean = anyCard || COURSE_CARDS.indexOf(cn) >= 0;
  const needExam: boolean = anyCard || EXAM_CARDS.indexOf(cn) >= 0;
  const needScore: boolean = anyCard || SCORE_CARDS.indexOf(cn) >= 0;

  if (needCourses) {
    fillCourses(p, term, week, inTerm, now, o);
  } else {
    // 非课程卡也要把这几项写成明确的空态：卡片读不到字段会退回默认值，
    // 而「本周课表」那张一旦 weeklyEmpty 落在 undefined 上就会画满空格子
    p.hasCourses = false;
    p.weeklyEmpty = true;
    p.nextClassState = NC_NONE;
    p.nextClassLabel = nextClassLabelOf(NC_NONE, -1, -1, '');
    p.pageCount = 1;
    p.page = 0;
  }
  if (needExam) {
    fillExams(p, now, o.view);
  }
  if (needScore) {
    fillScore(p);
  }

  // ── 文案 ──
  applyLabels(p);
  p.weekShortJson = JSON.stringify(I18n.weekShort());
  return p;
}

/**
 * 下一次自动刷新的间隔（分钟）：尽量对齐「上课 / 下课」边界，夹在 [5, 30]。
 *
 * 为什么需要：卡片只能靠系统定时（updateDuration 粒度 30 分钟）或 setFormNextRefreshTime
 * 单次续订来刷新。固定 30 分钟会让「下一节课」卡片一直停在加入时的分钟数，
 * 用户体感就是"卡片不刷新，得手动点一下"。按边界续订后，卡片会在每节课开始/结束时
 * 恰好翻转（上课中 ↔ 还有 N 分钟），中间时段最多 30 分钟一次、避免被系统限频。
 *
 * 纯本地计算（只读缓存 + 作息表），卡片进程与 App 进程都能安全调用。
 */
export function nextRefreshMinutes(now: Date = new Date()): number {
  const MIN_M: number = 5;
  const MAX_M: number = 30;
  let best: number = MAX_M;
  try {
    const term: TermInfo = TermBase.currentTerm(now);
    const week: number = DateUtil.weekOfTerm(term, now);
    if (week < 1 || week > term.totalWeeks) {
      return MAX_M;
    }
    const raw: string = DataStore.get(DataStore.KEY_COURSES);
    if (raw.length === 0) {
      return MAX_M;
    }
    let list: CourseItem[] = JSON.parse(raw) as CourseItem[];
    list = CourseOverlay.apply(list, term.id);
    const wd: number = DateUtil.weekdayOf(now);
    const nowMin: number = DateUtil.minutesOfNow();
    for (let i: number = 0; i < list.length; i++) {
      const c: CourseItem = list[i];
      if (c.noSchedule || c.weekday !== wd || c.weeks.indexOf(week) < 0) {
        continue;
      }
      const marks: number[] = [SectionUtil.startMinCurrent(c.startSection), SectionUtil.endMinCurrent(c.endSection)];
      for (let k: number = 0; k < marks.length; k++) {
        const delta: number = marks[k] - nowMin;
        if (delta > 0 && delta < best) {
          best = delta;
        }
      }
    }
  } catch (e) {
    return MAX_M;
  }
  // +1 分钟：刷新落在边界之后，避免与"下课瞬间"抢跑
  const v: number = Math.round(best) + 1;
  if (v < MIN_M) {
    return MIN_M;
  }
  if (v > MAX_M) {
    return MAX_M;
  }
  return v;
}
