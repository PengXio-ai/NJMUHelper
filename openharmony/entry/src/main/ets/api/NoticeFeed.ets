/**
 * 通知公告四源归并（教务 + 学校官网 + 学工处 + 科研院）
 *
 * 为什么要归并而不是各拉各的：
 *   学生要的「通知」分散在四个系统里 —— 选课/考试/重修在教务（jwpt），放假/停电在学校官网（607），
 *   奖助/宿舍在学工处（pgy），项目申报/学术活动在科研院（kjc）。按日期混排才有意义。
 *
 * 算法：k 路归并（每个源内部已按日期倒序，弹队首即全局有序），单源独立 pageIdx / hasMore / 失败计数。
 *   · 某源到底 → hasMore=false，其队列耗尽后被跳过，其它源继续
 *   · 某源失败 → 本轮跳过 + 失败计数 +1，连失败 2 次永久放弃（不阻塞、不清空已显示内容）
 *   · 去重 → 主键（jw:<xwbh> / <source>:a<articleId>）+ 「归一化标题|日期」二级去重
 *     （同一篇稿子常同时挂在「要闻」和「工作动态」，跨栏目 articleId 稳定）
 */
import { HttpClient, HttpResult, SessionExpiredError } from './HttpClient';
import { NoticeApi } from './NoticeApi';
import { SiteHTML } from './SiteHTML';
import { JwApi } from './JwApi';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { LogStore } from '../common/LogStore';
import { T } from '../common/I18n';
import { MockData } from '../mock/MockData';
import { NoticeCardItem, NoticePageData } from '../model/NoticeModels';

/** 博达 CMS 站点配置 */
interface BodaSource {
  key: string;
  name: string;
  badge: string;
  priority: number;
  /** 第 1 页地址（分页把 list.htm → listN.htm） */
  listUrl: string;
}

/** 单个源的游标与预取队列 */
class FeedSource {
  key: string = '';
  name: string = '';
  badge: string = '';
  priority: number = 9;
  /** 'jw' 走正方 JSON 接口；'boda' 走博达静态列表页 */
  kind: string = 'boda';
  listUrl: string = '';
  page: number = 0;
  hasMore: boolean = true;
  fails: number = 0;
  queue: NoticeCardItem[] = [];
}

/** 博达列表页内存缓存（首页与通知中心共用，10 分钟内不重复打学校服务器） */
interface BodaCache {
  items: NoticeCardItem[];
  at: number;
}

const BODA_TTL: number = 10 * 60 * 1000;

/** 三个博达源（2026-10-30 实测：模板两种，用一个通用解析器覆盖） */
const BODA_SOURCES: BodaSource[] = [
  {
    key: 'njmu',
    name: '学校官网',
    badge: '学校',
    priority: 1,
    listUrl: 'https://www.njmu.edu.cn/607/list.htm'
  },
  {
    key: 'pgy',
    name: '学工处',
    badge: '学工',
    priority: 2,
    listUrl: 'https://pgy.njmu.edu.cn/8448/list.htm'
  },
  {
    key: 'kjc',
    name: '科研院',
    badge: '科研',
    priority: 3,
    listUrl: 'https://kjc.njmu.edu.cn/18546/list.htm'
  }
];

export class NoticeFeed {
  private srcs: FeedSource[] = [];
  private seen: Map<string, boolean> = new Map<string, boolean>();
  private seenTitle: Map<string, boolean> = new Map<string, boolean>();
  /** 关键词 */
  private keyword: string = '';
  /** 演示模式下已发出的条数（翻页游标；真实链路靠各源的 page 字段） */
  private takeMock: number = 0;
  /** 博达列表页缓存（跨实例共享） */
  private static bodaCache: Map<string, BodaCache> = new Map<string, BodaCache>();

  constructor() {
    this.buildSources('');
  }

