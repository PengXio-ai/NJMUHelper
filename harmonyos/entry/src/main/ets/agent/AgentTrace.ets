/**
 * 端 A2A 扩展的**落盘轨迹**（AgentTrace）
 *
 * ── 为什么非要有这个文件 ────────────────────────────────────────────────
 * 「小艺一直转圈」这个症状有三种完全不同的成因，而它们的**外部表现一模一样**：
 *   ① 扩展根本没被拉起（能力卡没生效 / ability 名不对 / 平台快照过期）；
 *   ② 拉起了，但 `createA2AServer` 抛错 ⇒ onMessage 无处可去，请求静默丢弃；
 *   ③ 拉起了、也回了话，但话没送到小艺（authorize / sendData 链路）。
 *
 * 只用 hilog 是查不出来的：真机上 `hdc` 未必连得上，日志缓冲一滚就没了，
 * 而且用户导出「日志详情」时**扩展进程的 hilog 一条都带不出来** ——
 * 导出的是主进程的 LogStore，扩展跑在另一个进程里。
 *
 * 所以这里把关键节点**直接写进沙箱文件** `filesDir/logs/agent_ext.log`，
 * 由主进程的日志详情页在导出时一并打包。用户在真机上导一次日志，
 * 就能当场区分上面三种成因，不必再来一轮「猜—改—装—试」。
 *
 * ── 隐私：两级，默认不落用户原话 ────────────────────────────────────────
 *   event()  结构性事件（长度、状态、错误码），**永远写**，不含任何用户内容；
 *   detail() 句子片段/回答片段，**只在「日志调试」开启时写**。
 * 开关读的是与主进程同一个 preferences 键 `log_enabled`，跨进程可见，
 * 所以用户不必为了排查额外装一个特殊包。
 *
 * ── 容量 ───────────────────────────────────────────────────────────────
 *   192KB 封顶，超了只保留最后 300 行重写。绝不无限增长（磁盘是用户的）。
 *
 * ⚠ 本文件所有方法都**不许抛异常**：扩展进程里任何未捕获异常都会让
 *   当前这条请求悬挂，而悬挂正是我们要治的病。
 */
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DataStore } from '../common/DataStore';

const DOMAIN: number = 0x0000;
const TAG: string = 'NjmuAgentTrace';

export class AgentTrace {
  /** filesDir（attach 注入；为空则退化为只打 hilog） */
  private static dir: string = '';
  private static readonly SUB: string = 'logs';
  private static readonly FILE: string = 'agent_ext.log';
  /** 超过此大小就轮转 */
  private static readonly MAX_BYTES: number = 192 * 1024;
  /** 轮转后保留行数 */
  private static readonly KEEP_LINES: number = 300;
  /** detail 级文本的最大长度（句子/回答都截断，够定位就行） */
  private static readonly DETAIL_MAX: number = 120;
  /** 进程启动时刻：用来在首行标出「本进程第一次被拉起」 */
  private static bootedAt: string = '';

  /** 注入 Context（与 DataStore.init 同一处调用；扩展进程里必须重新注入） */
  static attach(ctx: common.Context): void {
    try {
      AgentTrace.dir = `${ctx.filesDir}/${AgentTrace.SUB}`;
    } catch (e) {
      AgentTrace.dir = '';
    }
    AgentTrace.bootedAt = AgentTrace.clock();
  }

  /** 轨迹文件绝对路径（未 attach 时返回空串） */
  static path(): string {
    if (AgentTrace.dir.length === 0) {
      return '';
    }
    return `${AgentTrace.dir}/${AgentTrace.FILE}`;
  }

  /** 是否允许写用户原话（跟随主进程「日志调试」开关，跨进程读同一个键） */
  private static textAllowed(): boolean {
    try {
      return DataStore.get('log_enabled') === '1';
    } catch (e) {
      return false;
    }
  }

  /**
   * 结构性事件：**永远写**。严禁传入用户原话、课名、成绩等任何内容，
   * 只允许传长度、状态字、错误码、耗时这类骨架信息。
   */
  static event(tag: string, text: string): void {
    AgentTrace.write(tag, text);
  }

