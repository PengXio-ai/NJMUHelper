/**
 * 考试覆盖层 —— 全工程唯一的「考试增 / 删 / 改」数据入口
 *
 * ── 为什么需要它 ──
 * 教务的「考试查询」只反映教务系统里登记过的考试。现实中这几种情况很常见：
 *   ① 老师口头通知的随堂测 / 补考，教务根本不录；
 *   ② 教务把教室或时间录错了，要等一两周才改（甚至不改）；
 *   ③ 已经考完的老数据赖在列表里，把「待考」统计撑虚。
 * 以前只能干等。这里给用户一层「本地覆盖」，与教务缓存完全隔离。
 *
 * ── 设计约束（改动前必读）──
 * 1. **只依赖 Models / DataStore / DateUtil**，禁止 import AppState / JwApi / I18n / ArkUI。
 *    桌面卡片的独立渲染进程（EntryFormAbility → FormDataBuilder）要读考试数据，
 *    任何 UI 或会话依赖都会把它拖死（同 CourseOverlay 的约束）。
 * 2. **绝不写教务缓存键**（`cache_exams_v2_<termId>` / `cache_exams`）。
 *    否则教务一刷新就把用户改的内容整份盖掉，「改了没效果」的老 bug 会重演。
 * 3. **`apply()` 必须幂等**。它既在写入缓存前调用（让桌面卡片/首页直接拿到合并结果），
 *    也在读取时调用；重复执行只能得到同一结果 —— 所以自建考试按 id 去重后再追加，
 *    删除按 id 过滤，修改按 id 覆盖，全部天然幂等。
 * 4. **无覆盖时原样返回入参**（同一数组引用）。首页/桌面卡片每秒都会读，不能每次都分配新数组，
 *    否则 ForEach 的 key 全变、整页重建。
 * 5. 不改 `ExamItem` 接口（新增字段要同步改混淆 keep 名单，收益与风险不对等）。
 *    「这是用户自建的一条」用 **id 前缀 `local-`** 表达，读代码的人一眼能看出。
 */

import { ExamItem } from '../model/Models';
import { DataStore } from './DataStore';
import { DateUtil } from './DateUtil';

/** 自建考试的 id 前缀（判定 + 视觉标记都靠它） */
export const EXAM_LOCAL_PREFIX: string = 'local-';

/** 对教务考试的一条改动（deleted=true 表示用户把它隐藏了） */
export interface ExamPatch {
  /** 原教务考试的 id（匹配锚点，教务刷新后依然有效） */
  id: string;
  /** 是否已隐藏（软删除：留着记录才能「恢复」） */
  deleted: boolean;
  /** 修改后的完整内容；deleted=true 时为 null */
  item: ExamItem | null;
  /** 最后修改时间（排查用，不参与展示） */
  updatedAt: number;
}

const KEY_CUSTOM_BASE: string = 'exam_custom_v1_';
const KEY_PATCH_BASE: string = 'exam_patch_v1_';
/** id 自增序号：同一毫秒内连点两次「保存」也不会撞 id */
let idSeq: number = 0;

export class ExamOverlay {
  /**
   * 当前学期 id。
   * 直接从 DataStore 读（键 `current_term_id` 与 AppState.term.id 同源）——
   * 本文件不能 import AppState，桌面卡片的独立渲染进程会被会话依赖拖死。
   */
  static activeTermId(): string {
    return DataStore.get(DataStore.KEY_DS_TERM);
  }

  /** 按当前学期叠加覆盖层（首页 / 桌面卡片这类「不知道自己属于哪个学期」的调用方用） */
  static applyActive(list: ExamItem[]): ExamItem[] {
    return ExamOverlay.apply(ExamOverlay.activeTermId(), list);
  }

  /** 是否为用户自建的考试 */
  static isCustom(item: ExamItem): boolean {
    return item.id.indexOf(EXAM_LOCAL_PREFIX) === 0;
  }

  /** 生成自建考试 id（前缀 + 时间 + 序号，稳定且可读） */
  static newId(): string {
    idSeq++;
    return `${EXAM_LOCAL_PREFIX}${Date.now()}-${idSeq}`;
  }

  private static customKey(termId: string): string {
    return `${KEY_CUSTOM_BASE}${termId}`;
  }

  private static patchKey(termId: string): string {
    return `${KEY_PATCH_BASE}${termId}`;
  }

