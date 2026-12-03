/**
 * 消息：原"课程通知"，汇总显示教务通知（不做分类）
 *
 * 卡片外观接入（沉浸光感）：
 * - 本页唯一的一张卡片（noticeCard，消息列表项）改由 MaterialCard 承载材质层：
 *   材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时卡片的底色/磨砂/亮边/阴影自动让出，
 *   关闭光感时回落到原先的纯色/毛玻璃卡片外观。
 * - 原写法为「Column + backgroundColor/backgroundBlurStyle/border/shadow/systemMaterial/borderRadius/padding/margin/onClick」
 *   的整块卡片，现改为 MaterialCard 外壳，内边距走 cardPadding、圆角走 cardRadius、下间距走 cardMargin、整卡点击走 cardOnClick。
 * - NoticeDetailPage（消息详情）只有文字与 Divider，无卡片/按钮/弹窗，本次不涉及。
 *
 * 标题策略（2.10.31 后补丁）：
 *   教务消息的 `xxbt` 有两种形态 —— 一句短标题，或者**整条消息正文**（`xxbt` 与 `xxnr` 同源）。
 *   后者在列表里被 maxLines 裁成半句话、在详情页顶部又和正文重复一遍。
 *   现在统一走 `briefTitle()`：取首行 → 取首句 → 超长截断，
 *   列表只显示一行简化标题，**完整内容一律进详情正文**（`splitTitleBody()` 保证不重复、不丢字）。
 */
import { JwApi } from '../api/JwApi';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { Theme } from '../common/ThemeUtil';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperTone } from '../common/WallpaperTone';
import { Immersive } from './common/Immersive';
import { NoticeItem } from '../model/Models';
import { EMPTY_NOTICE } from '../model/Empty';
import { BarTitle, EmptyTip, LoadingTip, TagChip } from './common/UiKit';
import { OfflineBar } from './common/OfflineBar';
import { DataStore } from '../common/DataStore';
import { NetState } from '../common/NetState';
import { BackButton } from './common/BackButton';
import { WallpaperFill } from './common/WallpaperFill';
import { MaterialCard } from './common/MaterialCard';
import { MaterialCardLayer } from './common/MaterialCarrier';
import { ImmersiveShift } from './common/ImmersiveShift';
import { materialAvailable } from '../common/SystemMaterial';
import { AppearanceStore } from '../common/AppearanceStore';
import { T } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';
import { SiteHTML } from '../api/SiteHTML';
import { TitleBody, briefTitle, looksLikeClauseHead, splitParagraphs, splitTitleBody } from '../common/NoticeText';

@Component
export struct NoticePage {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  /** 灰字广播订阅：颜色表达式需传 this.grayTick 才登记响应式依赖（否则改色不实时刷新） */
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  @StorageProp('subtitleColor') subtitleColor: string = '';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 响应式依赖：玻璃/灰字设置变化时触发本页重渲染（取值经 GlassMaterial 静态方法读取） */
  @StorageProp('glassStrength') glassStrength: number = 70;
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  @State notices: NoticeItem[] = [];
  @State loading: boolean = true;
  /** 网络状态：无网时列表顶部挂离线条，恢复网络时自动重拉 */
  @StorageProp('netOnline') @Watch('onNetBack') netOnline: boolean = true;

  /** 页面出现：加载通知公告 */
  aboutToAppear(): void {
    // 灰字高级调整：本页成为活动页（每页单独灰字色生效）
    GlassMaterial.setPageActive('notice');
    this.load();
  }

  /** 页面消失：恢复活动页上下文为当前 Tab 页（避免回落后 Tab 的单独灰字色失效） */
  aboutToDisappear(): void {
    GlassMaterial.restoreTabPage();
  }

  private async load(): Promise<void> {
    // 先用缓存秒开
    const cached: NoticeItem[] = JwApi.loadCachedNotices();
    if (cached.length > 0) {
      this.notices = cached;
      this.loading = false;
    }
    try {
      // force = true：本页是用户主动「看消息」的入口，且页内没有下拉刷新，
      // 被 10 分钟 TTL 短路就成了「刚发的通知要等十分钟才出现」。
      // ★ 只在非空时覆盖：教务偶发返回空 items 时，getNotices 会回退缓存或返回 []，
      //   无条件赋值会把已经上屏的消息整屏清掉（用户以为"消息被删了"）。
      const fresh: NoticeItem[] = await JwApi.getNotices(true);
      if (fresh.length > 0) {
        this.notices = fresh;
      }
    } catch (e) {
      // 网络异常时保持缓存
    }
    this.loading = false;
  }

