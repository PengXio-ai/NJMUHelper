/**
 * 日志调试模块（LogStore）：真实登录下开启 logEnabled 后，收集各功能模块的使用日志与联网反馈，
 * 供「我的 → 日志详情」页查看 / 导出，方便排查 bug。
 *
 * 设计：
 *  - 内存环形日志（上限 LOG_LIMIT 条），开启 logEnabled 时才记录
 *  - 字段覆盖（对齐浏览器开发者工具网络面板能看到的程度）：
 *      请求 URL / Method / HTTP 状态 / 请求头摘要 / 响应头摘要 / 脱敏表单参数 /
 *      耗时 / 异常信息 / 响应体片段
 *  - 隐私保护：密码、Cookie 一律打码；请求参数脱敏（登录表单 mm/yhm 打码）
 *  - 落盘（v2）：开启日志后按批追加到 `filesDir/logs/session.log`（每行一条精简 JSON，
 *    不含完整响应体），冷启动 `restore()` 回灌。作用是**崩溃/被杀后仍能看崩溃前的日志**——
 *    纯内存环形日志在真机排查里最容易在这点上失效。文件超 1MB 自动轮转，只留最后若干行。
 */
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppState } from './AppState';
import { DeviceForm } from './DeviceForm';

export class LogEntry {
  /** 自增序号：ForEach key 用它（原先用 time+detail 拼 key，detail 可能几百字符且会重复） */
  seq: number = 0;
  time: string = '';
  /** 日期（YY-MM-DD）：time 只有时分秒，跨天日志必须靠它区分；导出时输出 */
  date: string = '';
  module: string = '';
  action: string = '';
  result: string = '';
  /** 请求方法（GET/POST） */
  method: string = '';
  /** 请求地址 */
  url: string = '';
  /** HTTP 状态码 / 错误码（如 200 / 502 / 17100001） */
  status: string = '';
  /** 耗时（ms） */
  cost: string = '';
  /** 异常信息（name + code + message） */
  error: string = '';
  /** 请求头摘要（User-Agent / Accept / Content-Type / Referer，Cookie 打码） */
  reqHeaders: string = '';
  /** 响应头摘要（Content-Type / Content-Length / Server / Date） */
  respHeaders: string = '';
  /** 脱敏表单参数（如 xnm/xqm，密码/账号打码） */
  params: string = '';
  /** 响应体片段（前 BODY_PREVIEW_LEN 字符，压平，页面展示用） */
  bodyPreview: string = '';
  /** 完整响应体（上限 FULL_BODY_LEN 字符，详情展开/导出用，不省略） */
  fullBody: string = '';
  /** 附加说明（数据条数、业务判定等） */
  detail: string = '';
}

/** 落盘用的精简字段（键名压缩，300 条日志能省下一大截体积） */
interface LogDisk {
  /** 序号 */
  n: number;
  /** 时间 HH:mm:ss */
  t: string;
  /** 日期 YY-MM-DD */
  d: string;
  /** 模块 */
  m: string;
  /** 动作 */
  a: string;
  /** 结果 */
  r: string;
  /** 方法 */
  me: string;
  /** URL */
  u: string;
  /** HTTP 状态 */
  st: string;
  /** 耗时 */
  c: string;
  /** 异常 */
  er: string;
  /** 请求头摘要 */
  rh: string;
  /** 响应头摘要 */
  sh: string;
  /** 参数摘要 */
  p: string;
  /** 响应体预览 */
  b: string;
  /** 详情 */
  de: string;
}

export class LogStore {
  /** 环形日志上限 */
  static readonly LOG_LIMIT: number = 300;
  /** hilog 域（与 EntryAbility 保持一致，便于 `hilog -T` 单点过滤） */
  private static readonly DOMAIN: number = 0x0000;
  /** hilog tag：`hdc shell hilog -T NJMUHelper` 即可只看本应用业务日志 */
  private static readonly TAG: string = 'NJMUHelper';
  /** 响应体片段最大长度（页面展示预览用） */
  static readonly BODY_PREVIEW_LEN: number = 400;
  /** 完整响应体最大长度（详情展开/导出用；超长才截断，避免内存失控） */
  static readonly FULL_BODY_LEN: number = 20000;
  /** 日志列表（最新的在末尾） */
  private static logs: LogEntry[] = [];
  /** 日志自增序号（ForEach key 用） */
  private static seq: number = 0;
  /** 本会话是否已经写过环境快照（见 snapshotEnv 的说明：由第一条日志触发，不随进程启动写） */
  private static envWritten: boolean = false;

