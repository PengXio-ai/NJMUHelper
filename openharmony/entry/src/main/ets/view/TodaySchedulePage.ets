/**
 * TodaySchedulePage —— 今日课表（横向滑动可看未来 6 天）
 *
 * 设计目标：一屏看完一天所有课，信息密度优先；左右滑切换日期。
 *  - 顶栏：标题 + 当前所选日期的日历行（11 月 24 日 · 周二 · 第 13 周）+ 节数
 *  - 日期条：今天 / 明天 / 周三 …（7 格，可点、可横滑），选中格实底
 *  - 每天一页（Swiper）：概览条（节数 / 起止 / 学时）+ 时间轴课程卡
 *  - 课程卡三行：时间 + 课程名 + 状态 / 节次·教室 / 类型·教师·学分·周次
 *  - 今天这一页：进行中绿描边 + 底部进度条 + 剩余分钟；未来日不显示实时状态
 *
 * ── 为什么状态标签是独立子组件（DayStateChip / DayOngoingBar）──
 * ArkUI 的 `ForEach` 是**按键复用**的：key 不变就整块沿用旧节点，连里面的
 * `this.stateText(row)` 都不会重算。改前本页 30s 定时器重建了 `rows` 数组，
 * 但 key 一直是 `row.course.id` —— 于是「剩 25 分」从进页面起就再也不会变。
 * 现在时间敏感的文案/进度条各自订阅 `todayClockTick`（每分钟一跳），
 * 只有它们自己重建；页面主体不跟着重排，滑动依旧跟手。
 */
import { AppState } from '../common/AppState';
import { AppearanceStore } from '../common/AppearanceStore';
import { Const } from '../common/Constants';
import { DateUtil } from '../common/DateUtil';
import { SectionUtil } from '../common/SectionUtil';
import { LogStore } from '../common/LogStore';
import { Theme } from '../common/ThemeUtil';
import { WallpaperTone } from '../common/WallpaperTone';
import { I18n, T } from '../common/I18n';
import { JwApi } from '../api/JwApi';
import { CourseItem, TermInfo } from '../model/Models';
import { BackButton } from './common/BackButton';
import { Immersive } from './common/Immersive';
import { EmptyTip, LoadingTip } from './common/UiKit';
import { MaterialCard } from './common/MaterialCard';
import { GlassMaterial } from '../common/GlassMaterial';
import { ImmersiveShift } from './common/ImmersiveShift';
import { NavImmersive } from '../common/NavImmersive';
import { WallpaperFill } from './common/WallpaperFill';
import { DeviceForm } from '../common/DeviceForm';

/** 可横向浏览的天数：今天 + 未来 6 天（够看完这一周剩下的课，也不会建太多页面） */
const DAY_SPAN: number = 7;
/** 分钟心跳：30s 一跳，够跟手（倒计时按分钟显示）又不费电 */
const CLOCK_MS: number = 30000;

/** 单日里的一节课（时间预先算好，build 内不再解析作息） */
interface DayRow {
  course: CourseItem;
  startMin: number;
  endMin: number;
  startText: string;
  endText: string;
}

/** 一天的课表数据 + 概览（build 内只读，不重算） */
interface DayBlock {
  /** 相对今天的天数：0=今天 */
  offset: number;
  /** 1=周一 … 7=周日 */
  weekday: number;
  /** 该日期所属教学周（学期外兜底 1） */
  week: number;
  /** 今天 / 明天 / 周三 */
  label: string;
  /** 日号：24 */
  dateNum: string;
  /** 11 月 24 日 · 周二 */
  dateFull: string;
  rows: DayRow[];
  /** 数据指纹：Swiper 的 key 用它，课表刷新后能重建对应那一天 */
  sig: string;
  count: string;
  range: string;
  hours: string;
}

/**
 * 课程状态标签：**自己**订阅分钟心跳。
 * 只有本组件重建，页面与列表都不会因为「分钟变了」而重排。
 */
@Component
struct DayStateChip {
  /** 分钟心跳（页面每 30s 写一次 AppStorage） */
  @StorageProp('todayClockTick') clock: number = 0;
  @Prop startMin: number = 0;
  @Prop endMin: number = 0;
  /** 主题色（待开始时的底色；已结束用灰、进行中用固定绿） */
  @Prop accent: string = '#0A66C2';

