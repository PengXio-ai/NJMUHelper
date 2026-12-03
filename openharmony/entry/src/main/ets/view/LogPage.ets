/**
 * 日志详情页（Navigation 二级页）——展示 log 调试模式收集的功能使用日志与联网反馈
 *  - 标题栏右上角：收集开关（暂停/继续收集）+ 清空按钮
 *  - 操作栏（标题栏下方常驻）：时间排序（最新/最旧）+ 全部导出 / 多选导出（原地切换）
 *  - 分类：Tabs 左右滑动切换（全部 + 各模块），分类条全宽无黑区
 *  - 日志卡片：模块色块 + 结果徽章 + 动作 + 时间；点击展开完整详情
 *  - 详情含：Method / URL / HTTP / 耗时 / 请求头 / 响应头 / 参数 / 异常 / 响应片段
 *  - 长按进入多选导出（导出栏原地切换为 已选 N 条/取消/导出选中）
 */
import { fileIo, picker } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import zlib from '@ohos.zlib';
import { AppState } from '../common/AppState';
import { LogStore, LogEntry } from '../common/LogStore';
import { PageHeader } from './common/UiKit';
import { GlassMaterial } from '../common/GlassMaterial';
import { Theme } from '../common/ThemeUtil';
// 沉浸光感：日志卡片走 MaterialCard（含长按多选），操作栏胶囊按钮走 MaterialButton，
// 分类筛选 chip 走「MaterialCardLayer 承载层 + 文字」（不用 MaterialButton：其内部 Stack 的 onClick
// 会吃掉 Tabs 分类条自身的点击）
import { MaterialCard } from './common/MaterialCard';
import { MaterialButton } from './common/MaterialButton';
import { MaterialCardLayer } from './common/MaterialCarrier';
import { DissolveBurst } from './common/DissolveBurst';
import { isApi26OrAbove, materialActive } from '../common/SystemMaterial';
import { AppearanceStore } from '../common/AppearanceStore';
import { T } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';

@Component
export struct LogPage {
  /** 深浅色订阅：Theme.colorOf 内部读 AppStorage 不登记响应式依赖，必须声明本字段才能重绘 */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 灰字广播订阅：颜色表达式需传 this.grayTick 才登记响应式依赖（否则改色不实时刷新） */
  @StorageProp('grayTick') grayTick: number = 0;
  /** 内嵌模式（登录页直接展示，不依赖 Navigation 栈）：为 true 时用普通容器包裹、返回走回调 */
  @Prop embedded: boolean = false;
  /** 内嵌模式下的返回回调（embedded=true 时使用；Navigation 模式忽略） */
  onBackCallback: () => void = () => {
  };
  /** 沉浸光感：按钮磨砂背景随该开关（与其它按钮质感统一） */
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  /** 响应式依赖：玻璃/灰字设置变化时触发本页重渲染（取值经 GlassMaterial 静态方法读取） */
  @StorageProp('glassStrength') glassStrength: number = 70;
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /** 主题色订阅（筛选胶囊的选中实底走 Theme.colorOf；深色模式下自动取深色档） */
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 日志列表（全量） */
  @State logs: LogEntry[] = [];
  /** 收集开关状态（@StorageProp 同步 LogStore.collecting 对应 UI） */
  @State collecting: boolean = true;
  /** 当前筛选的模块 index（对应 moduleList） */
  @State filterIdx: number = 0;
  /** 关键字搜索（匹配模块/动作/结果/URL/参数/详情/响应体预览，忽略大小写） */
  @State keyword: string = '';
  /** 时间排序：true=最新在前（倒序），false=最旧在前（正序） */
  @State sortDesc: boolean = true;
  /**
   * 只看异常：日志里真正要看的永远是那几条红的，其余是噪声。
   * 关掉日志后重进页面不保留（一次性视图，不落盘）。
   */
  @State onlyErr: boolean = false;
  /** 展开查看详情的日志索引集合（数组模拟） */
  @State expanded: number[] = [];
  /** 是否处于多选导出模式 */
  @State selecting: boolean = false;
  /** 已勾选导出的日志索引集合（数组模拟） */
  @State selectedIdx: number[] = [];
  /** 清空粒子消散触发序号：确认清空后自增，驱动 DissolveBurst 重播爆散 */
  @State burstSeq: number = 0;

  aboutToAppear(): void {
    this.refresh();
  }

  /** 重新读取日志 */
  private refresh(): void {
    this.logs = LogStore.all();
    this.collecting = LogStore.collecting;
    this.expanded = [];
    this.selectedIdx = [];
    this.selecting = false;
    // 日志被清空 / 换了一批后分类可能变少：把越界的选中分类拉回「全部」，
    // 否则 Tabs 的受控 index 指向不存在的 tab，页面会整块空白
    this.ensureDerived();
    if (this.filterIdx >= this.memoModules.length) {
      this.filterIdx = 0;
    }
  }

  // ── 列表派生数据缓存（2.5.5 性能）────────────────────────────────────────
  // 原写法每处派生都重新遍历全量：currentFilter→moduleList 去重 O(n)，
  // visibleLogs / visibleIndexes 各自 O(n)，而 getRealIndex 被每个日志卡调用 8 次、
  // 每次又整份重建索引 → 500 条日志单帧约 200 万次循环（O(n²) 灾难）。
  // 现在按 (logs 引用, 筛选, 排序) 三键失效，一次算出「可见列表 + 原始索引表」，
  // 卡片内查表 O(1)。logs 只有 refresh() 一处整体赋值，引用比较可靠。
  private memoLogsRef: LogEntry[] | null = null;
  private memoFilterIdx: number = -1;
  private memoSortDesc: boolean = true;
  private memoKeyword: string = '';
  /** 「只看异常」也是缓存键：只改其它键会在开关翻转后继续返回上一次的可见列表 */
  private memoOnlyErr: boolean = false;
  /** 语言版本也进缓存键：模块名是 T() 出来的，切语言后不失效就会留着旧语言 */
  private memoLangRev: number = -1;
  private memoModules: string[] = [];
  private memoVis: LogEntry[] = [];
  private memoIdx: number[] = [];