  // ─────────────────────── 落盘（崩溃后仍可回溯）───────────────────────
  /** 落盘目录名（filesDir 下） */
  private static readonly DISK_DIR: string = 'logs';
  /** 落盘文件名 */
  private static readonly DISK_FILE: string = 'session.log';
  /** 文件超过此字节数就轮转（只保留最后 KEEP_LINES 行） */
  private static readonly DISK_MAX_BYTES: number = 1024 * 1024;
  /** 轮转后保留的行数 */
  private static readonly DISK_KEEP_LINES: number = 400;
  /** 冷启动最多回灌条数（与内存上限取小，避免一开页就 300 条旧日志盖住新日志） */
  private static readonly DISK_RESTORE_MAX: number = 200;
  /** AbilityContext（attach 后才有；没有就退化成纯内存日志） */
  private static ctx: common.Context | null = null;
  /** 待写队列（一次 flush 合并写，避免每条日志一次 open/write/close） */
  private static pending: string[] = [];
  /** flush 定时器句柄（-1 = 未排期） */
  private static flushTimer: number = -1;
  /** 附件文件列表（日志收集期间保存的图片等文件路径，如验证码截图；导出时有附件则打包 zip） */
  private static attachments: string[] = [];
  /** 附件目录名（缓存目录下） */
  static readonly ATTACH_DIR: string = 'log_attachments';
  /** 端 A2A 扩展进程的轨迹文件名（与 AgentTrace.FILE 必须一致） */
  static readonly EXT_TRACE_FILE: string = 'agent_ext.log';
  /** 是否继续收集（日志页右上角开关控制：关 = 暂停收集但保留已有日志）
   *  响应式（AppStorage 'logCollecting'）：我的页"日志详情"入口状态灯跟随 */
  static get collecting(): boolean {
    return AppStorage.get<boolean>('logCollecting') ?? true;
  }
  static set collecting(value: boolean) {
    AppStorage.setOrCreate('logCollecting', value);
  }

  /** 是否开启日志调试 */
  static enabled(): boolean {
    return AppState.logEnabled;
  }

  // ─────────────────────────── 落盘 ───────────────────────────

  /** 绑定 AbilityContext（EntryAbility.onCreate 里 DataStore.init 之后调用）。
   *  不调用也能用，只是日志只在内存里，重启即丢。 */
  static attach(ctx: common.Context): void {
    LogStore.ctx = ctx;
  }

  /** 注册 JS 未捕获异常钩子的**说明与取舍**（不要实现）：
   *  `errorManager.on('error', …)` 捕获到 JS 崩溃后系统**不会**再自动退出进程
   *  （SDK 注释明确要求回调内自行同步退出）。不加退出就会从"闪退"变成"卡死"，
   *  体验更差；自行退出又等于替系统决定杀进程，不值得。
   *  崩溃前日志靠落盘来保：日志是边产生边写文件的，进程被杀/崩溃后重启即可回灌。 */

  private static diskDir(): string {
    return `${LogStore.ctx!.filesDir}/${LogStore.DISK_DIR}`;
  }

  private static diskPath(): string {
    return `${LogStore.diskDir()}/${LogStore.DISK_FILE}`;
  }

