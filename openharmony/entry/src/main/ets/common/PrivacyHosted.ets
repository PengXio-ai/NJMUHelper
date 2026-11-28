/**
 * 隐私声明托管 —— **OpenHarmony 版为空实现**（华为版见 git 历史的 AppGalleryKit 分支）。
 *
 * 为什么开鸿版没有：`@kit.AppGalleryKit` → `privacyManager` 是华为应用市场（AGC）的能力，
 *   OpenHarmony SDK 里不存在。开鸿设备不走 AGC 分发，也就没有「系统托管隐私弹窗」这回事。
 *
 * 设计底线（与华为版一致）：**托管是加分项，不是必经之路**。
 *   三个查询口一律返回「不可用 / 未同意」，`requestConsent()` 恒返回 false ⇒
 *   调用方（OnboardingPage / Index）自动走自建「两项协议勾选」流程，绝不出现
 *   「点了同意没反应」。
 *
 * ⚠ 与华为版的差别只有一处需要知情：华为版集成托管后**不得自行再弹隐私声明**（会被审核驳回）；
 *   开鸿版没有托管，**必须**自己弹自建协议页 —— 这正是返回 false 的效果，不是遗漏。
 */

import { common } from '@kit.AbilityKit';

export class PrivacyHosted {
  /**
   * 托管服务是否可用 —— 开鸿版恒 false（没有 AGC，也没有系统隐私托管）。
   * 调用方据此显示自建的「两项协议勾选」。
   */
  static isHostedAvailable(): boolean {
    return false;
  }

  /** 系统侧是否已记录「用户已同意」—— 开鸿版恒 false，本地标记由自建流程自己写 */
  static isAgreedInSystem(): boolean {
    return false;
  }

  /**
   * 监听签署结果公共事件 —— 开鸿版无此事件，空实现。
   * 保留方法签名，避免 EntryAbility 里的调用点分叉。
   */
  static subscribeConsent(_onAgreed: () => void): void {
    // 无系统托管事件可订阅：同意动作完全由自建协议页回调驱动
  }

  /**
   * 拉起系统托管隐私弹窗 —— 开鸿版恒 false（系统不接管）。
   * 调用方**必须**继续走自建流程。
   */
  static async requestConsent(_ctx: common.UIAbilityContext): Promise<boolean> {
    return false;
  }
}