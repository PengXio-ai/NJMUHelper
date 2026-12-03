/**
 * 南依助手 · 会话语境（AgentMemo）
 *
 * ── 为什么需要这一层 ──
 *   `AgentQuery` 是**无状态**纯函数：每次 Execute 都是全新任务，函数里没有"上一句"。
 *   于是真机上最常见的连续对话会断在这里：
 *     用户：今天有什么课   → 答：今天 3 节…
 *     用户：那明天呢       → 答：没太听懂你问什么（历史实现）
 *   真人不会这样，因为上一句话还在脑子里。这是「蠢」的最大单一来源 ——
 *   不是算错了，是把一句完整意思的**后半句**当成了独立问题。
 *
 * ── 做两件事 ──
 *  ① 记：把这一轮的意图挂到 `contextId` 上。小艺同一对话窗的 contextId 稳定
 *     （2026-11-28 真机日志里一整段对话始终是同一个 UUID），可以当会话键。
 *  ② 猜：把只有半句的追问**改写成完整句子**，再交回原有的全部分支。
 *     这样不必给每个意图单独写一套「那明天呢」—— 新能力天然获得承接能力。
 *
 * ── 三条硬约束（都会答错，不是体验问题）──
 *  ① **只在判不出意图时才承接**。「那成绩呢」「那考试呢」是完整的换话题，
 *     绝不能被改写成「明天有什么课」。所以调用点在 `unknown / 弱意图` 分支内。
 *  ② **出现主题词就不算追问**。判据见 `SUBJECT_WORDS`：只要句子里有「课/成绩/考试…」，
 *     说明用户自己说清了对象，交给规则表打分即可。
 *  ③ **超时即忘**。10 分钟前的"上一句"和现在没关系，接着答只会张冠李戴。
 *
 * ── 为什么还落一份盘 ──
 *  扩展进程会被系统回收，内存 Map 说没就没。落盘的代价是一个 < 400 字节的键，
 *  收益是"被杀掉之后紧接着的一句追问"仍然答得上。读写全 try 包住：
 *  语境丢了最多回一句兜底，绝不能因为它在回答里抛异常。
 */
import { DataStore } from '../common/DataStore';

/** 一轮的语境：只留「上次问的是哪类事」+ 时间戳，不留原文（隐私与体积都更省） */
export interface MemoFrame {
  /** 上一轮的意图 id（`INTENT_*` 常量） */
  intent: string;
  /** 上一轮的时间（毫秒） */
  at: number;
}

/** 落盘用的一行（字段名压到 1~2 字符：这个键每轮都重写一次） */
interface MemoRec {
  k: string;
  i: string;
  t: number;
}

const KEY: string = 'agent_memo';
/** 语境有效期：超过就当换了话题 */
export const MEMO_TTL_MS: number = 10 * 60 * 1000;
/** 同时保留几个会话（小艺一般只有一个对话窗，留几个是为了多设备/多窗口） */
const MAX_CONTEXTS: number = 4;

const MEM: Map<string, MemoFrame> = new Map<string, MemoFrame>();
let loaded: boolean = false;

/**
 * 出现这些词 = 用户自己说清了对象，不是半句追问。
 *
 * ⚠ 只放**主题实体**，不放「那 / 呢 / 还有」这类承接词 —— 后者是承接的**触发条件**。
 * ⚠ 「节」也算：'那第二节课呢' 里的「第二」是个具体问题，不该被改写成别的时间。
 */
const SUBJECT_WORDS: string[] = [
  '课表', '课程', '什么课', '有课', '上课', '节课', '几节', '节', '早八',
  '成绩', '分数', '绩点', '学分', '排名', '总评', '通过率',
  '考试', '考场', '四六级', '四级', '六级', '计算机', '国二',
  '一卡通', '余额', '卡', '消费', '教室', '自习',
  '培养', '方案', '提醒', '通知', '消息', '登录', '备份', '卡片', '图书馆',
  '校历', '放假', '假期', '学号', '班级', '辅导员', '专业', '学院',
  '功能', '哪看', '在哪', '怎么', '为什么'
];

