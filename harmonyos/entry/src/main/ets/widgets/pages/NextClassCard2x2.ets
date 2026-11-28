/**
 * NextClassCard2x2 — 下一节课卡片（2*2 / 2*4）
 *
 * 展示：课程名 / 教室 / 时间区间 / 状态文案（上课中 · 还有 N 分钟 · 明天 08:00 · 今日已无课）。
 * 状态由 Ability 侧算好（nextClassState），文案里的分钟数由卡片按当前时间重算 ——
 * payload 是生成时刻的快照，系统最快也要 30 分钟才刷新，直接用会显示过期数字。
 * 上课中额外画一条进度条（sm/em 当日分钟），让卡片在两次刷新之间也是「活」的。
 */
import { CardKit, HIT_H, HIT_W, NextSlot, nowMinutes, parseNext, tapBlocked } from '../CardKit';

let localStorageNext = new LocalStorage();

@Entry(localStorageNext)
@Component
struct NextClassCard2x2 {
  @LocalStorageProp('isDark') isDark: boolean = false;
  @LocalStorageProp('formSize') formSize: string = '2*2';
  @LocalStorageProp('nextClassState') nextClassState: string = 'none';
  @LocalStorageProp('nextClassJson') nextClassJson: string = '{}';
  @LocalStorageProp('nextClassLabel') nextClassLabel: string = '';
  @LocalStorageProp('weekLabel') weekLabel: string = '';
  @LocalStorageProp('refreshLabel') refreshLabel: string = '';
  @LocalStorageProp('lblNextClassTitle') lblTitle: string = '';
  @LocalStorageProp('lblNoMoreToday') lblNone: string = '';
  /** 「上课中」/「还有 {0} 分钟」：模板由 Ability 预翻译，N 由卡片按当前时间重算 */
  @LocalStorageProp('lblOngoing') lblOngoing: string = '';
  @LocalStorageProp('lblMinutesLeft') lblMinutesLeft: string = '';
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

  /**
   * 现在是不是真的在上一节课 —— 按**当前时间**判，不看 payload 的 nextClassState。
   *
   * payload 是生成时刻的快照，而卡片最长可能半小时才被系统刷新一次：直接信 nextClassState，
   * 课早就下了卡片还写着「上课中」、进度条顶在 100%，用户会以为卡片坏了。
   * 有精确时刻（sm/em）就只认 [sm, em) 这个窗口；缺时刻时才退回 Ability 的判断。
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

  /**
   * 状态文案。分钟数在这里按「当前时间」重算，而不是直接用 payload 里的 m：
   * payload 是生成时刻的快照，系统最快也要 30 分钟才刷新一次，
   * 直接用会显示「还有 45 分钟」这类过期数字（用户会以为卡片没刷新）。
   */
  private statusText(): string {
    const n: NextSlot | null = this.slot();
    if (this.liveOngoing()) {
      return this.lblOngoing.length > 0 ? this.lblOngoing : this.nextClassLabel;
    }
    if (n === null || n.d > 0 || n.sm === undefined || n.sm <= 0) {
      return this.nextClassLabel;
    }
    const a: number = n.sm as number;
    const b: number = n.em === undefined ? -1 : n.em as number;
    const left: number = a - nowMinutes();
    if (left > 0) {
      return this.lblMinutesLeft.length > 0
        ? this.lblMinutesLeft.replace('{0}', `${left}`)
        : this.nextClassLabel;
    }
    // 已经开始却不在上课窗口内 = 这节课已经下了。
    // Ability 若已算出「明天 08:00 / 今日已无课」，它的文案更准，直接用；
    // 它算的还是「上课中」（快照过时）时，降级成「今日已无课」，别继续宣称正在上课。
    if (this.nextClassLabel !== this.lblOngoing && this.nextClassLabel.length > 0) {
      return this.nextClassLabel;
    }
    return this.lblNone.length > 0 ? this.lblNone : this.nextClassLabel;
  }

