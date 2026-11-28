/**
 * 课表口令编解码（跨设备分享课表）
 *
 * ── 为什么不用图片/链接 ──
 * 图片只能看不能导入；链接要服务器。口令是纯文本：可以微信发、备忘录存、
 * 断网也能抄，接收方粘进「导入课表」就能还原整份课表（含周次、单双周、教师、地点）。
 *
 * ── 格式（行式纯文本，可直接肉眼读）──
 *   NJMU-SCHED-1              ← 魔数 + 版本
 *   T|<学期 id>|<学期名>
 *   C|课名|教师|地点|星期|起始节|结束节|周次|课程性质|学分
 *   ...
 *   #ab12                     ← 校验和（djb2 变体，base36 四位）
 *
 * 约定：
 *  1. `|` 是唯一分隔符，字段内的 `|` 与换行在编码时替换成空格（语义无损，课程名不会有竖线）；
 *  2. `星期 = 0` 表示「无固定时间课程」，解码时置 noSchedule = true；
 *  3. 周次用紧凑区间写：`1-8,10-16`，解码时展开成数组；
 *  4. 校验和不通过一律拒绝导入 —— 微信转发经常把长文本截断，
 *     半个课表导入成功比导入失败更糟（会静默覆盖掉原课表）。
 *
 * 本文件只依赖 Models，可被卡片渲染进程安全引用。
 */

import { CourseItem, TermInfo } from '../model/Models';

/** 魔数 + 版本号（改格式必须改这里，老口令会以「版本不符」被拒） */
export const SCHED_PREFIX: string = 'NJMU-SCHED-1';

/** 成功 */
export const CODE_OK: string = 'ok';
/** 空文本 */
export const CODE_EMPTY: string = 'empty';
/** 不是课表口令 */
export const CODE_PREFIX: string = 'prefix';
/** 校验失败（多半被截断） */
export const CODE_CHECKSUM: string = 'checksum';
/** 口令里没有课程 */
export const CODE_COURSES: string = 'noCourse';
/** 某行字段损坏 */
export const CODE_LINE: string = 'line';

/** 上限：防止恶意/损坏口令把内存撑爆 */
const MAX_COURSES: number = 300;
const MAX_WEEK: number = 60;

export interface DecodeResult {
  /** CODE_OK 或错误码 */
  code: string;
  /** 可直接上屏的中文提示 */
  message: string;
  termId: string;
  termLabel: string;
  courses: CourseItem[];
}

export class ScheduleCodec {
  /**
   * 导出前把「调课派生条目」还原成原始课表。
   *
   * 页面拿到的课表是经 CourseOverlay.apply 处理过的：某周被停课/调课后，
   * 原课只保留剩余周次，另有一条 id 形如 `原id#ov12`、weeks=[12] 的派生条目。
   * 若直接编码，对方拿到的会是「这门课只剩几周」的残缺课表。
   * 这里按 `#ov` 前缀归并回同一门课、合并周次 —— 分享出去的是干净的原课表，
   * 自己的停课/调课属于私人安排，不随课表外传。
   */
  static forShare(list: CourseItem[]): CourseItem[] {
    const map: Map<string, CourseItem> = new Map<string, CourseItem>();
    const order: string[] = [];
    for (let i: number = 0; i < list.length; i++) {
      const c: CourseItem = list[i];
      const key: string = c.id.split('#ov')[0];
      const hit: CourseItem | undefined = map.get(key);
      if (hit === undefined) {
        const d: CourseItem = ScheduleCodec.copyOf(c);
        d.id = key;
        map.set(key, d);
        order.push(key);
        continue;
      }
      if (c.noSchedule || hit.noSchedule) {
        continue;
      }
      // 合并周次（并集，去重升序）
      const seen: number[] = hit.weeks.slice();
      for (let j: number = 0; j < c.weeks.length; j++) {
        if (!seen.includes(c.weeks[j])) {
          seen.push(c.weeks[j]);
        }
      }
      seen.sort((a: number, b: number) => a - b);
      hit.weeks = seen;
      hit.weeksText = `${ScheduleCodec.compactWeeks(seen)}周`;
    }
    const out: CourseItem[] = [];
    for (let i: number = 0; i < order.length; i++) {
      const item: CourseItem | undefined = map.get(order[i]);
      if (item !== undefined) {
        out.push(item);
      }
    }
    return out;
  }

