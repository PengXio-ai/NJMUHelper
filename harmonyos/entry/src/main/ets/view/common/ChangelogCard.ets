/**
 * 单条更新日志卡片（关于应用页「最近 5 条」与更新日志页「全部历史」共用，保证样式一致）
 *
 * 卡片统一走 `MaterialCard` 承载：材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时
 * 卡片自身的底色/磨砂/亮边/阴影一并让出，所以整张卡只剩一层视觉（就是沉浸光感材质本身），
 * 不会出现「材质盖住卡片」或两层卡片。光感关闭时按构造参数回落为原来的纯色/毛玻璃卡片。
 *
 * 本卡是**成排**的更新日志卡（相邻卡片只隔 14vp），故传 `cardMaterialShadow: false`：
 * 材质仍照常渲染，只是不带 applyShadow 那层投影——投影会在卡间缝隙里叠成一条暗带。
 */
import { GlassMaterial } from '../../common/GlassMaterial';
import { MaterialCard } from './MaterialCard';
import { MaterialButton } from './MaterialButton';
import { AppearanceStore } from '../../common/AppearanceStore';
import { Theme } from '../../common/ThemeUtil';
import { pasteboard } from '@kit.BasicServicesKit';
import { T } from '../../common/I18n';

@Component
export struct ChangelogCard {
  /** 深浅色订阅：Theme.colorOf 内部读 AppStorage 不登记响应式依赖，必须声明本字段才能重绘 */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @Prop version: string = '';
  @Prop date: string = '';
  /** 灰字广播订阅：颜色表达式需传 this.grayTick 才登记响应式依赖（否则改色不实时刷新） */
  @StorageProp('grayTick') grayTick: number = 0;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /** 该版本的条目文本（静态数据，无需响应式） */
  items: string[] = [];
  /**
   * 卡头是否可点折叠（更新日志页用；关于应用页只展示最新一条，不需要折叠，保持 false）。
   * 为 false 时不画箭头、卡头也不可点 —— 关于页的卡片外观与行为完全不变。
   */
  @Prop headerToggle: boolean = false;
  /** 卡头点击回调（父页面翻转展开状态） */
  onHeaderClick: () => void = () => {
  };
  /** 沉浸光感开关（右上角复制胶囊的材质判定）与主题色（胶囊文字色），订阅保证切换后即时刷新 */
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  @StorageProp('themeColor') themeColor: string = 'green';

  /** 复制本版本更新日志到剪贴板（文本与卡片展示一致：分组标记去前缀、逐条前缀「·」） */
  private copyLogs(): void {
    let text: string = `南依助手 v${this.version}（${this.date}）更新日志\n`;
    for (let i: number = 0; i < this.items.length; i++) {
      const it: string = this.items[i];
      const clean: string = (it.startsWith('@新增@') || it.startsWith('@修复@')) ? it.substring(3) : it;
      text += `· ${clean}\n`;
    }
    try {
      pasteboard.getSystemPasteboard().setDataSync(pasteboard.createPlainTextData(text));
      this.getUIContext().getPromptAction().showToast({ message: `已复制 v${this.version} 更新日志` });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: '复制失败' });
    }
  }

  build() {
    // 原 Stack 上的 backgroundColor / systemMaterial / 磨砂 / 边框 / 阴影 / 圆角 / 外边距
    // 全部改走 card* 参数（尾随闭包初始化的自定义组件之后不能再链式加属性）；
    // 原来的 16vp 内边距挂内部内容容器（这里是 MaterialCard 的 cardPadding，落在内容容器上）。
    MaterialCard({
      cardRadius: 16,
      cardPadding: 16,
      cardAlignItems: ItemAlign.Start,
      cardMaterialShadow: false,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { bottom: 14 }
    }) {
      Column() {
        Row() {
          // 「版本号 + 日期 + 箭头」整块可点：点它把本版本收起来（更新日志页用）。
          // 「复制」胶囊必须留在可点区**外面**——包进去的话点一次复制会顺带把卡片收起，
          // 用户看到的是「复制成功了，但内容没了」。
          Row() {
            Text(`v${this.version}`)
              .fontSize(15)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
              .fontColor($r('app.color.text_primary'))
            Text(`  ${this.date}`)
              .fontSize(12)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            if (this.headerToggle) {
              // 展开态箭头朝下（表示「点这里收起」）；收起后的轻量行由页面自己画朝右箭头
              Image($r('app.media.chevron_right'))
                .width(13)
                .height(13)
                .fillColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                .rotate({ angle: 90 })
                .margin({ left: 5 })
            }
          }
          .alignItems(VerticalAlign.Center)
          .height(26)
          .onClick(() => {
            if (this.headerToggle) {
              this.onHeaderClick();
            }
          })

          Blank()
          // 右上角「复制」小胶囊：一键复制本版本更新日志（走 MaterialButton 的 Toggle 承载层 → 支持沉浸光感）
          MaterialButton({
            btnRadius: 9,
            btnBg: $r('app.color.bg_chip'),
            btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
            btnBorderW: GlassMaterial.borderWidth(),
            btnBorderC: GlassMaterial.borderColor(),
            btnOnClick: () => { this.copyLogs(); }
          }) {
            Text(T('复制'))
              .fontSize(11)
              .fontColor(Theme.colorOf(this.themeColor))
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ bottom: 8 })

        ForEach(this.items, (item: string) => {
          // 分组标题（@新增@ / @修复@ 开头 → 渲染为品牌色加粗小标题）
          if (item.startsWith('@新增@') || item.startsWith('@修复@')) {
            Text(item.substring(3))
              .fontSize(13)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
              .fontColor($r('app.color.brand'))
              .width('100%')
              .margin({ top: 6, bottom: 2 })
          } else {
            Row() {
              Text('·')
                .fontSize(13)
                .fontColor($r('app.color.brand'))
                .margin({ right: 8 })
              Text(item)
                .fontSize(13)
                .lineHeight(20)
                .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                .layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
            .margin({ bottom: 6 })
          }
        }, (item: string) => item)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }
}
