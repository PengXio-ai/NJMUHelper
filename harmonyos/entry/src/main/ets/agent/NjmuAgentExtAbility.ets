/**
 * 端 A2A 智能体服务（NjmuAgentExtAbility）
 *
 * 作用：让小艺在**不打开应用**的情况下，调用本应用内的查询能力回答问题。
 * 与意图框架（insightintents/JumpPageExecutor.ets）的分工：
 *   · 意图 = 小艺只会「帮用户开门」，页面里的数据用户自己看；
 *   · 端 A2A = 小艺把话交给**本文件**，我们读缓存后直接给出答案。
 *
 * 协议实现全部对齐 SDK 声明（不是博客）：
 *   AgentExtensionAbility  @kit.AbilityKit          API 24+
 *   createA2AServer/Server @kit.AgentFrameworkKit   API 26+
 * 生命周期：onCreate → onConnect →（onAuth）→ onData → onDisconnect → onDestroy
 *
 * 三个必须守住的前提（踩过就知道疼）：
 *  1. DataStore 是静态类，主进程注入的 ctx 在这里拿不到。**必须重新 init(this.context)**，
 *     否则超过 7KB 的大值（课表/成绩都在 kv_big 文件里）读出来全是空串 ——
 *     表现是"小艺说没有数据"，而不是报错，极难查。
 *  2. 本文件只在被小艺拉起时执行，**没有登录态、没有验证码通道**。
 *     所以这里永远不发网络请求，只读缓存；缓存没有就如实说没有。
 *  3. 任务必须以非 WORKING/SUBMITTED 的状态收尾，否则小艺侧会一直转圈。
 *
 * ── 2026-11-27 真机日志的第二轮结论（2.10.54） ─────────────────────────
 * 22:34~23:16 的 10 条请求**全部**停在 SUBMITTED，连一条 WORKING 都没有。
 * 而 2.10.52 已经加了「onConnect 补建 server」，装上后照样全挂 ⇒ 说明
 * **卡点不在 `createA2AServer` 是否成功**，而在别的环节。逐个排除后剩下三类：
 *   a) 扩展压根没被拉起（此时应用侧一行日志都不会有）；
 *   b) 拉起了但 `onData` 里 server 为空/已 stop ⇒ 静默丢弃；
 *   c) 拉起了、也回了话，但 `proxy.sendData` 抛错 ⇒ 同样表现为没回话。
 * 这三类**无法从外部区分**，所以本轮的核心不是再猜一次，而是
 * **让扩展自己留下可导出的证据**（AgentTrace 落盘 `filesDir/logs/agent_ext.log`）。
 * 同时把三个确定性的坑补掉（下面各方法的 ⚠⚠⚠ 注释）：
 *   · 断开不清 server ⇒ 下次连接复用「已 stop」的实例，start 无效且不报错；
 *   · onData/onAuth 遇 server 为空只打日志就 return ⇒ 请求必然悬挂；
 *   · 没有 want 缓存 ⇒ 只有 onCreate/onConnect 有机会重建，之后无法自救。
 */
import { AgentExtensionAbility, common, Want } from '@kit.AbilityKit';
import {
  createA2AServer, Message, Part, RequestContext, Role, Server, Task, TaskArtifactParam, TaskState, TaskStatus
} from '@kit.AgentFrameworkKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DataStore } from '../common/DataStore';
import { AgentQuery } from './AgentQuery';
import { AgentTrace } from './AgentTrace';

const TAG: string = 'NjmuAgent';
const DOMAIN: number = 0x0000;

/** A2A 方法名（SDK 声明里明确只有这三个 + 协议扩展指令） */
const M_EXECUTE: string = 'Execute';
const M_CANCEL: string = 'Cancel';
const M_PERCEPTION: string = 'PerceptionSuggest';

export default class NjmuAgentExtAbility extends AgentExtensionAbility {
  private server: Server | null = null;
  /** 最近一次拿到的 Want：onData/onAuth 里没有 want 参数，重建 server 只能靠它 */
  private lastWant: Want | null = null;
  /** 本进程内重建过几次（诊断用；异常增长说明 createA2AServer 一直在失败） */
  private rebuilds: number = 0;