/** 时间词的候选，**长的在前**（「下周三」必须先于「周三」被认出来） */
const DAY_WORDS: string[] = [
  '大后天', '今天', '明天', '后天', '昨天',
  '下下周一', '下下周二', '下下周三', '下下周四', '下下周五', '下下周六', '下下周日',
  '下周一', '下周二', '下周三', '下周四', '下周五', '下周六', '下周日', '下周天',
  '这周一', '这周二', '这周三', '这周四', '这周五', '这周六', '这周日', '这周天',
  '本周一', '本周二', '本周三', '本周四', '本周五', '本周六', '本周日', '本周天',
  '周一', '周二', '周三', '周四', '周五', '周六', '周日', '周天',
  '下周', '这周', '本周', '下个周'
];

/** 承接触发词：句子里的这些字说明它是「接着上一句」说的 */
const CARRY_WORDS: string[] = [
  '那', '呢', '换成', '改成', '换到', '还有', '继续', '再看', '同样', '另外'
];

/** 从归一化后的句子里取出时间词；没有返回空串 */
function dayWordOf(text: string): string {
  for (let i: number = 0; i < DAY_WORDS.length; i++) {
    if (text.indexOf(DAY_WORDS[i]) >= 0) {
      return DAY_WORDS[i];
    }
  }
  return '';
}

/** 句子里有没有主题实体 */
function hasSubject(text: string): boolean {
  for (let i: number = 0; i < SUBJECT_WORDS.length; i++) {
    if (text.indexOf(SUBJECT_WORDS[i]) >= 0) {
      return true;
    }
  }
  return false;
}

/** 从盘上读一次（进程内只读一次；失败就当没有） */
function ensureLoaded(): void {
  if (loaded) {
    return;
  }
  loaded = true;
  let raw: string = '';
  try {
    raw = DataStore.get(KEY);
  } catch (e) {
    return;
  }
  if (raw.length === 0) {
    return;
  }
  try {
    const arr: MemoRec[] = JSON.parse(raw) as MemoRec[];
    if (arr === undefined || arr === null) {
      return;
    }
    const now: number = Date.now();
    for (let i: number = 0; i < arr.length; i++) {
      const r: MemoRec = arr[i];
      if (r === undefined || r === null) {
        continue;
      }
      // 字段用 `?? ''` 兜：盘上那份是老版本 / 被截断时，读出来可能是 undefined
      const k: string = r.k ?? '';
      const iv: string = r.i ?? '';
      const tv: number = Number(r.t ?? 0);
      if (k.length === 0 || iv.length === 0) {
        continue;
      }
      if (now - tv > MEMO_TTL_MS) {
        continue;
      }
      const f: MemoFrame = { intent: iv, at: tv };
      MEM.set(k, f);
    }
  } catch (e) {
    // 盘上那份坏了：当没有，下一轮 remember 会整份覆盖
  }
}

/** 把内存里的语境写回盘（失败不影响本次回答） */
function flush(): void {
  try {
    const keys: string[] = [];
    MEM.forEach((v: MemoFrame, k: string) => {
      keys.push(k);
    });
    // 只留最近 MAX_CONTEXTS 个（按时间倒序截断）
    keys.sort((a: string, b: string): number => {
      const fa: MemoFrame | undefined = MEM.get(a);
      const fb: MemoFrame | undefined = MEM.get(b);
      const ta: number = fa === undefined ? 0 : fa.at;
      const tb: number = fb === undefined ? 0 : fb.at;
      return tb - ta;
    });
    const out: MemoRec[] = [];
    for (let i: number = 0; i < keys.length && i < MAX_CONTEXTS; i++) {
      const f: MemoFrame | undefined = MEM.get(keys[i]);
      if (f === undefined) {
        continue;
      }
      const r: MemoRec = { k: keys[i], i: f.intent, t: f.at };
      out.push(r);
    }
    if (out.length === 0) {
      return;
    }
    DataStore.put(KEY, JSON.stringify(out));
  } catch (e) {
    // 写不进去只意味着"进程被杀后接不上"，不值得影响回答
  }
}

