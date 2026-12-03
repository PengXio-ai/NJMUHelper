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
import { forget as memoForget } from './AgentMemo';
import { openingText } from './AgentNav';
import { AgentQuery } from './AgentQuery';
import { AgentTrace } from './AgentTrace';

const TAG: string = 'NjmuAgent';
const DOMAIN: number = 0x0000;

/** A2A 方法名（SDK 声明里明确有这四个） */
const M_EXECUTE: string = 'Execute';
const M_CANCEL: string = 'Cancel';
const M_PERCEPTION: string = 'PerceptionSuggest';
/**
 * 开场白：小艺在初始化期间调用，取「用户还没说话时先显示的那句话」。
 *
 * ⚠⚠ 这一条原来根本没处理 —— 它落进 Execute 的链路，`getUserInput()` 是空串，
 *   于是被当成「空输入」返回**15 条的能力长清单**。用户打开对话框第一眼看到的就是
 *   一篇目录，观感就是「这助手在念稿子」。审核侧同样会把它当成答非所问。
 */
const M_OPENING: string = 'GetOpening';

/**
 * 单轮耗时预算（《端 A2A 优化规范》§3.4）。
 *
 * ⚠ 与本项目的真实形态有关，别照抄文档的字面意思：
 *   文档预设「推理 20s」，而这里的 `AgentQuery.answer` 是**同步纯函数**，
 *   正常 5~80ms 就返回（读缓存 + 拼模板）。真跑到 8s 以上只有一个原因：
 *   同步 IO 卡住了（大 JSON 解析 / 闪存抖动 / 主进程正在整表重写）。
 *   所以这两个阈值的用途是**取证 + 降速告警**，不是中断 ——
 *   同步代码没法从外面掐断，硬写一个 `setTimeout` 也只是给用户一句
 *   「超时了」把已经算出来的答案扔了，负价值。
 *   唯一会真的判 FAILED 的情形：超过总预算**且一条答案都没拿到**。
 */
const BUDGET_WARN_MS: number = 8000;
const BUDGET_FAIL_MS: number = 20000;

/** 幂等表存活时间：对齐 §2.2「会话池闲置 300s 销毁」 */
const IDEM_TTL_MS: number = 300 * 1000;
/** 幂等表最多留几条（扩展进程是短命的，超过就丢最旧） */
const IDEM_MAX: number = 16;

/**
 * 幂等条目：同一条消息被投递两次时直接回放，不重跑查询。
 *
 * 为什么键里要有 `taskId` 而不是只放输入指纹：
 *   用户在同一个对话窗里**真的可以连问两遍同一句**（"今天有什么课"问两遍很正常），
 *   那是两个不同 task，必须各答各的。只有「同一个 task 内同一个输入再来一次」
 *   才是 IPC 重传。混在一起做会导致第二次追问被当成重传、直接回放旧答案。
 */
interface IdemEntry {
  key: string;
  text: string;
  at: number;
}

export default class NjmuAgentExtAbility extends AgentExtensionAbility {
  private server: Server | null = null;
  /** 最近一次拿到的 Want：onData/onAuth 里没有 want 参数，重建 server 只能靠它 */
  private lastWant: Want | null = null;
  /** 本进程内重建过几次（诊断用；异常增长说明 createA2AServer 一直在失败） */
  private rebuilds: number = 0;
  /** 幂等表（进程内即可：重传必然发生在同一次连接里） */
  private idem: IdemEntry[] = [];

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
    // §2.2：销毁时必须把会话池与幂等表一起放掉，不能靠 GC 等到进程回收
    this.idem = [];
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

    // ⚠⚠ 会话 id 必须**先于** Cancel 分支取到：
    //   §3.1 要求「收到 Cancel 立即终止并释放资源」，而本项目的“资源”就是
    //   `AgentMemo` 里那条会话语境。原来 Cancel 在取 ctxId 之前就 return 了，
    //   于是用户点取消之后，下一句「那明天呢」还会接着**被取消那轮**的意图答 —— 张冠李戴。
    const ctxId: string = this.ctxIdOf(context);

    if (method === M_CANCEL) {
      if (ctxId.length > 0) {
        memoForget(ctxId);
        AgentTrace.event('CANCEL', `已清空会话语境 ctx=${AgentTraceTail(ctxId)}`);
      }
      this.idemDropTask(taskId);
      AgentTrace.event('STATE', `CANCELED task=${AgentTraceTail(taskId)}`);
      this.finish(server, taskId, TaskState.CANCELED, '已取消。');
      return;
    }

    // ── 开场白 / 感知建议：用户还没提问 ──
    // ⚠ 这两个方法拿不到用户输入，必须走各自的话术，不能混进下面的查询链路
    //   （混进去 = 空输入 = 15 条能力长清单，第一屏劝退）。
    if (method === M_OPENING || method === M_PERCEPTION) {
      AgentTrace.event('TASK', `${method} task=${AgentTraceTail(taskId)}`);
      this.deliver(server, taskId, openingText(), 0);
      return;
    }

