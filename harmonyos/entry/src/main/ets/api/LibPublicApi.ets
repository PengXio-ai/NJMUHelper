/**
 * 图书馆公开站 lib.njmu.edu.cn（博达 CMS，服务端渲染，**无需任何 Cookie**）
 *
 * 注意两个域名别搞混：
 *   meta.njmu.edu.cn  「我的图书馆」（借阅/续借/罚款，要 CAS 登录）→ 见 LibApi.ets
 *   lib.njmu.edu.cn   图书馆官网（公告/开放时间/培训课件，完全公开）→ 本文件
 *
 * 栏目（2026-10-30 实测）：
 *   /tzgg.htm          通知公告，共 584 条，10 条/页，分页 tzgg/2.htm … tzgg/58.htm
 *   /xwkx.htm          新闻快讯，392 条
 *   /zydt.htm          资源动态，163 条
 *   /bggk/kfsj.htm     开放时间，整页只有一个 <table>（两列）
 *   /dzfw/pxkj.htm     培训课件，5 条
 *   /bggk/gzzd.htm     规章制度，单页
 *
 * 本文件的列表模板与主站/学工处/科研院**不同**（li > a > div.timg-linfo > h3 + p + span>b日 + 「/ 年-月」），
 * 所以单独一套选择器，别和 SiteNews 混用。
 */
import { HttpClient, HttpResult } from './HttpClient';
import { CacheTtl } from '../common/CacheTtl';
import { DataStore } from '../common/DataStore';
import { LogStore } from '../common/LogStore';
import { AppState } from '../common/AppState';
import { JwApi } from './JwApi';
import { T } from '../common/I18n';
import { SiteBlock, SiteHTML } from './SiteHTML';

/** 公开栏目配置 */
export interface LibPublicSection {
  key: string;
  name: string;
  /** 第 1 页地址 */
  listUrl: string;
  /** 第 N 页（N>1）：'https://lib.njmu.edu.cn/tzgg/' + N + '.htm' */
  pagedPrefix: string;
}

/** 列表条目 */
export interface LibPublicItem {
  title: string;
  /** 绝对地址 */
  url: string;
  /** 列表页自带摘要（纯文本） */
  summary: string;
  /** yyyy-MM-dd（列表页把日期拆成「日」+「年-月」两个节点，需自行拼） */
  date: string;
  cover: string;
}

/** 详情（公告正文） */
export interface LibPublicDetail {
  title: string;
  /** 信息来源，如「综合办」 */
  source: string;
  /** 发布日期 yyyy-MM-dd */
  date: string;
  text: string;
  blocks: SiteBlock[];
  at: number;
}

/** 开放时间缓存键（表格结构半年不变，缓存 7 天） */
const KEY_OPEN_HOURS: string = 'lib_open_hours';
const OPEN_HOURS_TTL: number = 7 * 24 * 3600 * 1000;

export class LibPublicApi {
  static readonly BASE: string = 'https://lib.njmu.edu.cn';
  /** 通知公告（图书馆页「服务」区主用） */
  static readonly NOTICE: LibPublicSection = {
    key: 'tzgg',
    name: '通知公告',
    listUrl: 'https://lib.njmu.edu.cn/tzgg.htm',
    pagedPrefix: 'https://lib.njmu.edu.cn/tzgg/'
  };
  /** 新闻快讯 */
  static readonly NEWS: LibPublicSection = {
    key: 'xwkx',
    name: '新闻快讯',
    listUrl: 'https://lib.njmu.edu.cn/xwkx.htm',
    pagedPrefix: 'https://lib.njmu.edu.cn/xwkx/'
  };
  /** 资源动态（数据库试用/开通） */
  static readonly RESOURCE: LibPublicSection = {
    key: 'zydt',
    name: '资源动态',
    listUrl: 'https://lib.njmu.edu.cn/zydt.htm',
    pagedPrefix: 'https://lib.njmu.edu.cn/zydt/'
  };
  /** 开放时间 */
  static readonly OPEN_HOURS_URL: string = 'https://lib.njmu.edu.cn/bggk/kfsj.htm';
  /** 培训课件（数据库使用视频） */
  static readonly TRAIN_URL: string = 'https://lib.njmu.edu.cn/dzfw/pxkj.htm';