  /** 网络恢复：重跑 load()（先读缓存再拉，失败也不会把已上屏的消息清掉） */
  private onNetBack(): void {
    if (!this.netOnline) {
      return;
    }
    this.load();
  }

  /** 未读通知数量 */
  private unreadCount(): number {
    let n: number = 0;
    for (const item of this.notices) {
      if (!item.read) {
        n++;
      }
    }
    return n;
  }

  /** 打开通知详情弹层 */
  private openDetail(item: NoticeItem): void {
    item.read = true;
    this.notices = this.notices.slice(0);
    AppState.currentNotice = item;
    AppState.stack.pushPath({ name: Const.ROUTE_NOTICE_DETAIL });
  }

  /**
   * 列表标题：简化成一句，最多一行。
   *
   * 教务消息的标题常常就是整段正文（`xxbt` == `xxnr`），原来 maxLines(2) 相当于
   * 在列表里提前泄露半条消息，一屏六条摞起来全是断句。现在只留首句，
   * 后面的内容点进详情读 —— 列表回到"能扫"的信息密度。
   */
  private listTitle(it: NoticeItem): string {
    const raw: string = it.title.length > 0 ? it.title : it.summary;
    const s: string = briefTitle(raw);
    return s.length > 0 ? s : T('通知');
  }

  @Builder
  noticeCard(item: NoticeItem) {
    // 材质层位于卡片内部底层、与卡片同尺寸同圆角；原 16vp 内边距→cardPadding、16vp 圆角→cardRadius、
    // 12vp 下间距→cardMargin、整卡点击→cardOnClick（尾随闭包初始化的自定义组件之后不能再链式加属性）。
    MaterialCard({
      cardRadius: 16,
      cardPadding: 16,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { bottom: 12 },
      cardOnClick: () => {
        this.openDetail(item);
      }
    }) {
    Column() {
      Row() {
        if (item.isTop) {
          TagChip({ text: '置顶', color: $r('app.color.state_danger'), bg: $r('app.color.bg_chip') })
            .margin({ right: 6 })
        }
        Text(item.source)
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .layoutWeight(1)
        if (!item.read) {
          Circle()
            .width(7)
            .height(7)
            .fill($r('app.color.state_danger'))
        }
      }
      .width('100%')

      Text(this.listTitle(item))
        .fontSize(15)
        .fontWeight(this.fwMode === 'follow' ? (item.read ? FontWeight.Normal : FontWeight.Medium) : AppearanceStore.fontWeight(item.read ? FontWeight.Normal : FontWeight.Medium))
        .fontColor($r('app.color.text_primary'))
        // 单行：标题已经过 briefTitle 简化，换行会把卡片撑回"半条正文"的高度
        // → 2.10.45 放宽到 3 行：briefTitle 不再硬截字，长标题（整段正文型消息）
        //   在列表里也能读到完整的第一句，而不是「……标…」这种半句话
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 10 })

      Row() {
        Blank()
        Text(item.date)
          .fontSize(11)
          .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('100%')
    }
  }