    // ⚠⚠ 整段包 try：真机日志里出现过「收到 SUBMITTED 但再无 WORKING」的悬挂
    //   （93 条里 11 条）。`message()` 里的 `generateRandomUUID` 原来写在 try **外面**，
    //   一旦它抛错，整个 handleTask 直接崩，状态永远停在 SUBMITTED，小艺侧一直转圈。
    //   现在的纪律：**任何异常都必须落到 finish()**，宁可回一句出错，也不能悬挂。
    let answer: string = '';
    const t0: number = Date.now();
    try {
      const working: TaskStatus = { state: TaskState.WORKING, message: this.message('正在读取本机缓存…') };
      server.updateStatus(taskId, working);
      AgentTrace.event('STATE', `WORKING task=${AgentTraceTail(taskId)}`);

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
      AgentTrace.detail('CTX', `ctx=${AgentTraceTail(ctxId)}`);
      // ⚠ 只记长度与片段（片段受 log_enabled 控制），不无条件落用户原话
      AgentTrace.detail('ASK', `len=${input.length} 「${input}」`);

      // ── 幂等（§3.3）：同 task + 同输入再来一次 = IPC 重传，直接回放 ──
      const idemKey: string = idemKeyOf(taskId, method, input);
      const cached: string = this.idemGet(idemKey);
      if (cached.length > 0) {
        AgentTrace.event('IDEM', `hit task=${AgentTraceTail(taskId)} 回放 ${cached.length} 字`);
        // ⚠⚠⚠ 回放必须**走同一条交付路径**（artifact + 终态）。
        //   原来这里只 finish(COMPLETED)，没发 artifact —— 状态是"已完成"，界面却一个字都没有，
        //   看起来就是「问了不出答复」。IPC 重传越频繁，这个坑越显眼。
        this.deliver(server, taskId, cached, Date.now() - t0);
        return;
      }

      answer = AgentQuery.answer(input, ctxId);
      // ⚠ 这一行必须带 task 尾号：`agent_metrics.py` 靠它把耗时归到具体任务上。
      //   只写「answer 用时 Xms」的话，多任务交织时无法配对，指标报表里的 P50/P95 全是 0。
      AgentTrace.event('TASK', `answer 用时 ${Date.now() - t0}ms len=${answer.length} task=${AgentTraceTail(taskId)}`);
      // 自检结论（§5.1 审查校验器 / §10.1 幻觉率口径）：pass 或规则码
      const codes: string = AgentQuery.verifyCodes();
      AgentTrace.event('VERIFY', codes.length > 0 ? codes : 'pass');
      AgentTrace.detail('ANS', answer);
      if (answer.length === 0) {
        answer = '没有查到内容。';
      }
      this.idemPut(idemKey, answer);
    } catch (e) {
      AgentTrace.event('TASK', `handleTask 主体抛错 ${AgentTraceErr(e as Object)}`);
      if (answer.length === 0) {
        answer = '查询出错了。请打开南依助手确认数据正常后再试。';
      }
    }

    // ── 耗时预算（§3.4）──
    // ⚠ 只有「超预算且一句话都没算出来」才判 FAILED：答案已经在手里还丢掉，是负价值。
    const dur: number = Date.now() - t0;
    if (answer.length === 0 && dur > BUDGET_FAIL_MS) {
      AgentTrace.event('BUDGET', `FAILED dur=${dur}ms 超总预算 ${BUDGET_FAIL_MS}ms 且无答案`);
      this.finish(server, taskId, TaskState.FAILED, '当前任务执行超时，请简化重试。');
      return;
    }
    if (dur > BUDGET_WARN_MS) {
      AgentTrace.event('BUDGET', `慢 dur=${dur}ms 超单轮预算 ${BUDGET_WARN_MS}ms（数据同步中？）`);
    }

