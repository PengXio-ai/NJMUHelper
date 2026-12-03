/**
 * 图书馆（meta.njmu.edu.cn · 自建 OPAC「元宇宙」平台 4.2.23.1）
 *
 * 抓包依据：2026-10-29 首抓 / 2026-10-30 补抓（真实请求头、续借接口、公开公告页），难度 A。
 *
 * 会话链路（让服务端驱动，不自己换票）：
 *   GET  https://meta.njmu.edu.cn/space/reader/lendList
 *     → 302 authserver.njmu.edu.cn/authserver/login?service=.../meta-local/opac/cas/rosetta
 *     →（CASTGC 命中）302 回 meta，带 ticket → 302 /space/casBoard → 302 /space/reader/lendList 200
 *   落地后导出 meta 域整串 Cookie（唯一凭据就是 meta-opac.session，68 字符）。
 *   全部接口无 Authorization / 无 sign / 无时间戳，连 Referer 都不需要（实测带也不校验）。
 *
 * 接口（前缀 /meta-local/opac，信封 {code:0,msg,data}）：
 *   GET  /users/info                    读者信息
 *   GET  /users/loans?page&pageSize      当前借阅（items[] 含 loanId/barCode/dueDate/renewTimes/loanStatus）
 *   GET  /users/loan_max_renew_times     最大可续次数（★ 零在借时 data 是 **null** 而不是空数组）
 *   GET  /users/circrules               借阅规则（数组，lendDay=90 / limitLendCount=20）
 *   GET  /users/loan_info               额度，返回**字符串** "3 / 20"
 *   GET  /users/loan_hists?page…         借阅历史（**没有 dueDate、没有 loanId**）
 *   GET  /users/overdue_soon_page…       即将到期（备用；列表项已自带 loanStatus）
 *   GET  /users/fines?page…              罚款/违章
 *   GET  /users/stats                   统计（**裸对象，无 code 信封**）
 *   POST /users/renew                   续借（写）body {loanId, source:0}
 *
 * ★ 三条硬约定：
 *  1. 写接口 `renew` **绝不进两轮重试环**（重试会二次消耗续借次数，用户真实损失）。
 *  2. 续借业务失败也是 **HTTP 200**（`{"code":1,...}`），必须看 code 而不是状态码。
 *  3. 会话过期是 **401 + 空响应体**（与教务的 302 跳登录不同），必须按状态码判。
 */
import { HttpClient, HttpResult, SessionExpiredError } from './HttpClient';
import { CasApi, CasReauthRequiredError } from './CasApi';
import { Const } from '../common/Constants';
import { DataStore } from '../common/DataStore';
import { LogStore } from '../common/LogStore';
import { T } from '../common/I18n';
import { AppState } from '../common/AppState';
import { JwApi } from './JwApi';
import { MockData } from '../mock/MockData';
import {
  LibBibAttrs, LibBundleV2, LibCircRule, LibFine, LibHistItem, LibLoanV2, LibQuota, LibReader, LibStats
} from '../model/LibModels';

/** 图书馆域会话 Cookie（会话级，退出登录/清缓存即失效） */
const KEY_LIB_SESSION: string = 'lib_session_cookie';
/** v2 缓存键（v1 的 'lib_cache' 不再读写，升级后自然淘汰） */
const KEY_LIB_CACHE_V2: string = 'lib_cache_v2';
const KEY_LIB_CACHE_V1: string = 'lib_cache';
/** 缓存结构版本 */
const CACHE_SCHEMA: number = 2;
/**
 * 原生 CAS 链路最近一次失败的**时间戳**。
 *
 * ⚠ 这里存的是时间戳而不是 '1'：旧实现一旦失败就写死 '1'，
 * 于是**一次偶发失败（网络抖动、TGT 恰好过期、图书馆服务重启）会把自动登录永久钉死** ——
 * 之后每次进图书馆都直接抛「请用网页版登录一次」，用户看到的就是
 * 「图书馆不能自动登录」。现在改成 24 小时冷却：期间不白等，
 * 过期自动再试原生链路；网页版登录成功采纳会话后立即清零。
 */
const KEY_NATIVE_DEAD: string = 'lib_native_sso_dead';
/** 原生链路失败后的冷却窗口（24h） */
const NATIVE_DEAD_MS: number = 24 * 60 * 60 * 1000;

/** 在借一次取多少（服务端不封顶，实测 pageSize=50 照收） */
const LOAN_PAGE_SIZE: number = 50;
/** 历史一页多少 */
const HIST_PAGE_SIZE: number = 20;

/** 带总数的列表结果（分页信封） */
export interface LibLoanPage {
  items: LibLoanV2[];
  total: number;
  totalPage: number;
}

export interface LibHistPage {
  items: LibHistItem[];
  total: number;
  totalPage: number;
}

/** 图书馆业务错误（HTTP 200 + code!==0）：msg 原样上抛，不做关键词匹配 */
export class LibBizError extends Error {
  code: number = 0;

  constructor(code: number, msg: string) {
    super(msg);
    this.name = 'LibBizError';
    this.code = code;
  }
}

/** 信封 */
interface LibEnv {
  code: number;
  msg: string;
  /** null 是**合法值**（loan_max_renew_times 零在借时就是 data:null） */
  data: ESObject | null;
}

/** 续借请求体（ArkTS：对象字面量必须有声明类型） */
interface RenewBody {
  loanId: number;
  source: number;
}

export class LibApi {
  /** 内存会话 Cookie（进程内复用，避免每个接口都读盘 + 重建 CAS 链） */
  private static cookie: string = '';
  /** 正在建立会话的 Promise（单飞）：7 个接口并发时共用同一次 CAS 引导 */
  private static inflight: Promise<string> | null = null;
  /** 续借进行中（防双击重入；页面另有一道 renewingLoanId） */
  private static renewing: boolean = false;

