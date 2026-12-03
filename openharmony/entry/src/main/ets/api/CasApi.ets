/**
 * CasApi —— 南医大统一身份认证（CAS 单点登录，不依赖 WebView）
 *
 * 目标：authserver.njmu.edu.cn（金智 IDS 统一身份认证平台）
 * 标准 CAS 协议流程：
 *  1) GET  authserver 登录页，提取 pwdEncryptSalt + execution + lt 隐藏域；
 *  2) checkNeedCaptcha 判断是否需要验证码（需要则抛出 CasCaptchaRequiredError，UI 转网页版兜底）；
 *  3) AES 加密密码（金智 IDS 方案），POST 登录表单（rememberMe 对应"7天免登录"）；
 *  4) 手动跟随 302 链（autoRedirect=false），按 host+path 维护 Cookie 罐，最终拿到 CASTGC（TGT 票据，相当于授权 code）；
 *  5) 携带 CASTGC + service=教务SSO端点 再次访问 authserver，换取 ST（ticket 服务票据）；
 *  6) 携带 ticket 访问教务系统 SSO 回调端点（/sso/jzlogin），换取 jwglxt 的 JSESSIONID + MOD_AUTH_CAS + route Cookie；
 *  7) 后续爬取课表/成绩/考试页面复用该 jwglxt 会话。
 *
 * 使用 @hms.collaboration.rcp：autoRedirect 默认 true，这里显式关闭并手动跟随，
 * 以在每一步注入/收集"按路径匹配"的 Cookie，规避同名 JSESSIONID 跨路径串味导致无限重定向/901。
 */
// 开源鸿蒙：@hms.collaboration.rcp 不存在，走本工程的同名替身（Cookie 由 CookieJar 管）
import * as rcp from '../common/oh/RcpCompat';
import { util } from '@kit.ArkTS';
import { aesEncryptPassword } from '../common/AesUtil';
import { LogStore } from '../common/LogStore';
import { DataStore } from '../common/DataStore';
import { SecureCred } from '../common/SecureCred';
import { Const } from '../common/Constants';

/** CAS（统一身份认证）登录入口 —— 南医大 authserver.njmu.edu.cn（金智 IDS） */
const CAS_LOGIN_URL: string = Const.CAS_LOGIN_URL;
/** 浏览器 UA（与服务端交互需要，部分网关按 UA 放行） */
const CAS_UA: string =
  'Mozilla/5.0 (Linux; HarmonyOS) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

/** 需要验证码时抛出，携带服务端验证码图片（base64，无前缀）；调用方展示图片让用户输入后重试 */
export class CasCaptchaRequiredError extends Error {
  /** 验证码图片 base64（可能为空：无法拉取图片时 UI 走网页登录兜底） */
  captchaImage: string = '';

  constructor(msg: string, image: string = '') {
    super(msg);
    this.name = 'CasCaptchaRequiredError';
    this.captchaImage = image;
  }
}

/**
 * 缺少可用的统一认证登录态，且**无法自动补建**（没有保存的账号密码 / 需要验证码）。
 * 这类失败必须让用户回登录页重新认证一次，本地重试只会空转。
 */
export class CasReauthRequiredError extends Error {
  constructor(msg: string) {
    super(msg);
    this.name = 'CasReauthRequiredError';
  }
}

/** 一跳响应 */
interface Hop {
  status: number;
  headers: rcp.ResponseHeaders;
  body: string;
  url: string;
}

/** Cookie 罐中的单条记录（按 host+path 隔离同名 Cookie） */
interface CookieEntry {
  name: string;
  value: string;
  path: string;
  /**
   * 过期时刻（ms）。0 = 会话级 Cookie（响应无 Expires / Max-Age）。
   *
   * 为什么要记：CASTGC 的寿命决定「何时必须续期」，而它是服务端下发的
   * （实测 14 天，但学校随时可能改配置）。写死 14 天等于把配置变更变成隐藏 bug，
   * 所以这里从 Set-Cookie 原样解析，解析不出就退回默认值（见 CasApi.tgcTtlDays）。
   */
  expiresAt: number;
}

/** 解析后的 URL 组成部分 */
interface UrlParts {
  host: string;
  path: string;
}

/** 一次 CAS 登录的产出：教务系统会话 Cookie 串 + CASTGC（7天免登录用） */
export interface CasLoginResult {
  cookie: string;
  castgc: string;
}

/**
 * 主机名归一化：去掉端口，统一小写。
 *
 * CAS 回跳地址常显式带端口（实测：`https://meta.njmu.edu.cn:443/meta-local/opac/cas/rosetta`），
 * 若 Cookie 罐按 "host:port" 建键，`meta.njmu.edu.cn:443` 与 `meta.njmu.edu.cn` 会分裂成两个桶：
 *   1) dumpHost('meta.njmu.edu.cn') 取不到 :443 桶里的会话 Cookie → 报「子系统会话建立失败（未下发 Cookie）」；
 *   2) 同一跳里 :443 的 Set-Cookie 不会回传给其余裸主机请求 → 整条 CAS 链可能在 casBoard 处断掉。
 * 浏览器语义下 443 与裸主机等价，这里统一收敛。
 */
function normHost(raw: string): string {
  const idx: number = raw.indexOf(':');
  const host: string = idx >= 0 ? raw.substring(0, idx) : raw;
  return host.toLowerCase();
}

/** 简易 Cookie 罐：host -> (name|path -> {name,value,path})，按路径隔离同名 Cookie */
class CookieJar {
  private jar: Map<string, Map<string, CookieEntry>> = new Map();

  private hostOf(url: string): string {
    const idx: number = url.indexOf('://');
    const rest: string = idx >= 0 ? url.substring(idx + 3) : url;
    const slash: number = rest.indexOf('/');
    return normHost(slash >= 0 ? rest.substring(0, slash) : rest);
  }

  private reqPathOf(url: string): string {
    const idx: number = url.indexOf('://');
    const rest: string = idx >= 0 ? url.substring(idx + 3) : url;
    const slash: number = rest.indexOf('/');
    if (slash < 0) {
      return '/';
    }
    const q: number = rest.indexOf('?', slash);
    return q >= 0 ? rest.substring(slash, q) : rest.substring(slash);
  }

  /** 从响应头解析并存入 Set-Cookie（支持多条、带 path 属性） */
  setCookies(url: string, header: rcp.ResponseHeaders): void {
    const sc: string | string[] | undefined = header['set-cookie'] as (string | string[] | undefined);
    if (sc === undefined) {
      return;
    }
    const list: string[] = Array.isArray(sc) ? sc : [String(sc)];
    const host: string = this.hostOf(url);
    if (!this.jar.has(host)) {
      this.jar.set(host, new Map());
    }
    const m: Map<string, CookieEntry> = this.jar.get(host)!;
    for (let i = 0; i < list.length; i++) {
      const seg: string[] = list[i].split(';');
      const eq: number = seg[0].indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const name: string = seg[0].substring(0, eq).trim();
      const value: string = seg[0].substring(eq + 1).trim();
      let path: string = '/';
      let expiresAt: number = 0;
      for (let j = 1; j < seg.length; j++) {
        const t: string = seg[j].trim();
        const lower: string = t.toLowerCase();
        if (lower.startsWith('path=')) {
          path = t.substring(5).trim();
          if (path.length === 0) {
            path = '/';
          }
        } else if (lower.startsWith('max-age=')) {
          // Max-Age 优先于 Expires（RFC 6265 §4.1.2.2）；<=0 表示立即失效，按会话级处理
          const sec: number = Number.parseInt(t.substring(8).trim(), 10);
          expiresAt = isNaN(sec) || sec <= 0 ? 0 : Date.now() + sec * 1000;
        } else if (lower.startsWith('expires=') && expiresAt === 0) {
          // 形如 "Wed, 09 Dec 2026 13:52:00 GMT"
          const ms: number = Date.parse(t.substring(8).trim());
          if (!isNaN(ms) && ms > Date.now()) {
            expiresAt = ms;
          }
        }
      }
      m.set(name + '|' + path, { name, value, path, expiresAt });
    }
  }

  /** 取某个请求 URL 应携带的 Cookie 头（按路径前缀匹配，path=/ 全匹配） */
  cookieHeader(url: string): string {
    const host: string = this.hostOf(url);
    const m: Map<string, CookieEntry> | undefined = this.jar.get(host);
    if (m === undefined) {
      return '';
    }
    const reqPath: string = this.reqPathOf(url);
    const out: string[] = [];
    m.forEach((c) => {
      if (reqPath.startsWith(c.path) || c.path === '/') {
        out.push(c.name + '=' + c.value);
      }
    });
    return out.join('; ');
  }

