/**
 * ExamCountdownCard2x2 — 考试倒计时卡片（2*2 / 2*4）
 *
 * 数据源统一为 payload.examJson（待考列表，按日期升序；用户在应用里选中的那场排最前）。
 * 当前显示第几场由 payload.examIndex 决定 —— 卡片自己不记账，因为卡片进程随时可能被
 * 系统回收，位置必须存在 Ability 侧的注册表（FormStore.view）里。
 *
 * 交互（全部走 postCardAction，卡片进程拿不到 Context，不能自己跳转）：
 *  - 点整卡 / 任一行 → 打开考试安排（空态或示例态则直接弹挑选窗）
 *  - 点底部 ‹ / › → 上一场 / 下一场（msgTest:prev / next）
 *  - 点页码点 → 直接跳到那一场（msgTest:jump + idx）
 *  - 点标题右侧刷新标签 → 原地重刷（msgTest:refresh）
 *
 * 注意：ArkTS 卡片**不支持 onTouch / TouchEvent**（编译报 11706006），
 * 所以左右滑动翻场做不了，全部改走可见热区（箭头 + 页码点）。
 *
 * 为什么 2*4 也用「窗口 + 翻页」而不是一次列全：场次多时（一学期十几门）列表永远
 * 只显示开头的几场，翻页就没反馈。窗口从当前场开始取 4 场，翻页即整圈轮转。
 */
import { CardKit, ExamCardItem, HIT_H, HIT_W, fill2, parseExams, tapBlocked } from '../CardKit';

let localStorageExam = new LocalStorage();

/** 页码点最多显示几个；超过就退化成「3/12」文本（再多点会挤成一排麻点） */
const DOT_LIMIT: number = 5;

@Entry(localStorageExam)
@Component
struct ExamCountdownCard2x2 {
  @LocalStorageProp('isDark') isDark: boolean = false;
  @LocalStorageProp('formSize') formSize: string = '2*2';
  @LocalStorageProp('isDemoExam') isDemoExam: boolean = false;
  @LocalStorageProp('examDaysLabel') examDaysLabel: string = '';
  @LocalStorageProp('examJson') examJson: string = '[]';
  @LocalStorageProp('examCount') examCount: number = 0;
  @LocalStorageProp('examIndex') examIndex: number = 0;
  @LocalStorageProp('refreshLabel') refreshLabel: string = '';
  @LocalStorageProp('lblExamCountdown') lblTitle: string = '';
  @LocalStorageProp('lblNoExam') lblNoExam: string = '';
  @LocalStorageProp('lblPickExam') lblPick: string = '';
  @LocalStorageProp('lblDemoExam') lblDemo: string = '';
  @LocalStorageProp('lblDemoHint') lblDemoHint: string = '';
  @LocalStorageProp('lblDemoAction') lblDemoAction: string = '';
  @LocalStorageProp('lblExamsLeft') lblLeft: string = '';
  @LocalStorageProp('lblExamPos') lblPos: string = '{0}/{1}';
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

  /** 解析缓存：build 里会问多次，JSON.parse 只做一次 */
  private cacheJson: string = '';
  private cacheList: ExamCardItem[] = [];
  /**
   * 点过箭头/页码后的时刻。
   * 卡片不支持 onTouch（ArkTS 卡片禁用 onTouch/TouchEvent），所以滑动翻页没法做；
   * 而子节点 onClick 之后系统可能补一个 click 给根节点 → 用它挡掉误触（否则一点翻页就跳应用）。
   */
  private touchedAt: number = 0;

  private exams(): ExamCardItem[] {
    if (this.examJson === this.cacheJson) {
      return this.cacheList;
    }
    this.cacheJson = this.examJson;
    this.cacheList = parseExams(this.examJson);
    return this.cacheList;
  }

  private wide(): boolean {
    return this.formSize === '2*4' || this.formSize === '4*4';
  }

  /** 宽版一次看 5 场（4*4 看 6 场），紧凑版只看当前那一场 */
  private maxRows(): number {
    if (this.formSize === '4*4') {
      return 6;
    }
    // 2*4 从 4 提到 5：卡高 320，4 行只占 120，剩下一半是空的
    return this.wide() ? 5 : 1;
  }

  /** 总场数：以 JSON 为准，解析失败才退回 payload 的计数字段 */
  private count(): number {
    const n: number = this.exams().length;
    return n > 0 ? n : this.examCount;
  }

  /** 当前场下标（归一化，防 examIndex 越界指空） */
  private idx(): number {
    const n: number = this.exams().length;
    if (n === 0) {
      return 0;
    }
    return ((Math.floor(this.examIndex) % n) + n) % n;
  }

  /** 从当前场开始的一圈（宽版 4 场，紧凑版 1 场） */
  private windowItems(): ExamCardItem[] {
    const all: ExamCardItem[] = this.exams();
    const out: ExamCardItem[] = [];
    if (all.length === 0) {
      return out;
    }
    const start: number = this.idx();
    const n: number = Math.min(this.maxRows(), all.length);
    for (let i: number = 0; i < n; i++) {
      out.push(all[(start + i) % all.length]);
    }
    return out;
  }

