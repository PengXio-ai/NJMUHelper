/**
 * 新闻 API — 解析南医大官网 www.njmu.edu.cn（栏目 URL 待接入南医大真实新闻栏目）
 */
import { http } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';
import { JwApi } from './JwApi';
import { SiteBlock, SiteHTML } from './SiteHTML';
import { AppState } from '../common/AppState';
import { DataStore } from '../common/DataStore';
import { DateUtil } from '../common/DateUtil';
import { LogStore } from '../common/LogStore';
import { T } from '../common/I18n';

export class NewsItem {
  title: string = '';
  url: string = '';
  date: string = '';
  thumb: string = '';
}

/**
 * 正文块 = SiteHTML.SiteBlock 的别名。
 * 直接继承而不是各写一份字段：解析器升级（新增表格/附件/标题块）时，
 * 新闻、教务通知、图书馆三处渲染不会因为字段不一致而丢内容。
 */
export class ContentBlock extends SiteBlock {}

export class NewsDetail {
  title: string = '';
  date: string = '';
  source: string = '';
  author: string = '';
  views: string = '';
  editor: string = '';
  blocks: ContentBlock[] = [];
}

/** 搜索结果项 */
export class SearchItem {
  title: string = '';
  url: string = '';
  date: string = '';
  category: string = '';
  source: string = '';
  thumb: string = '';
}

/** 学院（可订阅学院公告）条目 */
export interface CollegeEntry {
  name: string;
  domain: string;
}

export class NewsApi {
  static readonly BASE: string = 'https://www.njmu.edu.cn';
  /** 板块 → 列表页 URL（键 = NewsPage.tabs 标签短名；南医大官网真实栏目，2026-10 实测） */
  static readonly SECTION_URLS: Record<string, string> = {
    '要闻': 'https://www.njmu.edu.cn/606/list.htm',
    '综合': 'https://www.njmu.edu.cn/11543/list.htm',
    '科研': 'https://www.njmu.edu.cn/17575/list.htm',
    '媒体': 'https://www.njmu.edu.cn/mtny/list.htm'
  };

  /** 学院（可订阅学院公告）：名称 → 学院官网域名（2026-10 实测南医大各二级学院） */
  static readonly COLLEGES: CollegeEntry[] = [
    { name: '基础医学院', domain: 'jcyxy.njmu.edu.cn' },
    { name: '第一临床医学院', domain: 'dylc.njmu.edu.cn' },
    { name: '第二临床医学院', domain: 'erlin.njmu.edu.cn' },
    { name: '第三临床医学院', domain: 'www.njsdyyy.com.cn' },
    { name: '第四临床医学院', domain: 'silin.njmu.edu.cn' },
    { name: '公共卫生学院', domain: 'gwxy.njmu.edu.cn' },
    { name: '药学院', domain: 'yxy.njmu.edu.cn' },
    { name: '护理学院', domain: 'hlxy.njmu.edu.cn' },
    { name: '口腔医学院', domain: 'www.jsdental.cn' },
    { name: '生物医学工程与信息学院', domain: 'bmei.njmu.edu.cn' },
    { name: '康复医学院', domain: 'kfyxy.njmu.edu.cn' },
    { name: '医政学院', domain: 'yz.njmu.edu.cn' },
    { name: '医学影像学院', domain: 'yxyxxy.njmu.edu.cn' },
    { name: '外国语学院', domain: 'wgy.njmu.edu.cn' },
    { name: '儿科学院', domain: 'ekxy.njmu.edu.cn' },
    { name: '马克思主义学院', domain: 'marx.njmu.edu.cn' },
    { name: '康达学院', domain: 'kdx.njmu.edu.cn' },
    { name: '国际教育学院', domain: 'sie.njmu.edu.cn' }
  ];

  /** 学院官网首页 URL（跳转 WebView 用） */
  static collegeHome(domain: string): string {
    if (domain.startsWith('http')) {
      return domain;
    }
    return `https://${domain}/`;
  }
  /** 已下载的图片（避免重复请求）。上限 24 张，超出按插入顺序淘汰并 release */
  private static imgCache: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  private static readonly IMG_CACHE_MAX: number = 24;
  /** 缩略图地址缓存：页面 URL → 首图地址（DataStore 持久化，二次进入零请求） */
  private static thumbMap: Map<string, string> | null = null;
  private static readonly THUMB_KEY: string = 'news_thumb_map';
  private static readonly THUMB_MAX: number = 240;
  /** 详情 HTML 缓存：30 分钟内重进同一篇不再抓整页（列表取缩略图时顺带填充） */
  private static readonly DETAIL_TTL: number = 30 * 60 * 1000;
  private static detailCache: Map<string, string> = new Map<string, string>();
  private static detailAt: Map<string, number> = new Map<string, number>();

  /**
   * 正文 HTML 的磁盘缓存（filesDir/news_html）。
   *
   * 内存缓存只能管 30 分钟、12 篇，退出应用就没了；落到磁盘后：
   *   · 同一篇文章第二次打开不再走网络，点开即出正文
   *   · 断网时仍能读已经看过的稿子（校园网差的时候很有用）
   * 代价是占一点存储，因此有上限与过期：最多 30 篇 / 12 MB / 7 天，超出按修改时间淘汰。
   */
  private static readonly HTML_DIR: string = 'news_html';
  private static readonly HTML_MAX_FILES: number = 30;
  private static readonly HTML_MAX_BYTES: number = 12 * 1024 * 1024;
  private static readonly HTML_TTL: number = 7 * 24 * 60 * 60 * 1000;

