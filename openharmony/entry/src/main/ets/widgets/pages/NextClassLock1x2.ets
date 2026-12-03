/**
 * NextClassLock1x2 — 锁屏卡片 1*2（胶囊形）
 *
 * 锁屏下 1*2 会被按**最大圆角**裁成胶囊（左右两端半圆），所以内容只能占
 * 中间那一段：左右各留半个卡高的内边距，否则首字和末字会被圆角吃掉。
 *
 * 版式（横条）：左侧「课程名 + 时间 · 教室」，右侧「剩余分钟 + 单位」。
 * 右侧数字用大字做视觉锚点，用户解锁前扫一眼就能读到「还有 25 分钟」。
 *
 * 数据与配色口径与 1*1、2*2 完全一致，分钟数同样在卡片侧按当前时间重算。
 */
import { CardKit, NextSlot, nowMinutes, parseNext, tapBlocked } from '../CardKit';

let lockStorage1x2 = new LocalStorage();

@Entry(lockStorage1x2)
@Component
struct NextClassLock1x2 {
  @LocalStorageProp('isDark') isDark: boolean = false;
  @LocalStorageProp('nextClassState') nextClassState: string = 'none';
  @LocalStorageProp('nextClassJson') nextClassJson: string = '{}';
  @LocalStorageProp('nextClassLabel') nextClassLabel: string = '';
  @LocalStorageProp('lblOngoing') lblOngoing: string = '';
  /** 单位词「分钟」：不能拿「还有 {0} 分钟」去掉占位符来凑（中文会留下「还有 分钟」） */
  @LocalStorageProp('lblMinuteUnit') lblMinuteUnit: string = '';
  @LocalStorageProp('lblNoMoreToday') lblNone: string = '';
  @LocalStorageProp('textColor') textColor: string = '';
  /**
   * 用户自定义的卡片底色（'' = 用默认卡底）。
   *
   * 与 textColor 分开读：textColor 决定「是否走壁纸透明」，这个决定「底色画成什么」。
   * 合成一个字段会让「设了实色底 + 系统也下发了反色」变成透明底配自定义字色。
   * 非法值在 Ability 侧已被清成空串，卡片侧不再重复校验（渲染进程越简单越稳）。
   */
  @LocalStorageProp('cardBg') cardBg: string = '';

  private tappedAt: number = 0;
  private cacheJson: string = '';
  private cacheSlot: NextSlot | null = null;

  private slot(): NextSlot | null {
    if (this.nextClassJson === this.cacheJson) {
      return this.cacheSlot;
    }
    this.cacheJson = this.nextClassJson;
    this.cacheSlot = parseNext(this.nextClassJson);
    return this.cacheSlot;
  }

  private liveOngoing(): boolean {
    const n: NextSlot | null = this.slot();
    if (n === null || n.d > 0) {
      return false;
    }
    const a: number = n.sm === undefined ? -1 : n.sm as number;
    const b: number = n.em === undefined ? -1 : n.em as number;
    if (a >= 0 && b > a) {
      const nowMin: number = nowMinutes();
      return nowMin >= a && nowMin < b;
    }
    return this.nextClassState === 'ongoing';
  }

  private bigNumber(): string {
    const n: NextSlot | null = this.slot();
    if (n === null) {
      return '--';
    }
    const a: number = n.sm === undefined ? -1 : n.sm as number;
    const b: number = n.em === undefined ? -1 : n.em as number;
    if (a < 0) {
      return n.m > 0 ? `${n.m}` : '--';
    }
    const nowMin: number = nowMinutes();
    if (b > a && nowMin >= a && nowMin < b) {
      const left: number = b - nowMin;
      return left > 0 ? `${left}` : '0';
    }
    const left: number = a - nowMin;
    return left > 0 ? `${left}` : '--';
  }

  private unitText(): string {
    if (this.liveOngoing()) {
      return this.lblOngoing.length > 0 ? this.lblOngoing : '';
    }
    const n: NextSlot | null = this.slot();
    if (n === null || n.d > 0) {
      return this.lblNone.length > 0 ? this.lblNone : '';
    }
    return this.lblMinuteUnit;
  }

  private courseName(): string {
    const n: NextSlot | null = this.slot();
    return n === null ? this.lblNone : n.n;
  }

  /** 副行：时间 · 教室（任一为空就只显示另一个，都不显示则整行不画） */
  private subText(): string {
    const n: NextSlot | null = this.slot();
    if (n === null) {
      return '';
    }
    const time: string = `${n.s}-${n.e}`;
    if (n.r.length === 0) {
      return time;
    }
    return `${time} · ${n.r}`;
  }

  private open(): void {
    if (tapBlocked(this.tappedAt)) {
      return;
    }
    postCardAction(this, { action: 'router', abilityName: 'EntryAbility', params: { open: 'next-class' } });
  }

  build() {
    Row() {
      // 左侧：课名 + 时间/教室
      Column() {
        Text(this.courseName())
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (this.subText().length > 0) {
          Text(this.subText())
            .fontSize(9)
            .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 2 })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .justifyContent(FlexAlign.Center)

      // 右侧：剩余分钟（视觉锚点）
      Column() {
        Text(this.bigNumber())
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
          .maxLines(1)
        if (this.unitText().length > 0) {
          Text(this.unitText())
            .fontSize(8)
            .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 1 })
        }
      }
      .alignItems(HorizontalAlign.End)
      .justifyContent(FlexAlign.Center)
      .margin({ left: 8 })
    }
    .width('100%')
    .height('100%')
    // 胶囊卡左右两端是半圆：左右各留 18 的内边距，首末字才不会被圆角吃掉
    .padding({ left: 18, right: 18, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(CardKit.cardBg(this.isDark, this.textColor, this.cardBg))
    .borderRadius(999)
    .onClick(() => {
      this.open();
    })
  }
}