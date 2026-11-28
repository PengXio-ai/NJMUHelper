/**
 * 轻量 HTTP 封装（为后续抓取教务系统网页做准备）
 *
 * 参考 HiXD (github.com/PollenWang6/HiXD) 的 HttpUtil 思路：
 *  - HarmonyOS NETSTACK 自动跟随 302 时，中间每个重定向响应的 Set-Cookie
 *    都通过 on('headersReceive') 事件先回调。这里逐个收集并保存，
 *    避免"只在最终响应读一次 header"导致登录成功后（302 链中下发的
 *    JSESSIONID）丢失会话 Cookie —— 这是登录后查询失败的最大根因。
 *  - 手动维护会话 Cookie，登录后带上，保证课表/成绩/考试等接口可用。
 */
import { http } from '@kit.NetworkKit';
import { connection } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { AppState } from '../common/AppState';
import { DataStore } from '../common/DataStore';
import { LogStore } from '../common/LogStore';
import { T } from '../common/I18n';

export interface HttpResult {
  code: number;
  body: string;
  cookie: string;
}

/** 教务会话过期（接口被重定向到统一身份认证登录页）时抛出 */
export class SessionExpiredError extends Error {
  constructor(msg: string) {
    super(msg);
    this.name = 'SessionExpiredError';
  }
}

/** 二进制响应结果（导出 Excel 等）：data 为空表示失败，code/body 用于诊断 */
export interface BinaryResult {
  data: ArrayBuffer | null;
  code: number;
  body: string;
}

export class HttpClient {
  /** 教务系统根地址（不含 /jwglxt，各接口路径已自带）。南医大正方 V9 教务系统真实域名 jwpt.njmu.edu.cn（2026-10 抓包实测）。 */
  static baseUrl: string = 'https://jwpt.njmu.edu.cn';
  /** 会话 Cookie */
  private static cookie: string = '';
  /** 会话 Cookie 落盘节流（见 persistCookie）：一屏十几个请求不该写穿 preferences */
  private static cookiePersistAt: number = 0;
  private static readonly COOKIE_PERSIST_GAP_MS: number = 15000;
  /** 功能浏览模式（USE_MOCK）下短路所有网络请求，避免意外访问真实接口 */
  private static offlineMode: boolean = false;
  /** 设置离线模式（功能浏览模式启用，HttpClient 所有请求直接返回空结果） */
  static setOfflineMode(value: boolean): void {
    HttpClient.offlineMode = value;
  }

  /** 网络可用性缓存（5 秒内复用，避免每个请求都探测） */
  private static netOk: boolean = true;
  private static netCheckedAt: number = 0;

  /** 当前是否有可用网络（探测失败按"有网"处理，避免误杀） */
  private static hasNetwork(): boolean {
    const now: number = Date.now();
    if (now - HttpClient.netCheckedAt < 5000) {
      return HttpClient.netOk;
    }
    HttpClient.netCheckedAt = now;
    try {
      const net: connection.NetHandle = connection.getDefaultNetSync();
      HttpClient.netOk = net !== null && net.netId !== 0;
    } catch (e) {
      HttpClient.netOk = true;
    }
    return HttpClient.netOk;
  }

  /** 主动使网络状态缓存失效（网络恢复/切换时调用，让下次请求立即重新探测） */
  static resetNetworkCache(): void {
    HttpClient.netCheckedAt = 0;
  }

  /** 响应体是否为统一身份认证登录页（教务会话已失效的特征） */
  static isCasLoginPage(body: string): boolean {
    if (body.length === 0 || body.indexOf('<') < 0) {
      return false;
    }
    return body.indexOf('统一身份认证平台') >= 0 || body.indexOf('/authserver/login') >= 0;
  }

  /**
   * 是不是金智的**查询类**接口。
   *
   * 命名特征：`/jwglxt/` 下带 `_cx`（cx = 查询）、`cxXs` / `cxDg`（查询学生 / 查询单个）或 `doType=query`。
   * 这类接口正常**必定**返回 JSON，一旦返回空就只能是"没通过认证"。
   *
   * ⚠ 一定要有这么窄的口径：教务也有大量提交类接口（保存/删除/登出）本来就可能返回空，
   *   一律按空判失效会把正常的写操作误判成掉线，反而触发多余的重登。
   */
  static looksLikeJwQuery(url: string): boolean {
    if (url.indexOf('/jwglxt/') < 0) {
      return false;
    }
    return url.indexOf('_cx') >= 0 || url.indexOf('cxXs') >= 0 || url.indexOf('cxDg') >= 0
      || url.indexOf('doType=query') >= 0;
  }

