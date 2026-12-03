/**
 * 消息 / 通知的纯文本处理：标题简化、标题与正文切分、正文分段。
 *
 * 为什么单独成文件：同一套规则要同时用在**首页消息卡**、**消息列表**、**消息详情**三处。
 * 三处各写一份必然走形（首页留两行、列表留一行、详情留三行），
 * 而用户看到的是同一条消息，标题不该在三个地方长得不一样。
 *
 * 全部是纯函数（无 UI、无状态、不读 AppStorage），可以放心在渲染前调用。
 *
 * 背景：教务消息的 `xxbt`（标题）有两种形态 ——
 *   ① 一句短标题；
 *   ② **整条消息正文**（`xxbt` 与 `xxnr` 同源，长通知尤其如此）。
 * 形态 ② 直接当标题用，就会出现「列表里显示半条消息、详情页标题和正文重复一遍」。
 * 这里统一做「取首句 → 超长截断」，并使用 `splitTitleBody()` 把剩余部分精确交给正文。
 */

/**
 * 标题长度「算长」的门槛（超过它才去做取首句）。
 *
 * ⚠ 2.10.45 之前这里是**硬截断上限**（32 字 + `…`）：教务长通知的标题常就是整段正文，
 *   于是列表里全是「……标…」这种半句话，详情页标题也以省略号收尾，正文从句子中间接上，
 *   用户读到的是一条被腰斩的消息。现在改成**只决定"要不要取首句"，绝不截字**：
 *   找不到句读就原样返回整行，由 UI 的行数上限决定视觉，文字一个不丢。
 */
export const NOTICE_TITLE_MAX: number = 60;
/** 句读最早出现的下标：防止「通知。」这种两字标题被切成空串 */
export const NOTICE_SENTENCE_FLOOR: number = 8;
/** 句读：中文全角 + 英文半角（教务标题两种都出现） */
export const NOTICE_SENTENCE_END: string = '。！？；!?;.';

/** 拆标题/正文的结果（ArkTS 里 `@State` 不存对象字面量，用接口描述） */
export interface TitleBody {
  /** 简化后的标题（带 `…` 表示被硬截断） */
  head: string;
  /** 标题之后的剩余正文（已 trim，可能为空 = 这条消息只有一句话） */
  rest: string;
}

/**
 * 这一行像不像「条款小标题」：一、/ 1. / （1）/ 第三章 / 第 5 条。
 *
 * 用于正文排版分级：教务通知正文几乎全是这种编号条款，若与正文同字号同字重，
 * 长通知就是一大块分不出层级的文字。只认行首编号且整行不过长，
 * 避免把「1. 请于 9 月 1 日前完成」这种真句子误判成标题。
 */
export function looksLikeClauseHead(line: string): boolean {
  if (line.length === 0 || line.length > 40) {
    return false;
  }
  return /^([0-9]{1,2}[.、)）]|[（(][0-9一二三四五六七八九十]{1,3}[）)]|[一二三四五六七八九十]{1,3}[、.]|第[0-9一二三四五六七八九十]{1,3}[章节条款])/
    .test(line);
}

/**
 * 把「一整段正文当标题」的消息压成一句真标题。
 *
 * 规则（顺序）：
 *   ① 只取首行（教务正文里的换行就是段落）；
 *   ② 不长于 max ⇒ 原样返回，一个字不动；
 *   ③ 过长 ⇒ 在 [NOTICE_SENTENCE_FLOOR, max+8) 里找第一个句读，切到句读为止；
 *   ④ **仍然找不到句读 ⇒ 原样返回整行**（宁可在 UI 上多占两行，也不截断内容）。
 *
 * ⚠ 第 ④ 条是 2.10.45 的关键改动：以前这里会硬切 32 字并加 `…`，
 *   用户看到的标题永远是半句话，且正文从半句之后接上 —— 读起来像被裁过的截图。
 */
export function briefTitle(raw: string, max: number = NOTICE_TITLE_MAX): string {
  let s: string = raw.replace(/\r\n/g, '\n').trim();
  if (s.length === 0) {
    return '';
  }
  const nl: number = s.indexOf('\n');
  if (nl > 0) {
    s = s.substring(0, nl).trim();
  }
  if (s.length <= max) {
    return s;
  }
  const floor: number = Math.min(NOTICE_SENTENCE_FLOOR, Math.floor(max / 3));
  const cap: number = Math.min(s.length, max + 8);
  for (let i: number = floor; i < cap; i++) {
    if (NOTICE_SENTENCE_END.indexOf(s.charAt(i)) >= 0) {
      return s.substring(0, i + 1);
    }
  }
  // 找不到句读：整行返回，不截断、不加省略号
  return s;
}