  /** 冷启动回灌：读会话日志文件，取最后若干行还原到内存。
   *  注意**不走 active() 判断**——上次开过日志、这次冷启动还没打开开关时，
   *  正是最需要看崩溃前日志的时候。 */
  static restore(): void {
    if (LogStore.ctx === null) {
      return;
    }
    let text: string = '';
    // 是否从文件中途开始读（首行会被截断，需丢弃）；声明在 try 之外供后面循环使用
    let truncatedHead: boolean = false;
    try {
      const p: string = LogStore.diskPath();
      if (!fileIo.accessSync(p)) {
        return;
      }
      const size: number = fileIo.statSync(p).size;
      if (size <= 0) {
        return;
      }
      const f = fileIo.openSync(p, fileIo.OpenMode.READ_ONLY);
      try {
        // 只读文件**尾部** 1MB（文件本来就有轮转，正常不会超；超了也是尾部最新）
        const start: number = size > LogStore.DISK_MAX_BYTES ? size - LogStore.DISK_MAX_BYTES : 0;
        truncatedHead = start > 0;
        const buf: ArrayBuffer = new ArrayBuffer(size - start);
        const n: number = start > 0
          ? fileIo.readSync(f.fd, buf, { offset: start })
          : fileIo.readSync(f.fd, buf);
        text = util.TextDecoder.create('utf-8', { ignoreBOM: true })
          .decodeToString(new Uint8Array(buf.slice(0, n)));
      } finally {
        fileIo.closeSync(f);
      }
    } catch (e) {
      return;
    }
    const lines: string[] = text.split('\n');
    const out: LogEntry[] = [];
    for (let i: number = 0; i < lines.length; i++) {
      // 从文件中间开始读时首行必然被截断，跳过（不完整的 JSON 解析也只会失败）
      if (i === 0 && truncatedHead) {
        continue;
      }
      const line: string = lines[i].trim();
      if (line.length === 0) {
        continue;
      }
      const e: LogEntry | null = LogStore.parseLine(line);
      if (e !== null) {
        out.push(e);
      }
    }
    if (out.length === 0) {
      return;
    }
    const tail: LogEntry[] = out.length > LogStore.DISK_RESTORE_MAX
      ? out.slice(out.length - LogStore.DISK_RESTORE_MAX) : out;
    // 回灌的排在前面（老日志），本次会话新产生的继续追加在后面
    LogStore.logs = tail.concat(LogStore.logs);
    if (LogStore.logs.length > LogStore.LOG_LIMIT) {
      LogStore.logs.splice(0, LogStore.logs.length - LogStore.LOG_LIMIT);
    }
    // 序号接着最大的往后排，避免与回灌条目撞 key
    for (let i: number = 0; i < LogStore.logs.length; i++) {
      if (LogStore.logs[i].seq > LogStore.seq) {
        LogStore.seq = LogStore.logs[i].seq;
      }
    }
  }

  /** 一行 JSON → LogEntry（字段缺失一律按空串处理，容错优先） */
  private static parseLine(line: string): LogEntry | null {
    try {
      const o: Record<string, Object> = JSON.parse(line) as Record<string, Object>;
      const e: LogEntry = new LogEntry();
      const seqText: string = String(o['n'] ?? '0');
      e.seq = Number.parseInt(seqText.length > 0 ? seqText : '0', 10);
      if (Number.isNaN(e.seq)) {
        e.seq = 0;
      }
      e.time = String(o['t'] ?? '');
      e.date = String(o['d'] ?? '');
      e.module = String(o['m'] ?? '');
      e.action = String(o['a'] ?? '');
      e.result = String(o['r'] ?? '');
      e.method = String(o['me'] ?? '');
      e.url = String(o['u'] ?? '');
      e.status = String(o['st'] ?? '');
      e.cost = String(o['c'] ?? '');
      e.error = String(o['er'] ?? '');
      e.reqHeaders = String(o['rh'] ?? '');
      e.respHeaders = String(o['sh'] ?? '');
      e.params = String(o['p'] ?? '');
      e.bodyPreview = String(o['b'] ?? '');
      e.detail = String(o['de'] ?? '');
      // 完整响应体不落盘：回灌时用预览兜底，够定位问题
      e.fullBody = e.bodyPreview;
      return e.module.length > 0 ? e : null;
    } catch (err) {
      return null;
    }
  }

