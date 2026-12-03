/**
 * 华为「隐私声明托管服务」薄封装（`@kit.AppGalleryKit` → `privacyManager`）。
 *
 * 为什么要有这一层：
 *   1. `privacyManager` 在「AGC 未开启托管」「设备不支持」（错误码 1006700003 / 401）时会**抛异常**，
 *      直接散落在页面里写 try/catch 很容易漏，一旦漏了就是启动崩溃；
 *   2. 判断「系统侧是否已同意」需要遍历 `AppPrivacyResult[]`，不是单个布尔；
 *   3. 「该不该由我们弹隐私界面」与「签没签」是两件事，判据容易写错（两者都收在这里）。
 *
 * ⚠⚠ 2026-11-21 AGC 驳回「应用出现两个隐私弹窗」后的定论（最关键，改前必读）：
 *   托管**接管**时，系统会在首次启动时自己弹一次标准弹窗，并把「不同意就退出」也一起做了。
 *   官方原文：「在应用和元服务的代码中，无需设置"首次启动时打开隐私弹窗"的代码」
 *          「隐私声明弹窗相关代码需要删除，防止应用首次打开时出现多次弹出隐私弹窗的情形」。
 *   ⇒ 所以 `hostedActive() === true` 时，**应用内任何地方都不许再出现隐私同意界面**
 *     （自绘的、半模态的、`requestAppPrivacyConsent()` 拉起的都不行）。
 *     这正是本轮驳回的原文，别再"为了保险起见再弹一次"。
 *
 * ⚠ 未接托管（设备/地区不支持、或 AGC 回落）时**必须**保留自建的两项协议勾选：
 *   否则用户没有任何合法同意入口 —— 那是比重复弹窗更严重的问题。
 *
 * 开通方式（官方两步，别混）：
 *   ① 建政策：应用管理 → 分发 > 更多服务 > 「协议服务」→ 新建协议 → 类型选隐私政策 → 逐模块填写；
 *   ② 选政策：版本信息 → 准备提交 → 「隐私声明」→ 选「隐私托管」→ 点输入框右下角下角标选第 ① 步那份。
 *
 * 另：启动时还必须监听签署结果公共事件（`subscribeConsent`）—— 用户在**系统弹窗**里点同意时
 * 我们的按钮回调不会跑，不订阅就会「明明同意了，本地标记还是 false ⇒ 一直不联网」。
 */
import { common } from '@kit.AbilityKit';
import { privacyManager } from './oh/AppGalleryCompat';
import { commonEventManager } from '@kit.BasicServicesKit';

/** 华为「隐私弹框签署结果」公共事件（官方名 COMMON_EVENT_PRIVACY_STATE_CHANGED） */
const EVENT_PRIVACY_STATE_CHANGED: string = 'usual.event.PRIVACY_STATE_CHANGED';
/** 事件参数里 `resultType` 取该值表示「同意完整模式」 */
const RESULT_TYPE_AGREED: number = 1;

export class PrivacyHosted {
  /** `AppPrivacyResult.result` 中代表「已同意（完整模式）」的取值 */
  private static readonly RESULT_AGREED: number = 1;
  /** `AppPrivacyMgmtInfo.type` 中代表「完整模式（已开通托管）」的取值 */
  private static readonly MGMT_FULL_MODE: number = 1;
  /** `AppPrivacyLinkType.PRIVACY_STATEMENT_LINK`：隐私声明链接 */
  static readonly LINK_PRIVACY: number = 1;
  /** `AppPrivacyLinkType.USER_AGREEMENT`：用户协议链接 */
  static readonly LINK_TERMS: number = 2;
  /** 公共事件订阅器：必须用成员持有，否则会被 GC 回收、事件静默丢失 */
  private static subscriber: commonEventManager.CommonEventSubscriber | null = null;

  /**
   * 是否**真正处于托管模式**（AGC 已选「隐私托管」且为完整模式 `FULL_MODE`）。
   *
   * 判据就是官方口径
   * `getAppPrivacyMgmtInfo().type === FULL_MODE`。审核驳回的直接依据就是「已接入托管却仍自建弹窗」，
   * 所以**凡是要决定「弹不弹自建隐私界面」的地方，一律用这个**，别用 `isAgreedInSystem()`
   * （它只回答「签没签」，回答不了「该不该由我们弹」）。
   *
   * 取值为数字比较而非枚举直比：`as` 不改运行期类型，跨版本 SDK 的枚举实参可能是字符串。
   */
  static hostedActive(): boolean {
    try {
      const info = privacyManager.getAppPrivacyMgmtInfo();
      if (info === null || info === undefined) {
        return false;
      }
      return Number(info.type) === PrivacyHosted.MGMT_FULL_MODE;
    } catch (e) {
      return false;
    }
  }