  /** 标记会话已过期（广播给界面显示重登入口），同一过期周期只记一次日志 */
  static markSessionExpired(url: string): void {
    // ★ 先置 AppState 再广播：`@StorageProp` 的 `@Watch` 在 setOrCreate 里是**同步**回调，
    //   反过来写（先广播后置位）会让监听方读到「已通知过期、sessionExpired 仍为 false」的中间态，
    //   典型后果是监听里 if (AppState.sessionExpired) 判断落空 → 自动重登压根不启动。
    const already: boolean = AppState.sessionExpired;
    AppState.sessionExpired = true;
    try {
      AppStorage.setOrCreate<boolean>('sessionExpired', true);
    } catch (e) {
      // 后台任务（WorkScheduler 独立进程）里没有 UI 上下文，AppStorage 可能不可用，忽略即可：
      // AppState 已置位，该进程内的重登判定照样成立。
    }
    if (!already) {
      LogStore.log('网络', '会话', '已过期', url.length > 0 ? url : '未知接口');
    }
  }

  /** 清除会话过期标记（重新登录成功或刷新拿到真实数据后调用） */
  static clearSessionExpired(): void {
    // 与 markSessionExpired 对称：先落状态再广播
    AppState.sessionExpired = false;
    try {
      if (AppStorage.get<boolean>('sessionExpired') === true) {
        AppStorage.setOrCreate<boolean>('sessionExpired', false);
      }
    } catch (e) {
      // ignore：非 UI 上下文
    }
  }

  /** 设置请求会话 Cookie（登录成功后保存，供后续接口携带） */
  static setCookie(value: string): void {
    HttpClient.cookie = value;
  }

  /** 读取当前会话 Cookie */
  static getCookie(): string {
    return HttpClient.cookie;
  }

  /** 清空会话 Cookie（退出登录时调用） */
  static clearCookie(): void {
    HttpClient.cookie = '';
  }

  /**
   * 从持久化接管会话 Cookie（跨进程 / 冷启动共用）。
   *
   * 为什么需要：`HttpClient.cookie` 是**进程内**状态。WorkScheduler 后台任务刷新完把
   * 新 Cookie 写进 `KEY_SESSION_COOKIE`，前台进程的内存里还是旧值（甚至空值）——
   * 前台接着用旧 Cookie 请求，教务把会话判成失效，用户看到「登录已过期」，
   * 而后台其实刚刚刷新成功过。这里每次回前台/冷启动都用持久化的那份覆盖内存。
   *
   * 用**字符串比对**而不是时间戳判断新鲜度：Cookie 写入点有 4 处
   * （登录成功、CASTGC 桥接、网页版采纳、KxjsPage），加时间戳必然漏一处。
   *
   * @returns 是否发生了接管（true 表示内存 Cookie 被持久化值更新过）
   */
  static adoptStoredCookie(): boolean {
    let saved: string = '';
    try {
      saved = DataStore.get(DataStore.KEY_SESSION_COOKIE);
    } catch (e) {
      return false;
    }
    if (saved.length === 0 || saved === HttpClient.cookie) {
      return false;
    }
    HttpClient.cookie = saved;
    LogStore.log('网络', '会话', '已接管持久化Cookie', `长度${saved.length}`);
    return true;
  }