  /**
   * 上课中的完成进度 0~100，不在上课窗口内返回 -1。
   * 与今日课程卡同一算法（sm/em 当日分钟），不用节次推算 —— 用户改过作息表时
   * 用节次推出来的时间会和卡片上写的时间自相矛盾。
   */
  private progress(): number {
    if (!this.liveOngoing()) {
      return -1;
    }
    const n: NextSlot | null = this.slot();
    if (n === null || n.sm === undefined || n.em === undefined) {
      return -1;
    }
    const a: number = n.sm as number;
    const b: number = n.em as number;
    if (a < 0 || b <= a) {
      return -1;
    }
    const p: number = Math.round((nowMinutes() - a) * 100 / (b - a));
    return p < 0 ? -1 : (p > 100 ? 100 : p);
  }

  /**
   * 点过刷新热区的时刻。
   * 子节点 onClick 之后系统可能补一个 click 给根节点 → 点「刷新」会顺带跳进应用，
   * 用户想看的是卡片原地重算，不是被拽走。时间窗见 CardKit.TAP_GUARD_MS。
   */
  private tappedAt: number = 0;

  private refresh(): void {
    this.tappedAt = Date.now();
    postCardAction(this, { action: 'message', params: { msgTest: 'refresh' } });
  }

  /** 点整卡进应用（刷新热区之后补上来的 click 要挡掉） */
  private open(): void {
    if (tapBlocked(this.tappedAt)) {
      return;
    }
    postCardAction(this, { action: 'router', abilityName: 'EntryAbility', params: { open: 'next-class' } });
  }

  /** 解析结果缓存：build 里要问 4 次（是否为空/课名/教室/时间），只 parse 一次 */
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
   * 刷新热区：统一做成「药丸按钮」而不是裸文字。
   * 裸 8vp 灰字既点不准（15×40 不到），也看不出能点 —— 用户会以为那只是时间戳。
   */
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

  build() {
    Column() {
      Row() {
        Text(this.lblTitle)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
          .maxLines(1)
        Blank()
        Text(this.weekLabel)
          .fontSize(8)
          .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
          .maxLines(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.slot() === null) {
        Column() {
          Text(this.lblNone)
            .fontSize(12)
            .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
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
          .margin({ top: 4 })
          .onClick(() => {
            this.refresh();
          })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else {
        // 状态胶囊
        Row() {
          Text(this.statusText())
            .fontSize(9)
            .fontColor(this.liveOngoing() ? CardKit.brandOn(this.isDark) : CardKit.brand(this.isDark))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .height(19)
        .padding({ left: 7, right: 7 })
        .borderRadius(10)
        .backgroundColor(this.liveOngoing() ? CardKit.brand(this.isDark) : CardKit.brandSoftOn(this.isDark, this.textColor))
        .alignItems(VerticalAlign.Center)
        .margin({ top: 5 })

        Text(this.courseName())
          .fontSize(this.wide() ? 15 : 14)
          .fontWeight(FontWeight.Bold)
          .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 6 })

        if (this.room().length > 0) {
          Text(this.room())
            .fontSize(10)
            .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 2 })
        }

        // 上课中：课程进度条（只在真的处于上课窗口内才画，避免显示一条永远 0% 的灰条）
        if (this.progress() >= 0) {
          Row() {
            Row()
              .width(`${this.progress()}%`)
              .height(3)
              .borderRadius(2)
              .backgroundColor(CardKit.brand(this.isDark))
            Blank()
          }
          .width('100%')
          .height(3)
          .borderRadius(2)
          .backgroundColor(CardKit.surfaceOn(this.isDark, this.textColor, CardKit.chip(this.isDark)))
          .margin({ top: 6 })
        }

        Blank()

        Row() {
          Text(this.timeRange())
            .fontSize(10)
            .fontColor(CardKit.accentOn(this.isDark, this.textColor))
            .maxLines(1)
          Blank()
          // 刷新热区：用户想立刻重算「还有几分钟」时不用进应用
          this.refreshPill()
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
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

  private courseName(): string {
    const n: NextSlot | null = this.slot();
    return n === null ? '' : n.n;
  }

  private room(): string {
    const n: NextSlot | null = this.slot();
    return n === null ? '' : n.r;
  }

  private timeRange(): string {
    const n: NextSlot | null = this.slot();
    return n === null ? '' : `${n.s}-${n.e}`;
  }
}
