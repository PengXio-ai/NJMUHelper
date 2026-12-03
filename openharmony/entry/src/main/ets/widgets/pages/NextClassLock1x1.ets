/**
 * NextClassLock1x1 — 锁屏卡片 1*1（圆形）
 *
 * 锁屏下系统会把方卡按**最大圆角**裁成圆形，所以：
 *  · 内容必须内缩到圆心安全区（半径的 0.71 倍内），否则四角文字会被裁掉；
 *  · 只放三行：剩余分钟数（大字）/ 分钟 / 教室。
 *    圆形卡的可视面积只有同尺寸方卡的 78%，塞第四行必然被裁。
 *
 * 数据来源与 2*2 桌面卡完全一致（nextClassState / nextClassJson / lbl*），
 * 分钟数在卡片侧按当前时间重算 —— payload 是生成时刻的快照，会过期。
 *
 * 配色：有 textColor（系统下发反色）就用反色画字、卡底全透明；
 * 没有就退回不透明卡底 + 标准配色。判据必须与 CardKit.cardBg 一致。
 */
import { CardKit, NextSlot, nowMinutes, parseNext, tapBlocked } from '../CardKit';

let lockStorage1x1 = new LocalStorage();

@Entry(lockStorage1x1)
@Component
struct NextClassLock1x1 {
  @LocalStorageProp('isDark') isDark: boolean = false;
  @LocalStorageProp('nextClassState') nextClassState: string = 'none';
  @LocalStorageProp('nextClassJson') nextClassJson: string = '{}';
  @LocalStorageProp('nextClassLabel') nextClassLabel: string = '';
  @LocalStorageProp('lblOngoing') lblOngoing: string = '';
  /** 单位词「分钟」：圆形卡只放单字，不能拿整句去裁 */
  @LocalStorageProp('lblMinuteUnit') lblMinuteUnit: string = '';
  @LocalStorageProp('lblNoMoreToday') lblNone: string = '';
  /** 系统下发的反色主文字色；空串＝没下发（退回不透明卡底） */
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

  /** 解析结果缓存：build 里要问好几次，只 parse 一次 */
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

  /**
   * 按**当前时间**判是否正在上课（与桌面卡同一口径）。
   * 直接信 payload 的 nextClassState 会在两次刷新之间说错话：
   * 课早下了卡片还写着「上课中」。
   */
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

  /** 大字：剩余分钟数（上课中显示剩余，否则显示距上课） */
  private bigNumber(): string {
    const n: NextSlot | null = this.slot();
    if (n === null) {
      return '--';
    }
    const a: number = n.sm === undefined ? -1 : n.sm as number;
    const b: number = n.em === undefined ? -1 : n.em as number;
    if (a < 0) {
      // 没有精确时刻：退回 Ability 算好的 m（可能略旧，但没有更好的来源）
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

  /** 大字下方的小字：分钟 / 上课中 */
  private unitText(): string {
    if (this.liveOngoing()) {
      return this.lblOngoing.length > 0 ? this.lblOngoing : '';
    }
    const n: NextSlot | null = this.slot();
    if (n === null || n.d > 0) {
      return this.lblNone.length > 0 ? this.lblNone : '';
    }
    // 圆形卡放不下整句「还有 25 分钟」，只显示单字单位（各语言都有独立词条）
    return this.lblMinuteUnit;
  }

  /** 第三行：教室（圆形卡只放这一个补充信息） */
  private roomText(): string {
    const n: NextSlot | null = this.slot();
    if (n === null || n.r.length === 0) {
      return '';
    }
    return n.r;
  }

  private open(): void {
    if (tapBlocked(this.tappedAt)) {
      return;
    }
    postCardAction(this, { action: 'router', abilityName: 'EntryAbility', params: { open: 'next-class' } });
  }

  build() {
    Column() {
      Text(this.bigNumber())
        .fontSize(30)
        .fontWeight(FontWeight.Bold)
        .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      if (this.unitText().length > 0) {
        Text(this.unitText())
          .fontSize(8)
          .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 1 })
      }

      if (this.roomText().length > 0) {
        // 圆形卡里不画分隔线：1*1 边长约 79vp，内接正方形只有 56vp，
        // 多一条线就多 6vp 间距，三行字会被圆角拦腰切
        Text(this.roomText())
          .fontSize(8)
          .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 3 })
      }
    }
    .width('100%')
    .height('100%')
    // 数字 30 + 单位 8 + 教室 8 + 间距 4 ≈ 50vp，压在 56vp 安全区内
    .padding(6)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(CardKit.cardBg(this.isDark, this.textColor, this.cardBg))
    .borderRadius(999)
    .onClick(() => {
      this.open();
    })
  }
}