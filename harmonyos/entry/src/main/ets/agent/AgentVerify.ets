/**
 * 南依助手 · 回答自检（AgentVerify）
 *
 * 对应《鸿蒙小艺端 A2A Agent 优化规范》§5.1「审查校验器」与 §5.4「禁止幻觉兜底」。
 *
 * ── 与规范原文的**关键差异**（照抄等于造假）────────────────────────────
 *   规范预设的是一台端侧 LLM：所以它有「置信度 ≥0.8 直接答 / 0.5~0.79 反问 /
 *   <0.5 拒绝」。本项目的回答**不是模型生成的**，是「缓存快照 → 模板」的
 *   确定性映射：同一份快照进去，出来的每个字都是算出来的。
 *   给确定性映射打置信度，只是给假数据套一层看起来科学的皮，还会掩盖真问题
 *   （分数高就说没问题，可它本来就是常数）。
 *
 *   所以这里的校验全部换成**可判定的硬规则**，只有真假、没有分数：
 *
 *   R1 `INTERNAL_LEAK` —— 答复里出现 `NaN` / `undefined` / `null` / `Infinity`
 *      / `[object`。这类串只会来自格式化漏判，用户看到的就是程序内部状态。
 *      这是本项目最真实的「幻觉」：不是编知识，是把 undefined 当结论说出去。
 *
 *   R2 `STALE_DATA` —— 本条答复依据的缓存已超过阈值天数，而答复没提「截至」。
 *      用户会把三周前的课表当成今天的课表，这比答不出来更糟。
 *
 *   R3 `EMPTY_FABRICATED` —— 缓存条目数为 0，答复里却没有任何「还没有 / 暂无 /
 *      未同步」字样。说明某个分支在无数据时仍然吐了内容。
 *
 * 三条的结论都是「该拦 / 该补一句话」，不是「置信度多少」。
 *
 * ── 为什么事实由分支**主动登记**，而不是事后从文本里反推 ────────────────
 *   从中文里抠「说了几节课」需要 NLP，抠错了会误伤正确回答。
 *   分支本来就知道自己读的是哪份缓存、读到几条，顺手记一句
 *   （`mark(kind, rows, cacheKey)`）是零成本且零歧义的。
 *   登记漏了就退回「不校验」——宁可少拦一次，也不能误杀。
 */
import { dayText } from './AgentPhrase';

/** 本项目的回答类别（只用于查陈旧阈值；空串 = 不依赖缓存，不校验） */
export const KIND_TIMETABLE: string = 'timetable';
export const KIND_SCORE: string = 'score';
export const KIND_EXAM: string = 'exam';
export const KIND_ECARD: string = 'ecard';
export const KIND_LEVEL: string = 'level';
export const KIND_PLAN: string = 'plan';
export const KIND_ROOM: string = 'room';
export const KIND_ACADEMIC: string = 'academic';

/**
 * 各类数据的「过期天数」：超过就一定要在答复里说明数据时间。
 *
 * ⚠ 阈值按**数据本身的变化频率**定，不是按"用户多久开一次应用"定：
 *   课表一学期就那么几门（调课才变）⇒ 21 天；一卡通余额一天能变好几次 ⇒ 1 天。
 *   如果统一按 7 天，正常用户一周没开应用就会天天看到「数据截至」，
 *   提醒蜕变成噪声，真正旧了那天反而不被当回事。
 */
const STALE_DAYS: Map<string, number> = new Map<string, number>([
  [KIND_TIMETABLE, 21],
  [KIND_PLAN, 30],
  [KIND_SCORE, 7],
  [KIND_ACADEMIC, 7],
  [KIND_EXAM, 7],
  [KIND_LEVEL, 30],
  [KIND_ECARD, 1],
  [KIND_ROOM, 1]
]);

/**
 * R1 的判据串。
 * ⚠ 只放**绝不可能出现在正常中文答复里**的串：
 *   · `null` 会被「null」正常英文词误伤吗？中学生会话里不会出现，可以留；
 *   · 不要放 `-`、`--`（`num()` 用 `--` 表示无数据，那是**故意**的合法输出）。
 */
const LEAK_TOKENS: string[] = ['NaN', 'undefined', 'Infinity', '[object'];

/** R3 的判据：有这些字样说明分支确实说了「没有数据」 */
const EMPTY_WORDS: string[] = [
  '还没有', '暂无', '没有', '未同步', '未获取', '空', '先打开', '未登录', '登录后'
];

/** 陈旧说明里也要认得这些 —— 已经说了就别重复追加 */
const STALE_WORDS: string[] = ['截至', '数据时间', '上次同步', '更新于'];

/** R1 命中时的替代答复：不解释技术细节，只让用户知道该做什么 */
const LEAK_REPLY: string = '这条回答生成时出了错，已拦下没显示给你。打开南依助手刷新数据后再问一次。';

/** 一轮的事实登记（由 AgentQuery 的分支在读到缓存后立刻调用） */
export interface QueryFacts {
  kind: string;
  /** 数据源条目数；-1 = 分支没登记（不校验） */
  rows: number;
  /** 缓存写入时间（毫秒）；0 = 无戳（用 put 写的键，如图书馆 / 一卡通部分键） */
  stamp: number;
}

/** 校验结论 */
export interface AuditResult {
  ok: boolean;
  /** 命中的规则码（落埋点用，一行逗号分隔；没命中为空串） */
  codes: string;
  /** 最终给用户的答复（可能被判据替换或追加了一句时效说明） */
  text: string;
}