  /**
   * 把内存里的会话 Cookie 落盘（供另一进程接管）。
   *
   * ── 为什么必须做（2026-11-05）──
   * 改前只有 4 个**登录动作**会写 `KEY_SESSION_COOKIE`（账号登录 / CASTGC 桥接 /
   * 网页版采纳 / KxjsPage），而教务在**普通请求**里也会轮换 JSESSIONID。
   * 于是后台 WorkScheduler 刷新完，磁盘上还是若干小时前的旧 Cookie，前台
   * `adoptStoredCookie()` 接管的正是这份旧的 —— 「后台刚刷新成功，前台却提示登录已过期」
   * 的一半根因就在这里。现在改为「任何一次 Set-Cookie 合并后都落盘」。
   *
   * ⚠ 节流不是可选项：一屏首页会并发十来个请求，每个响应的 Set-Cookie 都写一次
   *   preferences 会把主线程 IO 打满（写入是同步 fileIo + 序列化）。
   *   新进程第一次调用时 `cookiePersistAt === 0`，必然落盘，所以后台只跑一轮
   *   WorkScheduler 也能拿到最新值。
   */
  private static persistCookie(): void {
    try {
      const now: number = Date.now();
      if (now - HttpClient.cookiePersistAt < HttpClient.COOKIE_PERSIST_GAP_MS) {
        return;
      }
      HttpClient.cookiePersistAt = now;
      if (HttpClient.cookie.length === 0) {
        return;
      }
      if (DataStore.get(DataStore.KEY_SESSION_COOKIE) === HttpClient.cookie) {
        return;
      }
      DataStore.put(DataStore.KEY_SESSION_COOKIE, HttpClient.cookie);
    } catch (e) {
      // 落盘失败不影响本次请求：内存态仍然是对的
    }
  }

  /** 立刻落盘（跳过节流）。切后台 / 退出登录前调用，保证另一进程看到的是最新值。 */
  static persistCookieNow(): void {
    HttpClient.cookiePersistAt = 0;
    HttpClient.persistCookie();
  }

  /**
   * 该请求是否发往教务系统域。
   *
   * 全局会话（HttpClient.cookie）只代表教务系统 jwglxt 会话，**只能**由教务域的
   * Set-Cookie 更新。图书馆（meta.njmu.edu.cn）等外部子系统在同名 Cookie（典型是
   * JSESSIONID）上会与教务域撞车，一旦混入就会把教务会话覆盖掉——
   * 表现是「逛完图书馆，回首页全变成登录已过期」。外部子系统的会话由各自 Api 自行持有。
   */
  private static isJwHost(url: string): boolean {
    return HttpClient.hostOf(url) === HttpClient.hostOf(HttpClient.baseUrl);
  }

  /**
   * 组装请求头。
   *
   * ★ 全局会话 Cookie 只发给**教务系统域**：绝对 URL 请求（图书馆 meta 域、云课堂等）
   * 若不带自己的 Cookie，之前会把教务系统的 JSESSIONID 一起发出去 —— 既是跨域凭据泄漏，
   * 也可能被对方服务端误判身份。调用方显式传入的 Cookie（extra）仍然优先。
   */
  private static buildHeader(extra: Record<string, string>, url: string = ''): Record<string, string> {
    const header: Record<string, string> = {};
    header['User-Agent'] = 'Mozilla/5.0 (Linux; HarmonyOS) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Mobile Safari/537.36';
    header['Accept'] = 'text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8';
    if (HttpClient.cookie.length > 0 && (url.length === 0 || HttpClient.isJwHost(url))) {
      header['Cookie'] = HttpClient.cookie;
    }
    const keys: string[] = Object.keys(extra);
    for (let i = 0; i < keys.length; i++) {
      header[keys[i]] = extra[keys[i]];
    }
    return header;
  }

  /**
   * 从 Set-Cookie 响应头解析出 key=value 片段。
   * 多条 cookie 以逗号分隔，但 cookie 值里也可能含逗号，
   * 用"逗号后紧跟非空 key=value"的正则边界分割（参考 HiXD saveResponseCookies）。
   */
  private static parseSetCookies(raw: string): string {
    if (raw.length === 0) {
      return '';
    }
    const pairs: string[] = [];
    // 按 ", key=" 边界分割多条 Set-Cookie
    const parts: string[] = raw.split(/,(?=\s*[^,;=]+=)/);
    for (let i = 0; i < parts.length; i++) {
      const seg: string = parts[i].split(';')[0].trim();
      if (seg.indexOf('=') > 0) {
        pairs.push(seg);
      }
    }
    return pairs.join('; ');
  }