  // ── 会话 ──

  /** 主动丢弃会话（退出登录 / 清缓存 / 401 后重试用） */
  static clearSession(): void {
    LibApi.cookie = '';
    DataStore.remove(KEY_LIB_SESSION);
  }

  /** 是否有可用会话（界面判断要不要显示「重新登录」） */
  static hasSession(): boolean {
    return LibApi.cookie.length > 0 || DataStore.get(KEY_LIB_SESSION).length > 0;
  }

  /** 取会话 Cookie：优先内存 → 持久化 → 重新走 CAS 引导 */
  private static async session(force: boolean): Promise<string> {
    if (!force) {
      if (LibApi.cookie.length > 0) {
        return LibApi.cookie;
      }
      const saved: string = DataStore.get(KEY_LIB_SESSION);
      if (saved.length > 0) {
        LibApi.cookie = saved;
        return saved;
      }
    }
    if (LibApi.inflight !== null) {
      return LibApi.inflight;
    }
    const p: Promise<string> = LibApi.establish();
    LibApi.inflight = p;
    try {
      return await p;
    } finally {
      LibApi.inflight = null;
    }
  }

  /** 原生链路是否处于失败冷却期（读时间戳，坏值一律当作"没死"） */
  private static deadRecently(): boolean {
    const raw: string = DataStore.get(KEY_NATIVE_DEAD);
    if (raw.length === 0 || raw === '0') {
      return false;
    }
    const at: number = Number.parseInt(raw, 10);
    if (isNaN(at) || at <= 0) {
      // 老版本写进去的 '1' / 脏值：当作已过期，立刻重试一次原生链路
      return false;
    }
    return Date.now() - at < NATIVE_DEAD_MS;
  }

  /** 清掉冷却标记（重试前 / 网页版登录成功后） */
  private static clearDead(): void {
    DataStore.remove(KEY_NATIVE_DEAD);
  }

  /** 真正建立会话（只由 session 的单飞逻辑调用一次） */
  private static async establish(): Promise<string> {
    if (LibApi.deadRecently()) {
      throw new CasReauthRequiredError('图书馆需要登录一次（请用网页版）');
    }
    let issued: string = '';
    try {
      issued = await CasApi.openSubsystemAuto(Const.LIB_ENTRY_URL, Const.LIB_HOST, Const.LIB_CAS_SERVICE);
    } catch (e) {
      if (e instanceof CasReauthRequiredError) {
        DataStore.put(KEY_NATIVE_DEAD, `${Date.now()}`);
      }
      throw e as Error;
    }
    LibApi.cookie = issued;
    LibApi.clearDead();
    DataStore.put(KEY_LIB_SESSION, issued);
    return issued;
  }

  /**
   * 确保会话可用：首轮失败（TGT 刚被拒）时用保存的账号密码补建一次，不打扰用户。
   *
   * ⚠ 重试前必须 `clearDead()`：刚刚失败的那一轮已经把冷却标记写进去了，
   * 不清就会在 `session(true)` 里立刻被自己的标记挡住 —— 于是"补建一次"变成空操作，
   * 用户永远只能看到「请用网页版登录」。
   */
  private static async ensureSession(): Promise<void> {
    try {
      await LibApi.session(false);
    } catch (e) {
      if (!(e instanceof CasReauthRequiredError)) {
        throw e as Error;
      }
      LogStore.log('图书馆', '登录', '重试', (e as Error).message);
      LibApi.clearDead();
      await LibApi.session(true);
    }
  }

  // ── 请求 ──

  private static headers(ck: string): Record<string, string> {
    const h: Record<string, string> = {
      'Accept': 'application/json, text/plain, */*',
      'Cookie': ck
    };
    return h;
  }

  /**
   * GET 一个 meta 域接口，返回响应体原文（**只用于读接口**）。
   * 两轮重试：401/403 → 丢会话重走 CAS；统一认证层失败 → 用保存密码补建。
   * 写接口（renew）绝对不要复用这里。
   */
  private static async getJson(path: string): Promise<string> {
    let expired: boolean = false;
    let failMsg: string = '图书馆接口请求失败';
    for (let attempt: number = 0; attempt < 2; attempt++) {
      try {
        const ck: string = await LibApi.session(attempt > 0);
        const res: HttpResult = await HttpClient.getExtra(`${Const.LIB_BASE_URL}${path}`, LibApi.headers(ck));
        if (res.code === 200 && res.body.length > 0) {
          return res.body;
        }
        if (res.code === 200) {
          // 200 + 空体：不是会话问题（session 过期实测是 401 + 空体），不重试
          throw new Error(T('图书馆接口无响应内容'));
        }
        if (res.code === 401 || res.code === 403) {
          LibApi.clearSession();
          expired = true;
          failMsg = T('图书馆登录已失效，请重新登录统一认证后再试');
          continue;
        }
        if (res.code === 0) {
          throw new Error(T('网络不可用，请检查网络后重试'));
        }
        throw new Error(`${T('图书馆接口异常')}（HTTP ${res.code}）`);
      } catch (e) {
        if (e instanceof CasReauthRequiredError) {
          if (attempt === 0) {
            LogStore.log('图书馆', '登录', '重试', `统一认证首轮失败：${(e as Error).message}`);
            continue;
          }
          throw e as Error;
        }
        if (e instanceof SessionExpiredError) {
          LibApi.clearSession();
          expired = true;
          failMsg = (e as Error).message ?? failMsg;
          if (attempt === 0) {
            continue;
          }
          break;
        }
        throw e as Error;
      }
    }
    if (expired) {
      throw new SessionExpiredError(failMsg);
    }
    throw new Error(failMsg);
  }