/** 硬折行拼接：中文直接相连，西文补一个空格（教务正文两种折行都有） */
export function joinWrap(a: string, b: string): string {
  const ca: number = a.charCodeAt(a.length - 1);
  const cb: number = b.charCodeAt(0);
  const cjk: boolean = (ca >= 0x2E80 && ca <= 0xA4CF) || (cb >= 0x2E80 && cb <= 0xA4CF);
  return cjk ? `${a}${b}` : `${a} ${b}`;
}

/**
 * 把全文拆成「简化标题 + 剩余正文」。
 *
 * 关键点：标题是**从全文里算出来的**，所以正文起点能精确算出来（`cut`），
 * 既不会重复显示标题，也不会把内容丢在标题里（标题被截断、正文却没跟上）。
 *   - 全文就一句话 ⇒ rest 为空，页面显示「只有标题」；
 *   - 全文很长 ⇒ 首句当标题，其余全进 rest。
 *
 * 首行是称呼语（「各位同学：」「各学院：」）时不拿它当标题 ——
 * 教务消息十有八九以称呼开头，取首行会得到一个「各位同学：」这样看不出任何内容的题头；
 * 跳过后从下一行算标题，称呼仍留在正文开头。
 */
export function splitTitleBody(full: string): TitleBody {
  if (full.length === 0) {
    return { head: '', rest: '' };
  }
  let start: number = 0;
  const lines: string[] = full.split('\n');
  if (lines.length > 1) {
    const l0: string = lines[0].trim();
    if (l0.length > 0 && l0.length <= 12 && (l0.endsWith('：') || l0.endsWith(':'))) {
      start = full.indexOf('\n') + 1;
    }
  }
  const core: string = full.substring(start);
  const head: string = briefTitle(core);
  if (head.length === 0) {
    return { head: '', rest: full };
  }
  // 带 `…` 说明被硬截断，实际占用的字数要减 1
  const cut: number = head.endsWith('…') ? head.length - 1 : head.length;
  if (core.length <= cut) {
    // 标题之后没有正文，只剩开头那句称呼
    return { head, rest: full.substring(0, start).trim() };
  }
  const used: string = core.substring(0, cut);
  // 前缀对不上（标题来自别处）就不切，免得吃掉正文开头
  const match: boolean = used.replace(/\s+/g, '') === head.replace(/…$/, '').replace(/\s+/g, '');
  if (!match) {
    return { head, rest: full };
  }
  return { head, rest: `${full.substring(0, start)}${core.substring(cut)}`.trim() };
}

/**
 * 正文切段。
 *
 * 教务正文的换行有两种含义，不能一律当段落分隔：
 *   - 空行 ⇒ 真段落；
 *   - 单换行 ⇒ 可能只是硬折行（每行 40 字那种），拼回去；
 *   - 单换行但上一行以句读收尾、或上一行是**独立条款小标题**（「一、核对时间」）、
 *     或下一行是条款编号 ⇒ 也是真段落。
 * 不这么分，几十行硬折行会变成几十个带间距的段落，读起来全是碎块；
 * 反过来漏掉「小标题 + 下一行正文」，小标题会被下一行吞掉半句。
 */
export function splitParagraphs(body: string): string[] {
  const out: string[] = [];
  if (body.length === 0) {
    return out;
  }
  const lines: string[] = body.split(/\n/);
  let buf: string = '';
  for (let i: number = 0; i < lines.length; i++) {
    const line: string = lines[i].trim();
    if (line.length === 0) {
      if (buf.length > 0) {
        out.push(buf);
        buf = '';
      }
      continue;
    }
    if (buf.length === 0) {
      buf = line;
      continue;
    }
    const prevEnd: string = buf.charAt(buf.length - 1);
    // 上一行是"纯小标题"（条款编号开头且短）⇒ 下一行必然另起一段，
    // 否则「一、核对时间」会和「2026年1月5日至…」拼成一句
    const pureHead: boolean = buf.length <= 16 && looksLikeClauseHead(buf);
    if (NOTICE_SENTENCE_END.indexOf(prevEnd) >= 0 || pureHead || looksLikeClauseHead(line)) {
      out.push(buf);
      buf = line;
    } else {
      buf = joinWrap(buf, line);
    }
  }
  if (buf.length > 0) {
    out.push(buf);
  }
  return out;
}