  /** LogEntry → 一行精简 JSON（不落 fullBody：单条可到 20KB，300 条会撑到 6MB） */
  private static toLine(e: LogEntry): string {
    const o: LogDisk = {
      n: e.seq, t: e.time, d: e.date, m: e.module, a: e.action, r: e.result,
      me: e.method, u: e.url, st: e.status, c: e.cost, er: e.error,
      rh: e.reqHeaders, sh: e.respHeaders, p: e.params, b: e.bodyPreview, de: e.detail
    };
    return JSON.stringify(o) + '\n';
  }

  /** 入队 + 节流（1.2s 合并一次写，避免每条日志都开一次文件） */
  private static persist(e: LogEntry): void {
    if (LogStore.ctx === null) {
      return;
    }
    LogStore.pending.push(LogStore.toLine(e));
    if (LogStore.flushTimer >= 0) {
      return;
    }
    LogStore.flushTimer = setTimeout(() => {
      LogStore.flushTimer = -1;
      LogStore.flush();
    }, 1200);
  }

  /** 真正写盘（追加 → 超阈值轮转）。任何异常都吞掉：日志写失败不能影响业务。 */
  static flush(): void {
    if (LogStore.ctx === null || LogStore.pending.length === 0) {
      return;
    }
    const text: string = LogStore.pending.join('');
    LogStore.pending = [];
    try {
      const dir: string = LogStore.diskDir();
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
      const p: string = LogStore.diskPath();
      const f = fileIo.openSync(p, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.APPEND);
      try {
        fileIo.writeSync(f.fd, text);
      } finally {
        fileIo.closeSync(f);
      }
      if (fileIo.statSync(p).size > LogStore.DISK_MAX_BYTES) {
        LogStore.rotate();
      }
    } catch (e) {
      // 落盘失败退化为纯内存日志
    }
  }

  /** 轮转：只保留最后 DISK_KEEP_LINES 行。
   *  先整份读进内存，再 TRUNC 重写（不用「tmp + rename」：目标已存在时 rename 可能失败）。
   *  日志不是关键数据，写到一半崩溃最多丢日志，可以接受。 */
  private static rotate(): void {
    try {
      const p: string = LogStore.diskPath();
      const f = fileIo.openSync(p, fileIo.OpenMode.READ_ONLY);
      let text: string = '';
      try {
        const size: number = fileIo.statSync(p).size;
        const buf: ArrayBuffer = new ArrayBuffer(size);
        const n: number = fileIo.readSync(f.fd, buf);
        text = util.TextDecoder.create('utf-8', { ignoreBOM: true })
          .decodeToString(new Uint8Array(buf.slice(0, n)));
      } finally {
        fileIo.closeSync(f);
      }
      const lines: string[] = text.split('\n').filter((s: string) => s.trim().length > 0);
      const keep: string = lines.slice(Math.max(0, lines.length - LogStore.DISK_KEEP_LINES)).join('\n') + '\n';
      const w = fileIo.openSync(p, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(w.fd, keep);
      } finally {
        fileIo.closeSync(w);
      }
    } catch (e) {
      // 轮转失败不影响追加（下次超阈值再试）
    }
  }

  /** 删除落盘文件（清空日志时调用） */
  private static clearDisk(): void {
    LogStore.pending = [];
    if (LogStore.flushTimer >= 0) {
      clearTimeout(LogStore.flushTimer);
      LogStore.flushTimer = -1;
    }
    if (LogStore.ctx === null) {
      return;
    }
    try {
      const p: string = LogStore.diskPath();
      if (fileIo.accessSync(p)) {
        fileIo.unlinkSync(p);
      }
    } catch (e) {
      // ignore
    }
  }

  /** 是否处于可收集状态（开启调试 && 未暂停） */
  static active(): boolean {
    return AppState.logEnabled && LogStore.collecting;
  }