  /** 内容级细节：仅在「日志调试」开启时写，超长截断 */
  static detail(tag: string, text: string): void {
    if (!AgentTrace.textAllowed()) {
      return;
    }
    const t: string = text.length > AgentTrace.DETAIL_MAX
      ? `${text.substring(0, AgentTrace.DETAIL_MAX)}…` : text;
    AgentTrace.write(tag, t);
  }

  /** 进程首行：标出本次被拉起的时间与是否首次 attach */
  static boot(note: string): void {
    AgentTrace.write('BOOT', note);
  }

  private static write(tag: string, text: string): void {
    // hilog 永远打一份：`hdc shell hilog -T NjmuAgentTrace` 能直接看
    hilog.info(DOMAIN, TAG, '%{public}s %{public}s', tag, text);
    const p: string = AgentTrace.path();
    if (p.length === 0) {
      return;
    }
    try {
      const line: string = `${AgentTrace.clock()} [${tag}] ${text}\n`;
      if (!fileIo.accessSync(AgentTrace.dir)) {
        fileIo.mkdirSync(AgentTrace.dir, true);
      }
      const f = fileIo.openSync(p, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.APPEND);
      try {
        fileIo.writeSync(f.fd, line);
      } finally {
        fileIo.closeSync(f);
      }
      if (fileIo.statSync(p).size > AgentTrace.MAX_BYTES) {
        AgentTrace.rotate(p);
      }
    } catch (e) {
      // 写盘失败只影响取证，绝不影响回答
    }
  }

  /** 只保留最后 KEEP_LINES 行（读全文 → TRUNC 重写，不用 tmp+rename） */
  private static rotate(p: string): void {
    try {
      const size: number = fileIo.statSync(p).size;
      const r = fileIo.openSync(p, fileIo.OpenMode.READ_ONLY);
      let text: string = '';
      try {
        const buf: ArrayBuffer = new ArrayBuffer(size);
        const n: number = fileIo.readSync(r.fd, buf);
        text = AgentTrace.decode(buf, n);
      } finally {
        fileIo.closeSync(r);
      }
      const all: string[] = text.split('\n');
      const keep: string[] = all.slice(Math.max(0, all.length - AgentTrace.KEEP_LINES));
      const w = fileIo.openSync(p, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(w.fd, keep.join('\n'));
      } finally {
        fileIo.closeSync(w);
      }
    } catch (e) {
      // 轮转失败下次再试
    }
  }

  /** ArrayBuffer → utf-8 串（不引 util，省一个 import 体积） */
  private static decode(buf: ArrayBuffer, len: number): string {
    try {
      const view: Uint8Array = new Uint8Array(buf.slice(0, len));
      let out: string = '';
      let i: number = 0;
      while (i < view.length) {
        const b: number = view[i];
        if (b < 0x80) {
          out += String.fromCharCode(b);
          i++;
        } else if (b < 0xE0 && i + 1 < view.length) {
          out += String.fromCharCode(((b & 0x1F) << 6) | (view[i + 1] & 0x3F));
          i += 2;
        } else if (i + 2 < view.length) {
          out += String.fromCharCode(((b & 0x0F) << 12) | ((view[i + 1] & 0x3F) << 6) | (view[i + 2] & 0x3F));
          i += 3;
        } else {
          break;
        }
      }
      return out;
    } catch (e) {
      return '';
    }
  }

  /** HH:mm:ss.SSS（带毫秒：判断「是不是 200ms 内就回了」需要精度） */
  private static clock(): string {
    const d: Date = new Date();
    return `${AgentTrace.p2(d.getHours())}:${AgentTrace.p2(d.getMinutes())}:${AgentTrace.p2(d.getSeconds())}.`
      + `${AgentTrace.p3(d.getMilliseconds())}`;
  }

  private static p2(n: number): string {
    return n < 10 ? `0${n}` : `${n}`;
  }

  private static p3(n: number): string {
    if (n < 10) {
      return `00${n}`;
    }
    return n < 100 ? `0${n}` : `${n}`;
  }

  /** 进程启动时刻（首行标注用） */
  static bootTime(): string {
    return AgentTrace.bootedAt;
  }

  /** 清空轨迹文件（日志详情页「清空日志」时调用） */
  static clear(): void {
    const p: string = AgentTrace.path();
    if (p.length === 0) {
      return;
    }
    try {
      if (fileIo.accessSync(p)) {
        fileIo.unlinkSync(p);
      }
    } catch (e) {
      // ignore
    }
  }
}