  // ── 解析工具 ──

  /** 安全取字符串（键名固定，不猜） */
  private static s(rec: Record<string, ESObject>, key: string): string {
    const v: ESObject = rec[key];
    if (v === undefined || v === null) {
      return '';
    }
    const t: string = `${v}`;
    return (t === 'null' || t === 'undefined') ? '' : t;
  }

  /** 安全取数字 */
  private static n(rec: Record<string, ESObject>, key: string, def: number): number {
    const v: ESObject = rec[key];
    if (v === undefined || v === null) {
      return def;
    }
    const t: number = (typeof v === 'number') ? v as number : Number.parseFloat(`${v}`);
    return isNaN(t) ? def : t;
  }

  /** 转成可索引对象（null / 非对象 → 空对象） */
  private static obj(v: ESObject): Record<string, ESObject> {
    if (v === undefined || v === null || typeof v !== 'object') {
      return {} as Record<string, ESObject>;
    }
    return v as Record<string, ESObject>;
  }

  /** 解析信封；非信封结构返回 null */
  private static env(body: string): LibEnv | null {
    let root: ESObject;
    try {
      root = JSON.parse(body);
    } catch (e) {
      return null;
    }
    const rec: Record<string, ESObject> = LibApi.obj(root);
    const c: ESObject = rec['code'];
    if (c === undefined || c === null) {
      return null;
    }
    const code: number = Number.parseInt(`${c}`, 10);
    const m: ESObject = rec['msg'];
    const d: ESObject = rec['data'];
    const out: LibEnv = {
      code: isNaN(code) ? -1 : code,
      msg: (m === undefined || m === null) ? '' : `${m}`,
      data: (d === undefined || d === null) ? null : d
    };
    return out;
  }

  /** 取 data：code!==0 抛 LibBizError（msg 原样），data 为 null 抛普通 Error */
  private static dataOf(body: string): ESObject {
    const e: LibEnv | null = LibApi.env(body);
    if (e === null) {
      throw new Error(T('图书馆接口返回格式异常'));
    }
    if (e.code !== 0) {
      throw new LibBizError(e.code, e.msg.length > 0 ? e.msg : T('图书馆操作失败'));
    }
    if (e.data === null) {
      throw new Error(T('图书馆接口未返回数据'));
    }
    return e.data;
  }

  private static mapBib(v: ESObject): LibBibAttrs {
    const r: Record<string, ESObject> = LibApi.obj(v);
    const bib: LibBibAttrs = {
      isbn: LibApi.s(r, 'isbn'),
      publisher: LibApi.s(r, 'publisher'),
      pubYear: LibApi.s(r, 'pub_year'),
      price: LibApi.s(r, 'price')
    };
    return bib;
  }

  /** 在借一行（maxMap 来自 loan_max_renew_times，按 barCode join） */
  private static mapLoan(row: ESObject, maxMap: Map<string, number>): LibLoanV2 {
    const r: Record<string, ESObject> = LibApi.obj(row);
    const item: Record<string, ESObject> = LibApi.obj(r['item']);
    const barCode: string = LibApi.s(r, 'barCode');
    const renewTimes: number = LibApi.n(r, 'renewTimes', 0);
    const maxInRow: number = LibApi.n(r, 'maxRenewTimes', -1);
    const maxJoined: number = maxMap.has(barCode) ? maxMap.get(barCode) as number : -1;
    const max: number = maxInRow >= 0 ? maxInRow : maxJoined;
    const due: string = LibApi.s(r, 'dueDate');
    let title: string = LibApi.s(item, 'title');
    if (title.length === 0) {
      title = LibApi.s(r, 'title');
    }
    let callNo: string = LibApi.s(r, 'callNo');
    if (callNo.length === 0) {
      callNo = LibApi.s(item, 'callNo');
    }
    const loan: LibLoanV2 = {
      loanId: LibApi.n(r, 'loanId', 0),
      barCode: barCode,
      title: title,
      attachment: LibApi.s(item, 'attachment'),
      callNo: callNo,
      location: LibApi.s(r, 'location'),
      loanType: LibApi.s(r, 'loanType'),
      loanTypeDesc: LibApi.s(r, 'loanTypeDesc'),
      loanStatus: LibApi.s(r, 'loanStatus'),
      dueDate: due,
      dueDay: due.length >= 10 ? due.substring(0, 10) : due,
      renewTimes: renewTimes,
      maxRenewTimes: max,
      canRenewTimes: max >= 0 ? Math.max(0, max - renewTimes) : -1,
      description: LibApi.s(r, 'description'),
      bib: LibApi.mapBib(r['bibAttrs'])
    };
    return loan;
  }

  /** 历史一行（无 dueDate / 无 loanId） */
  private static mapHist(row: ESObject): LibHistItem {
    const r: Record<string, ESObject> = LibApi.obj(row);
    const ret: string = LibApi.s(r, 'returnDate');
    const h: LibHistItem = {
      barCode: LibApi.s(r, 'barCode'),
      bibId: LibApi.s(r, 'bibId'),
      title: LibApi.s(r, 'title'),
      author: LibApi.s(r, 'author'),
      callNo: LibApi.s(r, 'callNo'),
      location: LibApi.s(r, 'location'),
      attachment: LibApi.s(r, 'attachment'),
      loanDate: LibApi.s(r, 'loanDate'),
      returnDate: ret,
      returnDay: ret.length >= 10 ? ret.substring(0, 10) : ret,
      bib: LibApi.mapBib(r['bibAttrs'])
    };
    return h;
  }