  /** 某学期的自建考试（按日期排序，坏数据静默丢弃） */
  static customList(termId: string): ExamItem[] {
    if (termId.length === 0) {
      return [];
    }
    const raw: string = DataStore.loadJSON(ExamOverlay.customKey(termId));
    if (raw.length === 0) {
      return [];
    }
    try {
      const list: ExamItem[] = JSON.parse(raw) as ExamItem[];
      list.sort((a: ExamItem, b: ExamItem) => DateUtil.parse(a.date).getTime() - DateUtil.parse(b.date).getTime());
      return list;
    } catch (e) {
      return [];
    }
  }

  /** 某学期的改动记录 */
  static patchList(termId: string): ExamPatch[] {
    if (termId.length === 0) {
      return [];
    }
    const raw: string = DataStore.loadJSON(ExamOverlay.patchKey(termId));
    if (raw.length === 0) {
      return [];
    }
    try {
      return JSON.parse(raw) as ExamPatch[];
    } catch (e) {
      return [];
    }
  }

  private static saveCustomList(termId: string, list: ExamItem[]): void {
    if (list.length === 0) {
      DataStore.remove(ExamOverlay.customKey(termId));
      return;
    }
    DataStore.put(ExamOverlay.customKey(termId), JSON.stringify(list));
  }

  private static savePatchList(termId: string, list: ExamPatch[]): void {
    if (list.length === 0) {
      DataStore.remove(ExamOverlay.patchKey(termId));
      return;
    }
    DataStore.put(ExamOverlay.patchKey(termId), JSON.stringify(list));
  }

  /**
   * 把覆盖层叠加到教务列表上（**幂等**，无覆盖时原样返回入参）。
   * 顺序：剔隐藏 → 套修改 → 追加自建 → 按日期排序。
   */
  static apply(termId: string, list: ExamItem[]): ExamItem[] {
    if (termId.length === 0) {
      return list;
    }
    const patches: ExamPatch[] = ExamOverlay.patchList(termId);
    const customs: ExamItem[] = ExamOverlay.customList(termId);
    if (patches.length === 0 && customs.length === 0) {
      return list;
    }
    // 隐藏集合 + 修改字典
    const hidden: Set<string> = new Set<string>();
    const edited: Map<string, ExamItem> = new Map<string, ExamItem>();
    for (let i = 0; i < patches.length; i++) {
      const p: ExamPatch = patches[i];
      if (p.deleted) {
        hidden.add(p.id);
      } else if (p.item !== null) {
        edited.set(p.id, p.item);
      }
    }
    const out: ExamItem[] = [];
    const seen: Set<string> = new Set<string>();
    for (let i = 0; i < list.length; i++) {
      const it: ExamItem = list[i];
      if (hidden.has(it.id)) {
        continue;
      }
      const ov: ExamItem | undefined = edited.get(it.id);
      out.push(ov === undefined ? it : ov);
      seen.add(it.id);
    }
    // 追加自建：按 id 去重 —— 写入缓存前已经合过一次，这里再合不能变两条
    for (let i = 0; i < customs.length; i++) {
      const c: ExamItem = customs[i];
      if (hidden.has(c.id) || seen.has(c.id)) {
        continue;
      }
      out.push(c);
      seen.add(c.id);
    }
    out.sort((a: ExamItem, b: ExamItem) => DateUtil.parse(a.date).getTime() - DateUtil.parse(b.date).getTime());
    return out;
  }

