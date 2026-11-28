/**
 * 教务系统「通知公告」（正方 v5，jwpt.njmu.edu.cn）
 *
 * 抓包依据：2026-10-30 实测（列表 A 级 JSON / 详情 B 级 HTML / 附件 A 级直链）。
 *
 * 两个「消息」别接错（接口完全不通）：
 *   通知公告 → /xtgl/xwck_cxMoreXwList.html?doType=query   ← 本文件（教务处发的新闻/通知）
 *   消息中心 → /xtgl/index_cxDbsy.html?doType=query        ← JwApi.getNotices()（调课/换教室推送）
 *
 * 硬知识（全部实测）：
 *  · 列表用 **GET** 也能拿到 JSON，且参数比 POST 少 3 个（POST 的 sortName 要传 "+"，某些网关会转义）
 *  · 不传 `queryModel.showCount` 时服务端默认只回 10 条
 *  · `xwbt` 可能被截断 → 展示用 `xwbtqc`（完整标题）
 *  · `sfyd` / `sfzd` 是**字符串** "0"/"1"，不是 bool 也不是数字
 *  · `fbr` / `fbrxm` 在 15 条里有 5 条**整键缺失** → 只能当可选值，禁止断言非空
 *  · 越界页码不报错：200 + items:[]（要靠 page >= totalPage 停）
 *  · 会话过期是 **302 跳 authserver**，不是 401；而鸿蒙 http 模块会自动跟随 302 且不暴露最终 URL，
 *    所以只能靠「落地页判据」：JSON.parse 失败 + looksHtml / 详情页含 authserver 且不含 news_con
 *  · 附件 `../ftp/<96hex>?filename=<urlencoded>` → /jwglxt/ftp/...，下载**必须带 Cookie**
 *  · 打开详情会把该条 sfyd 由 "0" 置 "1"（服务端读时副作用），所以详情要缓存，避免无谓请求
 */
import { HttpClient, HttpResult, SessionExpiredError } from './HttpClient';
import { SiteBlock, SiteHTML } from './SiteHTML';
import { JwApi } from './JwApi';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { CacheTtl } from '../common/CacheTtl';
import { DataStore } from '../common/DataStore';
import { LogStore } from '../common/LogStore';
import { T } from '../common/I18n';
import { NoticeCardItem, NoticeDetail, NoticeFile, NoticePageData } from '../model/NoticeModels';
import { MockData } from '../mock/MockData';

/** 每页条数（与网页端一致） */
const PAGE_SIZE: number = 15;
/** 列表缓存 TTL：10 分钟（通知不是秒级数据，别把学校服务器当 CDN） */
const TTL_LIST: number = 10 * 60 * 1000;
/** 详情缓存 TTL：3 天（正文基本不再变；同时也避免反复触发「置已读」副作用） */
const TTL_DETAIL: number = 3 * 24 * 3600 * 1000;
/** 缓存键前缀（清缓存时按它批量删） */
const KEY_LIST: string = 'notice_jw_list_';
const KEY_DETAIL: string = 'notice_jw_detail_';
/**
 * 本地已读集合（xwbh 数组）。**不设 TTL**，前缀与 NOTICE_CACHE_PREFIX 相同 ⇒ 清缓存一并清掉。
 *
 * 为什么不能只靠「补丁列表缓存」：缓存 TTL 只有 10 分钟，而详情缓存有 3 天。
 * 打开一条 3 天前看过的通知 → 详情走缓存、**不发请求** → 服务端没机会把 sfyd 置 1，
 * 于是 10 分钟后列表重新拉取时又是未读，红点复活。所以必须有一份不随列表缓存过期的已读记录。
 */
const KEY_READ: string = 'notice_jw_read_set';
/** 集合上限：只留最近 400 条，避免无限增长（一页 15 条，够翻 26 页） */
const READ_MAX: number = 400;
export const NOTICE_CACHE_PREFIX: string = 'notice_jw_';

export class NoticeApi {
  /** 是否配置为 POST（默认 GET；若线上发现网关缓存导致列表不更新，把这里改 'POST' 即可） */
  static readonly LIST_METHOD: string = 'GET';

  // ── 列表 ──

  private static listPath(page: number, keyword: string): string {
    let p: string = `/jwglxt/xtgl/xwck_cxMoreXwList.html?doType=query`
      + `&queryModel.showCount=${PAGE_SIZE}`
      + `&queryModel.currentPage=${page}`
      + `&queryModel.sortName=`
      + `&queryModel.sortOrder=desc`;
    if (keyword.length > 0) {
      p += `&xwbt=${encodeURIComponent(keyword)}`;
    }
    return p;
  }

