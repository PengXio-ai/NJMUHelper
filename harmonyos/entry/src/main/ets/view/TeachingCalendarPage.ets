/**
 * 教学周历（二级页）：把教务处「教学周历」表格还原成可读的周网格
 *
 * ── 与首页月历的分工 ──
 * 首页日历是「自然月 × 周一~周日」的小月历，适合看"这个月哪天放假"；
 * 本页是「教学周 × 周一~周日」的周网格，适合看"第 12 周是哪几天"、数到期末还剩几周。
 * 两者数据同源（JwApi.getTeachingCalendar / SchoolCalendar），不重复维护。
 *
 * ── 列数不要写死 ──
 * TeachingCalendar.weekNumbers 的长度随学期长度变化（内置数据实测 19 列，注释里写的 25 是上限），
 * 月份分组用 colspan（MonthGroup.span）横向铺开，这里按数组长度自适应。
 *
 * ── 降级 ──
 * 校历取不到时不做空白页：按「开学日 + 19 周」推算一张简化网格，
 * 并提示去首页设置开学日（真正的数据源仍是 TermBase）。
 */

import { DeviceForm } from '../common/DeviceForm';
import { JwApi } from '../api/JwApi';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { DateUtil } from '../common/DateUtil';
import { SchoolCalendar, SC_DAY_HOLIDAY, SC_DAY_WORKDAY } from '../common/SchoolCalendar';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperTone } from '../common/WallpaperTone';
import { Immersive } from './common/Immersive';
import { BackButton } from './common/BackButton';
import { WallpaperFill } from './common/WallpaperFill';
import { MaterialCard } from './common/MaterialCard';
import { LoadingTip } from './common/UiKit';
import { OfflineBar } from './common/OfflineBar';
import { DataStore } from '../common/DataStore';
import { NetState } from '../common/NetState';
import { ImmersiveShift } from './common/ImmersiveShift';
import { TeachingCalendar, MonthGroup, TeachingWeekRow } from '../model/TeachingCalendar';
import { CourseItem, TermInfo } from '../model/Models';
import { T } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';

/** 单元格宽度（vp）：40 × 19 列 ≈ 760，必然超出手机宽度 → 横向滚动 */
const CELL_W: number = 40;
/** 单元格高度（vp） */
const CELL_H: number = 44;
/** 降级网格的周数 */
const FALLBACK_WEEKS: number = 19;

@Component
export struct TeachingCalendarPage {
  /** 窗口档位 / 窗口宽：超宽窗口把正文居中收窄（见 DeviceForm.bodySidePad） */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  @StorageProp('uiWinW') uiWinW: number = 0;
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  @StorageProp('glassStrength') glassStrength: number = 70;
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('subtitleColor') subtitleColor: string = '';

  @State cal: TeachingCalendar | null = null;
  @State loading: boolean = true;
  /** 网络状态：无网时标出「校历来自本机缓存」并允许重试；恢复网络后自动重拉 */
  @StorageProp('netOnline') @Watch('onNetBack') netOnline: boolean = true;
  /** 今天（yyyy-MM-dd），用设备日期而不是校历里的 dqrq，避免缓存过期 */
  @State today: string = DateUtil.format(new Date());
  /** 有课的「周-星期」组合集合，形如 '12-3'，用于格子里的小圆点 */
  private courseMarks: Set<string> = new Set<string>();
  /** 降级网格用的列日期（每列 7 天） */
  @State fallbackCols: string[][] = [];

  aboutToAppear(): void {
    this.buildCourseMarks();
    this.load();
  }

  /** 当前学期课表 → 「周-星期」集合（只标记有课的日子） */
  private buildCourseMarks(): void {
    const term: TermInfo = AppState.term;
    const list: CourseItem[] = JwApi.loadCachedCourses(term.id);
    const marks: Set<string> = new Set<string>();
    for (const c of list) {
      if (c.noSchedule) {
        continue;
      }
      for (const w of c.weeks) {
        marks.add(`${w}-${c.weekday}`);
      }
    }
    this.courseMarks = marks;
  }

  /** 网络恢复：重跑 load()（TTL 已过期才会真的发请求） */
  private onNetBack(): void {
    if (!this.netOnline) {
      return;
    }
    this.load();
  }

  private async load(): Promise<void> {
    this.loading = true;
    try {
      this.cal = await JwApi.getTeachingCalendar();
    } catch (e) {
      this.cal = JwApi.builtinCal();
    } finally {
      this.loading = false;
      if (this.cal === null) {
        this.buildFallback();
      }
    }
  }