  /** 取某场教务考试的改动（无则 null） */
  static patchOf(termId: string, id: string): ExamPatch | null {
    const list: ExamPatch[] = ExamOverlay.patchList(termId);
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === id) {
        return list[i];
      }
    }
    return null;
  }

  /** 某场考试是否被用户改过（详情页据此显示「已修改」角标与「恢复原样」） */
  static isEdited(termId: string, id: string): boolean {
    const p: ExamPatch | null = ExamOverlay.patchOf(termId, id);
    return p !== null && !p.deleted;
  }

  /**
   * 保存一场考试（新建 / 修改统一入口）。
   * @param termId 学期
   * @param origin 原始条目；null = 新建
   * @param item   保存后的内容（id 由本方法决定）
   * @returns 真正落库的 ExamItem（新建时带上了生成的 id）
   */
  static save(termId: string, origin: ExamItem | null, item: ExamItem): ExamItem {
    const out: ExamItem = {
      id: item.id.length > 0 ? item.id : ExamOverlay.newId(),
      courseName: item.courseName,
      date: item.date,
      timeRange: item.timeRange,
      location: item.location,
      seat: item.seat,
      examType: item.examType,
      teacher: item.teacher
    };
    // ── 自建考试：直接改自建表 ──
    if (origin === null || ExamOverlay.isCustom(origin)) {
      const list: ExamItem[] = ExamOverlay.customList(termId);
      let replaced: boolean = false;
      for (let i = 0; i < list.length; i++) {
        if (list[i].id === out.id) {
          list[i] = out;
          replaced = true;
          break;
        }
      }
      if (!replaced) {
        list.push(out);
      }
      list.sort((a: ExamItem, b: ExamItem) => DateUtil.parse(a.date).getTime() - DateUtil.parse(b.date).getTime());
      ExamOverlay.saveCustomList(termId, list);
      return out;
    }
    // ── 教务考试：写改动记录（不动教务缓存） ──
    const patches: ExamPatch[] = ExamOverlay.patchList(termId);
    let found: boolean = false;
    for (let i = 0; i < patches.length; i++) {
      if (patches[i].id === out.id) {
        patches[i] = { id: out.id, deleted: false, item: out, updatedAt: Date.now() };
        found = true;
        break;
      }
    }
    if (!found) {
      patches.push({ id: out.id, deleted: false, item: out, updatedAt: Date.now() });
    }
    ExamOverlay.savePatchList(termId, patches);
    return out;
  }

  /** 删除一场考试（自建 → 真删；教务 → 写隐藏记录，可恢复） */
  static remove(termId: string, item: ExamItem): void {
    if (ExamOverlay.isCustom(item) || item.id.indexOf(EXAM_LOCAL_PREFIX) === 0) {
      const list: ExamItem[] = ExamOverlay.customList(termId);
      const left: ExamItem[] = [];
      for (let i = 0; i < list.length; i++) {
        if (list[i].id !== item.id) {
          left.push(list[i]);
        }
      }
      ExamOverlay.saveCustomList(termId, left);
      return;
    }
    const patches: ExamPatch[] = ExamOverlay.patchList(termId);
    let found: boolean = false;
    for (let i = 0; i < patches.length; i++) {
      if (patches[i].id === item.id) {
        patches[i] = { id: item.id, deleted: true, item: null, updatedAt: Date.now() };
        found = true;
        break;
      }
    }
    if (!found) {
      patches.push({ id: item.id, deleted: true, item: null, updatedAt: Date.now() });
    }
    ExamOverlay.savePatchList(termId, patches);
  }

  /** 撤销某场教务考试的改动 / 隐藏（恢复原样） */
  static revert(termId: string, id: string): void {
    const patches: ExamPatch[] = ExamOverlay.patchList(termId);
    const left: ExamPatch[] = [];
    for (let i = 0; i < patches.length; i++) {
      if (patches[i].id !== id) {
        left.push(patches[i]);
      }
    }
    ExamOverlay.savePatchList(termId, left);
  }

  /** 被隐藏的教务考试数量（列表底部的「恢复」入口据此显隐） */
  static hiddenCount(termId: string): number {
    const patches: ExamPatch[] = ExamOverlay.patchList(termId);
    let n: number = 0;
    for (let i = 0; i < patches.length; i++) {
      if (patches[i].deleted) {
        n++;
      }
    }
    return n;
  }

  /** 恢复全部被隐藏的教务考试（改动记录保留，仍生效） */
  static restoreHidden(termId: string): number {
    const patches: ExamPatch[] = ExamOverlay.patchList(termId);
    const left: ExamPatch[] = [];
    let n: number = 0;
    for (let i = 0; i < patches.length; i++) {
      if (patches[i].deleted) {
        n++;
      } else {
        left.push(patches[i]);
      }
    }
    ExamOverlay.savePatchList(termId, left);
    return n;
  }

  /** 清空全部覆盖数据（退出登录 / 清缓存时调用，避免串账号） */
  static clearAll(): void {
    DataStore.removeByPrefix(KEY_CUSTOM_BASE);
    DataStore.removeByPrefix(KEY_PATCH_BASE);
  }

  /** 某学期自建考试数量 */
  static customCount(termId: string): number {
    return ExamOverlay.customList(termId).length;
  }
}
