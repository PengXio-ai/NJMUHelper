/**
 * 离线提示条（全应用统一样式）—— 「为什么数字没变 / 为什么列表是空的」的唯一说明位。
 *
 * ── 为什么必须抽成组件（2026-11-07，第 9 轮）──
 * 改前只有学业页手写了一份离线提示，其余页面（考试 / 一卡通 / 图书馆 / 校历 / 通知中心 /
 * 成绩 / 课表）在完全离线时**没有任何提示**：数据从缓存里读出来了，但用户看到的是一个
 * 和在线时一模一样的界面，于是"上周的成绩""昨天的余额"被当成实时值，或者反过来——
 * 列表空的时候以为是功能坏了。两种误读的代价都比多一条提示大。
 *
 * ── 视觉口径（与首页 sessionBanner 一致，别再自创）──
 *   · 淡底 `bg_chip` + 1px `divider` 描边，**不用实心警示色**：离线不是错误，是状态；
 *   · 左侧 6vp 状态色点（不是整条色条，避免和"错误横幅"混淆）；
 *   · 两行结构：第一行结论（离线 · 显示本机缓存），第二行数据年龄 / 从没同步过；
 *   · 右侧胶囊按钮固定宽，`flexShrink` 默认 0 ⇒ 不会被长文案顶出去（见 MEMORY 布局让位）。
 *
 * ── 用法 ──
 *   if (!this.netOnline && !JwApi.USE_MOCK) {
 *     OfflineBar({
 *       detail: NetState.cacheAgeDetail([DataStore.KEY_EXAMS], T('考试安排')),
 *       onAction: () => { this.load(true); }
 *     })
 *   }
 *   `action` 传空串 = 不显示按钮（例如纯展示型页面、或页面本身没有可重试的入口）。
 */
import { T } from '../../common/I18n';
import { AppearanceStore } from '../../common/AppearanceStore';
import { GlassMaterial } from '../../common/GlassMaterial';

@Component
export struct OfflineBar {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /** 灰字广播依赖登记：广播时本组件重算 grayTertiary 文本色 */
  @StorageProp('grayTick') grayTick: number = 0;
  /** 第一行结论。缺省用通用口径，页面语义更强时覆盖（如「离线 · 显示上次同步的学业数据」） */
  @Prop title: string = T('离线 · 正在显示本机缓存');
  /** 第二行：数据年龄 / 「本机还没有成功同步过…」。空串则该行不占位 */
  @Prop detail: string = '';
  /** 右侧按钮文字；空串 = 不显示按钮 */
  @Prop action: string = T('重试');
  /** 底部外边距（各页内容间距不同，默认 12 与学业页一致） */
  @Prop marginBottom: number = 12;
  onAction: () => void = () => {
  };

  build() {
    Row() {
      Column()
        .width(6)
        .height(6)
        .borderRadius(3)
        .backgroundColor($r('app.color.accent_orange'))
        .margin({ top: 5 })

      Column() {
        Text(this.title)
          .fontSize(12)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor($r('app.color.text_primary'))
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.detail.length > 0) {
          Text(this.detail)
            .fontSize(11)
            // 第二行是「数据是哪天的」——用户据此判断要不要重试，属于要读的信息。
            // text_tertiary 在白卡上只有 3.12:1（11fp 下基本糊掉），抬到 secondary 4.75:1。
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .width('100%')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 2 })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 8 })

      // 固定宽按钮：Row 子节点 flexShrink 默认 0，但文字太长时仍会把按钮挤到裁切区，
      // 所以按钮自己不给 layoutWeight，左侧内容块已经吃掉剩余宽度
      if (this.action.length > 0) {
        Text(this.action)
          .fontSize(11)
          .fontColor($r('app.color.brand'))
          .maxLines(1)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .border({ width: 1, color: $r('app.color.brand') })
          .borderRadius(10)
          .margin({ left: 8 })
          .onClick(() => {
            this.onAction();
          })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 12, right: 10, top: 9, bottom: 9 })
    .borderRadius(12)
    .backgroundColor($r('app.color.bg_chip'))
    .border({ width: 1, color: $r('app.color.divider') })
    .margin({ bottom: this.marginBottom })
  }
}