  build() {
    NavDestination() {
      // 二级页壁纸底层（无壁纸回 bg_page，不透下层）
      Stack({ alignContent: Alignment.TopStart }) {
        WallpaperFill()
      Column() {
        // 顶栏（两层）：内容(底)/主题渐变(顶)；模糊层已取消
        ImmersiveShift({ shiftH: this.getUIContext().px2vp(this.topInsetPx) + 60, shiftZ: 2 }) {
          Stack({ alignContent: Alignment.TopStart }) {
            Column()
              .width('100%')
              .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
              .linearGradient({
                angle: 180,
                colors: Theme.barGradient(this.themeColor, this.barStyle)
              })
              .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
          Row() {
            BackButton({ onBack: () => { AppState.stack.pop(); } })

            Column() {
              // 统一标题组件。标题与副标题都必须走 T()：这是二级页最顶上两行字，
              // 硬编码时切成 English 后整屏只有它俩还是中文。
              BarTitle({
                title: T('消息'),
                subtitle: T('教务通知汇总 · 共 {0} 条 · {1} 条未读', this.notices.length, this.unreadCount())
              })
            }
            .alignItems(HorizontalAlign.Start)
            .margin({ left: 6 })
            .layoutWeight(1)

            Blank()
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
          .padding({ left: 16, right: 16, bottom: 12, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
          }
          .width('100%')
          // 顶栏悬浮：正文可滚入其渐变下层透出
          .position({ x: 0, y: 0 })
          .zIndex(2)
        }

        if (this.loading) {
          LoadingTip()
        } else if (this.notices.length === 0) {
          Scroll() {
            Column() {
              EmptyTip({
                ico: $r('app.media.doc_text_badge_magnifyingglass'),
                text: NetState.emptyText(T('暂无消息'), [DataStore.KEY_NOTICES])
              })
              Text(T('消息来源: 教务系统消息中心（下拉可重新加载）'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                .margin({ top: 16, bottom: 24 })
            }
            .width('100%')
            .padding({ top: this.getUIContext().px2vp(this.topInsetPx) + 68, left: 16, right: 16 })
          }
        } else {
          Scroll() {
            Column() {
              // 离线提示：消息中心全部来自磁盘缓存，不标年龄会把昨天的通知当成刚发的
              if (!this.netOnline && !JwApi.USE_MOCK) {
                OfflineBar({
                  detail: NetState.cacheAgeDetail([DataStore.KEY_NOTICES], T('消息')),
                  onAction: () => {
                    this.load();
                  }
                })
              }
              ForEach(this.notices, (item: NoticeItem) => {
                this.noticeCard(item)
              }, (item: NoticeItem) => `${item.id}-${item.read}`)
              Column()
                .height(this.getUIContext().px2vp(this.bottomInsetPx) + 16)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: this.getUIContext().px2vp(this.topInsetPx) + 68 })
          }
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .layoutWeight(1)
          .align(Alignment.Top)
        }
      }
      .width('100%')
      .height('100%')
      // 全局壁纸：二级页根背景透明，透出主框架底层壁纸（无壁纸时由 MainView 底层纯色兜底）
      .backgroundColor(Color.Transparent)
      }
      .width('100%')
      .height('100%')
    }
    .backgroundColor($r('app.color.bg_page'))
    .hideTitleBar(true)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
  }
}

/** 消息详情 */
@Component
export struct NoticeDetailPage {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  /** 灰字广播订阅：颜色表达式需传 this.grayTick 才登记响应式依赖（否则改色不实时刷新） */
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  @StorageProp('subtitleColor') subtitleColor: string = '';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @State notice: NoticeItem = AppState.currentNotice !== null ? AppState.currentNotice : EMPTY_NOTICE;
  /**
   * 简化后的标题（最多 32 字 / 一句）。完整内容不在这里，在下面的 `paras` 里。
   *
   * 为什么不在 build 里现算：`xxnr` 常常是富文本，转纯文本要跑正则；
   * 每帧重算会让长消息滚动掉帧。只在进入页面时算一次。
   */
  @State head: string = '';
  /** 正文段落（已去 HTML、已切段、已剔除与标题重复的前缀） */
  @State paras: string[] = [];
  // 内容背景玻璃大卡片（用户要求，同南医新闻页）：实测根 Stack 宽高 + 每帧同步滚动偏移（渲染级 translate 平移）
  @State bgCardW: number = 0;
  @State bgCardH: number = 0;
  @State bgCardOffset: number = 0;
  private bodyScroller: Scroller = new Scroller();

  aboutToAppear(): void {
    // 每次进入都重取一次：`@State` 的初始化器只在组件构造时求值，
    // 若框架复用了同路由的 NavDestination 实例，字段会停在上一条消息上。
    const cur: NoticeItem | null = AppState.currentNotice;
    if (cur !== null) {
      this.notice = cur;
    }
    const tb: TitleBody = this.titleBodyOf(this.notice);
    this.head = tb.head.length > 0 ? tb.head : '--';
    this.paras = this.paragraphsOf(tb.rest);
  }

  /**
   * 全文归一：去 HTML 标签 → 统一换行 → 去首尾空白。
   *
   * 教务消息有三种形态，都得兜住，否则详情页就是空白：
   *   ① 纯文本短消息 —— 常常与标题一字不差（`xxbt` 就是整条消息）；
   *   ② 整段 HTML（带 `<p>` / `<br>` / `&nbsp;`）—— 直接塞进 Text 会把标签当正文露出来；
   *   ③ 「标题 + 换行 + 正文」拼在一起 —— 标题下面再出现一遍标题（由 splitTitleBody 处理）。
   */
  private normalizeText(it: NoticeItem): string {
    let s: string = it.content.length > 0 ? it.content : (it.summary.length > 0 ? it.summary : it.title);
    // 教务的 xxnr 有时是完整 HTML 文档（走 looksHtml 就能认出），有时只是"片段"——
    // 只有 <p>/<br> 没有 doctype/html 头，looksHtml 判不出来。所以再补一条
    // 「带闭合标签就当 HTML」的兜底，否则正文里会原样露出 <p> 与 &nbsp;。
    if (SiteHTML.looksHtml(s) || s.indexOf('</') >= 0) {
      s = SiteHTML.richToText(s);
    }
    s = s.replace(/\r\n/g, '\n').trim();
    // 极少数情况 content 只剩一句、而 title 才是完整正文：取更长的那个，别把内容弄丢
    const t: string = it.title.trim();
    return t.length > s.length ? t : s;
  }

  /**
   * 全文归一（去 HTML 标签、统一换行）后交给 `NoticeText.splitTitleBody()` 拆标题与正文。
   *
   * 拆标题的规则（跳称呼语、取首句、精确算正文起点）全在 common/NoticeText.ets ——
   * 首页消息卡、消息列表、消息详情三处共用同一份实现，
   * 避免同一条消息在三个地方标题长短不一样。
   */
  private titleBodyOf(it: NoticeItem): TitleBody {
    return splitTitleBody(this.normalizeText(it));
  }

  /**
   * 正文切段：规则（空行分段、单换行按句读/条款头判断、硬折行拼回）
   * 全在 `NoticeText.splitParagraphs()` —— 详情页只负责排版。
   */
  private paragraphsOf(body: string): string[] {
    return splitParagraphs(body);
  }

  /** 大卡片跟随：绝对偏移钳 0..顶栏让位（上滑覆盖完屏幕即停），仅偏移变化时触发渲染 */
  private syncBgCardOffset(): void {
    const raw: number = this.bodyScroller.currentOffset().yOffset;
    const max: number = this.getUIContext().px2vp(this.topInsetPx) + 56;
    const v: number = Math.min(Math.max(raw, 0), max);
    if (this.bgCardOffset !== v) {
      this.bgCardOffset = v;
    }
  }

  /**
   * 正文一处。条款小标题（一、/ 1. / （1）/ 第三章）加主题色竖条 + 中等字重，
   * 普通段落走 15/28 正文字号。分级只靠这两档，不引入更多字号 ——
   * 通知类文本一旦有四五种字号，反而看不出层次。
   *
   * ⚠ 参数只传"这一块是什么内容"（line / idx），不传任何交互态：
   *   `@Builder` 的值参数不登记响应式依赖，传状态会永久停在首次渲染的快照上。
   */
  @Builder
  paraBlock(line: string, idx: number) {
    if (looksLikeClauseHead(line)) {
      Row() {
        Column()
          .width(3)
          .height(15)
          .borderRadius(2)
          .backgroundColor(Theme.colorOf(this.themeColor))
          .margin({ right: 8, top: 6 })
        Text(line)
          .fontSize(15)
          .lineHeight(26)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .margin({ top: idx === 0 ? 0 : 14 })
    } else {
      Text(line)
        .fontSize(15)
        .lineHeight(28)
        // 中文小字加一点字距：长段落（招生简章、选课说明）密排时不容易串行
        .letterSpacing(0.2)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .margin({ top: idx === 0 ? 0 : 12 })
    }
  }

  build() {
    NavDestination() {
      // 二级页壁纸底层（无壁纸回 bg_page，不透下层）
      Stack({ alignContent: Alignment.TopStart }) {
        WallpaperFill()
        // 内容背景玻璃大卡片（用户要求，同南医新闻页）：出血宽 + 材质常驻 + 跟随正文滚动平移；
        // hitTestBehavior(None) 纯背景不拦截滚动/点击；恒定高度（屏幕高+顶栏让位）滚动零重排。
        // 层级：壁纸0(默认) < 大卡片 zIndex1 < 内容 zIndex2
        Column() {
          // 顶部占位恒定：初始把材质区顶边让到顶栏下方
          Row()
            .width('100%')
            .height(this.getUIContext().px2vp(this.topInsetPx) + 56)
          Stack({ alignContent: Alignment.TopStart }) {
            if (materialAvailable()) {
              MaterialCardLayer({ layerRadius: 18, layerShadow: false, layerForce: true })
            }
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor(materialAvailable() ? Color.Transparent
                : GlassMaterial.cardBg($r('app.color.bg_card'), this.isDarkMode))
              // blur 常挂兜底：systemMaterial 优先级高于模糊（材质下发成功时覆盖此处毛玻璃），
              // 渲染异常时毛玻璃必然可见——消除「判定可用却画不出 → 全透明隐形」死角
              .backgroundBlurStyle(GlassMaterial.cardBlur())
              .border({ width: materialAvailable() ? 0 : GlassMaterial.cardBorderWidth(), color: GlassMaterial.borderColor() })
              .clip(true)
          }
          .width('100%')
          .layoutWeight(1)
        }
        .width(this.bgCardW > 0 ? this.bgCardW + 32 : '100%')
        .height(this.bgCardH > 0 ? this.bgCardH + this.getUIContext().px2vp(this.topInsetPx) + 56 : '100%')
        // y=-偏移为渲染级平移：offset=0 材质从顶栏下方开始，offset=顶栏让位 恰好全屏覆盖后钳住
        .translate({ x: -16, y: -this.bgCardOffset })
        .hitTestBehavior(HitTestMode.None)
        .zIndex(1)
      Column() {
        // 顶栏（两层）：内容(底)/主题渐变(顶)；模糊层已取消
        ImmersiveShift({ shiftH: this.getUIContext().px2vp(this.topInsetPx) + 60, shiftZ: 2 }) {
          Stack({ alignContent: Alignment.TopStart }) {
            Column()
              .width('100%')
              .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
              .linearGradient({
                angle: 180,
                colors: Theme.barGradient(this.themeColor, this.barStyle)
              })
              .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
          Row() {
            BackButton({ onBack: () => { AppState.stack.pop(); } })

            Column() {
              // 顶栏不放副标题：Row 高度固定为 topInset+60，内容区只剩 36vp，
              // 标题(28) + 副标题(15) 会顶出下边界被裁。日期放在正文头部第一行更稳。
              BarTitle({ title: T('消息详情') })
            }
            .alignItems(HorizontalAlign.Start)
            .margin({ left: 6 })
            .layoutWeight(1)

            Blank()
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
          .padding({ left: 16, right: 16, bottom: 12, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
          }
          .width('100%')
          // 顶栏悬浮：正文可滚入其渐变下层透出
          .position({ x: 0, y: 0 })
          .zIndex(2)
        }

        // ⚠ Scroll 构造第一参数是 Scroller 本体（位置参数），不像 List 用 { scroller } 对象字面量
        Scroll(this.bodyScroller) {
          Column() {
            if (this.notice.id.length > 0) {
              // 第一行：来源 + 日期。原来来源与日期挤在标题下面（12vp 灰字 + 「·」），
              // 长标题一折行就与正文贴成一块；提到标题上方单独成行，层级一眼可辨。
              // 来源用「主题色圆点 + 次要文字」而不是主题色胶囊：五个主题色里
              // 落日橙(#B45309) 压 bg_chip(#EAF1FA) 只有 4.44:1，10vp 小字不达标；
              // 圆点是图形（门槛 3.0），文字退回 text_secondary（5.1:1）两样都过。
              Row() {
                Column()
                  .width(6)
                  .height(6)
                  .borderRadius(3)
                  .backgroundColor(Theme.colorOf(this.themeColor))
                Text(this.notice.source.length > 0 ? this.notice.source : T('通知'))
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ left: 6 })
                  .layoutWeight(1)
                Text(this.notice.date)
                  .fontSize(11)
                  .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
                  .maxLines(1)
                  .margin({ left: 8 })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .margin({ bottom: 12 })

              // 标题：**不设行数上限**。教务消息里"标题即全文"的情况很常见，
              // 一旦给 maxLines(2) 就会把没有句读的长标题裁掉，而此刻正文是空的
              // ⇒ 用户看到的消息被腰斩（2.10.45 之前正是这样）。
              Text(this.head)
                .fontSize(21)
                .lineHeight(31)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                .fontColor($r('app.color.text_primary'))
                .width('100%')

              // 主题色短横线：标题与正文的视觉分界。
              // 不用通栏 Divider —— 它会把玻璃大卡片从中切断，标题反而像另一张卡的页眉。
              Column()
                .width(28)
                .height(3)
                .borderRadius(2)
                .backgroundColor(Theme.colorOf(this.themeColor))
                .margin({ top: 14, bottom: 16 })

              // 正文：已在 aboutToAppear 归一 + 切段（见 NoticeText 的 splitTitleBody / splitParagraphs）。
              if (this.paras.length > 0) {
                ForEach(this.paras, (line: string, idx: number) => {
                  this.paraBlock(line, idx)
                  // key 带下标与长度：刷新后内容变了必须重跑生成器，否则沿用旧节点
                }, (line: string, idx: number) => `p_${idx}_${line.length}`)
              } else if (this.head.length <= 60) {
                // 空态：这条消息本身就一句话（标题即全文），不该留一片白，也不该只给红字。
                // ⚠ 只在**标题确实短**时才提示「只有标题」：长标题被当成全文显示时
                //   （无句读的长消息），内容就在上面的标题里，再说"没有更多正文"是自相矛盾。
                Column() {
                  Image($r('app.media.doc_text_badge_magnifyingglass'))
                    .width(26)
                    .height(26)
                    .fillColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                  Text(T('这条消息只有标题，没有更多正文'))
                    .fontSize(12)
                    .lineHeight(20)
                    .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
                    .textAlign(TextAlign.Center)
                    .margin({ top: 10 })
                }
                .width('100%')
                .padding({ top: 20, bottom: 12 })
                .justifyContent(FlexAlign.Center)
              }

              // 落款：与顶部来源一行首尾呼应，读到底知道"这条消息从哪来"
              Text(T('内容来自教务系统消息中心'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                .textAlign(TextAlign.Center)
                .width('100%')
                .margin({ top: 28 })
            } else {
              EmptyTip({ text: '消息内容不存在' })
            }

            Column()
              .height(this.getUIContext().px2vp(this.bottomInsetPx) + 24)
          }
          .width('100%')
          .padding({ left: 18, right: 18, top: this.getUIContext().px2vp(this.topInsetPx) + 68 })
        }
        .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
        .layoutWeight(1)
        .align(Alignment.Top)
        // 大卡片滚动跟随：每帧同步绝对偏移（钳制与停驻逻辑见 syncBgCardOffset）
        .onDidScroll((offset: number, _state: ScrollState) => {
          this.syncBgCardOffset();
          // 沉浸：顶栏跟着消息列表滑走（key 唯一）
          NavImmersive.onScrollStep(offset);
        })
        .onScrollStop(() => { NavImmersive.onScrollStop(); })
        .onReachStart(() => { NavImmersive.revealFromEdge(); })
        // 全局壁纸：正文滚动层透明，透出主框架底层壁纸
        .backgroundColor(Color.Transparent)
      }
      .width('100%')
      .height('100%')
      // 全局壁纸：详情页根背景透明，透出主框架底层壁纸
      .backgroundColor(Color.Transparent)
      // 显式层级顶端：内容(文字)永远在背景大卡片(zIndex 1)之上
      .zIndex(2)
      }
      .width('100%')
      .height('100%')
      .onAreaChange((_o: Area, n: Area) => {
        // 实测根 Stack 宽/高：玻璃大卡片超屏宽 = 宽+32；高 = 卡片恒定高度基准（屏幕高+顶栏让位）
        this.bgCardW = n.width as number;
        this.bgCardH = n.height as number;
      })
    }
    .backgroundColor($r('app.color.bg_page'))
    .hideTitleBar(true)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
  }
}