  /** 降级：按开学日推算 19 周，每列从周一起 */
  private buildFallback(): void {
    const start: Date = DateUtil.parse(AppState.term.startDate.length > 0
      ? AppState.term.startDate
      : DateUtil.format(new Date()));
    const monday: Date = DateUtil.addDays(start, 1 - DateUtil.weekdayOf(start));
    const cols: string[][] = [];
    for (let i: number = 0; i < FALLBACK_WEEKS; i++) {
      const week: string[] = [];
      for (let d: number = 0; d < 7; d++) {
        week.push(DateUtil.format(DateUtil.addDays(monday, i * 7 + d)));
      }
      cols.push(week);
    }
    this.fallbackCols = cols;
  }

  // ── 数据访问（正常/降级两条路统一出口，@Builder 里只调这几个）──

  /** 列数 */
  private colCount(): number {
    if (this.cal !== null && this.cal.weekNumbers.length > 0) {
      return this.cal.weekNumbers.length;
    }
    return this.fallbackCols.length;
  }

  /** 某列的周次数字（0 表示不显示） */
  private weekNo(col: number): number {
    if (this.cal !== null && col < this.cal.weekNumbers.length) {
      return this.cal.weekNumbers[col];
    }
    return col + 1;
  }

  /** 某列某行（0=周一）的日期 */
  private dateAt(col: number, row: number): string {
    if (this.cal !== null) {
      const r: TeachingWeekRow | undefined = this.cal.rows[row];
      if (r !== undefined && col < r.dates.length) {
        return r.dates[col];
      }
      return '';
    }
    const week: string[] | undefined = this.fallbackCols[col];
    if (week === undefined) {
      return '';
    }
    return week[row] ?? '';
  }

  /** 月份分组（降级时按月实时切分） */
  private months(): MonthGroup[] {
    if (this.cal !== null && this.cal.monthGroups.length > 0) {
      return this.cal.monthGroups;
    }
    const out: MonthGroup[] = [];
    let last: string = '';
    let span: number = 0;
    const n: number = this.colCount();
    for (let i: number = 0; i < n; i++) {
      const d: string = this.dateAt(i, 0);
      const label: string = d.length >= 7 ? `${Number.parseInt(d.substring(5, 7), 10)}月` : '';
      if (label !== last && span > 0) {
        out.push({ label: last, span: span });
        span = 0;
      }
      last = label;
      span++;
    }
    if (span > 0) {
      out.push({ label: last, span: span });
    }
    return out;
  }

  /** 星期标签（一~日） */
  private weekdayLabels(): string[] {
    if (this.cal !== null && this.cal.rows.length >= 7) {
      const out: string[] = [];
      for (const r of this.cal.rows) {
        out.push(r.weekday);
      }
      return out;
    }
    return Const.WEEK_LABELS;
  }

  /** 今天所在的教学周（校历口径：取包含今天的列周次） */
  private calWeekOfToday(): number {
    if (this.cal === null) {
      return 0;
    }
    for (let col: number = 0; col < this.colCount(); col++) {
      for (let row: number = 0; row < 7; row++) {
        if (this.dateAt(col, row) === this.today) {
          return this.weekNo(col);
        }
      }
    }
    return 0;
  }

  /** 开学日推算的教学周 */
  private computedWeekOfToday(): number {
    const w: number = DateUtil.weekOfTerm(AppState.term, new Date());
    return w < 0 ? 0 : w;
  }

  /** 交叉校验文案（两个口径不一致时提示，空串 = 无需提示） */
  private checkText(): string {
    const a: number = this.calWeekOfToday();
    const b: number = this.computedWeekOfToday();
    if (a <= 0 || b <= 0) {
      return '';
    }
    if (a === b) {
      return '';
    }
    return `${T('周次口径不一致')}：${T('校历')} ${a} / ${T('开学日推算')} ${b}。${T('可在首页「日历」里校正开学日')}`;
  }

  /** 格子是否今天 */
  private isToday(date: string): boolean {
    return date === this.today;
  }

  /** 该日是否有课（用小圆点标出） */
  private hasCourse(date: string): boolean {
    if (date.length < 10) {
      return false;
    }
    const d: Date = DateUtil.parse(date);
    const w: number = DateUtil.weekOfTerm(AppState.term, d);
    if (w < 1) {
      return false;
    }
    return this.courseMarks.has(`${w}-${DateUtil.weekdayOf(d)}`);
  }

  /** 日期数字颜色 */
  private dayColor(date: string): ResourceColor {
    if (this.isToday(date)) {
      return '#FFFFFF';
    }
    const t: string = SchoolCalendar.dayType(date);
    if (t === SC_DAY_HOLIDAY) {
      return $r('app.color.accent_orange');
    }
    if (t === SC_DAY_WORKDAY) {
      return $r('app.color.accent_blue');
    }
    return $r('app.color.text_primary');
  }