  /** 把新收到的 cookie 合并进会话（同名覆盖），返回合并后的完整 cookie */
  private static mergeCookies(setCookieHeader: string): string {
    if (setCookieHeader.length === 0) {
      return HttpClient.cookie;
    }
    const fresh: string = HttpClient.parseSetCookies(setCookieHeader);
    if (fresh.length === 0) {
      return HttpClient.cookie;
    }
    // 合并：已有 cookie 保留，新 cookie 同名覆盖
    const map: Record<string, string> = {};
    const existing: string[] = HttpClient.cookie.split(';');
    for (let i = 0; i < existing.length; i++) {
      const kv: string = existing[i].trim();
      const eq: number = kv.indexOf('=');
      if (eq > 0) {
        map[kv.substring(0, eq)] = kv.substring(eq + 1);
      }
    }
    const freshPairs: string[] = fresh.split(';');
    for (let i = 0; i < freshPairs.length; i++) {
      const kv: string = freshPairs[i].trim();
      const eq: number = kv.indexOf('=');
      if (eq > 0) {
        map[kv.substring(0, eq)] = kv.substring(eq + 1);
      }
    }
    const keys: string[] = Object.keys(map);
    const out: string[] = [];
    for (let i = 0; i < keys.length; i++) {
      out.push(`${keys[i]}=${map[keys[i]]}`);
    }
    HttpClient.cookie = out.join('; ');
    // 教务在普通请求里也会轮换 JSESSIONID：合并完立即（节流后）落盘，
    // 否则后台进程刷出来的新会话永远传不到前台（见 persistCookie 注释）
    HttpClient.persistCookie();
    return HttpClient.cookie;
  }

