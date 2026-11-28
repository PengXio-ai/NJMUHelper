/**
 * `@hms.collaboration.rcp` 的 OpenHarmony 替代层（仅开鸿版使用）。
 *
 * 为什么需要它：`rcp`（Remote Communication Kit）是华为 HMS 侧能力，OpenHarmony SDK 里
 * 不存在（`Cannot find module '@hms.collaboration.rcp'`）。而 `CasApi` 的 CAS 登录链路
 * 依赖 rcp 的三件事：
 *   1. **会话**（`createSession`）—— 复用连接、统一超时；
 *   2. **不自动跟随跳转**（`autoRedirect: false`）—— 必须逐跳看 302 与 Set-Cookie，
 *      否则拿不到中间跳的 cookie 与 ticket，登录必然失败；
 *   3. **按字节读 body**（验证码图片）+ 按文本读 body（HTML）。
 *
 * 三者 `@kit.NetworkKit` 的 `http` 都能做到（`maxRedirects: 0` 就是关掉自动跟随），
 * 所以这里不是「降级成不能用的桩」，而是把 rcp 的用法平移过来，功能等价。
 *
 * ⚠ 语义差异（调用方已按此处理，勿再改动调用方假设）：
 *   - `Response.headers` 的全小写键：http 模块原始头大小写不定，这里统一转小写，
 *     与 rcp 行为一致（CasApi 里读的都是 `'set-cookie'`/`'location'` 小写键）。
 *   - `Response.toString()` 返回文本；`Response.body` 返回 ArrayBuffer（读的是同一份数据，
 *     http 模块 `requestInStream` 之外拿不到原始字节，故这里把文本按 UTF-8 编码回去，
 *     仅供验证码这类二进制场景 —— 所以二进制请求请走 `fetchBinary`）。
 */

import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';

/** 与 rcp 同名同形，调用方不用改类型注解 */
export type ResponseHeaders = Record<string, string | string[]>;

/** 请求头发起侧：调用方只写字符串值 */
export type RequestHeaders = Record<string, string>;

/** 请求内容：字符串表单 / 原始文本 */
export type RequestContent = string;

export interface TransferConfiguration {
  autoRedirect?: boolean;
  timeout?: TimeoutConfig;
}

export interface TimeoutConfig {
  connectMs?: number;
  transferMs?: number;
}

export interface SessionConfiguration {
  requestConfiguration?: RequestConfiguration;
}

export interface RequestConfiguration {
  transfer?: TransferConfiguration;
}

/** 逐跳响应。`body` 为原始字节，`text` 为 UTF-8 解码结果 */
export class Response {
  statusCode: number = 0;
  headers: ResponseHeaders = {};
  body: ArrayBuffer = new ArrayBuffer(0);
  private textValue: string = '';

  toString(): string {
    return this.textValue;
  }

  static of(status: number, headers: ResponseHeaders, body: ArrayBuffer): Response {
    const r: Response = new Response();
    r.statusCode = status;
    r.headers = headers;
    r.body = body;
    r.textValue = utf8Decode(body);
    return r;
  }
}

export class Request {
  url: string;
  method: string;
  headers: Record<string, string>;
  content: string;

  constructor(url: string, method: string = 'GET',
    headers: Record<string, string> = {}, content: string = '') {
    this.url = url;
    this.method = method;
    this.headers = headers;
    this.content = content;
  }
}

/** rcp 的 Session 同名替身：请求间不共享 Cookie（Cookie 由 CasApi 的 CookieJar 管），只共享超时配置 */
export class Session {
  private cfg: SessionConfiguration;
  private closed: boolean = false;

  constructor(cfg: SessionConfiguration = {}) {
    this.cfg = cfg;
  }

  private timeouts(): TimeoutConfig {
    const t: TransferConfiguration | undefined = this.cfg.requestConfiguration?.transfer;
    const to: TimeoutConfig | undefined = t?.timeout;
    return { connectMs: to?.connectMs ?? 10000, transferMs: to?.transferMs ?? 10000 };
  }

  private autoRedirect(): boolean {
    return this.cfg.requestConfiguration?.transfer?.autoRedirect ?? true;
  }

