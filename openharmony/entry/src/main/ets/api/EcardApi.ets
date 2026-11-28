/**
 * 一卡通（校园卡查询系统 `yktcx.njmu.edu.cn`）—— 只读接口层。
 *
 * ── 为什么不能复用现有封装（三条硬障碍，改前先看这段）──
 *   ① `NewsApi.req` 是 private，且不设超时、不抓 Set-Cookie → 用不了。
 *   ② `HttpClient` 强制 `expectDataType: STRING`（UTF-8）→ 本站 GBK，拿到就是乱码，
 *      而且是「已经错误解码过的字符串」，再转码救不回来 → 必须自己发请求并取 ARRAY_BUFFER。
 *   ③ `HttpClient` 的 Cookie 注入与 `headersReceive` **只对教务域 jwpt 生效**（isJwHost）
 *      → 拿不到本站的 JSESSIONID → 必须自带 Cookie 罐。
 *
 * ── 本站协议要点（来自 2026-10-31 抓包，29 条请求）──
 *   · 会话只有 `JSESSIONID`（Servlet 会话 Cookie，Path=/，无 Domain/Expires/HttpOnly），
 *     在 `GET /homeLogin.action` 这一步下发；**登录 POST 本身不下发新 Cookie**。
 *   · 登录成功**没有 302**，返回 200 + frameset 宿主页；失败也是 200，正文里写原因。
 *   · 任意 `.action` 在会话失效时返回 **302 + Location 含 `nopurviewerror.jsp` + Body 长度 0**，
 *     且这个 302 **会顺手换发一个新的 JSESSIONID** —— 所以 3xx 时绝不能提交该响应的 Set-Cookie。
 *     这里用 `maxRedirects: 0` 把 302 拦下来；注意 `@ohos.net.http` 不会把「被禁止跟随的 302」
 *     当正常响应返回，而是抛业务码 **2300047**（libcurl TOO_MANY_REDIRECTS）。
 *     所以「3xx = 会话失效」在本文件里的实际落点是 `netCodeOf(e) === 2300047`，
 *     两处 catch 都要判它，否则真机上会显示成「网络不可用」（2026-10-31 踩过）。
 *   · 全站 GBK/gb2312。唯一例外 `/accountInfo.action` 是 utf-8，但本功能**不用它**
 *     —— 它那栏「余额」是卡芯片台账，实测恒 0.00，是死字段。
 *   · 验证码是**算术题**（中文数字 + 阿拉伯数字），加/减都可能 ⇒ **答案可能是负数**。
 *     原 UI 用 `InputType.Number` + `maxLength(2)`，而 SDK 明确写着 `Number`
 *     「Negative numbers and decimals are not supported」—— 负答案根本输不进去，
 *     这是「验证码频繁失败」的第一大原因（见 `view/EcardPage.ets` 的 captchaRow）。
 *   · 人工答验证码仍是默认路径；本地 OCR 自动识题只作为「预填建议」，见
 *     `docs/ocr-captcha-feasibility.md` 的可行性结论（系统 OCR 无置信度字段，不能盲提交）。
 *   · 历史流水是 4 跳表单链，action 上挂一次性令牌 `__continue=<32 位 hex>`，
 *     每响应一次就换新，共换 3 次 —— **只能从上一跳 HTML 里取，不能自己拼**。
 *
 * ── 会话策略：0 次自动重试 ──
 *   重登必须人工看验证码，自动重试只会把一次明确错误变成三次无意义请求，还会白刷验证码。
 *   所以收到 3xx → 清会话 → 抛 `SessionExpiredError` → UI 直接切登录卡。
 */

import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { SessionExpiredError } from './HttpClient';
import { SiteHTML } from './SiteHTML';
import { JwApi } from './JwApi';
import { DataStore } from '../common/DataStore';
import { LogStore } from '../common/LogStore';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { T } from '../common/I18n';
import { MockData } from '../mock/MockData';
import { EcardAccount, EcardBalance, EcardBundle, EcardHistPage, EcardSummary, EcardTxn }
  from '../model/EcardModels';

/** 会话 Cookie（持久化，冷启动回放） */
const KEY_SESSION: string = 'ecard_session_cookie';
/**
 * 「已登录」标记。
 *
 * 必须有这个标记，**不能只看 Cookie 罐非空**：`GET /homeLogin.action` 与验证码这两个
 * 匿名请求都会下发 JSESSIONID，罐子因此永远是满的。若拿「罐子非空」当登录态，
 * 冷启动会直接去请求 `accounttranUser.action` → 必然 302 → 弹「加载失败」，
 * 而用户其实连密码都还没输（2026-10-31 真机日志就是这个表现）。
 */
const KEY_LOGGED_IN: string = 'ecard_logged_in';
/** 「记住查询密码」（可选；属于登录态，已加入 DataStore.BACKUP_EXCLUDE） */
const KEY_PWD: string = 'ecard_pwd';
/** 上次登录学号（预填用，避免和历史账号键耦合） */
const KEY_STUNO: string = 'ecard_last_stuno';
/** 数据缓存（首页卡与二级页共用同一份） */
const KEY_CACHE: string = 'ecard_cache_v1';
/** 缓存结构版本；读回来不等于它就整份丢弃 */
const CACHE_SCHEMA: number = 2;

/**
 * 「未知金额」哨兵。
 *
 * 不用 -1：`amountFen` 的负数是合法值（支出），-1 分 = -0.01 元在语义上会和「没解析到」撞车。
 * 这里用一个绝不可能是真实金额的极值把两者彻底分开，`yuanText()` 见到它就显示「—」。
 */
export const ECARD_FEN_NA: number = -2147483647;

/**
 * `@ohos.net.http` 的错误码：重定向次数超限（libcurl CURLE_TOO_MANY_REDIRECTS）。
 * 因为本站所有请求都设 `maxRedirects: 0`，收到 302 就会以这个码报错 —— 等价于「会话失效」。
 */
const ECODE_TOO_MANY_REDIRECTS: number = 2300047;

/**
 * 表单里「 确 定 」按钮的 **GBK** 百分号编码。
 *
 * 老系统服务端按 GBK 解析表单，`encodeURIComponent(' 确 定 ')` 产出的是 UTF-8
 * （`%E7%A1%AE%E5%AE%9A`），服务端会当乱码。抓包原文就是 `+%C8%B7+%B6%A8+`，照抄。
 */
/** http 模块的错误码：参数校验失败（extraData 传空字符串就会撞上它） */
const ECODE_PARAM_ERROR: number = 401;
const SUBMIT_QD: string = 'Submit=+%C8%B7+%B6%A8+';

const UA: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36';

/** 一次请求的结果。`location` 只在 3xx 时有值，用于把失效信号写进日志。 */
interface EcardResp {
  code: number;
  body: string;
  location: string;
}

/** 解析出来的表单 */
interface EcardForm {
  action: string;
  inputs: Record<string, string>;
  selects: Record<string, string>;
}

/** 验证码图片 */
export interface EcardCaptcha {
  /** 不带 `data:` 前缀的 base64 */
  b64: string;
  /** 按魔数嗅探出来的 mime（服务端响应头里没有 Content-Type） */
  mime: string;
}

/** 登录失败（HTTP 200 + 正文提示，不是会话失效） */
export class EcardLoginError extends Error {
  constructor(msg: string) {
    super(msg);
    this.name = 'EcardLoginError';
  }
}