  private static async request(url: string, method: http.RequestMethod, body: string,
    extraHeader: Record<string, string>): Promise<HttpResult> {
    // 功能浏览模式默认断网；隐藏调试模式（AppState.debugNetwork）开启后允许联网
    if (HttpClient.offlineMode && !AppState.debugNetwork) {
      return { code: 0, body: '', cookie: HttpClient.cookie };
    }
    // 无网络时立即失败（不等 15s 连接超时）：上层随即回退本地缓存，
    // 否则断网场景每个接口都要空转 20 秒，页面长时间空白（离线数据"部分不显示"的主因）
    if (!HttpClient.hasNetwork()) {
      LogStore.log('网络', '请求', '无网络', `${url} → 立即回退本地缓存`);
      return { code: 0, body: '', cookie: HttpClient.cookie };
    }
    const t0: number = Date.now();
    const client: http.HttpRequest = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: method,
        header: HttpClient.buildHeader(extraHeader, url),
        extraData: body,
        connectTimeout: 15000,
        readTimeout: 20000,
        expectDataType: http.HttpDataType.STRING
      };
      // 关键：拦截重定向链上每个响应的 Set-Cookie，立即合并进会话。
      // HarmonyOS 自动跟随 302 时，登录成功的 JSESSIONID 正是在重定向
      // 响应头里下发，若不在此收集，最终 response.header 里会丢失。
      // 仅教务域才合并：跨域子系统（图书馆 meta 等）的 Set-Cookie 会覆盖同名会话 Cookie。
      const mergeable: boolean = HttpClient.isJwHost(url);
      client.on('headersReceive', (header: Object) => {
        try {
          if (!mergeable) {
            return;
          }
          const hdr: Record<string, Object> = header as Record<string, Object>;
          const sc: Object | undefined = hdr['set-cookie'] ?? hdr['Set-Cookie'];
          if (sc !== undefined) {
            HttpClient.mergeCookies(String(sc));
          }
        } catch (e) {
          // 单次拦截失败不影响请求
        }
      });
      const response: http.HttpResponse = await client.request(url, options);
      let text: string = '';
      if (typeof response.result === 'string') {
        text = response.result as string;
      } else {
        text = JSON.stringify(response.result);
      }
      const cost: number = Date.now() - t0;
      // ★ 会话失效检测：教务会话过期时接口会 302 到统一身份认证登录页并返回 200 HTML，
      //   上层 JSON.parse 只会得到误导性的 SyntaxError，用户看到的是"数据回退缓存"的假象。
      //   这里识别登录页并广播「登录已过期」，让界面给出重登入口。
      if (HttpClient.isCasLoginPage(text)) {
        HttpClient.markSessionExpired(url);
        LogStore.logNet(T('网络'), '请求', '会话失效',
          {
            method: HttpClient.methodName(method), url: url, status: `${response.responseCode}`,
            cost: `${cost}ms`, body: text,
            detail: '响应为统一身份认证登录页：教务会话已过期，需重新登录'
          });
        throw new SessionExpiredError('登录已过期，请重新登录');
      }
      // ★ 会话失效的**第二种形态**：教务查询接口返回 200 + **空 body**。
      //
      //   金智对未认证的 POST 查询有时既不给 302、也不给登录页，只回一个空串。
      //   上层 `JSON.parse('')` 抛 `SyntaxError: Unexpected Text in JSON: Invalid Token`，
      //   被当成"解析异常"回退缓存 —— 于是**永远不会触发重登**，用户看到的是"数据一直是旧的"。
      //
      //   2026-11-28 真机实证（2.10.56，导出日志）：课表/考试/成绩/等级考/通知 5 个 POST
      //   同时返回空 body，而 GET 页面照常 200（公开页），探活因此误判"通过"，
      //   CASTGC / 账号密码两档恢复从未执行。
      //
      //   判定收窄到「教务域 + POST + 查询类 URL」，避免误伤本就不返回内容的提交/登出接口。
      if (response.responseCode === 200 && text.trim().length === 0
        && method === http.RequestMethod.POST && HttpClient.isJwHost(url)
        && HttpClient.looksLikeJwQuery(url)) {
        HttpClient.markSessionExpired(url);
        LogStore.logNet(T('网络'), '请求', '会话失效',
          {
            method: HttpClient.methodName(method), url: url, status: `${response.responseCode}`,
            cost: `${cost}ms`, body: text,
            detail: '教务查询接口返回空响应：子系统会话已失效（CASTGC 可能仍有效），需重新换票'
          });
        throw new SessionExpiredError('教务接口返回空响应：会话已失效');
      }
      // 日志调试：对齐开发者工具网络面板——URL / Method / 状态 / 请求头 / 响应头 / 耗时 / 响应片段
      const reqHeaders: Record<string, string> = HttpClient.buildHeader(extraHeader, url);
      LogStore.logNet(T('网络'), '请求', T('成功'),
        {
          method: HttpClient.methodName(method),
          url: url,
          status: `${response.responseCode}`,
          cost: `${cost}ms`,
          reqHeaders: LogStore.reqHeaderSummary(reqHeaders),
          respHeaders: LogStore.respHeaderSummary(response.header as Object),
          body: text
        });
      return { code: response.responseCode as number, body: text, cookie: HttpClient.cookie };
    } catch (e) {
      // 会话过期已单独记录「会话失效」日志，直接上抛，不再记为网络异常
      if (e instanceof SessionExpiredError) {
        throw e as Error;
      }
      const cost: number = Date.now() - t0;
      // 日志调试：增强网络异常诊断——区分超时类型、记录网络模式与超时配置，便于定位"无法登录/无数据"根因
      const errCode: string = String((e as Record<string, Object>)['code'] ?? '');
      const errMsg: string = String((e as Record<string, Object>)['message'] ?? '');
      // 2300028=Operation timeout（连接/读取超时）；2300006/2300007=网络不可达；2300041=DNS 解析失败
      let errKind: string = T('网络异常');
      if (errCode === '2300028') {
        errKind = '请求超时（连接或读取超时，20s）——多为网络不通/网关拦截/服务器慢';
      } else if (errCode === '2300006' || errCode === '2300007') {
        errKind = '网络不可达（无网络/网络被禁用）';
      } else if (errCode === '2300041') {
        errKind = 'DNS 解析失败（域名无法解析）';
      }
      const netMode: string = HttpClient.offlineMode ?
        (AppState.debugNetwork ? '功能浏览-调试联网' : '功能浏览-断网') : '真实联网';
      LogStore.logNet(T('网络'), '请求', T('异常'),
        {
          method: HttpClient.methodName(method),
          url: url,
          status: '',
          cost: `${cost}ms`,
          error: `${errKind}（${errCode} ${errMsg}）`,
          detail: `网络模式=${netMode} 超时配置=connect 15s/read 20s 服务器=${url.indexOf('://') >= 0 ? HttpClient.hostOf(url) : '同域'}`
        });
      throw e as Error;
    } finally {
      client.destroy();
    }
  }

  /** 提取 URL 的 host（日志诊断用） */
  static hostOf(url: string): string {
    const idx: number = url.indexOf('://');
    if (idx < 0) {
      return url;
    }
    const rest: string = url.substring(idx + 3);
    const slash: number = rest.indexOf('/');
    return slash >= 0 ? rest.substring(0, slash) : rest;
  }

  /** RequestMethod → 名称（日志用） */
  static methodName(m: http.RequestMethod): string {
    if (m === http.RequestMethod.GET) {
      return 'GET';
    }
    if (m === http.RequestMethod.POST) {
      return 'POST';
    }
    if (m === http.RequestMethod.PUT) {
      return 'PUT';
    }
    if (m === http.RequestMethod.DELETE) {
      return 'DELETE';
    }
    return 'OTHER';
  }

  /** 发送 GET 请求，返回响应 JSON 与状态码 */
  static get(path: string): Promise<HttpResult> {
    const url: string = path.startsWith('http') ? path : `${HttpClient.baseUrl}${path}`;
    return HttpClient.request(url, http.RequestMethod.GET, '', {});
  }

  /** 发送 GET 请求（可附加自定义请求头，如校历等外部站点用桌面 UA） */
  static getExtra(path: string, extraHeader: Record<string, string>): Promise<HttpResult> {
    const url: string = path.startsWith('http') ? path : `${HttpClient.baseUrl}${path}`;
    return HttpClient.request(url, http.RequestMethod.GET, '', extraHeader);
  }

  /**
   * 拉取图片（验证码）并返回 base64（不含 data: 前缀）。
   * 验证码图片与会话 Cookie 绑定，这里复用同一会话，确保用户输入的验证码与服务端一致。
   * 失败时返回空字符串。
   */
  static async getImageBase64(path: string): Promise<string> {
    if (HttpClient.offlineMode && !AppState.debugNetwork) {
      return '';
    }
    const url: string = path.startsWith('http') ? path : `${HttpClient.baseUrl}${path}`;
    const client: http.HttpRequest = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: HttpClient.buildHeader({ 'Accept': 'image/png,image/jpeg,image/*' }, url),
        connectTimeout: 15000,
        readTimeout: 20000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      client.on('headersReceive', (header: Object) => {
        try {
          if (!HttpClient.isJwHost(url)) {
            return;
          }
          const hdr: Record<string, Object> = header as Record<string, Object>;
          const sc: Object | undefined = hdr['set-cookie'] ?? hdr['Set-Cookie'];
          if (sc !== undefined) {
            HttpClient.mergeCookies(String(sc));
          }
        } catch (e) {
          // ignore
        }
      });
      const response: http.HttpResponse = await client.request(url, options);
      if (response.responseCode === 200 && response.result instanceof ArrayBuffer) {
        const buf: ArrayBuffer = response.result as ArrayBuffer;
        const bytes: Uint8Array = new Uint8Array(buf);
        return new util.Base64Helper().encodeToString(bytes);
      }
      // 期望 AROUND_BUFFER 却拿到字符串 ⇒ 服务端回的是页面而不是图片，典型就是会话过期后
      // 被 302 到统一身份认证登录页。这个通道原先静默返回空串，界面只表现为"验证码裂图"。
      if (typeof response.result === 'string' && HttpClient.isCasLoginPage(response.result as string)) {
        HttpClient.markSessionExpired(url);
      }
    } catch (e) {
      // 验证码获取失败时返回空串，由上层决定是否提示
    } finally {
      client.destroy();
    }
    return '';
  }

  /**
   * 下载二进制内容（附件用），返回 ArrayBuffer。
   *
   * 为什么不直接用 `request.downloadFile`：
   *   · 教务附件（`/jwglxt/xtgl/ftp/<96hex>?filename=xxx.xlsx`）**校验会话 Cookie 与 Referer**，
   *     裸下载器拿到的是一张 302 后的统一身份认证登录页（存成 .xlsx 打不开）；
   *   · 复用 `buildHeader()` 才能保证 UA / Cookie 与页面请求完全一致（Cookie 仍只发教务域）；
   *   · 顺带继承离线短路与无网立即失败，不会让"点了下载"空转 20 秒。
   *
   * 大小上限在主线程可控范围内（教务附件通常 <20MB）；超限由上层按 Content-Length 拦截。
   */
  static async getBinary(url: string): Promise<ArrayBuffer> {
    if (HttpClient.offlineMode && !AppState.debugNetwork) {
      throw new Error('功能浏览模式下不联网');
    }
    if (!HttpClient.hasNetwork()) {
      throw new Error('当前无网络');
    }
    const client: http.HttpRequest = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: HttpClient.buildHeader({ 'Accept': '*/*', 'Referer': HttpClient.baseUrl }, url),
        connectTimeout: 15000,
        readTimeout: 60000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      client.on('headersReceive', (header: Object) => {
        try {
          if (!HttpClient.isJwHost(url)) {
            return;
          }
          const hdr: Record<string, Object> = header as Record<string, Object>;
          const sc: Object | undefined = hdr['set-cookie'] ?? hdr['Set-Cookie'];
          if (sc !== undefined) {
            HttpClient.mergeCookies(String(sc));
          }
        } catch (e) {
          // ignore
        }
      });
      const response: http.HttpResponse = await client.request(url, options);
      if (response.responseCode !== 200 || !(response.result instanceof ArrayBuffer)) {
        // 拿到的是 HTML 页面 ⇒ 会话失效被重定向到登录页
        if (typeof response.result === 'string' && HttpClient.isCasLoginPage(response.result as string)) {
          HttpClient.markSessionExpired(url);
          throw new SessionExpiredError('登录已过期，请重新登录');
        }
        throw new Error(`下载失败（HTTP ${response.responseCode}）`);
      }
      const buf: ArrayBuffer = response.result as ArrayBuffer;
      if (buf.byteLength === 0) {
        throw new Error('下载内容为空');
      }
      LogStore.log('网络', '附件下载', '成功', `${url} → ${buf.byteLength} 字节`);
      return buf;
    } catch (e) {
      if (e instanceof SessionExpiredError) {
        throw e as Error;
      }
      LogStore.log('网络', '附件下载', '失败',
        `${url} → ${(e as Record<string, Object>)['message'] ?? LogStore.errorOf(e as Object)}`);
      throw e as Error;
    } finally {
      client.destroy();
    }
  }

  /**
   * POST JSON（图书馆续借这类**写**接口专用）。
   *
   * 为什么必须走这里而不是调用方自己 `http.createHttp()` 直连：
   *  1. 功能浏览模式（USE_MOCK）下 `request()` 会直接短路返回 code=0 —— 直连会绕过它，
   *     用户点「续借」时会真的打出一条写请求，**扣掉一次续借机会**，这是不可接受的。
   *  2. 断网探测（hasNetwork）让失败在 5 秒内返回，而不是空等 20 秒读超时。
   *  3. 统一 LogStore.logNet 留痕（URL/状态/耗时/响应片段），写操作出问题能查。
   *
   * ★ 本方法**不含任何重试**（重试逻辑历来写在调用方）；续借的调用方也不得加重试。
   */
  static postJsonExtra(path: string, json: string, extraHeader: Record<string, string>): Promise<HttpResult> {
    const url: string = path.startsWith('http') ? path : `${HttpClient.baseUrl}${path}`;
    const header: Record<string, string> = {};
    header['Content-Type'] = 'application/json;charset=UTF-8';
    const keys: string[] = Object.keys(extraHeader);
    for (let i: number = 0; i < keys.length; i++) {
      header[keys[i]] = extraHeader[keys[i]];
    }
    LogStore.logNet(T('网络'), T('JSON'), T('提交'), { method: 'POST', url: url, params: json });
    return HttpClient.request(url, http.RequestMethod.POST, json, header);
  }

  /** 表单提交，教务系统登录基本都用这个 */
  static postForm(path: string, form: Record<string, string>): Promise<HttpResult> {
    return HttpClient.postFormExtra(path, form, {});
  }

  /** 表单提交（可附加自定义请求头，如 X-Requested-With 等） */
  static postFormExtra(path: string, form: Record<string, string>,
    extraHeader: Record<string, string>): Promise<HttpResult> {
    const url: string = path.startsWith('http') ? path : `${HttpClient.baseUrl}${path}`;
    // 日志调试：记录脱敏表单参数（密码/账号打码），便于复现请求
    LogStore.logNet(T('网络'), '表单', '提交',
      {
        method: 'POST',
        url: url,
        params: LogStore.paramsSummary(form, ['mm', 'yhm', 'password'])
      });
    const keys: string[] = Object.keys(form);
    const parts: string[] = [];
    for (let i = 0; i < keys.length; i++) {
      parts.push(`${encodeURIComponent(keys[i])}=${encodeURIComponent(form[keys[i]])}`);
    }
    const header: Record<string, string> = {};
    header['Content-Type'] = 'application/x-www-form-urlencoded';
    const extraKeys: string[] = Object.keys(extraHeader);
    for (let i = 0; i < extraKeys.length; i++) {
      header[extraKeys[i]] = extraHeader[extraKeys[i]];
    }
    return HttpClient.request(url, http.RequestMethod.POST, parts.join('&'), header);
  }

  /**
   * 表单提交，返回二进制（ArrayBuffer）响应（导出 Excel 等）。
   * 失败时 data 为 null，code/body 提供诊断（body 截断前 600 字符）。
   */
  static async postFormBinary(path: string, form: Record<string, string>,
    extraHeader: Record<string, string>): Promise<BinaryResult> {
    const fail: BinaryResult = { data: null, code: 0, body: '' };
    if (HttpClient.offlineMode && !AppState.debugNetwork) {
      return fail;
    }
    const url: string = path.startsWith('http') ? path : `${HttpClient.baseUrl}${path}`;
    const keys: string[] = Object.keys(form);
    const parts: string[] = [];
    for (let i = 0; i < keys.length; i++) {
      parts.push(`${encodeURIComponent(keys[i])}=${encodeURIComponent(form[keys[i]])}`);
    }
    const header: Record<string, string> = {};
    header['Content-Type'] = 'application/x-www-form-urlencoded';
    const extraKeys: string[] = Object.keys(extraHeader);
    for (let i = 0; i < extraKeys.length; i++) {
      header[extraKeys[i]] = extraHeader[extraKeys[i]];
    }
    const client: http.HttpRequest = http.createHttp();
    // 计时点提到 try 外：catch 分支（超时/断网）也要能记录耗时，这是排障的唯一线索
    let t0bin: number = Date.now();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: HttpClient.buildHeader(header, url),
        extraData: parts.join('&'),
        connectTimeout: 15000,
        // 导出 Excel 等二进制接口可能较慢，放宽读取超时避免大数据量时误判失败
        readTimeout: 60000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      client.on('headersReceive', (h: Object) => {
        try {
          if (!HttpClient.isJwHost(url)) {
            return;
          }
          const hdr: Record<string, Object> = h as Record<string, Object>;
          const sc: Object | undefined = hdr['set-cookie'] ?? hdr['Set-Cookie'];
          if (sc !== undefined) {
            HttpClient.mergeCookies(String(sc));
          }
        } catch (e) {
          // ignore
        }
      });
      t0bin = Date.now();
      const response: http.HttpResponse = await client.request(url, options);
      const code: number = response.responseCode as number;
      if (code === 200 && response.result instanceof ArrayBuffer) {
        // 日志调试：记录二进制请求成功（导出 xlsx 是否真正下载到数据）
        try {
          const arr: ArrayBuffer = response.result as ArrayBuffer;
          LogStore.logNet(T('网络'), '二进制', T('成功'),
            {
              method: 'POST',
              url: url,
              status: `${code}`,
              cost: `${Date.now() - t0bin}ms`,
              body: `xlsx ${arr.byteLength} bytes`
            });
        } catch (e) {
          // ignore
        }
        return { data: response.result as ArrayBuffer, code: code, body: '' };
      }
      // 失败：非 200 或 result 不是二进制（如被重定向到登录页返回 HTML）
      let diag: string = '';
      if (typeof response.result === 'string') {
        diag = (response.result as string).substring(0, 600);
      }
      // 会话失效判定：这个通道此前完全没有检测，表现是「导出没反应，但界面也不提示要重登」
      if (diag.length > 0 && HttpClient.isCasLoginPage(diag)) {
        HttpClient.markSessionExpired(url);
      }
      // 日志调试：记录二进制请求失败的状态码与响应片段（导出 Excel 失败时用于定位网关/会话问题）
      try {
        LogStore.logNet(T('网络'), '二进制', T('失败'),
          {
            method: 'POST',
            url: url,
            status: `${code}`,
            cost: `${Date.now() - t0bin}ms`,
            body: diag.length > 0 ? diag : '(非文本响应/无响应体)'
          });
      } catch (e) {
        // ignore
      }
      return { data: null, code: code, body: diag };
    } catch (e) {
      // 抛出型失败（超时/DNS/证书）此前完全静默，导出失败时日志里查不到任何痕迹
      try {
        LogStore.logNet(T('网络'), '二进制', T('异常'),
          {
            method: 'POST',
            url: url,
            status: '0',
            cost: `${Date.now() - t0bin}ms`,
            body: LogStore.errorOf(e as Object)
          });
      } catch (e2) {
        // ignore
      }
      return fail;
    } finally {
      client.destroy();
    }
  }
}
