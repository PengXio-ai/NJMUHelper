/**
 * HTML 解析通用工具（纯函数，零网络、零依赖）
 *
 * 为什么单独抽：工程里「去标签」的惯用法重复了 20+ 次，「解析列表」的代码有 5 份各写一遍
 * （NewsApi.parseList / parseDetail / parseSearch、JwApi.parseJwcListNotices、SelectApi.clean）。
 * 本轮新增的教务通知、图书馆公开站、四源归并都需要同一批原语，再复制三份必然分叉。
 *
 * 边界约定：
 *  · 所有方法输入畸形 HTML 都返回空串/空数组，不抛异常（列表页改版时上层只看到"0 条"）
 *  · 正则一律在方法内新建或显式重置 lastIndex，避免跨调用污染
 *  · 富文本清洗前先按 200KB 截断：逐字 <span> 的长文（Word 粘帖）跑正则会长时间占主线程
 */

/**
 * 正文块，与 NewsApi.ContentBlock 同构但独立定义，避免 Api 之间互相依赖。
 *
 * type 取值（后三种 2026-10-31 新增）：
 *   text    普通段落，value = 纯文本
 *   image   图片，value = 绝对地址
 *   heading 小标题，value = 纯文本，level = 1~6
 *   file    正文里的附件链接，value = 显示名，href = 绝对地址
 *   table   表格，rows = 二维文本
 *
 * 兼容性：只认 text/image 的旧渲染器（教务通知详情）遇到新类型会落到 else 分支，
 * heading 退化成正文、file 退化成文件名、table 退化成空（rows 里没有 value）——不会崩。
 */
export class SiteBlock {
  /** 'text' | 'image' | 'heading' | 'file' | 'table' */
  type: string = 'text';
  value: string = '';
  /** heading 用：1~6 */
  level: number = 0;
  /** file 用：绝对下载地址 */
  href: string = '';
  /** table 用：二维单元格文本 */
  rows: string[][] = [];
}

/** 富文本单次处理的最大长度（字符）：超过部分丢弃，防止正则回溯卡住 UI 线程 */
const MAX_RICH_LEN: number = 200000;

export class SiteHTML {
  /** 响应体是否是一张 HTML 页面（用来判断"该给 JSON 的地方给了登录页"） */
  static looksHtml(body: string): boolean {
    if (body.length === 0) {
      return false;
    }
    const head: string = body.substring(0, 200).replace(/^\s+/, '').toLowerCase();
    return head.startsWith('<!doctype') || head.startsWith('<html') || head.startsWith('<?xml')
      || head.startsWith('<head') || head.startsWith('<body');
  }