  /** 第 N 页地址（N<=1 返回首页） */
  static pageUrl(sec: LibPublicSection, page: number): string {
    return page <= 1 ? sec.listUrl : `${sec.pagedPrefix}${page}.htm`;
  }

  /** 功能浏览模式的公告演示数据（按段落给不同内容，便于区分页签） */
  private static mockItems(sec: LibPublicSection): LibPublicItem[] {
    const isNews: boolean = sec.key === 'xwkx';
    const isTrain: boolean = sec.key === 'pxkj';
    const isResource: boolean = sec.key === 'zydt';
    if (isTrain) {
      return [
        { title: 'PubMed 检索技巧与文献管理（附回放）', url: '', summary: '图书馆信息素养讲座第 4 讲，介绍 PubMed 高级检索与 EndNote 联动。', date: '2026-10-22', cover: '' },
        { title: '中国知网（CNKI）新版检索界面使用指南', url: '', summary: '新版界面检索式写法与批量导出说明。', date: '2026-10-15', cover: '' }
      ];
    }
    if (isNews) {
      return [
        { title: '图书馆举办 2026 年秋季读者服务月活动', url: '', summary: '活动期间办理借阅证免工本费，并开设数据库使用一对一咨询。', date: '2026-10-28', cover: '' },
        { title: '江宁校区图书馆自习座位预约系统上线', url: '', summary: '支持提前 3 天预约，需刷校园卡入馆签到。', date: '2026-10-20', cover: '' }
      ];
    }
    if (isResource) {
      return [
        { title: '新增资源：JAMA 与 BMJ 系列期刊开通试用', url: '', summary: '试用期至 2026-12-31，限校园网 IP 访问。', date: '2026-10-25', cover: '' },
        { title: '外文数据库使用故障通知（已恢复）', url: '', summary: '10 月 18 日部分外文数据库短时不可用，现已恢复。', date: '2026-10-18', cover: '' }
      ];
    }
    return [
      { title: '关于 2026 年秋季学期图书馆开放时间调整的通知', url: '', summary: '自第 9 周起，江宁校区图书馆阅览区延长至 22:30 闭馆。', date: '2026-10-30', cover: '' },
      { title: '关于元旦假期图书借阅期限顺延的通知', url: '', summary: '法定假日期间到期的图书，归还期限顺延至节后首个工作日。', date: '2026-10-26', cover: '' },
      { title: '关于开展超期图书集中清理的通知', url: '', summary: '请读者于 11 月 30 日前归还超期图书并缴纳罚金。', date: '2026-10-12', cover: '' }
    ];
  }

  /** 功能浏览模式的开放时间表（第一行是表头，与网页抓取结构一致） */
  private static mockOpenHours(): string[][] {
    return [
      ['开放时段', '每学期'],
      ['周一至周五 08:00 - 22:30', '江宁校区图书馆'],
      ['周六、周日 09:00 - 22:00', '江宁校区图书馆'],
      ['周一至周日 08:00 - 18:00', '五台校区图书馆'],
      ['自助借还机 07:00 - 23:00', '各馆一层大厅'],
      ['法定节假日开放时间另行通知', '—']
    ];
  }

