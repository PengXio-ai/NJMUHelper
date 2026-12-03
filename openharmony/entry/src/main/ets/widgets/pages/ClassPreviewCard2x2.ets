/**
 * ClassPreviewCard2x2 — 课程预告桌面卡片
 *
 * 两维翻页（两个维度分开存，互不干扰）：
 *  - 日期档 view：今天 → 明天 → 下次有课日（视图由 Ability 侧按 formId 维护，多张卡互不影响）
 *  - 屏内页 page：同一天课多于一屏（2*2 两条 / 2*4 六条）时往下翻，看第 7 节以后的课
 *
 * 交互（全部走 postCardAction，卡片进程拿不到 Context）：
 *  - 点日期胶囊：切下一档（msgTest:toggle）；胶囊两端 ‹ / ›：上一档 / 下一档
 *  - 点底部页码条 ‹ / ›：翻当天的下一屏 / 上一屏（msgTest:pageNext / pagePrev + pc 总屏数）
 *  - 点课程行 / 卡片主体：今天那档进「今日课表」，其余进「课表」
 *  - 点右下角刷新标签：原地重刷（msgTest:refresh）
 *
 * 注意：ArkTS 卡片**不支持 onTouch / TouchEvent**（编译报 11706006），
 * 所以「上下滑动切换」做不了，翻档/翻屏只能靠可见的点击热区。
 *
 * 注意：卡片渲染进程没有 T()，所有文字来自 payload 的 lbl* 字段；
 * 颜色来自 CardKit（浅/深两套），深色与否由 payload.isDark 决定。
 */
import { CardKit, CardSlot, HIT_H, HIT_W, parseSlots, tapBlocked } from '../CardKit';

let localStorage2x2 = new LocalStorage();

@Entry(localStorage2x2)
@Component
struct ClassPreviewCard2x2 {
  @LocalStorageProp('isDark') isDark: boolean = false;
  @LocalStorageProp('formSize') formSize: string = '2*2';
  @LocalStorageProp('view') view: number = 0;
  /** 同一天课多于一屏时的第几屏（Ability 侧按 formId 维护） */
  @LocalStorageProp('page') page: number = 0;
  @LocalStorageProp('weekLabel') weekLabel: string = '';
  @LocalStorageProp('refreshLabel') refreshLabel: string = '';
  @LocalStorageProp('todayJson') todayJson: string = '[]';
  @LocalStorageProp('tomorrowJson') tomorrowJson: string = '[]';
  @LocalStorageProp('nextDayJson') nextDayJson: string = '[]';
  @LocalStorageProp('nextDayLabel') nextDayLabel: string = '';
  @LocalStorageProp('lblToday') lblToday: string = '';
  @LocalStorageProp('lblTomorrow') lblTomorrow: string = '';
  @LocalStorageProp('lblClassPreview') lblTitle: string = '';
  @LocalStorageProp('lblNoCourseData') lblEmpty: string = '';
  @LocalStorageProp('lblOpenSchedule') lblOpen: string = '';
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

  /** 当前视图的课程（解析结果按 JSON 文本缓存，build 里会调用多次，避免重复 parse） */
  private cacheJson: string = '';
  private cacheList: CardSlot[] = [];

  /** 点过翻档热区的时刻：系统可能再补一个 click 给根节点，用它挡掉误触 */
  private tappedAt: number = 0;

  /**
   * 归一化后的日期档：0=今天 / 1=明天 / 2=下次有课日。
   *
   * 两个必须处理的异常，都在这里收口（**不能放在 FormDataBuilder 里对 view 全局取模**：
   * view 是课程卡三档与考试卡「第几场」共用的字段，那边一取模考试卡就只能翻前 3 场）：
   *
   *  ① 越界值。老注册表或换卡后可能残留 3、7 这类值 → 下面三个 if 全不命中，
   *     `dayLabel()` 却仍返回「今天」，看着像「点了翻档没反应」。
   *  ② 下次有课日没有数据。用户把卡片翻到这一档后，那门课考完/被删 → nextDayJson 变空，
   *     dayLabel() 返回空串 → 日期胶囊（唯一的翻档热区）整块不渲染 →
   *     用户再也点不出去，卡片永久停在空白档，只能删卡重加。必须回落今天。
   *
   * 判据用 `nextDayLabel`（只有真找到下次有课日时 Ability 才下发）而不是去 parse
   * nextDayJson：build 里本方法会被调用十几次，每次 JSON.parse 一个可能很长的数组是纯浪费。
   */
  private v(): number {
    const raw: number = Math.floor(this.view);
    const n: number = ((raw % 3) + 3) % 3;
    if (n === 2 && this.nextDayLabel.length === 0) {
      return 0;
    }
    return n;
  }