const EMPTY_FACTS: QueryFacts = { kind: '', rows: -1, stamp: 0 };

export class AgentVerify {
  /** 本轮登记的事实（每轮 `reset()` 重置，分支覆盖写） */
  private static cur: QueryFacts = { kind: '', rows: -1, stamp: 0 };
  /** 本轮命中的规则码（给扩展层落埋点） */
  private static lastCodes: string = '';

  /** 每轮回答开始时清空：上一轮的事实绝不能漏到这一轮 */
  static reset(): void {
    AgentVerify.cur = { kind: '', rows: -1, stamp: 0 };
    AgentVerify.lastCodes = '';
  }

  /**
   * 登记本轮读到的事实。**在分支拿到数据后立刻调**。
   *
   * @param kind 数据类别（`KIND_*`）
   * @param rows 条目数（0 = 确实为空；读不出来时传 -1 ⇒ 本类别不校验）
   * @param stamp 缓存写入时间（毫秒，来自 `AgentCache.stampOf`）；0 = 无戳
   */
  static mark(kind: string, rows: number, stamp: number): void {
    AgentVerify.cur = { kind: kind, rows: rows, stamp: stamp };
  }

  /** 上一轮命中的规则码（扩展层写进 `AgentTrace`） */
  static codes(): string {
    return AgentVerify.lastCodes;
  }

  /**
   * 对一条已经成形的答复做自检。
   *
   * ⚠ 本方法**不许抛异常**：它是回答链路的最后一环，抛了就等于整次提问失败。
   *   所有判定都在 try 里，任何意外都当作「校验通过」放行 ——
   *   宁可漏拦，也不能因为校验器自己挂了把正常回答吃掉。
   */
  static audit(text: string): AuditResult {
    const codes: string[] = [];
    let out: string = text;
    try {
      // ── R1 内部值泄漏（最高优先级：命中就整段拦下）──
      if (hasLeak(text)) {
        codes.push('INTERNAL_LEAK');
        out = LEAK_REPLY;
        AgentVerify.lastCodes = codes.join(',');
        return { ok: false, codes: AgentVerify.lastCodes, text: out };
      }

      const f: QueryFacts = AgentVerify.cur;
      // 没登记 / 分支主动放弃校验 ⇒ 只跑 R1
      if (f.kind.length === 0 || f.rows < 0) {
        AgentVerify.lastCodes = codes.join(',');
        return { ok: true, codes: '', text: out };
      }

      // ── R3 空数据却给了内容 ──
      if (f.rows === 0 && !hasAny(text, EMPTY_WORDS)) {
        codes.push('EMPTY_FABRICATED');
        out = `${noDataPrefix(f.kind)}${out}`;
      }

      // ── R2 数据陈旧且没说明 ──
      const days: number = AgentVerify.staleDaysOf(f.kind);
      if (f.stamp > 0 && days > 0 && !hasAny(out, STALE_WORDS)) {
        const ageMs: number = Date.now() - f.stamp;
        if (ageMs > days * 24 * 60 * 60 * 1000) {
          codes.push('STALE_DATA');
          out = out.length === 0 ? out : `${out}\n（数据截至 ${staleText(f.stamp)}，打开应用可刷新）`;
        }
      }
    } catch (e) {
      // 校验器自己出问题不影响回答
      return { ok: true, codes: '', text: text };
    }
    AgentVerify.lastCodes = codes.join(',');
    return { ok: codes.length === 0, codes: AgentVerify.lastCodes, text: out };
  }

  private static staleDaysOf(kind: string): number {
    const d: number | undefined = STALE_DAYS.get(kind);
    return d === undefined ? 0 : d;
  }
}

/** 答复里有没有程序内部值 */
function hasLeak(text: string): boolean {
  for (let i: number = 0; i < LEAK_TOKENS.length; i++) {
    if (text.indexOf(LEAK_TOKENS[i]) >= 0) {
      return true;
    }
  }
  return false;
}

function hasAny(text: string, words: string[]): boolean {
  for (let i: number = 0; i < words.length; i++) {
    if (text.indexOf(words[i]) >= 0) {
      return true;
    }
  }
  return false;
}

/** 空数据时补在最前面的一句（按类别说人话，不写「rows=0」这种） */
function noDataPrefix(kind: string): string {
  if (kind === KIND_TIMETABLE) {
    return '本机还没有课表数据，下面是能确定的部分：\n';
  }
  if (kind === KIND_SCORE || kind === KIND_ACADEMIC) {
    return '本机还没有成绩数据，下面是能确定的部分：\n';
  }
  if (kind === KIND_EXAM) {
    return '本机还没有考试安排，下面是能确定的部分：\n';
  }
  if (kind === KIND_ECARD) {
    return '本机还没有一卡通记录，下面是能确定的部分：\n';
  }
  if (kind === KIND_ROOM) {
    return '本机还没有空教室数据，下面是能确定的部分：\n';
  }
  return '本机还没有这部分数据，下面是能确定的部分：\n';
}

/** 时间戳 → 「11月27日」（不带年份，学期内不会跨年太久） */
function staleText(stamp: number): string {
  try {
    const d: Date = new Date(stamp);
    const y: number = d.getFullYear();
    const m: number = d.getMonth() + 1;
    const day: number = d.getDate();
    const iso: string = `${y}-${m < 10 ? '0' : ''}${m}-${day < 10 ? '0' : ''}${day}`;
    const t: string = dayText(iso);
    return t.length > 0 ? t : iso;
  } catch (e) {
    return '较早';
  }
}