/**
 * 记下这一轮。
 * @param ctxId 会话 id（`RequestContext.getContextId()`，可能为空 ⇒ 直接不记）
 * @param intent 本轮最终采用的意图 id
 */
export function remember(ctxId: string, intent: string): void {
  if (ctxId.length === 0 || intent.length === 0) {
    return;
  }
  ensureLoaded();
  const f: MemoFrame = { intent: intent, at: Date.now() };
  MEM.set(ctxId, f);
  // 顺手清掉过期项，避免 Map 无限长
  const now: number = Date.now();
  const dead: string[] = [];
  MEM.forEach((v: MemoFrame, k: string) => {
    if (now - v.at > MEMO_TTL_MS) {
      dead.push(k);
    }
  });
  for (let i: number = 0; i < dead.length; i++) {
    MEM.delete(dead[i]);
  }
  flush();
}

/** 取这一轮的语境；没有 / 过期返回 null */
export function recall(ctxId: string): MemoFrame | null {
  if (ctxId.length === 0) {
    return null;
  }
  ensureLoaded();
  const f: MemoFrame | undefined = MEM.get(ctxId);
  if (f === undefined) {
    return null;
  }
  if (Date.now() - f.at > MEMO_TTL_MS) {
    MEM.delete(ctxId);
    return null;
  }
  return f;
}

/** 忘掉某个会话（用户说「重新开始」「换个话题」时用） */
export function forget(ctxId: string): void {
  if (ctxId.length === 0) {
    return;
  }
  ensureLoaded();
  MEM.delete(ctxId);
  flush();
}

/**
 * 把半句追问改写成完整句子。**返回空串表示"这不是追问"**，调用方按原句继续。
 *
 * 只在 `detect()` 判 unknown / 弱意图时才会被调用（见 `AgentQuery.dispatch`），
 * 所以这里可以放心地"尽量猜"，猜错的最坏结果也就是回到兜底。
 *
 * @param text 已归一化的句子
 * @param memo 上一轮语境（可能为 null）
 */
export function followUpOf(text: string, memo: MemoFrame | null): string {
  if (memo === null || text.length === 0 || text.length > 14) {
    return '';
  }
  // 用户自己说了对象 ⇒ 交给规则表，不替他改题
  if (hasSubject(text)) {
    return '';
  }
  let carry: boolean = false;
  for (let i: number = 0; i < CARRY_WORDS.length; i++) {
    if (text.indexOf(CARRY_WORDS[i]) >= 0) {
      carry = true;
      break;
    }
  }
  if (!carry) {
    return '';
  }

  // ① 换了时间（「那明天呢」「换成下周」「下周三呢」）
  const day: string = dayWordOf(text);
  if (day.length > 0) {
    if (memo.intent === 'timetable') {
      return `${day}有什么课`;
    }
    if (memo.intent === 'freeHalf') {
      return `${day}有没有半天没课`;
    }
    if (memo.intent === 'calendar') {
      return `${day}是第几周`;
    }
    if (memo.intent === 'exam') {
      return `${day}有考试吗`;
    }
    return '';
  }

  // ② 没换时间，只是「还有呢 / 继续」⇒ 沿上一类事往下说
  if (memo.intent === 'timetable') {
    return '这周还剩几节';
  }
  if (memo.intent === 'score') {
    return '还有几门没出分';
  }
  if (memo.intent === 'exam') {
    return '还有几场考试';
  }
  if (memo.intent === 'ecard') {
    return '最近消费记录';
  }
  return '';
}