  onCreate(want: Want): void {
    // ⚠ 先注入 Context：后面所有查询都依赖它定位 kv_big 目录
    try {
      DataStore.init(this.context);
      AgentTrace.attach(this.context);
      AgentTrace.boot(`onCreate pid拉起源=${AgentTrace.bootTime()}`);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'DataStore.init failed: %{public}s', JSON.stringify(e));
    }
    this.lastWant = want;
    // 能力卡是否存在直接决定 createA2AServer 的成败，先留证
    try {
      const card: common.AgentCard = this.context.agentCard;
      AgentTrace.event('CARD', card === undefined || card === null
        ? 'agentCard=空（能力卡没解析出来，后续 createA2AServer 必失败）'
        : `agentId=${card.agentId} ability=${card.appInfo.abilityName} skills=${card.skills.length}`);
    } catch (e) {
      AgentTrace.event('CARD', `读取 agentCard 抛错 ${AgentTraceErr(e as Object)}`);
    }
    this.ensureServer(want, 'onCreate');
  }

  /**
   * 连接建立：补建（或重建）+ start。
   *
   * ⚠⚠⚠ 这里必须能「重建」，不能只补「首次」。原实现 `ensureServer` 见 server 非空即返回，
   *   而 `onDisconnect` 只 `stop()` 不置空 ⇒ 第二次连接拿到的是一台**已 stop 的 server**，
   *   `start()` 不报错但也不工作，onMessage 收不到任何东西 —— 表现就是「问什么都没反应」。
   *   真机日志里 21:18 之后连续 7 条全挂，与此完全吻合。
   */
  onConnect(want: Want, proxy: common.AgentHostProxy): void {
    this.lastWant = want;
    this.ensureServer(want, 'onConnect');
    if (this.server === null) {
      AgentTrace.event('CONNECT', 'server 仍为空，本次连接的所有请求都会被拒绝');
      return;
    }
    try {
      this.server.start();
      AgentTrace.event('CONNECT', 'server started');
    } catch (e) {
      AgentTrace.event('CONNECT', `start 失败 ${AgentTraceErr(e as Object)} —— 置空待下次重建`);
      // ⚠ start 失败不能留着这台 server：它之后的 onMessage 极可能静默返回
      this.server = null;
    }
  }

  /**
   * 幂等重建：已有可用 server 且未 stop 过就直接用；否则按同样参数重建。
   * @param reason 调用来源（写进轨迹，用来判断「是哪条路径把 server 逼没了」）
   */
  private ensureServer(want: Want | null, reason: string): void {
    if (this.server !== null) {
      return;
    }
    const w: Want | null = want === null ? this.lastWant : want;
    this.lastWant = w;
    try {
      const card: common.AgentCard = this.context.agentCard;
      this.server = w === null
        ? createA2AServer(card, (method: string, context: RequestContext) => {
          this.handleTask(method, context);
        })
        : createA2AServer(card, (method: string, context: RequestContext) => {
          this.handleTask(method, context);
        }, w);
      this.rebuilds++;
      AgentTrace.event('SERVER', `created via ${reason} (第 ${this.rebuilds} 次)`);
    } catch (e) {
      this.server = null;
      AgentTrace.event('SERVER', `createA2AServer 失败 via ${reason} ${AgentTraceErr(e as Object)}`);
    }
  }

  /**
   * 密钥协商。**不能省**：不在这个回调里回传握手数据，小艺侧连接建立不起来，
   * 表现为「装好了但永远调不到」。
   *
   * ⚠⚠⚠ 原来 server 为空时直接 `authorize('')`。空握手 = 连接作废，
   *   而作废的连接之后每条消息都会被丢弃 —— 这正是「一条 WORKING 都没有」的成因之一。
   *   现在先尝试重建，实在建不起来才回空串（并留证）。
   */
  onAuth(proxy: common.AgentHostProxy, handshakeData: string): void {
    if (this.server === null) {
      this.ensureServer(null, 'onAuth');
    }
    if (this.server === null) {
      AgentTrace.event('AUTH', 'server 为空，只能回空握手（本次连接注定失败）');
      try {
        proxy.authorize('');
      } catch (e) {
        AgentTrace.event('AUTH', `authorize 空串也失败 ${AgentTraceErr(e as Object)}`);
      }
      return;
    }
    try {
      const reply: string = this.server.onAuth(handshakeData);
      proxy.authorize(reply);
      AgentTrace.event('AUTH', `authorize 成功 replyLen=${reply.length}`);
    } catch (e) {
      AgentTrace.event('AUTH', `auth 失败 ${AgentTraceErr(e as Object)}`);
    }
  }

  onData(proxy: common.AgentHostProxy, data: string): void {
    AgentTrace.event('DATA', `收到 ${data.length} 字节`);
    // ⚠⚠⚠ 空 server 时只打日志就 return = 请求 100% 悬挂。
    //   这里必须先自救一次，再决定是否放弃。
    if (this.server === null) {
      this.ensureServer(null, 'onData');
    }
    if (this.server === null) {
      AgentTrace.event('DATA', 'server 建不起来，本条请求无法回话（小艺会一直转圈）');
      return;
    }
    try {
      this.server.onMessage(data, (response: string) => {
        try {
          proxy.sendData(response);
          AgentTrace.event('SEND', `${response.length} 字节已交付 proxy`);
        } catch (e) {
          // ⚠ 这里是「应用侧一切正常、用户却看不到」的典型位点，必须留证
          AgentTrace.event('SEND', `proxy.sendData 失败 ${AgentTraceErr(e as Object)}`);
        }
      });
    } catch (e) {
      AgentTrace.event('DATA', `onMessage 抛错 ${AgentTraceErr(e as Object)}`);
    }
  }

  onDisconnect(want: Want, proxy: common.AgentHostProxy): void {
    try {
      this.server?.stop();
    } catch (e) {
      // 断开时 stop 失败不影响下次连接
    }
    // ⚠⚠⚠ 必须置空：留着这台已 stop 的实例，下次 onConnect 的 ensureServer 会误判
    //   「已有 server」而直接 start() 它，start 不报错、onMessage 也没反应。
    this.server = null;
    AgentTrace.event('DISCONNECT', 'server 已 stop 并置空');
  }

  onDestroy(): void {
    try {
      this.server?.stop();
    } catch (e) {
      // ignore
    }
    this.server = null;
    AgentTrace.event('DESTROY', `进程退出，累计重建 ${this.rebuilds} 次`);
  }

  /**
   * 任务处理：Execute（用户提问）/ PerceptionSuggest（小艺初始化取建议）/ Cancel。
   * 三者都必须在结束时把状态推到终态，否则任务悬挂。
   */
  private handleTask(method: string, context: RequestContext): void {
    const server: Server | null = this.server;
    if (server === null) {
      // ⚠ 到这里说明 onConnect/onData 的补建都失败了。此时**任务一定悬挂**，只能留证，
      //   没有 server 就没有任何回话通道。
      AgentTrace.event('TASK', `丢弃：server 为空 (method=${method})`);
      return;
    }
    const taskId: string = this.taskIdOf(context);
    if (taskId.length === 0) {
      AgentTrace.event('TASK', `丢弃：取不到 taskId (method=${method})`);
      return;
    }
    AgentTrace.event('TASK', `开始 ${method} task=${AgentTraceTail(taskId)}`);
    if (method === M_CANCEL) {
      this.finish(server, taskId, TaskState.CANCELED, '已取消。');
      return;
    }

    // ⚠⚠ 整段包 try：真机日志里出现过「收到 SUBMITTED 但再无 WORKING」的悬挂
    //   （93 条里 11 条）。`message()` 里的 `generateRandomUUID` 原来写在 try **外面**，
    //   一旦它抛错，整个 handleTask 直接崩，状态永远停在 SUBMITTED，小艺侧一直转圈。
    //   现在的纪律：**任何异常都必须落到 finish()**，宁可回一句出错，也不能悬挂。
    let answer: string = '';
    try {
      const working: TaskStatus = { state: TaskState.WORKING, message: this.message('正在读取本机缓存…') };
      server.updateStatus(taskId, working);
      AgentTrace.event('TASK', 'WORKING 已下发');

      // Execute 与 PerceptionSuggest 共用一条链路：读缓存 → 出话术
      // PerceptionSuggest 阶段用户还没提问，getUserInput 可能为空 → AgentQuery 返回能力说明
      let input: string = '';
      if (method !== M_PERCEPTION) {
        try {
          input = context.getUserInput();
        } catch (e) {
          AgentTrace.event('TASK', `getUserInput 抛错 ${AgentTraceErr(e as Object)}`);
          input = '';
        }
      }
      // ⚠ 只记长度与片段（片段受 log_enabled 控制），不无条件落用户原话
      AgentTrace.detail('ASK', `len=${input.length} 「${input}」`);
      const t0: number = Date.now();
      answer = AgentQuery.answer(input);
      AgentTrace.event('TASK', `answer 用时 ${Date.now() - t0}ms len=${answer.length}`);
      AgentTrace.detail('ANS', answer);
      if (answer.length === 0) {
        answer = '没有查到内容。';
      }

      const part: Part = { text: answer, mediaType: 'text/plain' };
      const parts: Part[] = [part];
      const artifact: TaskArtifactParam = { parts: parts, name: 'query-result' };
      server.addArtifact(taskId, artifact);
      AgentTrace.event('TASK', 'artifact 已下发');
    } catch (e) {
      AgentTrace.event('TASK', `handleTask 主体抛错 ${AgentTraceErr(e as Object)}`);
      if (answer.length === 0) {
        answer = '查询出错了。请打开南依助手确认数据正常后再试。';
      }
    }

    // 无条件收尾：无论上面是否抛错，都必须把状态推出 WORKING/SUBMITTED
    this.finish(server, taskId, TaskState.COMPLETED, answer);
  }

  /**
   * 取 taskId。
   * ⚠ 不只依赖 `getTaskId()`：真机上有过它返回 undefined 而 `getCurrentTask()` 有值的情况，
   *   单路径取不到就静默丢弃请求，用户侧表现为「问完没反应」。
   */
  private taskIdOf(context: RequestContext): string {
    try {
      const id: string | undefined = context.getTaskId();
      if (id !== undefined && id !== null && id.length > 0) {
        return id;
      }
    } catch (e) {
      // 继续走兜底
    }
    try {
      const task: Task | undefined = context.getCurrentTask();
      if (task !== undefined && task !== null && task.id !== undefined && task.id !== null) {
        return task.id;
      }
    } catch (e) {
      // 两条路都断了
    }
    return '';
  }

  private finish(server: Server, taskId: string, state: TaskState, text: string): void {
    try {
      const status: TaskStatus = { state: state, message: this.message(text) };
      server.updateStatus(taskId, status);
      AgentTrace.event('DONE', `终态=${state} task=${AgentTraceTail(taskId)}`);
    } catch (e) {
      AgentTrace.event('DONE', `收尾失败 ${AgentTraceErr(e as Object)} task=${AgentTraceTail(taskId)}`);
    }
  }

  /** 构造一条 agent 侧消息（messageId 必须是 UUID 格式） */
  private message(text: string): Message {
    const part: Part = { text: text, mediaType: 'text/plain' };
    const parts: Part[] = [part];
    const msg: Message = {
      messageId: util.generateRandomUUID(),
      role: Role.AGENT,
      parts: parts
    };
    return msg;
  }
}

/** 异常压成一行短串（轨迹文件里一行一条，不能带换行） */
function AgentTraceErr(e: Object | undefined): string {
  if (e === undefined || e === null) {
    return '?';
  }
  try {
    const o: Record<string, Object> = e as Record<string, Object>;
    const code: string = String(o['code'] ?? '');
    const msg: string = String(o['message'] ?? '');
    const s: string = (code.length > 0 ? `code=${code} ` : '') + msg;
    return s.replace(/\n/g, ' ').substring(0, 160);
  } catch (err) {
    return '?';
  }
}

/** taskId 后 8 位（够配对，又不把整串 UUID 铺满日志） */
function AgentTraceTail(taskId: string): string {
  return taskId.length > 8 ? taskId.substring(taskId.length - 8) : taskId;
}