    // 无条件收尾：artifact（答案正文）+ 终态，二者必须成对
    this.deliver(server, taskId, answer, dur);
  }

  /**
   * 交付一次答复：`addArtifact`（答案正文）+ `updateStatus`（终态）。
   *
   * ⚠⚠⚠ 这两步必须**成对**出现，且顺序是 artifact 在前。SDK 注释原文：
   *   "The agent should read necessary information from the context, update task status with
   *    `updateStatus` and return artifact with `addArtifact`. **Once the status is updated to a
   *    state that is not WORKING or SUBMITTED, this execution is considered complete.**"
   *   一旦状态被推到终态，这一次执行就算结束了 —— 之后再补 artifact 平台多半不收。
   *   反过来只发 artifact 不改状态，用户侧会一直转圈等结果。
   *
   *   所以「正常答复 / 幂等回放 / 异常兜底」三条路径全部走这里，不允许各写一套。
   *   之前幂等分支只 `finish(COMPLETED)` 不 `addArtifact`，状态是"已完成"、界面一个字都没有，
   *   看起来就是「问了不出答复」。
   *
   * ⚠ `artifactId` 必须显式给 GUID。声明里它是 `artifactId?: string` 可选，
   *   但平台按 GUID 做去重与引用；缺省时若 SDK 内部生成失败，artifact 会被静默丢弃，
   *   现象恰好是「有状态、没内容」。
   * ⚠ `lastChunk: true` 显式声明「一次发完」。默认 false 是留给分片流的，
   *   一次性答复不置 true，有的客户端会认为还有后续，一直等。
   */
  private deliver(server: Server, taskId: string, text: string, durMs: number): void {
    const body: string = text.length > 0 ? text : '没有查到内容。';
    try {
      const part: Part = { text: body, mediaType: 'text/plain' };
      const parts: Part[] = [part];
      const artifact: TaskArtifactParam = {
        artifactId: util.generateRandomUUID(),
        parts: parts,
        name: 'query-result',
        lastChunk: true
      };
      server.addArtifact(taskId, artifact);
      AgentTrace.event('TASK', `artifact 已下发 ${body.length} 字 task=${AgentTraceTail(taskId)}`);
    } catch (e) {
      // ⚠ 发不出去也不能就此放弃：终态的 message 里还带一份正文，
      //   平台至少能把这句话显示出来。这一步失败才是真正的「不出答复」。
      AgentTrace.event('TASK', `addArtifact 失败 ${AgentTraceErr(e as Object)} task=${AgentTraceTail(taskId)}`);
    }
    AgentTrace.event('DELIVER', `dur=${durMs}ms len=${body.length} task=${AgentTraceTail(taskId)}`);
    this.finish(server, taskId, TaskState.COMPLETED, body);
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
      // 统一用 STATE 标签：§3.1 要求「每一次状态变更都留痕」，指标脚本按这个标签统计终态分布
      AgentTrace.event('STATE', `终态=${state} task=${AgentTraceTail(taskId)}`);
    } catch (e) {
      AgentTrace.event('STATE', `收尾失败 ${AgentTraceErr(e as Object)} task=${AgentTraceTail(taskId)}`);
    }
  }

  /**
   * 取会话 id。
   *
   * ⚠ 只在**同一对话窗**内稳定（小艺侧一整段对话是同一个 UUID，2026-11-28 日志实证）。
   *   取不到就返回空串：承接功能失效，其余一切照常 —— 不能因为拿不到 id 就丢请求。
   */
  private ctxIdOf(context: RequestContext): string {
    try {
      const cid: string | undefined = context.getContextId();
      if (cid !== undefined && cid !== null && cid.length > 0) {
        return cid;
      }
    } catch (e) {
      AgentTrace.event('TASK', `getContextId 抛错 ${AgentTraceErr(e as Object)}`);
    }
    return '';
  }

  // ────────────────────────── 幂等（§3.3） ──────────────────────────

  /** 命中返回上次的答复；没有 / 已过期返回空串 */
  private idemGet(key: string): string {
    const now: number = Date.now();
    for (let i: number = this.idem.length - 1; i >= 0; i--) {
      const e: IdemEntry = this.idem[i];
      if (now - e.at > IDEM_TTL_MS) {
        this.idem.splice(i, 1);
        continue;
      }
      if (e.key === key) {
        return e.text;
      }
    }
    return '';
  }

  private idemPut(key: string, text: string): void {
    // 空答复不缓存：下一次应当**重试**，而不是把"没有内容"回放出去
    if (text.length === 0) {
      return;
    }
    const now: number = Date.now();
    for (let i: number = this.idem.length - 1; i >= 0; i--) {
      if (now - this.idem[i].at > IDEM_TTL_MS || this.idem[i].key === key) {
        this.idem.splice(i, 1);
      }
    }
    const e: IdemEntry = { key: key, text: text, at: now };
    this.idem.push(e);
    while (this.idem.length > IDEM_MAX) {
      this.idem.shift();
    }
  }

  /** 取消 / 重开一个 task 时清掉它的回放条目，别把已取消的答案回给下一次 */
  private idemDropTask(taskId: string): void {
    for (let i: number = this.idem.length - 1; i >= 0; i--) {
      if (this.idem[i].key.indexOf(`${taskId}|`) === 0) {
        this.idem.splice(i, 1);
      }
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

/**
 * 幂等键：`taskId | method | 长度 | 滚动 hash`。
 *
 * ⚠ 必须带 taskId：同一对话窗里用户**真的会**连问两遍同一句（「今天有什么课」问两次），
 *   那是两个 task，各答各的。只有同 task 同输入再来一次才是 IPC 重传。
 * ⚠ 长度也进键：hash 只有 ~1e9 空间，加长度能让「同长度不同句」的碰撞再降一档。
 */
function idemKeyOf(taskId: string, method: string, input: string): string {
  return `${taskId}|${method}|${input.length}|${hashOf(input)}`;
}

/**
 * 31 进制滚动 hash → base36。
 *
 * ⚠ 不用 FNV-1a：`0x811c9dc5 * 0x01000193 ≈ 3.6e16` 超过 double 的 2^53 精度，
 *   JS/ArkTS 里乘出来是**被截断过的**值，不同输入更容易撞。取模版没有这个问题。
 */
function hashOf(s: string): string {
  let h: number = 5381;
  for (let i: number = 0; i < s.length; i++) {
    h = (h * 31 + s.charCodeAt(i)) % 1000000007;
  }
  return h.toString(36);
}