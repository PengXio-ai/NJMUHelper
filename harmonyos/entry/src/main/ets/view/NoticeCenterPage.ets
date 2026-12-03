/**
 * 通知公告中心（四源合并：教务 / 学校官网 / 学工处 / 科研院）
 *
 * 为什么要单独一页而不是塞进资讯 Tab：
 *   资讯页的状态机是「每板块一组 lists/pageIdx/hasMore/loadingMore/pendingMore」，
 *   四源异步归并塞不进去；而且通知（要办的事）与新闻（要读的事）是两类心智。
 *
 * 点击行为：
 *   教务通知 → JwNoticeDetailPage（原生渲染 + 附件）
 *   其余来源 → NewsDetailPage（博达正文，原生渲染；parseDetail 已兼容 v_news_content）
 */
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperTone } from '../common/WallpaperTone';
import { DateUtil } from '../common/DateUtil';
import { Anim } from '../common/Anim';
import { Immersive } from './common/Immersive';
import { BackButton } from './common/BackButton';
import { WallpaperFill } from './common/WallpaperFill';
import { MaterialCard } from './common/MaterialCard';
import { EmptyTip, LoadingTip } from './common/UiKit';
import { NoticeFeed } from '../api/NoticeFeed';
import { NoticeApi } from '../api/NoticeApi';
import { JwApi } from '../api/JwApi';
import { DataStore } from '../common/DataStore';
import { NetState } from '../common/NetState';
import { OfflineBar } from './common/OfflineBar';
import { NoticeCardItem } from '../model/NoticeModels';
import { LogStore } from '../common/LogStore';
import { T } from '../common/I18n';
import { DeviceForm } from '../common/DeviceForm';
import { Interact } from './common/Interact';
import { ImmersiveShift } from './common/ImmersiveShift';
import { NavImmersive } from '../common/NavImmersive';

/** 每屏条数 */
const PAGE_WANT: number = 15;
/**
 * 通知中心首屏缓存键（定义在 DataStore：登出/清缓存要能一起清掉，见 JwApi.clearServerCache）。
 *
 * `NoticeFeed` 只做四源归并、**完全内存态**（没有一处 DataStore），所以改前这一页是
 * 全应用唯一"断网就等于全新安装"的页面：进页面 → 四路请求全部瞬时失败 → 一个空列表 +
 * 一条原始异常文案。离线可读的实现就是把它自己的首屏落盘（它本来就是归并结果，不需要分源缓存）。
 */
const KEY_CENTER_CACHE: string = DataStore.KEY_NOTICE_CENTER;
/** 来源筛选：全部 / 教务 / 学校 / 学工 / 科研 */
const FILTER_ALL: string = 'all';

/** 渲染行（分组标题 + 数据行统一成一种，ForEach 才好写） */
class NoticeRow {
  /** 'head' | 'item' */
  kind: string = 'item';
  /** 分组标题文本（kind='head' 时有效） */
  label: string = '';
  item: NoticeCardItem | null = null;
}

@Component
export struct NoticeCenterPage {
  /** 窗口档位：超宽窗口（电脑/智慧屏）下内容列收窄居中 */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('subtitleColor') subtitleColor: string = '';

  @State loading: boolean = true;
  @State refreshing: boolean = false;
  /** 网络状态：无网时列表顶部挂离线条，并跳过必然失败的请求 */
  @StorageProp('netOnline') @Watch('onNetBack') netOnline: boolean = true;
  @State loadingMore: boolean = false;
  @State hasMore: boolean = true;
  @State errorMsg: string = '';
  /** 已加载的全部条目（未过滤） */
  @State items: NoticeCardItem[] = [];
  /** 渲染行（过滤 + 分组后的结果） */
  @State rows: NoticeRow[] = [];
  /** 当前来源筛选 */
  @State filter: string = FILTER_ALL;

  private feed: NoticeFeed = new NoticeFeed();
  /** 各来源失败标记（底部队灰字提示，不阻塞其它源） */
  private failedSources: string[] = [];

  aboutToAppear(): void {
    // 缓存先上屏：这一屏就是离线时用户能看到的全部内容
    this.loadCachedFirst();
    this.loadFirst();
  }

