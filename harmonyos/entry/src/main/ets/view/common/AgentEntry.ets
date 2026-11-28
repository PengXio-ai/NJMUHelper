/**
 * 南依助手 · 应用内入口（拉起小艺智能体）
 *
 * 这是**唯一正确**的接入方式：调官方 Agent Framework Kit 的 `FunctionComponent`，
 * 用户点一下由系统把小艺对话窗口拉起来，问答 / 多轮 / 语音识别全在小艺里完成。
 *
 * 为什么不自己画一个对话页（曾经想这么干，已否决）：
 *  · 端 A2A 的设计前提就是「应用只提供能力，小艺提供对话」。
 *    自绘聊天框等于把大模型、语音、多轮上下文、隐私协议全自己重做一遍，还只能服务本应用；
 *  · 官方 `FunctionComponent` 已经处理好「未登录华为账号 / 未同意隐私协议 / 无网」这三种前置态，
 *    自绘版必然漏判，最后表现成「点了没反应」；
 *  · 应用商店侧的智能体曝光、小艺广场入口、语音直达，都只有走官方拉起才拿得到。
 *
 * 官方约束（`@hms.ai.AgentFramework.d.ets` 原文，逐条对应本文件实现）：
 *  · `@stagemodelonly` —— 仅 Stage 模型；
 *  · 仅 Phone / Tablet，且仅中国境内 —— TV / PC 不渲染本组件（见 `supported()`）；
 *  · 所有参数**只在组件实例化时生效**，运行中改值不会动态更新 ⇒
 *    agentId / title / queryText 必须定稿后一次性传入，不要放进会变的 @State 里反复传；
 *  · 组件不可用时 `onError` 抛 1022400010（参数错）/ 1022400014（内部错）。
 *
 * 关键取舍：`isAgentSupport()` 只用来**决定要不要显示入口**，绝不用它当「点了才检查」。
 * 它会在未登录华为账号（1022400012）、未同意隐私协议（1022400011）、无网（1022400013）时抛错，
 * 那种情况下入口摆在那里点不动，比不显示更糟。
 */
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { FunctionComponent, FunctionController } from '@kit.AgentFrameworkKit';
import { Const } from '../../common/Constants';
import { DeviceForm } from '../../common/DeviceForm';
import { LogStore } from '../../common/LogStore';
import { T } from '../../common/I18n';
import { Theme } from '../../common/ThemeUtil';

@Component
export struct AgentEntry {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /**
   * 入口形态。
   *
   * 2.10.46 起只剩 `'icon'`（圆形图标）：首页「问南依助手」大卡已按用户要求删除，
   * 入口改到头像卡问候语右侧那一个小圆图标上，胶囊按钮形态没有使用场景了。
   * 保留这个字段而不是删掉，是因为「以后想再加一个带文字的入口」时不用重新定义参数。
   */
  @Prop entryMode: string = 'icon';
  /** 胶囊按钮上的文字（entryMode='button' 时生效；当前无调用方，保留以兼容） */
  @Prop entryTitle: string = '';

  private controller: FunctionController = new FunctionController();
  /**
   * agentId 是否有效且当前设备可用（false 时整个组件不渲染）。
   *
   * ⚠ 初值必须是 `true`（乐观渲染），不能是 `false`。
   *   `isAgentSupport()` 是异步的，冷启动到它返回之间有几十~几百毫秒；
   *   初值设 `false` 的话那段窗口里组件不存在，用户此刻点图标会落到外层 Stack 的兜底提示上，
   *   看到一句「小艺暂时打不开」——明明能用却报错，是纯误伤。
   *   乐观渲染的代价：agentId 配错时入口会先出现再消失（`onError` 也会立刻弹提示），
   *   但这只发生在**我们配错**的场景，属于该被立刻发现的错误。
   */
  @State agentReady: boolean = true;

  /**
   * 探测失败后的重试序列（毫秒）与游标。
   *
   * ⚠ 为什么必须重试：首页是常驻页面，`aboutToAppear` 只跑一次。
   *   探测失败最常见的成因是「用户还没登录华为账号 / 还没同意小艺隐私协议」——
   *   这类状态**用户随时会改**，但我们收不到任何回调。
   *   只探一次的话，入口会在失败那一刻起永久消失，用户登录回来也见不到，只能杀掉进程重启。
   *   退避重试把「可自愈的前置态」和「真的不可用（非手机平板 / agentId 配错）」区分开：
   *   前者在用户补齐条件后自动恢复，后者重试几次后就停，不白耗电。
   */
  private static readonly RETRY_DELAYS: number[] = [15000, 45000, 120000, 300000];
  private retryIdx: number = 0;
  private retryTimer: number = -1;

  /**
   * 本设备是否可能支持。
   * 官方明确「仅 Phone / Tablet、仅中国境内」，TV 与 PC 上直接不渲染，
   * 否则会留一个永远点不动的按钮。
   */
  private supported(): boolean {
    return DeviceForm.isPhone() || DeviceForm.isTablet();
  }

  /** 已配置 agentId 且设备支持，才值得发一次探测 */
  private canProbe(): boolean {
    return Const.AGENT_ID.length > 0 && this.supported();
  }