/**
 * 极简 Cookie 罐：只服务一个域，`name -> value`。
 *
 * 不照搬 `CasApi.CookieJar` 的「host + path」双层结构：本站只有一个 JSESSIONID、Path=/，
 * 双层结构在这里是纯负担。但要保留 `dumpHost` / `importHeader` 两个方法，
 * 因为持久化到 DataStore 的就是「拼成一串」的形态。
 */
class EcardJar {
  private map: Map<string, string> = new Map();

  /** 解析一条或多条 Set-Cookie 原文，只留 name=value，丢掉 Path/Expires 等属性 */
  setCookies(raw: string): void {
    if (raw.length === 0) {
      return;
    }
    const attrSkip: string[] = ['path', 'domain', 'expires', 'max-age', 'samesite', 'secure',
      'httponly', 'version', 'comment'];
    const re: RegExp = /([A-Za-z0-9_\-]+)=([^;,]*)/g;
    let m: RegExpExecArray | null = re.exec(raw);
    while (m !== null) {
      const k: string = m[1];
      const v: string = m[2].trim();
      if (v.length > 0 && attrSkip.indexOf(k.toLowerCase()) < 0) {
        this.map.set(k, v);
      }
      m = re.exec(raw);
    }
  }

  /** 拼成请求头用的 `n1=v1; n2=v2`；空罐返回空串 */
  dump(): string {
    const out: string[] = [];
    this.map.forEach((v: string, k: string) => {
      out.push(`${k}=${v}`);
    });
    return out.join('; ');
  }

  /** 从持久化的整串回放 */
  importHeader(header: string): void {
    const parts: string[] = header.split(';');
    for (let i: number = 0; i < parts.length; i++) {
      const seg: string = parts[i].trim();
      const eq: number = seg.indexOf('=');
      if (eq > 0) {
        this.map.set(seg.substring(0, eq).trim(), seg.substring(eq + 1).trim());
      }
    }
  }

  clear(): void {
    this.map.clear();
  }
}

export class EcardApi {
  private static jar: EcardJar = new EcardJar();
  /** 是否已从磁盘回放过一次（冷启动只读一次盘） */
  private static loaded: boolean = false;
  /** 是否真正走过一次成功的登录（见 KEY_LOGGED_IN 注释） */
  private static loggedInFlag: boolean = false;

  // ─────────────────────────── 会话 ───────────────────────────

  /**
   * 罐子里有没有 Cookie（**可能是登录前的匿名会话**）。
   * 只在 `fetchCaptcha` / `login` 内部用来决定「要不要再取一次登录页」；
   * 页面判断「能不能直接拉数据」一律用 `isLoggedIn()`。
   */
  static hasSession(): boolean {
    EcardApi.ensureLoaded();
    return EcardApi.jar.dump().length > 0;
  }

  /** 真正的登录态：登录 POST 成功过 + 罐子里还有 Cookie */
  static isLoggedIn(): boolean {
    EcardApi.ensureLoaded();
    return EcardApi.loggedInFlag && EcardApi.jar.dump().length > 0;
  }

  /** 主动丢会话（退出登录 / 清缓存 / 收到 302 后） */
  static clearSession(): void {
    EcardApi.jar.clear();
    EcardApi.loggedInFlag = false;
    EcardApi.loaded = true;
    DataStore.remove(KEY_SESSION);
    DataStore.remove(KEY_LOGGED_IN);
  }

  /**
   * 退出登录时的彻底清理：会话 + 余额/流水缓存 + 6 位查询密码。
   * 只在「退出登录」调用；`clearSession()` 用于会话失效，不能顺手删查询密码
   * （否则用户每次被踢下线都要重输一遍）。
   *
   * 不清理的副作用很直观：换账号登录后首页余额卡还挂着上一个人的钱数。
   */
  static clearOnLogout(): void {
    EcardApi.clearSession();
    EcardApi.clearDataCache();
    DataStore.remove(KEY_PWD);
    DataStore.remove(KEY_STUNO);
  }

  private static ensureLoaded(): void {
    if (EcardApi.loaded) {
      return;
    }
    EcardApi.loaded = true;
    EcardApi.loggedInFlag = DataStore.get(KEY_LOGGED_IN).length > 0;
    const saved: string = DataStore.get(KEY_SESSION);
    if (saved.length > 0) {
      EcardApi.jar.importHeader(saved);
    }
  }

  private static persist(): void {
    const s: string = EcardApi.jar.dump();
    if (s.length > 0) {
      DataStore.put(KEY_SESSION, s);
    }
  }

  static savedStuNo(): string {
    const mine: string = DataStore.get(KEY_STUNO);
    if (mine.length > 0) {
      return mine;
    }
    // 回落到统一认证记下的账号（同一串学号，不额外存一份）
    return DataStore.get(DataStore.KEY_AUTO_ACCOUNT);
  }

  static savedPwd(): string {
    return DataStore.get(KEY_PWD);
  }

  /** 空串 = 清除 */
  static rememberPwd(pwd: string): void {
    if (pwd.length > 0) {
      DataStore.put(KEY_PWD, pwd);
    } else {
      DataStore.remove(KEY_PWD);
    }
  }

  /** 功能浏览模式（不登录也能看界面）下禁止访问真实接口 */
  private static blocked(): boolean {
    return JwApi.USE_MOCK && !AppState.debugNetwork;
  }

