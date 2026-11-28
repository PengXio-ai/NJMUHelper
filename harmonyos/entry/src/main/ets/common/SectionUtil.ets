/**
 * 节次工具：按课程表配置（节数 + 每节课时间）解析实际作息时间表。
 * - 未自定义（配置为空）时使用内置默认作息（Const.SECTIONS）；
 * - 自定义时按 "HH:MM-HH:MM" 逗号分隔解析；节数以 sectionCount 为准。
 * 供课程表时间轴、格子时间文本与设置面板共用。
 */
import { SectionTime, Const } from './Constants';
import { ScheduleConfig } from './ScheduleConfig';
import { DataStore } from './DataStore';
import { T } from './I18n';

export class SectionUtil {
  /** 节次表缓存 key = `节数|自定义作息串`（见 list()） */
  private static listKey: string = '';
  /** 节次表缓存值（只读共享：调用方只遍历，不会就地改） */
  private static listMemo: SectionTime[] = [];

  /** 解析单节时间 "HH:MM-HH:MM" → [start, end]；非法（含起止颠倒）返回 null */
  private static parseOne(text: string): string[] | null {
    const t: string = text.trim();
    const i: number = t.indexOf('-');
    if (i <= 0) {
      return null;
    }
    const start: string = t.substring(0, i).trim();
    const end: string = t.substring(i + 1).trim();
    if (!SectionUtil.isTime(start) || !SectionUtil.isTime(end)) {
      return null;
    }
    // 起止颠倒（如 10:00-08:00）会让 CoursePlan 算出负时长、提醒排到过去，
    // 之前这种配置会被当成合法值一路带下去，这里直接判非法、回落默认作息。
    if (SectionUtil.textMinutes(start) >= SectionUtil.textMinutes(end)) {
      return null;
    }
    return [start, end];
  }