  /** 分页信封的 items / total / totalPage */
  private static pageItems(body: string): ESObject[] {
    const d: ESObject = LibApi.dataOf(body);
    const rec: Record<string, ESObject> = LibApi.obj(d);
    const items: ESObject = rec['items'];
    if (!Array.isArray(items)) {
      return [];
    }
    return items as ESObject[];
  }

  private static pageTotal(body: string): number {
    const e: LibEnv | null = LibApi.env(body);
    if (e === null || e.data === null) {
      return 0;
    }
    const rec: Record<string, ESObject> = LibApi.obj(e.data);
    return Math.max(0, LibApi.n(rec, 'total', 0));
  }

  private static pageTotalPage(body: string): number {
    const e: LibEnv | null = LibApi.env(body);
    if (e === null || e.data === null) {
      return 0;
    }
    const rec: Record<string, ESObject> = LibApi.obj(e.data);
    return Math.max(0, LibApi.n(rec, 'totalPage', 0));
  }

  // ── 接口（读） ──

  /** 读者信息（失败说明会话整体不可用） */
  static async getReader(): Promise<LibReader | null> {
    const body: string = await LibApi.getJson('/meta-local/opac/users/info');
    const e: LibEnv | null = LibApi.env(body);
    if (e === null || e.code !== 0 || e.data === null) {
      return null;
    }
    const r: Record<string, ESObject> = LibApi.obj(e.data);
    const reader: LibReader = {
      uid: LibApi.s(r, 'uid'),
      userId: LibApi.s(r, 'userId'),
      idCard: LibApi.s(r, 'idCard'),
      idCode: LibApi.s(r, 'idCode'),
      idActivationDate: LibApi.s(r, 'idActivationDate'),
      idExpireDate: LibApi.s(r, 'idExpireDate'),
      idStatus: LibApi.n(r, 'idStatus', 0),
      idStatusDesc: LibApi.s(r, 'idStatusDesc'),
      displayName: LibApi.s(r, 'displayName')
    };
    return reader;
  }

  /** 当前借阅 */
  static async getLoans(page: number = 1, pageSize: number = LOAN_PAGE_SIZE): Promise<LibLoanPage> {
    const body: string = await LibApi.getJson(`/meta-local/opac/users/loans?page=${page}&pageSize=${pageSize}`);
    const raw: ESObject[] = LibApi.pageItems(body);
    // 可续次数需要 join；单独接口挂掉时退化为「未知」（-1，按钮不显示）
    let maxMap: Map<string, number> = new Map<string, number>();
    try {
      maxMap = await LibApi.getMaxRenewTimes();
    } catch (e) {
      LogStore.log('图书馆', '续借上限', '失败', LogStore.errorOf(e as Object));
    }
    const out: LibLoanV2[] = [];
    for (let i: number = 0; i < raw.length; i++) {
      out.push(LibApi.mapLoan(raw[i], maxMap));
    }
    const p: LibLoanPage = { items: out, total: LibApi.pageTotal(body), totalPage: LibApi.pageTotalPage(body) };
    return p;
  }

  /** 借阅历史 */
  static async getHists(page: number = 1, pageSize: number = HIST_PAGE_SIZE): Promise<LibHistPage> {
    const body: string =
      await LibApi.getJson(`/meta-local/opac/users/loan_hists?page=${page}&pageSize=${pageSize}`);
    const raw: ESObject[] = LibApi.pageItems(body);
    const out: LibHistItem[] = [];
    for (let i: number = 0; i < raw.length; i++) {
      out.push(LibApi.mapHist(raw[i]));
    }
    const p: LibHistPage = { items: out, total: LibApi.pageTotal(body), totalPage: LibApi.pageTotalPage(body) };
    return p;
  }

  /** 即将到期（备用接口：正常情况下列表项的 loanStatus 已够用） */
  static async getOverdueSoon(page: number = 1, pageSize: number = LOAN_PAGE_SIZE): Promise<LibLoanV2[]> {
    const body: string =
      await LibApi.getJson(`/meta-local/opac/users/overdue_soon_page?page=${page}&pageSize=${pageSize}`);
    const raw: ESObject[] = LibApi.pageItems(body);
    const empty: Map<string, number> = new Map<string, number>();
    const out: LibLoanV2[] = [];
    for (let i: number = 0; i < raw.length; i++) {
      out.push(LibApi.mapLoan(raw[i], empty));
    }
    return out;
  }

  /**
   * 最大可续次数表（barCode → maxRenewTimes）。
   * ★ 零在借时 `data` 是 **null**（不是空数组），必须当空集合处理而不是报错。
   */
  static async getMaxRenewTimes(page: number = 1, pageSize: number = LOAN_PAGE_SIZE): Promise<Map<string, number>> {
    const out: Map<string, number> = new Map<string, number>();
    const body: string = await LibApi.getJson(
      `/meta-local/opac/users/loan_max_renew_times?page=${page}&pageSize=${pageSize}`);
    const e: LibEnv | null = LibApi.env(body);
    if (e === null || e.code !== 0 || e.data === null) {
      return out;
    }
    const rec: Record<string, ESObject> = LibApi.obj(e.data);
    const items: ESObject = rec['items'];
    if (!Array.isArray(items)) {
      return out;
    }
    const arr: ESObject[] = items as ESObject[];
    for (let i: number = 0; i < arr.length; i++) {
      const it: Record<string, ESObject> = LibApi.obj(arr[i]);
      const bc: string = LibApi.s(it, 'barCode');
      if (bc.length > 0) {
        out.set(bc, LibApi.n(it, 'maxRenewTimes', -1));
      }
    }
    return out;
  }

