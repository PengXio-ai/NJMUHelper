/**
 * TodayScheduleCard2x2 — 今日课程卡片（2*2 / 2*4 / 4*4 自适应）
 *
 * 学期内显示今天的课（含教室与时间）；学期外显示「学期未开始 / 已放假」；
 * 今天没课但有下一节课时，顺带提示下一节课的位置。
 *
 * 交互（全部走 postCardAction，卡片进程没有 Context，不能自己跳转）：
 *  - 点任意课程行 / 卡片空白处 → 打开「今日课表」二级页（open = 'today'）
 *  - 点右下角刷新标签 → 原地重刷（msgTest:refresh），不改轮播位置
 *
 * 「正在上」判定：payload 里每节课带 sm/em（当日分钟），卡片按当前时间自己算。
 * 这样两次系统刷新之间（最长 30 分钟）进度条仍在推进，也不会出现
 * 「已经下课了卡片还写着正在上」。
 */
import { CardKit, CardSlot, HIT_H, HIT_W, activeSlotIndex, nowMinutes, parseSlots, slotProgress, tapBlocked } from '../CardKit';

let localStorageToday = new LocalStorage();

@Entry(localStorageToday)
@Component
struct TodayScheduleCard2x2 {
  @LocalStorageProp('isDark') isDark: boolean = false;
  @LocalStorageProp('formSize') formSize: string = '2*2';
  @LocalStorageProp('status') status: string = 'unknown';
  @LocalStorageProp('weekLabel') weekLabel: string = '';
  @LocalStorageProp('dateLabel') dateLabel: string = '';
  @LocalStorageProp('refreshLabel') refreshLabel: string = '';
  @LocalStorageProp('todayJson') todayJson: string = '[]';
  @LocalStorageProp('todayCount') todayCount: number = 0;
  @LocalStorageProp('nextClassJson') nextClassJson: string = '{}';
  @LocalStorageProp('nextClassLabel') nextClassLabel: string = '';
  @LocalStorageProp('lblTodayCourses') lblTitle: string = '';
  @LocalStorageProp('lblNoClassToday') lblNoClass: string = '';
  @LocalStorageProp('lblRestToday') lblRest: string = '';
  @LocalStorageProp('lblTermNotStarted') lblVacation: string = '';
  @LocalStorageProp('lblNextClassTitle') lblNext: string = '';
  @LocalStorageProp('lblOngoing') lblOngoing: string = '';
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

  /** 解析缓存：build 里会问多次，JSON.parse 只做一次（原来每帧都 parse） */
  private cacheJson: string = '';
  private cacheList: CardSlot[] = [];

  private slots(): CardSlot[] {
    if (this.todayJson === this.cacheJson) {
      return this.cacheList;
    }
    this.cacheJson = this.todayJson;
    this.cacheList = parseSlots(this.todayJson);
    return this.cacheList;
  }

  private inTerm(): boolean {
    return this.status === 'inTerm';
  }

  /**
   * 当前分钟的短缓存（4 秒）。
   * ArkUI 的 build() 里不能声明局部变量，只能退成方法；一行调一次会把
   * new Date() 重复算十几遍，所以这里做个很短的缓存，逻辑上仍是「当前时间」。
   */
  private nowCacheMin: number = -1;
  private nowCacheAt: number = 0;

  private nowMin(): number {
    const t: number = Date.now();
    if (this.nowCacheMin >= 0 && t - this.nowCacheAt < 4000) {
      return this.nowCacheMin;
    }
    this.nowCacheAt = t;
    this.nowCacheMin = nowMinutes();
    return this.nowCacheMin;
  }

  /** 正在上的那一节下标（没有则 -1） */
  private act(): number {
    return activeSlotIndex(this.slots(), this.nowMin());
  }

  /**
   * 最多显示几节。2*4 从 5 提到 6：卡高 320，去掉标题/底栏/内边距还剩 250，
   * 5 行只占 140，底下空出一大块；一天 6 门也是常见情况（含体育/选修）。
   * 4*4 同宽同高，同步到 6。
   */
  private maxRows(): number {
    if (this.formSize === '2*4' || this.formSize === '4*4') {
      return 6;
    }
    if (this.formSize === '2*2') {
      return 3;
    }
    return 1;
  }

  private wide(): boolean {
    return this.formSize === '2*4' || this.formSize === '4*4';
  }

  /** 点过刷新热区的时刻：挡住系统补到根节点的那次 click（否则一刷新就跳进应用） */
  private tappedAt: number = 0;

  private openToday(): void {
    if (tapBlocked(this.tappedAt)) {
      return;
    }
    postCardAction(this, { action: 'router', abilityName: 'EntryAbility', params: { open: 'today' } });
  }