  private nowMin(): number {
    // 用**心跳时间戳**而不是 Date.now()：既保证状态每分钟跟着心跳走，
    // 又保证 @StorageProp 真的在 build 期间被读到 —— 不读它就不会登记依赖，
    // 心跳变了本组件也不会重建（改了白改）。
    const t: number = this.clock;
    if (t <= 0) {
      return DateUtil.minutesOfNow();
    }
    const d: Date = new Date(t);
    return d.getHours() * 60 + d.getMinutes();
  }

  private text(): string {
    const n: number = this.nowMin();
    if (n > this.endMin) {
      return T('已结束');
    }
    if (n >= this.startMin) {
      const left: number = this.endMin - n;
      // 下课前 1 分钟内再报「剩 0 分」是废话，直接说快下课了
      return left <= 1 ? T('即将下课') : T('剩 {0} 分', left);
    }
    const diff: number = this.startMin - n;
    if (diff <= 0) {
      return T('即将开始');
    }
    if (diff < 60) {
      return T('{0} 分钟后', diff);
    }
    return T('{0} 时 {1} 分后', Math.floor(diff / 60), diff % 60);
  }

  private bg(): string {
    const n: number = this.nowMin();
    if (n > this.endMin) {
      return '#9AA0A6';
    }
    return n >= this.startMin ? '#1E9E5A' : this.accent;
  }

  build() {
    Text(this.text())
      .fontSize(9)
      .fontColor('#FFFFFF')
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      .backgroundColor(this.bg())
      .borderRadius(7)
      .margin({ left: 6 })
      .maxLines(1)
  }
}

/**
 * 「进行中」进度条：同样只订阅分钟心跳。
 * 不在上课时段时高度/透明度归零 —— build 根节点必须是单一组件，不能整块 if 掉。
 */
@Component
struct DayOngoingBar {
  @StorageProp('todayClockTick') clock: number = 0;
  @Prop startMin: number = 0;
  @Prop endMin: number = 0;

  private nowMin(): number {
    // 同 DayStateChip：必须真读一次心跳，否则不会登记依赖
    const t: number = this.clock;
    if (t <= 0) {
      return DateUtil.minutesOfNow();
    }
    const d: Date = new Date(t);
    return d.getHours() * 60 + d.getMinutes();
  }

  private ongoing(): boolean {
    const n: number = this.nowMin();
    return n >= this.startMin && n <= this.endMin;
  }

  private pct(): number {
    const span: number = this.endMin - this.startMin;
    if (span <= 0) {
      return 0;
    }
    const done: number = this.nowMin() - this.startMin;
    return Math.max(0, Math.min(100, Math.round(done / span * 100)));
  }

  build() {
    Row() {
      Row()
        .width(`${this.pct()}%`)
        .height(2)
        .backgroundColor('#1E9E5A')
        .borderRadius(1)
    }
    .width('100%')
    .height(this.ongoing() ? 2 : 0)
    .opacity(this.ongoing() ? 1 : 0)
    .backgroundColor('rgba(30,158,90,0.18)')
    .borderRadius(1)
    .margin({ top: this.ongoing() ? 6 : 0 })
  }
}

@Component
export struct TodaySchedulePage {
  /** 窗口档位：超宽窗口下内容列收窄居中 */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  // 键名必须是 'fontWeightMode'：历史上这里写成 'fwMode'，AppStorage 里根本没有这个键，
  // 于是本页永远是 'follow' —— 全局字重设置在本页完全不生效（字体管理页改了半天不生效的元凶）。
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;

  @State days: DayBlock[] = [];
  /** 当前所在页（0=今天）；点击日期条与左右滑动共用这一个状态 */
  @State dayIdx: number = 0;
  @State refreshing: boolean = false;
  @State loading: boolean = true;
  /** 分钟心跳定时器 */
  private clockTimer: number = -1;

  aboutToAppear(): void {
    // 首页「下一节课 / 下次课」跳过来时可能指定了要看哪天（0=今天）
    const want: number = AppState.todayScheduleDayOffset;
    this.dayIdx = want > 0 ? Math.min(DAY_SPAN - 1, Math.floor(want)) : 0;
    AppState.todayScheduleDayOffset = 0;
    this.refreshCourses();
    this.publishClock();
    this.clockTimer = setInterval(() => {
      this.publishClock();
    }, CLOCK_MS);
  }