  /** 派生数据一次性对齐（幂等；键没变时零开销） */
  private ensureDerived(): void {
    if (this.memoLogsRef === this.logs
      && this.memoFilterIdx === this.filterIdx
      && this.memoSortDesc === this.sortDesc
      && this.memoKeyword === this.keyword
      && this.memoOnlyErr === this.onlyErr
      && this.memoLangRev === this.langRev) {
      return;
    }
    // ① 模块列表（只在 logs 换引用或语言切换时才算）
    if (this.memoLogsRef !== this.logs || this.memoLangRev !== this.langRev) {
      this.memoModules = LogPage.buildModules(this.logs);
    }
    const f: string = this.memoModules[this.filterIdx] ?? '';
    // 「全部」按序号判断，**不能**跟模块名比字符串：英文界面下首项是 "All"，
    // 与 '全部' 永远不等，会把整个日志页筛成空白（历史 bug）
    const all: boolean = this.filterIdx <= 0;
    const kw: string = this.keyword.trim().toLowerCase();
    // ② 可见列表 + 索引表一次遍历同时产出
    const vis: LogEntry[] = [];
    const idx: number[] = [];
    const n: number = this.logs.length;
    for (let k = 0; k < n; k++) {
      const i: number = this.sortDesc ? n - 1 - k : k; // 倒序=最新在前，正序=最早在前
      const log: LogEntry = this.logs[i];
      if (!all && log.module !== f) {
        continue;
      }
      if (kw.length > 0 && !LogPage.matchKw(log, kw)) {
        continue;
      }
      if (this.onlyErr && !LogStore.bad(log)) {
        continue;
      }
      vis.push(log);
      idx.push(i);
    }
    this.memoLogsRef = this.logs;
    this.memoFilterIdx = this.filterIdx;
    this.memoSortDesc = this.sortDesc;
    this.memoKeyword = this.keyword;
    this.memoOnlyErr = this.onlyErr;
    this.memoLangRev = this.langRev;
    this.memoVis = vis;
    this.memoIdx = idx;
  }

  /** 关键字命中判定（模块/动作/结果/URL/状态/参数/详情/异常/响应体预览） */
  private static matchKw(log: LogEntry, kw: string): boolean {
    const fields: string[] = [log.module, log.action, log.result, log.url,
      log.status, log.params, log.detail, log.error, log.bodyPreview];
    for (const s of fields) {
      if (s.length > 0 && s.toLowerCase().indexOf(kw) >= 0) {
        return true;
      }
    }
    return false;
  }

  /** 当前筛选的模块名 */
  private currentFilter(): string {
    this.ensureDerived();
    return this.memoModules[this.filterIdx] ?? T('全部');
  }

  /** 筛选后的可见日志（按时间排序），缓存命中时直接返回同一数组引用 */
  private visibleLogs(): LogEntry[] {
    this.ensureDerived();
    return this.memoVis;
  }

  /** 获取可见日志的原始索引（查表 O(1)） */
  private getRealIndex(visIdx: number): number {
    this.ensureDerived();
    return this.memoIdx[visIdx];
  }

  /** 模块列表（去重 + 固定顺序）；纯函数，供缓存调用 */
  private static buildModules(logs: LogEntry[]): string[] {
    const order: string[] = [T('网络'), T('登录'), T('课表'), T('成绩'), T('考试'), '新闻', T('学业'), T('日志调试')];
    const seen: string[] = [];
    for (const log of logs) {
      if (seen.indexOf(log.module) < 0 && log.module.length > 0) {
        seen.push(log.module);
      }
    }
    const out: string[] = [T('全部')];
    for (const m of order) {
      if (seen.indexOf(m) >= 0) {
        out.push(m);
      }
    }
    for (const m of seen) {
      if (out.indexOf(m) < 0) {
        out.push(m);
      }
    }
    return out;
  }

  /** 模块列表（缓存版）：筛选条与弹层共用，不再每次遍历 logs 去重 */
  private moduleList(): string[] {
    this.ensureDerived();
    return this.memoModules;
  }

  /** 收集开关切换 */
  private toggleCollecting(on: boolean): void {
    LogStore.collecting = on;
    this.collecting = on;
    this.getUIContext().getPromptAction().showToast({ message: on ? '已恢复收集' : '已暂停收集' });
  }

  /** 切换时间排序（最新在前 / 最旧在前） */
  private toggleSort(): void {
    this.sortDesc = !this.sortDesc;
    this.expanded = [];
  }

  /** 清空日志（标题栏右上角） */
  private clearLogs(): void {
    this.getUIContext().getPromptAction().showDialog({
      title: '清空日志',
      message: '确定清空全部日志记录吗？',
      buttons: [
        { text: T('取消'), color: $r('app.color.text_secondary') },
        { text: T('清空'), color: '#DB5252', primary: true }
      ]
    }).then((res) => {
      if (res.index === 1) {
        // 先播粒子消散（页面中心爆开主题色粒子），320ms 后真正清空——视觉上「日志随粒子散去」
        this.burstSeq++;
        setTimeout(() => {
          LogStore.clearAll(); // 清空日志与附件（图片等文件）
          this.refresh();
          this.getUIContext().getPromptAction().showToast({ message: '日志已清空' });
        }, 320);
      }
    });
  }