  /**
   * 功能浏览模式的演示数据。
   *
   * 为什么要有：`blocked()` 只做拦截，页面拿不到任何数据 → 一卡通页在浏览模式下
   * 是一片空白 + 「功能浏览模式下无法访问一卡通」，演示等于没有。
   * 这里按真实接口的模型造一份完整快照（余额 / 当日 / 历史），
   * 让邀测评审能看到真实版式。金额单位一律**分**，与真实链路一致。
   */
  static mockBundle(): EcardBundle {
    const now: number = Date.now();
    const day = (offset: number): string => {
      const d: Date = new Date(now - offset * 24 * 60 * 60 * 1000);
      const mm: string = `${d.getMonth() + 1}`.padStart(2, '0');
      const dd: string = `${d.getDate()}`.padStart(2, '0');
      return `${d.getFullYear()}/${mm}/${dd}`;
    };
    const txn = (offset: number, hhmm: string, kind: string, sub: string, amountYuan: number,
      balanceYuan: number, seq: number, today: boolean): EcardTxn => {
      const d: string = day(offset);
      const time: string = `${d} ${hhmm}:00`;
      const amountFen: number = Math.round(amountYuan * 100);
      const balanceFen: number = Math.round(balanceYuan * 100);
      return {
        key: `${time}|${kind}|${amountFen}|${balanceFen}`,
        time: time,
        day: d,
        stuNo: MockData.PROFILE.studentId,
        name: MockData.PROFILE.name,
        kind: kind,
        subsystem: sub,
        amountFen: amountFen,
        balanceFen: balanceFen,
        seq: seq,
        status: '正常',
        today: today
      };
    };
    const todayList: EcardTxn[] = [
      txn(0, '11:42', '持卡人消费', '江宁第一食堂', -13.5, 386.2, 753, true),
      txn(0, '07:56', '持卡人消费', '江宁第一食堂', -5.0, 399.7, 752, true)
    ];
    const histList: EcardTxn[] = todayList.concat([
      txn(1, '18:20', '持卡人消费', '江宁第二食堂', -16.0, 404.7, 751, false),
      txn(1, '12:05', '持卡人消费', '江宁第一食堂', -12.5, 420.7, 750, false),
      txn(2, '19:10', '持卡人消费', '江宁集中供热水控', -8.0, 433.2, 749, false),
      txn(2, '11:38', '持卡人消费', '江宁第一食堂', -14.0, 441.2, 748, false),
      txn(4, '10:15', '存款', '自助充值', 200.0, 455.2, 745, false),
      txn(5, '17:40', '持卡人消费', '江宁第二食堂', -18.5, 255.2, 744, false),
      txn(6, '08:12', '持卡人消费', '江宁第一食堂', -4.5, 273.7, 743, false)
    ]);
    const mainFen: number = Math.round(386.2 * 100);
    const balance: EcardBalance = {
      cardNo: '1',
      accounts: [{ code: '000', name: '电子账户', balanceFen: mainFen }],
      mainFen: mainFen,
      fetchedAt: now
    };
    return {
      schema: CACHE_SCHEMA,
      at: now,
      balance: balance,
      today: todayList,
      hist: histList,
      histStart: day(30).replace(/\//g, ''),
      histEnd: day(0).replace(/\//g, ''),
      histError: ''
    };
  }

  /** 功能浏览模式：直接返回演示快照（页面与真实链路走同一套模型） */
  static async loadAllMock(): Promise<EcardBundle> {
    return EcardApi.mockBundle();
  }

  // ─────────────────────────── 请求器 ───────────────────────────

  /**
   * 统一请求出口。
   *
   * 三个参数决定成败，改前务必看清：
   *   · `expectDataType: ARRAY_BUFFER` —— 本站 GBK，用 STRING 拿到的已是错误解码串；
   *   · `maxRedirects: 0` —— 不跟 302。本站合法响应全是 200，任何 3xx 都等价于会话失效，
   *     直接拿到 302 比「跟随后再看落地页」干净，也不会把 302 换发的新 JSESSIONID 存进去；
   *   · `destroy()` 放在 finally，但必须在 `decodeGbk` **之后** —— 二进制结果要先解成字符串。
   */
  private static async req(path: string, method: http.RequestMethod, body: string = '',
    useCookie: boolean = true): Promise<EcardResp> {
    if (EcardApi.blocked()) {
      throw new Error(T('功能浏览模式下无法访问一卡通'));
    }
    EcardApi.ensureLoaded();
    const url: string = path.startsWith('http') ? path : `${Const.ECARD_BASE_URL}${path}`;
    const t0: number = Date.now();
    const client: http.HttpRequest = http.createHttp();
    try {
      const header: Record<string, string> = {
        'User-Agent': UA,
        'Accept': 'text/html,application/xhtml+xml,image/*,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9'
      };
      if (method === http.RequestMethod.POST) {
        header['Content-Type'] = 'application/x-www-form-urlencoded';
        // 抓包证实服务端不校验 Referer，但带上更接近真实浏览器，避免个别中间件挑刺
        header['Referer'] = `${Const.ECARD_BASE_URL}${Const.ECARD_HIST_PAGE}`;
      }
      if (useCookie) {
        const ck: string = EcardApi.jar.dump();
        if (ck.length > 0) {
          header['Cookie'] = ck;
        }
      }
      // ★ extraData **不能传空字符串**：@ohos.net.http 会把它当参数校验失败，
      //   抛 BusinessError(code=401, "Parameter error")。历史流水的第 4 跳正是空 body
      //   （老系统那一跳不提交任何业务字段，靠会话态出结果），此前因此整条链路报错。
      const payload: string | undefined =
        method === http.RequestMethod.POST && body.length > 0 ? body : undefined;
      const resp: http.HttpResponse = await client.request(url, {
        method: method,
        header: header,
        extraData: payload,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        maxRedirects: 0,
        connectTimeout: 15000,
        readTimeout: 20000,
        usingCache: false
      });
      const code: number = resp.responseCode as number;
      const hdr: Record<string, Object> = resp.header as Record<string, Object>;
      const locObj: Object | undefined = hdr['location'] ?? hdr['Location'];
      const location: string = locObj !== undefined ? String(locObj) : '';
      // 3xx：会话失效。**不提交这一跳的 Set-Cookie**（它会换发新 JSESSIONID，
      // 把新号当有效会话是这里最隐蔽的坑），直接清会话上抛。
      if (code >= 300 && code < 400) {
        EcardApi.clearSession();
        LogStore.logNet('一卡通', '请求', '会话失效', {
          method: EcardApi.methodName(method), url: url, status: `${code}`,
          detail: `302 → ${location}（已清会话，需人工重新登录）`
        });
        throw new SessionExpiredError(T('一卡通登录已失效，请重新登录'));
      }
      // 只有 200 才收 Cookie
      const scObj: Object | undefined = hdr['set-cookie'] ?? hdr['Set-Cookie'];
      if (scObj !== undefined) {
        EcardApi.jar.setCookies(String(scObj));
      }
      const buf: ArrayBuffer = resp.result as ArrayBuffer;
      // ★ destroy 必须晚于这一步（见方法头注释第 3 条）
      const text: string = EcardApi.decodeGbk(buf);
      EcardApi.persist();
      LogStore.logNet('一卡通', '请求', '成功', {
        method: EcardApi.methodName(method), url: url, status: `${code}`,
        cost: `${Date.now() - t0}ms`,
        respHeaders: LogStore.respHeaderSummary(resp.header as Object),
        body: text
      });
      return { code: code, body: text, location: location };
    } catch (e) {
      if (e instanceof SessionExpiredError) {
        throw e as SessionExpiredError;
      }
      // ★ 2300047 = libcurl 的 TOO_MANY_REDIRECTS。本文件所有请求都设了 `maxRedirects: 0`，
      //   @ohos.net.http 不会把「被禁止跟随的 302」当正常响应返回，而是直接抛这个错。
      //   所以它的真实含义是「服务端回了 3xx」= 会话失效（Location 恒为 nopurviewerror.jsp），
      //   **不是网络不可用**。此前没判它，真机上就显示成「网络不可用，请检查网络后重试」。
      if (EcardApi.netCodeOf(e as Object) === ECODE_TOO_MANY_REDIRECTS) {
        EcardApi.clearSession();
        LogStore.log('一卡通', '请求', '会话失效', `${url} 302（已清会话，需重新登录）`);
        throw new SessionExpiredError(T('一卡通登录已失效，请重新登录'));
      }
      // 401 = http 模块的参数校验失败（不是服务端 401，也不是会话失效、更不是没网）。
      // 单独报出来，别再一律说成「网络不可用」——那条提示把真正的参数问题埋了两次。
      if (EcardApi.netCodeOf(e as Object) === ECODE_PARAM_ERROR) {
        LogStore.log('一卡通', '请求', '参数错误', `${url} ${LogStore.errorOf(e as Object)}`);
        throw new Error(T('请求参数未通过校验，请重试'));
      }
      LogStore.log('一卡通', '请求', '异常', `${url} ${LogStore.errorOf(e as Object)}`);
      throw new Error(T('网络不可用，请检查网络后重试'));
    } finally {
      client.destroy();
    }
  }

  /** 取二进制响应（验证码图片专用：不解码、不记正文） */
  private static async reqBinary(path: string): Promise<ArrayBuffer> {
    if (EcardApi.blocked()) {
      throw new Error(T('功能浏览模式下无法访问一卡通'));
    }
    EcardApi.ensureLoaded();
    const url: string = path.startsWith('http') ? path : `${Const.ECARD_BASE_URL}${path}`;
    const client: http.HttpRequest = http.createHttp();
    try {
      const header: Record<string, string> = {
        'User-Agent': UA,
        'Accept': 'image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8',
        'Referer': `${Const.ECARD_BASE_URL}${Const.ECARD_LOGIN_PAGE}`
      };
      const ck: string = EcardApi.jar.dump();
      if (ck.length > 0) {
        header['Cookie'] = ck;
      }
      const resp: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.GET,
        header: header,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        maxRedirects: 0,
        connectTimeout: 15000,
        readTimeout: 20000,
        usingCache: false
      });
      const code: number = resp.responseCode as number;
      if (code >= 300 && code < 400) {
        EcardApi.clearSession();
        throw new SessionExpiredError(T('一卡通登录已失效，请重新登录'));
      }
      const hdr: Record<string, Object> = resp.header as Record<string, Object>;
      const scObj: Object | undefined = hdr['set-cookie'] ?? hdr['Set-Cookie'];
      if (scObj !== undefined) {
        EcardApi.jar.setCookies(String(scObj));
        EcardApi.persist();
      }
      return resp.result as ArrayBuffer;
    } catch (e) {
      if (e instanceof SessionExpiredError) {
        throw e as SessionExpiredError;
      }
      // 同 `req`：验证码请求也设了 maxRedirects: 0，2300047 同样是「拿到 302」
      if (EcardApi.netCodeOf(e as Object) === ECODE_TOO_MANY_REDIRECTS) {
        EcardApi.clearSession();
        throw new SessionExpiredError(T('一卡通登录已失效，请重新登录'));
      }
      throw new Error(T('网络不可用，请检查网络后重试'));
    } finally {
      client.destroy();
    }
  }

