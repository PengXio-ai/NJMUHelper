/**
 * 应用内隐私遮挡层（「离开时自动遮挡」的可视部分）
 *
 * 与 `AntiPeepOverlay` 的分工：
 *  - `AntiPeepOverlay`：DLP 判定「有旁人正在看」时的动态遮罩（需要系统 ACL 权限，
 *    现网包里拿不到，长期处于不触发状态）；
 *  - 本组件：不依赖任何权限 —— 用户切后台超过 30 秒再回来时先盖一层，轻触才揭示。
 *    这是当前 ACL 条件下**唯一真正会生效**的防窥手段。
 *
 * 三条硬要求：
 *  1. **纯不透明**：不加 opacity、不靠 blur 糊弄（半透明等于没遮）。
 *  2. **永远有出口**：整层可点，轻触即揭示。遮罩类组件没有出口 = 用户被锁在门外。
 *  3. **吃掉触摸**：`HitTestMode.Block`，否则触摸穿透下去，旁人能点到下面的按钮。
 *
 * 用法：放在页面根 Stack 的最后一位（MainView 里与 AntiPeepOverlay 并列即可）。
 */
import { AppearanceStore } from '../../common/AppearanceStore';
import { PrivacyShield } from '../../common/PrivacyShield';
import { T } from '../../common/I18n';

@Component
export struct PrivacyShieldOverlay {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 是否处于遮挡态（PrivacyShield 单点写入） */
  @StorageProp('privacyShield') shielded: boolean = false;
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;

  build() {
    if (this.shielded) {
      Column() {
        Image($r('app.media.eye_off'))
          .width(46)
          .height(46)
          .fillColor($r('app.color.text_tertiary'))
          .opacity(0.55)
          .margin({ bottom: 18 })

        Text(T('内容已遮挡'))
          .fontSize(17)
          .fontColor($r('app.color.text_primary'))
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .margin({ bottom: 8 })

        Text(T('轻触屏幕查看'))
          .fontSize(13)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ bottom: 4 })

        Text(T('在公共场合使用建议保持开启'))
          .fontSize(11.5)
          .fontColor($r('app.color.text_tertiary'))
          .opacity(0.7)
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      // 纯不透明：底色就是页面底色，内容一个字都透不出来
      .backgroundColor($r('app.color.bg_page'))
      // 吃掉触摸，避免点击穿透到下面的按钮
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => {
        PrivacyShield.reveal();
      })
      .transition(TransitionEffect.OPACITY.animation({ duration: 140, curve: Curve.FastOutSlowIn }))
    }
  }
}