  private slots(): CardSlot[] {
    let json: string = this.todayJson;
    const view: number = this.v();
    if (view === 1) {
      json = this.tomorrowJson;
    } else if (view === 2) {
      json = this.nextDayJson;
    }
    if (json === this.cacheJson) {
      return this.cacheList;
    }
    this.cacheJson = json;
    this.cacheList = parseSlots(json);
    return this.cacheList;
  }

  /** 当前视图的日期胶囊文字 */
  private dayLabel(): string {
    const view: number = this.v();
    if (view === 1) {
      return this.lblTomorrow;
    }
    if (view === 2) {
      return this.nextDayLabel.length > 0 ? this.nextDayLabel : this.lblToday;
    }
    return this.lblToday;
  }

  /**
   * 一屏条数：2*2 两条、2*4 六条，单行尺寸只留一条。
   * ⚠ 必须与 `FormModel.rowsOf()` 同值 —— 这里算「共几屏」并上报 pc，Ability 用它给 page 取模。
   * 2*4 原来只放 4 条，卡高 320 却只用了不到一半，下半截是一大片空白。
   */
  private maxRows(): number {
    if (this.formSize === '2*4' || this.formSize === '4*4') {
      return 6;
    }
    if (this.formSize === '2*2') {
      return 2;
    }
    return 1;
  }

  private compact(): boolean {
    return this.formSize === '2*2' || this.maxRows() === 1;
  }

  /**
   * 当前日期档一共几屏。
   * 用 slots() 的实测条数算（而不是 payload.pageCount）：
   * 卡片自己的 maxRows() 才是「一屏放几条」的唯一真相，避免两处口径不一致时翻到空页。
   */
  private totalPages(): number {
    const n: number = this.slots().length;
    const per: number = this.maxRows();
    if (per <= 0 || n <= per) {
      return 1;
    }
    return Math.ceil(n / per);
  }

  /** 当前屏下标（越界取模：课程被删掉后 payload 里的 page 可能超出总屏数） */
  private curPage(): number {
    const total: number = this.totalPages();
    if (total <= 1) {
      return 0;
    }
    const raw: number = Math.floor(this.page);
    return ((raw % total) + total) % total;
  }

  /** 当前该渲染哪几条：之前是 slice(0, maxRows)，超过一屏的课永远看不到 */
  private visibleSlots(): CardSlot[] {
    const per: number = this.maxRows();
    const start: number = this.curPage() * per;
    return this.slots().slice(start, start + per);
  }

  /** 今天那档进「今日课表」，其余进「课表」（那边能直接翻周看） */
  private openTarget(): string {
    return this.v() === 0 ? 'today' : 'schedule';
  }

  private open(): void {
    if (tapBlocked(this.tappedAt)) {
      return;
    }
    postCardAction(this, { action: 'router', abilityName: 'EntryAbility', params: { open: this.openTarget() } });
  }

  private step(dir: number): void {
    this.tappedAt = Date.now();
    // 翻档用 toggle 还是 next/prev 无所谓，Ability 侧两者都是「轮到下一个」；
    // 这里带上方向，语义更清楚（-1 = 上一档）。
    postCardAction(this, { action: 'message', params: { msgTest: dir > 0 ? 'next' : 'prev' } });
  }

  /** 翻当天的上一屏 / 下一屏（pc = 总屏数，Ability 侧靠它取模） */
  private pageStep(dir: number): void {
    this.tappedAt = Date.now();
    postCardAction(this, {
      action: 'message',
      params: { msgTest: dir > 0 ? 'pageNext' : 'pagePrev', pc: this.totalPages() }
    });
  }

  private refresh(): void {
    this.tappedAt = Date.now();
    postCardAction(this, { action: 'message', params: { msgTest: 'refresh' } });
  }