  /** 释放会话。
   *  本适配层每跳都 `http.createHttp()` + `destroy()`，会话本身不持有连接或句柄，
   *  所以这里只需置一个标记保持语义（幂等，重复调用无害）。
   *  rcp 里 `close()` 会中止进行中的请求；本层每跳独立，无需中止。 */
  close(): void {
    this.closed = true;
  }

  isClosed(): boolean {
    return this.closed;
  }

  /** 发一跳请求并**不**跟随跳转（autoRedirect=false 时）。返回原始字节 */
  async fetch(request: Request): Promise<Response> {
    const to: TimeoutConfig = this.timeouts();
    const opts: http.HttpRequestOptions = {
      method: request.method === 'POST' ? http.RequestMethod.POST : http.RequestMethod.GET,
      header: request.headers,
      connectTimeout: to.connectMs,
      readTimeout: to.transferMs,
      // 0 = 不跟随。CAS 必须自己逐跳拿 Set-Cookie / Location
      maxRedirects: this.autoRedirect() ? 5 : 0,
      expectDataType: http.HttpDataType.ARRAY_BUFFER
    };
    if (request.method === 'POST' && request.content.length > 0) {
      opts.extraData = request.content;
    }
    const req: http.HttpRequest = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(request.url, opts);
      const headers: ResponseHeaders = normalizeHeaders(resp.header as Record<string, string>);
      const body: ArrayBuffer = toArrayBuffer(resp.result);
      return Response.of(resp.responseCode, headers, body);
    } finally {
      req.destroy();
    }
  }
}

export function createSession(cfg: SessionConfiguration = {}): Session {
  return new Session(cfg);
}

// ── 内部工具 ──

function normalizeHeaders(raw: Record<string, string> | Object | undefined): ResponseHeaders {
  const out: ResponseHeaders = {};
  if (raw === undefined || raw === null) {
    return out;
  }
  const obj: Record<string, Object> = raw as Record<string, Object>;
  const keys: string[] = Object.keys(obj);
  for (let i = 0; i < keys.length; i++) {
    const k: string = keys[i].toLowerCase();
    const v: Object = obj[keys[i]];
    if (k === 'set-cookie') {
      // 同名多值：http 模块已合并成一条换行/逗号分隔的串，这里拆回数组
      const s: string = String(v);
      const parts: string[] = s.split('\n');
      const list: string[] = [];
      for (let j = 0; j < parts.length; j++) {
        const seg: string = parts[j].trim();
        if (seg.length > 0) {
          list.push(seg);
        }
      }
      out[k] = list.length > 1 ? list : (list.length === 1 ? list[0] : s);
    } else {
      out[k] = String(v);
    }
  }
  return out;
}

function toArrayBuffer(result: string | Object | ArrayBuffer): ArrayBuffer {
  if (result instanceof ArrayBuffer) {
    return result;
  }
  if (typeof result === 'string') {
    return utf8Encode(result);
  }
  return utf8Encode(String(result));
}

function utf8Encode(s: string): ArrayBuffer {
  const out: number[] = [];
  for (let i = 0; i < s.length; i++) {
    let c: number = s.charCodeAt(i);
    if (c < 0x80) {
      out.push(c);
    } else if (c < 0x800) {
      out.push(0xC0 | (c >> 6), 0x80 | (c & 0x3F));
    } else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
      const c2: number = s.charCodeAt(i + 1);
      const cp: number = 0x10000 + ((c - 0xD800) << 10) + (c2 - 0xDC00);
      out.push(0xF0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3F),
        0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F));
      i++;
    } else {
      out.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 0x3F), 0x80 | (c & 0x3F));
    }
  }
  return new Uint8Array(out).buffer as ArrayBuffer;
}

function utf8Decode(buf: ArrayBuffer): string {
  if (buf.byteLength === 0) {
    return '';
  }
  try {
    // ArkTS 没有全局 TextDecoder，必须用 @kit.ArkTS 的 util.TextDecoder
    const dec: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
    return dec.decodeToString(new Uint8Array(buf));
  } catch (e) {
    return '';
  }
}