  /**
   * 记录一条网络请求日志（联网反馈核心，对齐开发者工具网络面板信息量）。
   * @param module 功能模块（如 登录/课表/成绩/新闻/外部链接/网络）
   * @param action 动作（如 请求/解析/打开/刷新）
   * @param result 结果（成功/失败/异常 等）
   * @param opts   结构化信息
   */
  static logNet(module: string, action: string, result: string,
    opts: LogOptions): void {
    if (!LogStore.active()) {
      return;
    }
    const e: LogEntry = new LogEntry();
    e.time = LogStore.now();
    e.module = module;
    e.action = action;
    e.result = result;
    e.method = opts.method ?? '';
    e.url = opts.url ?? '';
    e.status = opts.status ?? '';
    e.cost = opts.cost ?? '';
    e.error = opts.error ?? '';
    e.reqHeaders = opts.reqHeaders ?? '';
    e.respHeaders = opts.respHeaders ?? '';
    e.params = opts.params ?? '';
    e.bodyPreview = LogStore.bodyPreview(opts.body ?? '');
    e.fullBody = LogStore.limitFull(opts.body ?? '');
    e.detail = opts.detail ?? '';
    LogStore.push(e);
  }

  /** 记录一条业务日志（无网络上下文时用） */
  static log(module: string, action: string, result: string, detail: string = ''): void {
    if (!LogStore.active()) {
      return;
    }
    // 同步打一份到系统日志（hilog），否则真机排查时 `hdc shell hilog` 什么都抓不到：
    // 应用内日志页要把 UI 开到那一页才能看，恰恰是「页面因这个错误挂了」时最够不着的地方。
    // 用 warn 级别、固定 tag，`hilog -T NJMUHelper` 就能过滤出来。
    // 只在调试开关打开时输出，正式包默认关闭（对上架「含测试数据」的要求不构成影响）。
    hilog.info(LogStore.DOMAIN, LogStore.TAG, '%{public}s/%{public}s %{public}s %{public}s',
      module, action, result, detail);
    const e: LogEntry = new LogEntry();
    e.time = LogStore.now();
    e.module = module;
    e.action = action;
    e.result = result;
    e.detail = detail;
    LogStore.push(e);
  }

  /** 统一压入并裁剪环形上限 */
  private static push(e: LogEntry): void {
    // 第一批日志到来时先钉一条环境快照（版本/机型/窗口/折叠/主题），一个会话只写一次
    LogStore.snapshotEnv();
    LogStore.seq++;
    e.seq = LogStore.seq;
    e.date = LogStore.today();
    LogStore.logs.push(e);
    if (LogStore.logs.length > LogStore.LOG_LIMIT) {
      LogStore.logs.splice(0, LogStore.logs.length - LogStore.LOG_LIMIT);
    }
    LogStore.persist(e);
    // 失败/异常类日志**立刻刷盘**：崩溃前最后几条往往正是这些，
    // 而节流队列里的内容会随进程一起消失（正常日志仍按 1.2s 合并写，省 IO）
    // 判定走 bad()：只认 result 里的三个词会漏掉「result=OK 但 error 有内容」
    // 和「业务不抛错、HTTP 4xx/5xx」这两类最常见的失败形态
    if (LogStore.bad(e)) {
      LogStore.flush();
    }
  }

  /** 结果是否属于失败/异常（与日志页红色徽章同一口径） */
  private static isBadResult(result: string): boolean {
    return result.indexOf('异常') >= 0 || result.indexOf('失败') >= 0 || result.indexOf('错误') >= 0;
  }

  /**
   * 这一条算不算「问题日志」——日志页「仅异常」筛选与红色徽章共用。
   *
   * 原来只看 `result` 里有没有「异常/失败/错误」三个词，漏掉两类最常见的失败形态：
   *   · `result` 写的是 'OK' 但 `error` 字段有内容（catch 到异常后仍按成功流程收尾）；
   *   · 业务上没抛错，但 HTTP 状态是 4xx/5xx（`logNet` 的 result 常常是 'HTTP'）。
   * 这两种恰恰是排查时最想看的，所以一并算进来。
   */
  static bad(e: LogEntry): boolean {
    if (LogStore.isBadResult(e.result)) {
      return true;
    }
    if (e.error.length > 0) {
      return true;
    }
    const code: number = parseInt(e.status, 10);
    return !isNaN(code) && code >= 400;
  }