  /** 取 @ohos.net.http 抛出的业务错误码（普通 Error 没有 code，返回 -1） */
  private static netCodeOf(e: Object): number {
    const be: BusinessError = e as BusinessError;
    const c: number = be.code as number;
    return typeof c === 'number' ? c : -1;
  }

  private static methodName(m: http.RequestMethod): string {
    return m === http.RequestMethod.POST ? 'POST' : 'GET';
  }

  /**
   * GBK 解码 —— 全站唯一编码通道。
   *
   * 失败兜底：`gb18030` 是 GBK 的超集，兼容性只会更好。
   * 如果这里解出「锟斤拷」，第一嫌疑不是编码名写错，而是上游误用了 `HttpDataType.STRING`。
   */
  private static decodeGbk(buf: ArrayBuffer): string {
    if (buf === undefined || buf.byteLength === 0) {
      return '';
    }
    const u8: Uint8Array = new Uint8Array(buf);
    try {
      return util.TextDecoder.create('gbk', { ignoreBOM: true }).decodeToString(u8);
    } catch (e) {
      try {
        return util.TextDecoder.create('gb18030', { ignoreBOM: true }).decodeToString(u8);
      } catch (e2) {
        return '';
      }
    }
  }

  // ─────────────────────────── 表单工具 ───────────────────────────

  /** 取属性值：`name="v"` / `name='v'` / `name=v` */
  private static attrOf(attrs: string, name: string): string {
    const re: RegExp = new RegExp(`${name}\\s*=\\s*("([^"]*)"|'([^']*)'|([^\\s>]+))`, 'i');
    const m: RegExpExecArray | null = re.exec(attrs);
    if (m === null) {
      return '';
    }
    const v: string | undefined = m[2] ?? m[3] ?? m[4];
    return v !== undefined ? v : '';
  }

  /** 页面里所有 `<form>` 解析成结构；`skipSubmit` 时丢掉 submit/image/button 三类输入 */
  private static pickForm(html: string, idx: number, skipSubmit: boolean = true): EcardForm | null {
    const formRe: RegExp = /<form([^>]*)>([\s\S]*?)<\/form>/gi;
    let count: number = 0;
    let m: RegExpExecArray | null = formRe.exec(html);
    while (m !== null) {
      if (count === idx) {
        return EcardApi.buildForm(m[1], m[2], skipSubmit);
      }
      count++;
      m = formRe.exec(html);
    }
    return null;
  }

  /** 第一个 action 里带 `__continue` 的 form（历史流水 4 跳全靠它定位） */
  private static firstContinueForm(html: string): EcardForm | null {
    const formRe: RegExp = /<form([^>]*)>([\s\S]*?)<\/form>/gi;
    let m: RegExpExecArray | null = formRe.exec(html);
    while (m !== null) {
      const attrs: string = m[1];
      if (attrs.indexOf('__continue') >= 0) {
        return EcardApi.buildForm(attrs, m[2], true);
      }
      m = formRe.exec(html);
    }
    // 退化：整页搜一次 `action="...__continue=..."`
    const loose: RegExp = /action\s*=\s*"([^"]*__continue[^"]*)"/i;
    const lm: RegExpExecArray | null = loose.exec(html);
    if (lm !== null) {
      return { action: lm[1], inputs: {}, selects: {} };
    }
    return null;
  }

  private static buildForm(attrs: string, inner: string, skipSubmit: boolean): EcardForm {
    const inputs: Record<string, string> = {};
    const inputRe: RegExp = /<input([^>]*?)\/?>/gi;
    let m: RegExpExecArray | null = inputRe.exec(inner);
    while (m !== null) {
      const ia: string = m[1];
      const name: string = EcardApi.attrOf(ia, 'name');
      const type: string = EcardApi.attrOf(ia, 'type').toLowerCase();
      const skip: boolean = skipSubmit &&
        (type === 'submit' || type === 'image' || type === 'button' || type === 'reset');
      if (name.length > 0 && !skip) {
        inputs[name] = EcardApi.attrOf(ia, 'value');
      }
      m = inputRe.exec(inner);
    }
    const selects: Record<string, string> = {};
    const selRe: RegExp = /<select([^>]*)>([\s\S]*?)<\/select>/gi;
    let s: RegExpExecArray | null = selRe.exec(inner);
    while (s !== null) {
      const name: string = EcardApi.attrOf(s[1], 'name');
      if (name.length > 0) {
        selects[name] = EcardApi.pickOption(s[2]);
      }
      s = selRe.exec(inner);
    }
    return { action: EcardApi.attrOf(attrs, 'action'), inputs: inputs, selects: selects };
  }

  /** 取 select 里 selected 的 option；没有标记就取第一个（老系统默认首项即当前卡） */
  private static pickOption(inner: string): string {
    const optRe: RegExp = /<option([^>]*)>([\s\S]*?)<\/option>/gi;
    let first: string = '';
    let m: RegExpExecArray | null = optRe.exec(inner);
    while (m !== null) {
      const oa: string = m[1];
      let v: string = EcardApi.attrOf(oa, 'value');
      if (v.length === 0) {
        v = SiteHTML.strip(m[2]).trim();
      }
      if (first.length === 0) {
        first = v;
      }
      if (oa.toLowerCase().indexOf('selected') >= 0) {
        return v;
      }
      m = optRe.exec(inner);
    }
    return first;
  }

