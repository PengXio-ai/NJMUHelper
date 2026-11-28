/**
 * 更新日志页：展示**全部历史**版本日志（关于应用页只显示最新 1 条，此页查看完整历史）
 * 入口：关于应用页更新日志区底部的「查看全部更新日志」
 *
 * 2.10.15 重做 —— 修「文字太多导致页面过长」：
 *  原来把 100+ 个版本**一次性全部展开**，等于把一厚本书摊平在地上：页面长度上不封顶
 *  （实测一万多 vp，滚三四十屏才到底），而且每张卡都是 `MaterialCard`（内含材质承载层），
 *  上百个材质节点同时在场，进场和滚动都很重。现在改成三段式：
 *
 *   ① 收起态 = 一枚**轻量行**（普通 Row，不走材质）：版本号 / 日期 / 条目数 / 首条摘要一行装下，
 *      点它展开成完整卡片；展开后点卡头再收起。收起行高度恒为 62vp，一百多行也就六屏左右。
 *   ② 年份筛选胶囊：117 个版本按年切开，点「2025」就只看 2025（再点「全部」回来）。
 *      比让用户在几万 vp 里盲滚实使得多，且**不需要测坐标/滚到指定 y**，零定位误差。
 *   ③ 默认只展开最新 1 个版本。大屏（expanded / huge）一屏能装下更多，默认给 2 / 3 个，
 *      配合 `DeviceForm.bodySidePad` 限宽居中 —— 这就是大屏的特异性排版：
 *      同样一份内容，宽屏不该只是把手机版拉宽，而要「一进来就能看到更多」。
 *
 * 为什么不用 `List` + `LazyForEach` 做懒加载：收起行本身就是极轻的 Row，
 * 一百多行的构建成本已经低于维护一套 IDataSource 的成本；而展开后高度不定，
 * 塞进 List 反而要额外处理 `scrollToIndex` 与吸顶分组。
 */
import { DeviceForm } from '../common/DeviceForm';
import { AppState } from '../common/AppState';
import { CHANGELOG_ALL, ChangelogItem } from '../common/Changelog';
import { Theme } from '../common/ThemeUtil';
import { PageHeader } from './common/UiKit';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperFill } from './common/WallpaperFill';
import { ChangelogCard } from './common/ChangelogCard';
import { NavImmersive } from '../common/NavImmersive';
import { AppearanceStore } from '../common/AppearanceStore';
import { T } from '../common/I18n';

/** 同一年的版本集合（用于分组渲染 + 年份胶囊） */
interface YearGroup {
  year: string;
  items: ChangelogItem[];
}

@Component
export struct ChangelogPage {
  /** 深浅色订阅：Theme.colorOf 内部读 AppStorage 不登记响应式依赖，必须声明本字段才能重绘 */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 窗口档位 / 窗口宽：超宽窗口把正文居中收窄（见 DeviceForm.bodySidePad） */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  @StorageProp('uiWinW') uiWinW: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  /** 灰字广播订阅：颜色表达式需传 this.grayTick 才登记响应式依赖（否则改色不实时刷新） */
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  /** 主题色：年份胶囊选中态、展开/收起按钮的强调色跟随主题 */
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;

  /** 已展开的版本号集合（收起态只存版本号，比给每条日志挂状态省得多） */
  @State expanded: string[] = [];
  /** 年份筛选：'' = 全部，其余为四位年份 */
  @State yearFilter: string = '';

  aboutToAppear(): void {
    // 默认展开数量跟屏幕走：大屏一屏能看到多个版本开头，只开一个反而显得空
    let n: number = 1;
    if (this.uiSizeClass === DeviceForm.HUGE) {
      n = 3;
    } else if (this.uiSizeClass === DeviceForm.EXPANDED) {
      n = 2;
    }
    const init: string[] = [];
    for (let i: number = 0; i < n && i < CHANGELOG_ALL.length; i++) {
      init.push(CHANGELOG_ALL[i].version);
    }
    this.expanded = init;
  }

  // ── 数据派生 ────────────────────────────────────────────────

  /** 全部年份（新→旧，按 CHANGELOG_ALL 顺序天然有序，去重即可） */
  private years(): string[] {
    const out: string[] = [];
    for (const e of CHANGELOG_ALL) {
      const y: string = e.date.substring(0, 4);
      if (out.indexOf(y) < 0) {
        out.push(y);
      }
    }
    return out;
  }