  /**
   * 环境快照文本（多行）：版本 / 设备形态 / 窗口 / 折叠 / 主题 / 顶栏样式 / 素材开关。
   *
   * 为什么需要它：一份光秃秃的日志，第一件事永远是反问「什么机型、什么版本、深色还是浅色、
   * 是不是折叠态、窗口多大」——这些都是布局类 bug 的**前置条件**，
   * 而它们恰好永远不会出现在任何一条网络日志里。快照直接钉在导出文本的开头，
   * 省掉一轮来回问；也让「同一段代码在不同设备上表现不同」这种问题第一次就能对上号。
   *
   * 只读 AppStorage 与 DeviceForm 的静态快照，不触发任何测量 —— 可以在任意时刻调。
   */
  static envSummary(): string {
    const lines: string[] = [];
    lines.push(`版本 ${AppState.appVersion}`);
    lines.push(`设备 ${DeviceForm.describe()}`);
    const dark: boolean = AppStorage.get<boolean>('isDarkMode') === true;
    lines.push(`外观 ${dark ? '深色' : '浅色'} · 主题色 ${AppStorage.get<string>('themeColor') ?? '-'}`
      + ` · 顶栏 ${AppStorage.get<string>('barStyle') ?? '-'}`);
    lines.push(`沉浸 材质 ${AppStorage.get<boolean>('immersiveEffect') === true ? '开' : '关'}`
      + ` · 卡片材质 ${AppStorage.get<boolean>('cardMaterial') === true ? '开' : '关'}`
      + ` · 顶栏跟随隐藏 ${AppStorage.get<boolean>('topBarHide') === true ? '开' : '关'}`);
    lines.push(`语言 ${AppStorage.get<string>('langTag') ?? 'system'}`
      + ` · 日志开关 ${AppState.logEnabled ? '开' : '关'}${LogStore.collecting ? '' : '（已暂停收集）'}`);
    return lines.join('\n');
  }

  /** 冷启动写一条 ENV 日志：让日志页/导出文本自带环境上下文（内容同 envSummary）。
   *
   *  **不在 EntryAbility.onCreate 里调**：那时候 `DeviceForm` 还没 attach，窗口宽高都是 0，
   *  快照会写成「0×0vp」，等于把最关键的一栏永久写空。改由 `push()` 在第一条业务日志
   *  到来时自动补（那时已经进过界面，窗口和折叠态都测到了），并且一个会话只写一次。 */
  static snapshotEnv(): void {
    if (LogStore.envWritten || !LogStore.active()) {
      return;
    }
    // 先置位再写：log() → push() → snapshotEnv() 会重入，靠这个标志断开
    LogStore.envWritten = true;
    // 单行化：日志条目是一条一行落盘的，多行会把 session.log 的"每行一条 JSON"结构打散
    LogStore.log('日志调试', '环境快照', 'OK', LogStore.envSummary().replace(/\n/g, ' | '));
  }

  /** 两位补零（不用 String.padStart：各 ArkTS 版本支持度不一致，项目内统一手写） */
  private static pad2(n: number): string {
    return n < 10 ? `0${n}` : `${n}`;
  }

  private static now(): string {
    const d: Date = new Date();
    return `${LogStore.pad2(d.getHours())}:${LogStore.pad2(d.getMinutes())}:${LogStore.pad2(d.getSeconds())}`;
  }

  /** 日期 YY-MM-DD（time 只有时分秒，跨天日志靠这个区分） */
  private static today(): string {
    const d: Date = new Date();
    return `${LogStore.pad2(d.getFullYear() % 100)}-${LogStore.pad2(d.getMonth() + 1)}-${LogStore.pad2(d.getDate())}`;
  }

  /** 截取响应体片段（去空白压平，避免日志过长；页面预览用） */
  static bodyPreview(body: string): string {
    if (body.length === 0) {
      return '';
    }
    // 先截断再压平：几 MB 的响应体整段跑 /\s+/g 替换会明显卡主线程，
    // 而预览只需要开头 400 字。多截一段余量，避免压平后不足 400。
    const head: string = body.length > 2400 ? body.substring(0, 2400) : body;
    const flat: string = head.replace(/\s+/g, ' ').trim();
    if (flat.length <= LogStore.BODY_PREVIEW_LEN) {
      return flat;
    }
    return flat.substring(0, LogStore.BODY_PREVIEW_LEN) + '…';
  }