  /** 页码点下标数组（场数过多时返回空 → 退化成分数文本） */
  private dots(): number[] {
    const n: number = this.count();
    const out: number[] = [];
    if (n <= 1 || n > DOT_LIMIT) {
      return out;
    }
    for (let i: number = 0; i < n; i++) {
      out.push(i);
    }
    return out;
  }

  /** 有没有可展示的待考数据（build 里不能声明局部变量，只能退成方法） */
  private hasData(): boolean {
    return this.exams().length > 0;
  }

  /** 日期 + 时间区间合成一行（时间可能为空） */
  private whenText(item: ExamCardItem): string {
    if (item.tt !== undefined && item.tt.length > 0) {
      return `${item.dt} ${item.tt}`;
    }
    return item.dt;
  }

  private open(): void {
    // 点过页码点/箭头/刷新后，系统可能再补一个 click 到根节点 → 时间窗内忽略
    if (tapBlocked(this.touchedAt)) {
      return;
    }
    // 已经有待考数据时点卡只想「看考试安排」，再弹一次挑选窗是打扰；
    // 空态/示例态才需要把人引导到挑选（那是这张卡唯一的配置动作）。
    const target: string = this.hasData() ? 'exam' : 'exam-pick';
    postCardAction(this, { action: 'router', abilityName: 'EntryAbility', params: { open: target } });
  }

  private step(dir: number): void {
    this.touchedAt = Date.now();
    // 带上总场数 ec：Ability 侧靠它给 view 取模（它自己算不出待考列表长度）。
    // 不带的话 view 会一直增长，删掉几场考试后取模结果会突然跳到别的一场。
    // 必须用 count()（以 examJson 实测条数为准）而不是 this.examCount（payload 字段）：
    // 两者在「payload 是旧快照、缓存刚被删了几场」时会不一致，取模口径一错就翻不到目标场。
    postCardAction(this, {
      action: 'message',
      params: { msgTest: dir > 0 ? 'next' : 'prev', ec: this.count() }
    });
  }

  private jump(i: number): void {
    this.touchedAt = Date.now();
    postCardAction(this, { action: 'message', params: { msgTest: 'jump', idx: i, ec: this.count() } });
  }

  private refresh(): void {
    this.touchedAt = Date.now();
    postCardAction(this, { action: 'message', params: { msgTest: 'refresh' } });
  }

  /**
   * 倒计时大字的字号按文案长度自适应。
   * 中文「25天后」很短，但英文是「in 25 days」/「25 days left」，26 号字会顶出卡片
   * （卡片里 maxLines(1) 会被裁掉半截），所以按长度退档。
   */
  private heroFont(item: ExamCardItem): number {
    const n: number = item.dl.length;
    if (n <= 4) {
      return 26;
    }
    return n <= 8 ? 21 : 17;
  }

