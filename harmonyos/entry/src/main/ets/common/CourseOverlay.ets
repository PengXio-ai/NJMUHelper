/**
 * 单周调课覆盖层 —— 全工程唯一的「课表覆盖应用入口」
 *
 * ── 为什么需要它 ──
 * 教务课表只反映「学期初的安排」。老师调课、临时停课、换教室、节假日放假，
 * 教务系统往往要过几天才更新，甚至根本不更新。以前只能干等。
 *
 * ── 设计约束（改动前必读）──
 * 1. **只依赖 Models / DataStore / DateUtil / SchoolCalendar / TermBase / ScheduleConfig**，
 *    禁止 import AppState / JwApi / I18n / ArkUI —— 桌面卡片的独立渲染进程
 *    （EntryFormAbility → FormDataBuilder）要 import 本文件，任何 UI 或会话依赖都会把它拖死。
 * 2. **不新增 CourseItem 字段**。表达「调课」的方式是：
 *    把某一周从原课的 `weeks` 里摘掉，再追加一条 `weeks:[W]` 的派生条目（id 带 `#ov`）。
 *    现有全部消费点（课表网格 / 首页下一节课 / 今日课表 / 提醒排程 / 桌面卡片）的过滤条件
 *    都是 `c.weeks.includes(week)`，因此**零改动即生效**；而新增字段要同步改混淆 keep 名单，
 *    历史 keep 名单已经陈旧（里面还是 room/weekDay/startWeek 这些早不存在的名字），风险不对等。
 * 3. **只做读取时转换，绝不把结果写回 KEY_COURSES**。否则二次 apply 会叠加派生条目，
 *    而且「恢复原样」将永久失效。
 * 4. 无覆盖且无节假日命中时**原样返回入参**（同一数组引用）。
 *    NotifyScheduler 每分钟都会调 apply，不能每次都分配新数组。
 */

import { CourseItem, TermInfo } from '../model/Models';
import { DataStore } from './DataStore';
import { DateUtil } from './DateUtil';
import { LocalCourse } from './LocalCourse';
import { ScheduleConfig } from './ScheduleConfig';
import { SchoolCalendar } from './SchoolCalendar';
import { TermBase } from './TermBase';

/** 停课 */
export const OVR_CANCEL: string = 'cancel';
/** 换教室 */
export const OVR_ROOM: string = 'room';
/** 换时间（同一周内改星期/节次，可同时换教室） */
export const OVR_MOVE: string = 'move';
/** 改课名 */
export const OVR_RENAME: string = 'rename';
/** 整门课编辑（week=0，改课名/教师/地点/星期/节次，作用于所有周） */
export const OVR_EDIT: string = 'edit';
/** 整门课删除（week=0，课表、提醒、桌面卡片都不再出现） */
export const OVR_HIDE: string = 'hide';
/** 通配课程 id：节假日停课用 */
export const OVR_WILDCARD: string = '*';
/** 派生条目的 id 标记（UI 用它判断是否显示「调」角标） */
export const OVR_ID_TAG: string = '#ov';
/** week=0：覆盖作用于整门课（所有周），而不是某一周 */
export const OVR_ALL_WEEKS: number = 0;

export interface CourseOverride {
  id: string;            // `${termId}|${week}|${courseId}|${weekday}|${startSection}`
  termId: string;
  week: number;          // 1..totalWeeks；0 = 整门课（edit / hide）
  /**
   * 区间结束周（含）：0 / 缺省 = 只作用 week 那一周；> week = 从 week 一直作用到 weekEnd。
   * **绝对不要把它拼进 id** —— upsert 按 id 替换，同一锚点改了范围就自然覆盖；
   * 拼进 id 会变成两条并存，旧记录继续生效（表现为「改了没效果」）。
   */
  weekEnd?: number;
  courseId: string;      // 原课 id；'*' = 该格全部课程（节假日）
  courseName: string;    // 冗余，用于教务重排后按名字回退匹配
  weekday: number;       // 原星期 1-7
  startSection: number;
  endSection: number;
  type: string;          // cancel / room / move / rename / edit / hide
  toWeekday: number;     // move / edit：0 = 不变
  toStart: number;       // move / edit：0 = 不变
  toEnd: number;
  newLocation: string;   // room / move / edit
  newName: string;       // rename / edit
  newTeacher?: string;   // edit：改教师（可选，旧数据无此字段）
  /** edit：整份替换周次（缺省 / 空数组 = 不改） */
  newWeeks?: number[];
  /** edit：为 true 时空串也覆盖（用于把地点 / 教师真的清空，而不是「不修改」） */
  replaceAll?: boolean;
  note: string;          // 用户备注（不参与分享图渲染，避免泄露私人信息）
  createdAt: number;
}

/** 编辑补丁：空串 / 0 表示该字段不修改（replaceAll 为 true 时改为一律覆盖） */
export interface CourseEditPatch {
  name: string;
  teacher: string;
  location: string;
  /** 0 = 不改星期 */
  weekday: number;
  /** 0 = 不改节次 */
  startSection: number;
  endSection: number;
  /** 空 = 不改周次 */
  weeks: number[];
  /** true = 空串也写入（清空地点 / 教师） */
  replaceAll: boolean;
  note: string;
}

/** 导入的他人课表 */
export interface ShareScheduleStore {
  termId: string;
  termLabel: string;
  courses: CourseItem[];
  importedAt: number;
}

export class CourseOverlay {
  /** 单学期覆盖条数上限（超出后丢弃最旧的） */
  static readonly MAX_PER_TERM: number = 200;

