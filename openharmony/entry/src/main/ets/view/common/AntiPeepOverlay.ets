/**
 * 防窥蒙层组件（全局状态驱动）
 *
 * 当系统判定「非机主正在观看」时，在页面内容上方覆盖一层整屏蒙层遮挡敏感信息。
 *
 * ── 和旧版的两点差别 ─────────────────────────────────────────────────
 *  1. **不再由页面传 @Prop**：直接订阅 AppStorage 的 `peepHidden`，
 *     由 AntiPeepManager 单点写入。好处是页面不用再维护 `@State isPeeped`
 *     和回调，也就不存在"页面已销毁、回调仍写已销毁状态"的隐患。
 *     （@StorageProp 的键必须是字面量，故这里写字面量而非 AntiPeepManager.KEY_HIDDEN）
 *  2. **视觉升级**：品牌色柔光渐变 + 磨砂圆底图标，深浅色都靠主题色资源派生，
 *     不硬编码底色；各层用 opacity 控强度，避免不同主题下糊成一块。
 *
 * 用法：放在页面根 Stack 的子节点最后一位即可，不占布局（未窥屏时整块不渲染）。
 */
import { AppearanceStore } from '../../common/AppearanceStore';
import { GlassMaterial } from '../../common/GlassMaterial';
import { T } from '../../common/I18n';

@Component
export struct AntiPeepOverlay {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 是否检测到窥屏（由 AntiPeepManager 写入 AppStorage，全应用共用一个真值） */
  @StorageProp('peepHidden') isPeeped: boolean = false;
  /** 灰字广播订阅：颜色表达式需传 this.grayTick 才登记响应式依赖（否则改色不实时刷新） */
  @StorageProp('grayTick') grayTick: number = 0;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;

  build() {
    if (this.isPeeped) {
      Stack() {
        // 上半偏亮、下半收敛的品牌色柔光：纯色块会显得像"加载失败"，渐变更像保护层
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: 165,
            colors: [
              [$r('app.color.brand'), 0.0],
              [$r('app.color.brand'), 1.0]
            ]
          })
          .opacity(0.10)

        Column() {
          // 图标：磨砂圆底 + 品牌色线条
          Stack() {
            Column()
              .width(96)
              .height(96)
              .borderRadius(48)
              .backgroundColor($r('app.color.brand'))
              .opacity(0.12)
            Column()
              .width(96)
              .height(96)
              .borderRadius(48)
              .border({ width: 1, color: $r('app.color.brand') })
              .opacity(0.26)
            Image($r('app.media.eye_off'))
              .width(44)
              .height(44)
              .fillColor($r('app.color.brand'))
          }
          .width(96)
          .height(96)
          .margin({ bottom: 22 })

          Text(T('防窥保护已启动'))
            .fontSize(19)
            .fontColor($r('app.color.text_primary'))
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
            .margin({ bottom: 10 })

          Text(T('检测到非机主观看，敏感信息已隐藏'))
            .fontSize(13.5)
            .textAlign(TextAlign.Center)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .fontStyle(GlassMaterial.styleItalic(this.grayTick))
            .fontWeight(GlassMaterial.styleWeight(this.grayTick))
            .linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .margin({ bottom: 6 })

          // 文案不再写"手机"：这层蒙层现在挂在 MainView 全局，
          // 平板 / 2in1 / 智慧屏上也会出现，"请面向手机解锁"会自相矛盾
          Text(T('请正视设备解锁后查看'))
            .fontSize(13.5)
            .textAlign(TextAlign.Center)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .fontStyle(GlassMaterial.styleItalic(this.grayTick))
            .fontWeight(GlassMaterial.styleWeight(this.grayTick))
            .linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        }
        .width('100%')
        // 大屏限宽：PC / 平板横屏下 width('100%') 会让两行说明文字各拉一百多个字符，
        // 整块看着像一条散开的横幅。夹到 420vp 后与手机上的观感一致。
        .constraintSize({ maxWidth: 420 })
        .padding({ left: 32, right: 32 })
        .justifyContent(FlexAlign.Center)
      }
      .width('100%')
      .height('100%')
      .alignContent(Alignment.Center)
      .backgroundColor($r('app.color.bg_page'))
      .backdropBlur(24)
      // ★ 必须完全不透明：改前留了 0.97，底下那张 GPA 卡有 3% 透出来，
      //   截图放大仍能读出分数 —— 安全层不能"大致挡住"。
      .opacity(1)
      // ★ 必须吃掉触摸：蒙层出现时若 touches 继续穿透，旁人可以直接点到下面的
      //   「退出登录」「显示成绩」之类按钮。HitTestMode.Block = 本节点响应且不向下传递。
      .hitTestBehavior(HitTestMode.Block)
      // 进场/退场淡入淡出，避免窥屏瞬间整屏"啪"一下白掉
      .transition(TransitionEffect.OPACITY.animation({ duration: 140, curve: Curve.FastOutSlowIn }))
    }
  }
}
