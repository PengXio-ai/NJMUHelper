/**
 * 南依助手 · 回答层缓存（AgentCache）
 *
 * 为什么需要这一层：
 *  端 A2A 的 Extension 跑在**独立进程**，`JwApi` 那些 `xxxMem` 静态内存层在这里是空的；
 *  而每次提问都会重新读盘 + 全量 `JSON.parse`。课表 116 条约 30KB、总成绩 500 条约 100KB，
 *  一次「今天有什么课」原本要触发十几次同步 IO，冷启动时能明显感到迟滞。
 *
 * 两个关键设计：
 *
 * 1. **失效一律以 `DataStore.cacheStamp(key)` 为准，不用 mtime、不猜。**
 *    分键时间戳落在 Preferences 里，**跨进程可见**，所以 Extension 能正确感知主进程写过缓存。
 *    ⚠ 只对「用 `cacheJSON` 写过」的键有戳；用 `put` 写的键（如 `ecard_cache_v1`、图书馆）
 *    戳恒为空串，此时本层**不做缓存**，每次老实读盘 —— 宁可慢一点，也不能返回过期余额。
 *
 * 2. **读原始串用 `DataStore.get()`，不用 `loadJSON()`。**
 *    `loadJSON` 对 >7000 字节的值会额外 `JSON.parse` 一遍，只为判断「是不是合法 JSON」
 *    （见 DataStore.loadJSON 注释）。而这里**本来就要 parse**，用 get 可以省掉一半解析量。
 *    代价是失去 `.bak` 回退：所以每个方法都 catch 后返回 null，由调用方给「缓存读不出来」的
 *    人话文案，而不是让整次回答崩掉。
 *
 * ⚠ 容量：最多 8 条，超了清最旧。**不要学 `DataStore.bigMemo` 的「超 6MB 整表清空」**
 *   —— 那是一次雪崩，所有键同时失效、下一次读取全部重解析。
 */
import { DataStore } from '../common/DataStore';
import { CourseOverlay } from '../common/CourseOverlay';
import { ExamOverlay } from '../common/ExamOverlay';
import { SectionUtil } from '../common/SectionUtil';
import { SectionTime } from '../common/Constants';
import {
  AcademicReport, CourseItem, EmptyRoomCacheBox, ExamItem, LevelExamSummary, OverallGrades, PlanProgress,
  ScoreItem, TermInfo, TermScore, UserProfile
} from '../model/Models';
import { EcardBundle } from '../model/EcardModels';

/** 一条内存缓存：写入戳 + 原始 JSON 串（存字符串比存对象省一次序列化，也避免泛型） */
interface MemoEntry {
  stamp: string;
  data: string;
}

export class AgentCache {
  private static memo: Map<string, MemoEntry> = new Map<string, MemoEntry>();
  /** 不同缓存键的上限：课表 / 总成绩 / 学期成绩 / 学业 / 考试 / 空教室 / 作息，8 条够用 */
  private static readonly MAX_ENTRIES: number = 8;

  /**
   * 读某个键的原始 JSON 串（带 stamp 内存层）。
   * 返回空串 = 没有缓存或读盘失败，调用方据此给「请先打开应用同步」的文案。
   */
  static raw(key: string): string {
    let stamp: string = '';
    try {
      stamp = DataStore.cacheStamp(key);
    } catch (e) {
      stamp = '';
    }
    // 有戳才敢用内存层：无戳说明写入方没走 cacheJSON，无法判断是否已变
    if (stamp.length > 0) {
      const hit: MemoEntry | undefined = AgentCache.memo.get(key);
      if (hit !== undefined && hit.stamp === stamp) {
        return hit.data;
      }
    }
    let v: string = '';
    try {
      v = DataStore.get(key);
    } catch (e) {
      return '';
    }
    if (stamp.length > 0 && v.length > 0) {
      AgentCache.put(key, stamp, v);
    }
    return v;
  }

  private static put(key: string, stamp: string, data: string): void {
    if (AgentCache.memo.size >= AgentCache.MAX_ENTRIES && !AgentCache.memo.has(key)) {
      // 只清最旧那一条，不整表清空
      const first: string | undefined = AgentCache.memo.keys().next().value;
      if (first !== undefined) {
        AgentCache.memo.delete(first);
      }
    }
    const entry: MemoEntry = { stamp: stamp, data: data };
    AgentCache.memo.set(key, entry);
  }