  @Builder
  rowItem(item: CardSlot, showRoom: boolean) {
    Row() {
      Column()
        .width(3)
        .height(showRoom ? 28 : 16)
        .borderRadius(2)
        .backgroundColor(CardKit.fg(this.isDark, item.c))
        .margin({ right: 6 })
      Column() {
        Text(item.n)
          .fontSize(this.compact() ? 11 : 12)
          .fontWeight(FontWeight.Medium)
          .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (showRoom && item.r.length > 0) {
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
        .fontSize(this.compact() ? 9 : 10)
        .fontColor(CardKit.accentOn(this.isDark, this.textColor))
        .maxLines(1)
        .flexShrink(0)
        .margin({ left: 4 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 3, right: 3, top: 2, bottom: 2 })
    .borderRadius(6)
    .margin({ bottom: 3 })
    .onClick(() => {
      this.open();
    })
  }

  build() {
    Column() {
      // 标题 + 条数徽标 + 日期胶囊
      Row() {
        Text(this.lblTitle)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(` ${this.slots().length} `)
          .fontSize(9)
          .fontColor(CardKit.brandOn(this.isDark))
          .backgroundColor(CardKit.brand(this.isDark))
          .height(15)
          .constraintSize({ minWidth: 17 })
          .borderRadius(8)
          .textAlign(TextAlign.Center)
          .margin({ left: 4 })
        Blank()
        if (this.dayLabel().length > 0) {
          // 日期胶囊 = 翻档热区：两端箭头给方向，中间文字点了往后翻（与原来一致）
          Row() {
            Text('‹')
              .fontSize(11)
              .fontColor(CardKit.accentOn(this.isDark, this.textColor))
              .padding({ left: 5, right: 4, top: 5, bottom: 5 })
              .onClick(() => {
                this.step(-1);
              })
            Text(this.dayLabel())
              .fontSize(9)
              .fontWeight(FontWeight.Medium)
              .fontColor(CardKit.accentOn(this.isDark, this.textColor))
              .maxLines(1)
              .padding({ left: 1, right: 1 })
              .onClick(() => {
                this.step(1);
              })
            // 档位指示：三档轮播必须告诉用户"现在第几档"，否则点两下回到今天会像"没翻动"。
            // 2*2 宽度不够（标题 + 条数徽标已占满），只在宽版显示。
            if (!this.compact()) {
              Text(`${this.v() + 1}/3`)
                .fontSize(8)
                .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
                .maxLines(1)
                .margin({ left: 1 })
            }
            Text('›')
              .fontSize(11)
              .fontColor(CardKit.accentOn(this.isDark, this.textColor))
              .padding({ left: 4, right: 5, top: 5, bottom: 5 })
              .onClick(() => {
                this.step(1);
              })
          }
          .padding({ left: 2, right: 2 })
          .borderRadius(HIT_H / 2)
          .backgroundColor(CardKit.brandSoftOn(this.isDark, this.textColor))
          .alignItems(VerticalAlign.Center)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 5 })

      if (this.slots().length === 0) {
        Column() {
          Text(this.lblEmpty)
            .fontSize(11)
            .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
          Text(this.lblOpen)
            .fontSize(8)
            .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
            .margin({ top: 2 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else {
        Column() {
          ForEach(this.visibleSlots(), (item: CardSlot, index: number) => {
            this.rowItem(item, !this.compact())
          // key 里带 compact 标记：showRoom 是值参数（不登记响应式依赖），
          // 卡片尺寸从 2*2 拉大到 2*4 时只有 key 变了才会重跑生成器把教室行补上
          }, (item: CardSlot, index: number) =>
            `${this.curPage()}_${index}_${item.n}_${item.s}_${this.compact() ? 'c' : 'w'}`)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Row() {
          Text(this.weekLabel)
            .fontSize(8)
            .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
            .maxLines(1)
            .layoutWeight(1)
          if (this.totalPages() > 1) {
            // 当天课多于一屏 → 底部页码条。之前多的课直接被 slice 掉了，用户看不到第 5 节以后。
            Row() {
              Text('‹')
                .fontSize(10)
                .fontColor(CardKit.accentOn(this.isDark, this.textColor))
                .padding({ left: 5, right: 3, top: 4, bottom: 4 })
                .onClick(() => {
                  this.pageStep(-1);
                })
              Text(`${this.curPage() + 1}/${this.totalPages()}`)
                .fontSize(8)
                .fontColor(CardKit.accentOn(this.isDark, this.textColor))
                .maxLines(1)
                .onClick(() => {
                  this.pageStep(1);
                })
              Text('›')
                .fontSize(10)
                .fontColor(CardKit.accentOn(this.isDark, this.textColor))
                .padding({ left: 3, right: 5, top: 4, bottom: 4 })
                .onClick(() => {
                  this.pageStep(1);
                })
            }
            .padding({ left: 1, right: 1 })
            .borderRadius(10)
            .backgroundColor(CardKit.brandSoftOn(this.isDark, this.textColor))
            .alignItems(VerticalAlign.Center)
            .flexShrink(0)
            .margin({ left: 4, right: 4 })
          }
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
          .flexShrink(0)
          .onClick(() => {
            this.refresh();
          })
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
}