  /** 抓一页列表 */
  static async fetchPage(sec: LibPublicSection, page: number = 1): Promise<LibPublicItem[]> {
    // 功能浏览模式：图书馆官网是外网，浏览模式不联网 → 给一份演示公告，
    // 否则「服务」页的通知公告区永远是空的，演示时像加载失败。
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return LibPublicApi.mockItems(sec);
    }
    const url: string = LibPublicApi.pageUrl(sec, page);
    const t0: number = Date.now();
    let res: HttpResult;
    try {
      res = await HttpClient.get(url);
    } catch (e) {
      LogStore.log('图书馆', `公告[${sec.name}]`, '异常', LogStore.errorOf(e as Object));
      return [];
    }
    if (res.code !== 200 || res.body.length === 0) {
      LogStore.log('图书馆', `公告[${sec.name}]`, '失败', `HTTP ${res.code} ${url}`);
      return [];
    }
    const items: LibPublicItem[] = LibPublicApi.parseList(res.body, url);
    LogStore.logNet('图书馆', `公告[${sec.name}]`, `${items.length}条`,
      { url: url, status: `${res.code}`, cost: `${Date.now() - t0}ms` });
    return items;
  }

  /**
   * 列表解析。条目结构：
   * <li><a href="info/1056/3231.htm"><div><div class="timg-list-img">…<img src="images/zwtp.jpg"></div>
   *   <div class="timg-linfo"><h3>标题</h3><p>摘要</p><span><b>27</b>/ 2026-04</span></div></div></a></li>
   */
  static parseList(html: string, pageUrl: string): LibPublicItem[] {
    const out: LibPublicItem[] = [];
    const liRe: RegExp = /<li[^>]*>([\s\S]*?)<\/li>/gi;
    let m: RegExpExecArray | null = liRe.exec(html);
    while (m !== null) {
      const li: string = m[1];
      // 只认站内文章链接（info/ 开头），天然过滤导航栏与页脚
      const am: RegExpExecArray | null =
        /<a[^>]*href="(info\/[^"]+)"[^>]*>([\s\S]*?)<\/a>/i.exec(li);
      if (am !== null) {
        const href: string = am[1];
        const inner: string = am[2];
        const title: string = SiteHTML.pickText(inner, /<h3[^>]*>([\s\S]*?)<\/h3>/i);
        const summary: string = SiteHTML.pickText(inner, /<p[^>]*>([\s\S]*?)<\/p>/i);
        // 日期被拆成两个节点：<span><b>27</b>/ 2026-04</span>
        const dm: RegExpExecArray | null =
          /<span[^>]*>[\s\S]*?<b>\s*(\d{1,2})\s*<\/b>[\s\S]*?(\d{4}-\d{1,2})[\s\S]*?<\/span>/i.exec(inner);
        let date: string = '';
        if (dm !== null) {
          const ym: string[] = dm[2].split('-');
          if (ym.length === 2) {
            date = `${ym[0]}-${SiteHTML.pad2(ym[1])}-${SiteHTML.pad2(dm[1])}`;
          }
        }
        const coverRel: string = SiteHTML.pickText(inner, /<img[^>]*src="([^"]*)"/i);
        if (title.length > 0) {
          const it: LibPublicItem = {
            title: title,
            url: SiteHTML.abs(pageUrl, href),
            summary: SiteHTML.ellipsis(summary, 60),
            date: date,
            cover: coverRel.length > 0 ? SiteHTML.abs(pageUrl, coverRel) : ''
          };
          out.push(it);
        }
      }
      if (m.index === liRe.lastIndex) {
        liRe.lastIndex += 1;
      }
      m = liRe.exec(html);
    }
    return out;
  }

  /** 抓公告详情（原生渲染，不用 WebView） */
  static async fetchDetail(url: string): Promise<LibPublicDetail> {
    const empty: LibPublicDetail = { title: '', source: '', date: '', text: '', blocks: [], at: 0 };
    if (url.length === 0) {
      return empty;
    }
    let res: HttpResult;
    try {
      res = await HttpClient.get(url);
    } catch (e) {
      LogStore.log('图书馆', '公告详情', '异常', LogStore.errorOf(e as Object));
      return empty;
    }
    if (res.code !== 200 || res.body.length === 0) {
      return empty;
    }
    return LibPublicApi.parseDetail(url, res.body);
  }

  /**
   * 详情解析。选择器：
   *   标题 <h3>（本站没有 h1.arti_title）
   *   元信息 <p class="xxly"> 内两个 span（信息来源 / 发布日期）
   *   正文 <div class="v_news_content">（唯一稳定锚点）
   */
  static parseDetail(url: string, html: string): LibPublicDetail {
    const d: LibPublicDetail = { title: '', source: '', date: '', text: '', blocks: [], at: Date.now() };
    d.title = SiteHTML.pickText(html, /<h[13][^>]*>([\s\S]*?)<\/h[13]>/i);
    const meta: RegExpExecArray | null =
      /<p[^>]*class="[^"]*xxly[^"]*"[^>]*>([\s\S]*?)<\/p>/i.exec(html);
    if (meta !== null) {
      const spans: string[] = SiteHTML.all(meta[1], /<span[^>]*>([\s\S]*?)<\/span>/gi);
      if (spans.length > 0) {
        d.source = SiteHTML.strip(spans[0]).replace(/^信息来源[：:]\s*/, '');
      }
      if (spans.length > 1) {
        const t: string = SiteHTML.strip(spans[1]);
        const dm: RegExpExecArray | null = /(\d{4}-\d{2}-\d{2})/.exec(t);
        d.date = dm !== null ? dm[1] : t.replace(/^发布日期[：:]\s*/, '');
      }
    }
    const body: string = SiteHTML.sliceBlock(html,
      /<div[^>]*class="[^"]*v_news_content[^"]*"[^>]*>/i);
    d.text = SiteHTML.richToText(body);
    d.blocks = SiteHTML.richToBlocks(body, url);
    if (d.title.length === 0) {
      d.title = T('图书馆公告');
    }
    return d;
  }

  /**
   * 开放时间表 → 二维字符串数组（第一行是表头）。
   * 整页只有一个 <table>，两列：开放时段 / 每学期（法定假开放另行通知）。
   */
  static async fetchOpenHours(): Promise<string[][]> {
    // 功能浏览模式：不联网，直接给演示开放时间表
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return LibPublicApi.mockOpenHours();
    }
    const cached: string = DataStore.get(KEY_OPEN_HOURS);
    if (cached.length > 0 && CacheTtl.isFresh(KEY_OPEN_HOURS, OPEN_HOURS_TTL)) {
      const rows: string[][] = LibPublicApi.rowsOf(cached);
      if (rows.length > 0) {
        return rows;
      }
    }
    let res: HttpResult;
    try {
      res = await HttpClient.get(LibPublicApi.OPEN_HOURS_URL);
    } catch (e) {
      LogStore.log('图书馆', '开放时间', '异常', LogStore.errorOf(e as Object));
      return LibPublicApi.rowsOf(cached);
    }
    if (res.code !== 200 || res.body.length === 0) {
      return LibPublicApi.rowsOf(cached);
    }
    const rows: string[][] = SiteHTML.table(res.body);
    if (rows.length === 0) {
      return LibPublicApi.rowsOf(cached);
    }
    try {
      DataStore.cacheJSON(KEY_OPEN_HOURS, JSON.stringify(rows));
    } catch (e) {
      // 缓存失败不影响展示
    }
    return rows;
  }

  private static rowsOf(raw: string): string[][] {
    if (raw.length === 0) {
      return [];
    }
    try {
      const parsed: ESObject = JSON.parse(raw);
      if (!Array.isArray(parsed)) {
        return [];
      }
      const arr: ESObject[] = parsed as ESObject[];
      const out: string[][] = [];
      for (let i: number = 0; i < arr.length; i++) {
        const row: ESObject = arr[i];
        if (!Array.isArray(row)) {
          continue;
        }
        const cells: ESObject[] = row as ESObject[];
        const line: string[] = [];
        for (let k: number = 0; k < cells.length; k++) {
          line.push(`${cells[k]}`);
        }
        out.push(line);
      }
      return out;
    } catch (e) {
      return [];
    }
  }

  /** 清缓存（我的 → 清空缓存时调用） */
  static clearCache(): void {
    DataStore.remove(KEY_OPEN_HOURS);
  }
}