  /** 按当前年份筛选后的分组（'' = 全部） */
  private groups(): YearGroup[] {
    const out: YearGroup[] = [];
    for (const e of CHANGELOG_ALL) {
      const y: string = e.date.substring(0, 4);
      if (this.yearFilter.length > 0 && y !== this.yearFilter) {
        continue;
      }
      const last: YearGroup | undefined = out.length > 0 ? out[out.length - 1] : undefined;
      if (last !== undefined && last.year === y) {
        last.items.push(e);
      } else {
        const g: YearGroup = { year: y, items: [e] };
        out.push(g);
      }
    }
    return out;
  }

  /** 当前筛选下可见的版本数 */
  private visibleCount(): number {
    let n: number = 0;
    for (const g of this.groups()) {
      n += g.items.length;
    }
    return n;
  }

  /** 一个版本内的实际条目数：`@新增@` / `@修复@` 是分组小标题，不算一条更新 */
  private itemCount(e: ChangelogItem): number {
    let n: number = 0;
    for (const it of e.items) {
      if (!it.startsWith('@新增@') && !it.startsWith('@修复@')) {
        n++;
      }
    }
    return n;
  }

  /** 收起行的一行摘要：取第一条真正的更新（跳过开头的分组小标题） */
  private firstLine(e: ChangelogItem): string {
    for (const it of e.items) {
      if (!it.startsWith('@新增@') && !it.startsWith('@修复@')) {
        return it;
      }
    }
    return '';
  }

  /** 该版本是否展开 */
  private isOpen(version: string): boolean {
    return this.expanded.indexOf(version) >= 0;
  }

  /**
   * 翻转展开状态。
   * 必须**整体赋新数组**：`@State` 数组虽然拦截了 push/splice，但这里同时要从多处调用
   * （收起行、卡头、全部展开），一律走「拷一份改完赋回」`，不会出现「改了但没触发重渲染」的偶发。
   */
  private toggle(version: string): void {
    const next: string[] = this.expanded.slice();
    const i: number = next.indexOf(version);
    if (i >= 0) {
      next.splice(i, 1);
    } else {
      next.push(version);
    }
    this.expanded = next;
  }

  /** 当前可见版本是否已全部展开 */
  private allOpen(): boolean {
    for (const g of this.groups()) {
      for (const e of g.items) {
        if (!this.isOpen(e.version)) {
          return false;
        }
      }
    }
    return true;
  }

  /** 一次性展开 / 收起当前可见的全部版本 */
  private toggleAll(): void {
    if (this.allOpen()) {
      this.expanded = [];
      return;
    }
    const next: string[] = [];
    for (const g of this.groups()) {
      for (const e of g.items) {
        next.push(e.version);
      }
    }
    this.expanded = next;
  }

  private sidePad(): number {
    return DeviceForm.bodySidePad(this.uiSizeClass, this.uiWinW);
  }

  // ── 视图 ────────────────────────────────────────────────────