  /** 直接注入一条 cookie（冷启动自动重登时复用持久化 CASTGC） */
  putCookie(host: string, name: string, value: string, path: string = '/'): void {
    const key: string = normHost(host);
    if (!this.jar.has(key)) {
      this.jar.set(key, new Map());
    }
    this.jar.get(key)!.set(name + '|' + path, { name, value, path, expiresAt: 0 });
  }

  /** 取某 host 下某 name Cookie 的过期时刻（ms；0 = 会话级 / 不存在） */
  cookieExpireAt(host: string, name: string): number {
    const m: Map<string, CookieEntry> | undefined = this.jar.get(normHost(host));
    if (m === undefined) {
      return 0;
    }
    let found: number = 0;
    m.forEach((c: CookieEntry) => {
      if (c.name === name && c.expiresAt > found) {
        found = c.expiresAt;
      }
    });
    return found;
  }

  /** 取某 host 下指定 path 的某 name Cookie 值 */
  cookieValue(host: string, path: string, name: string): string {
    const full: string = this.cookieHeader('https://' + host + path);
    const parts: string[] = full.split(';');
    for (let i: number = 0; i < parts.length; i++) {
      const seg: string = parts[i].trim();
      const eq: number = seg.indexOf('=');
      if (eq > 0 && seg.substring(0, eq).trim() === name) {
        return seg.substring(eq + 1).trim();
      }
    }
    return '';
  }

  /** 导出某 host 的全部 Cookie 串（"n1=v1; n2=v2"），用于持久化可信设备凭据 */
  dumpHost(host: string): string {
    const m: Map<string, CookieEntry> | undefined = this.jar.get(normHost(host));
    if (m === undefined) {
      return '';
    }
    const out: string[] = [];
    m.forEach((c: CookieEntry) => {
      out.push(`${c.name}=${c.value}`);
    });
    return out.join('; ');
  }

  /** 从 Cookie 串导入（回放此前保存的可信设备凭据，如 MULTIFACTOR_BROWSER_FINGERPRINT） */
  importHeader(host: string, header: string, path: string = '/'): void {
    if (header.length === 0) {
      return;
    }
    const parts: string[] = header.split(';');
    for (let i: number = 0; i < parts.length; i++) {
      const seg: string = parts[i].trim();
      const eq: number = seg.indexOf('=');
      if (eq > 0) {
        this.putCookie(host, seg.substring(0, eq).trim(), seg.substring(eq + 1).trim(), path);
      }
    }
  }
}

/** 解析绝对 URL 的 host 与 path（ArkTS 不依赖标准 URL） */
function parseUrl(url: string): UrlParts {
  const idx: number = url.indexOf('://');
  const rest: string = idx >= 0 ? url.substring(idx + 3) : url;
  const slash: number = rest.indexOf('/');
  const host: string = slash >= 0 ? rest.substring(0, slash) : rest;
  let path: string = slash >= 0 ? rest.substring(slash) : '/';
  const q: number = path.indexOf('?');
  if (q >= 0) {
    path = path.substring(0, q);
  }
  return { host, path };
}

export class CasApi {
  // ── 验证码会话保持 ──
  // 金智 IDS 的图形验证码与会话（authserver JSESSIONID）绑定：
  // 第一次登录发现需要验证码时不能销毁会话，必须复用同一 session+CookieJar
  // 拉取验证码图片并在用户输入后继续 POST，否则验证码必然校验失败。
  private static pendingSession: rcp.Session | null = null;
  private static pendingJar: CookieJar | null = null;
  private static pendingSalt: string = '';
  private static pendingExecution: string = '';
  private static pendingLt: string = '';

  /** 从 authserver 拉取一张新的图形验证码（base64，无 data 前缀）。必须使用未销毁的登录会话。 */
  static async fetchCaptchaImage(session: rcp.Session, jar: CookieJar): Promise<string> {
    const url: string = `https://${Const.AUTH_HOST}/authserver/captcha.htl?ts=${new Date().getTime()}`;
    const request: rcp.Request = new rcp.Request(url, 'GET', {
      'User-Agent': CAS_UA,
      'Referer': CAS_LOGIN_URL,
      'Accept': 'image/avif,image/webp,image/png,image/jpeg,*/*',
      'Cookie': jar.cookieHeader(url)
    }, undefined);
    const bin: rcp.Response = await session.fetch(request);
    jar.setCookies(url, bin.headers);
    const buf: ArrayBuffer | undefined = bin.body;
    if (buf === undefined || buf.byteLength < 64) {
      throw new Error('验证码图片拉取失败');
    }
    const helper: util.Base64Helper = new util.Base64Helper();
    return helper.encodeToStringSync(new Uint8Array(buf));
  }

  /** 刷新验证码：用户点击验证码图片时调用（复用挂起的登录会话）。失败返回空串。 */
  static async refreshCaptcha(): Promise<string> {
    if (CasApi.pendingSession === null || CasApi.pendingJar === null) {
      return '';
    }
    try {
      const b64: string = await CasApi.fetchCaptchaImage(CasApi.pendingSession, CasApi.pendingJar);
      return b64;
    } catch (e) {
      return '';
    }
  }

  /** 释放挂起的登录会话（登录成功/彻底失败后调用；session 实际关闭交由调用处 finally） */
  private static clearPending(): void {
    CasApi.pendingSession = null;
    CasApi.pendingJar = null;
    CasApi.pendingSalt = '';
    CasApi.pendingExecution = '';
    CasApi.pendingLt = '';
  }