  @Builder
  header() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column()
        .width('100%')
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .linearGradient({ angle: 180, colors: Theme.barGradient(this.themeColor, this.barStyle) })
        .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
      Row() {
        BackButton({
          onBack: () => {
            AppState.stack.pop();
          }
        })
        Column() {
          Text(T('教学周历'))
            .fontSize(20)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
            .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .height(28)
            .lineHeight(28)
            // 固定 28 高（与顶栏基线对齐）：不限行时多语言长标题会垂直被裁
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.cal !== null && this.cal.semesterLabel.length > 0
            ? this.cal.semesterLabel
            : (AppState.term.startDate.length > 0 ? T('{0} 起', AppState.term.startDate) : T('校历暂不可用')))
            .fontSize(11)
            .fontColor(this.subtitleColor.length > 0 ? this.subtitleColor : WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .height(15)
            .margin({ top: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 6 })
        .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 10, right: 16, bottom: 12, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
      .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
    }
    .width('100%')
  }

  /** 顶部信息卡：今天第几周 + 起止 + 交叉校验提示 */
  @Builder
  infoCard() {
    MaterialCard({
      cardRadius: 16,
      cardPadding: 14,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardMargin: { bottom: 12 }
    }) {
      Column() {
        Row() {
          Text(this.computedWeekOfToday() > 0
            // 整句 + 占位符，不要拼 `T('第') + N + T('周')`：
            //   各语言语序不同（英文是 "Week 5"，"5 周" 就错了），而且中文的「第/周」
            //   是两个独立词条、英文里必须合成一个 "Week"，拼接必然多出一个词。
            ? T('第 {0} 周', this.computedWeekOfToday())
            : T('未开学'))
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(Theme.colorOf(this.themeColor))
          Blank()
          Text(`${T('共')} ${this.colCount()} ${T('教学周')}`)
            .fontSize(11)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        }
        .width('100%')

        Text(AppState.term.startDate.length > 0
          ? `${AppState.term.startDate} ~ ${this.lastDate()}`
          : T('开学日未设置，可在首页「日历」里设置'))
          .fontSize(11)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
          .width('100%')
          .margin({ top: 6 })

        if (this.checkText().length > 0) {
          Text(this.checkText())
            .fontSize(10)
            .fontColor($r('app.color.accent_orange'))
            .width('100%')
            .margin({ top: 6 })
        }

        Text(`${T('节假日数据')}：${SchoolCalendar.coverage()}（${T('内置，过期请手动停课')}）`)
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .width('100%')
          .margin({ top: 6 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  /** 校历最后一天 */
  private lastDate(): string {
    if (this.cal !== null && this.cal.endDate.length > 0) {
      return this.cal.endDate;
    }
    const n: number = this.colCount();
    if (n === 0) {
      return '';
    }
    return this.dateAt(n - 1, 6);
  }

  /** 星期左侧固定列 */
  @Builder
  weekdayColumn() {
    Column() {
      // 与右侧表头（月份 22 + 周次 20）等高占位
      Column()
        .width('100%')
        .height(42)
      ForEach(this.weekdayLabels(), (label: string) => {
        Text(label)
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .width('100%')
          .height(CELL_H)
          .textAlign(TextAlign.Center)
      }, (label: string) => label)
    }
    .width(24)
  }

  /** 周网格（表头 + 7 行日期，整块横向滚动以保持列对齐） */
  @Builder
  grid() {
    Row() {
      this.weekdayColumn()
      Scroll() {
        Column() {
          // 月份分组
          Row() {
            ForEach(this.months(), (m: MonthGroup) => {
              Text(m.label)
                .fontSize(9)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                .width(CELL_W * m.span)
                .height(18)
                .textAlign(TextAlign.Center)
            }, (m: MonthGroup) => `${m.label}_${m.span}`)
          }
          .height(18)

          // 周次
          Row() {
            ForEach(this.colList(), (col: number) => {
              Text(this.weekNo(col) > 0 ? `${this.weekNo(col)}` : '')
                .fontSize(9)
                .fontColor(this.weekNo(col) === this.computedWeekOfToday()
                  ? Theme.colorOf(this.themeColor)
                  : GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                .width(CELL_W)
                .height(24)
                .textAlign(TextAlign.Center)
            }, (col: number) => `wk_${col}`)
          }
          .height(24)

          // 7 行日期
          ForEach(this.rowList(), (row: number) => {
            Row() {
              ForEach(this.colList(), (col: number) => {
                this.dayCell(col, row)
              }, (col: number) => `d_${row}_${col}`)
            }
            .height(CELL_H)
          }, (row: number) => `row_${row}`)
        }
        .alignItems(HorizontalAlign.Start)
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .layoutWeight(1)
      .align(Alignment.TopStart)
      // 沉浸：顶栏跟着日历表滑走（key 唯一）
      .onScroll((_x: number, y: number) => { NavImmersive.onScrollStep(y); })
      .onScrollStop(() => { NavImmersive.onScrollStop(); })
      .onReachStart(() => { NavImmersive.revealFromEdge(); })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  /** 单个日期格 */
  @Builder
  dayCell(col: number, row: number) {
    Column() {
      if (this.dateAt(col, row).length >= 10) {
        Row() {
          Text(`${Number.parseInt(this.dateAt(col, row).substring(8, 10), 10)}`)
            .fontSize(12)
            .fontWeight(this.isToday(this.dateAt(col, row)) ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(this.dayColor(this.dateAt(col, row)))
          if (SchoolCalendar.dayType(this.dateAt(col, row)) === SC_DAY_HOLIDAY) {
            Text('休')
              .fontSize(7)
              .fontColor($r('app.color.accent_orange'))
              .margin({ left: 1 })
          } else if (SchoolCalendar.dayType(this.dateAt(col, row)) === SC_DAY_WORKDAY) {
            Text('班')
              .fontSize(7)
              .fontColor($r('app.color.accent_blue'))
              .margin({ left: 1 })
          }
        }
        .alignItems(VerticalAlign.Top)

        // 有课标记
        Column()
          .width(4)
          .height(4)
          .borderRadius(2)
          .backgroundColor(this.hasCourse(this.dateAt(col, row))
            ? Theme.colorOf(this.themeColor)
            : Color.Transparent)
          .margin({ top: 3 })
      }
    }
    .width(CELL_W)
    .height(CELL_H)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.isToday(this.dateAt(col, row)) ? Theme.colorOf(this.themeColor) : Color.Transparent)
    .borderRadius(6)
  }

  /** 列索引缓存（2.5.5）：colCount 可达 150+，原来每次 build 都新建同长数组，
   *  新引用会让 ForEach 把整条时间轴 diff 一遍 */
  private memoColN: number = -1;
  private memoCols: number[] = [];

  /** 列索引列表（ForEach 需要变量） */
  private colList(): number[] {
    const n: number = this.colCount();
    if (this.memoColN === n) {
      return this.memoCols;
    }
    const out: number[] = [];
    for (let i: number = 0; i < n; i++) {
      out.push(i);
    }
    this.memoColN = n;
    this.memoCols = out;
    return out;
  }

  /** 行索引列表 0..6（常量，避免每次 build 新建数组） */
  private static readonly ROWS: number[] = [0, 1, 2, 3, 4, 5, 6];

  private rowList(): number[] {
    return TeachingCalendarPage.ROWS;
  }

  build() {
    NavDestination() {
      Stack() {
        WallpaperFill()
        Column() {
          ImmersiveShift({ shiftH: this.getUIContext().px2vp(this.topInsetPx) + 60 }) {
            this.header()
          }
          Scroll() {
            Column() {
              // 离线提示：校历有内置降级表，**不给提示时用户看不出这是"推算值"还是官网校历**
              if (!this.netOnline && !JwApi.USE_MOCK) {
                OfflineBar({
                  detail: NetState.cacheAgeDetail([DataStore.KEY_JWC_CAL], T('校历')),
                  onAction: () => {
                    this.load();
                  }
                })
              }
              this.infoCard()
              MaterialCard({
                cardRadius: 16,
                cardPadding: 10,
                cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
                cardBlur: GlassMaterial.cardBlur(),
                cardBorderW: GlassMaterial.cardBorderWidth(),
                cardBorderC: GlassMaterial.borderColor(),
                cardMargin: { bottom: 12 }
              }) {
                if (this.loading && this.colCount() === 0) {
                  LoadingTip({ text: T('加载校历…') })
                } else {
                  Column() {
                    this.grid()
                    Text(T('左右滑动查看完整学期（单元格右下圆点表示当天有课）'))
                      .fontSize(10)
                      .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                      .width('100%')
                      .margin({ top: 10 })
                  }
                  .width('100%')
                }
              }
            }
            .width('100%')
            .padding({ left: DeviceForm.bodySidePad(this.uiSizeClass, this.uiWinW), right: DeviceForm.bodySidePad(this.uiSizeClass, this.uiWinW), top: 8, bottom: 24 })
          }
          .layoutWeight(1)
          .scrollBar(BarState.Off)
          .align(Alignment.Top)
        }
        .width('100%')
        .height('100%')
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
  }
}
