/**
 * `@kit.AppGalleryKit` → `privacyManager` 的 OpenHarmony 空实现层。
 *
 * 华为版用「隐私声明托管」把首次启动的隐私弹窗交给应用市场（AGC）：系统自己弹、自己记签署状态。
 * OpenHarmony SDK 里没有 AppGalleryKit，开鸿设备也不走 AGC 分发，因此不存在系统托管。
 *
 * 设计底线（与华为版一致）：**托管是加分项，不是必经之路**。
 *   这里每个方法都抛异常，`PrivacyHosted` 里逐层 try/catch 会把异常吃成
 *   `false` / `''` ⇒ 调用方自动走自建「两项协议勾选」流程，绝不出现「点了同意没反应」。
 *
 * ⚠ 与华为版的唯一行为差别：华为版接托管后**不得**再自弹隐私声明（会被审核驳回）；
 *   开鸿版没有托管，**必须**自建协议页 —— 这正是这里恒抛异常的效果，不是遗漏。
 */
import { common } from '@kit.AbilityKit';

/** 协议链接项（type：1=隐私声明，2=用户协议） */
export interface PrivacyLinkInfo {
  type: number;
  url: string;
}

/** 托管状态（type：1=完整模式，即已开通托管） */
export interface AppPrivacyMgmtInfo {
  type: number;
  privacyInfo?: PrivacyLinkInfo[];
}

/** 单项签署结果（result：1=已同意） */
export interface AppPrivacyResult {
  result: number;
}

/** 主动拉起弹窗的返回 */
export interface AppPrivacyConsentResult {
  results: AppPrivacyResult[];
}

class PrivacyManagerCompat {
  /** 开鸿没有托管 ⇒ 恒抛错，调用方 catch 后判定「未托管」 */
  getAppPrivacyMgmtInfo(): AppPrivacyMgmtInfo | null {
    throw new Error('AppGalleryKit unavailable on OpenHarmony');
  }

  /** 开鸿没有系统签署记录 ⇒ 恒抛错，调用方 catch 后按「未同意」处理 */
  getAppPrivacyResult(): AppPrivacyResult[] {
    throw new Error('AppGalleryKit unavailable on OpenHarmony');
  }

  /** 开鸿无法拉起系统弹窗 ⇒ 恒抛错，调用方 catch 后返回 false，转自建流程 */
  async requestAppPrivacyConsent(_ctx: common.UIAbilityContext): Promise<AppPrivacyConsentResult> {
    throw new Error('AppGalleryKit unavailable on OpenHarmony');
  }

  /** 撤销同意 —— 开鸿无托管，空实现即可（不让调用点编译不过） */
  disableService(): void {
  }
}

/** 与真实 SDK 同名的调用面 */
export const privacyManager: PrivacyManagerCompat = new PrivacyManagerCompat();