  /**
   * 拼 `application/x-www-form-urlencoded` 请求体。
   *
   * 两个必须的过滤：
   *   · 值含非 ASCII 的字段直接丢（GBK 值用 encodeURIComponent 编出来是 UTF-8，服务端当乱码）；
   *   · submit/image/button 在 `pickForm` 阶段已经丢了，这里只管补 `SUBMIT_QD`。
   */
  private static formBody(f: EcardForm, overrides: Record<string, string>): string {
    const parts: string[] = [];
    const push = (k: string, v: string): void => {
      if (v.length === 0) {
        return;
      }
      if (/[^\x00-\x7F]/.test(v)) {
        LogStore.log('一卡通', '表单', '跳过非 ASCII 字段', `${k}=${v.substring(0, 20)}`);
        return;
      }
      parts.push(`${encodeURIComponent(k)}=${encodeURIComponent(v)}`);
    };
    const ik: string[] = Object.keys(f.inputs);
    for (let i: number = 0; i < ik.length; i++) {
      push(ik[i], f.inputs[ik[i]]);
    }
    const sk: string[] = Object.keys(f.selects);
    for (let i: number = 0; i < sk.length; i++) {
      push(sk[i], f.selects[sk[i]]);
    }
    const ok: string[] = Object.keys(overrides);
    for (let i: number = 0; i < ok.length; i++) {
      // override 先删掉同名旧值再放新的，避免同一字段出现两次
      const key: string = ok[i];
      for (let j: number = parts.length - 1; j >= 0; j--) {
        if (parts[j].startsWith(`${encodeURIComponent(key)}=`)) {
          parts.splice(j, 1);
        }
      }
      push(key, overrides[key]);
    }
    return parts.join('&');
  }

  /**
   * 把 form.action 解析成绝对地址。
   *   `?__continue=xxx` → `<BASE><basePath>?__continue=xxx`（历史流水令牌就是这种裸 query）
   *   `/x.action`       → `<BASE>/x.action`
   *   其他               → `<BASE>/<basePath 所在目录>/...`（本站没遇到，按根拼）
   */
  private static resolveAction(basePath: string, action: string): string {
    if (action.startsWith('http')) {
      return action;
    }
    if (action.startsWith('?')) {
      return `${Const.ECARD_BASE_URL}${basePath}${action}`;
    }
    if (action.startsWith('/')) {
      return `${Const.ECARD_BASE_URL}${action}`;
    }
    if (action.length > 0) {
      return `${Const.ECARD_BASE_URL}/${action}`;
    }
    return `${Const.ECARD_BASE_URL}${basePath}`;
  }

  // ─────────────────────────── 验证码 / 登录 ───────────────────────────

  /**
   * 取算术验证码。
   *
   * **首跳必须先 GET 登录页**：JSESSIONID 是在 `/homeLogin.action` 这一步下发的，
   * 直接取图片会拿到一个没有会话归属的图，随后登录必然报「验证码错误」。
   *
   * @param fresh 强制丢掉当前会话再从头取。**登录失败后必须传 true**：
   *   老系统判「验证码错误／密码错误」时会话会进入半失效状态 —— 之后再取图，
   *   服务端照样回 200，但那张图不属于当前会话（答案与图错位）。
   *   拿旧会话一张接一张地换图，就是用户说的「验证码怎么输都错」。
   */
  static async fetchCaptcha(fresh: boolean = false): Promise<EcardCaptcha> {
    if (fresh) {
      EcardApi.clearSession();
    }
    try {
      return await EcardApi.captchaOnce();
    } catch (e) {
      if (!(e instanceof SessionExpiredError)) {
        throw e as Error;
      }
      // 持久化的 Cookie 罐在冷启动时是「满的」，但服务端会话早就超时了 ——
      // `hasSession()` 因此为 true，于是跳过登录页直接取图，撞回 302。
      // 清会话、重走登录页、再取一次；只重试一次，不把明确失败拖成多次请求。
      EcardApi.clearSession();
      return await EcardApi.captchaOnce();
    }
  }

  /** 取一次验证码（不做会话修复，由 fetchCaptcha 负责重试编排） */
  private static async captchaOnce(): Promise<EcardCaptcha> {
    if (!EcardApi.hasSession()) {
      await EcardApi.req(Const.ECARD_LOGIN_PAGE, http.RequestMethod.GET, '', false);
    }
    // `rand` 必须每次都是新值：老系统把它当「换一张图」的唯一信号，同值会命中
    // 浏览器/网关缓存 —— 用户看到一张新图，服务端答案却还是上一张的。
    // 原实现是 `Math.random() * 10000`（带小数的四位数），既可能重复也不像真实浏览器。
    const rand: string = `${Date.now()}${Math.floor(Math.random() * 1000)}`;
    const buf: ArrayBuffer = await EcardApi.reqBinary(`${Const.ECARD_CAPTCHA}?rand=${rand}`);
    const u8: Uint8Array = new Uint8Array(buf);
    if (u8.length === 0) {
      throw new Error(T('验证码获取失败，请点击重试'));
    }
    // 服务端响应头里没有 Content-Type，只能靠文件头魔数判图种：
    // 套错前缀（PNG 字节配 image/jpeg）在部分设备上直接显示不出来。
    let mime: string = 'image/jpeg';
    if (u8.length > 3 && u8[0] === 0x89 && u8[1] === 0x50) {
      mime = 'image/png';
    } else if (u8.length > 3 && u8[0] === 0x47 && u8[1] === 0x49) {
      mime = 'image/gif';
    } else if (u8.length > 2 && u8[0] === 0xFF && u8[1] === 0xD8) {
      mime = 'image/jpeg';
    }
    const b64: string = new util.Base64Helper().encodeToStringSync(u8);
    return { b64: b64, mime: mime };
  }

  /**
   * 登录。成功返回即已建立会话，失败抛 `EcardLoginError`（**不是** SessionExpiredError）。
   *
   * 判定方式只能看正文：成功是 200 + frameset 宿主页，失败也是 200 + 一段提示文字。
   */
  static async login(stuNo: string, pwd: string, answer: string): Promise<void> {
    if (!EcardApi.hasSession()) {
      await EcardApi.req(Const.ECARD_LOGIN_PAGE, http.RequestMethod.GET, '', false);
    }
    // 答案归一化：中文输入法会把负号打成全角「－」，粘贴时常带零宽/BOM，
    // 服务端只认 ASCII 的 `-`。这里统一成半角再提交，避免「看着一样却判错」。
    const ans: string = answer.trim()
      .replace(/[\uFF0D\u2010\u2011\u2012\u2013\u2014\u2212]/g, '-')
      .replace(/[^\d-]/g, '');
    const body: string =
      `name=${encodeURIComponent(stuNo)}&userType=1&passwd=${encodeURIComponent(pwd)}` +
      `&loginType=2&rand=${encodeURIComponent(ans)}&imageField.x=26&imageField.y=11`;
    const r: EcardResp = await EcardApi.req(Const.ECARD_LOGIN_POST, http.RequestMethod.POST, body);
    const html: string = r.body;
    if (html.indexOf('持卡人查询界面') >= 0 || html.toLowerCase().indexOf('<frameset') >= 0) {
      DataStore.put(KEY_STUNO, stuNo);
      // 登录成功才置「已登录」标记：这是页面判断能否直接拉数据的唯一依据
      EcardApi.loggedInFlag = true;
      DataStore.put(KEY_LOGGED_IN, '1');
      EcardApi.persist();
      LogStore.log('一卡通', '登录', '成功', `学号=${stuNo}`);
      return;
    }
    if (html.indexOf('验证码错误') >= 0) {
      throw new EcardLoginError(T('验证码错误，请重新输入'));
    }
    if (html.indexOf('密码') >= 0 && html.indexOf('错误') >= 0) {
      throw new EcardLoginError(T('查询密码错误（为 6 位数字，不是统一认证密码）'));
    }
    if (html.indexOf('不存在') >= 0) {
      throw new EcardLoginError(T('学号不存在'));
    }
    LogStore.log('一卡通', '登录', '失败', SiteHTML.strip(html).substring(0, 200));
    throw new EcardLoginError(T('登录失败，请检查学号与查询密码'));
  }