  private buildSources(keyword: string): void {
    const list: FeedSource[] = [];
    const jw: FeedSource = new FeedSource();
    jw.key = 'jw';
    jw.name = '教务处';
    jw.badge = T('教务');
    jw.priority = 0;
    jw.kind = 'jw';
    list.push(jw);
    for (let i: number = 0; i < BODA_SOURCES.length; i++) {
      const b: BodaSource = BODA_SOURCES[i];
      const s: FeedSource = new FeedSource();
      s.key = b.key;
      s.name = b.name;
      s.badge = T(b.badge);
      s.priority = b.priority;
      s.kind = 'boda';
      s.listUrl = b.listUrl;
      list.push(s);
    }
    this.srcs = list;
    this.keyword = keyword;
  }

  /** 重置（下拉刷新 / 切换关键词时调用，避免旧队列残留导致重复条目） */
  reset(keyword: string = ''): void {
    this.seen = new Map<string, boolean>();
    this.seenTitle = new Map<string, boolean>();
    this.takeMock = 0;
    this.buildSources(keyword);
  }

  /**
   * 演示模式候选池（关键词过滤 + 置顶/日期/来源优先级排序）。
   *
   * 关键词大小写不敏感，匹配标题 + 摘要 —— 与真实链路的服务端 like 行为对齐，
   * 这样演示时搜索框输什么都表现一致（空结果是正常表现，不要兜底成全部）。
   * `next()` 与 `isExhausted()` 必须共用本方法，否则两边的到底判定会不一致。
   */
  private static mockPool(keyword: string): NoticeCardItem[] {
    const all: NoticeCardItem[] = MockData.noticeCards();
    const kw: string = keyword.trim().toLowerCase();
    const pool: NoticeCardItem[] = kw.length === 0 ? all.slice() :
      all.filter((it: NoticeCardItem): boolean =>
        it.title.toLowerCase().indexOf(kw) >= 0 || it.summary.toLowerCase().indexOf(kw) >= 0);
    pool.sort((a: NoticeCardItem, b: NoticeCardItem): number => {
      if (a.isTop !== b.isTop) {
        return a.isTop ? -1 : 1;
      }
      if (a.date !== b.date) {
        return a.date > b.date ? -1 : 1;
      }
      return a.priority - b.priority;
    });
    return pool;
  }

  /** 已启用的来源（界面画来源 chip 用） */
  sourceKeys(): string[] {
    const out: string[] = [];
    for (let i: number = 0; i < this.srcs.length; i++) {
      out.push(this.srcs[i].key);
    }
    return out;
  }

  /** 各源中文名 / 角标 */
  sourceName(key: string): string {
    for (let i: number = 0; i < this.srcs.length; i++) {
      if (this.srcs[i].key === key) {
        return this.srcs[i].name;
      }
    }
    return key;
  }