  /** 完整响应体（保留原始格式，仅超长截断；详情展开/导出用，不省略） */
  static limitFull(body: string): string {
    if (body.length <= LogStore.FULL_BODY_LEN) {
      return body;
    }
    return body.substring(0, LogStore.FULL_BODY_LEN) + '\n…[响应体过长，已截断至 20000 字符]';
  }

  /** 提取异常信息（name + code + message） */
  static errorOf(err: Object | undefined): string {
    if (err === undefined) {
      return '';
    }
    const e: Record<string, Object> = err as Record<string, Object>;
    const name: string = String(e['name'] ?? '');
    const code: string = String(e['code'] ?? '');
    const msg: string = String(e['message'] ?? '');
    const parts: string[] = [];
    if (name.length > 0 && name !== 'Error') {
      parts.push(name);
    }
    if (code.length > 0) {
      parts.push(`code=${code}`);
    }
    if (msg.length > 0) {
      parts.push(msg);
    }
    return parts.join(' ');
  }

  /**
   * 请求头摘要：只保留关键头，Cookie 打码。
   * @param header 完整请求头
   * @returns "User-Agent=xxx; Accept=xxx; ..."
   */
  static reqHeaderSummary(header: Record<string, string>): string {
    // Cookie 必须在候选里，否则下面那条 'Cookie=***' 分支永远走不到（历史 bug：从未真正打码过 Cookie）
    const keys: string[] = ['User-Agent', 'Accept', 'Content-Type', 'Referer', 'Cookie', 'X-Requested-With'];
    const out: string[] = [];
    for (const k of keys) {
      const v: string = header[k] ?? '';
      if (v.length === 0) {
        continue;
      }
      if (k === 'User-Agent') {
        out.push(`UA=${LogStore.shorten(v, 60)}`);
      } else if (k === 'Cookie') {
        out.push('Cookie=***');
      } else {
        out.push(`${k}=${LogStore.shorten(v, 40)}`);
      }
    }
    return out.join('; ');
  }

  /**
   * 响应头摘要：Content-Type / Content-Length / Server / Date。
   * @param headers 响应头对象（key 可能大小写混用）
   */
  static respHeaderSummary(headers: Object | undefined): string {
    if (headers === undefined) {
      return '';
    }
    const h: Record<string, Object> = headers as Record<string, Object>;
    const keys: string[] = ['content-type', 'Content-Type', 'content-length', 'Content-Length',
      'server', 'Server', 'date', 'Date'];
    const out: string[] = [];
    for (const k of keys) {
      const v: Object | undefined = h[k];
      if (v !== undefined && String(v).length > 0) {
        out.push(`${k}=${LogStore.shorten(String(v), 40)}`);
      }
    }
    return out.join('; ');
  }

  /** 表单参数脱敏摘要：密码/账号打码，其余保留 key=value */
  static paramsSummary(form: Record<string, string>, sensitive: string[] = []): string {
    const keys: string[] = Object.keys(form);
    const out: string[] = [];
    for (const k of keys) {
      const v: string = form[k];
      if (k === 'mm' || k === 'yhm' || k === 'password' || sensitive.indexOf(k) >= 0) {
        out.push(`${k}=***`);
      } else if (v.length > 0) {
        out.push(`${k}=${LogStore.shorten(v, 20)}`);
      }
    }
    return out.join(', ');
  }

  /** 截断字符串 */
  private static shorten(s: string, max: number): string {
    if (s.length <= max) {
      return s;
    }
    return s.substring(0, max) + '…';
  }

  /** 读取全部日志（快照） */
  static all(): LogEntry[] {
    return LogStore.logs.slice();
  }

  /** 清空日志 */
  static clear(): void {
    LogStore.logs = [];
    LogStore.clearDisk();
    LogStore.clearExtTrace();
    // 清空后允许重写一次环境快照：否则"清完之后新产生的那批日志"会永远缺环境头，
    // 而清空往往正是用户准备"重新复现一次问题"的时刻
    LogStore.envWritten = false;
  }