  /** 清掉内存层（清缓存 / 退出登录后调用，避免拿着旧数据说话） */
  static clear(): void {
    AgentCache.memo.clear();
  }

  /**
   * 某缓存键的写入时间（毫秒）；`0` = 无戳（用 `put` 写的键，或从没写过）。
   *
   * 给回答自检用：`AgentVerify` 要靠它判断「这份课表是三天前的还是三周前的」。
   * ⚠ 只读分键戳，不碰全局戳 —— 全局戳会被任意一次写缓存刷新，
   *   拿它判断课表新鲜度会把「刚写了成绩」误当成「课表刚更新」。
   */
  static stampOf(key: string): number {
    try {
      const raw: string = DataStore.cacheStamp(key);
      if (raw.length === 0) {
        return 0;
      }
      const n: number = Number.parseInt(raw, 10);
      return isNaN(n) || n < 0 ? 0 : n;
    } catch (e) {
      return 0;
    }
  }

  // ────────────────────────── 各业务形态 ──────────────────────────

  /**
   * 课表（已叠加调课/停课/导入覆盖层）。
   * ⚠ 顺序不能反：覆盖层必须作用在**原始**列表上，否则二次 apply 会叠加派生条目。
   */
  static courses(term: TermInfo): CourseItem[] | null {
    const raw: string = AgentCache.raw(DataStore.KEY_COURSES);
    if (raw.length === 0) {
      return null;
    }
    let list: CourseItem[] = [];
    try {
      list = JSON.parse(raw) as CourseItem[];
    } catch (e) {
      return null;
    }
    if (!Array.isArray(list)) {
      return null;
    }
    try {
      list = CourseOverlay.apply(list, term.id);
    } catch (e) {
      // 覆盖层坏了不影响主数据，保持原列表
    }
    return list;
  }

  /**
   * 总成绩（统计 + 全部学期的逐门明细）。
   *
   * ⚠ 落盘结构是 `{stats, courses}` 而**不是** `ScoreItem[]` ——
   *   上一版 AgentQuery 直接 `as ScoreItem[]`，解析出来是个对象、没有 `.length`，
   *   于是「我成绩怎么样」永远回「本机还没有成绩数据」。这里按真实结构取 `.courses`。
   */
  static overall(): OverallGrades | null {
    const raw: string = AgentCache.raw(DataStore.KEY_OVERALL_GRADES);
    if (raw.length === 0) {
      return null;
    }
    let og: OverallGrades | null = null;
    try {
      og = JSON.parse(raw) as OverallGrades;
    } catch (e) {
      return null;
    }
    if (og === null || og === undefined) {
      return null;
    }
    if (og.courses === undefined || !Array.isArray(og.courses)) {
      return null;
    }
    return og;
  }

  /** 逐门成绩：优先总成绩明细（覆盖全部学期），为空再回退当前学期 */
  static scores(): ScoreItem[] {
    const og: OverallGrades | null = AgentCache.overall();
    if (og !== null && og.courses.length > 0) {
      return og.courses;
    }
    return AgentCache.termScores();
  }

  /**
   * 当前学期成绩。
   * ⚠ 落盘结构是 `TermScore[]`（数组），不是单个 `TermScore`。上一版取 `.items` 恒 undefined。
   */
  static termScores(): ScoreItem[] {
    const raw: string = AgentCache.raw(DataStore.KEY_TERM_SCORES);
    if (raw.length === 0) {
      return [];
    }
    let arr: TermScore[] = [];
    try {
      arr = JSON.parse(raw) as TermScore[];
    } catch (e) {
      return [];
    }
    if (!Array.isArray(arr) || arr.length === 0) {
      return [];
    }
    const out: ScoreItem[] = [];
    for (let i: number = 0; i < arr.length; i++) {
      const ts: TermScore = arr[i];
      if (ts === null || ts === undefined || ts.items === undefined || !Array.isArray(ts.items)) {
        continue;
      }
      for (let j: number = 0; j < ts.items.length; j++) {
        out.push(ts.items[j]);
      }
    }
    return out;
  }

