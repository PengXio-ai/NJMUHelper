/**
 * WeeklyGridCard4x4 — 本周课表桌面卡片（4*4）
 *
 * 7 列 = 周一..周日，用 payload.weeklyJson（v2 结构）渲染课程块：
 * 块底色 course_bg_*、文字 course_fg_*，今天那一列中等灰底 + 细描边。
 * 每天最多 MAX_PER_DAY 门（原为 3，320vp 高只用到一半，4 门才是饱满且不溢出的档）。
 *
 * 「正在上」的那一门额外描边加粗（按 sm/em 当日分钟现算）：4*4 是唯一能看到整周
 * 的卡片，标出现在在哪一节课，用户抬头就知道该不该去教室。
 */
import { CardKit, CardSlot, HIT_H, HIT_W, WeekGrid, activeSlotIndex, nowMinutes, parseWeek, tapBlocked } from '../CardKit';

let localStorageWeek = new LocalStorage();

/** 每天最多画几门：与 dayColumn 的渲染上限、ongoingOf 的判定上限必须是同一个数 */
const MAX_PER_DAY: number = 4;

@Entry(localStorageWeek)
@Component
struct WeeklyGridCard4x4 {
  @LocalStorageProp('isDark') isDark: boolean = false;
  @LocalStorageProp('weeklyJson') weeklyJson: string = '{}';
  @LocalStorageProp('weekShortJson') weekShortJson: string = '[]';
  @LocalStorageProp('todayWeekday') todayWeekday: number = 1;
  @LocalStorageProp('weekLabel') weekLabel: string = '';
  @LocalStorageProp('refreshLabel') refreshLabel: string = '';
  @LocalStorageProp('weeklyEmpty') weeklyEmpty: boolean = true;
  @LocalStorageProp('lblWeeklyTitle') lblTitle: string = '';
  @LocalStorageProp('lblNoClassWeek') lblEmpty: string = '';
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

  /** 网格与星期名按 payload 文本缓存：build 里每列都会问一次，不能每列都 JSON.parse */
  private cacheJson: string = '';
  private cacheGrid: WeekGrid = { w: 0, days: [] };
  private cacheShort: string = '';
  private cacheDays: string[] = ['1', '2', '3', '4', '5', '6', '7'];

  private grid(): WeekGrid {
    if (this.weeklyJson === this.cacheJson) {
      return this.cacheGrid;
    }
    this.cacheJson = this.weeklyJson;
    this.cacheGrid = parseWeek(this.weeklyJson);
    return this.cacheGrid;
  }

  private weekdays(): string[] {
    if (this.weekShortJson === this.cacheShort) {
      return this.cacheDays;
    }
    this.cacheShort = this.weekShortJson;
    try {
      const arr: string[] = JSON.parse(this.weekShortJson) as string[];
      this.cacheDays = Array.isArray(arr) && arr.length === 7 ? arr : ['1', '2', '3', '4', '5', '6', '7'];
    } catch (e) {
      this.cacheDays = ['1', '2', '3', '4', '5', '6', '7'];
    }
    return this.cacheDays;
  }

  private daySlots(dayIndex: number): CardSlot[] {
    const days: CardSlot[][] = this.grid().days;
    if (dayIndex < 0 || dayIndex >= days.length) {
      return [];
    }
    const list: CardSlot[] = days[dayIndex];
    return Array.isArray(list) ? list : [];
  }

  private isToday(dayIndex: number): boolean {
    return dayIndex + 1 === this.todayWeekday;
  }

  /**
   * 7 个列 ForEach 的 key：**必须带这一列的内容摘要**。
   *
   * ArkUI 的 ForEach 对已存在的 key 只复用节点、不重跑生成器 —— 而 `dayColumn()`
   * 里 `daySlots(dayIndex)` 是在生成时求值的（不是响应式表达式），key 若恒为 `${index}`，
   * 卡片刷新后 7 列会继续显示上一次的课程（周次变了、课换了都不动）。
   * 这里用「周次 + 今天星期 + 每门课的名字/时间」拼摘要，内容一变 key 就变 → 该列重建。
   */
  private colKey(dayIndex: number): string {
    const slots: CardSlot[] = this.daySlots(dayIndex);
    let s: string = `${dayIndex}_${this.grid().w}_${this.todayWeekday}`;
    for (let i: number = 0; i < slots.length; i++) {
      s += `|${slots[i].n}${slots[i].t}${slots[i].r}`;
    }
    return s;
  }

  /**
   * 当前分钟数的短缓存（3 秒）。
   * build 里 7 列 × 每列若干课程块都会走 ongoingOf → 每块一次 nowMinutes() → new Date()，
   * 最坏情况一帧十几到几十次系统调用。卡片渲染在系统进程里，这个开销会直接反映成滑动掉帧。
   * ArkUI 的 build() 不能声明局部变量，只能退成方法，所以缓存放在字段上。
   */
  private nowCacheMin: number = -1;
  private nowCacheAt: number = 0;