  /** 紧凑版：当前这一场（大字倒计时 + 课名 + 日期 + 考场） */
  @Builder
  hero(item: ExamCardItem) {
    Column() {
      Text(item.dl)
        .fontSize(this.heroFont(item))
        .fontWeight(FontWeight.Bold)
        .fontColor(CardKit.warn(this.isDark))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(item.n)
        .fontSize(11)
        .fontWeight(FontWeight.Medium)
        .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 2 })
      Text(this.whenText(item))
        .fontSize(9)
        .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 2 })
      if (item.l !== undefined && item.l.length > 0) {
        Text(item.l)
          .fontSize(9)
          .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ top: 1 })
      }
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .onClick(() => {
      this.open();
    })
  }

  /** 宽版：一行一场；slot 0 是「当前场」，给底色与粗体（其余弱化成陪衬） */
  @Builder
  examRow(item: ExamCardItem, slot: number) {
    Row() {
      Column()
        .width(slot === 0 ? 4 : 3)
        .height(slot === 0 ? 30 : 24)
        .borderRadius(2)
        .backgroundColor(slot === 0 ? CardKit.warn(this.isDark) : CardKit.surfaceOn(this.isDark, this.textColor, CardKit.divider(this.isDark)))
        .margin({ right: 8 })
      Column() {
        Text(item.n)
          .fontSize(12)
          .fontWeight(slot === 0 ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(slot === 0 ? CardKit.primaryOn(this.isDark, this.textColor) : CardKit.secondaryOn(this.isDark, this.textColor))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Row() {
          Text(item.dt)
            .fontSize(9)
            .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
            .maxLines(1)
            .flexShrink(0)
          if (item.tt !== undefined && item.tt.length > 0) {
            Text(` ${item.tt}`)
              .fontSize(9)
              .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
              .maxLines(1)
              .flexShrink(0)
          }
          if (item.l !== undefined && item.l.length > 0) {
            Text(` · ${item.l}`)
              .fontSize(9)
              .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(1)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 1 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text(item.dl)
        .fontSize(10)
        .fontWeight(slot === 0 ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(slot === 0 ? CardKit.warn(this.isDark) : CardKit.tertiaryOn(this.isDark, this.textColor))
        .maxLines(1)
        .flexShrink(0)
        .margin({ left: 6 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: slot === 0 ? 5 : 2, right: 5, top: 3, bottom: 3 })
    .borderRadius(8)
    // 「当前场」用橙色淡底：考试卡的语义色是橙，用品牌蓝会和「上课中」混成一件事
    .backgroundColor(slot === 0 ? CardKit.warnSoftOn(this.isDark, this.textColor) : '#00000000')
    .margin({ bottom: 3 })
    .onClick(() => {
      this.open();
    })
  }

  /** 翻页条：上/下一场 + 页码点（或分数）。刷新热区在标题右侧 */
  @Builder
  footerBar() {
    Row() {
      // 箭头做成圆形热区：裸 14vp 字只有 20×16，手指按下去一半落在根节点上 → 变成"翻页却跳进应用"
      Row() {
        Text('‹')
          .fontSize(13)
          .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
      }
      .width(HIT_W)
      .height(HIT_H)
      .borderRadius(HIT_H / 2)
      .backgroundColor(CardKit.surfaceOn(this.isDark, this.textColor, CardKit.hit(this.isDark)))
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.step(-1);
      })
      if (this.dots().length > 0) {
        Row() {
          ForEach(this.dots(), (i: number) => {
            // 外层是热区（12×18），内层才是那根小横条：之前把 onClick 挂在 4×4 的条上，
            // 实际可点面积不到 20 平方 vp，几乎点不中
            Column() {
              Column()
                .width(i === this.idx() ? 9 : 5)
                .height(4)
                .borderRadius(2)
                .backgroundColor(i === this.idx() ? CardKit.warn(this.isDark) : CardKit.surfaceOn(this.isDark, this.textColor, CardKit.divider(this.isDark)))
            }
            .width(i === this.idx() ? 15 : 11)
            .height(HIT_H)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .onClick(() => {
              this.jump(i);
            })
          }, (i: number) => `dot_${i}_${this.idx()}`)
        }
        .alignItems(VerticalAlign.Center)
        .margin({ left: 4, right: 4 })
      } else {
        Text(fill2(this.lblPos, `${this.idx() + 1}`, `${this.count()}`))
          .fontSize(9)
          .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
          .maxLines(1)
          .padding({ left: 2, right: 2 })
      }
      Row() {
        Text('›')
          .fontSize(13)
          .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
      }
      .width(HIT_W)
      .height(HIT_H)
      .borderRadius(HIT_H / 2)
      .backgroundColor(CardKit.surfaceOn(this.isDark, this.textColor, CardKit.hit(this.isDark)))
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.step(1);
      })
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column() {
      Row() {
        Text(this.lblTitle)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(CardKit.primaryOn(this.isDark, this.textColor))
          .maxLines(1)
        // 宽版才放「待考 N 场」芯片：2*2 挤下这个会把倒计时挤成两行
        if (this.wide() && this.count() > 0) {
          Text(fill2(this.lblLeft, `${this.count()}`, ''))
            .fontSize(8)
            .fontColor(CardKit.accentOn(this.isDark, this.textColor))
            .backgroundColor(CardKit.brandSoftOn(this.isDark, this.textColor))
            .height(15)
            .borderRadius(8)
            .padding({ left: 5, right: 5 })
            .margin({ left: 5 })
            .maxLines(1)
        }
        Blank()
        // 刷新热区常驻在标题右侧：只有一场考试时底部翻页条不出现，放那儿就点不到了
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
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: this.wide() ? 5 : 2 })

      if (this.hasData()) {
        if (this.wide()) {
          Column() {
            ForEach(this.windowItems(), (item: ExamCardItem, i: number) => {
              this.examRow(item, i)
            }, (item: ExamCardItem, i: number) => `${i}_${item.n}_${item.dt}_${item.d}`)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        } else {
          this.hero(this.windowItems()[0])
        }
        if (this.count() > 1) {
          this.footerBar()
        }
      } else if (this.isDemoExam) {
        // 示例态：淡化 + 明确提示去选真实考试（避免用户以为「就这一场」）
        Column() {
          Text(this.lblDemo)
            .fontSize(10)
            .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
          Text(this.examDaysLabel)
            .fontSize(this.wide() ? 26 : 22)
            .fontWeight(FontWeight.Bold)
            .fontColor(CardKit.warn(this.isDark))
            .opacity(0.55)
            .margin({ top: 2 })
          Text(this.lblDemoHint)
            .fontSize(9)
            .fontColor(CardKit.tertiaryOn(this.isDark, this.textColor))
            .margin({ top: 3 })
            .textAlign(TextAlign.Center)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.lblDemoAction)
            .fontSize(9)
            .fontColor(CardKit.accentOn(this.isDark, this.textColor))
            .margin({ top: 4 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else {
        Column() {
          Text(this.lblNoExam)
            .fontSize(12)
            .fontColor(CardKit.secondaryOn(this.isDark, this.textColor))
          Text(this.lblPick)
            .fontSize(9)
            .fontColor(CardKit.accentOn(this.isDark, this.textColor))
            .margin({ top: 4 })
            .textAlign(TextAlign.Center)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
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