  /**
   * 抓指定板块列表页（pageIndex 从 1 开始，>1 请求 listN.htm）。
   *
   * ⚠ 不再在这里逐条抓详情取缩略图：原来是 1 + 14 个整页请求并发，
   * 首屏要等十几秒，也容易被站点风控。改为 NewsRow 滚到可见时调 thumbFor() 按需取。
   */
  static async fetchPage(section: string, pageIndex: number): Promise<NewsItem[]> {
    // 功能浏览模式默认断网；隐藏调试模式（debugNetwork）开启后允许联网
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return [];
    }
    const base: string = NewsApi.SECTION_URLS[section] ?? NewsApi.SECTION_URLS[T('要闻')];
    let url: string = base;
    if (pageIndex > 1) {
      url = base.replace(/list\.htm$/i, `list${pageIndex}.htm`);
    }
    const t0: number = Date.now();
    const resp = await NewsApi.req(url, {
      expectDataType: http.HttpDataType.STRING,
      header: { 'User-Agent': NewsApi.UA, 'Accept-Language': 'zh-CN,zh;q=0.9' }
    });
    const items: NewsItem[] = NewsApi.parseList(resp.result as string);
    LogStore.logNet('新闻', `列表[${section}]`, `${items.length}条`,
      { url: url, status: `${resp.responseCode}`, cost: `${Date.now() - t0}ms` });
    return items;
  }

  /**
   * 统一请求出口。
   *
   * 直接 `http.createHttp().request(...)` 拿不到 HttpRequest 引用，也就没法 destroy，
   * 每次请求都会留下一个原生对象（新闻页滚一轮就是几十个）。这里用完立刻销毁。
   */
  private static async req(url: string, opt: http.HttpRequestOptions): Promise<http.HttpResponse> {
    const client: http.HttpRequest = http.createHttp();
    try {
      return await client.request(url, opt);
    } finally {
      client.destroy();
    }
  }

  private static readonly UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36';

  /** 缩略图缓存（懒加载：首次读盘） */
  private static thumbs(): Map<string, string> {
    if (NewsApi.thumbMap === null) {
      const m: Map<string, string> = new Map<string, string>();
      const raw: string = DataStore.get(NewsApi.THUMB_KEY);
      if (raw.length > 0) {
        try {
          const o: Record<string, string> = JSON.parse(raw) as Record<string, string>;
          const keys: string[] = Object.keys(o);
          for (let i: number = 0; i < keys.length; i++) {
            m.set(keys[i], o[keys[i]]);
          }
        } catch (e) {
          // 缓存损坏就当没有
        }
      }
      NewsApi.thumbMap = m;
    }
    return NewsApi.thumbMap;
  }

  /**
   * 列表行按需取首图地址（供缩略图用）。
   * 命中持久缓存直接返回；未命中才抓一次详情页并从正文取第一张图。
   * 失败返回空串（调用方显示占位图，不重试）。
   */
  static async thumbFor(pageUrl: string): Promise<string> {
    if (!NewsApi.isLocalUrl(pageUrl)) {
      return '';
    }
    const hit: string | undefined = NewsApi.thumbs().get(pageUrl);
    if (hit !== undefined && hit.length > 0) {
      return hit;
    }
    try {
      const html: string = await NewsApi.fetchHtml(pageUrl);
      const img: string = NewsApi.firstImage(html, pageUrl);
      if (img.length > 0) {
        NewsApi.putThumb(pageUrl, img);
      } else {
        NewsApi.putThumb(pageUrl, '');   // 空串也缓存：确认过没图，不必再抓
      }
      return img;
    } catch (e) {
      return '';
    }
  }

  private static putThumb(pageUrl: string, img: string): void {
    const m: Map<string, string> = NewsApi.thumbs();
    m.set(pageUrl, img);
    // 超上限：丢最早的一半（Map 保持插入序），避免无限增长把 preferences 撑大
    if (m.size > NewsApi.THUMB_MAX) {
      const keys: string[] = Array.from(m.keys());
      const drop: number = keys.length - Math.floor(NewsApi.THUMB_MAX / 2);
      for (let i: number = 0; i < drop; i++) {
        m.delete(keys[i]);
      }
    }
    const o: Record<string, string> = {};
    const all: string[] = Array.from(m.keys());
    for (let i: number = 0; i < all.length; i++) {
      const v: string | undefined = m.get(all[i]);
      o[all[i]] = v !== undefined ? v : '';
    }
    DataStore.put(NewsApi.THUMB_KEY, JSON.stringify(o));
  }

  /** 正文区域第一个 <img>（跳过模板 logo / 1px 占位图）；找不到返回空串 */
  private static firstImage(html: string, pageUrl: string): string {
    // 优先只看正文容器，页头的校徽/横幅不会混进来
    let region: string = html;
    const starts: RegExp[] = [
      /<div[^>]*class=['"][^'"]*wp_articlecontent/i,
      /<div[^>]*class=['"][^'"]*v_news_content/i,
      /<div[^>]*id=['"]vsb_content/i
    ];
    for (let i: number = 0; i < starts.length; i++) {
      const m: RegExpExecArray | null = starts[i].exec(html);
      if (m !== null) {
        region = html.substring(m.index);
        break;
      }
    }
    const imgRe: RegExp = /<img[^>]*?(?:data-src|data-original|src)\s*=\s*['"]([^'"]+)['"][^>]*>/gi;
    let m: RegExpExecArray | null = imgRe.exec(region);
    let guard: number = 0;
    while (m !== null) {
      const src: string = SiteHTML.abs(pageUrl, m[1]);
      if (src.length > 0 && !src.startsWith('data:') && src.indexOf('/tpl/') < 0
        && !/blank|spacer|pixel|1x1|loading/i.test(src)) {
        return src;
      }
      m = imgRe.exec(region);
      if (++guard > 60) {
        break;
      }
    }
    return '';
  }

  /** 抓 HTML 源码（详情与缩略图共用，30 分钟内命中内存缓存） */
  /** 正文缓存目录（filesDir 下，持久保存；无 Context 时返回空串） */
  private static htmlDir(): string {
    const ctx: common.Context | null = AppState.context;
    return ctx === null ? '' : `${ctx.filesDir}/${NewsApi.HTML_DIR}`;
  }

  /** 由 URL 生成稳定的文件名（DJB2，避免 URL 里的斜杠与问号） */
  private static fileKey(url: string): string {
    let h: number = 5381;
    for (let i: number = 0; i < url.length; i++) {
      h = (h * 33 + url.charCodeAt(i)) % 2147483647;
    }
    return `${h.toString(16)}_${url.length.toString(16)}`;
  }

  /** 读磁盘缓存；allowStale = true 时忽略 7 天过期（断网兜底用） */
  private static readHtmlDisk(url: string, allowStale: boolean): string {
    const dir: string = NewsApi.htmlDir();
    if (dir.length === 0) {
      return '';
    }
    const path: string = `${dir}/${NewsApi.fileKey(url)}.html`;
    try {
      if (!fileIo.accessSync(path)) {
        return '';
      }
      if (!allowStale) {
        const st: fileIo.Stat = fileIo.statSync(path);
        // mtime 是秒级时间戳
        if (Date.now() - st.mtime * 1000 > NewsApi.HTML_TTL) {
          return '';
        }
      }
      const text: string = fileIo.readTextSync(path);
      return text.length > 0 ? text : '';
    } catch (e) {
      return '';
    }
  }

  /** 写磁盘缓存（覆盖），随后按篇数/总量淘汰最旧的 */
  private static writeHtmlDisk(url: string, html: string): void {
    const dir: string = NewsApi.htmlDir();
    if (dir.length === 0 || html.length === 0) {
      return;
    }
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
      const path: string = `${dir}/${NewsApi.fileKey(url)}.html`;
      const file: fileIo.File = fileIo.openSync(path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, html);
      } finally {
        fileIo.closeSync(file);
      }
      NewsApi.trimHtmlDisk(dir);
    } catch (e) {
      // 缓存写失败不影响阅读
    }
  }

  /** 缓存淘汰：超过 30 篇或 12 MB，就按修改时间从最旧的开始删 */
  private static trimHtmlDisk(dir: string): void {
    try {
      const names: string[] = fileIo.listFileSync(dir);
      if (names.length <= NewsApi.HTML_MAX_FILES) {
        return;
      }
      const paths: string[] = [];
      const times: number[] = [];
      const sizes: number[] = [];
      let total: number = 0;
      for (let i: number = 0; i < names.length; i++) {
        const p: string = `${dir}/${names[i]}`;
        try {
          const st: fileIo.Stat = fileIo.statSync(p);
          paths.push(p);
          times.push(st.mtime);
          sizes.push(st.size);
          total += st.size;
        } catch (e) {
          // 单个文件读不到就跳过
        }
      }
      // 按修改时间升序（下标排序，避免再建对象数组）
      const order: number[] = [];
      for (let i: number = 0; i < paths.length; i++) {
        order.push(i);
      }
      order.sort((a: number, b: number) => times[a] - times[b]);
      let count: number = paths.length;
      for (let k: number = 0; k < order.length; k++) {
        if (count <= NewsApi.HTML_MAX_FILES && total <= NewsApi.HTML_MAX_BYTES) {
          break;
        }
        const idx: number = order[k];
        try {
          fileIo.unlinkSync(paths[idx]);
          total -= sizes[idx];
          count--;
        } catch (e) {
          // 忽略
        }
      }
    } catch (e) {
      // 目录不存在等：无需处理
    }
  }

  /** 把正文放进内存缓存（并维持 12 篇上限） */
  private static memoHtml(url: string, html: string): void {
    NewsApi.detailCache.set(url, html);
    NewsApi.detailAt.set(url, Date.now());
    if (NewsApi.detailCache.size > 12) {
      const oldest: string | undefined = NewsApi.detailCache.keys().next().value;
      if (oldest !== undefined) {
        NewsApi.detailCache.delete(oldest);
        NewsApi.detailAt.delete(oldest);
      }
    }
  }

  private static async fetchHtml(url: string, force: boolean = false): Promise<string> {
    if (!force) {
      // 1) 内存（30 分钟）
      const at: number | undefined = NewsApi.detailAt.get(url);
      const cached: string | undefined = NewsApi.detailCache.get(url);
      if (at !== undefined && cached !== undefined && Date.now() - at < NewsApi.DETAIL_TTL) {
        return cached;
      }
      // 2) 磁盘（7 天内）：第二次打开同一篇不再走网络
      const disk: string = NewsApi.readHtmlDisk(url, false);
      if (disk.length > 0) {
        NewsApi.memoHtml(url, disk);
        return disk;
      }
    }
    let html: string = '';
    try {
      const resp: http.HttpResponse = await NewsApi.req(url, {
        expectDataType: http.HttpDataType.STRING,
        header: { 'User-Agent': NewsApi.UA, 'Accept-Language': 'zh-CN,zh;q=0.9' }
      });
      html = typeof resp.result === 'string' ? resp.result as string : '';
    } catch (e) {
      // 断网 / 站点抖动：过期缓存也比空白页强
      const stale: string = NewsApi.readHtmlDisk(url, true);
      if (stale.length > 0) {
        NewsApi.memoHtml(url, stale);
        return stale;
      }
      // ArkTS 不允许抛任意类型，统一包成 Error
      throw new Error('网络请求失败');
    }
    if (html.length > 0) {
      NewsApi.memoHtml(url, html);
      NewsApi.writeHtmlDisk(url, html);
    }
    return html;
  }

  private static parseList(html: string): NewsItem[] {
    const items: NewsItem[] = [];
    // 南医大官网真实 DOM（博达 CMS simpleList）：
    // <li class="news n1 clearfix"><span class="news_title"><a href='...' target='_blank' title='标题'>标题</a></span>
    // <span class="news_meta">2026-10-16</span></li>（注意 href/title 为单引号属性）
    const liRegex = /<li[^>]*class="news[^"]*"[^>]*>([\s\S]*?)<\/li>/gi;
    let liMatch: RegExpExecArray | null;
    while ((liMatch = liRegex.exec(html)) !== null) {
      const li: string = liMatch[1];
      // 分支一：<a href='...' title='标题'>（博达 simpleList，title 属性为纯标题）
      // 分支二：<a href='...'>内文标题</a>
      const aTitled = /<a[^>]*href=['"]([^'"]+)['"][^>]*title=['"]([^'"]*)['"][^>]*>/i.exec(li);
      const aInner = aTitled !== null ? null : /<a[^>]*href=['"]([^'"]+)['"][^>]*>([\s\S]*?)<\/a>/i.exec(li);
      const href: string = aTitled !== null ? aTitled[1] : (aInner !== null ? aInner[1] : '');
      let finalTitle: string = aTitled !== null
        ? aTitled[2].trim()
        : (aInner !== null ? aInner[2].replace(/<[^>]+>/g, '').trim() : '');
      if (href.length === 0 || finalTitle.length <= 1) { continue; }
      const dMatch = /<span[^>]*class="news_meta"[^>]*>([\s\S]*?)<\/span>/i.exec(li);
      const url: string = href.startsWith('http') ? href : NewsApi.BASE + href;
      items.push({
        title: finalTitle,
        url: url,
        date: dMatch !== null ? dMatch[1].replace(/<[^>]+>/g, '').trim() : '',
        thumb: ''
      });
    }
    // 兜底：旧版 column-news-item 结构（其他博达站点）
    if (items.length === 0) {
      const itemRegex = /<a[^>]*class="[^"]*column-news-item[^"]*"[^>]*href="([^"]*)"[^>]*>([\s\S]*?)<\/a>/gi;
      let itMatch: RegExpExecArray | null;
      while ((itMatch = itemRegex.exec(html)) !== null) {
        const href: string = itMatch[1];
        const body: string = itMatch[2];
        const tMatch = /<span[^>]*class="[^"]*column-news-title[^"]*"[^>]*>([\s\S]*?)<\/span>/i.exec(body);
        const dMatch = /<span[^>]*class="[^"]*column-news-date[^"]*"[^>]*>([\s\S]*?)<\/span>/i.exec(body);
        const url: string = href.startsWith('http') ? href : NewsApi.BASE + href;
        items.push({
          title: tMatch !== null ? tMatch[1].replace(/<[^>]+>/g, '').trim() : '',
          url: url,
          date: dMatch !== null ? dMatch[1].replace(/<[^>]+>/g, '').trim() : '',
          thumb: ''
        });
      }
    }
    return items;
  }

  /**
   * 相关阅读：博达 CMS 的文章地址自带栏目（`/2026/1030/c606a308749/page.htm`），
   * 用同一栏目的列表页取最新若干条，排除当前文章即可。
   * 抓不到就返回空数组——详情页据此不显示该区块，不打扰阅读。
   */
  static async related(url: string, limit: number): Promise<NewsItem[]> {
    const out: NewsItem[] = [];
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return out;
    }
    const m: RegExpExecArray | null = /\/c([a-zA-Z0-9_]+?)a(\d+)(?:\/|\.|$)/i.exec(url);
    if (m === null) {
      return out;
    }
    const listUrl: string = `${NewsApi.BASE}/${m[1]}/list.htm`;
    try {
      const t0: number = Date.now();
      const resp = await NewsApi.req(listUrl, { expectDataType: http.HttpDataType.STRING });
      if (resp.responseCode !== 200) {
        return out;
      }
      const all: NewsItem[] = NewsApi.parseList(resp.result as string);
      LogStore.logNet('新闻', '相关阅读', `${all.length}条`,
        { url: listUrl, status: `${resp.responseCode}`, cost: `${Date.now() - t0}ms` });
      for (let i: number = 0; i < all.length && out.length < limit; i++) {
        if (all[i].url === url) {
          continue;
        }
        out.push(all[i]);
      }
    } catch (e) {
      // 相关阅读拿不到不影响正文；这里不抛，避免详情页被拖成失败态
    }
    return out;
  }

  static async fetchDetailByUrl(url: string, force: boolean = false): Promise<NewsDetail> {
    // 功能浏览模式默认断网（详情跟随列表，避免联网）；调试模式开启后允许
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return NewsApi.mockDetail(url);
    }
    const t0: number = Date.now();
    const html: string = await NewsApi.fetchHtml(url, force);
    const d: NewsDetail = NewsApi.parseDetail(html, url);
    LogStore.logNet('新闻', '详情', `${d.blocks.length}块`,
      { url: url, cost: `${Date.now() - t0}ms`, status: `${html.length}B` });
    return d;
  }

  /**
   * 下载图片（带防盗链请求头）→ PixelMap，带内存缓存。
   *
   * @param maxW 解码目标宽度（**px**）。0 = 按原图尺寸解码（详情页正文图仍走这条）。
   *             列表缩略图只需 100vp 宽，而新闻站原图常在 1200px 以上：
   *             按原尺寸解出来单张就是 3~4MB 位图，`cachedCount` 十几行叠起来几十 MB，
   *             GC 一跑就是掉帧。缩放到显示宽度后内存降到 1/4 以下，肉眼无差。
   * ⚠ 缓存键必须带上 maxW：同一条新闻的缩略图（小）和头条大图（大）共用同一个 url，
   *   只按 url 做键会让先到的那张把另一档也顶掉，表现为「头条糊成马赛克」或「缩略图被撑大」。
   */
  static async fetchImage(url: string, maxW: number = 0): Promise<image.PixelMap> {
    // 功能浏览模式默认断网；调试模式开启后允许
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      throw new Error('offline');
    }
    const key: string = maxW > 0 ? `${url}#${maxW}` : url;
    const cached = NewsApi.imgCache.get(key);
    if (cached !== undefined) {
      return cached;
    }
    // 图片自己管连接：二进制结果必须在 destroy 之前交给解码器，
    // 不能先销毁连接再拿着 buffer 用（那样拿到的可能是已经无效的内存）
    const client: http.HttpRequest = http.createHttp();
    try {
      const resp: http.HttpResponse = await client.request(url, {
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        header: {
          'Referer': NewsApi.BASE + '/',
          'User-Agent': NewsApi.UA,
          'Accept': 'image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8',
          'Accept-Language': 'zh-CN,zh;q=0.9'
        }
      });
      const buffer: ArrayBuffer = resp.result as ArrayBuffer;
      const src: image.ImageSource = image.createImageSource(buffer);
      let pm: image.PixelMap;
      try {
        pm = await NewsApi.decode(src, maxW);
      } finally {
        src.release();
      }
      NewsApi.putImg(key, pm);
      return pm;
    } finally {
      client.destroy();
    }
  }

  /**
   * 按目标宽度解码。`maxW <= 0` 或原图本来就比目标小 → 原样解码。
   *
   * `desiredSize` 交给解码器在**解码阶段**做缩放（而不是解出全尺寸再缩），
   * 这样峰值内存只有目标尺寸那一份，不会出现「解大图时瞬间几十 MB」。
   */
  private static async decode(src: image.ImageSource, maxW: number): Promise<image.PixelMap> {
    if (maxW <= 0) {
      return await src.createPixelMap();
    }
    const info: image.ImageInfo = await src.getImageInfo();
    const sw: number = info.size.width;
    const sh: number = info.size.height;
    if (sw <= 0 || sh <= 0 || sw <= maxW) {
      return await src.createPixelMap();
    }
    const ratio: number = maxW / sw;
    const opts: image.DecodingOptions = {
      desiredSize: { width: Math.round(maxW), height: Math.max(1, Math.round(sh * ratio)) },
      desiredPixelFormat: image.PixelMapFormat.RGBA_8888
    };
    return await src.createPixelMap(opts);
  }

  /**
   * 是否可在 App 内解析渲染的校内站点。
   *
   * 从「只认 www.njmu.edu.cn」放宽到「所有 *.njmu.edu.cn」—— 通知公告四源里的
   * 学工处 pgy / 科研院 kjc / 图书馆 lib 都是博达 CMS 子站，正文结构与主站同模板，
   * 走原生详情页比塞 WebView 快，还能沿用阅读进度与字号设置。
   *
   * 两个例外必须留给 WebView：
   *   · jwpt  教务详情要 JSESSIONID，请求得带 Cookie，WebView 之外拿不到会话
   *   · meta  馆藏 OPAC 是 Vue 单页，HTML 里没有正文
   */
  static isLocalUrl(url: string): boolean {
    const m: RegExpExecArray | null = /^https?:\/\/([^\/:?#]+)/i.exec(url);
    if (m === null) {
      return false;
    }
    const host: string = m[1].toLowerCase();
    if (host !== 'njmu.edu.cn' && !host.endsWith('.njmu.edu.cn')) {
      return false;
    }
    if (host.startsWith('jwpt.') || host.startsWith('meta.')) {
      return false;
    }
    return true;
  }

  /**
   * 清理图片缓存。
   *
   * 只丢引用、不显式 release：同一个 PixelMap 会被新闻详情页的图片块直接持有，
   * 这里若 release，正显示着的图就变成了已释放对象（渲染会异常甚至崩溃）。
   * PixelMap 是带引用计数的 Native 对象，引用归零后由回收机制释放。
   */
  /**
   * 清除新闻模块的数据缓存（内存正文 + 磁盘正文）。
   * 保留缩略图地址表与收藏：那些是用户数据而不是缓存，清了会让列表把每张图重新抓一遍。
   */
  static clearDataCache(): void {
    NewsApi.detailCache.clear();
    NewsApi.detailAt.clear();
    NewsApi.imgCache.clear();
    // 通知详情页把它自己那份图片表也清掉（那张表在 view 层，见 BodyImage 的注释）
    const rev: number = AppStorage.get<number>('newsCacheRev') ?? 0;
    AppStorage.setOrCreate('newsCacheRev', rev + 1);
    const dir: string = NewsApi.htmlDir();
    if (dir.length === 0) {
      return;
    }
    try {
      const names: string[] = fileIo.listFileSync(dir);
      for (let i: number = 0; i < names.length; i++) {
        try {
          fileIo.unlinkSync(`${dir}/${names[i]}`);
        } catch (e) {
          // 单个文件删不掉就跳过
        }
      }
    } catch (e) {
      // 目录不存在
    }
  }

  /**
   * 清理图片缓存。
   *
   * 只丢引用、不显式 release：同一个 PixelMap 会被新闻详情页的图片块直接持有，
   * 这里若 release，正显示着的图就变成了已释放对象（渲染会异常甚至崩溃）。
   * PixelMap 是带引用计数的 Native 对象，引用归零后由回收机制释放。
   */
  static clearCache(): void {
    NewsApi.imgCache.clear();
  }

  /**
   * 写入缩略图缓存，超出上限时淘汰最早的一张。
   *
   * 淘汰同样只从表里移除、不 release：这张图可能仍被详情页的图片块引用着
   * （详情页一次会下载整篇文章的图，长文超过 24 张时必然命中淘汰）。
   */
  private static putImg(url: string, pm: image.PixelMap): void {
    if (NewsApi.imgCache.size >= NewsApi.IMG_CACHE_MAX) {
      const oldest: string | undefined = NewsApi.imgCache.keys().next().value;
      if (oldest !== undefined) {
        NewsApi.imgCache.delete(oldest);
      }
    }
    NewsApi.imgCache.set(url, pm);
  }

  /** 站内搜索：POST 官方搜索接口，按页返回（每页 10 条左右） */
  static async search(keyword: string, pageIndex: number): Promise<SearchItem[]> {
    // 功能浏览模式默认断网；调试模式开启后允许
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return NewsApi.mockSearch(keyword, pageIndex);
    }
    const jsonStr: string = JSON.stringify([
      { 'field': 'pageIndex', 'value': pageIndex },
      { 'field': 'group', 'value': 0 },
      { 'field': 'searchType', 'value': 1 },
      { 'field': 'keyword', 'value': keyword },
      { 'field': 'recommend', 'value': '' },
      { 'field': 4, 'value': '' },
      { 'field': 5, 'value': '' },
      { 'field': 6, 'value': '' },
      { 'field': 7, 'value': '' }
    ]);
    const encoder: util.TextEncoder = new util.TextEncoder();
    const bytes: Uint8Array = encoder.encodeInto(jsonStr);
    const b64: util.Base64Helper = new util.Base64Helper();
    const searchInfo: string = b64.encodeToStringSync(bytes);

    const resp = await NewsApi.req(
      'https://www.njmu.edu.cn/_web/_search/api/searchCon/create.rst?_p=YXM9NjEmdD04NjcmZD0yNzI1JnA9MSZtPVNOJg__&tt=' + Math.random(),
      {
        method: http.RequestMethod.POST,
        header: {
          'Referer': 'https://www.njmu.edu.cn/main.htm',
          'Content-Type': 'application/x-www-form-urlencoded; charset=utf-8',
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0 Safari/537.36'
        },
        extraData: `searchInfo=${searchInfo}`,
        expectDataType: http.HttpDataType.STRING
      });
    const json: Record<string, Object> = JSON.parse(resp.result as string) as Record<string, Object>;
    const html: string = typeof json['data'] === 'string' ? json['data'] as string : '';
    return NewsApi.parseSearch(html);
  }

  /**
   * 演示模式搜索结果。
   *
   * 不复用 NewsPage 里的 MOCK_NEWS —— 那是 `NewsItem`（板块列表用），
   * 这里要 `SearchItem`（带 category / source，结果行还要显示这两列）。
   * 关键词为空直接返回空（与真实检索行为一致），不兜底成全部，
   * 否则用户清空搜索框时会看到一堆莫名其妙的「命中结果」。
   */
  private static mockSearch(keyword: string, pageIndex: number): SearchItem[] {
    const kw: string = keyword.trim().toLowerCase();
    if (kw.length === 0) {
      return [];
    }
    const pool: SearchItem[] = [];
    const mk = (title: string, date: string, category: string, source: string, idx: number): SearchItem => {
      const it: SearchItem = new SearchItem();
      it.title = title;
      it.url = `mock://njmu-search/s${idx}`;
      it.date = date;
      it.category = category;
      it.source = source;
      it.thumb = '';
      return it;
    };
    const seeds: SearchItem[] = [
      mk('关于 2026-2027 学年第一学期期末考试安排的通知', '2026-11-04', '通知公告', '教务处', 1),
      mk('学校召开 2026 年秋季学期工作部署会议', '2026-11-03', '南医要闻', '党委宣传部', 2),
      mk('关于开展本学期教学质量评价工作的通知', '2026-10-31', '通知公告', '教务处', 3),
      mk('基础医学院举办第十届青年教师教学竞赛', '2026-10-28', '综合新闻', '基础医学院', 4),
      mk('我校科研团队在《Nature》子刊发表最新研究成果', '2026-10-25', '科研动态', '科研院', 5),
      mk('2026 年国家奖学金、励志奖学金评审工作启动', '2026-10-22', '通知公告', '学生工作处', 6),
      mk('南医大附属医院完成省内首例机器人辅助手术', '2026-10-19', '媒体报道', '附属医院', 7),
      mk('关于江宁校区部分区域计划停电的通知', '2026-10-16', '通知公告', '后勤保障处', 8)
    ];
    for (let i: number = 0; i < seeds.length; i++) {
      const s: SearchItem = seeds[i];
      if (s.title.toLowerCase().indexOf(kw) >= 0 || s.category.toLowerCase().indexOf(kw) >= 0
        || s.source.toLowerCase().indexOf(kw) >= 0) {
        pool.push(s);
      }
    }
    const per: number = 10;
    const from: number = Math.max(0, (pageIndex - 1) * per);
    return pool.slice(from, from + per);
  }

  /**
   * 演示模式新闻正文。
   *
   * 原实现直接 `new NewsDetail()`（标题、正文全空），点进详情就是一张白纸 ——
   * 邀测最容易被当成「详情页坏了」。这里按 URL 里的板块前缀给一段像样的正文。
   * `mock://njmu-news/<板块>/<序号>` 与 `mock://njmu-search/s<序号>` 都走这里。
   */
  private static mockDetail(url: string): NewsDetail {
    const d: NewsDetail = new NewsDetail();
    const isSearch: boolean = url.indexOf('/njmu-search/') >= 0;
    d.title = isSearch ? '示例新闻：搜索结果详情' : '示例新闻：学校近期工作动态';
    d.date = DateUtil.format(new Date());
    d.source = '党委宣传部';
    d.author = '南医宣';
    d.views = '236';
    d.editor = '新闻中心';
    const texts: string[] = [
      '近日，学校围绕人才培养与学科建设开展了一系列工作，各学院、各部门积极落实相关部署。',
      '会议指出，要坚持以学生为中心，持续优化教学组织与资源配置，把每一项具体工作做细做实。',
      '下一步，学校将进一步健全沟通反馈机制，及时回应师生关切，推动各项事业高质量发展。'
    ];
    const blocks: ContentBlock[] = [];
    for (let i: number = 0; i < texts.length; i++) {
      const b: ContentBlock = new ContentBlock();
      b.type = 'text';
      b.value = texts[i];
      blocks.push(b);
    }
    const tail: ContentBlock = new ContentBlock();
    tail.type = 'text';
    tail.value = '本页面为功能浏览模式的演示内容，不对应任何真实新闻。';
    blocks.push(tail);
    d.blocks = blocks;
    return d;
  }

  /** 解析搜索结果 data HTML → SearchItem[] */
  private static parseSearch(html: string): SearchItem[] {
    const items: SearchItem[] = [];
    const itemRegex = /<div class="result_item[\s\S]*?(?=<div class="result_item|$)/gi;
    let itMatch: RegExpExecArray | null;
    while ((itMatch = itemRegex.exec(html)) !== null) {
      const block: string = itMatch[0];
      const aMatch = /<a href='([^']*)'[^>]*>([\s\S]*?)<\/a>/i.exec(block);
      if (aMatch === null) { continue; }
      const item: SearchItem = new SearchItem();
      item.url = aMatch[1];
      item.title = aMatch[2].replace(/<[^>]+>/g, '').trim();
      const dm = /发布时间:([\d-]+)/.exec(block);
      item.date = dm !== null ? dm[1] : '';
      const cm = /目录:([^<]*(?:<[^>]+>[^<]*)*)<\/span>/i.exec(block);
      item.category = cm !== null ? cm[1].replace(/<[^>]+>/g, '').trim() : '';
      const sm = /出处:([^<]*(?:<[^>]+>[^<]*)*)<\/span>/i.exec(block);
      item.source = sm !== null ? sm[1].replace(/<[^>]+>/g, '').trim() : '';
      const im = /<img[^>]*class="item_image"[^>]*src="([^"]*)"/i.exec(block);
      if (im !== null) {
        let src: string = im[1];
        if (src.startsWith('/')) { src = NewsApi.BASE + src; }
        item.thumb = src;
      }
      items.push(item);
    }
    return items;
  }

  /**
   * 详情页解析：一套逻辑覆盖两大类模板
   *   ① 主站/学院站（博达 wp_articlecontent）：h1.arti_title + p.arti_metas + div.wp_articlecontent
   *   ② 图书馆等子站（博达 v_news_content）：h1.arti_title + p.xxly（两个 span）+ div.v_news_content
   *
   * 正文一律走 SiteHTML.sliceBlock + richToBlocks，不再用 `([\s\S]*?)</div>`：
   * 非贪婪匹配会在第一个内层就收手只剩开头一句；而靠页脚标记判结束又会把
   * 右栏「推荐阅读」整块吃进来。按容器自身 div 配平才两头都对。
   */
  private static parseDetail(html: string, pageUrl: string): NewsDetail {
    const d: NewsDetail = new NewsDetail();
    if (html.length === 0) {
      return d;
    }
    // 标题（兼容 arti_title 下划线、arti-title 连字符；再退 h1；最后退常见标题容器）
    let title: string =
      SiteHTML.pickText(html, /<h1[^>]*class=['"][^'"]*arti[_-]title[^'"]*['"][^>]*>([\s\S]*?)<\/h1>/i);
    if (title.length === 0) {
      title = SiteHTML.pickText(html, /<h1[^>]*>([\s\S]*?)<\/h1>/i);
    }
    if (title.length === 0) {
      title = SiteHTML.pickText(html,
        /<div[^>]*class=['"][^'"]*(?:article[_-]?title|news[_-]?title|v_news_title|title)[^'"]*['"][^>]*>([\s\S]*?)<\/div>/i);
    }
    d.title = title;

    // 元信息容器：主站 p.arti_metas；图书馆等子站 p.xxly
    const metasM: RegExpExecArray | null =
      /<p[^>]*class=['"][^'"]*arti[_-]metas[^'"]*['"][^>]*>([\s\S]*?)<\/p>/i.exec(html);
    const xxlyM: RegExpExecArray | null =
      /<p[^>]*class=['"][^'"]*xxly[^'"]*['"][^>]*>([\s\S]*?)<\/p>/i.exec(html);
    const meta: string = metasM !== null ? metasM[1] : (xxlyM !== null ? xxlyM[1] : '');
    if (meta.length > 0) {
      const dm: RegExpExecArray | null = /发布时间[：:]\s*(\d{4}-\d{2}-\d{2})/.exec(meta)
        ?? /发布日期[：:]\s*(\d{4}-\d{2}-\d{2})/.exec(meta);
      d.date = dm !== null ? dm[1] : '';
      const sm: RegExpExecArray | null = /来源[：:]\s*(.+?)(?:<\/span>|$)/i.exec(meta);
      const pm: RegExpExecArray | null = /发布者[：:]\s*(.+?)(?:<\/span>|$)/i.exec(meta);
      const rm: RegExpExecArray | null = /发布人[：:]\s*(.+?)(?:<\/span>|$)/i.exec(meta);
      d.source = SiteHTML.strip(sm !== null ? sm[1] : (pm !== null ? pm[1] : (rm !== null ? rm[1] : '')));
      const am: RegExpExecArray | null = /作者[：:]\s*(.+?)(?:摄影|<\/span>|$)/i.exec(meta);
      d.author = am !== null ? SiteHTML.strip(am[1]) : '';
      // 浏览量：浏览次数:<span class="WP_VisitCount">1513</span> / 浏览：1513
      const vm: RegExpExecArray | null = /浏览次数[：:]\s*(?:<[^>]+>)*\s*([\d,]+)/i.exec(meta)
        ?? /浏览[：:]\s*(?:<[^>]+>)*\s*([\d,]+)/i.exec(meta);
      d.views = vm !== null ? vm[1].trim() : '';
    }

    // 编辑 / 审核人：<div class="read" style="float:right">编辑:xxx 审核人:yyy</div>
    const readRegex = /<div[^>]*class="[^"]*read[^"]*"[^>]*>([\s\S]*?)<\/div>/gi;
    let readMatch: RegExpExecArray | null;
    while ((readMatch = readRegex.exec(html)) !== null) {
      const txt: string = SiteHTML.strip(readMatch[1]);
      if (txt.indexOf('编辑') >= 0 || txt.indexOf('审核') >= 0) {
        d.editor = txt;
        break;
      }
    }

    // 正文容器（依次尝试三种模板）。按容器自身 div 配平截取：
    // 靠页脚标记判结束会把右栏「推荐阅读」的 20 条相关新闻一并吃进正文（实测主站如此）。
    let bodyHtml: string = SiteHTML.sliceBlock(html,
      /<div[^>]*class=['"][^'"]*wp_articlecontent[^'"]*['"][^>]*>/i);
    if (bodyHtml.length === 0) {
      bodyHtml = SiteHTML.sliceBlock(html,
        /<div[^>]*class=['"][^'"]*v_news_content[^'"]*['"][^>]*>/i);
    }
    if (bodyHtml.length === 0) {
      bodyHtml = SiteHTML.sliceBlock(html,
        /<div[^>]*id=['"](?:vsb_content|vsb_content_2|content|article_content)['"][^>]*>/i);
    }
    if (bodyHtml.length === 0) {
      return d;
    }
    // 图片相对路径按文章自身地址解析（子站与主站不同源，不能再硬拼 www.njmu.edu.cn）
    const raw: SiteBlock[] = SiteHTML.richToBlocks(bodyHtml, pageUrl.length > 0 ? pageUrl : NewsApi.BASE);
    for (let i: number = 0; i < raw.length; i++) {
      const block: ContentBlock = new ContentBlock();
      block.type = raw[i].type;
      block.value = raw[i].value;
      block.level = raw[i].level;
      block.href = raw[i].href;
      block.rows = raw[i].rows;
      d.blocks.push(block);
    }
    return d;
  }
}
