/**
 * 南依助手 · 说话方式（AgentPhrase）
 *
 * 为什么单独一个文件管文案：
 *  端 A2A 的回答会**直接显示在小艺对话框里**，那里没有卡片、没有按钮、没法点「查看更多」。
 *  所以一段回答只能靠「前两行」把话说完 —— 用户扫一眼就知道答案，剩下的才是解释。
 *  以前所有文案都是各处 `return '...'` 现拼，结果同一件事在课表分支和考试分支用了两种说法，
 *  而且长句兜底（「请先打开应用同步一次再来问我」）在六处各写了一遍，改一句要改六处。
 *
 * 四条口径（都来自真机反馈）：
 *  1. **结论先行**：第一行就是答案（「今天 3 节课」），不要「好的，我来帮你查一下」。
 *  2. **带时效**：凡是缓存数据，末尾缀一句数据什么时候同步的 —— 学生拿这个判断能不能信。
 *  3. **不道歉、不寒暄、不自称 AI**：删掉「很抱歉」「作为一个 AI 助手」。
 *     Extension 里没有重试通道，道歉除了消耗注意力没有别的用处。
 *  4. **答不上来给可照抄的句子**，不要给菜单：「你是想问「今天有什么课」吗？」
 *     —— 用户在语音场景里没法点，只能照着念。
 */
import { DateUtil } from '../common/DateUtil';

/** 小艺对话框里一行字大约放得下 18~20 个汉字，超过这个宽度会折行，读起来断句很难看 */
export const LINE_SOFT: number = 20;

/** 单条回答的总字数上限：超过就该截断并引导去应用内看（小艺会折叠超长回答） */
export const ANSWER_MAX: number = 480;

/**
 * 核心数据的空态后缀：一次说清「为什么没有 / 怎么才有 / 现在还能问什么」。
 *
 * ⚠⚠ 这一句是给**没登录的新用户和审核人员**看的，比答案本身重要：
 *   南依助手的数据全部来自学校统一身份认证之后的同步，没有学号就永远是空的。
 *   原来只说「打开南依助手同步一次」，对方打开应用会看到一个登录页、进不去，
 *   于是得出「问了不出答复 / 功能不能用」的结论 —— 上架审核就卡在这里。
 *   现在必须显式告诉对方：**需要学校账号**，这不是坏了；并且立刻给几条
 *   不需要登录也能回答的问题，保证任何一次提问都有实质内容。
 *
 * ⚠ 只挂给「课表 / 成绩 / 考试 / 一卡通」这四类核心数据。空教室、培养方案、
 *   等级考试可能只是"用户没点过那一页"，挂长尾巴反而啰嗦。
 */
export const NO_DATA_TAIL: string =
  '\n先在「南依助手」里用学号登录学校统一身份认证、同步一次，我这边就有了。'
  + '没登录时我读不到任何数据，也不会替你编。'
  + '\n现在也能问：校区与校训、各系统网址、某个功能在哪一页、为什么收不到提醒。';

/** 数据缺失的统一口径（六处共用，改这里就全改） */
export const NO_DATA_COURSE: string = '本机还没有课表。' + NO_DATA_TAIL;
export const NO_DATA_EXAM: string = '本机还没有考试安排。' + NO_DATA_TAIL;
export const NO_DATA_SCORE: string = '本机还没有成绩。' + NO_DATA_TAIL;
export const NO_DATA_ROOM: string = '本机还没有空教室的查询结果。打开南依助手 → 空闲教室查一次。';
export const NO_DATA_ECARD: string = '本机还没有一卡通数据。' + NO_DATA_TAIL;
export const NO_DATA_PLAN: string = '本机还没有培养方案。打开南依助手 → 学业情况同步一次。';
export const NO_DATA_LEVEL: string = '本机还没有四六级/计算机等级成绩。打开南依助手 → 学业情况同步一次。';

