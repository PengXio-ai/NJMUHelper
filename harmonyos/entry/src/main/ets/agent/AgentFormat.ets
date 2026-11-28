/**
 * 南依助手 · 回答排版（AgentFormat）
 *
 * 为什么需要这一层：
 *   端 A2A 把小艺当"通道"，返回的 `Part` 只有 `text` 会被渲染成气泡。
 *   官方虽然提供了富展示的两条路（云 A2A 的「预设卡片模板」、端 A2A 的
 *   `AgentUIExtensionAbility`），但前者读不到端侧缓存，后者的触发协议官方没有明文，
 *   且本机 hdc 不可用、无法真机调试 —— 贸然上卡片的风险是「卡片不显示 + 文字也没了」。
 *
 *   所以在纯文本这条确定能跑的路上，把**信息密度和视觉结构**做足：
 *   · 键值行按显示宽度对齐（中文算 2 宽，不能用 padEnd，会错位）
 *   · 比例用 ■□ 条形图，一眼看出 79% 而不是读"79"这个数字
 *   · 固定三段式：标题 → 条目 → 尾注（尾注放数据时间/口径，不放正文）
 *
 * ⚠ 所有字符都是普通 Unicode 方块，不依赖 emoji：
 *   emoji 在不同系统字体下宽度不一致，会把对齐彻底弄乱。
 */

/**
 * 条形图默认宽度（字符数）。
 *
 * ⚠ 故意压到 10，不做到 16：
 *   `■`/`□` 的 East Asian Width 是 **Ambiguous**，中文环境下多数 CJK 字体会把它们
 *   按**全角（2 格）** 渲染。10 格的条在两种可能下落点分别是 10 / 20 格，
 *   20 格也不会把气泡撑换行；若按 16 格写，全角就是一整行 32 格，必换行。
 *   所有 bar 调用点必须用同一个值，否则同类行之间会互相错位。
 */
const BAR_WIDTH: number = 10;

/**
 * 满格 / 空格字形。
 *
 * ⚠ 选 U+25A0 / U+25A1 而**不是** U+2588 / U+2591：
 *   前两个在 **GB2312 第 1 区** 里（○●◎◇◆□■△▲ 那一串），任何中文字体必有；
 *   后两个属于 Block Elements，GB2312 没有收录，字体缺字时会画成豆腐块，
 *   于是一条「进度 0%」的假象 —— 比不好看严重得多。
 *   （字形门禁：verify_agent_query.py 的 FORBIDDEN_IN_FORMAT 直接禁掉后两个码位。）
 * ⚠ 也不用 emoji：emoji 宽度随字体漂，会把对齐彻底弄乱。
 */
const BAR_FULL: string = '■';
const BAR_EMPTY: string = '□';

/**
 * 单个字符的**显示宽度**：CJK 与全角算 2，其余算 1。
 *
 * ⚠ 不能用 `String.length` 或 `padEnd` 对齐中文 —— 它们按码点数：
 *   `'医学高等数学'.length === 6`，但屏上占 12 格，补出来的空格全是歪的。
 */
function charWidth(code: number): number {
  // CJK 统一表意文字 + 扩展 A + 兼容表意 + 全角标点
  if (code >= 0x1100 && code <= 0x115F) {
    return 2;
  }
  if (code >= 0x2E80 && code <= 0xA4CF) {
    return 2;
  }
  if (code >= 0xAC00 && code <= 0xD7A3) {
    return 2;
  }
  if (code >= 0xF900 && code <= 0xFAFF) {
    return 2;
  }
  if (code >= 0xFE30 && code <= 0xFE6F) {
    return 2;
  }
  if (code >= 0xFF00 && code <= 0xFF60) {
    return 2;
  }
  if (code >= 0xFFE0 && code <= 0xFFE6) {
    return 2;
  }
  return 1;
}