  // ─────────────────────────── 余额 ───────────────────────────

  /**
   * 余额。
   *
   * 来源是「电子账户」页：`GET /accounttranUser.action` 拿卡号 → `POST /accountTranInfo.action`
   * → 表格里 `000 | 电子账户 | 5.53`（单位**元**）。
   *
   * ⚠️ **绝不用 `POST /accountInfo.action` 的「余额」**：那一栏是卡芯片侧台账
   * （卡余额 / 当前过渡余额 / 上次过渡余额），实测恒 `0.00`，是死字段。
   */
  static async fetchBalance(): Promise<EcardBalance> {
    const p1: EcardResp = await EcardApi.req(Const.ECARD_ACCOUNT_PAGE, http.RequestMethod.GET);
    const f: EcardForm | null = EcardApi.pickForm(p1.body, 0);
    const cardNo: string = f !== null ? (f.selects['account'] ?? '') : '';
    if (cardNo.length === 0) {
      throw new Error(T('一卡通账号列表解析失败'));
    }
    const p2: EcardResp = await EcardApi.req(Const.ECARD_BALANCE_POST, http.RequestMethod.POST,
      `account=${encodeURIComponent(cardNo)}&${SUBMIT_QD}`);
    const accounts: EcardAccount[] = EcardApi.parseAccounts(p2.body);
    const main: number = EcardApi.pickMainFen(accounts);
    return {
      cardNo: cardNo,
      accounts: accounts,
      mainFen: main,
      fetchedAt: Date.now()
    };
  }

  private static parseAccounts(html: string): EcardAccount[] {
    const rows: string[][] = EcardApi.pickBalanceRows(html);
    const out: EcardAccount[] = [];
    for (let i: number = 0; i < rows.length; i++) {
      const r: string[] = rows[i];
      if (r.length < 3) {
        continue;
      }
      const code: string = r[0].trim();
      const name: string = r[1].trim();
      const amount: string = r[r.length - 1].trim();
      // 表头行：第二列是「类型名」而不是具体账户名
      if (code.indexOf('编号') >= 0 || name.indexOf('类型名') >= 0) {
        continue;
      }
      const fen: number = EcardApi.fenOf(amount);
      if (code.length === 0 && name.length === 0) {
        continue;
      }
      out.push({ code: code, name: name, balanceFen: fen });
    }
    return out;
  }

  /** 电子账户表：`<table class="dangrichaxun">` 里每行 3 格 */
  private static pickBalanceRows(html: string): string[][] {
    // allTableRows 返回「多张表 × 每张表多行 × 每行多格」= 三维，别写成二维
    const tables: string[][][] = EcardApi.allTableRows(html);
    let best: string[][] = [];
    let bestHit: number = 0;
    for (let i: number = 0; i < tables.length; i++) {
      const rows: string[][] = tables[i];
      let hit: number = 0;
      for (let j: number = 0; j < rows.length; j++) {
        if (rows[j].length >= 3) {
          hit++;
        }
      }
      if (hit > bestHit) {
        bestHit = hit;
        best = rows;
      }
    }
    return best;
  }

  /** 所有 `<table>` 逐块转成行数组（老系统一页常有多张表，`SiteHTML.table` 只取第一张，不够用） */
  private static allTableRows(html: string): string[][][] {
    const re: RegExp = /<table[^>]*>[\s\S]*?<\/table>/gi;
    const out: string[][][] = [];
    let m: RegExpExecArray | null = re.exec(html);
    while (m !== null) {
      out.push(SiteHTML.tableRows(m[0]));
      m = re.exec(html);
    }
    return out;
  }

  /** 主余额：优先「电子账户」那一行，否则取第一行 */
  private static pickMainFen(accounts: EcardAccount[]): number {
    if (accounts.length === 0) {
      return ECARD_FEN_NA;
    }
    for (let i: number = 0; i < accounts.length; i++) {
      if (accounts[i].name.indexOf('电子') >= 0) {
        return accounts[i].balanceFen;
      }
    }
    return accounts[0].balanceFen;
  }

  // ─────────────────────────── 当日流水 ───────────────────────────

  static async fetchToday(): Promise<EcardTxn[]> {
    const p1: EcardResp = await EcardApi.req(Const.ECARD_TODAY_PAGE, http.RequestMethod.GET);
    const f: EcardForm | null = EcardApi.pickForm(p1.body, 0);
    if (f === null) {
      throw new Error(T('一卡通当日流水页解析失败'));
    }
    // 注意服务端拼写就是 `accounttodatTrjnObject.action`（todat），照抄不纠错
    const action: string = EcardApi.resolveAction(Const.ECARD_TODAY_POST, f.action);
    const body: string = `${EcardApi.formBody(f, {})}&${SUBMIT_QD}`;
    const p2: EcardResp = await EcardApi.req(action, http.RequestMethod.POST, body);
    return EcardApi.parseTxnTable(p2.body, true).items;
  }

  // ─────────────────────────── 历史流水（4 跳） ───────────────────────────