  /** 附件文件路径列表（导出 zip 用） */
  static attachmentsAll(): string[] {
    return LogStore.attachments;
  }

  /** 记录一个附件文件（图片等）：仅日志开启时收集；去重；上限 20 个防内存膨胀 */
  static addAttachment(path: string): void {
    if (!LogStore.enabled() || path.length === 0) {
      return;
    }
    if (LogStore.attachments.indexOf(path) >= 0) {
      return;
    }
    LogStore.attachments.push(path);
    if (LogStore.attachments.length > 20) {
      LogStore.attachments.splice(0, LogStore.attachments.length - 20);
    }
  }

  /** 清空附件（退出日志调试 / 清空日志时调用） */
  static clearAttachments(): void {
    LogStore.attachments = [];
  }

  /** 清空日志与附件（退出日志调试时调用） */
  static clearAll(): void {
    LogStore.clear();
    LogStore.clearAttachments();
  }

  // ─────────────────── 端 A2A 扩展进程的落盘轨迹 ───────────────────

  /**
   * 扩展进程轨迹文件路径（不存在返回空串）。
   *
   * 为什么日志导出必须带上它：`NjmuAgentExtAbility` 跑在**系统卡片/A2A 的独立进程**里，
   * 它写的 hilog 与 LogStore 一条都不在主进程的环形日志里。而「小艺转圈没反应」
   * 恰恰只能由扩展侧证明：到底是没被拉起、拉起后 server 为空、还是回了话却发不出去。
   * 不带这个文件，用户导出的日志永远只能证明「小艺发了请求」，证明不了「应用收到了没有」。
   */
  static extTracePath(): string {
    const c: common.Context | null = LogStore.ctx;
    if (c === null) {
      return '';
    }
    const p: string = `${c.filesDir}/${LogStore.DISK_DIR}/${LogStore.EXT_TRACE_FILE}`;
    try {
      return fileIo.accessSync(p) ? p : '';
    } catch (e) {
      return '';
    }
  }

  /** 导出时应一并打包的全部文件：扩展轨迹（若有）+ 用户收集的附件 */
  static exportFiles(): string[] {
    const out: string[] = [];
    const trace: string = LogStore.extTracePath();
    if (trace.length > 0) {
      out.push(trace);
    }
    const atts: string[] = LogStore.attachmentsAll();
    for (const a of atts) {
      if (out.indexOf(a) < 0) {
        out.push(a);
      }
    }
    return out;
  }

  /** 扩展轨迹的文本内容（导出抬头里附一份摘要用；读不出返回空串） */
  static extTraceText(): string {
    const p: string = LogStore.extTracePath();
    if (p.length === 0) {
      return '';
    }
    try {
      const size: number = fileIo.statSync(p).size;
      if (size <= 0) {
        return '';
      }
      // 只读尾部 64KB：轨迹是环形的，最新的永远在最后
      const start: number = size > 65536 ? size - 65536 : 0;
      const f = fileIo.openSync(p, fileIo.OpenMode.READ_ONLY);
      try {
        const buf: ArrayBuffer = new ArrayBuffer(size - start);
        const n: number = start > 0
          ? fileIo.readSync(f.fd, buf, { offset: start })
          : fileIo.readSync(f.fd, buf);
        return util.TextDecoder.create('utf-8', { ignoreBOM: true })
          .decodeToString(new Uint8Array(buf.slice(0, n)));
      } finally {
        fileIo.closeSync(f);
      }
    } catch (e) {
      return '';
    }
  }

  /** 删除扩展轨迹（清空日志时一并清，避免下次导出混入上一轮现场） */
  static clearExtTrace(): void {
    const p: string = LogStore.extTracePath();
    if (p.length === 0) {
      return;
    }
    try {
      fileIo.unlinkSync(p);
    } catch (e) {
      // ignore
    }
  }
}

/** 网络日志结构化选项 */
export interface LogOptions {
  method?: string;
  url?: string;
  status?: string;
  cost?: string;
  error?: string;
  reqHeaders?: string;
  respHeaders?: string;
  params?: string;
  body?: string;
  detail?: string;
}