  /**
   * 收起态的轻量行。
   *
   * 刻意不走 `MaterialCard`：这一行会同时存在一百多个，材质承载层（每个都带
   * systemMaterial + Toggle）铺一百多份的代价远大于收益；而且收起行是**目录**性质，
   * 视觉上本就该比内容卡弱一档 —— 一层淡底 + 12 圆角刚好。
   */
  @Builder
  foldRow(e: ChangelogItem) {
    Row() {
      Column({ space: 3 }) {
        Row() {
          Text(`v${e.version}`)
            .fontSize(14)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor($r('app.color.text_primary'))
          Text(`  ${e.date}`)
            .fontSize(11)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .fontStyle(GlassMaterial.styleItalic(this.grayTick))
            .fontWeight(GlassMaterial.styleWeight(this.grayTick))
            .linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        }
        .alignItems(VerticalAlign.Center)

        // 首条摘要：折起来之后还能扫一眼「这版大概改了什么」，不用挨个点开
        Text(this.firstLine(e))
          .fontSize(12)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
          .fontStyle(GlassMaterial.styleItalic(this.grayTick))
          .fontWeight(GlassMaterial.styleWeight(this.grayTick))
          .linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(T('{0} 条', this.itemCount(e)))
        .fontSize(10)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .fontStyle(GlassMaterial.styleItalic(this.grayTick))
        .fontWeight(GlassMaterial.styleWeight(this.grayTick))
        .linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .margin({ left: 10, right: 6 })

      // 收起态箭头朝右（点开），展开后卡头那枚朝下（点收）
      Image($r('app.media.chevron_right'))
        .width(13)
        .height(13)
        .fillColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
    }
    .width('100%')
    .height(62)
    .padding({ left: 14, right: 12 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius(12)
    .margin({ bottom: 8 })
    .onClick(() => {
      this.toggle(e.version);
    })
  }

  /** 年份胶囊：选中 = 主题色实底（深色字），未选 = 淡玻璃底 */
  @Builder
  yearChip(label: string, value: string) {
    Text(label)
      .fontSize(12)
      .fontWeight(this.yearFilter === value
        ? (this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
        : FontWeight.Normal)
      .fontColor(this.yearFilter === value ? Theme.onBrand() : $r('app.color.text_secondary'))
      .backgroundColor(this.yearFilter === value ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'))
      .borderRadius(14)
      .padding({ left: 13, right: 13, top: 6, bottom: 6 })
      .margin({ right: 8 })
      .onClick(() => {
        this.yearFilter = value;
      })
  }

  /** 年份筛选项（横向滑动；必须给显式高度，竖向不受约束的容器里量不到高度会塌成 0） */
  @Builder
  yearBar() {
    Scroll() {
      Row() {
        this.yearChip(T('全部'), '')
        ForEach(this.years(), (y: string) => {
          this.yearChip(y, y)
        }, (y: string) => y)
      }
      .alignItems(VerticalAlign.Center)
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.None)
    .width('100%')
    .height(40)
  }

  /** 统计行：可见版本数 + 一键展开/收起 */
  @Builder
  headBar() {
    Row() {
      Text(this.yearFilter.length === 0
        ? T('共 {0} 个版本', CHANGELOG_ALL.length)
        : T('{0} 年 · {1} 个版本', this.yearFilter, this.visibleCount()))
        .fontSize(12)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .fontStyle(GlassMaterial.styleItalic(this.grayTick))
        .fontWeight(GlassMaterial.styleWeight(this.grayTick))
        .linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Text(this.allOpen() ? T('全部收起') : T('全部展开'))
        .fontSize(12)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
        .fontColor(Theme.colorOf(this.themeColor))
        .padding({ left: 10, right: 4, top: 4, bottom: 4 })
        .onClick(() => {
          this.toggleAll();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ bottom: 2 })
  }

  /** 年份小标题（仅「全部」模式下显示，筛选到单一年份时它自己就是标题，不必再挂一行） */
  @Builder
  yearHeader(year: string) {
    Row() {
      Text(year)
        .fontSize(13)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
        .fontColor($r('app.color.text_primary'))
      Column()
        .layoutWeight(1)
        .height(1)
        .backgroundColor($r('app.color.divider'))
        .margin({ left: 10 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 14, bottom: 8 })
  }

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.TopStart }) {
        // 二级页壁纸底层（无壁纸回 bg_page，不透下层）
        WallpaperFill()

        // 内容全屏：顶部占位随内容滚走，让上滑的内容进入悬浮顶栏下层
        Scroll() {
          Column() {
            // 顶栏占位（滚动时随内容滚走）
            Column()
              .width('100%')
              .height(this.getUIContext().px2vp(this.topInsetPx) + 60)

            this.headBar()
            this.yearBar()

            ForEach(this.groups(), (g: YearGroup) => {
              if (this.yearFilter.length === 0) {
                this.yearHeader(g.year)
              }
              ForEach(g.items, (e: ChangelogItem) => {
                if (this.isOpen(e.version)) {
                  ChangelogCard({
                    version: e.version,
                    date: e.date,
                    items: e.items,
                    headerToggle: true,
                    onHeaderClick: () => {
                      this.toggle(e.version);
                    }
                  })
                } else {
                  this.foldRow(e)
                }
                // key 带上展开态：只以 version 为 key 时，if/else 命中同一 key 不会重建子树，
                // 会出现「点了没反应」或「展开的卡和收起行同时残留」
              }, (e: ChangelogItem) => `${e.version}_${this.isOpen(e.version) ? 'o' : 'c'}`)
            }, (g: YearGroup) => `${g.year}_${g.items.length}_${this.yearFilter}`)
          }
          .width('100%')
          .padding({ left: this.sidePad(), right: this.sidePad(), bottom: 40 + this.getUIContext().px2vp(this.bottomInsetPx) })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .onScroll((_x: number, offY: number) => {
          NavImmersive.onScrollStep(offY);
        })
        .onScrollStop(() => { NavImmersive.onScrollStop(); })
        // 滚到顶一律全显：沉到底之后如果内容到顶了，用户视角就是「看不到东西了」，
        // 此时必须把顶栏/底栏还回来（官方 DynamicHide 也是这个规则）
        .onReachStart(() => { NavImmersive.revealFromEdge(); })

        // 统一头部（悬浮层）
        PageHeader({
          title: T('更新日志'),
          onBack: () => {
            AppState.stack.pop();
          }
        })
      }
      .width('100%')
      .height('100%')
    }
    .backgroundColor($r('app.color.bg_page'))
    .hideTitleBar(true)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
    .width('100%')
    .height('100%')
  }
}