  /**
   * 执行原生 CAS 统一认证登录，返回教务系统会话 Cookie 串（含 jwglxt JSESSIONID 与 route）与 CASTGC（用于 7天免登录）。
   * @param captcha 图形验证码（首次登录留空；服务端要求验证码时抛 CasCaptchaRequiredError 并携带图片，用户输入后重传）
   */
  static async nativeCasLogin(account: string, password: string, remember7d: boolean, captcha: string = ''): Promise<CasLoginResult> {
    // 复用挂起会话（验证码重试链路），否则新建
    let session: rcp.Session;
    let jar: CookieJar;
    let reuse: boolean = false;
    if (CasApi.pendingSession !== null && CasApi.pendingJar !== null) {
      session = CasApi.pendingSession;
      jar = CasApi.pendingJar;
      reuse = true;
    } else {
      session = CasApi.newSession();
      jar = new CookieJar();
    }
    const authHost: string = Const.AUTH_HOST;
    try {
      // ── STEP 1: 取统一认证登录页，拿 salt / execution / lt（验证码重试时复用上次的表单参数）──
      let salt: string = '';
      let execution: string = '';
      let lt: string = '';
      if (reuse && CasApi.pendingExecution.length > 0) {
        salt = CasApi.pendingSalt;
        execution = CasApi.pendingExecution;
        lt = CasApi.pendingLt;
      } else {
        const p1: Hop = await CasApi.fetch(session, jar, CAS_LOGIN_URL, 'GET');
        salt = CasApi.pick(p1.body, /name="pwdEncryptSalt"\s+value="([^"]*)"/) ||
          CasApi.pick(p1.body, /id="pwdEncryptSalt"\s+value="([^"]*)"/);
        execution = CasApi.pick(p1.body, /name="execution"\s+value="([^"]*)"/);
        lt = CasApi.pick(p1.body, /name="lt"\s+value="([^"]*)"/);
        if (salt.length === 0 || execution.length === 0) {
          CasApi.clearPending();
          throw new Error('无法解析统一认证登录页（salt/execution 缺失）');
        }
        // 挂起会话参数（供验证码重试复用）
        CasApi.pendingSession = session;
        CasApi.pendingJar = jar;
        CasApi.pendingSalt = salt;
        CasApi.pendingExecution = execution;
        CasApi.pendingLt = lt;
      }

      // ── STEP 2: 是否需要验证码 ──
      if (captcha.length === 0) {
        const capUrl: string = `https://${authHost}/authserver/checkNeedCaptcha.htl?username=${encodeURIComponent(account)}&_=${new Date().getTime()}`;
        const cap: Hop = await CasApi.fetch(session, jar, capUrl, 'GET', {
          'Referer': CAS_LOGIN_URL,
          'X-Requested-With': 'XMLHttpRequest',
          'Accept': 'application/json'
        });
        const needCap: boolean = /"isNeed"\s*:\s*true/.test(cap.body) || /id="captchaId"/.test(cap.body);
        if (needCap) {
          // 会话保持挂起，拉取验证码图片交由用户识别
          let b64: string = '';
          try {
            b64 = await CasApi.fetchCaptchaImage(session, jar);
          } catch (e) {
            CasApi.clearPending();
          }
          throw new CasCaptchaRequiredError('该账号需要图形验证码', b64);
        }
      }

      // ── STEP 3: AES 加密密码并 POST 登录（携带验证码）──
      const enc: string = await aesEncryptPassword(password, salt);
      const form: string = 'username=' + encodeURIComponent(account) +
        '&password=' + encodeURIComponent(enc) +
        '&captcha=' + encodeURIComponent(captcha) +
        '&rememberMe=' + (remember7d ? 'true' : 'false') +
        '&_eventId=submit&cllt=userNameLogin&dllt=generalLogin&lt=' + encodeURIComponent(lt) +
        '&execution=' + encodeURIComponent(execution);
      const p2: Hop = await CasApi.fetch(session, jar, CAS_LOGIN_URL, 'POST', {
        'Referer': CAS_LOGIN_URL,
        'Origin': `https://${authHost}`,
        'Content-Type': 'application/x-www-form-urlencoded'
      }, form);

      // 登录失败（密码错/账号锁）：CAS 返回 200 + 错误提示
      if (p2.status >= 200 && p2.status < 300) {
        const tip: string = CasApi.pick(p2.body, /id="showErrorTip"[^>]*>([^<]*)</) ||
          CasApi.pick(p2.body, /id="msg"[^>]*>([^<]*)</) ||
          CasApi.pick(p2.body, /class="auth_error[^"]*"[^>]*>([^<]*)</);
        // 验证码错误：刷新验证码并要求重新输入（会话保持挂起）。
        // 注意：登录失败页本身就含"验证码"表单文案，不能用页面级关键词误判，只认错误提示/专用元素。
        if (/验证码/.test(tip) || /id="captchaError"/.test(p2.body) || /验证码错误|验证码不正确|验证码有误/.test(p2.body)) {
          let b64: string = '';
          try {
            b64 = await CasApi.fetchCaptchaImage(session, jar);
          } catch (e) {
            CasApi.clearPending();
          }
          throw new CasCaptchaRequiredError('验证码错误，请重新输入', b64);
        }
        if (tip.length > 0 || /用户名|密码|账号|锁定|冻结/.test(p2.body)) {
          CasApi.clearPending();
          throw new Error(tip.length > 0 ? tip : '学号或密码错误');
        }
      }

      // ── STEP 4: 跟随 302 链，收集 CASTGC（TGT 授权票据，相当于 OAuth code）──
      await CasApi.follow(session, jar, p2, 12);
      const castgc: string = jar.cookieValue(authHost, '/authserver', 'CASTGC');
      if (castgc.length === 0) {
        CasApi.clearPending();
        throw new Error('统一认证未返回 CASTGC（登录可能失败）');
      }
      // 登录已成功：结束挂起的验证码会话（session 由 finally 关闭）
      CasApi.clearPending();

      LogStore.log('登录', 'SSO', '成功', '已获取 CASTGC，正在换取教务系统会话');

      // ── STEP 5: 携带 CASTGC + service 换取 ST（ticket 服务票据）──
      const ticket: string = await CasApi.exchangeTicket(session, jar, castgc);

      // ── STEP 6: 携带 ticket 访问教务 SSO 回调端点，换取 jwglxt 会话 ──
      await CasApi.openJwxtWithTicket(session, jar, ticket);

      // ── STEP 6.5: 兜底——若 SSO 回调后仍未建立 jwglxt 会话，直接访问教务系统主页，
      //    强制触发会话落地（南医大 CAS 回跳链较长，openJwxtWithTicket 的 follow 可能未走完）。
      let jwHost: string = Const.JW_HOST;
      let jwglxtSid: string = jar.cookieValue(jwHost, '/jwglxt', 'JSESSIONID');
      if (jwglxtSid.length === 0) {
        const home: Hop = await CasApi.fetch(session, jar, `${Const.JW_BASE_URL}/jwglxt/xtgl/index_initMenu.html`, 'GET', {
          'Referer': 'https://authserver.njmu.edu.cn/'
        });
        await CasApi.follow(session, jar, home, 12);
        jwglxtSid = jar.cookieValue(jwHost, '/jwglxt', 'JSESSIONID');
      }

      // 取 jwglxt 的 JSESSIONID + MOD_AUTH_CAS + route（按 /jwglxt 路径匹配）
      // 2026-10 抓包实测：jwpt.njmu.edu.cn 教务会话 = JSESSIONID(Path=/jwglxt) + MOD_AUTH_CAS + route
      const modAuthCas: string = jar.cookieValue(jwHost, '/', 'MOD_AUTH_CAS');
      const route: string = jar.cookieValue(jwHost, '/', 'route');
      if (jwglxtSid.length === 0) {
        const anySid: string = jar.cookieValue(jwHost, '/', 'JSESSIONID');
        if (anySid.length === 0) {
          throw new Error('教务系统会话建立失败（未拿到 jwglxt JSESSIONID）');
        }
        CasApi.persistAuthCookies(jar);
        return CasApi.buildCookie(anySid, modAuthCas, route, castgc);
      }
      CasApi.persistAuthCookies(jar);
      return CasApi.buildCookie(jwglxtSid, modAuthCas, route, castgc);
    } finally {
      // 验证码等待期保持会话挂起（pendingSession 仍指向本 session），其余情况一律关闭
      if (CasApi.pendingSession !== session) {
        try {
          session.close();
        } catch (e) {
          // ignore
        }
      }
    }
  }

  /** 组装教务会话 Cookie 串（JSESSIONID + MOD_AUTH_CAS + route） */
  private static buildCookie(sid: string, modAuthCas: string, route: string, castgc: string): CasLoginResult {
    const parts: string[] = ['JSESSIONID=' + sid];
    if (modAuthCas.length > 0) {
      parts.push('MOD_AUTH_CAS=' + modAuthCas);
    }
    if (route.length > 0) {
      parts.push('route=' + route);
    }
    return { cookie: parts.join('; '), castgc };
  }

  /**
   * 保存 authserver 域全部 Cookie（尤其是 MULTIFACTOR_BROWSER_FINGERPRINT 可信设备指纹）。
   * 首次登录必然触发 MFA，登录成功后服务端下发该指纹（400 天），
   * 之后换取任何子系统 ST 时都必须回放，否则会被判为不可信设备、退回登录页而不发 ticket。
   */
  private static persistAuthCookies(jar: CookieJar): void {
    try {
      const all: string = jar.dumpHost(Const.AUTH_HOST);
      if (all.length === 0) {
        return;
      }
      DataStore.put(DataStore.KEY_CAS_AUTH_COOKIES, all);
      const hasFp: boolean = all.indexOf('MULTIFACTOR_BROWSER_FINGERPRINT') >= 0;
      DataStore.put(DataStore.KEY_CAS_FP_SEEN, hasFp ? '1' : '0');
      // CASTGC 寿命记账：记录服务端下发的真实过期时刻，供 CastgcKeeper 判「该不该续期」。
      // 会话级 Cookie（expiresAt=0）说明 rememberMe 没生效，此时不写 TTL，
      // 由 CasApi.tgcTtlDays() 退回默认 14 天 —— 宁可按短的算，也不要漏续期。
      const exp: number = jar.cookieExpireAt(Const.AUTH_HOST, 'CASTGC');
      if (exp > Date.now()) {
        const days: number = Math.max(1, Math.round((exp - Date.now()) / 86400000));
        DataStore.put(DataStore.KEY_CAS_TGC_TTL, `${days}`);
        DataStore.put(DataStore.KEY_CAS_TGC_AT, `${Date.now()}`);
      }
      LogStore.log('登录', '统一认证', '保存设备凭据',
        `Cookie=${all.split(';').length}项 设备指纹=${hasFp ? '有' : '无'}` +
          (exp > Date.now() ? ` 票根${Math.round((exp - Date.now()) / 86400000)}天` : ''));
    } catch (e) {
      // ignore
    }
  }

  /**
   * 已保存的凭据里是否有设备受信指纹（MULTIFACTOR_BROWSER_FINGERPRINT）。
   *
   * 这个布尔值决定了「密码直登能不能免 MFA」：有指纹 → 直接发票；
   * 没指纹 → 服务端判新设备，302 回 `reAuthLoginView.do?isMultifactor=true`，
   * 拿到的是半张不可换票的 TGT。实测矩阵见 docs/持久自动登录-实测结论.md §1。
   */
  static hasFingerprint(): boolean {
    try {
      return DataStore.get(DataStore.KEY_CAS_AUTH_COOKIES).indexOf('MULTIFACTOR_BROWSER_FINGERPRINT') >= 0;
    } catch (e) {
      return false;
    }
  }

  /** CASTGC 有效天数：优先用服务端实测下发值，缺省 14（2026-11-25 实测 14.00 天） */
  static tgcTtlDays(): number {
    const raw: string = DataStore.get(DataStore.KEY_CAS_TGC_TTL);
    const n: number = Number.parseInt(raw, 10);
    if (isNaN(n) || n <= 0 || n > 400) {
      return 14;
    }
    return n;
  }

  /** 记录 CASTGC 的写入时刻（网页版登录路径拿不到 jar，只能由调用方回填） */
  static markTgcWritten(): void {
    DataStore.put(DataStore.KEY_CAS_TGC_AT, `${Date.now()}`);
  }

  /**
   * 补写 CASTGC 记账（**升级兼容**，见下）。
   *
   * 为什么需要它：`KEY_CAS_TGC_AT` 是 2026-11-25 才新增的 key。从旧版本升级上来的设备
   * 有 CASTGC、但没有记账 → `tgcDaysLeft()` 返回 -1（未知）→ `CastgcKeeper.shouldRenew()`
   * 判定「不猜」→ **永远不续期**。真机日志（平板 2.10.42）实证：整轮冷启动
   * 一条 `续期` 日志都没有，而票其实正在老去。
   *
   * 修法：不猜它的真实写入时刻（猜了会把窗口算长），而是把**当前时刻**当成起点。
   * 这样最坏情况是「补记之后 14 天内会续一次」，比「永远不续」好得多；
   * 且下一次真正登录时 `persistAuthCookies` 会用服务端 Expires 覆盖成精确值。
   *
   * ⚠⚠ **没有票时也要记账，不能提前 return。** 这是 2026-11-25 第二轮真机日志
   * （`票=无 剩余=未知 指纹=有 该续期=否`）暴露的死结：
   *   「没票 → 不记账」＋「没记账 → 未知 → 不续期」＋「不续期 → 永远没票」
   * 三个判断各自都"合理"，串起来就是**这条链路永不启动**。
   * 无票时记账的含义是「现在这张票（不存在）已过期，下次有机会就重建」，
   * 于是 `tgcDaysLeft()` 会返回一个负数 → `shouldRenew()` 判「必须续」→
   * `renew()` 在指纹+账密齐备时重建一张新票。这才是自愈的关键一环。
   *
   * @returns true = 本次确实补写了（调用方可据此记一条日志）
   */
  static backfillTgcBookkeeping(): boolean {
    const at: number = Number.parseInt(DataStore.get(DataStore.KEY_CAS_TGC_AT), 10);
    if (!isNaN(at) && at > 0) {
      return false;
    }
    // 有票 vs 无票，补记时刻要相反取，否则两种场景各错一半：
    //   · 有票（老版本升级上来）：票可能是 1 天前写的，也可能是 13 天前写的。
    //     按「现在」起算 = 最保守地延长窗口，最坏是多用 13 天再续（那时票早自然过期，
    //     但密码+指纹能重建，且这期间不会白刷登录）→ 用 now。
    //   · 无票：这张票「现在就是过期状态」，必须立刻进入可续期状态，
    //     否则死结不动 → 用一个已经过期的时刻。
    //
    // ⚠⚠⚠ 无票时**必须减 `ttl + 2` 天，不能减 `ttl + 1` 天**：
    //   减 ttl+1 会让 `tgcDaysLeft()` 正好等于 `-1.0`，而 `-1` 是
    //   `UNKNOWN_LEFT_DAYS`（「不知道票什么时候写的」）的哨兵值 →
    //   `shouldRenew()` 走「未知，不猜」分支返回 false → **死结原样复现**。
    //   等价模型 `tools/oneoff/verify_should_renew.py` 专门断言了这一点。
    const hasTgc: boolean = DataStore.get(DataStore.KEY_CAS_TGC).length > 0;
    const back: number = (CasApi.tgcTtlDays() + 2) * 86400000;
    const base: number = hasTgc ? Date.now() : Date.now() - back;
    DataStore.put(DataStore.KEY_CAS_TGC_AT, `${base}`);
    return true;
  }

  /**
   * CASTGC 剩余天数。
   *
   * @returns >0 剩余天数；<0 已过期；-1 **仅表示「未知」**（没有记账时刻）
   *
   * ⚠ 返回值有三种语义，调用方别只用 `>= 0` 判有效：
   *   `-1` = 不知道什么时候写的（老版本升级上来 / 刚清过账），**不能当成过期**，
   *          也不能当成有效 —— `CastgcKeeper.shouldRenew` 对它是「不猜，等下次登录回填」；
   *   其它负数 = 确实过期了，**必须续期**（此时本地票已经不能换 ST，
   *          不续的话用户只能手动重登）。
   */
  static tgcDaysLeft(): number {
    const at: number = Number.parseInt(DataStore.get(DataStore.KEY_CAS_TGC_AT), 10);
    if (isNaN(at) || at <= 0) {
      return -1;
    }
    const ttl: number = CasApi.tgcTtlDays();
    const exp: number = at + ttl * 86400000;
    return (exp - Date.now()) / 86400000;
  }

  /** 回放已保存的 authserver 域 Cookie（含设备指纹）；CASTGC 由调用方用最新值覆盖 */
  private static restoreAuthCookies(jar: CookieJar): void {
    try {
      const raw: string = DataStore.get(DataStore.KEY_CAS_AUTH_COOKIES);
      if (raw.length === 0) {
        return;
      }
      jar.importHeader(Const.AUTH_HOST, raw, '/authserver');
    } catch (e) {
      // ignore
    }
  }

  /**
   * 携带 CASTGC + service 访问 authserver，换取 ST（ticket）。
   * CAS 协议：已登录状态下请求 login?service=xxx 会 302 回跳 service 并附带 ticket=ST-xxxx。
   * 从回跳的 Location 中解析出 ticket 返回。
   */
  private static async exchangeTicket(session: rcp.Session, jar: CookieJar, castgc: string,
    targetService: string = Const.JW_SSO_BRIDGE_URL): Promise<string> {
    const url: string = `${CAS_LOGIN_URL}?service=${encodeURIComponent(targetService)}`;
    // 回放可信设备凭据（含 MULTIFACTOR_BROWSER_FINGERPRINT），避免换票被判为新设备触发 MFA
    CasApi.restoreAuthCookies(jar);
    // 确保请求携带 CASTGC Cookie（jar 已在登录链中收集，这里兜底再注入）
    jar.putCookie(Const.AUTH_HOST, 'CASTGC', castgc, '/authserver');
    const resp: Hop = await CasApi.fetch(session, jar, url, 'GET');
    // 未登录会返回 200 登录页；已登录（有 CASTGC）会 302 回跳 service
    if (resp.status >= 300 && resp.status < 400) {
      const loc: string | string[] | undefined = resp.headers['location'] as (string | string[] | undefined);
      const target: string = Array.isArray(loc) ? loc[0] : String(loc ?? '');
      const t: string = CasApi.pickTicket(target);
      if (t.length > 0) {
        return t;
      }
    }
    // 兜底：从响应体里找 ticket（部分 CAS 用 meta refresh 或 JS 跳转）
    const fromBody: string = CasApi.pickTicket(resp.body);
    if (fromBody.length > 0) {
      return fromBody;
    }
    // 仍无 ticket：跟随跳转链，途中捕获 ticket；只要最终拿到 jwglxt 会话即视为成功
    let caughtTicket: string = '';
    await CasApi.follow(session, jar, resp, 16, (t: string) => {
      if (caughtTicket.length === 0) {
        caughtTicket = t;
      }
    });
    if (caughtTicket.length > 0) {
      return caughtTicket;
    }
    // 跟随链走完仍无 ticket，但若已建立 jwglxt 会话（JSESSIONID 落入 jar），也视为成功
    const sid: string = jar.cookieValue(Const.JW_HOST, '/jwglxt', 'JSESSIONID');
    if (sid.length > 0) {
      return '___DIRECT_SESSION___';
    }
    // 区分两种失败：返回登录页 = TGT 没被接受（必须重新登录）；其它 = 链路问题
    const loginPage: boolean = /pwdEncryptSalt|统一身份认证平台|name="execution"/.test(resp.body);
    // ⚠ 必须把 Location 打出来：只记「302 + 空 body」等于什么都没说。
    //   302 的三种可能要靠它区分：
    //     带 ticket=ST-…  → 正常，但 pickTicket 没认出来（正则要改）
    //     reAuthLoginView.do?isMultifactor=true → 被判新设备要 MFA（缺指纹，实测报告 §2）
    //     回登录页 → TGT 根本没被接受
    const rawLoc: string | string[] | undefined =
      resp.headers['location'] as (string | string[] | undefined);
    const locStr: string = Array.isArray(rawLoc) ? rawLoc.join(' | ') : String(rawLoc ?? '(无)');
    LogStore.log('统一认证', 'SSO', '换票失败',
      `状态=${resp.status} Location=${locStr.substring(0, 180)} 登录页=${loginPage} ` +
        `片段=${CasApi.snippet(resp.body)}`);
    // ⚠⚠ 判 MFA：`reAuthLoginView.do?isMultifactor=true` 是**判新设备**，不是普通链路故障。
    //   真机实测（2026-11-25 平板）拿到的就是它：
    //     Location=.../reAuthLoginView.do?isMultifactor=true&service=.../sso/jzlogin
    //   根因是本地没有 `MULTIFACTOR_BROWSER_FINGERPRINT`（实测报告 §2）。
    //   必须抛专用错误而不是普通 Error：普通 Error 会让上层不停重试密码登录
    //   （每次都被弹 MFA = 白刷登录额度、还可能触发风控），而正确处置是**让人去过一次网页登录**。
    const needMfa: boolean = /isMultifactor=true/i.test(locStr);
    if (needMfa) {
      throw new CasReauthRequiredError(
        '设备未被统一认证信任（缺少受信设备指纹），需要在网页登录里过一次验证');
    }
    throw new Error(loginPage
      ? '统一认证未接受登录态（换票返回登录页）'
      : '统一认证换取 ST 失败（未返回 ticket）');
  }

  /** 携带 ticket 访问教务 SSO 回调端点，建立 jwglxt 会话 */
  private static async openJwxtWithTicket(session: rcp.Session, jar: CookieJar, ticket: string): Promise<void> {
    const base: string = Const.JW_SSO_BRIDGE_URL;
    const sep: string = base.indexOf('?') >= 0 ? '&' : '?';
    const url: string = ticket === '___DIRECT_SESSION___' ? base : `${base}${sep}ticket=${encodeURIComponent(ticket)}`;
    const p3: Hop = await CasApi.fetch(session, jar, url, 'GET', {
      'Referer': 'https://authserver.njmu.edu.cn/'
    });
    await CasApi.follow(session, jar, p3, 20);
  }

  /**
   * 统一的 rcp 会话工厂（**带超时**）。
   *
   * 为什么不能各写各的 `rcp.createSession`：rcp 的 `Timeout` 默认值 connectMs / transferMs
   * 都是 **60000ms**，不显式设置就等于"单次请求最长挂两分钟"。CAS 登录是一条多跳链路
   * （登录页 → 公钥 → 提交 → 302 → 桥接 → 跟跳），任一跳挂住都会把整条链路拖死，
   * 而外层（SessionWarmup 的 10s / 13s 预算）只能整体放弃 —— 表现就是"偶尔整个会话恢复
   * 卡住不动，要杀进程重进"。
   *
   * 这里给 5s/7s：教务认证的每跳都是几十毫秒级，弱网下也够用；超时后快速失败，
   * 让外层按顺序落到下一档（CASTGC → 账号密码）而不是干等。
   */
  private static newSession(): rcp.Session {
    // ⚠ 开源鸿蒙版：必须先落成显式类型的常量，ArkTS 不接受 `{...} as 接口` 这种无类型字面量
    const transfer: rcp.TransferConfiguration = {
      autoRedirect: false,
      timeout: { connectMs: 5000, transferMs: 7000 }
    };
    const cfg: rcp.SessionConfiguration = {
      requestConfiguration: { transfer: transfer }
    };
    return rcp.createSession(cfg);
  }

  /** 冷启动自动重登：仅用持久化的 CASTGC 重新换取 jwxt 会话（不重新输入密码）。
   *  走统一认证 SSO：CASTGC → ST(ticket) → /sso/jzlogin → jwglxt 会话。 */
  static silentRelogin(castgc: string): Promise<string> {
    // 单飞：`tryAutoRecoverSession` 与「回前台补恢复」可能几乎同时触发，
    // 两条链路拿同一张 CASTGC 并发去换 ST —— 统一认证会判成票据并发使用，
    // 直接把人往风控名单上推（本应用已经被风控过，这里必须挡住）。
    if (CasApi.silentInflight !== null) {
      return CasApi.silentInflight;
    }
    const task: Promise<string> = CasApi.silentReloginInner(castgc).then((v: string) => {
      CasApi.silentInflight = null;
      return v;
    }).catch((e: Object) => {
      CasApi.silentInflight = null;
      throw e as Error;
    });
    CasApi.silentInflight = task;
    return task;
  }

  /** CASTGC 静默桥接的进程内互斥（见 silentRelogin） */
  private static silentInflight: Promise<string> | null = null;

  private static async silentReloginInner(castgc: string): Promise<string> {
    const session: rcp.Session = CasApi.newSession();
    const jar: CookieJar = new CookieJar();
    jar.putCookie(Const.AUTH_HOST, 'CASTGC', castgc, '/authserver');
    try {
      // 用 CASTGC 换 ST，再拿 ST 打开教务系统
      const ticket: string = await CasApi.exchangeTicket(session, jar, castgc);
      await CasApi.openJwxtWithTicket(session, jar, ticket);
      // 关键：必须带上本次桥接产生的 route（负载均衡粘滞 cookie），
      // 与登录成功时 nativeCasLogin 返回的 cookie 格式保持一致；
      // 否则无 route 时请求被路由到其它后端节点，JSESSIONID 不被识别，取数全部失败。
      const jwHost: string = Const.JW_HOST;
      const route: string = jar.cookieValue(jwHost, '/', 'route');
      const modAuthCas: string = jar.cookieValue(jwHost, '/', 'MOD_AUTH_CAS');
      const jwglxtSid: string = jar.cookieValue(jwHost, '/jwglxt', 'JSESSIONID');
      if (jwglxtSid.length === 0) {
        const anySid: string = jar.cookieValue(jwHost, '/', 'JSESSIONID');
        if (anySid.length === 0) {
          throw new Error('CASTGC 自动重登失败');
        }
        return CasApi.buildCookieString(anySid, modAuthCas, route);
      }
      return CasApi.buildCookieString(jwglxtSid, modAuthCas, route);
    } finally {
      try {
        session.close();
      } catch (e) {
        // ignore
      }
    }
  }

  /**
   * 用 CASTGC 换取任意 CAS service 的 ST 服务票据（供云课堂等其它子系统复用）。
   * 已登录（有 CASTGC）时请求 login?service=xxx 会 302 回跳 service 并附带 ticket=ST-xxxx。
   * @param castgc CAS 授权票据（TGT）
   * @param serviceUrl 目标 service 的 URL（未编码，方法内编码）
   * @returns ST 服务票据（如 ST-xxxx）；失败抛异常
   */
  static async exchangeStForService(castgc: string, serviceUrl: string): Promise<string> {
    const session: rcp.Session = CasApi.newSession();
    const jar: CookieJar = new CookieJar();
    // ★ 回放可信设备凭据（含 MULTIFACTOR_BROWSER_FINGERPRINT + 已保存的其他 authserver Cookie），
    //   否则服务端判定为新设备 → 触发 MFA → 退回登录页而不下发 ticket
    CasApi.restoreAuthCookies(jar);
    jar.putCookie(Const.AUTH_HOST, 'CASTGC', castgc, '/authserver');
    try {
      const url: string = `${CAS_LOGIN_URL}?service=${encodeURIComponent(serviceUrl)}`;
      const resp: Hop = await CasApi.fetch(session, jar, url, 'GET');
      if (resp.status >= 300 && resp.status < 400) {
        const loc: string | string[] | undefined = resp.headers['location'] as (string | string[] | undefined);
        const target: string = Array.isArray(loc) ? loc[0] : String(loc ?? '');
        const t: string = CasApi.pickTicket(target);
        if (t.length > 0) {
          return t;
        }
      }
      const fromBody: string = CasApi.pickTicket(resp.body);
      if (fromBody.length > 0) {
        return fromBody;
      }
      let caught: string = '';
      await CasApi.follow(session, jar, resp, 16, (t: string) => {
        if (caught.length === 0) {
          caught = t;
        }
      });
      if (caught.length > 0) {
        return caught;
      }
      throw new Error('统一认证换取 ST 失败（未返回 ticket）');
    } finally {
      try {
        session.close();
      } catch (e) {
        // ignore
      }
    }
  }

  /** 丢掉本地 CASTGC（被服务端判定失效时调用，下次会自动用保存的账号密码补建） */
  static clearCastgc(): void {
    DataStore.put(DataStore.KEY_CAS_TGC, '');
    DataStore.put(DataStore.KEY_CAS_TGC_AT, '');
  }

  /**
   * **续期**：用保存的账号密码 + 设备受信指纹刷一张新 CASTGC（14 天窗口滚动）。
   *
   * 与 `ensureCastgc` 的区别：
   *   · `ensureCastgc` = 「本地没有票」时的补建，有票就直接返回；
   *   · 本方法 = 「票快到期」时的刷新，**不看现有票**，直接重新登录。
   *
   * 为什么必须重新登录：实测（2026-11-25）换 ST 不顺延 CASTGC 的 Expires，
   * 拿旧票换一百次也还是那 14 天。所以续期 = 一次完整的密码登录。
   *
   * 调用方必须已在 `AuthLock` 内、且必须已确认 `hasFingerprint()` 为真 ——
   * 否则服务端判新设备、发半张不可换票的 TGT，白刷一次登录额度。
   *
   * @returns true = 真的拿到了新票并已落盘
   */
  static async renewCastgc(account: string, password: string): Promise<boolean> {
    const session: rcp.Session = CasApi.newSession();
    const jar: CookieJar = new CookieJar();
    // 回放指纹与其它 authserver Cookie：这是「免 MFA」的唯一开关
    CasApi.restoreAuthCookies(jar);
    try {
      // 不带 service：续期只为拿票，不需要桥接任何子系统
      const castgc: string = await CasApi.casLoginInSession(session, jar, account, password, '');
      if (castgc.length === 0) {
        return false;
      }
      const prev: string = DataStore.get(DataStore.KEY_CAS_TGC);
      DataStore.put(DataStore.KEY_CAS_TGC, castgc);
      CasApi.markTgcWritten();
      // 持久化本次会话里新下发的全部 authserver Cookie（指纹可能同时被刷新）
      CasApi.persistAuthCookies(jar);
      // 票变了 ⇒ 旧教务会话作废。不主动清 KEY_SESSION_COOKIE：让下一次请求
      // 撞到 302 再由 SessionWarmup 重建，比在这里猜"旧会话还能不能用"更省事
      LogStore.log('登录', '统一认证', '续期成功',
        `新票${castgc.length}字符 有效${CasApi.tgcTtlDays()}天${prev === castgc ? '（与旧票相同）' : ''}`);
      return true;
    } finally {
      try {
        session.close();
      } catch (e) {
        // ignore
      }
    }
  }

  /**
   * 保证本地有可用的 CASTGC —— 图书馆 / 云课堂等 CAS 子系统都依赖它。
   *
   * 为什么必须有这一步：教务系统支持「账号密码 RSA 直登」，那条链路**完全不经过统一认证**，
   * 走它的用户 `KEY_CAS_TGC` 一直是空的。于是图书馆在发出第一个请求之前就直接失败了
   * （日志里连一条网络记录都没有，正是这个原因）。
   *
   * 这里用**已保存的账号密码**补跑一次统一认证登录，只取 CASTGC（不桥接教务会话，
   * 不动现有 JSESSIONID），rememberMe=true 让 TGT 活够 7 天，之后图书馆即可无感进入。
   *
   * @returns CASTGC
   * @throws CasReauthRequiredError 没有可用凭据或需要验证码（必须由用户手动重新登录）
   */
  static async ensureCastgc(serviceUrl: string = ''): Promise<string> {
    const saved: string = DataStore.get(DataStore.KEY_CAS_TGC);
    if (saved.length > 0) {
      return saved;
    }
    // 密码在系统密钥库（只有 Promise API），先汇合再同步读，否则会误判「没有凭据」
    await SecureCred.ready();
    const account: string = SecureCred.accountSync();
    const password: string = SecureCred.pwdSync();
    if (account.length === 0 || password.length === 0) {
      throw new CasReauthRequiredError('图书馆需要统一认证登录态：本地没有保存账号密码，请重新登录一次');
    }
    const session: rcp.Session = CasApi.newSession();
    const jar: CookieJar = new CookieJar();
    // 回放可信设备指纹，否则会被判为新设备而触发 MFA
    CasApi.restoreAuthCookies(jar);
    try {
      const castgc: string = await CasApi.casLoginInSession(session, jar, account, password, serviceUrl);
      DataStore.put(DataStore.KEY_CAS_TGC, castgc);
      CasApi.persistAuthCookies(jar);
      LogStore.log('统一认证', 'SSO', '补建登录态',
        '已用保存的账号密码获取 CASTGC（教务直登用户首次进子系统）');
      return castgc;
    } finally {
      try {
        session.close();
      } catch (e) {
        // ignore
      }
    }
  }

  /**
   * 在一个已有会话里跑完统一认证登录（取页 → 验证码判定 → AES 加密提交 → 收 CASTGC）。
   * 抽成独立方法是为了让「补建 CASTGC」和「登录后立刻换票落地」共用同一份实现。
   *
   * @returns CASTGC
   * @throws CasReauthRequiredError 需要验证码 / 密码错误 / 未返回 CASTGC
   */
  private static async casLoginInSession(session: rcp.Session, jar: CookieJar,
    account: string, password: string, serviceUrl: string = ''): Promise<string> {
    const authHost: string = Const.AUTH_HOST;
    // 1) 取登录页。
    //    · 带 service 参数：浏览器（以及抓包记录）访问的就是 `login?service=...`，
    //      不带参数时部分部署会先 302 到另一种入口页，直接解析裸 URL 会拿不到表单；
    //    · 302 必须跟到底：autoRedirect 已关，第一跳很可能只是跳转页（body 为空）。
    const loginUrl: string = serviceUrl.length > 0
      ? `${CAS_LOGIN_URL}?service=${encodeURIComponent(serviceUrl)}`
      : CAS_LOGIN_URL;
    const rawPage: Hop = await CasApi.fetch(session, jar, loginUrl, 'GET');
    const p1: Hop = (rawPage.status >= 300 && rawPage.status < 400)
      ? await CasApi.follow(session, jar, rawPage, 6)
      : rawPage;
    const salt: string = CasApi.pick(p1.body, /name="pwdEncryptSalt"\s+value="([^"]*)"/) ||
      CasApi.pick(p1.body, /id="pwdEncryptSalt"\s+value="([^"]*)"/);
    const execution: string = CasApi.pick(p1.body, /name="execution"\s+value="([^"]*)"/);
    const lt: string = CasApi.pick(p1.body, /name="lt"\s+value="([^"]*)"/);
    if (salt.length === 0 || execution.length === 0) {
      LogStore.log('统一认证', 'SSO', '登录页异常',
        `首跳=${rawPage.status} 落地=${p1.status} url=${p1.url} 片段=${CasApi.snippet(p1.body)}`);
      throw new CasReauthRequiredError('统一认证登录页异常（未取到表单），请重新登录一次后再试');
    }
    // 2) 验证码判定：要验证码就没法静默（不替用户猜字符），直接让用户手动登录
    const capUrl: string =
      `https://${authHost}/authserver/checkNeedCaptcha.htl?username=${encodeURIComponent(account)}&_=${new Date().getTime()}`;
    const cap: Hop = await CasApi.fetch(session, jar, capUrl, 'GET', {
      'Referer': CAS_LOGIN_URL,
      'X-Requested-With': 'XMLHttpRequest',
      'Accept': 'application/json'
    });
    if (/"isNeed"\s*:\s*true/.test(cap.body) || /id="captchaId"/.test(cap.body)) {
      throw new CasReauthRequiredError('统一认证要求输入验证码，请重新登录一次后再进图书馆');
    }
    // 3) AES 加密密码并提交；rememberMe=true 换取 7 天有效的 TGT
    const enc: string = await aesEncryptPassword(password, salt);
    const form: string = 'username=' + encodeURIComponent(account) +
      '&password=' + encodeURIComponent(enc) +
      '&captcha=&rememberMe=true' +
      '&_eventId=submit&cllt=userNameLogin&dllt=generalLogin&lt=' + encodeURIComponent(lt) +
      '&execution=' + encodeURIComponent(execution);
    const p2: Hop = await CasApi.fetch(session, jar, CAS_LOGIN_URL, 'POST', {
      'Referer': CAS_LOGIN_URL,
      'Origin': `https://${authHost}`,
      'Content-Type': 'application/x-www-form-urlencoded'
    }, form);
    if (p2.status >= 200 && p2.status < 300) {
      const tip: string = CasApi.pick(p2.body, /id="showErrorTip"[^>]*>([^<]*)</) ||
        CasApi.pick(p2.body, /id="msg"[^>]*>([^<]*)</);
      if (tip.length > 0) {
        throw new CasReauthRequiredError(`统一认证登录失败：${tip}`);
      }
      if (/验证码/.test(p2.body)) {
        throw new CasReauthRequiredError('统一认证要求输入验证码，请重新登录一次后再进图书馆');
      }
    }
    // 4) 收 CASTGC
    await CasApi.follow(session, jar, p2, 12);
    const castgc: string = jar.cookieValue(authHost, '/authserver', 'CASTGC');
    if (castgc.length === 0) {
      // 落到二次验证 / 首次设备确认等页面时不会下发 CASTGC
      LogStore.log('统一认证', 'SSO', '登录未下发票据',
        `POST 状态=${p2.status} 页面片段=${CasApi.snippet(p2.body)}`);
      throw new CasReauthRequiredError('统一认证未返回 CASTGC，请重新登录一次');
    }
    return castgc;
  }

  /**
   * 用已保存的 CASTGC 打开任意 CAS 子系统，返回**目标域**的 Cookie 串（供该子系统的
   * 纯 API 直连复用，例如图书馆 meta.njmu.edu.cn）。
   *
   * 两条策略，先 A 后 B：
   *  A. **服务端驱动**：GET 入口 → 302 authserver → CASTGC 命中 → 302 回入口带 ticket → 落地。
   *     云课堂实测过「非浏览器直连换 ST 常不返回 ticket」，这条更"像浏览器"，成功率高。
   *  B. **主动换票**：CASTGC → ST(service) → 直接 GET service?ticket=ST-xxx 落地。
   *     A 失败时用它兜底：不依赖中间跳转的 Set-Cookie 是否被拿到（rcp 若自行跟随跳转，
   *     中转响应的 Set-Cookie 会丢，A 就会"链路走完但没 Cookie"）。
   *
   * 失败时把整条跳转链写进日志（「统一认证 / SSO / 子系统会话失败」），便于定位。
   *
   * @param entryUrl   子系统入口（未登录会被 302 到统一认证）
   * @param host       目标域主机名（取该域 Cookie 用，如 meta.njmu.edu.cn）
   * @param serviceUrl 该子系统的 CAS service 地址（策略 B 用；不知道就留空，只走 A）
   * @returns 可直接放进 `Cookie` 请求头的串
   */
  static async openSubsystem(entryUrl: string, host: string, serviceUrl: string = ''): Promise<string> {
    const castgc: string = DataStore.get(DataStore.KEY_CAS_TGC);
    if (castgc.length === 0) {
      // 必须留痕：这一类失败一个网络请求都没发，日志里查不到任何线索（曾因此排查了两轮）
      LogStore.log('统一认证', 'SSO', '缺少登录态',
        `${host} 本地无 CASTGC（多为教务账号密码直登，从未走过统一认证）`);
      throw new CasReauthRequiredError('统一认证登录态不可用，请重新登录后再试');
    }
    const session: rcp.Session = CasApi.newSession();
    const jar: CookieJar = new CookieJar();
    // 回放设备指纹等 authserver Cookie，否则换票会被判新设备触发 MFA
    CasApi.restoreAuthCookies(jar);
    jar.putCookie(Const.AUTH_HOST, 'CASTGC', castgc, '/authserver');
    // CASTGC 被服务端拒绝（落地就是登录页）：此状态重试无意义，直接判定需要重新登录
    let dead: boolean = false;
    // 跳转链（失败时写日志）：最前面几跳足以判断是"没换到票"还是"落地了但没下发 Cookie"
    const chain: string[] = [];
    const record = (u: string, s: number): void => {
      if (chain.length < 24) {
        chain.push(`${s} ${u}`);
      }
    };
    try {
      // ── 策略 B（优先）：CASTGC → ST → 直接落地 service?ticket= ──
      // 为什么提到最前：meta 的 /space/* 是 SPA 外壳，**未登录也直接返回 200**
      // （2026-10-29 实测日志：A1/A2 入口都是 200，既不是 302 也没有 Set-Cookie），
      // 所以「等服务端 302 到统一认证」这条路对它根本不成立。
      if (serviceUrl.length > 0) {
        try {
          const ticket: string = await CasApi.exchangeTicket(session, jar, castgc, serviceUrl);
          const sep: string = serviceUrl.indexOf('?') >= 0 ? '&' : '?';
          const landing: Hop = await CasApi.fetch(session, jar,
            `${serviceUrl}${sep}ticket=${encodeURIComponent(ticket)}`, 'GET', {
              'Referer': `${Const.AUTH_HOME_URL}`
            });
          chain.push(`B 落地 ${landing.status}`);
          await CasApi.follow(session, jar, landing, 16, undefined, record);
          const ck: string = jar.dumpHost(host);
          if (ck.length > 0) {
            LogStore.log('统一认证', 'SSO', '子系统会话', `${host} Cookie=${ck.split(';').length}项 策略B`);
            return ck;
          }
          chain.push(`B 落地未下发 Cookie（${CasApi.snippet(landing.body)}）`);
        } catch (e) {
          const msg: string = (e as Error).message ?? '';
          chain.push(`B 失败 ${msg}`);
          if (msg.indexOf('未接受登录态') >= 0) {
            dead = true;
          }
        }
      }
      // ── 策略 A：服务端驱动（仅在不知道 service、或 B 因网络原因失败时兜底）──
      if (!dead) {
        for (let pass: number = 0; pass < 2; pass++) {
          const first: Hop = await CasApi.fetch(session, jar, entryUrl, 'GET', {
            'Referer': `${Const.AUTH_HOME_URL}`
          });
          chain.push(`A${pass + 1} 入口 ${first.status}`);
          if (first.status === 200 && first.body.indexOf('统一身份认证平台') >= 0) {
            dead = true;
            break;
          }
          await CasApi.follow(session, jar, first, 16, undefined, record);
          const ck: string = jar.dumpHost(host);
          if (ck.length > 0) {
            LogStore.log('统一认证', 'SSO', '子系统会话', `${host} Cookie=${ck.split(';').length}项 策略A`);
            return ck;
          }
        }
      }
      LogStore.log('统一认证', 'SSO', '子系统会话失败',
        `${host} dead=${dead} 链=${chain.join(' | ')}`);
      if (dead) {
        // 服务端明确拒绝了这个 TGT：清掉它，下次会走 ensureCastgc 用保存的密码重新补建
        CasApi.clearCastgc();
        throw new CasReauthRequiredError('统一认证登录态已失效，请重新登录后再试');
      }
      // 链路问题（非票据被拒）：多为偶发，交给界面重试即可，不必让用户重新登录
      throw new Error('子系统会话建立失败（未下发 Cookie）');
    } finally {
      try {
        session.close();
      } catch (e) {
        // ignore
      }
    }
  }

  /**
   * 打开子系统的高层入口（图书馆等外部系统一律走这里）。
   *
   * 第一步：用现有登录态走 openSubsystem（换票 → 落地），最省事；
   * 第二步：不行就用保存的账号密码**重开一个完整会话**，把「登录 → 换票 → 落地」
   *   放在同一个会话里跑完 —— 这与「浏览器新开窗口登录一次」完全一致。
   *   图书馆这类 SPA 子系统只有这条路能稳定拿到 Cookie（它的入口页未登录也返回 200）。
   */
  static async openSubsystemAuto(entryUrl: string, host: string, serviceUrl: string): Promise<string> {
    let firstErr: string = '';
    try {
      await CasApi.ensureCastgc(serviceUrl);
      return await CasApi.openSubsystem(entryUrl, host, serviceUrl);
    } catch (e) {
      firstErr = (e as Error).message ?? '';
      LogStore.log('统一认证', 'SSO', '首轮未成功',
        `${host} ${firstErr} → 改用保存的账号密码重开一次会话`);
    }
    await SecureCred.ready();
    const account: string = SecureCred.accountSync();
    const password: string = SecureCred.pwdSync();
    if (account.length === 0 || password.length === 0) {
      throw new CasReauthRequiredError('图书馆需要统一认证登录态：本地没有保存账号密码，请重新登录一次');
    }
    if (serviceUrl.length === 0) {
      throw new CasReauthRequiredError(firstErr.length > 0 ? firstErr : '统一认证登录态不可用，请重新登录后再试');
    }
    // 旧 TGT 已被证明不管用，先丢掉，避免下次又拿着它空转
    CasApi.clearCastgc();
    const session: rcp.Session = CasApi.newSession();
    const jar: CookieJar = new CookieJar();
    CasApi.restoreAuthCookies(jar);
    const chain: string[] = [];
    const record = (u: string, s: number): void => {
      if (chain.length < 24) {
        chain.push(`${s} ${u}`);
      }
    };
    try {
      const castgc: string = await CasApi.casLoginInSession(session, jar, account, password, serviceUrl);
      DataStore.put(DataStore.KEY_CAS_TGC, castgc);
      CasApi.persistAuthCookies(jar);
      const ticket: string = await CasApi.exchangeTicket(session, jar, castgc, serviceUrl);
      const sep: string = serviceUrl.indexOf('?') >= 0 ? '&' : '?';
      const landing: Hop = await CasApi.fetch(session, jar,
        `${serviceUrl}${sep}ticket=${encodeURIComponent(ticket)}`, 'GET', {
          'Referer': `${Const.AUTH_HOME_URL}`
        });
      chain.push(`落地 ${landing.status}`);
      await CasApi.follow(session, jar, landing, 16, undefined, record);
      const ck: string = jar.dumpHost(host);
      if (ck.length === 0) {
        LogStore.log('统一认证', 'SSO', '落地未下发会话',
          `${host} 链=${chain.join(' | ')}`);
        throw new Error('子系统未下发会话 Cookie（登录后落地）');
      }
      LogStore.log('统一认证', 'SSO', '重新登录并落地',
        `${host} Cookie=${ck.split(';').length}项`);
      return ck;
    } finally {
      try {
        session.close();
      } catch (e) {
        // ignore
      }
    }
  }

  /** 组装教务会话 Cookie 串（无 castgc 版本，供 silentRelogin 返回 string） */
  private static buildCookieString(sid: string, modAuthCas: string, route: string): string {
    const parts: string[] = ['JSESSIONID=' + sid];
    if (modAuthCas.length > 0) {
      parts.push('MOD_AUTH_CAS=' + modAuthCas);
    }
    if (route.length > 0) {
      parts.push('route=' + route);
    }
    return parts.join('; ');
  }

  // ── 内部工具 ──

  private static async fetch(session: rcp.Session, jar: CookieJar, url: string, method: 'GET' | 'POST',
    extraHeaders: Record<string, string> = {}, body?: string): Promise<Hop> {
    const ck: string = jar.cookieHeader(url);
    const headers: rcp.RequestHeaders = {
      'User-Agent': CAS_UA,
      'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'zh-CN,zh;q=0.9'
    };
    (Object.keys(extraHeaders) as string[]).forEach((k: string) => {
      headers[k] = extraHeaders[k];
    });
    if (ck.length > 0) {
      headers['Cookie'] = ck;
    }
    const request: rcp.Request = new rcp.Request(url, method, headers, (body as rcp.RequestContent) ?? '');
    let resp: rcp.Response;
    try {
      resp = await session.fetch(request);
    } catch (e) {
      // rcp 的网络异常（超时/DNS/证书）默认只抛给上层，日志里查不到任何线索——
      // 子系统登录失败时「一条网络记录都没有」就是这类错误，这里必须留痕。
      LogStore.log('统一认证', '请求', '异常',
        `${method} ${url} → ${LogStore.errorOf(e as Object)}`);
      throw e as Error;
    }
    jar.setCookies(url, resp.headers);
    const text: string = resp.toString() ?? '';
    return { status: resp.statusCode ?? 0, headers: resp.headers, body: text, url };
  }

  /** 手动跟随 302 链（redirect 变 GET，http 升 https）。封顶 max 跳。
   *  兼容两种跳转：
   *   1) HTTP 3xx + Location 头（标准 302）；
   *   2) HTTP 200 + 响应体内的 meta refresh / JS location 跳转（南医大 CAS 部分页面用此方式）。
   *  每跳都从目标 URL 与响应体提取 ticket（ST），命中即记录，避免漏拿 ST。 */
  private static async follow(session: rcp.Session, jar: CookieJar, start: Hop, max: number,
    onTicket?: (t: string) => void, onHop?: (url: string, status: number) => void): Promise<Hop> {
    let cur: Hop = start;
    for (let i = 0; i < max; i++) {
      let next: string = '';
      // 优先走 302 Location 头
      if (cur.status >= 300 && cur.status < 400) {
        const loc: string | string[] | undefined = cur.headers['location'] as (string | string[] | undefined);
        if (loc !== undefined) {
          next = Array.isArray(loc) ? loc[0] : String(loc);
        }
      }
      // 兜底：从响应体提取跳转目标（meta refresh 或 JS location）
      if (next.length === 0) {
        next = CasApi.pickJumpTarget(cur.body);
      }
      if (next.length === 0) {
        return cur;
      }
      if (next.startsWith('/')) {
        const u: UrlParts = parseUrl(cur.url);
        next = `https://${u.host}${next}`;
      }
      // 明文 http 在 rcp 下被禁（1007900201），统一升 https
      if (next.startsWith('http://')) {
        next = 'https://' + next.substring('http://'.length);
      }
      // 目标 URL 里若带 ticket，记录之（供 exchangeTicket 判定 ST）
      if (onTicket !== undefined) {
        const t: string = CasApi.pickTicket(next);
        if (t.length > 0) {
          onTicket(t);
        }
      }
      cur = await CasApi.fetch(session, jar, next, 'GET');
      if (onHop !== undefined) {
        onHop(next, cur.status);
      }
      continue;
    }
    return cur;
  }

  /** 从响应体提取跳转目标：meta refresh 的 content URL、或 JS 的 location.href / window.location 赋值 */
  private static pickJumpTarget(body: string): string {
    if (body.length === 0) {
      return '';
    }
    // <meta http-equiv="refresh" content="0;url=/xxx">
    let m: RegExpMatchArray | null = body.match(/<meta[^>]+http-equiv=["']?refresh["']?[^>]+content=["']?[^"']*url=([^"'\s;>]+)/i);
    if (m) {
      return CasApi.unescapeJump(m[1]);
    }
    m = body.match(/content=["']?\d+;\s*url=([^"'\s;>]+)/i);
    if (m) {
      return CasApi.unescapeJump(m[1]);
    }
    // JS 跳转：location.href = '...' / window.location = "..."
    m = body.match(/location\.href\s*=\s*["']([^"']+)["']/i);
    if (m) {
      return m[1];
    }
    m = body.match(/window\.location\s*=\s*["']([^"']+)["']/i);
    if (m) {
      return m[1];
    }
    return '';
  }

  /** 跳转 URL 反转义（处理 &amp; 等 HTML 实体） */
  private static unescapeJump(url: string): string {
    return url.replace(/&amp;/g, '&').replace(/&#38;/g, '&').replace(/&#x26;/gi, '&');
  }

  private static pick(html: string, re: RegExp): string {
    const m: RegExpMatchArray | null = html.match(re);
    return m ? m[1] : '';
  }

  /** 取响应体摘要写日志：去标签、压空白、截断（排查时能一眼看出落到了哪个页面） */
  private static snippet(body: string): string {
    if (body.length === 0) {
      return '(空)';
    }
    const text: string = body
      .replace(/<script[\s\S]*?<\/script>/gi, ' ')
      .replace(/<style[\s\S]*?<\/style>/gi, ' ')
      .replace(/<[^>]+>/g, ' ')
      .replace(/\s+/g, ' ')
      .trim();
    return text.length > 160 ? text.substring(0, 160) : text;
  }

  /** 从 URL 或 HTML 中解析 ticket（CAS 协议：ST-xxxx 或 ticket=xxx） */
  private static pickTicket(text: string): string {
    if (text.length === 0) {
      return '';
    }
    // 优先匹配 ticket=xxx 形式
    let m: RegExpMatchArray | null = text.match(/[?&]ticket=([^&"'\s]+)/);
    if (m) {
      return m[1];
    }
    // 匹配 ST- 开头的服务票据
    m = text.match(/(ST-[A-Za-z0-9\-]+)/);
    if (m) {
      return m[1];
    }
    return '';
  }
}