  /** 首屏缓存回填（无缓存 / 解析失败时什么都不做，交给 loadFirst 的正常流程） */
  private loadCachedFirst(): void {
    const raw: string = DataStore.loadJSON(KEY_CENTER_CACHE);
    if (raw.length === 0) {
      return;
    }
    try {
      const list: NoticeCardItem[] = JSON.parse(raw) as NoticeCardItem[];
      if (list.length === 0) {
        return;
      }
      this.items = list;
      this.rebuild();
      // 有东西可显示 ⇒ 不挂骨架屏（loading 的语义只能是"没有任何东西可显示"）
      this.loading = false;
    } catch (e) {
      LogStore.log('通知', '中心列表', '缓存解析失败', LogStore.errorOf(e as Object));
    }
  }

  /** 网络恢复：重跑首屏（有缓存时不会闪空白，见 loadFirst 的 items 保留逻辑） */
  private onNetBack(): void {
    if (!this.netOnline) {
      return;
    }
    this.loadFirst();
  }

  /** 空态文案：离线时不要把那句原始异常（「网络不可达（2300006）」）当面抛给用户 */
  private emptyText(): string {
    if (!this.netOnline && !JwApi.USE_MOCK) {
      return NetState.emptyText(T('暂无通知公告'), [KEY_CENTER_CACHE]);
    }
    return this.errorMsg.length > 0 ? this.errorMsg : T('暂无通知公告');
  }