/**
 * 「数据同步于 …」。
 *
 * ⚠ 禁止拼句子：这里只产出**这一小段**，调用方拿到后自己决定放在哪一行
 *   —— 工程约定「禁止拿 T() 的输出做判断」「禁止拼句子」在这里体现为
 *   本函数不接受前后缀，也不返回已经带句号的完整句子。
 */
export function freshAt(ms: number): string {
  if (ms <= 0 || isNaN(ms)) {
    return '';
  }
  const d: Date = new Date(ms);
  const mm: string = d.getMonth() + 1 < 10 ? `0${d.getMonth() + 1}` : `${d.getMonth() + 1}`;
  const dd: string = d.getDate() < 10 ? `0${d.getDate()}` : `${d.getDate()}`;
  const hh: string = d.getHours() < 10 ? `0${d.getHours()}` : `${d.getHours()}`;
  const mi: string = d.getMinutes() < 10 ? `0${d.getMinutes()}` : `${d.getMinutes()}`;
  return `数据同步于 ${mm}-${dd} ${hh}:${mi}`;
}

/** 「（数据同步于 …）」；没有时间戳返回空串（不要输出一个空括号） */
export function freshSuffix(ms: number): string {
  const t: string = freshAt(ms);
  return t.length > 0 ? `（${t}）` : '';
}

/**
 * 把「YYYY-MM-DD」写成「11月27日」。
 * 小艺场景里报完整年份是噪声 —— 学生问的都是本学期的事。
 */
export function dayText(dateText: string): string {
  if (dateText.length < 10) {
    return dateText;
  }
  const m: number = Number(dateText.substring(5, 7));
  const d: number = Number(dateText.substring(8, 10));
  if (isNaN(m) || isNaN(d) || m < 1 || m > 12) {
    return dateText;
  }
  return `${m}月${d}日`;
}

/** 「今天 / 明天 / 后天 / 11月30日」——统一口径，别在各分支里各写一遍 */
export function relativeDay(days: number, dateText: string): string {
  if (days === 0) {
    return '今天';
  }
  if (days === 1) {
    return '明天';
  }
  if (days === 2) {
    return '后天';
  }
  if (days === -1) {
    return '昨天';
  }
  return dayText(dateText);
}

/**
 * 给「反问一句」用：把用户可能想说的话原样引出来，让他照着念。
 * 不给菜单 —— 语音场景里菜单没法点。
 */
export function askBack(sample: string): string {
  return `你是想问「${sample}」吗？`;
}

/** 数字保留位数（NaN / 负数 → '--'，与 ScoreMetricsCalc.numText 同口径） */
export function num(v: number, digits: number): string {
  const n: number = Number(v);
  return (n < 0 || Number.isNaN(n)) ? '--' : n.toFixed(digits);
}

/** 去掉重复分隔符：`A  B; ;C` → `A；B；C`（分支里拼列表时容易出双分号） */
export function tidyList(parts: string[]): string {
  const out: string[] = [];
  for (let i: number = 0; i < parts.length; i++) {
    const s: string = parts[i].trim();
    if (s.length > 0) {
      out.push(s);
    }
  }
  return out.join('；');
}

/**
 * 超长截断。
 * ⚠ 只在**确实过长**时截，且必须给出「去哪看完整版」—— 不能让用户以为数据只有这些。
 */
export function clip(lines: string[], max: number, whereText: string): string {
  let total: number = 0;
  const kept: string[] = [];
  for (let i: number = 0; i < lines.length; i++) {
    total += lines[i].length + 1;
    if (total > max) {
      kept.push(whereText);
      break;
    }
    kept.push(lines[i]);
  }
  return kept.join('\n');
}

/** 「成绩单已经出到 11 月 20 日」这类时间点的兜底文案 */
export function stampOf(keyStamped: string): string {
  if (keyStamped.length === 0) {
    return '';
  }
  const d: Date = DateUtil.parse(keyStamped);
  if (isNaN(d.getTime())) {
    return '';
  }
  return dayText(keyStamped);
}