  aboutToAppear(): void {
    if (!this.canProbe()) {
      // 没配 agentId 或设备不支持：永远不可用，不必探测
      this.agentReady = false;
      return;
    }
    this.controller.on('agentDialogOpened', this.onDialogOpened);
    this.controller.on('agentDialogClosed', this.onDialogClosed);
    this.probe();
  }

  aboutToDisappear(): void {
    this.clearRetry();
    // 必须注销：控制器是成员变量，页面反复进出会重复注册回调
    try {
      this.controller.off('agentDialogOpened');
      this.controller.off('agentDialogClosed');
    } catch (e) {
      // 未注册过时忽略
    }
  }

  private clearRetry(): void {
    if (this.retryTimer !== -1) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
  }

  private onDialogOpened = (): void => {
    LogStore.log('南依助手', '拉起小艺', '成功');
  };

  private onDialogClosed = (): void => {
    LogStore.log('南依助手', '关闭小艺', '成功');
  };

  /**
   * 探测智能体是否可用。
   *
   * 失败一律按「不可用」处理并且**不弹任何错误**：
   * 用户没登录华为账号、没同意小艺隐私协议、当下没网，都不该在应用里看到一个红色报错，
   * 那是系统侧的前置条件，不是应用出错。日志里留一条就够排查了。
   */
  private async probe(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const ok: boolean = await this.controller.isAgentSupport(ctx, Const.AGENT_ID);
      this.agentReady = ok;
      if (ok) {
        this.retryIdx = 0;
        this.clearRetry();
      } else {
        LogStore.log('南依助手', '探测智能体', '不可用', `agentId=${Const.AGENT_ID}`);
        this.scheduleRetry();
      }
    } catch (e) {
      this.agentReady = false;
      LogStore.log('南依助手', '探测智能体', '失败', LogStore.errorOf(e as Object));
      this.scheduleRetry();
    }
  }

  /**
   * 排下一次重试。退避序列耗尽就停 —— 那说明不是「用户没登录」这种可自愈状态，
   * 而是设备不支持或 agentId 本身有问题，继续探只是白耗电。
   * 用户下次进首页（组件重建）会再从头探一轮。
   */
  private scheduleRetry(): void {
    if (this.retryIdx >= AgentEntry.RETRY_DELAYS.length) {
      return;
    }
    this.clearRetry();
    const delay: number = AgentEntry.RETRY_DELAYS[this.retryIdx];
    this.retryIdx++;
    this.retryTimer = setTimeout(() => {
      this.retryTimer = -1;
      if (this.canProbe()) {
        this.probe();
      }
    }, delay);
  }

  private onCompError(err: BusinessError): void {
    // 1022400010 参数错 / 1022400014 内部错：都是「拉起失败」，给一句人话就够
    LogStore.log('南依助手', '拉起小艺', '失败', `code=${err.code} ${err.message}`);
    this.getUIContext().getPromptAction().showToast({ message: T('小艺暂时打不开，请稍后再试') });
  }

  /** 标题：外部传的优先，其次统一文案。官方限制 8 个汉字内不省略（胶囊形态才会用到） */
  private titleText(): string {
    return this.entryTitle.length > 0 ? this.entryTitle : T('问南依助手');
  }

  build() {
    // 三重门：设备支持 → 已配 agentId → 探测通过。任一不满足就不渲染，绝不留死按钮。
    if (this.supported() && Const.AGENT_ID.length > 0 && this.agentReady) {
      if (this.entryMode === 'button') {
        // 胶囊按钮入口：带标题引导。queryText 只预填、不代发，用户还能改。
        // 2.10.46 起首页不再使用这个形态（入口改成一个 SVG 小图标），保留以便以后再加文字入口。
        FunctionComponent({
          agentId: Const.AGENT_ID,
          onError: (err: BusinessError): void => {
            this.onCompError(err);
          },
          options: {
            title: this.titleText(),
            queryText: Const.AGENT_QUERY,
            isShowShadow: false,
            // 背景交给外层卡片，避免与项目玻璃材质叠出双层底色
            backgroundColor: Color.Transparent,
            titleColors: [Theme.colorOf(this.themeColor)]
          },
          controller: this.controller
        })
      } else {
        // 圆形图标入口（当前唯一使用形态）：官方 CIRCLE，只画它自己的图标，不占额外布局。
        // 首页把它叠在我们自己的 SVG 上面（见 HomeView.avatarCard），视觉用 SVG、点击用这里。
        FunctionComponent({
          agentId: Const.AGENT_ID,
          onError: (err: BusinessError): void => {
            this.onCompError(err);
          },
          options: {
            iconSize: 24,
            // 官方 CIRCLE 自带底色与图标，叠在我们 SVG 上面就是「双层图标」——
            // 底色与图标色**都置透明**，让它退化成一层只有热区、没有外观的按钮，
            // 视觉完全交给下面那层 SVG（`$r('app.media.ic_agent')`）。
            // ⚠ 真机若发现 `Color.Transparent` 被忽略（官方仍画了个主题色图标），
            //   降级方案是去掉 SVG、只留官方 CIRCLE，别让两层叠着。
            iconColors: [Color.Transparent],
            backgroundColor: Color.Transparent
          },
          controller: this.controller
        })
      }
    }
  }
}