  /** 罚款 / 违章 */
  static async getFines(): Promise<LibFine[]> {
    const body: string = await LibApi.getJson('/meta-local/opac/users/fines?page=1&pageSize=20');
    const raw: ESObject[] = LibApi.pageItems(body);
    const out: LibFine[] = [];
    for (let i: number = 0; i < raw.length; i++) {
      const r: Record<string, ESObject> = LibApi.obj(raw[i]);
      const id: string = LibApi.s(r, 'id');
      const bc: string = LibApi.s(r, 'barCode');
      const fine: LibFine = {
        id: id.length > 0 ? id : (bc.length > 0 ? bc : `f${i}`),
        title: LibApi.s(r, 'title'),
        amount: LibApi.pickAmount(r),
        detail: LibApi.s(r, 'reason')
      };
      out.push(fine);
    }
    return out;
  }

  /** 罚款金额（元）：字段未逐条抓全，按常见命名取首个可解析值 */
  private static pickAmount(r: Record<string, ESObject>): number {
    const keys: string[] = ['fineSum', 'amount', 'money', 'fee', 'fine'];
    for (let i: number = 0; i < keys.length; i++) {
      const v: ESObject = r[keys[i]];
      if (v === undefined || v === null) {
        continue;
      }
      const n: number = Number.parseFloat(`${v}`.replace(/[^\d.\-]/g, ''));
      if (!isNaN(n)) {
        return n;
      }
    }
    return -1;
  }

  /** 统计（裸对象，无 code 信封） */
  static async getStats(): Promise<LibStats | null> {
    const body: string = await LibApi.getJson('/meta-local/opac/users/stats');
    let root: ESObject;
    try {
      root = JSON.parse(body);
    } catch (e) {
      return null;
    }
    const rec: Record<string, ESObject> = LibApi.obj(root);
    // 兼容两种形态：裸对象 / {code,data}
    const obj: Record<string, ESObject> =
      (rec['code'] !== undefined && rec['data'] !== undefined) ? LibApi.obj(rec['data']) : rec;
    const st: LibStats = {
      loanCount: Math.max(0, LibApi.n(obj, 'loanCount', 0)),
      expireCount: Math.max(0, LibApi.n(obj, 'expireCount', 0)),
      fineSum: Math.max(0, LibApi.n(obj, 'fineSum', 0)),
      booklistCount: Math.max(0, LibApi.n(obj, 'booklistCount', 0)),
      requestCount: Math.max(0, LibApi.n(obj, 'requestCount', 0)),
      unprocessedCount: Math.max(0, LibApi.n(obj, 'unprocessedCount', 0))
    };
    return st;
  }

  /** 借阅额度（接口返回字符串 "3 / 20"） */
  static async getLoanInfo(): Promise<LibQuota> {
    const body: string = await LibApi.getJson('/meta-local/opac/users/loan_info');
    const d: ESObject = LibApi.dataOf(body);
    const text: string = `${d}`;
    const q: LibQuota = { used: 0, limit: 0, text: text };
    const parts: string[] = text.split('/');
    if (parts.length === 2) {
      const u: number = Number.parseInt(parts[0].trim(), 10);
      const l: number = Number.parseInt(parts[1].trim(), 10);
      q.used = isNaN(u) ? 0 : u;
      q.limit = isNaN(l) ? 0 : l;
    }
    return q;
  }

  /** 借阅规则（接口返回数组，取第一条） */
  static async getCircRules(): Promise<LibCircRule | null> {
    const body: string = await LibApi.getJson('/meta-local/opac/users/circrules');
    let root: ESObject;
    try {
      root = JSON.parse(body);
    } catch (e) {
      return null;
    }
    let arr: ESObject[] = [];
    if (Array.isArray(root)) {
      arr = root as ESObject[];
    } else {
      const rec: Record<string, ESObject> = LibApi.obj(root);
      const d: ESObject = rec['data'];
      if (Array.isArray(d)) {
        arr = d as ESObject[];
      }
    }
    if (arr.length === 0) {
      return null;
    }
    const r: Record<string, ESObject> = LibApi.obj(arr[0]);
    const locs: string[] = [];
    const rawLocs: ESObject = r['locations'];
    if (Array.isArray(rawLocs)) {
      const la: ESObject[] = rawLocs as ESObject[];
      for (let i: number = 0; i < la.length; i++) {
        locs.push(`${la[i]}`);
      }
    }
    const rule: LibCircRule = {
      limitLendCount: LibApi.n(r, 'limitLendCount', 0),
      lendDay: LibApi.n(r, 'lendDay', 0),
      canRenew: LibApi.n(r, 'canRenew', 0),
      canPreg: LibApi.n(r, 'canPreg', 0),
      canRele: LibApi.n(r, 'canRele', 0),
      circRuleCodeDesc: LibApi.s(r, 'circRuleCodeDesc'),
      locations: locs
    };
    return rule;
  }

  // ── 接口（写：续借） ──