  /**
   * 是否已彻底取完：所有源 hasMore=false 且队列为空。
   *
   * 注意不能只看队列空 —— 队列空但还有 hasMore 只代表「当前这轮预取用完了」，
   * next() 内部会再补一页。只有 hasMore 也全为 false 才是真的到底，
   * 界面据此显示「已全部加载」并停止 onReachEnd，避免用户滑到底时反复触发空请求。
   */
  isExhausted(): boolean {
    // 演示模式：游标走到池尾即到底（真实链路没有 page 概念，不能让 srcs.hasMore 的初值 true 骗过去）
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return this.takeMock >= NoticeFeed.mockPool(this.keyword).length;
    }
    for (let i: number = 0; i < this.srcs.length; i++) {
      if (this.srcs[i].hasMore || this.srcs[i].queue.length > 0) {
        return false;
      }
    }
    return true;
  }

  /** 取下一屏（默认 15 条）。内部完成「补页 → 归并 → 去重」 */
  async next(want: number = 15): Promise<NoticeCardItem[]> {
    // 功能浏览模式：直接切演示数据。
    // 必须拦在这里而不是各个页面里 —— 首页通知卡与通知中心是两个独立实例，
    // 在页面侧分别加分支迟早漏一个（漏了的那个会静默变成空列表）。
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      const page: NoticeCardItem[] = NoticeFeed.mockPool(this.keyword).slice(this.takeMock, this.takeMock + want);
      this.takeMock += page.length;
      return page;
    }
    const out: NoticeCardItem[] = [];
    let guard: number = 0;
    while (out.length < want && guard < 400) {
      guard = guard + 1;
      // ① 所有队列都空 → 给「还有更多」的源各补一页（并行，单源失败不阻塞）
      let allEmpty: boolean = true;
      for (let i: number = 0; i < this.srcs.length; i++) {
        if (this.srcs[i].queue.length > 0) {
          allEmpty = false;
          break;
        }
      }
      if (allEmpty) {
        let anyMore: boolean = false;
        for (let i: number = 0; i < this.srcs.length; i++) {
          if (this.srcs[i].hasMore) {
            anyMore = true;
          }
        }
        if (!anyMore) {
          break;
        }
        const jobs: Promise<void>[] = [];
        for (let i: number = 0; i < this.srcs.length; i++) {
          const s: FeedSource = this.srcs[i];
          if (s.hasMore && s.queue.length === 0) {
            jobs.push(this.fill(s));
          }
        }
        await Promise.all(jobs);
        continue;
      }
      // ② k 路归并：各队列取「最新」的队首
      let best: number = -1;
      for (let i: number = 0; i < this.srcs.length; i++) {
        if (this.srcs[i].queue.length === 0) {
          continue;
        }
        if (best < 0) {
          best = i;
          continue;
        }
        if (NoticeFeed.newer(this.srcs[i].queue[0], this.srcs[best].queue[0])) {
          best = i;
        }
      }
      if (best < 0) {
        break;
      }
      const picked: NoticeCardItem = this.srcs[best].queue.shift() as NoticeCardItem;
      // ③ 去重（主键 + 标题同日软去重）
      const tkey: string = `${SiteHTML.normTitle(picked.title)}|${picked.date}`;
      if (this.seen.get(picked.id) === true || this.seenTitle.get(tkey) === true) {
        continue;
      }
      this.seen.set(picked.id, true);
      this.seenTitle.set(tkey, true);
      out.push(picked);
    }
    return out;
  }

  private static newer(a: NoticeCardItem, b: NoticeCardItem): boolean {
    if (a.isTop !== b.isTop) {
      return a.isTop;
    }
    if (a.date !== b.date) {
      // yyyy-MM-dd 等长，字符串比较即时间序（不要用减法：字符串相减是 NaN）
      return a.date > b.date;
    }
    return a.priority < b.priority;
  }

  /** 给某个源补一页 */
  private async fill(s: FeedSource): Promise<void> {
    if (!s.hasMore) {
      return;
    }
    const nextPage: number = s.page + 1;
    try {
      let items: NoticeCardItem[] = [];
      if (s.kind === 'jw') {
        const data: NoticePageData = await NoticeApi.fetchPage(nextPage, this.keyword);
        items = data.items;
        if (nextPage === 1) {
          NoticeApi.saveListCache(1, data);
        }
        s.page = nextPage;
        if (items.length === 0 || (data.totalPage > 0 && nextPage >= data.totalPage)) {
          s.hasMore = false;
        }
      } else {
        items = await NoticeFeed.fetchBoda(s, nextPage);
        s.page = nextPage;
        if (items.length === 0) {
          s.hasMore = false;
        }
      }
      s.queue = s.queue.concat(items);
      s.queue.sort((a: NoticeCardItem, b: NoticeCardItem): number => {
        if (a.isTop !== b.isTop) {
          return a.isTop ? -1 : 1;
        }
        if (a.date === b.date) {
          return a.priority - b.priority;
        }
        return a.date > b.date ? -1 : 1;
      });
    } catch (e) {
      s.fails = s.fails + 1;
      LogStore.log('通知', `来源[${s.name}]`, '失败', LogStore.errorOf(e as Object));
      if (s.fails >= 2) {
        s.hasMore = false;
      }
    }
  }

  /** 博达列表页（带 10 分钟内存缓存） */
  private static async fetchBoda(s: FeedSource, page: number): Promise<NoticeCardItem[]> {
    const url: string = page <= 1 ? s.listUrl : s.listUrl.replace(/list\.htm$/i, `list${page}.htm`);
    const hit: BodaCache | undefined = NoticeFeed.bodaCache.get(url);
    if (hit !== undefined && (Date.now() - hit.at) < BODA_TTL) {
      return hit.items;
    }
    const t0: number = Date.now();
    let res: HttpResult;
    try {
      res = await HttpClient.get(url);
    } catch (e) {
      throw e as Error;
    }
    if (res.code !== 200 || res.body.length === 0) {
      throw new Error(`HTTP ${res.code}`);
    }
    const items: NoticeCardItem[] = NoticeFeed.parseBoda(s, res.body, url);
    const entry: BodaCache = { items: items, at: Date.now() };
    NoticeFeed.bodaCache.set(url, entry);
    LogStore.logNet('通知', `来源[${s.name}]`, `${items.length}条`,
      { url: url, status: `${res.code}`, cost: `${Date.now() - t0}ms` });
    return items;
  }

  /**
   * 通用博达解析器（一套正则覆盖三种模板）：
   *   主站/科研院 li.news       → span.news_title a[title] + span.news_meta
   *   学工处     li.list_item   → span.Article_Title a[title] + span.Article_PublishDate
   *   其他       li > a         → 取 a 的 title 属性或内文
   * 日期取 li 内第一个 yyyy-MM-dd；没有就用 URL 里的 /YYYY/MMDD/ 兜底（博达文章 URL 自带日期）。
   */
  static parseBoda(s: FeedSource, html: string, pageUrl: string): NoticeCardItem[] {
    const out: NoticeCardItem[] = [];
    const liRe: RegExp = /<li[^>]*>([\s\S]*?)<\/li>/gi;
    let m: RegExpExecArray | null = liRe.exec(html);
    while (m !== null) {
      const li: string = m[1];
      if (li.indexOf('page.htm') >= 0) {
        const hrefM: RegExpExecArray | null = /<a[^>]*href=['"]([^'"]+)['"]/i.exec(li);
        if (hrefM !== null) {
          const href: string = SiteHTML.entities(hrefM[1]);
          // 标题：优先 title 属性（避免内嵌 <font> 之类装饰标签），退回 a 内文
          const titleAttr: RegExpExecArray | null =
            /<a[^>]*title=['"]([^'"]*)['"]/i.exec(li);
          let title: string = titleAttr !== null ? SiteHTML.entities(titleAttr[1]).trim() : '';
          if (title.length === 0) {
            const inner: RegExpExecArray | null = /<a[^>]*>([\s\S]*?)<\/a>/i.exec(li);
            if (inner !== null) {
              title = SiteHTML.strip(inner[1]);
            }
          }
          if (title.length === 0) {
            m = liRe.exec(html);
            continue;
          }
          const url: string = SiteHTML.abs(pageUrl, href);
          const dm: RegExpExecArray | null = /(\d{4}-\d{2}-\d{2})/.exec(li);
          let date: string = dm !== null ? dm[1] : '';
          if (date.length === 0) {
            date = SiteHTML.dateFromUrl(url);
          }
          const aid: string = SiteHTML.articleId(url);
          const item: NoticeCardItem = new NoticeCardItem();
          item.id = aid.length > 0 ? `${s.key}:${aid}` : `${s.key}:${SiteHTML.normTitle(title)}`;
          item.sourceKey = s.key;
          item.sourceName = s.name;
          item.badge = s.badge;
          item.title = title;
          item.date = date;
          item.url = url;
          item.summary = '';
          item.isTop = false;
          item.isUnread = false;
          item.extra = '';
          item.priority = s.priority;
          item.hasFile = false;
          out.push(item);
        }
      }
      if (m.index === liRe.lastIndex) {
        liRe.lastIndex = liRe.lastIndex + 1;
      }
      m = liRe.exec(html);
    }
    return out;
  }

  /** 清内存缓存（我的 → 清空缓存 / 退出登录时调用） */
  static clearCache(): void {
    NoticeFeed.bodaCache = new Map<string, BodaCache>();
  }
}