  /**
   * 取托管侧协议链接（`PRIVACY_STATEMENT_LINK` = 1 / `USER_AGREEMENT` = 2）。
   *
   * 为什么必须用它的链接：官方 FAQ 明确「应用内（如设置、关于我们）的隐私声明链接需要调用
   * `getAppPrivacyMgmtInfo` 查询」「应用内不应出现非标隐私声明的相关链接」。
   * 我们内置的 `rawfile/privacy.html` 是**非标链接**，托管接管后继续展示它就是同一类问题。
   *
   * 返回空串 = 取不到（未接托管 / 该协议没配 / 接口异常）→ 调用方回落到内置正文，
   * 这样未接托管的设备仍有合法入口。
   */
  static linkOf(linkType: number): string {
    try {
      const info = privacyManager.getAppPrivacyMgmtInfo();
      if (info === null || info === undefined) {
        return '';
      }
      const arr = info.privacyInfo;
      if (arr === null || arr === undefined || arr.length === 0) {
        return '';
      }
      for (let i = 0; i < arr.length; i++) {
        if (Number(arr[i].type) === linkType) {
          // 运行期仍可能是空/未定义（跨版本 SDK），交给外层 catch 兜底，不在这里做类型断言比较
          const u: string = arr[i].url;
          return u.length > 0 ? u : '';
        }
      }
      return '';
    } catch (e) {
      return '';
    }
  }

  /**
   * 系统侧是否已记录「用户已同意」。
   *
   * 返回 true 的条件：能读到结果、结果非空、且**每一条**都是已同意。
   * 未开托管 / 设备不支持 / 接口异常一律返回 false（走自建流程），绝不抛出。
   */
  static isAgreedInSystem(): boolean {
    try {
      // 不写类型注解：不同 SDK 版本对返回值的类型别名有过调整，交给推断最稳
      const list = privacyManager.getAppPrivacyResult();
      if (list === null || list === undefined || list.length === 0) {
        return false;
      }
      for (let i = 0; i < list.length; i++) {
        if (list[i].result !== PrivacyHosted.RESULT_AGREED) {
          return false;
        }
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  /**
   * 监听「隐私弹框签署结果」公共事件（官方要求：启动时监听或查询签署状态，确保同意后再执行业务）。
   *
   * 为什么必须有它：开启托管后，华为会在用户未签署时**自己弹出**标准化隐私弹框（不需要我们先调接口）。
   *   用户在系统弹框里点「同意」时，我们自己的按钮回调根本不会跑 —— 若不监听，本地标记永远是 false，
   *   结果就是「用户明明同意了，进应用还是拿不到数据」。
   *
   * 幂等：重复调用只会订阅一次。`onAgreed` 在 resultType === 1 时回调。
   */
  static subscribeConsent(onAgreed: () => void): void {
    if (PrivacyHosted.subscriber !== null) {
      return;
    }
    try {
      const options: commonEventManager.CommonEventSubscribeInfo = {
        events: [EVENT_PRIVACY_STATE_CHANGED]
      };
      const sub: commonEventManager.CommonEventSubscriber = commonEventManager.createSubscriberSync(options);
      PrivacyHosted.subscriber = sub;
      commonEventManager.subscribe(sub, (err: Error, data: commonEventManager.CommonEventData) => {
        if (err !== undefined && err !== null) {
          return;
        }
        if (data === undefined || data === null || data.parameters === undefined) {
          return;
        }
        // resultType: 1=同意完整模式，0=未同意；appIndex 是应用分身索引，本应用不用分身，忽略
        const t: number = Number(data.parameters['resultType']);
        if (t === RESULT_TYPE_AGREED) {
          onAgreed();
        }
      });
    } catch (e) {
      PrivacyHosted.subscriber = null;
    }
  }

  /**
   * 主动拉起系统托管的隐私弹窗 —— **本项目已停用，仅保留说明与实现，防误用**。
   *
   * ⚠⚠ 2026-11-21 AGC 驳回「应用出现两个隐私弹窗」后，全应用**不再调用**本方法：
   *   官方硬约束是「接入标准化托管后，首次打开应用系统会默认显示标准化隐私弹窗，
   *   请勿在应用中自行实现弹窗展示隐私声明，否则发布审核将被驳回」。
   *   系统那次弹窗是不可控的（用户卸载重装、撤销同意后重开都会由系统弹），
   *   我们任何一处再调这个方法，用户就会看到连续两个内容相同的弹窗。
   *
   * 需要"再问一次"的场景交给系统：撤销同意请用 `privacyManager.disableService()`，
   * 撤销后重开应用系统会自己重弹。
   *
   * 保留实现的原因：`PrivacyHosted` 是隐私能力的唯一出口，留一份可读的实现便于对照官方语义；
   * 若将来官方口径变化（例如允许应用内主动补弹），改调用点即可，不必重新查阅文档。
   * **新增调用前必须先核对官方 FAQ，确认不是「自行实现隐私弹窗」。**
   */
  static async requestConsent(ctx: common.UIAbilityContext): Promise<boolean> {
    try {
      const res = await privacyManager.requestAppPrivacyConsent(ctx);
      if (res === null || res === undefined) {
        return false;
      }
      const list = res.results;
      if (list === null || list === undefined || list.length === 0) {
        return true; // 接口正常返回但无明细：按「系统已承接」处理，避免重复弹窗
      }
      for (let i = 0; i < list.length; i++) {
        if (list[i].result !== PrivacyHosted.RESULT_AGREED) {
          return false; // 用户拒签某一项 → 交回自建流程，不写本地标记
        }
      }
      return true;
    } catch (e) {
      return false;
    }
  }
}