  private static postForm(page: number, keyword: string): Record<string, string> {
    const f: Record<string, string> = {
      '_search': 'false',
      'nd': `${Date.now()}`,
      'queryModel.showCount': `${PAGE_SIZE}`,
      'queryModel.currentPage': `${page}`,
      'queryModel.sortName': '+',
      'queryModel.sortOrder': 'desc',
      'time': '0'
    };
    if (keyword.length > 0) {
      f['xwbt'] = keyword;
    }
    return f;
  }

  /**
   * 抓一页教务通知。
   * @param page 页码（1 起）
   * @param keyword 标题模糊搜索（服务端 like），空串表示不过滤
   */
  static async fetchPage(page: number = 1, keyword: string = ''): Promise<NoticePageData> {
    const empty: NoticePageData = { page: 1, totalPage: 1, total: 0, items: [] };
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return empty;
    }
    const path: string = NoticeApi.listPath(page, keyword);
    const t0: number = Date.now();
    let res: HttpResult;
    try {
      res = NoticeApi.LIST_METHOD === 'POST'
        ? await HttpClient.postForm(path, NoticeApi.postForm(page, keyword))
        : await HttpClient.get(path);
    } catch (e) {
      // HttpClient 已在 isCasLoginPage 命中时抛 SessionExpiredError，这里原样上抛
      if (e instanceof SessionExpiredError) {
        throw e as Error;
      }
      LogStore.log('通知', '教务列表', '异常', LogStore.errorOf(e as Object));
      throw new Error(T('通知列表加载失败，请检查网络'));
    }
    if (res.code === 0) {
      throw new Error(T('网络不可用，请检查网络后重试'));
    }
    if (res.code === 301 || res.code === 302) {
      throw new SessionExpiredError(T('教务登录已失效，请重新登录'));
    }
    if (res.code !== 200) {
      throw new Error(`${T('通知列表加载失败')}（HTTP ${res.code}）`);
    }
    const data: NoticePageData = NoticeApi.parseList(res.body, page);
    LogStore.logNet('通知', '教务列表', `${data.items.length}条`,
      { url: path, status: `${res.code}`, cost: `${Date.now() - t0}ms` });
    return data;
  }

  static parseList(body: string, page: number): NoticePageData {
    const out: NoticePageData = { page: page, totalPage: 1, total: 0, items: [] };
    let root: ESObject;
    try {
      root = JSON.parse(body);
    } catch (e) {
      // 200 + HTML：被踢回 authserver 登录页（302 已被 http 模块自动跟随，只能看落地页）
      if (SiteHTML.looksHtml(body) || HttpClient.isCasLoginPage(body)) {
        throw new SessionExpiredError(T('教务登录已失效，请重新登录'));
      }
      throw new Error(T('通知列表解析失败'));
    }
    const r: Record<string, ESObject> = root as Record<string, ESObject>;
    out.page = NoticeApi.intOf(r, 'currentPage', page);
    out.totalPage = Math.max(1, NoticeApi.intOf(r, 'totalPage', 1));
    out.total = Math.max(0, NoticeApi.intOf(r, 'totalResult', 0));
    const raw: ESObject = r['items'];
    if (!Array.isArray(raw)) {
      return out;
    }
    const arr: ESObject[] = raw as ESObject[];
    for (let i: number = 0; i < arr.length; i++) {
      const it: Record<string, ESObject> = arr[i] as Record<string, ESObject>;
      const xwbh: string = NoticeApi.strOf(it, 'xwbh');
      if (xwbh.length === 0) {
        continue;
      }
      const full: string = NoticeApi.strOf(it, 'xwbtqc');
      const short: string = NoticeApi.strOf(it, 'xwbt');
      const fbrxm: string = NoticeApi.strOf(it, 'fbrxm');
      const fbr: string = NoticeApi.strOf(it, 'fbr');
      const nr: string = NoticeApi.strOf(it, 'fbnr');
      const hasFile: boolean = nr.indexOf('ke-insertfile') >= 0 || nr.indexOf('/ftp/') >= 0;
      const date: string = NoticeApi.strOf(it, 'fbsj');
      const publisher: string = fbrxm.length > 0 ? fbrxm : fbr;
      const item: NoticeCardItem = new NoticeCardItem();
      item.id = `jw:${xwbh}`;
      item.sourceKey = 'jw';
      item.sourceName = '教务处';
      item.badge = T('教务');
      item.title = full.length > 0 ? full : short;
      item.date = date;
      item.url = `${Const.JW_BASE_URL}/jwglxt/xtgl/xwck_ckXw.html?xwbh=${xwbh}&doType=save`;
      item.xwbh = xwbh;
      item.summary = SiteHTML.ellipsis(SiteHTML.strip(nr), 60);
      item.isTop = NoticeApi.strOf(it, 'sfzd') === '1';
      item.isUnread = NoticeApi.strOf(it, 'sfyd') === '0';
      item.extra = publisher;
      item.priority = 0;
      item.hasFile = hasFile;
      out.items.push(item);
    }
    // 本地已读记录优先级高于服务端 sfyd：详情走缓存时服务端根本不知道用户看过
    NoticeApi.applyReadSet(out.items);
    return out;
  }

  // ── 详情 ──

  /**
   * 抓教务通知详情（原生渲染）。
   * 命中缓存直接返回：打开详情会在服务端把 sfyd 置 1，重复请求是纯副作用。
   */
  static async fetchDetail(xwbh: string, force: boolean = false): Promise<NoticeDetail> {
    if (xwbh.length === 0) {
      return NoticeApi.emptyDetail('');
    }
    const key: string = `${KEY_DETAIL}${xwbh}`;
    if (!force) {
      const cached: NoticeDetail | null = NoticeApi.readDetailCache(key);
      if (cached !== null) {
        return cached;
      }
    }
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      const d: NoticeDetail = NoticeApi.emptyDetail(xwbh);
      const card: NoticeCardItem | undefined =
        MockData.noticeCards().find((it: NoticeCardItem): boolean => it.xwbh === xwbh);
      d.title = card !== undefined ? card.title : T('示例通知');
      d.publisher = card !== undefined ? card.sourceName : '';
      d.publishTime = card !== undefined ? `${card.date} 09:00:00` : '';
      d.views = '128';
      // 正文用摘要起头再补两段，保证详情页有真实的段落排版可看（不是一句占位）
      const lead: string = card !== undefined ? card.summary : '';
      d.text = `${lead}\n\n请各位同学互相转告，按要求及时完成相关事项。如有疑问请联系所在学院教务办公室。\n\n本页面为功能浏览模式的演示内容，不对应任何真实通知。`;
      const b1: SiteBlock = new SiteBlock();
      b1.type = 'text';
      b1.value = `各单位、各位同学：`;
      const b2: SiteBlock = new SiteBlock();
      b2.type = 'text';
      b2.value = lead.length > 0 ? lead : T('示例通知');
      const b3: SiteBlock = new SiteBlock();
      b3.type = 'text';
      b3.value = '请各位同学互相转告，按要求及时完成相关事项。如有疑问请联系所在学院教务办公室。';
      const b4: SiteBlock = new SiteBlock();
      b4.type = 'text';
      b4.value = '本页面为功能浏览模式的演示内容，不对应任何真实通知。';
      d.blocks = [b1, b2, b3, b4];
      d.files = [];
      d.at = Date.now();
      return d;
    }
    const path: string = `/jwglxt/xtgl/xwck_ckXw.html?xwbh=${encodeURIComponent(xwbh)}&doType=save`;
    let res: HttpResult;
    try {
      res = await HttpClient.get(path);
    } catch (e) {
      if (e instanceof SessionExpiredError) {
        throw e as Error;
      }
      LogStore.log('通知', '教务详情', '异常', LogStore.errorOf(e as Object));
      throw new Error(T('通知详情加载失败，请检查网络'));
    }
    if (res.code === 0) {
      throw new Error(T('网络不可用，请检查网络后重试'));
    }
    if (res.code === 301 || res.code === 302) {
      throw new SessionExpiredError(T('教务登录已失效，请重新登录'));
    }
    if (res.code !== 200 || res.body.length === 0) {
      throw new Error(`${T('通知详情加载失败')}（HTTP ${res.code}）`);
    }
    const d: NoticeDetail = NoticeApi.parseDetail(xwbh, res.body);
    if (d.title.length > 0) {
      NoticeApi.writeDetailCache(key, d);
    }
    return d;
  }

  /**
   * 详情 HTML → NoticeDetail。
   * 四个选择器就够：h3.text-center / h5.news_title1 span / div.news_con / a.ke-insertfile
   */
  static parseDetail(xwbh: string, html: string): NoticeDetail {
    const d: NoticeDetail = NoticeApi.emptyDetail(xwbh);
    // 详情页本身就是 HTML，不能靠「是不是 HTML」判过期：必须看是不是登录页且没有正文容器
    if (html.indexOf('news_con') < 0
      && (html.indexOf('authserver') >= 0 || html.indexOf('统一身份认证') >= 0)) {
      throw new SessionExpiredError(T('教务登录已失效，请重新登录'));
    }
    // ① 标题
    d.title = SiteHTML.pickText(html, /<h3[^>]*class="[^"]*text-center[^"]*"[^>]*>([\s\S]*?)<\/h3>/i);
    if (d.title.length === 0) {
      d.title = SiteHTML.pickText(html, /<h3[^>]*>([\s\S]*?)<\/h3>/i);
    }
    // ② 元信息（发布人整段可能缺失）
    const h5: RegExpExecArray | null =
      /<h5[^>]*class="[^"]*news_title1[^"]*"[^>]*>([\s\S]*?)<\/h5>/i.exec(html);
    if (h5 !== null) {
      const spans: string[] = SiteHTML.all(h5[1], /<span[^>]*>([\s\S]*?)<\/span>/gi);
      for (let i: number = 0; i < spans.length; i++) {
        const kv: string[] = SiteHTML.splitOnce(SiteHTML.strip(spans[i]));
        if (kv[0].indexOf('发布人') >= 0) {
          d.publisher = kv[1];
        } else if (kv[0].indexOf('发布时间') >= 0) {
          d.publishTime = kv[1];
        } else if (kv[0].indexOf('浏览') >= 0) {
          d.views = kv[1];
        }
      }
    }
    // ③ 正文（不要用非贪婪匹配 </div>：news_con 内部有嵌套 div，会在第一个内层就收手）
    const body: string = SiteHTML.sliceBlock(html,
      /<div[^>]*class="[^"]*news_con[^"]*"[^>]*>/i);
    d.text = SiteHTML.richToText(body);
    d.blocks = SiteHTML.richToBlocks(body, `${Const.JW_BASE_URL}/jwglxt/xtgl/xwck_ckXw.html`);
    // ④ 附件
    const files: NoticeFile[] = [];
    const re: RegExp = /<a[^>]*class="[^"]*ke-insertfile[^"]*"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/gi;
    let m: RegExpExecArray | null = re.exec(html);
    while (m !== null) {
      const href: string = SiteHTML.entities(m[1]);
      const text: string = SiteHTML.strip(m[2]);
      const f: NoticeFile = new NoticeFile();
      f.name = NoticeApi.fileNameOf(href, text);
      f.url = SiteHTML.abs(`${Const.JW_BASE_URL}/jwglxt/xtgl/xwck_ckXw.html`, href);
      files.push(f);
      if (m.index === re.lastIndex) {
        re.lastIndex += 1;
      }
      m = re.exec(html);
    }
    d.files = files;
    d.at = Date.now();
    return d;
  }

  /** 文件名取 `filename=` 参数并 decode（**不要**用 Content-Disposition：实测中文乱码） */
  static fileNameOf(href: string, anchorText: string): string {
    const i: number = href.indexOf('filename=');
    if (i >= 0) {
      let raw: string = href.substring(i + 9);
      const amp: number = raw.indexOf('&');
      if (amp >= 0) {
        raw = raw.substring(0, amp);
      }
      try {
        const name: string = decodeURIComponent(raw);
        if (name.length > 0) {
          return name;
        }
      } catch (e) {
        // 非法转义：退回 anchor 文本
      }
    }
    return anchorText.length > 0 ? anchorText : T('附件');
  }

  static emptyDetail(xwbh: string): NoticeDetail {
    const d: NoticeDetail = new NoticeDetail();
    d.xwbh = xwbh;
    d.blocks = [];
    d.files = [];
    return d;
  }

  // ── 缓存 ──

  /** 缓存新鲜度判定：口径统一走 CacheTtl（含时钟回拨 / 无戳的处理） */
  private static fresh(key: string, ttl: number): boolean {
    return CacheTtl.isFresh(key, ttl);
  }

  private static strOf(r: Record<string, ESObject>, key: string): string {
    const v: ESObject = r[key];
    if (v === undefined || v === null) {
      return '';
    }
    const t: string = `${v}`;
    return (t === 'null' || t === 'undefined') ? '' : t;
  }

  private static intOf(r: Record<string, ESObject>, key: string, def: number): number {
    const s: string = NoticeApi.strOf(r, key);
    if (s.length === 0) {
      return def;
    }
    const n: number = Number.parseInt(s, 10);
    return isNaN(n) ? def : n;
  }

  private static readDetailCache(key: string): NoticeDetail | null {
    if (!NoticeApi.fresh(key, TTL_DETAIL)) {
      return null;
    }
    const raw: string = DataStore.loadJSON(key);
    if (raw.length === 0) {
      return null;
    }
    try {
      const d: NoticeDetail = JSON.parse(raw) as NoticeDetail;
      // 结构校验：老版本/半截文件缺 blocks 会让页面崩
      if (d === null || !Array.isArray(d.blocks)) {
        return null;
      }
      return d;
    } catch (e) {
      return null;
    }
  }

  private static writeDetailCache(key: string, d: NoticeDetail): void {
    try {
      DataStore.cacheJSON(key, JSON.stringify(d));
    } catch (e) {
      // 缓存失败不影响展示
    }
  }

  /** 首页列表缓存（JSON），供首页卡与通知中心共用 */
  static saveListCache(page: number, data: NoticePageData): void {
    try {
      DataStore.cacheJSON(`${KEY_LIST}${page}`, JSON.stringify(data));
    } catch (e) {
    }
  }

  static loadListCache(page: number): NoticePageData | null {
    const key: string = `${KEY_LIST}${page}`;
    if (!NoticeApi.fresh(key, TTL_LIST)) {
      return null;
    }
    const raw: string = DataStore.loadJSON(key);
    if (raw.length === 0) {
      return null;
    }
    try {
      const d: NoticePageData = JSON.parse(raw) as NoticePageData;
      if (d === null || !Array.isArray(d.items)) {
        return null;
      }
      NoticeApi.applyReadSet(d.items);
      return d;
    } catch (e) {
      return null;
    }
  }

  // ── 本地已读集合 ──

  /** 读已读集合（损坏/缺失返回空数组，绝不抛异常） */
  private static readSet(): string[] {
    const raw: string = DataStore.get(KEY_READ);
    if (raw.length === 0) {
      return [];
    }
    try {
      const arr: string[] = JSON.parse(raw) as string[];
      return Array.isArray(arr) ? arr : [];
    } catch (e) {
      return [];
    }
  }

  /**
   * 把本地已读的条目打回「已读」。
   * 只影响教务条目（xwbh 非空的才有服务端已读概念），其它来源不碰。
   */
  static applyReadSet(items: NoticeCardItem[]): void {
    if (items.length === 0) {
      return;
    }
    const seen: string[] = NoticeApi.readSet();
    if (seen.length === 0) {
      return;
    }
    for (let i: number = 0; i < items.length; i++) {
      const it: NoticeCardItem = items[i];
      if (it.isUnread && it.xwbh.length > 0 && seen.indexOf(it.xwbh) >= 0) {
        it.isUnread = false;
      }
    }
  }

  /**
   * 本地标记已读（打开详情后不必回拉列表，避免红点不消失）。
   *
   * 写进**持久化**已读集合即可：`parseList` 与 `loadListCache` 都会调 `applyReadSet`，
   * 下次不论走网络还是走缓存，这一条都会被打成已读。
   * （不能只给列表缓存打补丁 —— 缓存 TTL 只有 10 分钟，过期后重拉就又是未读了。）
   *
   * 调用方还要顺手把**自己界面上的那个对象**标记掉：列表持有的是内存实例，
   * 重新读缓存才拿得到新状态，而返回上一页时并不会重读。
   */
  static markReadLocal(xwbh: string): void {
    if (xwbh.length === 0) {
      return;
    }
    const seen: string[] = NoticeApi.readSet();
    if (seen.indexOf(xwbh) >= 0) {
      return;
    }
    seen.push(xwbh);
    // 只保留最近 READ_MAX 条：xwbh 是 32 位串，无限增长会让这个键越写越慢
    while (seen.length > READ_MAX) {
      seen.shift();
    }
    try {
      DataStore.put(KEY_READ, JSON.stringify(seen));
    } catch (e) {
      // 写失败不影响本次会话（内存里已经标过）
    }
  }

  /** 清通知相关缓存（我的 → 清空缓存时调用） */
  static clearCache(): void {
    DataStore.removeByPrefix(NOTICE_CACHE_PREFIX);
  }
}