  /** 把整份课表编码成口令文本 */
  static encode(term: TermInfo, courses: CourseItem[]): string {
    const list: CourseItem[] = ScheduleCodec.forShare(courses);
    const lines: string[] = [];
    lines.push(SCHED_PREFIX);
    lines.push(`T|${ScheduleCodec.clean(term.id)}|${ScheduleCodec.clean(term.label)}`);
    for (let i: number = 0; i < list.length && i < MAX_COURSES; i++) {
      const c: CourseItem = list[i];
      const wd: number = c.noSchedule ? 0 : c.weekday;
      const weeks: string = ScheduleCodec.compactWeeks(c.noSchedule ? [] : c.weeks);
      const parts: string[] = [
        'C',
        ScheduleCodec.clean(c.name),
        ScheduleCodec.clean(c.teacher),
        ScheduleCodec.clean(c.location),
        `${wd}`,
        `${c.startSection}`,
        `${c.endSection}`,
        weeks,
        ScheduleCodec.clean(c.courseType),
        `${c.credit}`
      ];
      lines.push(parts.join('|'));
    }
    const body: string = lines.join('\n');
    return `${body}\n#${ScheduleCodec.checksum(body)}`;
  }

  /** 解析口令；任何异常都转成错误码 + 中文提示，不抛 */
  static decode(text: string): DecodeResult {
    const fail = (code: string, message: string): DecodeResult => {
      return { code: code, message: message, termId: '', termLabel: '', courses: [] };
    };
    const rawIn: string = text === null || text === undefined ? '' : text;
    // 去掉 \r：微信/记事本转发的文本常带 CRLF，留着会让校验和整段对不上
    const raw: string = rawIn.replace(/\r/g, '').trim();
    if (raw.length === 0) {
      return fail(CODE_EMPTY, '口令为空，请先粘贴他分享的课表口令');
    }
    // 容错：微信粘贴可能带前后说明文字，从魔数所在行开始截取
    let start: number = raw.indexOf(SCHED_PREFIX);
    if (start < 0) {
      return fail(CODE_PREFIX, '这不是课表口令（缺少 NJMU-SCHED 标识）');
    }
    const body: string = raw.substring(start);
    const all: string[] = body.split('\n');
    // 校验和：最后一条非空行必须是 #xxxx
    let lastIdx: number = all.length - 1;
    while (lastIdx > 0 && all[lastIdx].trim().length === 0) {
      lastIdx--;
    }
    const tail: string = all[lastIdx].trim();
    if (!tail.startsWith('#')) {
      return fail(CODE_CHECKSUM, '口令不完整（可能转发时被截断）');
    }
    const payload: string = all.slice(0, lastIdx).join('\n');
    if (ScheduleCodec.checksum(payload) !== tail.substring(1)) {
      return fail(CODE_CHECKSUM, '口令校验失败（可能转发时被截断，请让对方重发整条）');
    }

    let termId: string = '';
    let termLabel: string = '';
    const courses: CourseItem[] = [];
    let lineNo: number = 0;
    for (let i: number = 0; i < lastIdx; i++) {
      const line: string = all[i].trim();
      if (line.length === 0 || line === SCHED_PREFIX) {
        continue;
      }
      lineNo++;
      const f: string[] = line.split('|');
      if (f[0] === 'T') {
        if (f.length < 2) {
          return fail(CODE_LINE, `第 ${lineNo} 行（学期行）格式错误`);
        }
        termId = f[1] ?? '';
        termLabel = f.length > 2 ? f[2] : '';
        continue;
      }
      if (f[0] !== 'C') {
        continue; // 未知行忽略，便于以后加字段时向下兼容
      }
      if (f.length < 10) {
        return fail(CODE_LINE, `第 ${lineNo} 行（课程行）格式错误`);
      }
      const wd: number = ScheduleCodec.intOf(f[4]);
      const startSec: number = ScheduleCodec.intOf(f[5]);
      const endSec: number = ScheduleCodec.intOf(f[6]);
      const weeks: number[] = ScheduleCodec.expandWeeks(f[7]);
      const noSchedule: boolean = wd <= 0 || weeks.length === 0;
      courses.push({
        id: `imp-${courses.length}-${wd}-${startSec}`,
        name: f[1],
        teacher: f[2],
        location: f[3],
        weekday: noSchedule ? 0 : wd,
        startSection: startSec,
        endSection: endSec > 0 ? endSec : startSec,
        weeks: weeks,
        weeksText: weeks.length > 0 ? `${ScheduleCodec.compactWeeks(weeks)}周` : '',
        courseType: f[8],
        credit: ScheduleCodec.numOf(f[9]),
        colorIndex: 0,
        noSchedule: noSchedule
      });
      if (courses.length >= MAX_COURSES) {
        break;
      }
    }
    if (courses.length === 0) {
      return fail(CODE_COURSES, '口令里没有任何课程');
    }
    return {
      code: CODE_OK,
      message: `导入成功：${courses.length} 门课`,
      termId: termId,
      termLabel: termLabel,
      courses: courses
    };
  }

