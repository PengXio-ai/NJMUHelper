/**
 * 本机新建的课程 —— 教务课表里没有、用户自己加的课（补课、旁听、自习、社团）
 *
 * ── 为什么单独存 ──
 * 1. `KEY_COURSES` 是教务缓存，「查询识别课表」会整份覆盖，往里塞自定义课等于写完就丢；
 * 2. 覆盖层（CourseOverlay）只能「变换已有条目」，表达不了「凭空多一节」；
 * 3. 备份/恢复要能一起带走，所以用独立的 key 并登记进 `DataStore.BACKUP_KEYS`。
 *
 * ── 设计约束（改动前必读）──
 * 1. **只依赖 Models / DataStore**，禁止 import CourseOverlay（会成环：
 *    CourseOverlay → LocalCourse → CourseOverlay），桌面卡片的独立渲染进程会因此静默崩掉。
 *    因此周次文案在本文件内自己算，不借用 CourseOverlay.weeksTextOf。
 * 2. id 形如 `local#<ts>`，**绝不能含 `#ov` 子串** —— `CourseOverlay.isDerived()` 靠 `#ov`
 *    判断「调课派生条目」，含了会被误打上「调」角标、并被当成本周调课结果。
 * 3. `load()` 直接返回内部数组（零分配，apply 每分钟调用）。调用方只读，绝不能就地改。
 */
import { CourseItem } from '../model/Models';
import { DataStore } from './DataStore';

/** 本地课程 id 前缀 */
const ID_PREFIX: string = 'local#';

export class LocalCourse {
  /** 版本号：任何写入自增，供 CourseOverlay 的合并缓存失效 */
  static rev: number = 0;

  private static mem: Record<string, CourseItem[]> | null = null;
  private static memRev: number = -1;

  private static allMap(): Record<string, CourseItem[]> {
    if (LocalCourse.mem !== null && LocalCourse.memRev === LocalCourse.rev) {
      return LocalCourse.mem;
    }
    const raw: string = DataStore.loadJSON(DataStore.KEY_LOCAL_COURSES);
    let map: Record<string, CourseItem[]> = {};
    if (raw.length > 0) {
      try {
        map = JSON.parse(raw) as Record<string, CourseItem[]>;
      } catch (e) {
        map = {};
      }
    }
    LocalCourse.mem = map;
    LocalCourse.memRev = LocalCourse.rev;
    return map;
  }

  private static flush(map: Record<string, CourseItem[]>): void {
    LocalCourse.rev += 1;
    LocalCourse.mem = map;
    LocalCourse.memRev = LocalCourse.rev;
    DataStore.put(DataStore.KEY_LOCAL_COURSES, JSON.stringify(map));
  }

  /** 某学期的本地课程（无则空数组；返回值只读） */
  static load(termId: string): CourseItem[] {
    const list: CourseItem[] | undefined = LocalCourse.allMap()[termId];
    return list === undefined ? [] : list;
  }

  static isLocal(id: string): boolean {
    return id.startsWith(ID_PREFIX);
  }

  /** 生成一个新 id（时间戳 + 序号，避免同一毫秒连加两门课撞 id） */
  static newId(): string {
    const ts: number = Date.now();
    return `${ID_PREFIX}${ts}${Math.floor(Math.random() * 900 + 100)}`;
  }

  static add(termId: string, c: CourseItem): void {
    const map: Record<string, CourseItem[]> = LocalCourse.allMap();
    const list: CourseItem[] = (map[termId] ?? []).slice();
    list.push(c);
    map[termId] = list;
    LocalCourse.flush(map);
  }

  /** 按 id 替换（编辑本地课程走这里，不写覆盖层） */
  static update(termId: string, c: CourseItem): void {
    const map: Record<string, CourseItem[]> = LocalCourse.allMap();
    const list: CourseItem[] = (map[termId] ?? []).slice();
    let hit: boolean = false;
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === c.id) {
        list[i] = c;
        hit = true;
        break;
      }
    }
    if (!hit) {
      list.push(c);
    }
    map[termId] = list;
    LocalCourse.flush(map);
  }

  static remove(termId: string, id: string): void {
    const map: Record<string, CourseItem[]> = LocalCourse.allMap();
    const list: CourseItem[] = map[termId] ?? [];
    const out: CourseItem[] = [];
    for (let i = 0; i < list.length; i++) {
      if (list[i].id !== id) {
        out.push(list[i]);
      }
    }
    if (out.length !== list.length) {
      map[termId] = out;
      LocalCourse.flush(map);
    }
  }

  static clearTerm(termId: string): void {
    const map: Record<string, CourseItem[]> = LocalCourse.allMap();
    if ((map[termId] ?? []).length > 0) {
      map[termId] = [];
      LocalCourse.flush(map);
    }
  }

  /** 周次数组 → 紧凑文案：'1-16周' / '1-15周(单)'（与教务原文风格一致） */
  static weeksText(weeks: number[]): string {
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
    const range: string = parts.join(',');
    if (sorted.length > 1 && sorted.every((w: number) => w % 2 === 1)) {
      return `${range}周(单)`;
    }
    if (sorted.length > 1 && sorted.every((w: number) => w % 2 === 0)) {
      return `${range}周(双)`;
    }
    return `${range}周`;
  }
}