  private async loadFirst(): Promise<void> {
    this.feed = new NoticeFeed();
    this.failedSources = [];
    // ★ 只有"确实没有东西可显示"时才清空列表。改前无条件 items=[]，于是
    //   「拉过一次 → 再来拉」会先把已上屏的列表（含缓存回填的那份）清掉再等网络，
    //   断网时就是"列表闪一下消失，最后变成空态"。
    if (this.items.length === 0) {
      this.rows = [];
    }
    this.hasMore = true;
    // 离线短路：四源请求必然全部失败（每路都被 HttpClient 的 hasNetwork 拦住），
    // 结果只是把一屏缓存换成一句错误文案。刷新（下拉）也不放行 —— 无网时它只会更糟。
    if (!NetState.online() && !JwApi.USE_MOCK) {
      this.loading = false;
      this.refreshing = false;
      this.hasMore = false;
      LogStore.log('通知', '中心列表', '离线', '无网络，仅展示本机缓存');
      return;
    }
    try {
      const first: NoticeCardItem[] = await this.feed.next(PAGE_WANT);
      this.items = first;
      this.hasMore = first.length >= PAGE_WANT && !this.feed.isExhausted();
      this.rebuild();
      // 落盘首屏（空列表不落盘：一次抖动不能把离线可读的那一屏清成空）
      if (first.length > 0) {
        DataStore.cacheJSON(KEY_CENTER_CACHE, JSON.stringify(first));
      }
    } catch (e) {
      this.errorMsg = (e as Error).message ?? T('通知加载失败');
      LogStore.log('通知', '中心列表', '失败', LogStore.errorOf(e as Object));
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  private async loadMore(): Promise<void> {
    if (this.loadingMore || !this.hasMore) {
      return;
    }
    this.loadingMore = true;
    try {
      const more: NoticeCardItem[] = await this.feed.next(PAGE_WANT);
      if (more.length === 0) {
        this.hasMore = false;
      } else {
        this.items = this.items.concat(more);
        this.hasMore = !this.feed.isExhausted();
        this.rebuild();
      }
    } catch (e) {
      this.hasMore = false;
      LogStore.log('通知', '中心列表', '加载更多失败', LogStore.errorOf(e as Object));
    } finally {
      this.loadingMore = false;
    }
  }

  private onRefresh(): void {
    this.refreshing = true;
    this.loading = false;
    this.loadFirst();
  }

  private setFilter(key: string): void {
    if (this.filter === key) {
      return;
    }
    this.getUIContext().animateTo(Anim.BASE, () => {
      this.filter = key;
    });
    this.rebuild();
  }

  /** 时间桶：0=今天 1=昨天 2=本周 3=更早 */
  private bucketOf(date: string): number {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) {
      return 3;
    }
    const d: number = DateUtil.diffDays(new Date(), DateUtil.parse(date));
    if (d === 0) {
      return 0;
    }
    if (d === 1) {
      return 1;
    }
    if (d > 1 && d < 8) {
      return 2;
    }
    return 3;
  }

  private bucketLabel(b: number): string {
    if (b === 0) {
      return T('今天');
    }
    if (b === 1) {
      return T('昨天');
    }
    if (b === 2) {
      return T('本周');
    }
    return T('更早');
  }

  /** 过滤 + 分组 → 行数组 */
  private rebuild(): void {
    const out: NoticeRow[] = [];
    let lastBucket: number = -1;
    for (let i: number = 0; i < this.items.length; i++) {
      const it: NoticeCardItem = this.items[i];
      if (this.filter !== FILTER_ALL && it.sourceKey !== this.filter) {
        continue;
      }
      const b: number = this.bucketOf(it.date);
      if (b !== lastBucket) {
        lastBucket = b;
        const head: NoticeRow = new NoticeRow();
        head.kind = 'head';
        head.label = this.bucketLabel(b);
        out.push(head);
      }
      const row: NoticeRow = new NoticeRow();
      row.kind = 'item';
      row.item = it;
      out.push(row);
    }
    this.rows = out;
  }

  private countOf(key: string): number {
    if (key === FILTER_ALL) {
      return this.items.length;
    }
    let n: number = 0;
    for (let i: number = 0; i < this.items.length; i++) {
      if (this.items[i].sourceKey === key) {
        n = n + 1;
      }
    }
    return n;
  }

  /**
   * 彩色实底徽标上的字色。
   *
   * 浅色模式的 accent 都是中等明度（#3B72E6 / #1A7C50 / #7F58CE / #C43A2C），压白字 4.9~6.3:1；
   * 深色模式换成了亮色（#63BEF0 / #57C68E / #B092EE / #F08484），压白字只剩 1.9~2.4:1 ——
   * 所以按模式切字色，不能一律 Color.White。
   */
  private onAccent(): string {
    return this.isDarkMode ? '#0D1218' : '#FFFFFF';
  }

  private badgeColor(key: string): ResourceColor {
    if (key === 'jw') {
      return Theme.colorOf(this.themeColor);
    }
    if (key === 'njmu') {
      return $r('app.color.accent_blue');
    }
    if (key === 'pgy') {
      return $r('app.color.state_success');
    }
    return $r('app.color.accent_purple');
  }

  private openItem(it: NoticeCardItem): void {
    if (it.sourceKey === 'jw' && it.xwbh.length > 0) {
      // 点开即视为已读：① 内存标记（让返回列表时红点立刻消失）
      // ② 持久化到 NoticeApi 的已读集合（列表缓存只有 10 分钟 TTL，服务端 sfyd
      //    要等详情**真发请求**才会置 1，详情走缓存时就不会 —— 不落集合的话
      //    10 分钟后列表重拉，红点又回来了）
      // ③ rebuild() 重建行：列表 key 含未读数，改完 key 变化才会重画这一行
      it.isUnread = false;
      NoticeApi.markReadLocal(it.xwbh);      this.rebuild();
      AppState.currentJwNotice = it;
      AppState.stack.pushPath({ name: Const.ROUTE_JW_NOTICE_DETAIL });
      return;
    }
    // 浏览模式的演示条目（mock://）：其它三个来源没有原生详情页，
    // 复用新闻详情页展示演示正文，避免「点了没反应」。
    if (it.url.indexOf('mock://') === 0) {
      AppState.currentNewsUrl = it.url;
      AppState.stack.pushPath({ name: Const.ROUTE_NEWS_DETAIL });
      return;
    }
    if (it.url.length === 0) {
      return;
    }
    AppState.currentNewsUrl = it.url;
    AppState.stack.pushPath({ name: Const.ROUTE_NEWS_DETAIL });
  }

  private weight(bold: boolean): FontWeight {
    return this.fwMode === 'follow'
      ? (bold ? FontWeight.Bold : FontWeight.Medium)
      : AppearanceStore.fontWeight(bold ? FontWeight.Bold : FontWeight.Medium);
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
          Text(T('通知公告'))
            .fontSize(20)
            .fontWeight(this.weight(true))
            .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .height(28)
            .lineHeight(28)
            // 固定 28 高（与顶栏基线对齐）：不限行时多语言长标题会垂直被裁
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(T('教务 · 学校 · 学工 · 科研'))
            .fontSize(11)
            .fontColor(this.subtitleColor.length > 0 ? this.subtitleColor
              : WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .height(15)
            .margin({ top: 2 })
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

  @Builder
  chip(key: string, label: string) {
    Row() {
      Text(label)
        .fontSize(12)
        .fontColor(this.filter === key ? Color.White : $r('app.color.text_secondary'))
      if (this.countOf(key) > 0) {
        Text(`${this.countOf(key)}`)
          .fontSize(10)
          .fontColor(this.filter === key ? 'rgba(255,255,255,0.8)'
            : GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .margin({ left: 4 })
      }
    }
    .padding({ left: 12, right: 12, top: 5, bottom: 5 })
    .backgroundColor(this.filter === key ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'))
    .borderRadius(14)
    .margin({ right: 8 })
    .onClick(() => {
      this.setFilter(key);
    })
    // 智慧屏：筛选用胶囊可获焦。否则遥控器只能滚动列表、切不了来源，
    // 想看「只有教务」就得一路滚到底再回顶（本页没有任何其他切换入口）。
    .focusable(true)
    .focusOnTouch(false)
    .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
  }

  @Builder
  filterBar() {
    Scroll() {
      Row() {
        this.chip(FILTER_ALL, T('全部'))
        this.chip('jw', T('教务'))
        this.chip('njmu', T('学校'))
        this.chip('pgy', T('学工'))
        this.chip('kjc', T('科研'))
      }
      .padding({ left: 16, right: 16 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(44)
    .align(Alignment.Start)
    // 与列表同一个上限：否则宽窗口下胶囊贴屏幕最左，列表却已居中
    .constraintSize({ maxWidth: this.contentCap() })
  }

  @Builder
  itemCard(it: NoticeCardItem) {
    MaterialCard({
      cardRadius: 14,
      cardPadding: 12,
      cardBg: GlassMaterial.cardBg($r('app.color.bg_card'), this.isDarkMode),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardMargin: { bottom: 8 },
      // 智慧屏：通知卡可获焦，遥控器「确定」直接进详情
      cardFocusable: true,
      cardOnClick: () => {
        this.openItem(it);
      }
    }) {
      Column() {
        Row() {
          // 来源徽标：原来是「浅灰胶囊 + 9vp 细字」，实测字对底只有 3.8:1，整排看着发灰。
          // 改成**实底 + 10vp 中等字重**：白字压深色底（浅色模式）或深字压亮色底（深色模式），
          // 字色随明度切换而不是写死 Color.White —— 深色模式下 accent 是亮色，白字反而糊。
          Text(it.badge)
            .fontSize(10)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.onAccent())
            .backgroundColor(this.badgeColor(it.sourceKey))
            .borderRadius(4)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          if (it.isTop) {
            Text(T('置顶'))
              .fontSize(10)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.onAccent())
              .backgroundColor($r('app.color.state_danger'))
              .borderRadius(4)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .margin({ left: 4 })
          }
          if (it.hasFile) {
            Text(T('附件'))
              .fontSize(10)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: 6 })
          }
          Blank()
          if (it.isUnread) {
            Circle()
              .width(8)
              .height(8)
              .fill(Theme.colorOf(this.themeColor))
              .margin({ right: 6 })
          }
          Text(it.date.length >= 10 ? it.date.substring(5) : it.date)
            .fontSize(10)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        // 标题不设行数上限：公众号/新闻标题长短差异很大，2 行会把长标题裁成半句，
        // 而消息中心是"扫标题决定点不点"的页面，裁掉的恰好是区分度最高的后半句。
        Text(it.title)
          .fontSize(14)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Normal : this.weight(false))
          .fontColor($r('app.color.text_primary'))
          .width('100%')
          .margin({ top: 6 })

        if (this.subText(it).length > 0) {
          Text(this.subText(it))
            .fontSize(11)
            // 摘要与日期都是"要读的信息"，不是脚注：text_tertiary 对白卡只有 3.4:1，
            // 一屏十几条摞起来就是用户说的「整体发灰偏暗」。统一提到 text_secondary（5.4:1）。
            .fontColor($r('app.color.text_secondary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 4 })
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  private subText(it: NoticeCardItem): string {
    if (it.summary.length > 0) {
      return it.summary;
    }
    if (it.extra.length > 0) {
      return `${T('发布人')} ${it.extra}`;
    }
    return '';
  }

  @Builder
  headRow(label: string) {
    Text(label)
      .fontSize(11)
      .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
      .width('100%')
      .padding({ top: 8, bottom: 6 })
  }

  @Builder
  footRow() {
    Row() {
      if (this.loadingMore) {
        LoadingProgress().width(16).height(16).color(Theme.colorOf(this.themeColor))
        Text(T('正在加载…'))
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .margin({ left: 6 })
      } else if (this.hasMore) {
        Text(T('上拉加载更多'))
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
      } else if (this.items.length > 0) {
        Text(T('— 已全部加载 —'))
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
      }
    }
    .width('100%')
    .height(44)
    .justifyContent(FlexAlign.Center)
  }

  /**
   * 超宽窗口的内容最大宽度；返回 '100%' 表示不限制。
   * 必须真读一次 this.uiSizeClass —— DeviceForm 的静态值不在响应式依赖图里，
   * 不读订阅值的话，拖动窗口改变档位后本页不会重算（ScheduleView.gridWidth 是同一写法）。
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
          ImmersiveShift({ shiftH: this.getUIContext().px2vp(this.topInsetPx) + 60 }) {
            this.header()
          }
          if (this.loading) {
            Column() {
              LoadingTip({ text: T('正在汇总通知…') })
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else if (this.items.length === 0) {
            Column() {
              EmptyTip({
                ico: $r('app.media.doc_text_badge_magnifyingglass'),
                text: this.emptyText()
              })
              Text(T('重试'))
                .fontSize(13)
                .fontColor(Theme.colorOf(this.themeColor))
                .padding({ top: 10 })
                .onClick(() => {
                  this.loading = true;
                  this.loadFirst();
                })
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else {
            this.filterBar()
            Refresh({ refreshing: $$this.refreshing }) {
              List({ space: 0 }) {
                // 离线提示（有缓存可读时挂在列表首项，跟着内容一起滚，不占常驻高度）
                if (!this.netOnline && !JwApi.USE_MOCK) {
                  ListItem() {
                    OfflineBar({
                      detail: NetState.cacheAgeDetail([KEY_CENTER_CACHE], T('通知公告')),
                      action: '',
                      marginBottom: 8
                    })
                  }
                }
                ForEach(this.rows, (row: NoticeRow, idx: number) => {
                  ListItem() {
                    if (row.kind === 'head') {
                      this.headRow(row.label)
                    } else if (row.item !== null) {
                      this.itemCard(row.item as NoticeCardItem)
                    }
                  }
                }, (row: NoticeRow, idx: number) => row.kind === 'head'
                  ? `h_${row.label}_${idx}`
                  // key 必须含未读态：itemCard 的 item 是**值参数**，不登记响应式依赖，
                  // 而 ForEach 对已存在的 key 复用节点、不重跑生成器 ⇒ 只写 id 的话
                  // 点进详情再返回，右上角那个红点还挂在原地（改完未读态 key 变化才会重画）。
                  : `i_${row.item !== null ? (row.item as NoticeCardItem).id : idx}` +
                    `_${row.item !== null && (row.item as NoticeCardItem).isUnread ? 1 : 0}`)

                ListItem() {
                  this.footRow()
                }
              }
              .width('100%')
              .layoutWeight(1)
              .padding({ left: 16, right: 16 })
              .scrollBar(BarState.Off)
              .edgeEffect(EdgeEffect.Spring)
              // 沉浸：`onDidScroll` 第一参是**本帧位移量**（不是绝对位置），走增量通道
              .onDidScroll((dy: number, _st: ScrollState) => {
                NavImmersive.onScrollStep(dy);
              })
              .onScrollStop(() => { NavImmersive.onScrollStop(); })
              .onReachStart(() => { NavImmersive.revealFromEdge(); })
              .onReachEnd(() => {
                this.loadMore();
              })
            }
            .layoutWeight(1)
            .pullToRefresh(true)
            .onRefreshing(() => {
              this.onRefresh();
            })
            // 超宽窗口：列表收窄居中。链上原来没有 width，百分比限宽需要确定基准，必须补。
            .width('100%')
            .constraintSize({ maxWidth: this.contentCap() })
          }
          Column().height(this.getUIContext().px2vp(this.bottomInsetPx))
        }
        .width('100%')
        .height('100%')
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
  }
}