  /** 周次数组 → 紧凑区间文本：'1-8,10-16' */
  static compactWeeks(weeks: number[]): string {
    if (weeks.length === 0) {
      return '';
    }
    const sorted: number[] = weeks.slice();
    sorted.sort((a: number, b: number) => a - b);
    const parts: string[] = [];
    let start: number = sorted[0];
    let prev: number = sorted[0];
    for (let i: number = 1; i < sorted.length; i++) {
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

  /** 紧凑区间文本 → 周次数组（容错：非法片段跳过） */
  static expandWeeks(text: string): number[] {
    const out: number[] = [];
    const t: string = text === null || text === undefined ? '' : text.trim();
    if (t.length === 0) {
      return out;
    }
    const segs: string[] = t.split(',');
    for (let i: number = 0; i < segs.length; i++) {
      const seg: string = segs[i].trim();
      if (seg.length === 0) {
        continue;
      }
      const dash: number = seg.indexOf('-');
      if (dash < 0) {
        const v: number = Number.parseInt(seg, 10);
        if (!isNaN(v) && v >= 1 && v <= MAX_WEEK) {
          out.push(v);
        }
        continue;
      }
      const a: number = Number.parseInt(seg.substring(0, dash), 10);
      const b: number = Number.parseInt(seg.substring(dash + 1), 10);
      if (isNaN(a) || isNaN(b) || b < a) {
        continue;
      }
      const from: number = a < 1 ? 1 : a;
      const to: number = b > MAX_WEEK ? MAX_WEEK : b;
      for (let w: number = from; w <= to; w++) {
        out.push(w);
      }
    }
    out.sort((a: number, b: number) => a - b);
    return out;
  }

  /** djb2 变体，base36 取四位（够挡截断，不需要抗攻击） */
  static checksum(payload: string): string {
    let h: number = 5381;
    for (let i: number = 0; i < payload.length; i++) {
      h = ((h << 5) + h + payload.charCodeAt(i)) & 0x7FFFFFFF;
    }
    const s: string = h.toString(36);
    return s.length >= 4 ? s.substring(0, 4) : s.padStart(4, '0');
  }

  /** 逐字段复制 CourseItem（ArkTS 严格模式禁用对象展开语法） */
  private static copyOf(c: CourseItem): CourseItem {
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

  /** 去掉会破坏行/字段结构的字符 */
  private static clean(v: string): string {
    if (v === null || v === undefined) {
      return '';
    }
    return v.replace(/[|\r\n]/g, ' ').trim();
  }

  private static intOf(v: string): number {
    const n: number = Number.parseInt(v ?? '', 10);
    return isNaN(n) ? 0 : n;
  }

  private static numOf(v: string): number {
    const n: number = Number.parseFloat(v ?? '');
    return isNaN(n) ? 0 : n;
  }
}