  aboutToDisappear(): void {
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
  }

  /** 写一次分钟心跳：只有 DayStateChip / DayOngoingBar 订阅它 */
  private publishClock(): void {
    try {
      AppStorage.setOrCreate<number>('todayClockTick', Date.now());
    } catch (e) {
      // 非 UI 上下文：忽略
    }
  }

  private term(): TermInfo {
    return AppState.term;
  }

  private async refreshCourses(): Promise<void> {
    const cached: CourseItem[] = JwApi.loadCachedCourses();
    if (cached.length > 0) {
      this.days = this.buildDays(cached);
      this.loading = false;
    }
    try {
      const fresh: CourseItem[] = await JwApi.getCoursesSmart(this.term().id, false);
      if (fresh.length > 0) {
        this.days = this.buildDays(fresh);
      }
    } catch (e) {
      LogStore.log('今日课表', '刷新', '失败回退缓存', LogStore.errorOf(e as Object));
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  /** 一次性把 7 天都算好：滑动时不再做任何数据计算，只切节点 */
  private buildDays(courses: CourseItem[]): DayBlock[] {
    const today: Date = DateUtil.startOfDay(new Date());
    const out: DayBlock[] = [];
    for (let i: number = 0; i < DAY_SPAN; i++) {
      const date: Date = DateUtil.addDays(today, i);
      const weekday: number = DateUtil.weekdayOf(date);
      // 演示周次（功能浏览模式）优先：否则演示数据永远对不上真实周次
      let week: number = AppState.mockCurrentWeek > 0
        ? AppState.mockCurrentWeek
        : DateUtil.weekOfTerm(this.term(), date);
      if (week < 1) {
        week = 1;
      }
      const rows: DayRow[] = [];
      for (const c of courses) {
        if (c.noSchedule || c.weekday !== weekday || !c.weeks.includes(week)) {
          continue;
        }
        rows.push(this.rowOf(c));
      }
      rows.sort((a: DayRow, b: DayRow) => a.startMin - b.startMin);
      out.push({
        offset: i,
        weekday: weekday,
        week: week,
        label: this.labelOf(i, weekday),
        dateNum: `${date.getDate()}`,
        dateFull: I18n.monthDayWeek(date),
        rows: rows,
        sig: this.sigOf(rows),
        count: `${rows.length}`,
        range: rows.length === 0 ? '--:--' : `${rows[0].startText}-${this.lastEnd(rows)}`,
        hours: this.totalHours(rows)
      });
    }
    return out;
  }

  private rowOf(c: CourseItem): DayRow {
    const s: number = SectionUtil.startMinCurrent(c.startSection);
    const e: number = SectionUtil.endMinCurrent(c.endSection);
    return {
      course: c,
      startMin: s,
      endMin: e,
      startText: this.secText(c.startSection, false),
      endText: this.secText(c.endSection, true)
    };
  }

  /** 数据指纹：课程 id + 起止分钟，任何一项变了都让 Swiper 重建那一页 */
  private sigOf(rows: DayRow[]): string {
    let s: string = '';
    for (const r of rows) {
      s += `${r.course.id}_${r.startMin}_${r.endMin}|`;
    }
    return s;
  }

  private labelOf(offset: number, weekday: number): string {
    if (offset === 0) {
      return T('今天');
    }
    if (offset === 1) {
      return T('明天');
    }
    return Const.WEEK_LABELS[weekday - 1];
  }

  /** 单节起止时刻：按当前生效作息（尊重用户的课表设置），不再读硬编码 Const.SECTIONS */
  private secText(section: number, end: boolean): string {
    const min: number = end
      ? SectionUtil.endMinCurrent(section)
      : SectionUtil.startMinCurrent(section);
    const h: number = Math.floor(min / 60);
    const m: number = min % 60;
    return `${h < 10 ? '0' : ''}${h}:${m < 10 ? '0' : ''}${m}`;
  }

  private lastEnd(rows: DayRow[]): string {
    let m: number = 0;
    let text: string = '--:--';
    for (const r of rows) {
      if (r.endMin > m) {
        m = r.endMin;
        text = r.endText;
      }
    }
    return text;
  }

  /** 当天总学时（按 45 分钟 / 学时折算） */
  private totalHours(rows: DayRow[]): string {
    let min: number = 0;
    for (const r of rows) {
      min += r.endMin - r.startMin;
    }
    return `${Math.round(min / 45 * 10) / 10}`;
  }

  private currentDay(): DayBlock | null {
    if (this.days.length === 0) {
      return null;
    }
    const i: number = Math.max(0, Math.min(this.days.length - 1, this.dayIdx));
    return this.days[i];
  }

  /** 顶栏副标题：所选日期的日历行 + 教学周 */
  private subtitle(): string {
    const d: DayBlock | null = this.currentDay();
    if (d === null) {
      return '';
    }
    return `${d.dateFull} · ${T('第 {0} 周', d.week)}`;
  }

  /** 顶栏右上的节数：今天说「今日 N 节」，未来日说「共 N 节」 */
  private headCount(): string {
    const d: DayBlock | null = this.currentDay();
    if (d === null) {
      return '';
    }
    if (d.rows.length === 0) {
      return d.offset === 0 ? T('今日无课') : '';
    }
    return d.offset === 0 ? T('今日 {0} 节', d.rows.length) : T('共 {0} 节', d.rows.length);
  }

  private emptyText(offset: number): string {
    return offset === 0 ? T('今日无课') : T('这一天没有课程');
  }

  private topVp(): number {
    return this.getUIContext().px2vp(this.topInsetPx);
  }

  /**
   * 超宽窗口的内容最大宽度；返回 '100%' 表示不限制。
   * 必须真读一次 this.uiSizeClass —— 静态值不在响应式依赖图里，不读就不重排。
   */
  private contentCap(): Length {
    const s: string = this.uiSizeClass;
    const cap: number = DeviceForm.contentMaxWidth();
    return cap > 0 ? cap : '100%';
  }

  build() {
    NavDestination() {
      Stack() {
        WallpaperFill()
        Column() {
          // 顶栏（外包 ImmersiveShift：跟着滚动滑走；订阅下沉到壳组件，本页不订阅 navProgress）
          ImmersiveShift({ shiftH: this.topVp() + 56 }) {
            Stack({ alignContent: Alignment.TopStart }) {
              Column()
                .width('100%')
                .height(this.topVp() + 56)
                .linearGradient({ angle: 180, colors: Theme.barGradient(this.themeColor, this.barStyle) })
                .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
              Row() {
                BackButton({ onBack: () => { AppState.stack.pop(); } })
                Column() {
                  Text(T('今日课表'))
                    .fontSize(19)
                    .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                    .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                    .height(26)
                    .lineHeight(26)
                  Text(this.subtitle())
                    .fontSize(10)
                    .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                    .height(14)
                    // 定死 14vp 的副标题行：不限行时多语言（德语「12. Woche」+ 长日期）会折成两行，
                    // 第二行被 14vp 裁掉，只剩上半截字。
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Text(this.headCount())
                  .fontSize(10)
                  .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                  .maxLines(1)
              }
              .width('100%')
              .height(this.topVp() + 56)
              .alignItems(VerticalAlign.Top)
              .padding({ left: 10, right: 16, top: this.topVp() + 8, bottom: 8 })
            }
            .width('100%')
            .height(this.topVp() + 56)
          }

          // 日期条：今天 / 明天 / 周三 …（点哪格翻哪页，与左右滑动双向同步）
          if (this.days.length > 0) {
            Scroll() {
              Row() {
                ForEach(this.days, (d: DayBlock, i: number) => {
                  this.dayChip(d, i)
                }, (d: DayBlock, i: number) => `${d.offset}-${i === this.dayIdx ? 'on' : 'off'}`)
              }
              // ⚠ 必须显式占满宽度：竖向 Scroll 的交叉轴默认居中，
              //   Row 不定宽时整排日期会浮在屏幕中间（实测就是这么飘的）
              .width('100%')
              .padding({ left: 14, right: 14 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
            .margin({ top: 6, bottom: 8 })
          }

          // 一天一页：横向滑动切换；页面内容一次算好，滑动只做节点切换
          Swiper() {
            ForEach(this.days, (d: DayBlock) => {
              this.dayPage(d)
            }, (d: DayBlock) => `${d.offset}-${d.sig}`)
          }
          .index(this.dayIdx)
          .onChange((i: number) => {
            if (this.dayIdx !== i) {
              this.dayIdx = i;
            }
          })
          .indicator(false)
          .loop(false)
          .duration(220)
          .curve(Curve.EaseOut)
          .cachedCount(1)
          .width('100%')
          .layoutWeight(1)
          // 超宽窗口：与顶栏同一上限，否则 2560 宽下卡片会被拉成横条
          .constraintSize({ maxWidth: this.contentCap() })

          // 还没有数据时（首次进入、缓存为空）Swiper 里没有页面，给一句明确的话
          if (this.days.length === 0) {
            Column() {
              if (this.loading) {
                LoadingTip({ text: T('正在获取课表…') })
              } else {
                EmptyTip({ ico: $r('app.media.calendar'), text: this.emptyText(0) })
              }
            }
            .layoutWeight(1)
            .width('100%')
            .justifyContent(FlexAlign.Center)
          }
        }
        .width('100%')
        .height('100%')
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Color.Transparent)
    }
    .backgroundColor($r('app.color.bg_page'))
    .hideTitleBar(true)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
  }

  /** 日期条上一格：上「今天/明天/周三」下「24」，选中实底 */
  @Builder
  dayChip(d: DayBlock, i: number) {
    Column() {
      Text(d.label)
        .fontSize(10)
        .maxLines(1)
        .fontColor(i === this.dayIdx ? Theme.onBrand() : $r('app.color.text_secondary'))
      Text(d.dateNum)
        .fontSize(14)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
        .maxLines(1)
        .fontColor(i === this.dayIdx ? Theme.onBrand() : $r('app.color.text_primary'))
        .margin({ top: 2 })
    }
    .width(46)
    .padding({ top: 5, bottom: 5 })
    .borderRadius(12)
    .backgroundColor(i === this.dayIdx ? Theme.colorOf(this.themeColor) : 'rgba(128,128,128,0.10)')
    .margin({ right: 6 })
    .onClick(() => {
      this.dayIdx = i;
    })
  }

  /** 单日页：下拉刷新 + 竖向列表 */
  @Builder
  dayPage(d: DayBlock) {
    Refresh({ refreshing: $$this.refreshing }) {
      Scroll() {
        Column() {
          // 概览条：节数 / 起止 / 学时
          if (d.rows.length > 0) {
            // 外层 Row 只负责限宽（MaterialCard 没有 constraintSize 参数）
            Row() {
              MaterialCard({
                cardRadius: 12,
                cardDirection: FlexDirection.Row,
                cardAlignItems: ItemAlign.Center,
                cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
                cardBlur: GlassMaterial.cardBlur(),
                cardBorderW: GlassMaterial.cardBorderWidth(),
                cardBorderC: GlassMaterial.borderColor(),
                cardShadow: GlassMaterial.cardShadowStyle(),
                cardMaterialShadow: false,
                cardGlow: false,
                cardClickEffect: false
              }) {
                Row() {
                  this.overviewCell(d.count, T('节课'))
                  Divider().vertical(true).height(18).color('rgba(128,128,128,0.22)')
                  this.overviewCell(d.range, T('时间'))
                  Divider().vertical(true).height(18).color('rgba(128,128,128,0.22)')
                  this.overviewCell(d.hours, T('学时'))
                }
                .width('100%')
                .height(40)
                .padding({ left: 4, right: 4 })
              }
            }
            .width('100%')
            .height(40)
            .margin({ bottom: 8 })
          }

          if (d.rows.length === 0) {
            // 读取中 / 真的没课 是两种语义，不能共用一个空状态（空状态的图示会被误读成"确实没课"）
            Column() {
              if (this.loading) {
                LoadingTip({ text: T('正在获取课表…') })
              } else {
                EmptyTip({ ico: $r('app.media.calendar'), text: this.emptyText(d.offset) })
              }
            }
            .width('100%')
            .padding({ top: 24, bottom: 8 })
          } else {
            ForEach(d.rows, (r: DayRow) => {
              this.courseRow(r, d.offset)
            }, (r: DayRow) => `${d.offset}-${r.course.id}`)
          }

          this.fullScheduleButton()
          Column().height(this.getUIContext().px2vp(this.bottomInsetPx) + 20)
        }
        .width('100%')
        // ⚠ 必须给「至少一屏高」：Swiper 页的高度来自内容，内容比视口矮时整块会被
        //   垂直居中，表现就是顶栏下面空出一大截、课程卡飘在屏幕中间（实测 270px）。
        //   minHeight 撑满视口后内容从上往下排；课程多时仍随内容长高、照常滚动。
        .constraintSize({ minHeight: '100%' })
        .justifyContent(FlexAlign.Start)
        .padding({ left: 14, right: 14, top: 6 })
      }
      .scrollBar(BarState.Off)
      .width('100%')
      .height('100%')
      // 沉浸：下滑让顶栏滑走（Scroll 给的是每帧位移量，正数＝内容往上翻）
      .onScroll((_x: number, offY: number) => {
        NavImmersive.onScrollStep(offY);
      })
      .onScrollStop(() => { NavImmersive.onScrollStop(); })
      // 滚到顶一律全显：沉到底之后如果内容到顶了，用户视角就是「看不到东西了」，
      // 此时必须把顶栏/底栏还回来（官方 DynamicHide 也是这个规则）
      .onReachStart(() => { NavImmersive.revealFromEdge(); })
    }
    .onRefreshing(() => {
      this.refreshCourses();
    })
    .width('100%')
    .height('100%')
  }

  @Builder
  overviewCell(value: string, label: string) {
    Column() {
      Text(value)
        .fontSize(value.length > 10 ? 10 : 13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .maxLines(1)
      Text(label)
        .fontSize(9)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 1 })
    }
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** 底部入口：弹出本页 → 切到整周课表 Tab */
  @Builder
  fullScheduleButton() {
    Text(T('查看完整课表'))
      .fontSize(12)
      .fontColor(Theme.colorOf(this.themeColor))
      .width('100%')
      .textAlign(TextAlign.Center)
      .padding({ top: 10, bottom: 10 })
      .onClick(() => {
        AppState.stack.pop();
        AppStorage.setOrCreate<number>('switchTabRequest', 1);
      })
  }

  @Builder
  courseRow(r: DayRow, offset: number) {
    // 材质承载：材质生效时卡片底色让出，由承载层画玻璃；「上课中」的绿色语义靠
    // cardTintOverlay 原色叠层保留（材质本身透明，只换 cardBg 会把颜色丢掉）。
    // 列表行不做跟手流光/按压缩放：一屏十几行，逐帧写 @State 只会让滚动发涩。
    MaterialCard({
      cardRadius: 12,
      cardAlignItems: ItemAlign.Start,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: 1,
      cardBorderC: 'rgba(128,128,128,0.14)',
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMaterialShadow: false,
      cardGlow: false,
      cardMargin: { bottom: 6 }
    }) {
      Column() {
        Row() {
          Text(`${r.startText}-${r.endText}`)
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .margin({ right: 8 })
          Text(r.course.name)
            .fontSize(14)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          // 只有「今天」才谈得上进行中/倒计时；未来日是待上，不显示实时状态更不误导
          if (offset === 0) {
            DayStateChip({
              startMin: r.startMin,
              endMin: r.endMin,
              accent: Theme.colorOf(this.themeColor)
            })
          }
        }
        .width('100%')

        Text(this.secondLine(r))
          .fontSize(10)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 3 })

        Text(this.metaText(r))
          .fontSize(9)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })

        if (offset === 0) {
          DayOngoingBar({ startMin: r.startMin, endMin: r.endMin })
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    }
  }

  /** 第二行：节次 · 教室 */
  private secondLine(row: DayRow): string {
    const sec: string = T('第 {0}-{1} 节', row.course.startSection, row.course.endSection);
    return row.course.location.length > 0 ? `${sec} · ${row.course.location}` : sec;
  }

  /** 第三行元信息：类型 · 教师 · 学分 · 周次（单行拼接，减少节点数） */
  private metaText(row: DayRow): string {
    const parts: string[] = [];
    if (row.course.courseType.length > 0) {
      parts.push(row.course.courseType);
    }
    if (row.course.teacher.length > 0) {
      parts.push(row.course.teacher);
    }
    if (row.course.credit > 0) {
      parts.push(`${row.course.credit} ${T('学分')}`);
    }
    if (row.course.weeksText.length > 0) {
      parts.push(row.course.weeksText);
    }
    return parts.join(' · ');
  }
}
