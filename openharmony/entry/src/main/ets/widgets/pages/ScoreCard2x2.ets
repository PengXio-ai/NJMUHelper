/**
 * ScoreCard2x2 — 学业成绩卡片（2*2 / 2*4）
 *
 * 2*2：GPA 大字 + 学分进度条 + 排名/学分
 * 2*4：GPA + 学期 + 分隔线 + 排名/学分 + 学分进度条（视觉更饱满）
 *
 * 数据全部来自本地缓存（payload 里的 score*），卡片不做任何网络请求；
 * 点整卡进「学业情况」页，点右下角刷新标签原地重刷。
 */
import { CardKit, HIT_H, HIT_W, tapBlocked } from '../CardKit';

let scoreStorage = new LocalStorage();

@Entry(scoreStorage)
@Component
struct ScoreCard2x2 {
  @LocalStorageProp('isDark') isDark: boolean = false;
  @LocalStorageProp('formSize') formSize: string = '2*2';
  @LocalStorageProp('hasScore') hasScore: boolean = false;
  @LocalStorageProp('scoreGpa') scoreGpa: string = '--';
  @LocalStorageProp('scoreRank') scoreRank: string = '--';
  @LocalStorageProp('scoreCredit') scoreCredit: string = '--';
  @LocalStorageProp('scoreTerm') scoreTerm: string = '';
  @LocalStorageProp('scorePercent') scorePercent: number = 0;
  @LocalStorageProp('refreshLabel') refreshLabel: string = '';
  @LocalStorageProp('lblScoreTitle') lblTitle: string = '';
  @LocalStorageProp('lblNoScore') lblNoScore: string = '';
  @LocalStorageProp('lblSignInHint') lblHint: string = '';
  @LocalStorageProp('lblOpenAcademic') lblOpen: string = '';
  @LocalStorageProp('lblRank') lblRank: string = '';
  @LocalStorageProp('lblCredit') lblCredit: string = '';
  @LocalStorageProp('lblGpa') lblGpa: string = 'GPA';
  /** 系统下发的反色主文字色（背板透明卡片）；空串＝没下发，退回不透明卡底 + 标准配色 */
  @LocalStorageProp('textColor') textColor: string = '';
  /**
   * 用户自定义的卡片底色（'' = 用默认卡底）。
   *
   * 与 textColor 分开读：textColor 决定「是否走壁纸透明」，这个决定「底色画成什么」。
   * 合成一个字段会让「设了实色底 + 系统也下发了反色」变成透明底配自定义字色。
   * 非法值在 Ability 侧已被清成空串，卡片侧不再重复校验（渲染进程越简单越稳）。
   */
  @LocalStorageProp('cardBg') cardBg: string = '';

  private wide(): boolean {
    return this.formSize === '2*4' || this.formSize === '4*4';
  }

  /** 点过刷新热区的时刻：挡住系统补到根节点的那次 click（否则一刷新就跳进应用） */
  private tappedAt: number = 0;

  private refresh(): void {
    this.tappedAt = Date.now();
    postCardAction(this, { action: 'message', params: { msgTest: 'refresh' } });
  }

  private open(): void {
    if (tapBlocked(this.tappedAt)) {
      return;
    }
    postCardAction(this, { action: 'router', abilityName: 'EntryAbility', params: { open: 'academic' } });
  }

  /** 刷新热区：药丸按钮（裸 8vp 灰字既点不准也看不出能点） */
  @Builder
  refreshPill() {
    Row() {
      Text(this.refreshLabel)
        .fontSize(8)
        .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
        .maxLines(1)
    }
    .height(HIT_H)
    .constraintSize({ minWidth: HIT_W })
    .padding({ left: 8, right: 8 })
    .borderRadius(HIT_H / 2)
    .backgroundColor(CardKit.surfaceOn(this.isDark, this.textColor, CardKit.hit(this.isDark)))
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.refresh();
    })
  }

  /** 学分进度条：0 或无数据时不画（画一条空条会被误读成「已修 0 学分」） */
  private showBar(): boolean {
    return this.hasScore && this.scorePercent > 0;
  }

  private barPercent(): number {
    return Math.max(2, Math.min(100, this.scorePercent));
  }

  @Builder
  metric(value: string, label: string) {
    Column() {
      Text(value)
        .fontSize(this.wide() ? 17 : 13)
        .fontWeight(FontWeight.Bold)
        .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(label)
        .fontSize(this.wide() ? 9 : 8)
        .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
        .margin({ top: this.wide() ? 2 : 1 })
        .maxLines(1)
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      Row() {
        Text(this.lblTitle)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
          .maxLines(1)
        Blank()
        this.refreshPill()
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.hasScore) {
        Row() {
          Text(this.scoreGpa)
            .fontSize(this.wide() ? 40 : 28)
            .fontWeight(FontWeight.Bold)
            .fontColor(CardKit.accentOn(this.isDark, this.textColor))
            .maxLines(1)
          Text(this.lblGpa)
            .fontSize(9)
            .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
            .margin({ left: 4, bottom: 5 })
          Blank()
          if (this.showBar()) {
            Text(`${this.scorePercent}%`)
              .fontSize(10)
              .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
              .margin({ bottom: 5 })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)
        .margin({ top: this.wide() ? 6 : 3 })

        if (this.showBar()) {
          Row() {
            Row()
              .width(`${this.barPercent()}%`)
              .height(this.wide() ? 6 : 3)
              .borderRadius(this.wide() ? 3 : 2)
              .backgroundColor(CardKit.brand(this.isDark))
            Blank()
          }
          .width('100%')
          .height(this.wide() ? 6 : 3)
          .borderRadius(this.wide() ? 3 : 2)
          .backgroundColor(CardKit.surfaceOn(this.isDark, this.textColor, CardKit.chip(this.isDark)))
          .margin({ top: this.wide() ? 5 : 4 })
        }

        if (this.scoreTerm.length > 0) {
          Text(this.scoreTerm)
            .fontSize(8)
            .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 4 })
        }

        if (this.wide()) {
          Divider().color(CardKit.surfaceOn(this.isDark, this.textColor, CardKit.divider(this.isDark))).margin({ top: 7, bottom: 6 })
        } else {
          Blank().layoutWeight(1)
        }

        Row() {
          this.metric(this.scoreRank, this.lblRank)
          this.metric(this.scoreCredit, this.lblCredit)
        }
        .width('100%')

        // 2*4 高 320，去掉标题/大字/进度条/两列指标还剩 100 多 —— 直接把空留在底部
        // 会像"内容没加载完"。这里用 Blank 吸收，再把「点击进入学业情况」压到卡底当引导。
        if (this.wide()) {
          Blank()
          Text(this.lblOpen)
            .fontSize(9)
            .fontColor(CardKit.accentOn(this.isDark, this.textColor))
            .maxLines(1)
            .width('100%')
            .margin({ top: 8 })
        }
      } else {
        Column() {
          Text(this.lblNoScore)
            .fontSize(12)
            .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
          Text(this.lblHint)
            .fontSize(9)
            .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
            .margin({ top: 3 })
          Text(this.lblOpen)
            .fontSize(9)
            .fontColor(CardKit.accentOn(this.isDark, this.textColor))
            .margin({ top: 6 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .padding(12)
    .backgroundColor(CardKit.cardBg(this.isDark, this.textColor, this.cardBg))
    .borderRadius(16)
    .onClick(() => {
      this.open();
    })
  }
}