  // ── 内存缓存（避免 NotifyScheduler 每分钟解析整份 JSON）──
  private static memMap: Record<string, CourseOverride[]> | null = null;
  private static memRev: number = 0;
  private static rev: number = 0;
  // ── 节假日派生缓存（按学期 + 开学日失效）──
  private static hcTermId: string = '';
  private static hcStart: string = '';
  private static hcList: CourseOverride[] = [];
  // ── 本地课程合并缓存（apply 每分钟调用，不能每次重新拼数组）──
  private static clTerm: string = '';
  private static clRev: number = -1;
  private static clSrc: CourseItem[] | null = null;
  private static clLen: number = -1;
  private static clOut: CourseItem[] | null = null;

  // ══════════ 读写 ══════════

  private static allMap(): Record<string, CourseOverride[]> {
    if (CourseOverlay.memMap !== null && CourseOverlay.memRev === CourseOverlay.rev) {
      return CourseOverlay.memMap;
    }
    const raw: string = DataStore.loadJSON(DataStore.KEY_COURSE_OVERRIDES);
    let map: Record<string, CourseOverride[]> = {};
    if (raw.length > 0) {
      try {
        map = JSON.parse(raw) as Record<string, CourseOverride[]>;
      } catch (e) {
        map = {};
      }
    }
    CourseOverlay.memMap = map;
    CourseOverlay.memRev = CourseOverlay.rev;
    return map;
  }

  private static flushMap(map: Record<string, CourseOverride[]>): void {
    CourseOverlay.rev += 1;
    CourseOverlay.memMap = map;
    CourseOverlay.memRev = CourseOverlay.rev;
    DataStore.put(DataStore.KEY_COURSE_OVERRIDES, JSON.stringify(map));
  }

  /** 某学期的全部覆盖（按 week 升序） */
  static load(termId: string): CourseOverride[] {
    const map: Record<string, CourseOverride[]> = CourseOverlay.allMap();
    const list: CourseOverride[] | undefined = map[termId];
    if (list === undefined || list.length === 0) {
      return [];
    }
    return list;
  }

  /** 覆盖写某学期（自动裁剪 + 限条数） */
  static save(termId: string, list: CourseOverride[]): void {
    const map: Record<string, CourseOverride[]> = CourseOverlay.allMap();
    // 整门课级覆盖（week=0）单独拿出来：它不按周裁剪、也不该被条数上限挤掉，
    // 否则用户「删除整门课」的意图会在开学第 6 周后自己失效。
    const courseLevel: CourseOverride[] = [];
    let keep: CourseOverride[] = [];
    for (let i = 0; i < list.length; i++) {
      if (list[i].week === OVR_ALL_WEEKS) {
        courseLevel.push(list[i]);
      } else {
        keep.push(list[i]);
      }
    }

    // 裁剪：丢掉 4 周前的旧调课（学生不会回头查一个月前的临时停课），
    // 让常态数据留在 Preferences 而不是被顶到 kv_big 文件里。
    try {
      const term: TermInfo = TermBase.toTermInfo(TermBase.resolve(termId));
      if (term.startDate.length > 0) {
        const cur: number = DateUtil.weekOfTerm(term, new Date());
        if (cur > 5) {
          const kept: CourseOverride[] = [];
          for (let i = 0; i < keep.length; i++) {
            // 按**生效结束周**判断：一条「第 3 周起、一直到第 18 周」的记录在第 9 周时仍然有效，
            // 只看 week 会把它当旧数据删掉，用户设置的「以后都改」会自己消失。
            if (CourseOverlay.effEnd(keep[i]) >= cur) {
              kept.push(keep[i]);
            }
          }
          keep = kept;
        }
      }
    } catch (e) {
      // 学期基线不可用就不裁剪，宁可多存
    }

    if (keep.length > CourseOverlay.MAX_PER_TERM) {
      // 先按生效结束周、再按创建时间：长命区间不该被「很久以前创建」挤掉
      keep.sort((a: CourseOverride, b: CourseOverride) => {
        const d: number = CourseOverlay.effEnd(a) - CourseOverlay.effEnd(b);
        return d !== 0 ? d : a.createdAt - b.createdAt;
      });
      keep = keep.slice(keep.length - CourseOverlay.MAX_PER_TERM);
    }
    keep.sort((a: CourseOverride, b: CourseOverride) => a.week - b.week);
    // 整门课级覆盖排在前面（week=0），语义上「先改课本身，再改某一周」
    map[termId] = courseLevel.concat(keep);
    CourseOverlay.flushMap(map);
  }