  private nowMin(): number {
    const t: number = Date.now();
    if (this.nowCacheMin >= 0 && t - this.nowCacheAt < 3000) {
      return this.nowCacheMin;
    }
    this.nowCacheAt = t;
    this.nowCacheMin = nowMinutes();
    return this.nowCacheMin;
  }

  /** 今天正在上的那一门（其它列恒 -1） */
  private ongoingOf(dayIndex: number): number {
    if (!this.isToday(dayIndex)) {
      return -1;
    }
    return activeSlotIndex(this.daySlots(dayIndex).slice(0, MAX_PER_DAY), this.nowMin());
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
    postCardAction(this, { action: 'router', abilityName: 'EntryAbility', params: { open: 'schedule' } });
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
    .margin({ left: 6 })
    .onClick(() => {
      this.refresh();
    })
  }

  @Builder
  dayColumn(dayIndex: number) {
    Column() {
      Text(this.weekdays()[dayIndex])
        .fontSize(9)
        .fontWeight(this.isToday(dayIndex) ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.isToday(dayIndex) ? CardKit.brandOn(this.isDark) : CardKit.tertiaryOn(this.isDark, this.textColor))
        .textAlign(TextAlign.Center)
        .width('100%')
        .height(14)
        .borderRadius(7)
        .backgroundColor(this.isToday(dayIndex) ? CardKit.brand(this.isDark) : Color.Transparent)

      Column() {
        ForEach(this.daySlots(dayIndex).slice(0, MAX_PER_DAY), (item: CardSlot, index: number) => {
          Column() {
            Text(item.n)
              .fontSize(8)
              .fontWeight(index === this.ongoingOf(dayIndex) ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(CardKit.fg(this.isDark, item.c))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            if (item.t.length > 0) {
              Text(item.t.split('-')[0])
                .fontSize(7)
                .fontColor(CardKit.fg(this.isDark, item.c))
                .opacity(0.75)
                .maxLines(1)
                .width('100%')
                .margin({ top: 1 })
            }
          }
          .width('100%')
          .padding({ left: 3, right: 2, top: 2, bottom: 2 })
          .borderRadius(4)
          // 课程块**故意保持不透明**：fg/bg 是成对调过的语义色对（8 门课 8 种色），
          // 把底色做成半透会让 fg 的对比度随壁纸浮动，直接跌破 4.5；
          // 而且"这门课是蓝色、那门课是绿色"的识别性会跟壁纸混在一起。
          // 透明卡片的合规要求也包含"非透明区域 ≥10%"，这些课程块正是那部分内容。
          .backgroundColor(CardKit.bg(this.isDark, item.c))
          // 正在上：加一层品牌色描边（只改边框，不改底色，课程配色语义不丢）
          .border({
            width: index === this.ongoingOf(dayIndex) ? 1 : 0,
            color: CardKit.brand(this.isDark)
          })
          // 块间距 4：今天那列的中性底要靠这几条缝露出来，3 时几乎被课程块盖满
          .margin({ bottom: 4 })
        }, (item: CardSlot, index: number) => `${dayIndex}_${index}_${item.n}_${item.t}`)
      }
      .width('100%')
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ top: 3 })
    }
    .layoutWeight(1)
    .height('100%')
    // 今天那列给一层中性底 + 细描边：品牌淡蓝与 course_bg_1 只差 ΔE 3.6，
    // 铺在 8 色课程块底下既看不出来，也容易和"第 1 门课"混淆
    .padding({
      left: this.isToday(dayIndex) ? 2 : 0,
      right: this.isToday(dayIndex) ? 2 : 0,
      bottom: this.isToday(dayIndex) ? 2 : 0
    })
    .borderRadius(6)
    .backgroundColor(this.isToday(dayIndex)
      ? CardKit.surfaceOn(this.isDark, this.textColor, CardKit.todayCol(this.isDark))
      : '#00000000')
    .border({
      width: this.isToday(dayIndex) ? 1 : 0,
      color: CardKit.surfaceOn(this.isDark, this.textColor, CardKit.divider(this.isDark))
    })
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Column() {
      Row() {
        Text(this.lblTitle)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
          .maxLines(1)
        Blank()
        Text(this.weekLabel)
          .fontSize(9)
          .fontColor(CardKit.accentOn(this.isDark, this.textColor))
          .maxLines(1)
        this.refreshPill()
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 6 })

      if (this.weeklyEmpty) {
        Column() {
          Text(this.lblEmpty)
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
          .margin({ top: 6 })
          .onClick(() => {
            this.refresh();
          })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else {
        Row() {
          ForEach([0, 1, 2, 3, 4, 5, 6], (index: number) => {
            this.dayColumn(index)
          }, (index: number) => this.colKey(index))
        }
        .width('100%')
        .layoutWeight(1)
        .alignItems(VerticalAlign.Top)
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