  /**
   * 续借。**单发、不重试、失败不自动重建会话后重发。**
   *
   * 三层失败语义互不混淆：
   *  · HTTP 401/403（body 0 字节）→ SessionExpiredError（界面给重登入口）
   *  · HTTP 200 + {code:!==0}      → LibBizError，msg 原样透出（如「loan为空」）
   *  · HTTP 200 空体 / 500 / 网络异常 → Error「结果未知，请到网页确认」，**绝不自动重发**
   *
   * @param loanId 取列表里的 loanId（不是 barCode，也不是 item.id）
   */
  static async renew(loanId: number): Promise<void> {
    if (loanId <= 0) {
      throw new Error(T('缺少续借标识，请下拉刷新后重试'));
    }
    // 浏览模式：**绝不发真实写请求**（会真的扣掉一次续借机会），只回演示结果
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      throw new Error(T('功能浏览模式：演示数据不支持续借'));
    }
    if (LibApi.renewing) {
      throw new Error(T('上一次续借还在处理中，请稍候'));
    }
    LibApi.renewing = true;
    try {
      // 建链本身不是写操作，本地完全无会话时才走一次 CAS 引导
      const ck: string = await LibApi.session(false);
      const payload: RenewBody = { loanId: loanId, source: 0 };
      const res: HttpResult = await HttpClient.postJsonExtra(
        `${Const.LIB_BASE_URL}/meta-local/opac/users/renew`,
        JSON.stringify(payload),
        LibApi.headers(ck));
      LogStore.log('图书馆', '续借', '响应',
        `loanId=${loanId} HTTP=${res.code} body=${res.body.length > 160 ? res.body.substring(0, 160) : res.body}`);
      if (res.code === 401 || res.code === 403) {
        LibApi.clearSession();
        throw new SessionExpiredError(T('图书馆登录已失效，请重新登录后再试'));
      }
      if (res.code === 0) {
        throw new Error(T('网络不可用，请检查网络后重试'));
      }
      if (res.code !== 200) {
        throw new Error(`${T('续借失败')}（HTTP ${res.code}），${T('请到图书馆网页确认结果')}`);
      }
      if (res.body.length === 0) {
        throw new Error(T('续借结果未知（服务端无响应内容），请到图书馆网页确认'));
      }
      const e: LibEnv | null = LibApi.env(res.body);
      if (e === null) {
        throw new Error(T('续借结果异常，请到图书馆网页确认'));
      }
      if (e.code !== 0) {
        throw new LibBizError(e.code, e.msg.length > 0 ? e.msg : T('续借失败'));
      }
    } finally {
      LibApi.renewing = false;
    }
  }

  // ── 汇总与缓存 ──

  private static emptyBundle(): LibBundleV2 {
    const quota: LibQuota = { used: 0, limit: 0, text: '' };
    const b: LibBundleV2 = {
      schema: CACHE_SCHEMA,
      reader: null,
      loans: [],
      loansTotal: 0,
      hist: [],
      histTotal: 0,
      fines: [],
      stats: null,
      circ: null,
      quota: quota,
      at: 0
    };
    return b;
  }

  /**
   * 功能浏览模式的演示数据。
   *
   * 图书馆此前**完全没有 mock**：`loadAll()` 会直接走 `ensureSession()` → 统一认证，
   * 浏览模式下必然失败 → 页面显示「登录已过期」空白页，演示时这一整块是废的。
   * 这里按真实接口模型造一份完整快照（读者 / 在借 / 历史 / 罚款 / 统计 / 规则 / 额度）。
   * 数据刻意造得「有故事」：1 本即将到期、1 本已超期，方便演示续借与超期提示。
   */
  static mockBundle(): LibBundleV2 {
    const now: number = Date.now();
    const fmt = (offsetDays: number): string => {
      const d: Date = new Date(now + offsetDays * 24 * 60 * 60 * 1000);
      const mm: string = `${d.getMonth() + 1}`.padStart(2, '0');
      const dd: string = `${d.getDate()}`.padStart(2, '0');
      return `${d.getFullYear()}-${mm}-${dd}`;
    };
    const reader: LibReader = {
      uid: '8214',
      userId: MockData.PROFILE.studentId,
      idCard: '3201**********1234',
      idCode: MockData.PROFILE.studentId,
      idActivationDate: '2024-09-01',
      idExpireDate: '2029-08-31',
      idStatus: 0,
      idStatusDesc: T('有效'),
      displayName: MockData.PROFILE.name
    };
    const loan = (loanId: number, title: string, callNo: string, location: string, dueOffset: number,
      status: string, bib: LibBibAttrs): LibLoanV2 => {
      const dueDay: string = fmt(dueOffset);
      return {
        loanId: loanId,
        barCode: `B${loanId}00${Math.abs(dueOffset)}`,
        title: title,
        attachment: '',
        callNo: callNo,
        location: location,
        loanType: 'loan.rele.common',
        loanTypeDesc: '普通借阅',
        loanStatus: status,
        dueDate: `${dueDay} 23:59`,
        dueDay: dueDay,
        renewTimes: 0,
        maxRenewTimes: 2,
        canRenewTimes: 2,
        description: '',
        bib: bib
      };
    };
    const bib1: LibBibAttrs = { isbn: '9787117264258', publisher: '人民卫生出版社', pubYear: '2018', price: 'CNY89.00' };
    const bib2: LibBibAttrs = { isbn: '9787030712345', publisher: '科学出版社', pubYear: '2021', price: 'CNY128.00' };
    const bib3: LibBibAttrs = { isbn: '9787117330120', publisher: '人民卫生出版社', pubYear: '2022', price: 'CNY69.00' };
    const loans: LibLoanV2[] = [
      loan(9001, '系统解剖学（第 9 版）', 'R322/10453', '总馆-专业库（315A）', 2, 'soon', bib1),
      loan(9002, '医学细胞生物学（第 6 版）', 'R329.2/8821', '总馆-专业库（315A）', -3, 'overdue', bib2),
      loan(9003, '生物化学与分子生物学', 'Q5/7734', '总馆-中文图书借阅区（201）', 18, '', bib3)
    ];
    const hist = (barCode: string, title: string, author: string, callNo: string, location: string,
      loanOffset: number, returnOffset: number, bib: LibBibAttrs): LibHistItem => {
      const returnDay: string = fmt(returnOffset);
      return {
        barCode: barCode,
        bibId: `bib${barCode}`,
        title: title,
        author: author,
        callNo: callNo,
        location: location,
        attachment: '',
        loanDate: `${fmt(loanOffset)} 10:20`,
        returnDate: `${returnDay} 16:05`,
        returnDay: returnDay,
        bib: bib
      };
    };
    const histList: LibHistItem[] = [
      hist('B70201', '组织学与胚胎学（第 3 版）', '李和', 'R329/4021', '总馆-专业库（315A）', -40, -12, bib1),
      hist('B70202', '生理学（第 9 版）', '王庭槐', 'R33/1019', '总馆-专业库（315A）', -75, -48, bib2),
      hist('B70203', '医学统计学（第 5 版）', '颜虹', 'R195.1/0175', '总馆-中文图书借阅区（201）', -120, -92, bib3)
    ];
    const fines: LibFine[] = [
      { id: 'f01', title: '《医学细胞生物学（第 6 版）》超期 3 天', amount: 0.6, detail: '超期罚金 0.2 元/天，可在自助借还机缴纳' }
    ];
    const stats: LibStats = {
      loanCount: loans.length,
      expireCount: 1,
      // 必须与 fines 明细求和一致：页面上「欠款」格显示 fineSum，下方罚金明细显示 amount，
      // 写死 1 而明细是 0.6 会让同一屏出现「¥1.00」与「¥0.60」两种说法。
      fineSum: fines.reduce((sum: number, f: LibFine): number => sum + f.amount, 0),
      booklistCount: 4,
      requestCount: 0,
      unprocessedCount: 0
    };
    const circ: LibCircRule = {
      limitLendCount: 20,
      lendDay: 60,
      canRenew: 1,
      canPreg: 1,
      canRele: 1,
      circRuleCodeDesc: '规则3（本科生）',
      locations: ['总馆-专业库（315A）', '总馆-中文图书借阅区（201）']
    };
    const quota: LibQuota = { used: loans.length, limit: 20, text: `${loans.length} / 20` };
    return {
      schema: CACHE_SCHEMA,
      reader: reader,
      loans: loans,
      loansTotal: loans.length,
      hist: histList,
      histTotal: histList.length,
      fines: fines,
      stats: stats,
      circ: circ,
      quota: quota,
      at: now
    };
  }

  /**
   * 拉取整套数据（并发）。单个接口失败不影响其它段：
   * 只有「读者信息」失败会向上抛（说明会话/网络整体不可用）。
   */
  static async loadAll(): Promise<LibBundleV2> {
    // 功能浏览模式：直接给演示快照，不碰统一认证（否则必然落到「登录已过期」空白页）
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      const mock: LibBundleV2 = LibApi.mockBundle();
      LibApi.saveCache(mock);
      return mock;
    }
    LibApi.purgeV1();
    await LibApi.ensureSession();
    const b: LibBundleV2 = LibApi.emptyBundle();

    const pReader: Promise<void> = LibApi.getReader()
      .then((v: LibReader | null): void => {
        b.reader = v;
      });
    const pLoans: Promise<void> = LibApi.getLoans()
      .then((p: LibLoanPage): void => {
        b.loans = p.items;
        b.loansTotal = p.total;
      })
      .catch((e: Object): void => {
        LogStore.log('图书馆', '在借', '失败', LogStore.errorOf(e as Object));
      });
    const pHist: Promise<void> = LibApi.getHists()
      .then((p: LibHistPage): void => {
        b.hist = p.items;
        b.histTotal = p.total;
      })
      .catch((e: Object): void => {
        LogStore.log('图书馆', '历史', '失败', LogStore.errorOf(e as Object));
      });
    const pFine: Promise<void> = LibApi.getFines()
      .then((v: LibFine[]): void => {
        b.fines = v;
      })
      .catch((): void => {
      });
    const pStats: Promise<void> = LibApi.getStats()
      .then((v: LibStats | null): void => {
        b.stats = v;
      })
      .catch((): void => {
      });
    const pQuota: Promise<void> = LibApi.getLoanInfo()
      .then((v: LibQuota): void => {
        b.quota = v;
      })
      .catch((): void => {
      });
    const pCirc: Promise<void> = LibApi.getCircRules()
      .then((v: LibCircRule | null): void => {
        b.circ = v;
      })
      .catch((): void => {
      });

    await pReader;
    await Promise.all([pLoans, pHist, pFine, pStats, pQuota, pCirc]);
    b.at = Date.now();
    LibApi.saveCache(b);
    LogStore.log('图书馆', '拉取', '成功',
      `在借${b.loans.length} 历史${b.hist.length} 罚款${b.fines.length} 额度=${b.quota.text}`);
    return b;
  }

  /** 续借成功后的局部刷新：只重拉在借 + 额度 + 统计，并回写缓存（不打全量 8 个接口） */
  static async refreshLoans(): Promise<LibLoanV2[]> {
    // 浏览模式：不碰真实接口，直接回演示快照里的在借列表
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      return LibApi.mockBundle().loans;
    }
    const p: LibLoanPage = await LibApi.getLoans();
    const cached: LibBundleV2 | null = LibApi.loadCached();
    if (cached !== null) {
      cached.loans = p.items;
      cached.loansTotal = p.total;
      cached.at = Date.now();
      try {
        cached.quota = await LibApi.getLoanInfo();
      } catch (e) {
        // 额度刷新失败不影响列表
      }
      try {
        cached.stats = await LibApi.getStats();
      } catch (e) {
        // 统计刷新失败不影响列表
      }
      LibApi.saveCache(cached);
    }
    return p.items;
  }

  /** 加载历史第 N 页（界面「加载更多」用） */
  static async loadHistPage(page: number): Promise<LibHistPage> {
    // 浏览模式：演示数据不足一页，「加载更多」应直接到底而不是报错
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      const all: LibHistItem[] = LibApi.mockBundle().hist;
      const from: number = (page - 1) * HIST_PAGE_SIZE;
      const totalPage: number = Math.max(1, Math.ceil(all.length / HIST_PAGE_SIZE));
      return { items: all.slice(from, from + HIST_PAGE_SIZE), total: all.length, totalPage: totalPage };
    }
    return LibApi.getHists(page, HIST_PAGE_SIZE);
  }

  /**
   * 缓存**内容**变化广播（首页图书馆方卡订阅）。
   *
   * ⚠ 不能复用 `libRev`：`LibraryPage` 上有 `@StorageProp('libRev') @Watch('onLibRev') →
   * refresh()`，而 refresh 又会写缓存 —— 在 saveCache 里自增 libRev 就是
   * 「保存 → 广播 → 刷新 → 再保存」的死循环（真机表现为一直转圈 + 流量飙升）。
   * 这里用一个语义为「缓存变了，读一下就行」的独立键，首页只读、不写，天然无环。
   */
  private static bumpCardRev(): void {
    const rev: number = AppStorage.get<number>('libCardRev') ?? 0;
    AppStorage.setOrCreate<number>('libCardRev', rev + 1);
  }

  private static saveCache(b: LibBundleV2): void {
    try {
      // 用 put 而不是 cacheJSON：后者会刷新全局 KEY_CACHE_TIME，
      // 把 JwApi 的课表内存缓存一起判为失效（图书馆写缓存不该牵连课表）
      DataStore.put(KEY_LIB_CACHE_V2, JSON.stringify(b));
      LibApi.bumpCardRev();
    } catch (e) {
      // 缓存失败不影响展示
    }
  }

  /** 读缓存（秒开用）；结构版本不符或解析失败返回 null */
  static loadCached(): LibBundleV2 | null {
    const raw: string = DataStore.loadJSON(KEY_LIB_CACHE_V2);
    if (raw.length === 0) {
      return null;
    }
    let root: ESObject;
    try {
      root = JSON.parse(raw);
    } catch (e) {
      return null;
    }
    const rec: Record<string, ESObject> = LibApi.obj(root);
    const schema: ESObject = rec['schema'];
    const loans: ESObject = rec['loans'];
    if (schema === undefined || `${schema}` !== `${CACHE_SCHEMA}` || !Array.isArray(loans)) {
      // 跨版本 / 半截文件 / 手改 → 直接丢，别让脏数据进 UI（v1 缓存字段全缺，会算出 NaN）
      DataStore.remove(KEY_LIB_CACHE_V2);
      return null;
    }
    return root as LibBundleV2;
  }

  /** 清掉 v1 遗留缓存（只跑一次；老用户升级后带着一份 200KB 死数据没意义） */
  private static purgeV1(): void {
    if (DataStore.get(KEY_LIB_CACHE_V1).length > 0) {
      DataStore.remove(KEY_LIB_CACHE_V1);
    }
  }

  /**
   * 只清数据缓存、保留 meta 会话。
   *
   * 「我的 → 清除缓存」承诺「保留登录信息」，而 clearCache() 会连 meta-opac.session
   * 一起丢掉（用户得重新走一遍门户登录）。所以那个入口必须走这里。
   */
  static clearDataCache(): void {
    DataStore.remove(KEY_LIB_CACHE_V2);
    LibApi.purgeV1();
    LibApi.bumpCardRev();   // 首页方卡据此退回「—」+「点按查看」
  }

  /** 清缓存（清空数据 / 退出登录时调用，连同会话一起丢） */
  static clearCache(): void {
    DataStore.remove(KEY_LIB_CACHE_V2);
    DataStore.remove(KEY_LIB_CACHE_V1);
    LibApi.clearSession();
    LibApi.bumpCardRev();
  }

  /** 彻底重置（退出登录时调用） */
  static resetAll(): void {
    LibApi.clearCache();
    DataStore.remove(KEY_NATIVE_DEAD);
  }

  /**
   * 采纳网页版已建立的 meta 域会话（WebSurface 在落到 meta 域后调用）。
   * 采纳前先验一次「读者信息」：WebView 刚打开入口页时也可能有点无关 cookie，
   * 直接采纳会让图书馆页白刷一轮又失败，还会把「原生不可用」标记清掉，反而更慢。
   */
  static async adoptFromWebView(cookie: string): Promise<void> {
    if (cookie.length === 0) {
      return;
    }
    try {
      const res: HttpResult = await HttpClient.getExtra(`${Const.LIB_BASE_URL}/meta-local/opac/users/info`,
        LibApi.headers(cookie));
      if (res.code !== 200 || res.body.length === 0) {
        LogStore.log('图书馆', '会话', '暂不采纳', `网页版会话尚不可用（HTTP ${res.code}）`);
        return;
      }
    } catch (e) {
      LogStore.log('图书馆', '会话', '暂不采纳', `校验失败：${LogStore.errorOf(e as Object)}`);
      return;
    }
    LibApi.adoptSession(cookie);
  }

  static adoptSession(cookie: string): void {
    if (cookie.length === 0) {
      return;
    }
    LibApi.cookie = cookie;
    DataStore.put(KEY_LIB_SESSION, cookie);
    // 网页版已登录成功 → 清除冷却标记（下次可再试原生，通常此时 CASTGC 也齐了）
    LibApi.clearDead();
    LogStore.log('图书馆', '会话', '采纳网页版会话', `Cookie=${cookie.split(';').length}项`);
    // 通知图书馆页立刻重拉（Navigation 栈内页面没有 onPageShow，只能靠全局版本号）
    const rev: number = AppStorage.get<number>('libRev') ?? 0;
    AppStorage.setOrCreate('libRev', rev + 1);
  }
}