  /** 学业情况总览（绩点 / 门数 / 未通过数） */
  static academic(): AcademicReport | null {
    const raw: string = AgentCache.raw(DataStore.KEY_ACADEMIC);
    if (raw.length === 0) {
      return null;
    }
    try {
      const r: AcademicReport = JSON.parse(raw) as AcademicReport;
      return r === undefined ? null : r;
    } catch (e) {
      return null;
    }
  }

  /**
   * 考试安排（已叠加自建/改期覆盖层）。
   * ⚠ 只读当前学期专属键 + 旧单键兜底，**不要再调 ExamOverlay.applyActive**
   *   —— 那会在已 apply 过的列表上再叠一次，用户自建的考试会出现两遍。
   */
  static exams(): ExamItem[] {
    let raw: string = AgentCache.raw(DataStore.KEY_EXAMS);
    if (raw.length === 0) {
      return [];
    }
    let list: ExamItem[] = [];
    try {
      list = JSON.parse(raw) as ExamItem[];
    } catch (e) {
      return [];
    }
    if (!Array.isArray(list)) {
      return [];
    }
    try {
      list = ExamOverlay.applyActive(list);
    } catch (e) {
      // 覆盖层坏了不影响主数据
    }
    return list;
  }

  /** 空闲教室上次查询结果（含查询条件与落盘时间） */
  static emptyRooms(): EmptyRoomCacheBox | null {
    const raw: string = AgentCache.raw(DataStore.KEY_EMPTY_ROOMS);
    if (raw.length === 0) {
      return null;
    }
    try {
      const box: EmptyRoomCacheBox = JSON.parse(raw) as EmptyRoomCacheBox;
      return box === undefined ? null : box;
    } catch (e) {
      return null;
    }
  }

  /**
   * 一卡通。
   * ⚠ `ecard_cache_v1` 是用 `DataStore.put` 写的，**没有分键时间戳**，
   *   所以 `raw()` 不会缓存它（stamp 空串）。每次读盘，但数据量只有几 KB，可接受。
   *   换来的保证是：余额永远是最新落盘那一份，不会因为内存层而报一个已消费掉的数。
   */
  static ecard(): EcardBundle | null {
    const raw: string = AgentCache.raw('ecard_cache_v1');
    if (raw.length === 0) {
      return null;
    }
    try {
      const b: EcardBundle = JSON.parse(raw) as EcardBundle;
      return b === undefined ? null : b;
    } catch (e) {
      return null;
    }
  }

  /** 个人信息（姓名 / 学号 / 班级 / 辅导员…） */
  static profile(): UserProfile | null {
    try {
      return DataStore.loadCachedProfile();
    } catch (e) {
      return null;
    }
  }

  /**
   * 四六级 / 计算机等级（`LevelExamSummary`）。
   * 与 `JwApi.loadCachedLevelExams()` 的区别：这里**不经过 JwApi 的静态内存层**
   * —— 那个层在这个进程里永远是空的，走它只会多一次 `loadJSON`（含一次校验 parse）。
   */
  static levelExams(): LevelExamSummary | null {
    const raw: string = AgentCache.raw(DataStore.KEY_LEVEL_EXAMS);
    if (raw.length === 0) {
      return null;
    }
    try {
      const v: LevelExamSummary = JSON.parse(raw) as LevelExamSummary;
      return v === undefined ? null : v;
    } catch (e) {
      return null;
    }
  }

  /** 培养方案完成情况（`PlanProgress`）。同上，绕开 JwApi 的进程内内存层 */
  static planProgress(): PlanProgress | null {
    const raw: string = AgentCache.raw(DataStore.KEY_PLAN_PROGRESS);
    if (raw.length === 0) {
      return null;
    }
    try {
      const v: PlanProgress = JSON.parse(raw) as PlanProgress;
      return v === undefined ? null : v;
    } catch (e) {
      return null;
    }
  }

  /**
   * 作息时间表（节次 → 起止时间）。
   *
   * ⚠ 必须**循环外取一次**：`SectionUtil.current()` 每次都会读 `schedule_cfg`，
   *   原来 `describeCourse()` 里每门课调一次，一节课 10 门课就是 10 次同步 IO。
   */
  static sectionTimes(): SectionTime[] {
    try {
      return SectionUtil.current();
    } catch (e) {
      const empty: SectionTime[] = [];
      return empty;
    }
  }
}