  /**
   * 历史流水。
   *
   * 4 跳写死，不用循环：每一跳拿到的都是一个**新的一次性令牌**，且第 3 跳是「操作正进行」
   * 过渡页（正文只有一张 waiting.gif，1 秒后自动提交）。把 4 跳摊开写，出错时日志能定位到第几跳。
   *
   * 令牌一次性 → 每次查询都要重跑完整链路；「加载更早」也是重跑，不是翻页。
   */
  static async fetchHistory(start: string, end: string): Promise<EcardHistPage> {
    // 第 1 跳：入口页 → 令牌1 + 卡号
    const p1: EcardResp = await EcardApi.req(Const.ECARD_HIST_PAGE, http.RequestMethod.GET);
    const f1: EcardForm | null = EcardApi.firstContinueForm(p1.body);
    if (f1 === null) {
      throw new Error(T('一卡通流水入口解析失败'));
    }
    const cardNo: string = f1.selects['account'] ?? '';
    const a1: string = EcardApi.resolveAction(Const.ECARD_HIST_PAGE, f1.action);

    // 第 2 跳：账号 + 类型 → 日期表单（action 换成令牌2）
    const b2: string = `${EcardApi.formBody(f1, { 'account': cardNo, 'inputObject': 'all' })}&${SUBMIT_QD}`;
    const p2: EcardResp = await EcardApi.req(a1, http.RequestMethod.POST, b2);
    const f2: EcardForm | null = EcardApi.firstContinueForm(p2.body);
    if (f2 === null) {
      throw new Error(T('一卡通日期表单解析失败（第 2 跳）'));
    }
    const a2: string = EcardApi.resolveAction(Const.ECARD_HIST_PAGE, f2.action);

    // 第 3 跳：日期 → 「操作正进行」过渡页（只管取令牌3，不解析内容）
    const b3: string = `${EcardApi.formBody(f2, {
      'account': cardNo, 'inputStartDate': start, 'inputEndDate': end
    })}&${SUBMIT_QD}`;
    const p3: EcardResp = await EcardApi.req(a2, http.RequestMethod.POST, b3);
    const f3: EcardForm | null = EcardApi.firstContinueForm(p3.body);
    if (f3 === null) {
      throw new Error(T('一卡通过渡页解析失败（第 3 跳）'));
    }
    const a3: string = EcardApi.resolveAction(Const.ECARD_HIST_PAGE, f3.action);

    // 第 4 跳：无业务参数，靠会话态出结果
    const b4: string = EcardApi.formBody(f3, {});
    const p4: EcardResp = await EcardApi.req(a3, http.RequestMethod.POST, b4);
    const parsed: EcardParsedTable = EcardApi.parseTxnTable(p4.body, false);
    LogStore.log('一卡通', '历史流水', '成功',
      `${start}-${end} 卡=${cardNo} 令牌1=${EcardApi.tokenOf(a1)} 令牌2=${EcardApi.tokenOf(a2)} ` +
        `令牌3=${EcardApi.tokenOf(a3)} 条数=${parsed.items.length} 页长=${p4.body.length}`);
    return { items: parsed.items, summary: parsed.summary, start: start, end: end };
  }

  /** 取异常里的人话（Error.message 优先，取不到给个兜底文案） */
  private static msgOf(e: Object): string {
    const r: Record<string, Object> = e as Record<string, Object>;
    const msg: string = String(r['message'] ?? '');
    return msg.length > 0 ? msg : T('一卡通流水暂时查询不到');
  }

  /** 日志用：把 action 里的 __continue 截出来，方便和抓包结果对照 */
  private static tokenOf(url: string): string {
    const i: number = url.indexOf('__continue=');
    if (i < 0) {
      return '-';
    }
    const rest: string = url.substring(i + '__continue='.length);
    return rest.length > 8 ? rest.substring(0, 8) : rest;
  }

  // ─────────────────────────── 流水表解析 ───────────────────────────

  /**
   * 解析 9 列流水表。
   *
   * 列序：时间 | 学号 | 姓名 | 交易类型 | 子系统名称 | 交易额 | 现有余额 | 次数 | 状态
   *
   * 老系统一页常有多张表（导航表 / 布局表 / 数据表），所以不能取第一张，
   * 而是「哪张表里 9 列的行最多就用哪张」。表头行和末尾汇总行靠**首列是不是日期**过滤，
   * 比按行号跳更稳（汇总行是 `colspan` 单格，行号会漂）。
   */
  private static parseTxnTable(html: string, today: boolean): EcardParsedTable {
    const tables: string[][][] = EcardApi.allTableRows(html);
    let bestRows: string[][] = [];
    let bestHits: number = 0;
    for (let i: number = 0; i < tables.length; i++) {
      const rows: string[][] = tables[i];
      let hits: number = 0;
      for (let j: number = 0; j < rows.length; j++) {
        if (rows[j].length >= 9) {
          hits++;
        }
      }
      if (hits > bestHits) {
        bestHits = hits;
        bestRows = rows;
      }
    }
    const items: EcardTxn[] = [];
    const dateRe: RegExp = /^\d{4}\/\d{1,2}\/\d{1,2}(\s+\d{1,2}:\d{2}(:\d{2})?)?$/;
    for (let i: number = 0; i < bestRows.length; i++) {
      const r: string[] = bestRows[i];
      if (r.length < 9) {
        continue;
      }
      const time: string = r[0].trim();
      if (time.length === 0 || time.indexOf('时间') >= 0 || !dateRe.test(time)) {
        continue;
      }
      const amountFen: number = EcardApi.fenOf(r[5]);
      const balanceFen: number = EcardApi.fenOf(r[6]);
      const kind: string = r[3].trim();
      items.push({
        key: `${time}|${kind}|${amountFen}|${balanceFen}`,
        time: time,
        day: time.length >= 10 ? time.substring(0, 10) : time,
        stuNo: r[1].trim(),
        name: r[2].trim(),
        kind: kind,
        subsystem: r[4].trim(),
        amountFen: amountFen,
        balanceFen: balanceFen,
        seq: EcardApi.intOf(r[7]),
        status: r[8].trim(),
        today: today
      });
    }
    return { items: items, summary: EcardApi.parseSummary(html, bestHits) };
  }

  /**
   * 汇总行是纯文本（`本次查询共涉及:4次交易 ; 总计交易额为:-0.91（元）　共1页　当前第1页`），
   * 整页 strip 后正则取。注意空态是「共0页」——**这不是失败**，就是当天没有消费。
   */
  private static parseSummary(html: string, rowHint: number): EcardSummary {
    const text: string = SiteHTML.strip(html);
    let count: number = -1;
    let totalFen: number = ECARD_FEN_NA;
    let pageNo: number = -1;
    let totalPage: number = -1;
    let pageText: string = '';
    const cm: RegExpExecArray | null = /本次查询共涉及[：:]?\s*(\d+)\s*次交易/.exec(text);
    if (cm !== null) {
      count = Number.parseInt(cm[1]);
    }
    const tm: RegExpExecArray | null = /总计交易额为[：:]?\s*(-?\d+(?:\.\d+)?)\s*（?元）?/.exec(text);
    if (tm !== null) {
      totalFen = EcardApi.fenOf(tm[1]);
    }
    const pm: RegExpExecArray | null = /共\s*(\d+)\s*页[\s\S]{0,12}?当前第\s*(\d+)\s*页/.exec(text);
    if (pm !== null) {
      totalPage = Number.parseInt(pm[1]);
      pageNo = Number.parseInt(pm[2]);
      pageText = `共${totalPage}页 当前第${pageNo}页`;
    }
    // 兜底：汇总行没解析到时，用「9 列行数」当条数（至少不会显示 -1）
    if (count < 0 && rowHint > 0) {
      count = rowHint;
    }
    return { count: count, totalFen: totalFen, pageText: pageText, pageNo: pageNo, totalPage: totalPage };
  }

  /** 元 → 分。**不要 parseFloat*100 直接截断**：浮点会丢分（-0.4*100 = -40.000000000000006） */
  private static fenOf(s: string): number {
    if (s === undefined || s.length === 0) {
      return ECARD_FEN_NA;
    }
    const t: string = s.replace(/[,，\s]/g, '').replace(/[^\d.\-]/g, '');
    if (t.length === 0 || t === '-' || t === '.') {
      return ECARD_FEN_NA;
    }
    const n: number = Number(t);
    if (isNaN(n)) {
      return ECARD_FEN_NA;
    }
    return Math.round(n * 100);
  }

  private static intOf(s: string): number {
    if (s === undefined) {
      return -1;
    }
    const t: string = s.replace(/[^\d\-]/g, '');
    if (t.length === 0) {
      return -1;
    }
    const n: number = Number.parseInt(t);
    return isNaN(n) ? -1 : n;
  }

  // ─────────────────────────── 聚合 / 缓存 ───────────────────────────