/** 一段文本的显示宽度 */
export function textWidth(s: string): number {
  let w: number = 0;
  for (let i: number = 0; i < s.length; i++) {
    w += charWidth(s.charCodeAt(i));
  }
  return w;
}

/**
 * 截断到指定显示宽度，超出补「…」。
 * 用于课程名这类长度不可控的字段，保证后面的数字能对齐。
 */
export function fit(s: string, width: number): string {
  if (width <= 0) {
    return '';
  }
  let w: number = 0;
  let out: string = '';
  for (let i: number = 0; i < s.length; i++) {
    const cw: number = charWidth(s.charCodeAt(i));
    if (w + cw > width) {
      // 留一格给省略号，避免整行超宽
      return out + '…';
    }
    w += cw;
    out += s.charAt(i);
  }
  return out;
}

/** 右侧补空格到指定显示宽度（补不齐就原样返回，绝不截断调用方的数据） */
export function pad(s: string, width: number): string {
  const w: number = textWidth(s);
  if (w >= width) {
    return s;
  }
  let out: string = s;
  for (let i: number = w; i < width; i++) {
    out += ' ';
  }
  return out;
}

/** 左侧补空格到指定显示宽度（数字右对齐用） */
export function padLeft(s: string, width: number): string {
  const w: number = textWidth(s);
  if (w >= width) {
    return s;
  }
  let out: string = '';
  for (let i: number = w; i < width; i++) {
    out += ' ';
  }
  return out + s;
}

/**
 * 进度条：`value/total` 映射成 width 格。
 * 比例越界会被夹到 [0,1]；total <= 0 返回空串（调用方负责给"暂无"）。
 */
export function bar(value: number, total: number, width: number): string {
  const w: number = width > 0 ? width : BAR_WIDTH;
  const v: number = Number(value);
  const t: number = Number(total);
  if (!Number.isFinite(v) || !Number.isFinite(t) || t <= 0) {
    return '';
  }
  let ratio: number = v / t;
  if (ratio < 0) {
    ratio = 0;
  }
  if (ratio > 1) {
    ratio = 1;
  }
  const full: number = Math.round(ratio * w);
  let out: string = '';
  for (let i: number = 0; i < w; i++) {
    out += i < full ? BAR_FULL : BAR_EMPTY;
  }
  return out;
}

/** 百分比整数文本（`0.786` → `79%`）；分母为 0 返回空串 */
export function pct(value: number, total: number): string {
  const v: number = Number(value);
  const t: number = Number(total);
  if (!Number.isFinite(v) || !Number.isFinite(t) || t <= 0) {
    return '';
  }
  return `${Math.round(v * 100 / t)}%`;
}

/** 键值行：`键` 补到 keyWidth，再跟值。用于「学业总览」这类竖排信息 */
export function kv(key: string, value: string, keyWidth: number): string {
  const w: number = keyWidth > 0 ? keyWidth : 12;
  return `${pad(fit(key, w - 1), w)}${value}`;
}

/**
 * 一整块：标题 → 条目 → 尾注。
 * 尾注为空时不加分隔线，避免出现一条孤零零的 `——`。
 */
export function card(title: string, rows: string[], note: string): string {
  const lines: string[] = [];
  if (title.length > 0) {
    lines.push(title);
  }
  for (let i: number = 0; i < rows.length; i++) {
    if (rows[i].length > 0) {
      lines.push(rows[i]);
    }
  }
  if (note.length > 0) {
    lines.push(note);
  }
  return lines.join('\n');
}

/** 带序号的条目：序号右对齐到 2 位，1~9 与 10+ 的课程名能对齐 */
export function numbered(idx: number, body: string): string {
  return `${padLeft(`${idx}`, 2)}  ${body}`;
}

/** 分组小标题：`▍今天` —— 用一个竖块做视觉锚点，比纯文字标题更立得住 */
export function group(name: string): string {
  return `▍${name}`;
}

/** 空行（分隔两块信息用；小艺气泡里连续两个 \n 才看得出空隙） */
export function gap(): string {
  return '';
}