  /** 新增或按 id 覆盖 */
  static upsert(o: CourseOverride): void {
    const list: CourseOverride[] = CourseOverlay.load(o.termId).slice();
    let replaced: boolean = false;
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === o.id) {
        list[i] = o;
        replaced = true;
        break;
      }
    }
    if (!replaced) {
      list.push(o);
    }
    CourseOverlay.save(o.termId, list);
  }

  /** 撤销单条 */
  static removeById(termId: string, id: string): void {
    const list: CourseOverride[] = CourseOverlay.load(termId);
    const out: CourseOverride[] = [];
    for (let i = 0; i < list.length; i++) {
      if (list[i].id !== id) {
        out.push(list[i]);
      }
    }
    CourseOverlay.save(termId, out);
  }

  /**
   * 撤销「某课某周」的全部覆盖（面板里的「恢复原样」）。
   * 匹配规则与 matchOne 一致：id 精确命中，或 课名+星期+起始节次 回退命中。
   */
  static removeFor(termId: string, c: CourseItem, week: number): void {
    const list: CourseOverride[] = CourseOverlay.load(termId);
    const bid: string = CourseOverlay.baseId(c.id);
    const out: CourseOverride[] = [];
    for (let i = 0; i < list.length; i++) {
      const o: CourseOverride = list[i];
      // 区间化匹配：一条「第 3 周起到第 18 周」的记录也必须能被「恢复原样」删掉
      const hit: boolean = CourseOverlay.covers(o, week) &&
        (o.courseId === bid ||
          (o.courseName === c.name && o.weekday === c.weekday && o.startSection === c.startSection));
      if (!hit) {
        out.push(o);
      }
    }
    CourseOverlay.save(termId, out);
  }

  /** 查某课某周现有的覆盖（面板初始化用） */
  static findFor(termId: string, c: CourseItem, week: number): CourseOverride | null {
    return CourseOverlay.matchOne(CourseOverlay.load(termId), c, week);
  }

  /** 清空某学期 */
  static clearTerm(termId: string): void {
    const map: Record<string, CourseOverride[]> = CourseOverlay.allMap();
    map[termId] = [];
    CourseOverlay.flushMap(map);
  }

  static count(termId: string): number {
    return CourseOverlay.load(termId).length;
  }

  /** 该学期是否有任何生效覆盖（用户调课或节假日停课） */
  static isActive(termId: string): boolean {
    return CourseOverlay.load(termId).length > 0 || CourseOverlay.holidayCancels(termId).length > 0;
  }

  /** 构造覆盖对象（统一 id 生成规则，避免调用方各拼各的） */
  static make(termId: string, week: number, c: CourseItem, type: string): CourseOverride {
    // 锚点必须用**原始 id**：课表格子里点到的是「本周调课」派生条目（id 带 #ovN），
    // 直接拿它拼 id 会写出一条谁都匹配不上的覆盖（表现为「编辑/删除没效果」）。
    const bid: string = CourseOverlay.baseId(c.id);
    return {
      id: `${termId}|${week}|${bid}|${c.weekday}|${c.startSection}`,
      termId: termId,
      week: week,
      weekEnd: 0,
      courseId: bid,
      courseName: c.name,
      weekday: c.weekday,
      startSection: c.startSection,
      endSection: c.endSection,
      type: type,
      toWeekday: 0,
      toStart: 0,
      toEnd: 0,
      newLocation: '',
      newName: '',
      note: '',
      createdAt: Date.now()
    };
  }

  // ══════════ 应用（唯一入口）══════════

  /**
   * 把覆盖层应用到课表。所有读取课表的地方都应该走这里。
   *
   * 顺序固定：整门课覆盖（edit / hide）→ 单周覆盖（停课/换教室/换时间/改课名）→ 可见性裁剪。
   * 可见性裁剪放最后，因为编辑可能把课挪到周末或超出行数，必须按**编辑后**的位置判断。
   */
  static apply(base: CourseItem[], termId: string): CourseItem[] {
    // ① 导入课表：整份替换 base（用户调课仍会叠加在它上面，顺序固定）
    let src: CourseItem[] = base;
    if (CourseOverlay.shareOn()) {
      const sh: ShareScheduleStore | null = CourseOverlay.loadShare();
      if (sh !== null && sh.termId === termId && sh.courses.length > 0) {
        src = sh.courses;
      }
    }

    const userOvr: CourseOverride[] = CourseOverlay.load(termId);
    const hols: CourseOverride[] = CourseOverlay.holidayCancels(termId);

    // ①.5 本机新建的课程：并进 src，与教务课表一样参与后面的调课、可见性裁剪、卡片与提醒
    const locals: CourseItem[] = LocalCourse.load(termId);
    if (locals.length > 0) {
      src = CourseOverlay.concatLocal(termId, src, locals);
    }

    // ② 课程表设置决定的可见范围：节数之外的课、隐藏的周末课一律不出现在任何地方
    //   （课表网格、今日课表、下一节课、课前提醒、实况窗、桌面卡片都经这里，改一处即全生效）
    const cfg: ScheduleConfig = ScheduleConfig.load();
    const maxSec: number = cfg.sectionCountOf();
    const weekend: boolean = cfg.showWeekend;

    // ③ 整门课覆盖（week=0）建索引：同一门课只保留最后一条
    const courseOvr: Map<string, CourseOverride> = new Map<string, CourseOverride>();
    for (let i = 0; i < userOvr.length; i++) {
      if (userOvr[i].week === OVR_ALL_WEEKS) {
        courseOvr.set(userOvr[i].courseId, userOvr[i]);
      }
    }

    // 快速路径：没有任何覆盖、也没有需要裁剪的课 → 原样返回，零分配
    // （NotifyScheduler 每分钟调用一次，不能每次都新建数组）
    if (userOvr.length === 0 && hols.length === 0 && CourseOverlay.allVisible(src, maxSec, weekend)) {
      return src;
    }

    const out: CourseItem[] = [];
    for (let i = 0; i < src.length; i++) {
      const raw: CourseItem = src[i];
      // 无固定时间的课不画在网格里，也就不参与调课
      if (raw.noSchedule) {
        const fit0: CourseItem | null = CourseOverlay.fit(raw, maxSec, weekend);
        if (fit0 !== null) {
          out.push(fit0);
        }
        continue;
      }
      // 整门课删除
      const co: CourseOverride | undefined = courseOvr.get(raw.id);
      if (co !== undefined && co.type === OVR_HIDE) {
        continue;
      }
      // 整门课编辑：改的是显示字段，id / weeks 不变，所以单周覆盖仍然按原 id 命中
      let c: CourseItem = raw;
      let edited: boolean = false;
      if (co !== undefined && co.type === OVR_EDIT) {
        c = CourseOverlay.applyEdit(raw, co);
        edited = true;
      }

      const plain: number[] = [];
      const derived: CourseItem[] = [];
      let changed: boolean = edited;

      for (let j = 0; j < c.weeks.length; j++) {
        const w: number = c.weeks[j];
        // 单周覆盖按**原始条目**匹配（记录里的 courseName 是教务原名，编辑后会对不上）
        const o: CourseOverride | null = CourseOverlay.matchOne(userOvr, raw, w);
        if (o !== null) {
          changed = true;
          if (o.type === OVR_CANCEL) {
            continue; // 该周摘掉
          }
          derived.push(CourseOverlay.derive(c, o, w));
          continue;
        }
        // 用户没有显式设置时才吃节假日停课（用户的调课意图优先）
        if (CourseOverlay.holidayHit(hols, raw, w)) {
          changed = true;
          continue;
        }
        plain.push(w);
      }

      if (!changed) {
        const fit: CourseItem | null = CourseOverlay.fit(raw, maxSec, weekend);
        if (fit !== null) {
          out.push(fit);
        }
        continue;
      }
      if (plain.length > 0) {
        const fit: CourseItem | null = CourseOverlay.fit(CourseOverlay.withWeeks(c, plain), maxSec, weekend);
        if (fit !== null) {
          out.push(fit);
        }
      }
      for (let k = 0; k < derived.length; k++) {
        const fit: CourseItem | null = CourseOverlay.fit(derived[k], maxSec, weekend);
        if (fit !== null) {
          out.push(fit);
        }
      }
    }
    return out;
  }

  /**
   * 把本机新建的课程并到课表末尾。
   * 带 memo：同一份 src（引用 + 长度）+ 同一份本地课程版本时复用上次结果 ——
   * NotifyScheduler 每分钟调一次 apply，不能每次都重新分配整份数组。
   */
  private static concatLocal(termId: string, src: CourseItem[], locals: CourseItem[]): CourseItem[] {
    if (CourseOverlay.clOut !== null && CourseOverlay.clTerm === termId &&
      CourseOverlay.clRev === LocalCourse.rev && CourseOverlay.clSrc === src &&
      CourseOverlay.clLen === src.length) {
      return CourseOverlay.clOut;
    }
    const out: CourseItem[] = src.slice();
    for (let i = 0; i < locals.length; i++) {
      out.push(locals[i]);
    }
    CourseOverlay.clTerm = termId;
    CourseOverlay.clRev = LocalCourse.rev;
    CourseOverlay.clSrc = src;
    CourseOverlay.clLen = src.length;
    CourseOverlay.clOut = out;
    return out;
  }

  // ══════════ 可见性（课程表设置 → 全应用一致）══════════
  /**
   * 按课程表设置裁剪单条课程：
   *  - 隐藏周末时，周六/周日的课直接不可见；
   *  - 起始节次超过「显示节数」的课整体不可见（第 16 节及以后不提醒、不上卡片）；
   *  - 跨越边界的课（如显示 15 节，课是 14-16 节）保留可见部分 → 截断到最后一节。
   *
   * @returns null = 不可见；否则返回可见条目（可能被截断，是新对象）
   */
  private static fit(c: CourseItem, maxSec: number, weekend: boolean): CourseItem | null {
    if (!weekend && c.weekday >= 6) {
      return null;
    }
    if (c.noSchedule) {
      return c;
    }
    if (c.startSection > maxSec) {
      return null;
    }
    if (c.endSection <= maxSec) {
      return c;
    }
    const d: CourseItem = CourseOverlay.clone(c);
    d.endSection = maxSec;
    return d;
  }

  /** 整份课表是否「全部可见且无需截断」（用于 apply 的零分配快速路径） */
  private static allVisible(list: CourseItem[], maxSec: number, weekend: boolean): boolean {
    for (let i = 0; i < list.length; i++) {
      const c: CourseItem = list[i];
      if (!weekend && c.weekday >= 6) {
        return false;
      }
      if (!c.noSchedule && (c.startSection > maxSec || c.endSection > maxSec)) {
        return false;
      }
    }
    return true;
  }

  // ══════════ 整门课编辑 / 删除 ══════════

  /**
   * 去掉派生条目的「#ov…」后缀，得到教务原始课程 id。
   * 课表格子里点到的可能是「本周调课」产生的派生条目，整门课级操作必须回到原始 id，
   * 否则会写出一条谁都匹配不上的覆盖（表现为「编辑/删除没效果」）。
   */
  static baseId(id: string): string {
    const i: number = id.indexOf(OVR_ID_TAG);
    return i >= 0 ? id.substring(0, i) : id;
  }

  /** 归一化成「原始 id」的条目（id 本来就干净时原样返回） */
  private static normalize(c: CourseItem): CourseItem {
    const id: string = CourseOverlay.baseId(c.id);
    if (id === c.id) {
      return c;
    }
    const d: CourseItem = CourseOverlay.clone(c);
    d.id = id;
    return d;
  }

  /**
   * 取某门课的整门课级覆盖（week=0），无则 null。
   * 取**最后一条**：apply() 的 Map 也是后者覆盖前者，两处必须口径一致，
   * 否则旧数据里同时存着 edit 和 hide 时，面板显示的和课表实际生效的会是两回事。
   */
  static findCourseLevel(termId: string, c: CourseItem): CourseOverride | null {
    const list: CourseOverride[] = CourseOverlay.load(termId);
    const id: string = CourseOverlay.baseId(c.id);
    let hit: CourseOverride | null = null;
    for (let i = 0; i < list.length; i++) {
      if (list[i].week === OVR_ALL_WEEKS && list[i].courseId === id) {
        hit = list[i];
      }
    }
    return hit;
  }

  /** 该课是否被「删除整门课」隐藏 */
  static isHiddenCourse(termId: string, c: CourseItem): boolean {
    const o: CourseOverride | null = CourseOverlay.findCourseLevel(termId, c);
    return o !== null && o.type === OVR_HIDE;
  }

  /**
   * 编辑整门课（所有周生效）。补丁里空串 / 0 表示该字段保持教务原值。
   * 传 patch = null 等价于「恢复教务原始信息」。
   */
  static editCourse(termId: string, c: CourseItem, patch: CourseEditPatch | null): void {
    const base: CourseItem = CourseOverlay.normalize(c);
    if (patch === null) {
      CourseOverlay.removeCourseLevelById(termId, base.id);
      return;
    }
    CourseOverlay.writeCourseLevel(CourseOverlay.patched(termId, OVR_ALL_WEEKS, base, OVR_EDIT, patch));
  }

  /**
   * 只改「某一次」（或从某周起）。
   * @param week    起始周，>= 1
   * @param weekEnd 0 = 仅该周；> week = 到 weekEnd 周（含）
   */
  static editOccurrence(termId: string, c: CourseItem, week: number, weekEnd: number,
    patch: CourseEditPatch | null): void {
    const base: CourseItem = CourseOverlay.normalize(c);
    if (patch === null) {
      CourseOverlay.removeFor(termId, base, week);
      return;
    }
    const o: CourseOverride = CourseOverlay.patched(termId, week, base, OVR_EDIT, patch);
    o.weekEnd = weekEnd > week ? weekEnd : 0;
    CourseOverlay.upsert(o);
  }

  /** 停课（某一次 / 从某周起） */
  static cancelOccurrence(termId: string, c: CourseItem, week: number, weekEnd: number): void {
    const o: CourseOverride = CourseOverlay.make(termId, week, CourseOverlay.normalize(c), OVR_CANCEL);
    o.weekEnd = weekEnd > week ? weekEnd : 0;
    CourseOverlay.upsert(o);
  }

  /** 拖拽移动：只改这一周的上课时间（可同时换教室） */
  static moveOccurrence(termId: string, c: CourseItem, week: number, toWeekday: number,
    toStart: number, toEnd: number, newLocation: string): void {
    const o: CourseOverride = CourseOverlay.make(termId, week, CourseOverlay.normalize(c), OVR_MOVE);
    o.toWeekday = toWeekday;
    o.toStart = toStart;
    o.toEnd = toEnd;
    o.newLocation = newLocation;
    CourseOverlay.upsert(o);
  }

  /** 把补丁写进一条覆盖记录（editCourse / editOccurrence 共用） */
  private static patched(termId: string, week: number, c: CourseItem, type: string,
    patch: CourseEditPatch): CourseOverride {
    const o: CourseOverride = CourseOverlay.make(termId, week, c, type);
    o.newName = patch.name;
    o.newLocation = patch.location;
    o.newTeacher = patch.teacher;
    o.toWeekday = patch.weekday;
    o.toStart = patch.startSection;
    o.toEnd = patch.endSection;
    o.newWeeks = patch.weeks.length > 0 ? patch.weeks.slice() : undefined;
    o.replaceAll = patch.replaceAll;
    o.note = patch.note;
    return o;
  }

  /**
   * 写整门课级覆盖：先清掉该课所有 week=0 记录再写。
   * 不能直接 upsert —— id 里含 weekday/startSection，改过位置后再改课名会拼出新 id，
   * 结果是两条 week=0 记录并存（apply 取最后一条、findCourseLevel 取第一条，看到的内容不一样）。
   */
  private static writeCourseLevel(o: CourseOverride): void {
    const list: CourseOverride[] = CourseOverlay.load(o.termId);
    const out: CourseOverride[] = [];
    for (let i = 0; i < list.length; i++) {
      const x: CourseOverride = list[i];
      if (x.week === OVR_ALL_WEEKS && x.courseId === o.courseId) {
        continue;
      }
      out.push(x);
    }
    out.push(o);
    CourseOverlay.save(o.termId, out);
  }

  /** 删除整门课（课表、提醒、桌面卡片都不再出现；数据未删，可随时恢复） */
  static hideCourse(termId: string, c: CourseItem): void {
    const o: CourseOverride = CourseOverlay.make(termId, OVR_ALL_WEEKS, CourseOverlay.normalize(c), OVR_HIDE);
    CourseOverlay.writeCourseLevel(o);
  }

  /** 撤销整门课级覆盖（edit + hide 一起删），该课回到教务原始状态 */
  static removeCourseLevel(termId: string, c: CourseItem): void {
    CourseOverlay.removeCourseLevelById(termId, CourseOverlay.baseId(c.id));
  }

  /** 按课程 id 撤销整门课级覆盖（设置面板的「恢复」按钮用：那里只有 id） */
  static removeCourseLevelById(termId: string, courseId: string): void {
    const list: CourseOverride[] = CourseOverlay.load(termId);
    const out: CourseOverride[] = [];
    for (let i = 0; i < list.length; i++) {
      const o: CourseOverride = list[i];
      if (o.week === OVR_ALL_WEEKS && o.courseId === courseId) {
        continue;
      }
      out.push(o);
    }
    if (out.length !== list.length) {
      CourseOverlay.save(termId, out);
    }
  }

  /** 该学期所有整门课级覆盖（设置面板「本地改动」列表用） */
  static courseLevelList(termId: string): CourseOverride[] {
    const list: CourseOverride[] = CourseOverlay.load(termId);
    const out: CourseOverride[] = [];
    for (let i = 0; i < list.length; i++) {
      if (list[i].week === OVR_ALL_WEEKS) {
        out.push(list[i]);
      }
    }
    return out;
  }

  /** 把整门课覆盖还原成一行可读文案（设置面板展示用） */
  static courseLevelText(o: CourseOverride): string {
    if (o.type === OVR_HIDE) {
      return `${o.courseName} · 已删除`;
    }
    const parts: string[] = [];
    if (o.newName.length > 0 && o.newName !== o.courseName) {
      parts.push(`改名「${o.newName}」`);
    }
    if (o.newLocation.length > 0) {
      parts.push(`地点 ${o.newLocation}`);
    }
    const tc: string = o.newTeacher ?? '';
    if (tc.length > 0) {
      parts.push(`教师 ${tc}`);
    }
    if (o.toWeekday > 0 || o.toStart > 0) {
      const wd: string = o.toWeekday > 0 ? `周${o.toWeekday}` : '';
      const sec: string = o.toStart > 0 ? ` 第${o.toStart}-${o.toEnd > 0 ? o.toEnd : o.toStart}节` : '';
      parts.push(`${wd}${sec}`.trim());
    }
    const nw: number[] | undefined = o.newWeeks;
    if (nw !== undefined && nw.length > 0) {
      parts.push(`周次 ${CourseOverlay.weeksTextOf(nw)}周`);
    }
    return parts.length === 0 ? `${o.courseName} · 已编辑` : `${o.courseName} → ${parts.join('、')}`;
  }

  // ══════════ 单次 / 区间改动（设置面板「单次改动」）══════════

  /** 该学期所有单周 / 区间改动（week >= 1），按起始周升序 */
  static weekLevelList(termId: string): CourseOverride[] {
    const list: CourseOverride[] = CourseOverlay.load(termId);
    const out: CourseOverride[] = [];
    for (let i = 0; i < list.length; i++) {
      if (list[i].week !== OVR_ALL_WEEKS) {
        out.push(list[i]);
      }
    }
    out.sort((a: CourseOverride, b: CourseOverride) => a.week - b.week);
    return out;
  }

  /** 单次改动的一行文案：「第 7 周 周一 3-4 节 · 停课」 */
  static weekLevelText(o: CourseOverride): string {
    const names: string[] = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    const wd: number = o.weekday >= 1 && o.weekday <= 7 ? o.weekday : 1;
    const sec: string = o.startSection > 0
      ? (o.endSection > o.startSection ? ` ${o.startSection}-${o.endSection} 节` : ` 第 ${o.startSection} 节`)
      : '';
    const e: number = o.weekEnd ?? 0;
    const when: string = e > o.week ? `第 ${o.week}-${e} 周` : `第 ${o.week} 周`;
    return `${when} ${names[wd - 1]}${sec} · ${CourseOverlay.weekLevelAction(o)}`;
  }

  /** 一条改动做了什么（详情面板提示条 / 单次改动列表共用） */
  static weekLevelAction(o: CourseOverride): string {
    if (o.type === OVR_CANCEL) {
      return '停课';
    }
    if (o.type === OVR_ROOM) {
      return o.newLocation.length > 0 ? `换教室 → ${o.newLocation}` : '换教室';
    }
    if (o.type === OVR_RENAME) {
      return o.newName.length > 0 ? `改名 → ${o.newName}` : '改课名';
    }
    if (o.type === OVR_MOVE) {
      const names: string[] = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
      const w: number = o.toWeekday >= 1 && o.toWeekday <= 7 ? o.toWeekday : 1;
      const sec: string = o.toStart > 0 ? ` ${o.toStart}-${o.toEnd > 0 ? o.toEnd : o.toStart} 节` : '';
      return `换到 ${names[w - 1]}${sec}`;
    }
    const parts: string[] = [];
    if (o.newName.length > 0) {
      parts.push(`改名「${o.newName}」`);
    }
    if (o.newLocation.length > 0) {
      parts.push(`地点 ${o.newLocation}`);
    }
    const t: string = o.newTeacher ?? '';
    if (t.length > 0) {
      parts.push(`教师 ${t}`);
    }
    if (o.toWeekday > 0 || o.toStart > 0) {
      const names: string[] = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
      const w: number = o.toWeekday > 0 ? o.toWeekday : 1;
      const sec: string = o.toStart > 0 ? ` ${o.toStart}-${o.toEnd > 0 ? o.toEnd : o.toStart} 节` : '';
      parts.push(`${names[w - 1]}${sec}`);
    }
    return parts.length === 0 ? '已调整' : parts.join('、');
  }

  /** 撤销一条单次改动 */
  static removeWeekLevel(termId: string, id: string): void {
    CourseOverlay.removeById(termId, id);
  }

  /** 清空该学期全部单次改动（整门课级改动保留） */
  static clearWeekLevel(termId: string): void {
    const list: CourseOverride[] = CourseOverlay.load(termId);
    const out: CourseOverride[] = [];
    for (let i = 0; i < list.length; i++) {
      if (list[i].week === OVR_ALL_WEEKS) {
        out.push(list[i]);
      }
    }
    CourseOverlay.save(termId, out);
  }

  /** 用于 UI 判断派生的「调」角标 */
  static isDerived(c: CourseItem): boolean {
    return c.id.indexOf(OVR_ID_TAG) >= 0;
  }

  /**
   * 节假日派生停课（不落盘）。
   * 由内置节假日表 + 学期基线实时算出，每年更新节假日表后旧数据不用清洗。
   * 结果按「学期 + 开学日」缓存 —— 开学日一改就自然失效。
   */
  static holidayCancels(termId: string): CourseOverride[] {
    const term: TermInfo = TermBase.toTermInfo(TermBase.resolve(termId));
    if (term.startDate.length === 0 || term.totalWeeks <= 0) {
      return [];
    }
    if (CourseOverlay.hcTermId === termId && CourseOverlay.hcStart === term.startDate) {
      return CourseOverlay.hcList;
    }
    const out: CourseOverride[] = [];
    for (let w = 1; w <= term.totalWeeks; w++) {
      for (let wd = 1; wd <= 7; wd++) {
        const day: string = DateUtil.format(DateUtil.dateOfWeekDay(term, w, wd));
        if (SchoolCalendar.isHoliday(day)) {
          out.push({
            id: `${termId}|${w}|${OVR_WILDCARD}|${wd}|0`,
            termId: termId,
            week: w,
            courseId: OVR_WILDCARD,
            courseName: '',
            weekday: wd,
            startSection: 0,
            endSection: 0,
            type: OVR_CANCEL,
            toWeekday: 0,
            toStart: 0,
            toEnd: 0,
            newLocation: '',
            newName: '',
            note: '',
            createdAt: 0
          });
        }
      }
    }
    CourseOverlay.hcTermId = termId;
    CourseOverlay.hcStart = term.startDate;
    CourseOverlay.hcList = out;
    return out;
  }

  // ══════════ 导入课表 ══════════

  static loadShare(): ShareScheduleStore | null {
    const raw: string = DataStore.loadJSON(DataStore.KEY_SHARED_SCHEDULE);
    if (raw.length === 0) {
      return null;
    }
    try {
      return JSON.parse(raw) as ShareScheduleStore;
    } catch (e) {
      return null;
    }
  }

  static saveShare(s: ShareScheduleStore): void {
    DataStore.put(DataStore.KEY_SHARED_SCHEDULE, JSON.stringify(s));
  }

  static shareOn(): boolean {
    return DataStore.get(DataStore.KEY_SHARED_SCHEDULE_ON) === '1';
  }

  static setShareOn(on: boolean): void {
    DataStore.put(DataStore.KEY_SHARED_SCHEDULE_ON, on ? '1' : '0');
  }

  static clearShare(): void {
    DataStore.remove(DataStore.KEY_SHARED_SCHEDULE);
    DataStore.remove(DataStore.KEY_SHARED_SCHEDULE_ON);
  }

  // ══════════ 工具 ══════════

  /** 周次数组 → 紧凑文本：'1-8,10-16' */
  static weeksTextOf(weeks: number[]): string {
    if (weeks.length === 0) {
      return '';
    }
    const sorted: number[] = weeks.slice();
    sorted.sort((a: number, b: number) => a - b);
    const parts: string[] = [];
    let start: number = sorted[0];
    let prev: number = sorted[0];
    for (let i = 1; i < sorted.length; i++) {
      const w: number = sorted[i];
      if (w === prev + 1) {
        prev = w;
        continue;
      }
      parts.push(start === prev ? `${start}` : `${start}-${prev}`);
      start = w;
      prev = w;
    }
    parts.push(start === prev ? `${start}` : `${start}-${prev}`);
    return parts.join(',');
  }

  // ── 私有 ──

  /** 该记录的生效结束周（区间记录返回 weekEnd，单周记录返回 week） */
  static effEnd(o: CourseOverride): number {
    const e: number = o.weekEnd ?? 0;
    return e > o.week ? e : o.week;
  }

  /** 该记录是否覆盖第 w 周 */
  private static covers(o: CourseOverride, w: number): boolean {
    return o.week !== OVR_ALL_WEEKS && w >= o.week && w <= CourseOverlay.effEnd(o);
  }

  /**
   * 找出某课某周的覆盖。
   * 打分而不是「首个命中」：同一门课可能同时有「第 3 周单独例外」和「第 4-18 周沿用」两条，
   * 必须让更具体的那条赢。
   *   课程 id 命中 2000 分 > 「课名+星期+起始节次」回退 1000 分（抗教务重排）；
   *   精确单周 +500（比区间更具体）；区间起点越晚 +week（「第 10 周起」优先于「第 1 周起」）。
   */
  private static matchOne(list: CourseOverride[], c: CourseItem, week: number): CourseOverride | null {
    let best: CourseOverride | null = null;
    let bestScore: number = -1;
    const bid: string = CourseOverlay.baseId(c.id);
    for (let i = 0; i < list.length; i++) {
      const o: CourseOverride = list[i];
      if (o.week === OVR_ALL_WEEKS || !CourseOverlay.covers(o, week)) {
        continue;
      }
      let score: number = -1;
      if (o.courseId === bid) {
        score = 2000;
      } else if (o.courseId !== OVR_WILDCARD && o.courseName === c.name &&
        o.weekday === c.weekday && o.startSection === c.startSection) {
        score = 1000;
      }
      if (score < 0) {
        continue;
      }
      if (o.week === week) {
        score += 500;
      }
      score += o.week;
      if (score > bestScore) {
        bestScore = score;
        best = o;
      }
    }
    return best;
  }

  private static holidayHit(hols: CourseOverride[], c: CourseItem, week: number): boolean {
    for (let i = 0; i < hols.length; i++) {
      const o: CourseOverride = hols[i];
      if (o.week === week && o.weekday === c.weekday) {
        return true;
      }
    }
    return false;
  }

  /**
   * 整门课编辑：改显示字段。
   * id 必须保持不变（否则单周覆盖会失联）；weeks 允许替换 —— 单周覆盖用的是 raw 匹配，
   * 换完周次照样命中。
   */
  private static applyEdit(c: CourseItem, o: CourseOverride): CourseItem {
    const d: CourseItem = CourseOverlay.clone(c);
    // replaceAll：编辑面板传的是完整快照，空串代表「用户就是要清空」，不是「不修改」
    const all: boolean = o.replaceAll === true;
    if (o.newName.length > 0) {
      d.name = o.newName;
    }
    if (o.newLocation.length > 0 || all) {
      d.location = o.newLocation;
    }
    const teacher: string = o.newTeacher ?? '';
    if (teacher.length > 0 || all) {
      d.teacher = teacher;
    }
    if (o.toWeekday > 0) {
      d.weekday = o.toWeekday;
    }
    if (o.toStart > 0) {
      d.startSection = o.toStart;
      d.endSection = o.toEnd > 0 ? o.toEnd : o.toStart;
    }
    const nw: number[] | undefined = o.newWeeks;
    if (nw !== undefined && nw.length > 0) {
      d.weeks = nw.slice();
      d.weeksText = CourseOverlay.textOfWeeks(c, d.weeks);
    }
    return d;
  }

  /** 生成某一周的派生条目 */
  private static derive(c: CourseItem, o: CourseOverride, week: number): CourseItem {
    const d: CourseItem = CourseOverlay.clone(c);
    d.id = `${c.id}${OVR_ID_TAG}${week}`;
    d.weeks = [week];
    d.weeksText = CourseOverlay.textOfWeeks(c, [week]);
    if (o.type === OVR_MOVE) {
      if (o.toWeekday > 0) {
        d.weekday = o.toWeekday;
      }
      if (o.toStart > 0) {
        d.startSection = o.toStart;
        d.endSection = o.toEnd > 0 ? o.toEnd : o.toStart;
      }
      if (o.newLocation.length > 0) {
        d.location = o.newLocation;
      }
    } else if (o.type === OVR_ROOM) {
      if (o.newLocation.length > 0) {
        d.location = o.newLocation;
      }
    } else if (o.type === OVR_RENAME) {
      if (o.newName.length > 0) {
        d.name = o.newName;
      }
    } else if (o.type === OVR_EDIT) {
      // 单周编辑：叠加在整门课编辑之上（apply 先 applyEdit 再 derive，字段天然是「后写者赢」）
      if (o.newName.length > 0) {
        d.name = o.newName;
      }
      if (o.newLocation.length > 0) {
        d.location = o.newLocation;
      }
      const t: string = o.newTeacher ?? '';
      if (t.length > 0) {
        d.teacher = t;
      }
      if (o.toWeekday > 0) {
        d.weekday = o.toWeekday;
      }
      if (o.toStart > 0) {
        d.startSection = o.toStart;
        d.endSection = o.toEnd > 0 ? o.toEnd : o.toStart;
      }
    }
    return d;
  }

  /** 复制并替换 weeks（原对象被多处共享，绝不能就地改） */
  private static withWeeks(c: CourseItem, weeks: number[]): CourseItem {
    const d: CourseItem = CourseOverlay.clone(c);
    d.weeks = weeks;
    d.weeksText = CourseOverlay.textOfWeeks(c, weeks);
    return d;
  }

  /**
   * 逐字段复制 CourseItem。
   * ArkTS 严格模式下对象展开（{...c}）不可用，必须老实写全 —— 别改成展开语法。
   */
  private static clone(c: CourseItem): CourseItem {
    return {
      id: c.id,
      name: c.name,
      teacher: c.teacher,
      location: c.location,
      weekday: c.weekday,
      startSection: c.startSection,
      endSection: c.endSection,
      weeks: c.weeks.slice(),
      weeksText: c.weeksText,
      courseType: c.courseType,
      credit: c.credit,
      colorIndex: c.colorIndex,
      noSchedule: c.noSchedule
    };
  }

  /**
   * 重算 weeksText，并保留原课的「单周/双周」语义。
   * 教务原文形如 '1-16周' / '1-15周(单)'，本函数产出同样风格，避免详情面板突然变成另一种写法。
   */
  private static textOfWeeks(c: CourseItem, weeks: number[]): string {
    if (weeks.length === 0) {
      return '';
    }
    const range: string = CourseOverlay.weeksTextOf(weeks);
    let allOdd: boolean = c.weeks.length > 0;
    let allEven: boolean = c.weeks.length > 0;
    for (let i = 0; i < c.weeks.length; i++) {
      if (c.weeks[i] % 2 === 0) {
        allOdd = false;
      } else {
        allEven = false;
      }
    }
    if (weeks.length > 1 && allOdd) {
      return `${range}周(单)`;
    }
    if (weeks.length > 1 && allEven) {
      return `${range}周(双)`;
    }
    return `${range}周`;
  }
}