  /** 历史窗口默认 30 天（服务端前端口径：跨度 ≤30 天） */
  private static readonly HIST_SPAN_DAYS: number = 30;

  static compactDay(d: Date): string {
    const m: string = EcardApi.pad2(d.getMonth() + 1);
    const day: string = EcardApi.pad2(d.getDate());
    return `${d.getFullYear()}${m}${day}`;
  }

  /** 两位数补零。不用 `String.padStart`：ArkTS 各版本支持度不一致，自己补最稳。 */
  private static pad2(n: number): string {
    return n < 10 ? `0${n}` : `${n}`;
  }

  static defaultWindow(): string[] {
    const now: Date = new Date();
    const end: string = EcardApi.compactDay(now);
    const from: Date = new Date(now.getTime() - EcardApi.HIST_SPAN_DAYS * 86400000);
    return [EcardApi.compactDay(from), end];
  }

  /**
   * 一次拉全套：余额 + 当日 + 近 30 天历史。
   *
   * 余额必须**先串行跑**：它是后面几跳拿卡号的来源（同一会话下复用 `account` 页），
   * 并发会让后两跳在「卡号还没定」时抢跑。当日与历史再并发。
   */
  static async loadAll(): Promise<EcardBundle> {
    const w: string[] = EcardApi.defaultWindow();
    // 余额是主指标：它失败才算整页失败
    const balance: EcardBalance = await EcardApi.fetchBalance();
    // 当日 / 历史各自降级：三条链路互相独立，不能因为「历史要跳 4 次、最容易挂」
    // 就把已经拿到的余额一起判死（真机上就是这么显示成「网络不可用」的）
    const todayP: Promise<EcardTxn[]> = EcardApi.fetchToday().catch((): EcardTxn[] => []);
    let histErr: string = '';
    const histP: Promise<EcardHistPage | null> = EcardApi.fetchHistory(w[0], w[1])
      .catch((e: Object): EcardHistPage | null => {
        histErr = EcardApi.msgOf(e);
        LogStore.log('一卡通', '历史流水', '失败', histErr);
        return null;
      });
    const today: EcardTxn[] = await todayP;
    const hist: EcardHistPage | null = await histP;
    const b: EcardBundle = {
      schema: CACHE_SCHEMA,
      at: Date.now(),
      balance: balance,
      today: today,
      hist: hist !== null ? hist.items : [],
      histStart: w[0],
      histEnd: w[1],
      histError: histErr
    };
    EcardApi.saveCache(b);
    const rev: number = AppStorage.get<number>('ecardRev') ?? 0;
    AppStorage.setOrCreate<number>('ecardRev', rev + 1);
    return b;
  }

  /** 首页下拉刷新用：无会话直接返回 null，任何异常都吞掉（首页不该因为一卡通报错） */
  static async refreshSilently(): Promise<EcardBundle | null> {
    if (EcardApi.blocked() || !EcardApi.isLoggedIn()) {
      return null;
    }
    try {
      return await EcardApi.loadAll();
    } catch (e) {
      LogStore.log('一卡通', '静默刷新', '失败', LogStore.errorOf(e as Object));
      return null;
    }
  }

  /** 「加载更早」：再往前推 30 天，跑一次完整 4 跳链（返回整页，页面据此推进 histStart） */
  static async loadEarlier(b: EcardBundle): Promise<EcardHistPage> {
    const endD: Date = EcardApi.parseCompact(b.histStart);
    const end: string = EcardApi.compactDay(new Date(endD.getTime() - 86400000));
    const from: Date = new Date(endD.getTime() - (EcardApi.HIST_SPAN_DAYS + 1) * 86400000);
    const start: string = EcardApi.compactDay(from);
    return EcardApi.fetchHistory(start, end);
  }

  private static parseCompact(s: string): Date {
    if (s.length !== 8) {
      return new Date();
    }
    const y: number = Number.parseInt(s.substring(0, 4));
    const m: number = Number.parseInt(s.substring(4, 6));
    const d: number = Number.parseInt(s.substring(6, 8));
    return new Date(y, m - 1, d);
  }

  static saveCache(b: EcardBundle): void {
    // 用 put 不用 cacheJSON：后者会刷新全局 KEY_CACHE_TIME，
    // 把课表 / 成绩 / 通知的内存缓存一起判为失效（LibApi.saveCache 踩过同一个坑）。
    DataStore.put(KEY_CACHE, JSON.stringify(b));
  }

  static loadCached(): EcardBundle | null {
    const raw: string = DataStore.loadJSON(KEY_CACHE);
    if (raw.length === 0) {
      return null;
    }
    try {
      const b: EcardBundle = JSON.parse(raw) as EcardBundle;
      if (`${b.schema}` !== `${CACHE_SCHEMA}`) {
        DataStore.remove(KEY_CACHE);
        return null;
      }
      return b;
    } catch (e) {
      DataStore.remove(KEY_CACHE);
      return null;
    }
  }

  /** 清缓存（「清除缓存」入口统一走这里；不动会话） */
  static clearDataCache(): void {
    DataStore.remove(KEY_CACHE);
    // 广播：首页余额卡据此退回「点按查询」，不继续挂旧数字
    const rev: number = AppStorage.get<number>('ecardRev') ?? 0;
    AppStorage.setOrCreate<number>('ecardRev', rev + 1);
  }

  // ─────────────────────────── 展示辅助 ───────────────────────────

  /** 分 → 「5.53」；未知显示「—」 */
  static yuanText(fen: number): string {
    if (fen === ECARD_FEN_NA || isNaN(fen)) {
      return '—';
    }
    const neg: boolean = fen < 0;
    const abs: number = Math.abs(fen);
    const yuan: number = Math.floor(abs / 100);
    const cent: string = EcardApi.pad2(abs % 100);
    return `${neg ? '-' : ''}${yuan}.${cent}`;
  }

  /** 近期流水：当日 + 历史合并去重，按时间倒序（时间串是定宽 `yyyy/MM/dd HH:mm:ss`，字典序即时间序） */
  static recentTxns(b: EcardBundle, n: number): EcardTxn[] {
    const seen: Map<string, EcardTxn> = new Map();
    for (let i: number = 0; i < b.today.length; i++) {
      seen.set(b.today[i].key, b.today[i]);
    }
    for (let i: number = 0; i < b.hist.length; i++) {
      if (!seen.has(b.hist[i].key)) {
        seen.set(b.hist[i].key, b.hist[i]);
      }
    }
    const all: EcardTxn[] = [];
    seen.forEach((v: EcardTxn) => {
      all.push(v);
    });
    all.sort((a: EcardTxn, b2: EcardTxn) => a.time < b2.time ? 1 : (a.time > b2.time ? -1 : 0));
    return all.length > n ? all.slice(0, n) : all;
  }

  /** 卡片副标题：`5.53 元 · 更新于 12:03` */
  static updatedText(at: number): string {
    if (at <= 0) {
      return '';
    }
    const d: Date = new Date(at);
    const hh: string = EcardApi.pad2(d.getHours());
    const mm: string = EcardApi.pad2(d.getMinutes());
    return `${hh}:${mm}`;
  }
}

/** `parseTxnTable` 的返回（表结构与汇总一起给，避免调用方再解析一遍） */
interface EcardParsedTable {
  items: EcardTxn[];
  summary: EcardSummary;
}