  private refresh(): void {
    this.tappedAt = Date.now();
    postCardAction(this, { action: 'message', params: { msgTest: 'refresh' } });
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

  /**
   * 一节课程行。
   * act / nowMin 由 build 现算后传入：卡片每次 updateForm 都会整棵重建，
   * 不存在「@Builder 值参数不刷新」的问题，而放进来可以避免每行都遍历一遍课表。
   */
  @Builder
  courseRow(item: CardSlot, index: number, act: number, nowMin: number) {
    Column() {
      Row() {
        Column()
          .width(4)
          .height(this.wide() ? 34 : 24)
          .borderRadius(2)
          .backgroundColor(CardKit.fg(this.isDark, item.c))
          .margin({ right: 8 })
        Column() {
          Row() {
            Text(item.n)
              .fontSize(this.wide() ? 12 : 11)
              .fontWeight(act === index ? FontWeight.Bold : FontWeight.Medium)
              .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(1)
            // 「正在上」标记：宽版给文字胶囊，2*2 只给圆点（否则会把课名挤掉）
            if (act === index) {
              if (this.wide()) {
                Text(this.lblOngoing)
                  .fontSize(8)
                  .fontColor(CardKit.brandOn(this.isDark))
                  .backgroundColor(CardKit.brand(this.isDark))
                  .borderRadius(7)
                  .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                  .margin({ left: 5 })
                  .maxLines(1)
              } else {
                Column()
                  .width(5)
                  .height(5)
                  .borderRadius(3)
                  .backgroundColor(CardKit.brand(this.isDark))
                  .margin({ left: 4 })
              }
            }
          }
          .width('100%')

          if (this.wide() && item.r.length > 0) {
            Text(item.r)
              .fontSize(9)
              .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .margin({ top: 1 })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Text(item.t)
          .fontSize(this.wide() ? 10 : 9)
          .fontColor(CardKit.accentOn(this.isDark, this.textColor))
          .maxLines(1)
          .flexShrink(0)
          .margin({ left: 4 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 进度条只画给「正在上」的那一节：给所有课都画会被误读成「这门课的整体进度」
      if (act === index && slotProgress(item, nowMin) >= 0) {
        Row() {
          Row()
            .width(`${slotProgress(item, nowMin)}%`)
            .height(2)
            .borderRadius(1)
            .backgroundColor(CardKit.brand(this.isDark))
          Blank()
        }
        .width('100%')
        .height(2)
        .borderRadius(1)
        .backgroundColor(CardKit.surfaceOn(this.isDark, this.textColor, CardKit.chip(this.isDark)))
        .margin({ top: 3 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({
      left: act === index ? 5 : 0,
      right: act === index ? 5 : 0,
      top: 2,
      bottom: 2
    })
    .borderRadius(7)
    .backgroundColor(act === index ? CardKit.brandSoftOn(this.isDark, this.textColor) : '#00000000')
    .margin({ bottom: this.wide() ? 4 : 3 })
    .onClick(() => {
      this.openToday();
    })
  }

  /** 空态：学期外 / 今天没课（有下一节课时给出提示） */
  @Builder
  emptyState(title: string, hint: string) {
    Column() {
      Text(title)
        .fontSize(this.wide() ? 13 : 12)
        .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
        .textAlign(TextAlign.Center)
      if (hint.length > 0) {
        Text(hint)
          .fontSize(9)
          .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
          .margin({ top: 3 })
          .textAlign(TextAlign.Center)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (this.weekLabel.length > 0) {
        Text(this.weekLabel)
          .fontSize(8)
          .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
          .margin({ top: 5 })
      }
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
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
        Text(this.dateLabel)
          .fontSize(9)
          .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
          .maxLines(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 6 })

      if (!this.inTerm()) {
        this.emptyState(this.lblVacation, this.weekLabel)
      } else if (this.todayCount === 0) {
        this.emptyState(this.lblNoClass, this.nextClassLabel.length > 0 ? `${this.lblNext} ${this.nextClassLabel}` : this.lblRest)
      } else {
        Column() {
          ForEach(this.slots().slice(0, this.maxRows()), (item: CardSlot, index: number) => {
            this.courseRow(item, index, this.act(), this.nowMin())
          // ⚠ key 必须带「正在上」的下标 act：ForEach 对已存在的 key 只复用节点、
          // 不重跑生成器，而 courseRow 的 act / nowMin 是**值参数**（不登记响应式依赖）。
          // 不带 act 的话卡片一刷新，「正在上」的加粗/胶囊/进度条还停在旧的那一节。
          }, (item: CardSlot, index: number) => `${index}_${item.n}_${item.s}_${this.act()}`)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Row() {
          Text(this.weekLabel)
            .fontSize(8)
            .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
            .maxLines(1)
          Blank()
          // 刷新热区：用户想手动刷新时不用去应用里下拉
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
      this.openToday();
    })
  }
}