  /** "HH:MM" → 分钟数；非法返回 -1 */
  private static textMinutes(t: string): number {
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

  /** 是否为合法的 HH:MM 时间 */
  static isTime(t: string): boolean {
    const m: RegExpMatchArray | null = t.match(new RegExp('^([0-1][0-9]|2[0-3]):([0-5][0-9])$'));
    return m !== null;
  }

  /** 当前配置下的节次总数（1~15；实现收敛到 ScheduleConfig.sectionCountOf 单一来源） */
  static count(cfg: ScheduleConfig): number {
    return cfg.sectionCountOf();
  }

  /**
   * 当前配置下的节次时间表（长度 = count）
   * 自定义项缺失时，对应节次回落到内置默认值（不足部分按 45 分钟顺延推算）
   */
  static list(cfg: ScheduleConfig): SectionTime[] {
    const n: number = SectionUtil.count(cfg);
    // 缓存命中直接返回同一实例。list() 是渲染热路径：课表页单帧内被调用 8 次以上
    // （时间条 1 次 + 每个日列 1 次），设置面板、提醒排程、桌面卡片装配也各自调用；
    // 每次重算要 split 一次 + 每节两次正则（20 节 = 40 次 RegExp 构造）。
    // 缓存后 ForEach 的数据源引用也稳定，diff 少一轮。
    const key: string = `${n}|${cfg.sectionTimeText}`;
    if (key === SectionUtil.listKey && SectionUtil.listMemo.length === n) {
      return SectionUtil.listMemo;
    }
    const custom: string[] = cfg.sectionTimeText.length > 0 ? cfg.sectionTimeText.split(',') : [];
    const out: SectionTime[] = [];
    for (let i = 0; i < n; i++) {
      let start: string = '';
      let end: string = '';
      if (i < custom.length) {
        const p: string[] | null = SectionUtil.parseOne(custom[i]);
        if (p !== null) {
          start = p[0];
          end = p[1];
        }
      }
      if (start.length === 0) {
        if (i < Const.SECTIONS.length) {
          start = Const.SECTIONS[i].start;
          end = Const.SECTIONS[i].end;
        } else if (out.length > 0) {
          const last: SectionTime = out[out.length - 1];
          start = SectionUtil.addMinutes(last.end, 10);
          end = SectionUtil.addMinutes(start, 45);
        } else {
          // Const.SECTIONS 为空（异常构建）时不能 `out[out.length-1]` 取到 undefined
          start = '08:00';
          end = '08:45';
        }
      }
      out.push({ index: i + 1, start: start, end: end } as SectionTime);
    }
    SectionUtil.listKey = key;
    SectionUtil.listMemo = out;
    return out;
  }

  /** 取某一节的时间文本（用于详情/格子） */
  static rangeText(cfg: ScheduleConfig, startSection: number, endSection: number): string {
    const list: SectionTime[] = SectionUtil.list(cfg);
    const a: number = Math.max(1, Math.min(startSection, list.length));
    const b: number = Math.max(a, Math.min(endSection, list.length));
    if (list.length === 0) {
      return '';
    }
    return `${list[a - 1].start}-${list[b - 1].end}`;
  }

  /** 节次所属时段（上午/下午/晚上）：上午 1-4、下午 5-8、晚上 其余 */
  static period(index: number): string {
    if (index <= 4) {
      return T('上午');
    }
    if (index <= 8) {
      return T('下午');
    }
    return T('晚上');
  }

  // ── 当前生效作息（按持久化串缓存，用户改了作息自动失效） ──
  // 首页/今日课表每次渲染都要算时间，不能每条课都 JSON.parse 一次配置；
  // 也不能像以前那样走 DateUtil.sectionRange（硬编码 Const.SECTIONS，忽略自定义作息）。
  private static rawKey: string = '';
  private static memo: SectionTime[] = [];

  /** 当前持久化作息对应的节次表（缓存，配置变化后首次调用自动重建） */
  static current(): SectionTime[] {
    const raw: string = DataStore.get(DataStore.KEY_SCHEDULE_CFG);
    if (raw !== SectionUtil.rawKey || SectionUtil.memo.length === 0) {
      SectionUtil.rawKey = raw;
      SectionUtil.memo = SectionUtil.list(ScheduleConfig.load());
    }
    return SectionUtil.memo;
  }

  /** 某节次开始分钟数（当前生效作息，越界夹取） */
  static startMinCurrent(section: number): number {
    return SectionUtil.minuteOf(SectionUtil.current(), section, false);
  }

  /** 某节次结束分钟数（当前生效作息，越界夹取） */
  static endMinCurrent(section: number): number {
    return SectionUtil.minuteOf(SectionUtil.current(), section, true);
  }

  /** 节次区间时间文本（当前生效作息），如 08:00-09:40 */
  static rangeTextCurrent(startSection: number, endSection: number): string {
    const list: SectionTime[] = SectionUtil.current();
    if (list.length === 0) {
      return '';
    }
    const a: number = Math.max(1, Math.min(list.length, Math.floor(startSection)));
    const b: number = Math.max(a, Math.min(list.length, Math.floor(endSection)));
    return `${list[a - 1].start}-${list[b - 1].end}`;
  }

  /** 单节起止分钟数（内部：越界夹取，非法返回 0） */
  private static minuteOf(list: SectionTime[], section: number, end: boolean): number {
    if (list.length === 0) {
      return 0;
    }
    const i: number = Math.max(1, Math.min(list.length, Math.floor(section))) - 1;
    const text: string = end ? list[i].end : list[i].start;
    const p: string[] = text.split(':');
    const h: number = Number.parseInt(p[0], 10);
    const m: number = p.length > 1 ? Number.parseInt(p[1], 10) : 0;
    if (isNaN(h) || isNaN(m)) {
      return 0;
    }
    return h * 60 + m;
  }

  /** 把 "HH:MM" 加上分钟数（跨日则回到 00:00 起算） */
  private static addMinutes(time: string, minutes: number): string {
    const p: string[] = time.split(':');
    const h0: number = Number.parseInt(p[0], 10);
    const m0: number = p.length > 1 ? Number.parseInt(p[1], 10) : 0;
    // 输入异常时不能产出 "NaN:NaN"（会把整条作息表污染成脏数据）
    if (isNaN(h0) || isNaN(m0)) {
      return '08:00';
    }
    let h: number = h0;
    // 负数也要取正模：-5 % 60 === -5，直接拼字符串会得到 "08:-5"
    let m: number = ((m0 + minutes) % 60 + 60) % 60;
    h = ((h + Math.floor((m0 + minutes) / 60)) % 24 + 24) % 24;
    const hh: string = h < 10 ? `0${h}` : `${h}`;
    const mm: string = m < 10 ? `0${m}` : `${m}`;
    return `${hh}:${mm}`;
  }

  /** 时间加减分钟（对外暴露，供设置面板顺延推算用） */
  static addMinutesText(time: string, minutes: number): string {
    return SectionUtil.addMinutes(time, minutes);
  }

  /** 生成用于持久化的时间文本（逗号分隔） */
  static toText(list: SectionTime[]): string {
    return list.map((s: SectionTime) => `${s.start}-${s.end}`).join(',');
  }
}