  /** HTML 实体解码 + 去 &nbsp;（顺序敏感：&amp; 必须最后处理才不会二次解码） */
  static entities(s: string): string {
    if (s.length === 0) {
      return '';
    }
    let out: string = s;
    out = out.replace(/&nbsp;/gi, ' ');
    out = out.replace(/&lt;/gi, '<');
    out = out.replace(/&gt;/gi, '>');
    out = out.replace(/&quot;/gi, '"');
    out = out.replace(/&#39;/g, "'");
    out = out.replace(/&apos;/gi, "'");
    out = out.replace(/&#x([0-9a-fA-F]+);/g, ' ');
    out = out.replace(/&#(\d+);/g, ' ');
    out = out.replace(/&amp;/gi, '&');
    return out;
  }

  /** 去标签 + 实体解码 + 空白压缩（列表项标题/日期这类短文本用） */
  static strip(html: string): string {
    if (html.length === 0) {
      return '';
    }
    let s: string = html;
    if (s.length > MAX_RICH_LEN) {
      s = s.substring(0, MAX_RICH_LEN);
    }
    s = s.replace(/<script[\s\S]*?<\/script>/gi, ' ');
    s = s.replace(/<style[\s\S]*?<\/style>/gi, ' ');
    s = s.replace(/<[^>]+>/g, '');
    s = SiteHTML.entities(s);
    s = s.replace(/[ \t\u00A0\u3000]+/g, ' ');
    return s.trim();
  }

  /** 取第一个捕获组并 strip；无命中返回空串 */
  static pickText(html: string, re: RegExp): string {
    re.lastIndex = 0;
    const m: RegExpExecArray | null = re.exec(html);
    return m !== null && m.length > 1 ? SiteHTML.strip(m[1]) : '';
  }

  /** 取所有匹配的第一个捕获组（原始 HTML，未 strip） */
  static all(html: string, re: RegExp): string[] {
    const out: string[] = [];
    re.lastIndex = 0;
    let m: RegExpExecArray | null = re.exec(html);
    while (m !== null) {
      out.push(m.length > 1 ? m[1] : m[0]);
      if (m.index === re.lastIndex) {
        re.lastIndex += 1;      // 零宽匹配防死循环
      }
      m = re.exec(html);
    }
    return out;
  }

  /**
   * 相对地址 → 绝对地址。
   * 支持 http(s):// 绝对、// 协议相对、/ 根相对、../ 上级、./ 与裸相对。
   */
  static abs(baseUrl: string, rel: string): string {
    const r: string = rel.trim();
    if (r.length === 0) {
      return '';
    }
    if (r.startsWith('http://') || r.startsWith('https://')) {
      return r;
    }
    const schemeEnd: number = baseUrl.indexOf('://');
    if (r.startsWith('//')) {
      return `${schemeEnd >= 0 ? baseUrl.substring(0, schemeEnd) : 'https'}:${r}`;
    }
    // base 拆成 origin + 目录
    let origin: string = baseUrl;
    let dir: string = '';
    if (schemeEnd >= 0) {
      const slash: number = baseUrl.indexOf('/', schemeEnd + 3);
      if (slash >= 0) {
        origin = baseUrl.substring(0, slash);
        dir = baseUrl.substring(slash);
        const lastSlash: number = dir.lastIndexOf('/');
        dir = lastSlash >= 0 ? dir.substring(0, lastSlash + 1) : '/';
      } else {
        dir = '/';
      }
    }
    const path: string = r.startsWith('/') ? r : `${dir}${r}`;
    return `${origin}${SiteHTML.resolvePath(path)}`;
  }

  /**
   * 消解路径里的 `.` / `..` 段（按段处理，不能用字符串替换：
   * `/jwglxt/xtgl/../ftp/` 的正确结果是 `/jwglxt/ftp/`，而 replace('/../','/')
   * 只会得到 `/jwglxt/xtgl/ftp/` —— 少退了一层。教务附件与正文图片都走这条路径）。
   */
  private static resolvePath(path: string): string {
    const segs: string[] = path.split('/');
    const out: string[] = [];
    for (let i: number = 0; i < segs.length; i++) {
      const seg: string = segs[i];
      if (seg.length === 0 || seg === '.') {
        continue;
      }
      if (seg === '..') {
        if (out.length > 0) {
          out.pop();
        }
        continue;
      }
      out.push(seg);
    }
    return `/${out.join('/')}`;
  }

  /** 数字补两位（'7' → '07'，'12' → '12'） */
  static pad2(v: string): string {
    const t: string = v.trim();
    const n: number = Number.parseInt(t, 10);
    if (isNaN(n)) {
      return t;
    }
    return n < 10 ? `0${n}` : `${n}`;
  }

  /** 截断并加省略号（按字符数，不按字节） */
  static ellipsis(s: string, n: number): string {
    const t: string = s.trim();
    return t.length <= n ? t : `${t.substring(0, n)}…`;
  }

  /**
   * 按「全角冒号 / 半角冒号」只切一刀，返回 [key, value]。
   * 教务通知详情的元信息是「发布人：陈微」这种格式，且冒号可能缺失 → value 返回空串。
   */
  static splitOnce(s: string): string[] {
    let i: number = s.indexOf('：');
    if (i < 0) {
      i = s.indexOf(':');
    }
    if (i < 0) {
      return [s.trim(), ''];
    }
    return [s.substring(0, i).trim(), s.substring(i + 1).trim()];
  }

  /**
   * 从 startRe 命中处开始截取，到任一 endMarker 出现处（或文末）为止。
   *
   * 为什么不用 `(<div ...>)([\s\S]*?)</div>`：正文容器内部有嵌套 <div>，
   * 非贪婪会在**第一个内层 </div>** 就收手，导致正文只剩开头一句话。
   */
  static sliceFrom(html: string, startRe: RegExp, endMarkers: string[]): string {
    startRe.lastIndex = 0;
    const m: RegExpExecArray | null = startRe.exec(html);
    if (m === null) {
      return '';
    }
    const from: number = m.index;
    let end: number = html.length;
    for (let i: number = 0; i < endMarkers.length; i++) {
      const at: number = html.indexOf(endMarkers[i], from + m[0].length);
      if (at >= 0 && at < end) {
        end = at;
      }
    }
    return html.substring(from, end);
  }

  /**
   * 富文本 → 纯文本。Word 粘帖的正文里每个字都被 <span> 包着、带 <o:p> 命名空间，
   * 不做专门处理会出现满屏空格与空段。
   */
  static richToText(html: string): string {
    if (html.length === 0) {
      return '';
    }
    let s: string = html.length > MAX_RICH_LEN ? html.substring(0, MAX_RICH_LEN) : html;
    s = s.replace(/<script[\s\S]*?<\/script>/gi, ' ');
    s = s.replace(/<style[\s\S]*?<\/style>/gi, ' ');
    s = s.replace(/<!--[\s\S]*?-->/g, ' ');
    // Word 命名空间标签（<o:p></o:p> / <w:xxx> / <v:xxx>）不占内容，直接删
    s = s.replace(/<\/?(o:p|w:[a-zA-Z]+|v:[a-zA-Z]+)[^>]*>/gi, '');
    // 块级结束标签换成换行，保住段落
    s = s.replace(/<(br|\/p|\/div|\/tr|\/h[1-6]|\/li|\/section)\s*\/?>/gi, '\n');
    s = s.replace(/<[^>]+>/g, '');
    s = SiteHTML.entities(s);
    s = s.replace(/\r\n/g, '\n');
    s = s.replace(/[ \t\u00A0\u3000]+/g, ' ');
    s = s.replace(/\n{3,}/g, '\n\n');
    const lines: string[] = s.split('\n');
    const kept: string[] = [];
    for (let i: number = 0; i < lines.length; i++) {
      const ln: string = lines[i].trim();
      if (ln.length > 0) {
        kept.push(ln);
      } else if (kept.length > 0 && kept[kept.length - 1].length > 0) {
        kept.push('');
      }
    }
    while (kept.length > 0 && kept[kept.length - 1].length === 0) {
      kept.pop();
    }
    return kept.join('\n');
  }

  /** 正文里的附件/文件类链接判据（按 URL 路径扩展名，不含 query） */
  private static readonly FILE_EXT_RE: RegExp =
    /\.(pdf|docx?|xlsx?|pptx?|et|wps|dps|zip|rar|7z|txt|csv|rtf|ofd)$/i;

  /**
   * 从 URL 判附件扩展名（大写，无则空串）。
   * 只取 path 部分：`/ftp/xxx.pdf?filename=a.docx` 这种要以 path 为准。
   */
  static fileExt(url: string): string {
    let path: string = url;
    const q: number = path.indexOf('?');
    if (q >= 0) {
      path = path.substring(0, q);
    }
    let m: RegExpExecArray | null = /\.([a-zA-Z0-9]{2,5})$/.exec(path);
    if (m === null) {
      // path 没有扩展名（教务附件是 /ftp/<96hex>?filename=xxx.xlsx），退回 filename 参数
      const fn: RegExpExecArray | null = /[?&]filename=([^&]+)/i.exec(url);
      if (fn !== null) {
        let decoded: string = fn[1];
        try {
          decoded = decodeURIComponent(decoded);
        } catch (e) {
          // 编码异常就用原文
        }
        m = /\.([a-zA-Z0-9]{2,5})$/.exec(decoded);
      }
    }
    if (m === null) {
      return '';
    }
    const ext: string = m[1].toUpperCase();
    return SiteHTML.FILE_EXT_RE.test(`.${ext}`) ? ext : '';
  }

  /** 从 URL 取文件名（decode 后去掉目录与 query），取不到返回空串 */
  static fileNameOf(url: string): string {
    let path: string = url;
    const q: number = path.indexOf('?');
    if (q >= 0) {
      // 博达/教务的附件名常放在 filename= 参数里，优先用它
      const fn: RegExpExecArray | null = /[?&]filename=([^&]+)/i.exec(url);
      if (fn !== null) {
        try {
          return decodeURIComponent(fn[1]).trim();
        } catch (e) {
          // 编码异常就退回路径名
        }
      }
      path = path.substring(0, q);
    }
    const slash: number = path.lastIndexOf('/');
    const name: string = slash >= 0 ? path.substring(slash + 1) : path;
    if (name.length === 0) {
      return '';
    }
    try {
      return decodeURIComponent(name).trim();
    } catch (e) {
      return name.trim();
    }
  }

  /**
   * 取「从 startRe 命中的容器开始、到该容器自身闭合为止」的内部 HTML。
   *
   * 为什么需要它：sliceFrom 靠「页脚标记」判结束，模板一改版就漏。
   * 实测 www.njmu.edu.cn 的正文容器结束于 `</div></div>`，后面紧跟
   * `<div class="inforight"><h1 class="arti_title">推荐阅读</h1>`——右侧栏的 20 条
   * 相关新闻会被当成正文吃掉。DOM 深度配平才是正确判据。
   *
   * 配平失败（编辑器产物里有未闭合 div）时退回「取到文末」，再做一次尾部清理。
   */
  static sliceBlock(html: string, startRe: RegExp): string {
    startRe.lastIndex = 0;
    const m: RegExpExecArray | null = startRe.exec(html);
    if (m === null) {
      return '';
    }
    const from: number = m.index + m[0].length;
    let depth: number = 1;
    let body: string = '';
    const tagRe: RegExp = /<\/?div\b[^>]*>/gi;
    tagRe.lastIndex = from;
    let t: RegExpExecArray | null = tagRe.exec(html);
    while (t !== null) {
      if (t[0].startsWith('</')) {
        depth--;
        if (depth === 0) {
          body = html.substring(from, t.index);
          break;
        }
      } else if (!t[0].endsWith('/>')) {
        depth++;
      }
      t = tagRe.exec(html);
    }
    if (body.length === 0) {
      body = html.substring(from);
    }
    // 尾部清理：正文之后常跟着「推荐阅读 / 相关新闻 / 页脚」，按最早出现的标记切掉
    const tails: string[] = [
      '<div class="inforight', '<div class="zrxw', '<h1 class="arti_title">推荐阅读',
      '<div class="arti_read', '<div class="news_footer', '<div class="arti_footer',
      '<div class="footer', '<div id="footer', '<!-- 正文结束', '<script'
    ];
    let end: number = body.length;
    for (let i: number = 0; i < tails.length; i++) {
      const at: number = body.indexOf(tails[i]);
      if (at > 0 && at < end) {
        end = at;
      }
    }
    return body.substring(0, end);
  }

  /**
   * 富文本 → 块数组，供原生 Text / Image / 列表逐块渲染。
   *
   * 段切分顺序（顺序敏感，改错就会出乱码）：
   *   ① 表格整块摘出换占位符 —— 若先切段，<td> 里的文字会按 <br>/<tr> 拼成一长行
   *   ② <h1>~<h6> 换成 @@Hn@@ 标记 —— 保留标题级别（切完就分不清是标题还是正文了）
   *   ③ 块级结束标签统一换成换行标记，再 split
   */
  static richToBlocks(html: string, baseUrl: string): SiteBlock[] {
    const out: SiteBlock[] = [];
    if (html.length === 0) {
      return out;
    }
    let body: string = html.length > MAX_RICH_LEN ? html.substring(0, MAX_RICH_LEN) : html;
    body = body
      .replace(/<script[\s\S]*?<\/script>/gi, ' ')
      .replace(/<style[\s\S]*?<\/style>/gi, ' ')
      .replace(/<!--[\s\S]*?-->/g, ' ')
      .replace(/<\/(o:p|w:[a-zA-Z]+|v:[a-zA-Z]+)[^>]*>/gi, '')
      .replace(/<(o:p|w:[a-zA-Z]+|v:[a-zA-Z]+)[^>]*>/gi, '');

    // ① 表格整块摘出
    const tables: string[][][] = [];
    const tblMarker: string = '\n@@TBL@@\n';
    body = body.replace(/<table[^>]*>[\s\S]*?<\/table>/gi, (m: string): string => {
      tables.push(SiteHTML.tableRows(m));
      return `${tblMarker}${tables.length - 1}\n`;
    });

    // ② 标题级别标记（开始标签，结束标签在 ③ 里当换行）
    body = body.replace(/<h([1-6])[^>]*>/gi, ' @@H$1@@ ');

    // ③ 块级边界 → 换行
    const split: string = body.replace(
      /<(br|\/p|\/div|\/h[1-6]|\/li|\/tr|\/section|\/blockquote|\/table)\s*\/?>/gi, '\n@@BR@@\n');
    const segs: string[] = split.split('@@BR@@');

    for (let i: number = 0; i < segs.length; i++) {
      let seg: string = segs[i];
      if (seg.trim().length === 0) {
        continue;
      }
      // 标题级别
      let level: number = 0;
      const hm: RegExpExecArray | null = /@@H([1-6])@@/.exec(seg);
      if (hm !== null) {
        level = Number.parseInt(hm[1], 10);
        seg = seg.replace(/@@H[1-6]@@/g, ' ');
      }
      // 段内元素按「出现位置」收集，最后与段落文字合并 —— 否则「详见附件：<a>x.docx</a>」
      // 会先输出附件卡、后输出「详见附件：」，读起来是倒的。
      const local: SiteBlock[] = [];
      const localPos: number[] = [];

      // 表格占位
      const tm: RegExpExecArray | null = /@@TBL@@\s*(\d+)/.exec(seg);
      if (tm !== null) {
        const idx: number = Number.parseInt(tm[1], 10);
        if (idx >= 0 && idx < tables.length && tables[idx].length > 0) {
          const tb: SiteBlock = new SiteBlock();
          tb.type = 'table';
          tb.rows = tables[idx];
          local.push(tb);
          localPos.push(tm.index);
        }
        seg = seg.replace(/@@TBL@@\s*\d+/g, ' ');
      }

      // 图片（懒加载站点把真地址放 data-src，src 是占位图）
      const imgRe: RegExp = /<img[^>]*?(?:data-src|data-original|src)\s*=\s*['"]([^'"]+)['"][^>]*>/gi;
      let im: RegExpExecArray | null = imgRe.exec(seg);
      while (im !== null) {
        const src: string = SiteHTML.abs(baseUrl, im[1]);
        if (src.length > 0 && !src.startsWith('data:') && !SiteHTML.isTinyImage(src)) {
          const blk: SiteBlock = new SiteBlock();
          blk.type = 'image';
          blk.value = src;
          local.push(blk);
          localPos.push(im.index);
        }
        im = imgRe.exec(seg);
      }
      seg = seg.replace(/<img[^>]*>/gi, ' ');

      // 附件链接：<a href="x.pdf">附件名</a>，把链接提成独立块（渲染成可点的文件卡）
      const aRe: RegExp = /<a[^>]*href\s*=\s*['"]([^'"]+)['"][^>]*>([\s\S]*?)<\/a>/gi;
      let aCursor: number = 0;
      let am: RegExpExecArray | null = aRe.exec(seg);
      while (am !== null) {
        const href: string = SiteHTML.abs(baseUrl, am[1]);
        const text: string = SiteHTML.strip(am[2]);
        if (href.length > 0 && SiteHTML.fileExt(href).length > 0) {
          const fb: SiteBlock = new SiteBlock();
          fb.type = 'file';
          fb.href = href;
          const fromUrl: string = SiteHTML.fileNameOf(href);
          fb.value = text.length > 0 ? text : fromUrl;
          local.push(fb);
          localPos.push(am.index);
          // 从正文里摘掉这条链接，避免文字重复出现
          seg = seg.substring(0, am.index) + ` ${seg.substring(am.index + am[0].length)}`;
          aRe.lastIndex = am.index + 1;
        }
        am = aRe.exec(seg);
        aCursor++;
        if (aCursor > 200) {
          break;      // 防御：异常 HTML 里死循环
        }
      }
      void aCursor;

      // 文字（整段被 <strong>/<b> 包住的短句提升为小标题，博达正文里很常见）
      const txt: string = SiteHTML.strip(seg);
      const strongOnly: boolean =
        /^\s*(?:<(?:p|div|span)[^>]*>)*\s*<(?:strong|b)>[\s\S]*<\/(?:strong|b)>\s*(?:<\/(?:p|div|span)>)*\s*$/i
          .test(seg.trim());
      const isShort: boolean = txt.length <= 40 && txt.indexOf('。') < 0 && txt.indexOf('；') < 0;
      const hasText: boolean = txt.length > 0;
      const headBlock: SiteBlock | null = hasText ? SiteHTML.textBlock(txt, level, strongOnly && isShort) : null;
      // 段首就有元素（如纯图片段）时文字后置；否则「引导语 + 附件」顺序才对
      const textFirst: boolean = hasText && (localPos.length === 0 || localPos[0] > 0);
      if (textFirst && headBlock !== null) {
        out.push(headBlock);
      }
      if (local.length > 0) {
        const order: number[] = [];
        for (let k: number = 0; k < localPos.length; k++) {
          order.push(k);
        }
        order.sort((a: number, b: number): number => localPos[a] - localPos[b]);
        for (let k: number = 0; k < order.length; k++) {
          out.push(local[order[k]]);
        }
      }
      if (!textFirst && headBlock !== null) {
        out.push(headBlock);
      }
    }
    return out;
  }

  /** 段落 → heading / text 块（level > 0 或 strongOnly 短句算小标题） */
  private static textBlock(txt: string, level: number, asHeading: boolean): SiteBlock {
    const b: SiteBlock = new SiteBlock();
    if (level > 0 || asHeading) {
      b.type = 'heading';
      b.level = level > 0 ? level : 3;
    } else {
      b.type = 'text';
    }
    b.value = txt;
    return b;
  }

  /** 追踪像素 / 空白占位图（1px spacer、blank.gif、loading 图）不算正文图片 */
  private static isTinyImage(url: string): boolean {
    return /(?:^|[\/_])(?:blank|spacer|pixel|1x1|loading)\b/i.test(url);
  }

  /** <table> → 二维文本；列数按最多的一行对齐（缺格补空串） */
  static tableRows(tableHtml: string): string[][] {
    const rows: string[][] = [];
    const trRe: RegExp = /<tr[^>]*>([\s\S]*?)<\/tr>/gi;
    let tr: RegExpExecArray | null = trRe.exec(tableHtml);
    let maxCols: number = 0;
    while (tr !== null) {
      const cells: string[] = [];
      const tdRe: RegExp = /<t[dh][^>]*>([\s\S]*?)<\/t[dh]>/gi;
      const raws: string[] = SiteHTML.all(tr[1], tdRe);
      for (let i: number = 0; i < raws.length; i++) {
        cells.push(SiteHTML.strip(raws[i]));
      }
      if (cells.length > 0) {
        if (cells.length > maxCols) {
          maxCols = cells.length;
        }
        rows.push(cells);
      }
      tr = trRe.exec(tableHtml);
    }
    for (let i: number = 0; i < rows.length; i++) {
      while (rows[i].length < maxCols) {
        rows[i].push('');
      }
    }
    return rows;
  }

  /**
   * 第一个 <table> → 二维字符串数组（每格取纯文本）。
   * 图书馆开放时间页整页只有一个表格，两列；单元格内是 <strong><span style> 嵌套，取文本即可。
   */
  static table(html: string): string[][] {
    const rows: string[][] = [];
    const tRe: RegExp = /<table[^>]*>([\s\S]*?)<\/table>/i;
    const t: RegExpExecArray | null = tRe.exec(html);
    if (t === null) {
      return rows;
    }
    const trRe: RegExp = /<tr[^>]*>([\s\S]*?)<\/tr>/gi;
    let tr: RegExpExecArray | null = trRe.exec(t[1]);
    while (tr !== null) {
      const cells: string[] = [];
      const tdRe: RegExp = /<t[dh][^>]*>([\s\S]*?)<\/t[dh]>/gi;
      const raws: string[] = SiteHTML.all(tr[1], tdRe);
      for (let i: number = 0; i < raws.length; i++) {
        cells.push(SiteHTML.strip(raws[i]));
      }
      if (cells.length > 0) {
        rows.push(cells);
      }
      tr = trRe.exec(t[1]);
    }
    return rows;
  }

  /**
   * 博达 CMS 文章 URL 里自带日期：`/2026/1030/c607a308750/page.htm` → `2026-10-30`。
   * 这是跨站通用的日期兜底（某些栏目的列表页根本不显示日期，如国交处）。
   */
  static dateFromUrl(url: string): string {
    const m: RegExpExecArray | null = /\/(\d{4})\/(\d{2})(\d{2})\//.exec(url);
    if (m === null) {
      return '';
    }
    return `${m[1]}-${m[2]}-${m[3]}`;
  }

  /**
   * 博达文章去重键：`/2026/1030/c607a308750/page.htm` → `a308750`。
   * 同一篇文章常同时挂在「要闻」与「工作动态」，跨栏目 articleId 稳定，可用它去重。
   * 非博达 URL 返回空串（调用方退化为按标题去重）。
   */
  static articleId(url: string): string {
    const m: RegExpExecArray | null = /\/c\d+a(\d+)\//.exec(url);
    return m !== null ? `a${m[1]}` : '';
  }

  /** 归一化标题（去空白/括号/标点），**仅用于去重比较**，不用于展示 */
  static normTitle(t: string): string {
    return t.replace(/[\s\u3000【】\[\]（）()：:·、,，。.！!？?\-—_|｜/]/g, '');
  }
}
