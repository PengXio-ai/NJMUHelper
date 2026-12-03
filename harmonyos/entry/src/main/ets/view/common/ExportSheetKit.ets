/**
 * 导出面板的公共控件（学业情况页 / 成绩页共用）
 *
 * ── 为什么要抽 ──
 * 两个导出面板原来各写一份，外观已经开始分叉：
 *   · 学业页勾选圈**选中只是一个实心圆**，没有对勾 —— 用户看不出"这是选中了"还是"这是个色块"；
 *   · 成绩页有"全选 / 已选 N 门"，学业页没有 —— 同样是"选内容再导出"，两页的心智模型不一致；
 *   · 描述文字一个用 text_tertiary（3.12:1，小字看不清）、一个用 secondary。
 *
 * 统一口径：
 *   · 复选框 20vp、圆角 10、选中 = 主题色实底 + 白色对勾（`checkmark_sel`，矢量图，不依赖字体）；
 *   · 标题 15fp / 描述 11fp（`text_secondary`，要读的字不能用 tertiary）；
 *   · 整行可点（44vp 以上高度），行间用 divider 分隔，与设置页的行节奏一致。
 */
import { T } from '../../common/I18n';
import { AppearanceStore } from '../../common/AppearanceStore';
import { GlassMaterial } from '../../common/GlassMaterial';
import { SensitiveText } from '../../common/PrivacyShield';

/** 复选框：选中 = 主题色实底 + 对勾（不用字符 ✓，避免字体缺字变成豆腐块） */
@Component
export struct ExportCheckBox {
  @Prop checked: boolean = false;

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(20)
        .height(20)
        .borderRadius(10)
        .border({
          width: 1.5,
          color: this.checked ? $r('app.color.brand') : $r('app.color.divider')
        })
        .backgroundColor(this.checked ? $r('app.color.brand') : Color.Transparent)
      if (this.checked) {
        Image($r('app.media.checkmark_sel'))
          .width(11)
          .height(11)
          // brand_on = 主题色实底上的字色（浅色白 / 深色近黑），与徽标同一口径
          .fillColor($r('app.color.brand_on'))
          .draggable(false)
      }
    }
    .width(20)
    .height(20)
  }
}

/** 导出勾选行：标题 + 描述 +（可选）右侧数值 + 复选框 */
@Component
export struct ExportCheckRow {
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @StorageProp('grayTick') grayTick: number = 0;
  /** 「隐藏敏感数字」开关版本号：分数 trailing 的马赛克跟随它刷新 */
  @StorageProp('privacyRev') privacyRev: number = 0;
  @Prop title: string = '';
  @Prop desc: string = '';
  /** 右侧辅助文本（成绩页显示分数，学业页留空）。统一中性色： |
   *  勾选面板里分数是"识别哪门课"的辅助信息，用及格红/绿会跟"选中"抢注意力 */
  @Prop trailing: string = '';
  @Prop checked: boolean = false;
  /** 行下方是否画分隔线（末行传 false） */
  @Prop divider: boolean = true;
  onToggle: () => void = () => {
  };

  build() {
    Column() {
      Row() {
        Column() {
          Text(this.title)
            .fontSize(15)
            .fontWeight(this.fwMode === 'follow'
              ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor($r('app.color.text_primary'))
            .width('100%')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.desc.length > 0) {
            Text(this.desc)
              .fontSize(11)
              // 描述是要读的信息（"导出后会包含什么"），tertiary 3.12:1 在 11fp 下几乎糊掉
              .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
              .width('100%')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 2 })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (this.trailing.length > 0) {
          Text(this.trailing)
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
            .blur(SensitiveText.blurOf(this.privacyRev))
            .maxLines(1)
            .margin({ left: 10, right: 10 })
        }

        ExportCheckBox({ checked: this.checked })
          .margin({ left: 2 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .constraintSize({ minHeight: 52 })
      .padding({ top: 8, bottom: 8 })
      .onClick(() => {
        this.onToggle();
      })

      if (this.divider) {
        Divider()
          .color($r('app.color.divider'))
          .opacity(0.7)
      }
    }
    .width('100%')
    .accessibilityGroup(true)
    .accessibilityText(`${this.title}${this.checked ? T('已选中') : T('未选中')}`)
  }
}