  /** 点击日志：切换展开详情（带动画过渡）；多选模式下切换勾选（index 为原始索引） */
  private tapLog(index: number): void {
    if (this.selecting) {
      this.toggleSelected(index);
      return;
    }
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      const pos: number = this.expanded.indexOf(index);
      if (pos >= 0) {
        this.expanded.splice(pos, 1);
      } else {
        this.expanded.push(index);
      }
      this.expanded = this.expanded.slice();
    });
  }

  /** 长按日志：进入多选模式并勾选该项 */
  private longPressLog(index: number): void {
    if (!this.selecting) {
      this.selecting = true;
      this.selectedIdx = [];
    }
    this.toggleSelected(index);
  }

  /** 切换勾选状态（数组模拟集合） */
  private toggleSelected(index: number): void {
    const pos: number = this.selectedIdx.indexOf(index);
    if (pos >= 0) {
      this.selectedIdx.splice(pos, 1);
    } else {
      this.selectedIdx.push(index);
    }
    this.selectedIdx = this.selectedIdx.slice();
  }

  /** 退出多选模式 */
  private exitSelect(): void {
    this.selecting = false;
    this.selectedIdx = [];
  }

  /**
   * 结果是否异常/失败（红色徽章 + 「仅异常」筛选）。
   * 一律委托 `LogStore.bad()`：本页早先自己抄了一份只看 result 三个词的判定，
   * 于是「result=OK 但 error 有内容」「HTTP 500 但业务没抛错」这两类会**显示绿色徽章、
   * 又被「仅异常」筛出来**，同一行里两个信号互相打脸。口径只能有一处。
   */
  private isBad(log: LogEntry): boolean {
    return LogStore.bad(log);
  }

  /** 模块标签色块背景（按模块名取固定色） */
  private moduleColor(module: string): string {
    const m: string = module;
    if (m.indexOf('登录') >= 0) {
      return '#2C5FA8';
    }
    if (m.indexOf('课表') >= 0) {
      return '#1C7A52';
    }
    if (m.indexOf('考试') >= 0) {
      return '#A75E17';
    }
    if (m.indexOf('成绩') >= 0) {
      return '#653BAF';
    }
    if (m.indexOf('新闻') >= 0) {
      return '#A93A4E';
    }
    if (m.indexOf('网络') >= 0) {
      return '#177178';
    }
    if (m.indexOf('学业') >= 0) {
      return '#846311';
    }
    if (m.indexOf('通知') >= 0) {
      return '#2F855A';
    }
    if (m.indexOf('校历') >= 0) {
      return '#B7791F';
    }
    return '#49546A';
  }

  /** 单条日志 → 文本（导出用，结构化多行） */
  private entryToText(log: LogEntry): string {
    // 带上日期：time 只有时分秒，跨天日志导出后无法归位到具体哪天
    const stamp: string = log.date.length > 0 ? `${log.date} ${log.time}` : log.time;
    let out: string = `[${stamp}] [${log.module}] ${log.action} — ${log.result}\n`;
    if (log.method.length > 0) {
      out += `Method: ${log.method}\n`;
    }
    if (log.url.length > 0) {
      out += `URL: ${log.url}\n`;
    }
    if (log.status.length > 0) {
      out += `HTTP: ${log.status}\n`;
    }
    if (log.cost.length > 0) {
      out += `耗时: ${log.cost}\n`;
    }
    if (log.error.length > 0) {
      out += `异常: ${log.error}\n`;
    }
    if (log.reqHeaders.length > 0) {
      out += `请求头: ${log.reqHeaders}\n`;
    }
    if (log.respHeaders.length > 0) {
      out += `响应头: ${log.respHeaders}\n`;
    }
    if (log.params.length > 0) {
      out += `参数: ${log.params}\n`;
    }
    if (log.detail.length > 0) {
      out += `详情: ${log.detail}\n`;
    }
    if (log.bodyPreview.length > 0 || log.fullBody.length > 0) {
      out += `响应体: ${log.fullBody.length > 0 ? log.fullBody : log.bodyPreview}\n`;
    }
    return out;
  }

  /** 导出文本的抬头：条数统计 + 环境快照 + 异常聚合。
   *
   *  以前只有一行「共 N 条」——拿到这份文本的人（包括 AI）第一件事是反问
   *  「什么版本、什么机型、深色还是浅色、是不是折叠态」，而这些信息一条网络日志都不会带。
   *  现在把环境钉在开头，异常按「模块/动作」聚合成一行摘要，
   *  一眼就能看出「是同一个接口连错 20 次」还是「20 个不同地方各错一次」。 */
  private exportHeading(title: string, count: number, logs: LogEntry[]): string {
    let out: string = `${title} ${new Date().toLocaleString()}\n共 ${count} 条\n`;
    out += `\n── 环境 ──\n${LogStore.envSummary()}\n`;
    // 扩展进程轨迹摘要：这一栏是「小艺转圈」类问题的唯一证据来源。
    // 主进程日志只能证明"小艺发了请求"，能不能回话要看扩展进程有没有被拉起、server 建没建成。
    const trace: string = LogStore.extTraceText();
    if (trace.length === 0) {
      out += `\n── 端 A2A 扩展 ──\n无轨迹文件：扩展进程从未被小艺拉起过（或能力卡未生效）\n`;
    } else {
      const tl: string[] = trace.split('\n');
      let live: number = 0;
      for (let i: number = 0; i < tl.length; i++) {
        if (tl[i].trim().length > 0) {
          live++;
        }
      }
      out += `\n── 端 A2A 扩展 ──\n轨迹 ${live} 行（详见 zip 内 ${LogStore.EXT_TRACE_FILE}）\n`;
      out += LogPage.traceDigest(tl);
    }
    // 异常聚合：同一模块+动作出现多次只占一行（带次数与最后一次的状态/错误）
    const keys: string[] = [];
    const hits: number[] = [];
    const lastBad: LogEntry[] = [];
    for (const log of logs) {
      if (!LogStore.bad(log)) {
        continue;
      }
      const k: string = `${log.module}/${log.action}`;
      const at: number = keys.indexOf(k);
      if (at < 0) {
        keys.push(k);
        hits.push(1);
        lastBad.push(log);
      } else {
        hits[at] = hits[at] + 1;
        lastBad[at] = log;
      }
    }
    if (keys.length === 0) {
      out += `\n── 异常 ──\n无\n`;
    } else {
      out += `\n── 异常 ${keys.length} 类 / 共 ${this.badCount(logs)} 条 ──\n`;
      for (let i: number = 0; i < keys.length; i++) {
        const e: LogEntry = lastBad[i];
        const code: string = e.status.length > 0 ? ` HTTP ${e.status}` : '';
        const err: string = e.error.length > 0 ? ` · ${e.error}` : '';
        out += `  ${keys[i]} ×${hits[i]} · ${e.result}${code}${err}\n`;
      }
    }
    return out + '\n';
  }

  /** 异常条数（导出抬头用） */
  private badCount(logs: LogEntry[]): number {
    let n: number = 0;
    for (const log of logs) {
      if (LogStore.bad(log)) {
        n++;
      }
    }
    return n;
  }

  /**
   * 扩展轨迹摘要：把「某个症状对应哪种成因」直接写成结论。
   *
   * 原始轨迹是给人看的，但拿到日志的人（包括 AI）第一件事是判断
   * 「0 条 DATA」和「10 条 DATA、0 条 DONE」是两回事 —— 前者是没被拉起，
   * 后者是拉起后回话链路断了。这里替他把这一步做掉，省一轮来回。
   */
  private static traceDigest(lines: string[]): string {
    let boot: string = '-';
    let last: string = '';
    let nData: number = 0;
    let nTask: number = 0;
    let nDone: number = 0;
    let nSendFail: number = 0;
    let nServer: number = 0;
    let nNull: number = 0;
    for (const ln of lines) {
      const s: string = ln.trim();
      if (s.length === 0) {
        continue;
      }
      last = s;
      if (s.indexOf('[BOOT]') >= 0) {
        boot = s;
      } else if (s.indexOf('[DATA]') >= 0) {
        nData++;
      } else if (s.indexOf('[SERVER]') >= 0) {
        nServer++;
        if (s.indexOf('失败') >= 0) {
          nNull++;
        }
      } else if (s.indexOf('[TASK]') >= 0 && s.indexOf('开始') >= 0) {
        nTask++;
      } else if (s.indexOf('[DONE]') >= 0) {
        nDone++;
        if (s.indexOf('收尾失败') >= 0) {
          nNull++;
        }
      } else if (s.indexOf('sendData 失败') >= 0) {
        nSendFail++;
      }
    }
    let verdict: string = '';
    if (nData === 0) {
      verdict = '扩展已拉起但从未收到小艺消息 ⇒ 连接/握手环节断了（看 AUTH/CONNECT 行）';
    } else if (nDone === 0) {
      verdict = '收到了消息但一个任务都没收尾 ⇒ handleTask 内部卡死或抛错（看 TASK 行）';
    } else if (nDone < nTask) {
      verdict = `收尾 ${nDone}/${nTask} 不匹配 ⇒ 有请求悬挂（看 task 尾号配对）`;
    } else if (nSendFail > 0) {
      verdict = '任务都收尾了，但回话发不出去 ⇒ proxy.sendData 失败，属系统侧链路问题';
    } else {
      verdict = '链路完整：收到 → 作答 → 收尾 → 已交付 proxy';
    }
    let out: string = `最后一次拉起 ${boot}\n`;
    out += `收到消息 ${nData} · 任务 ${nTask} · 收尾 ${nDone} · 建 server ${nServer} 次`;
    out += ` · 发送失败 ${nSendFail} · 异常 ${nNull}\n`;
    out += `结论：${verdict}\n`;
    out += `末行 ${last}\n`;
    return out;
  }

  /** 全部日志 → 文本 */
  private allToText(): string {
    let out: string = this.exportHeading('南依助手 日志导出', this.logs.length, this.logs);
    for (const log of this.logs) {
      out += this.entryToText(log) + '\n';
    }
    return out;
  }

  /** 选中日志 → 文本 */
  private selectedToText(): string {
    const picked: LogEntry[] = [];
    const idxs: number[] = this.selectedIdx.slice().sort((a: number, b: number) => a - b);
    for (const i of idxs) {
      if (i >= 0 && i < this.logs.length) {
        picked.push(this.logs[i]);
      }
    }
    let out: string = this.exportHeading(`南依助手 日志导出（选中 ${picked.length} 条）`, picked.length, picked);
    for (const log of picked) {
      out += this.entryToText(log) + '\n';
    }
    return out;
  }

  /** 导出：有扩展轨迹 / 附件文件时打包 zip，否则导出纯 txt */
  private exportContent(content: string, name: string): void {
    const attachments: string[] = LogStore.exportFiles();
    if (attachments.length === 0) {
      this.exportText(content, name);
      return;
    }
    this.exportZip(content, attachments, name);
  }

  /** 导出 zip：日志 txt + 附件文件打包（zlib.zipFile 压缩目录），保存到用户选择的位置。
   *  打包失败时降级为纯 txt 导出，保证日志不丢。 */
  private exportZip(content: string, files: string[], name: string): void {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const tmpDir: string = `${ctx.cacheDir}/log_export_${new Date().getTime()}`;
      fileIo.mkdirSync(tmpDir);
      // 1) 写日志 txt
      const txtPath: string = `${tmpDir}/logs.txt`;
      const tf = fileIo.openSync(txtPath, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(tf.fd, content);
      fileIo.closeSync(tf);
      // 2) 复制附件文件到临时目录
      for (const src of files) {
        try {
          const idx: number = src.lastIndexOf('/');
          const fname: string = idx >= 0 ? src.substring(idx + 1) : src;
          if (fname.length === 0) {
            continue;
          }
          fileIo.copyFileSync(src, `${tmpDir}/${fname}`);
        } catch (e) {
          // 单个附件复制失败跳过
        }
      }
      // 3) zip 打包整个目录
      const zipPath: string = `${tmpDir}.zip`;
      zlib.zipFile(tmpDir, zipPath, {}).then(() => {
        this.saveZipToPicker(zipPath, name, content);
      }).catch(() => {
        // 打包失败：降级为纯 txt 导出（临时目录一并清掉，别留垃圾）
        this.cleanupExport(zipPath);
        this.exportText(content, name);
      });
    } catch (e) {
      this.exportText(content, name);
    }
  }

  /** 让用户选择保存位置并写入 zip 文件。
   *
   *  ⚠⚠⚠ `uris[0]` 是 `file://docs/...` 的 **URI**，不是沙箱路径。
   *     `fileIo.copyFileSync()` 只接受路径，直接传 URI 必抛 —— 而 picker 已经把目标文件
   *     建出来了，于是用户看到的是「**一个 0 字节的 zip** + 导出失败」。
   *     2026-11-28 实测：`njmu-helper_logs_13_25.zip` 就是 0 字节。
   *     必须 `openSync(uri)` 拿 fd 再 `writeSync`。 */
  private saveZipToPicker(zipPath: string, name: string, content: string): void {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      const base: string = name.replace(/\.txt$/i, '');
      options.newFileNames = [`${base}.zip`];
      options.fileSuffixChoices = ['.zip'];
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
      docPicker.save(options).then((uris: string[]) => {
        if (uris.length === 0) {
          this.getUIContext().getPromptAction().showToast({ message: T('已取消导出') });
          this.cleanupExport(zipPath);
          return;
        }
        try {
          this.writeFileToUri(zipPath, uris[0]);
          this.getUIContext().getPromptAction().showToast({ message: '日志与扩展轨迹已导出（zip）' });
        } catch (e) {
          // 写不进去（存储满 / 目标被占用）：降级纯文本，至少别让用户什么都拿不到
          this.getUIContext().getPromptAction().showToast({ message: '写入 zip 失败，改用纯文本导出' });
          this.exportText(content, name);
        }
        // 临时文件必须清：cacheDir 会越攒越大，且下一次导出会重新建目录
        this.cleanupExport(zipPath);
      }).catch(() => {
        this.getUIContext().getPromptAction().showToast({ message: T('导出失败') });
        this.cleanupExport(zipPath);
      });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: T('导出失败') });
    }
  }

  /** 把沙箱文件写入 picker 返回的 URI（只能走 fd，`copyFileSync` 不认 URI）。 */
  private writeFileToUri(srcPath: string, dstUri: string): void {
    const size: number = fileIo.statSync(srcPath).size;
    if (size <= 0) {
      throw new Error('zip 为空');
    }
    const buf: ArrayBuffer = new ArrayBuffer(size);
    const rf: fileIo.File = fileIo.openSync(srcPath, fileIo.OpenMode.READ_ONLY);
    let n: number = 0;
    try {
      n = fileIo.readSync(rf.fd, buf);
    } finally {
      fileIo.closeSync(rf);
    }
    if (n <= 0) {
      throw new Error('zip 读取为空');
    }
    const wf: fileIo.File = fileIo.openSync(dstUri, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(wf.fd, buf.slice(0, n));
    } finally {
      fileIo.closeSync(wf);
    }
  }

  /** 清理导出用的临时目录与 zip（best effort：失败不影响已经写出去的结果）。 */
  private cleanupExport(zipPath: string): void {
    const dir: string = zipPath.replace(/\.zip$/i, '');
    try {
      const names: string[] = fileIo.listFileSync(dir);
      for (const nm of names) {
        try {
          fileIo.unlinkSync(`${dir}/${nm}`);
        } catch (e) {
          // 单个文件删不掉就跳过
        }
      }
      fileIo.rmdirSync(dir);
    } catch (e) {
      // 目录不存在 / 已清理过
    }
    try {
      fileIo.unlinkSync(zipPath);
    } catch (e) {
      // zip 已不存在
    }
  }

  /** 导出文本到用户选择的文件（txt） */
  private exportText(content: string, name: string): void {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = [name];
      options.fileSuffixChoices = ['.txt'];
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
      docPicker.save(options).then((uris: string[]) => {
        if (uris.length === 0) {
          this.getUIContext().getPromptAction().showToast({ message: T('已取消导出') });
          return;
        }
        try {
          const file: fileIo.File = fileIo.openSync(uris[0],
            fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
          fileIo.writeSync(file.fd, content);
          fileIo.closeSync(file);
          this.getUIContext().getPromptAction().showToast({ message: '日志已导出' });
        } catch (e) {
          this.getUIContext().getPromptAction().showToast({ message: T('导出失败') });
        }
      }).catch(() => {
        this.getUIContext().getPromptAction().showToast({ message: T('导出失败') });
      });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: T('导出失败') });
    }
  }

  /** 全部导出 */
  private exportAll(): void {
    if (this.logs.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '暂无日志可导出' });
      return;
    }
    const stamp: string = `${new Date().getHours()}_${new Date().getMinutes()}`;
    this.exportContent(this.allToText(), `njmu-helper_logs_${stamp}.txt`);
  }

  /** 导出选中（无选中提示） */
  private exportSelected(): void {
    if (this.selectedIdx.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '请先选择要导出的日志' });
      return;
    }
    const stamp: string = `${new Date().getHours()}_${new Date().getMinutes()}`;
    this.exportContent(this.selectedToText(), `njmu-helper_logs_${stamp}.txt`);
  }

  /** 单个分类的日志列表（TabContent 内容） */
  @Builder
  logListTab(f: string) {
    Column() {
      if (this.visibleLogs().length === 0) {
        Column() {
          Text(this.logs.length === 0 ? T('暂无日志') : T('没有匹配的日志'))
            .fontSize(15)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor($r('app.color.text_primary'))
          Text(this.logs.length === 0
            ? T('开启日志调试后，这里会展示各功能模块的使用日志与联网反馈')
            : T('换个关键字，或点右侧「重置」查看全部'))
            .fontSize(12)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .margin({ top: 8 })
            .textAlign(TextAlign.Center)
            .padding({ left: 30, right: 30 })
        }
        .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        List({ space: 8 }) {
          ForEach(this.visibleLogs(), (log: LogEntry, visIdx: number) => {
            ListItem() {
              // 长按多选手势挂在 MaterialCard 的**外层容器**上：MaterialCard 已移除外壳上的
              // LongPressGesture（父级长按手势会让卡内 TextInput 无法获得焦点，属公共组件的有意取舍），
              // 日志卡无输入框不受影响，故在此包一层 Column 自行挂手势，恢复"长按进多选"。
              Column() {
              // MaterialCard 承载：原 12vp 内边距挂内部内容容器（承载层才能铺满整块卡片）；14vp 圆角走 cardRadius；
              // 点击展开走 cardOnClick（原 .onClick 不能链式补写）。
              // 选中态原为 brand_light 实底——材质生效时底色让出，改用 cardTintOverlay 叠回淡绿（比例 0.6）；
              // 成排日志卡关掉材质自带投影（cardMaterialShadow: false），避免卡间缝隙叠出暗带。
              MaterialCard({
                cardRadius: 14,
                cardBg: this.selectedIdx.indexOf(this.getRealIndex(visIdx)) >= 0
                  ? $r('app.color.brand_light') : $r('app.color.bg_card'),
                cardBlur: GlassMaterial.cardBlur(),
                cardBorderW: GlassMaterial.cardBorderWidth(),
                cardBorderC: GlassMaterial.borderColor(),
                cardShadow: GlassMaterial.cardShadowStyle(),
                cardMaterialShadow: false,
                cardTintOverlay: this.selectedIdx.indexOf(this.getRealIndex(visIdx)) >= 0 ? '#E4F2EC' : '',
                cardTintOverlayRatio: 0.6,
                cardOnClick: () => {
                  this.tapLog(this.getRealIndex(visIdx));
                }
              }) {
              Column() {
                // 标题行：展开箭头/勾选 + 模块色块 + 结果徽章 + 动作 + 时间
                Row() {
                  if (this.selecting) {
                    // 选中圆点：未选只画一圈描边（纯黑底会跟卡片材质打架），
                    // 选中填品牌色 + 白色对勾 SVG，跟筛选胶囊同一套视觉
                    Stack() {
                      if (this.selectedIdx.indexOf(this.getRealIndex(visIdx)) >= 0) {
                        Image($r('app.media.checkmark_sel'))
                          .width(12)
                          .height(12)
                          .fillColor(Color.White)
                      }
                    }
                    .width(20).height(20)
                    .borderRadius(10)
                    .backgroundColor(this.selectedIdx.indexOf(this.getRealIndex(visIdx)) >= 0
                      ? $r('app.color.brand') : Color.Transparent)
                    .border({
                      width: this.selectedIdx.indexOf(this.getRealIndex(visIdx)) >= 0 ? 0 : 1.5,
                      color: GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))
                    })
                  } else {
                    // 展开箭头：默认朝右，展开后顺时针旋转 90°（朝下）
                    // 原来是 next.png（256×256 位图，缩到 20vp）—— 位图不吃 fillColor，
                    // 深色模式下这支深色箭头几乎看不见，且缩放后发虚。换 SVG。
                    Image($r('app.media.chevron_right'))
                      .width(16)
                      .height(16)
                      .fillColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                      .rotate({ angle: this.expanded.indexOf(this.getRealIndex(visIdx)) >= 0 ? 90 : 0 })
                      .margin({ right: 10 })
                  }
                  Text(log.module)
                    .fontSize(10)
                    .fontColor(Color.White)
                    .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                    .backgroundColor(this.moduleColor(log.module))
                    .borderRadius(6)
                    .margin({ left: 10 })
                  Text(log.result)
                    .fontSize(10)
                    .fontColor(Color.White)
                    .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                    .backgroundColor(this.isBad(log) ? '#DB5252' : $r('app.color.brand'))
                    .borderRadius(6)
                    .margin({ left: 12 })
                  Text(log.action)
                    .fontSize(14)
                    .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                    .margin({ left: 12 })
                  Text(log.time)
                    .fontSize(11)
                    .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                }
                .width('100%')

                // 展开详情（带透明度 + 微缩放过渡动画）
                if (this.expanded.indexOf(this.getRealIndex(visIdx)) >= 0) {
                  Column() {
                    Divider().color($r('app.color.divider')).margin({ top: 8, bottom: 8 })
                    this.detailRows(log)
                  }
                  .transition(TransitionEffect.asymmetric(
                    TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.97, y: 0.97 })),
                    TransitionEffect.OPACITY
                  ))
                }
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding(12)
              }
              }
              // 外层 Column 挂长按手势（进入多选并勾选当前项）；与 MaterialCard 的 cardOnClick 点击互不影响
              .gesture(
                LongPressGesture()
                  .onAction(() => {
                    this.longPressLog(this.getRealIndex(visIdx));
                  })
              )
            }
          }, (log: LogEntry) => `${log.seq}`)
        }
        .edgeEffect(EdgeEffect.Spring)
        .width('100%').layoutWeight(1)
        .padding({ left: 16, right: 16, bottom: 8 })
        .scrollBar(BarState.Off)
        // 沉浸：`onDidScroll` 的第一个参数是**本帧位移量**（SDK：offset this frame did scroll），
        // 走增量通道；喂 `onScrollOffset()` 会求成二阶差分 → 顶栏底栏只抖不藏（2026-11-02 修）。
        .onDidScroll((dy: number, _st: ScrollState) => {
          NavImmersive.onScrollStep(dy);
        })
        .onScrollStop(() => { NavImmersive.onScrollStop(); })
        // 滚到顶一律全显：沉到底之后如果内容到顶了，用户视角就是「看不到东西了」，
        // 此时必须把顶栏/底栏还回来（官方 DynamicHide 也是这个规则）
        .onReachStart(() => { NavImmersive.revealFromEdge(); })
      }
    }
    .width('100%').height('100%')
  }

  /** 分类栏 tabBar（chips 样式，胶囊之间留 8 间距） */
  @Builder
  tabBarItem(name: string, index: number) {
    // 材质承载：这里刻意**不用 MaterialButton**——它内部 Stack 带 onClick，会吃掉 Tabs 分类条自身的点击
    // （分类切换由 Tabs 组件在 bar 区域识别点击完成），可能造成「点分类不切换」。
    // 故直接叠一层只画材质、不参与交互的 MaterialCardLayer，文字层保持原样、不带点击。
    // 选中态原为品牌实底：材质生效时底色让出，改用一层半透明品牌色叠回（比例 0.85，承载白字）。
    Stack() {
      MaterialCardLayer({ layerRadius: 14, layerShadow: false })
      if (this.filterIdx === index) {
        Column()
          .width(LayoutPolicy.matchParent)
          .height(LayoutPolicy.matchParent)
          .borderRadius(14)
          .backgroundColor(Theme.colorOf(this.themeColor))
          .opacity(0.85)
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no')
      }
      Text(name)
        .fontSize(12)
        .fontColor(this.filterIdx === index ? $r('app.color.brand_on') : $r('app.color.text_secondary'))
        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
    }
    .borderRadius(14)
    .margin({ right: 8 })
    // 材质生效时让出底色（否则底色垫在材质之下叠出灰感），光感关闭回落原品牌实底 / 淡灰底
    .backgroundColor(this.matOn() ? Color.Transparent
      : (this.filterIdx === index ? $r('app.color.brand') : $r('app.color.bg_chip')))
    .clip(true)
  }

  /** 日志详情展开区（对齐开发者工具网络面板信息量） */
  @Builder
  detailRows(log: LogEntry) {
    Column() {
      if (log.method.length > 0) {
        this.row('方法', log.method)
      }
      if (log.url.length > 0) {
        this.row('URL', log.url)
      }
      if (log.status.length > 0) {
        this.row('状态', `HTTP ${log.status}`)
      }
      if (log.cost.length > 0) {
        this.row('耗时', log.cost)
      }
      if (log.params.length > 0) {
        this.row('参数', log.params)
      }
      if (log.error.length > 0) {
        this.row(T('异常'), log.error)
      }
      if (log.reqHeaders.length > 0) {
        this.row('请求头', log.reqHeaders)
      }
      if (log.respHeaders.length > 0) {
        this.row('响应头', log.respHeaders)
      }
      if (log.detail.length > 0) {
        this.row(T('详情'), log.detail)
      }
      if (log.bodyPreview.length > 0 || log.fullBody.length > 0) {
        this.row('响应体', log.fullBody.length > 0 ? log.fullBody : log.bodyPreview)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 8 })
  }

  /** 详情行：label 左对齐（靠左放）+ 固定列宽，value 从统一位置开始；行高统一避免高度参差 */
  @Builder
  row(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(11)
        .lineHeight(17)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .width(52)
        .margin({ right: 10 })
      Text(value)
        .fontSize(11)
        .lineHeight(17)
        .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .layoutWeight(1)
        .copyOption(CopyOptions.InApp)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ bottom: 4 })
  }

  /** 材质是否生效（本页判定）：决定自绘胶囊的承载层是否让出底色、是否叠原色 */
  private matOn(): boolean {
    return this.immersiveEffect && isApi26OrAbove() && materialActive();
  }

  /** 标题栏下方的操作栏：常驻显示。
   *   - 排序按钮（最新↓ / 最旧↑）随时可切
   *   - 普通模式：长按提示 + 全部导出
   *   - 多选模式：已选 N 条 + 取消 + 导出选中（原地切换，不位移到底部） */
  @Builder
  exportBar() {
    Row() {
      // 时间排序切换（正 / 反）：材质走 MaterialButton 的 Toggle 承载层，光感关闭回落原淡灰玻璃底
      MaterialButton({
        btnRadius: 14,
        btnBg: $r('app.color.bg_chip'),
        btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
        btnBorderW: GlassMaterial.borderWidth(),
        btnBorderC: GlassMaterial.borderColor(),
        btnOnClick: () => {
          this.toggleSort();
        }
      }) {
        Text(this.sortDesc ? '最新 ↓' : '最旧 ↑')
          .fontSize(12)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      }
      // 「仅异常」：一眼筛掉正常流水，只留要看的那几条。
      // 选中态走品牌绿实底白字（与「导出」同一套强调色），关掉时是普通淡玻璃兜底。
      Text(this.onlyErr ? `仅异常 ${this.badCount(this.logs)}` : '仅异常')
        .fontSize(12)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
        .fontColor(this.onlyErr ? $r('app.color.brand_on')
          : GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
        .fontStyle(this.onlyErr ? FontStyle.Normal : GlassMaterial.styleItalic(this.grayTick))
        .backgroundColor(this.onlyErr ? '#DB5252' : $r('app.color.bg_chip'))
        .borderRadius(16)
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .margin({ left: 8 })
        .onClick(() => {
          this.onlyErr = !this.onlyErr;
        })
      // 提示文字吃掉剩余宽度并单行省略：加了「仅异常」之后这一行变挤，
      // 原来靠 Blank() 硬撑会把右侧按钮挤出行外
      Text(this.selecting ? `已选 ${this.selectedIdx.length} 条` : '长按日志可多选导出')
        .fontSize(11)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .margin({ left: 10 })
      if (this.selecting) {
        // 「取消」淡灰玻璃底 → MaterialButton（亮边/磨砂与排序按钮同配方，光感关闭回落同款玻璃底）
        MaterialButton({
          btnRadius: 16,
          btnBg: $r('app.color.bg_chip'),
          btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
          btnBorderW: GlassMaterial.borderWidth(),
          btnBorderC: GlassMaterial.borderColor(),
          btnOnClick: () => {
            this.exitSelect();
          }
        }) {
          Text(T('取消'))
            .fontSize(13)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        }
        // 「导出选中」品牌绿实底 + 白字 → 材质生效时靠 btnTint 叠回品牌绿（比例 0.85，承载白字对比度）；
        // 亮边/磨砂与排序、取消按钮同配方（GlassMaterial 标准光感，immersive 关时无磨砂）
        MaterialButton({
          btnRadius: 16,
          btnMargin: { left: 10 },
          btnBg: $r('app.color.brand'),
          btnTint: '#0A66C2',
          btnTintRatio: 0.85,
          btnBorderW: GlassMaterial.borderWidth(),
          btnBorderC: GlassMaterial.borderColor(),
          btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
          btnOnClick: () => {
            this.exportSelected();
          }
        }) {
          Text(T('导出选中'))
            .fontSize(13)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor($r('app.color.brand_on'))
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        }
      } else {
        // 「全部导出」品牌绿实底 + 白字（同上，btnTint 叠回品牌绿；亮边/磨砂与排序、取消同配方）
        MaterialButton({
          btnRadius: 16,
          btnBg: $r('app.color.brand'),
          btnTint: '#0A66C2',
          btnTintRatio: 0.85,
          btnBorderW: GlassMaterial.borderWidth(),
          btnBorderC: GlassMaterial.borderColor(),
          btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
          btnOnClick: () => {
            this.exportAll();
          }
        }) {
          Text(T('全部导出'))
            .fontSize(13)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor($r('app.color.brand_on'))
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        }
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 4 })
  }

  /** 搜索行：按关键字过滤（模块/URL/参数/详情/响应体预览），右侧实时显示「可见 / 总数」，
   *  有筛选时给一个「重置」把关键字与分类一起清掉。 */
  @Builder
  searchBar() {
    Row() {
      TextInput({ placeholder: T('搜索模块 / 网址 / 关键字'), text: this.keyword })
        .height(36)
        .fontSize(13)
        .enterKeyType(EnterKeyType.Search)
        .fontColor($r('app.color.text_primary'))
        .placeholderFont({ size: 13, weight: FontWeight.Regular })
        .placeholderColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .backgroundColor($r('app.color.bg_chip'))
        .borderRadius(12)
        .padding({ left: 12, right: 12 })
        .layoutWeight(1)
        .onChange((v: string) => {
          this.keyword = v;
          this.expanded = [];
        })
      Text(`${this.visibleLogs().length} / ${this.logs.length}`)
        .fontSize(11)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .margin({ left: 10 })
      if (this.keyword.length > 0 || this.filterIdx > 0) {
        Text(T('重置'))
          .fontSize(12)
          .fontColor($r('app.color.brand'))
          .padding({ left: 10, right: 4, top: 4, bottom: 4 })
          .onClick(() => {
            this.keyword = '';
            this.filterIdx = 0;
            this.expanded = [];
          })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 6 })
  }

  build() {
    // 内嵌模式（登录页展示）：普通容器包裹，返回走回调；Navigation 模式：NavDestination
    if (this.embedded) {
      this.logContent(this.onBackCallback)
    } else {
      NavDestination() {
        this.logContent(() => {
          AppState.stack.pop();
        })
      }
      .backgroundColor($r('app.color.bg_page'))
      .hideTitleBar(true)
      .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
      .width('100%').height('100%')
    }
  }

  /** 日志页主体内容（Navigation / 内嵌共用，返回动作由参数注入）；
   *  根包 Stack 承载清空粒子消散层（DissolveBurst 0×0 覆盖点落页面中心，不撑高布局） */
  @Builder
  logContent(onBack: () => void) {
    Stack() {
      Column() {
      PageHeader({
        title: T('日志详情'),
        subtitle: LogStore.enabled() ? (this.collecting ? '正在收集' : T('已暂停')) : '日志调试未开启',
        actionText: T('清空'),
        showActionToggle: true,
        actionToggleOn: this.collecting,
        onBack: onBack,
        onAction: () => {
          this.clearLogs();
        },
        onActionToggle: (on: boolean) => {
          this.toggleCollecting(on);
        }
      })

      // 操作栏（标题栏下方常驻：排序 + 全部导出/多选导出；不跑到底部）
      this.exportBar()
      // 搜索行：300 条日志里按 URL / 关键字捞一条
      this.searchBar()

        // 分类 Tabs：左右滑动切换分类，分类条全宽延伸屏幕（无黑区）
        Tabs({ barPosition: BarPosition.Start, index: this.filterIdx }) {
          ForEach(this.moduleList(), (m: string, i: number) => {
            TabContent() {
              this.logListTab(m)
            }
            .tabBar(this.tabBarItem(m, i))
          }, (m: string) => m)
        }
        .vertical(false)
        .scrollable(true) // 支持左右滑动切换分类
        .barMode(BarMode.Scrollable, { margin: 8 })
        .barBackgroundColor($r('app.color.bg_page'))
        .barHeight(44)
        .width('100%')
        .layoutWeight(1)
        .onChange((index: number) => {
          this.filterIdx = index;
          this.expanded = [];
        })
      }
      .width('100%').height('100%')
      // 全局壁纸：二级页根背景透明，透出主框架底层壁纸（无壁纸时由 MainView 底层纯色兜底）
      .backgroundColor(Color.Transparent)
      // 清空确认后的粒子消散层：叠在内容之上（hitTestBehavior None 不挡交互），burstSeq++ 触发
      DissolveBurst({ trigger: this.burstSeq })
    }
    .width('100%').height('100%')
  }
}
