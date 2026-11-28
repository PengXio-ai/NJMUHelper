/**
 * 搜索结果页（Navigation 二级页）——左上角"搜索结果"，支持翻页
 * 点击结果 → 跳转 NewsDetailPage 阅读
 */
import { image } from '@kit.ImageKit';
import { NewsApi, SearchItem } from '../api/NewsApi';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { Theme } from '../common/ThemeUtil';
import { WallpaperTone } from '../common/WallpaperTone';
import { Immersive } from './common/Immersive';
import { ImmersiveShift } from './common/ImmersiveShift';
import { NavImmersive } from '../common/NavImmersive';
import { BackButton } from './common/BackButton';
import { WallpaperFill } from './common/WallpaperFill';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { T } from '../common/I18n';
import { DeviceForm } from '../common/DeviceForm';

@Component
struct SearchRow {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @Prop item: SearchItem | null = null;
  /** 灰字广播订阅：颜色表达式需传 this.grayTick 才登记响应式依赖（否则改色不实时刷新） */
  @StorageProp('grayTick') grayTick: number = 0;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @Prop showThumb: boolean = true;
  @State thumb: image.PixelMap | null = null;
  onTap: () => void = () => {};

  aboutToAppear(): void {
    if (this.item !== null && this.item.thumb.length > 0) {
      NewsApi.fetchImage(this.item.thumb).then((pm: image.PixelMap) => {
        this.thumb = pm;
      }).catch(() => {
        this.thumb = null;
      });
    }
  }

  build() {
    Row() {
      if (this.item !== null) {
        if (this.showThumb) {
          if (this.thumb !== null) {
            Image(this.thumb).width(72).height(54).borderRadius(6)
              .objectFit(ImageFit.Cover).margin({ right: 12 })
          } else {
            Column().width(72).height(54).borderRadius(6)
              .backgroundColor($r('app.color.bg_chip')).justifyContent(FlexAlign.Center)
              .margin({ right: 12 })
          }
        }
        Column() {
          Text(this.item.title).fontSize(15).fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor($r('app.color.text_primary')).maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
          // 分类（过长截断，占剩余空间）+ 日期（完整显示，不超出屏幕）
          Row() {
            Text(this.item.category)
              .fontSize(11).fontColor($r('app.color.brand'))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(this.item.date)
              .fontSize(11).fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
              .margin({ left: 8 })
          }
          .width('100%').margin({ top: 6 })
          .alignItems(VerticalAlign.Center)
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%').padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .onClick(() => { this.onTap(); })
  }
}

@Component
export struct SearchResultPage {
  /** 窗口档位：超宽窗口下结果列表收窄居中 */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  /** 灰字广播订阅：颜色表达式需传 this.grayTick 才登记响应式依赖（否则改色不实时刷新） */
  @StorageProp('grayTick') grayTick: number = 0;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /** 响应式依赖：玻璃/灰字设置变化时触发本页重渲染（取值经 GlassMaterial 静态方法读取） */
  @StorageProp('glassStrength') glassStrength: number = 70;
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 壁纸亮度（顶栏文字自适应用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @State results: SearchItem[] = [];
  @State loading: boolean = true;
  @State loadingMore: boolean = false;
  @State hasMore: boolean = true;
  private page: number = 1;
  private keyword: string = '';

  aboutToAppear(): void {
    this.keyword = AppState.currentSearchKeyword;
    if (this.keyword.length === 0) {
      this.loading = false;
      return;
    }
    this.loadPage(1, true);
  }

  /** 加载第 page 页；isFirst=true 时替换列表，否则追加 */
  private async loadPage(page: number, isFirst: boolean): Promise<void> {
    if (isFirst) {
      this.loading = true;
    } else {
      this.loadingMore = true;
    }
    try {
      const list: SearchItem[] = await NewsApi.search(this.keyword, page);
      if (isFirst) {
        this.results = list;
      } else {
        const merged: SearchItem[] = this.results.concat(list);
        this.results = merged;
      }
      this.hasMore = list.length > 0;
      this.page = page;
    } catch (e) {
      this.hasMore = false;
    } finally {
      this.loading = false;
      this.loadingMore = false;
    }
  }

  private loadMore(): void {
    if (this.loadingMore || !this.hasMore) { return; }
    this.loadPage(this.page + 1, false);
  }

  /** 打开结果：本站跳详情页，外链用 WebView 打开 */
  private openDetail(item: SearchItem): void {
    if (NewsApi.isLocalUrl(item.url)) {
      AppState.currentNewsUrl = item.url;
      AppState.stack.pushPath({ name: Const.ROUTE_NEWS_DETAIL });
    } else if (item.url.indexOf('mock://') === 0) {
      // 浏览模式的演示结果：详情页内置演示正文，直接进原生详情（不联网）
      AppState.currentNewsUrl = item.url;
      AppState.stack.pushPath({ name: Const.ROUTE_NEWS_DETAIL });
    } else {
      AppState.webUrl = item.url;
      AppState.webTitle = T('外部链接');
      AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
    }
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
      // 二级页壁纸底层（无壁纸回 bg_page，不透下层）
      Stack({ alignContent: Alignment.TopStart }) {
        WallpaperFill()
      Column() {
        // 顶栏（两层）：内容(底)/主题渐变(顶)；模糊层已取消
        // 外包 ImmersiveShift：跟着滚动滑走（订阅下沉到壳组件，本页不订阅 navProgress）
        ImmersiveShift({ shiftH: this.getUIContext().px2vp(this.topInsetPx) + 60 }) {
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
          Text(T('搜索结果'))
            .fontSize(18).fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
            .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .margin({ left: 6 })
          if (this.keyword.length > 0) {
            Text(`"${this.keyword}"`)
              .fontSize(12)
              .fontColor(this.isDarkMode ? $r('app.color.text_tertiary') : '#CCFFFFFF')
              .margin({ left: 8 })
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
        }
        .width('100%').alignItems(VerticalAlign.Center)
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .padding({ left: 16, right: 16, bottom: 12, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
        }
        .width('100%')
        }

        if (this.loading) {
          Column() {
            LoadingProgress().width(32).height(32).color(Theme.colorOf(this.themeColor))
            Text(T('搜索中')).fontSize(12).fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) }).margin({ top: 10 })
          }
          .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        } else if (this.results.length === 0) {
          Column() {
            Text(T('未找到相关新闻')).fontSize(14).fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          }
          .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        } else {
          List() {
            ForEach(this.results, (item: SearchItem, i: number) => {
              ListItem() {
                Column() {
                  // 分隔线画在「本条之上」而不是「上一条之下」：
                  // 上拉追加时已有条目的 key 不变 → 不会重建 → 原来作为末条的那一项
                  // 永远拿不到「补一条分隔线」的更新，列表中间就会缺一道线。
                  // 改成 i>0 后，追加只影响新条目自己的渲染，已有条目天然正确。
                  if (i > 0) {
                    Divider().color($r('app.color.divider')).margin({ left: 16, right: 16 })
                  }
                  // 外链不显示缩略图（本站图才可抓取）
                  SearchRow({
                    item: item,
                    showThumb: NewsApi.isLocalUrl(item.url),
                    onTap: () => { this.openDetail(item); }
                  })
                }
              }
            }, (item: SearchItem, i: number) => `${i}_${item.url}`)
            // 底部：加载更多 / 没有更多
            ListItem() {
              Column() {
                if (this.loadingMore) {
                  LoadingProgress().width(24).height(24).color(Theme.colorOf(this.themeColor))
                  Text(T('加载中')).fontSize(11).fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) }).margin({ top: 6 })
                } else if (this.hasMore) {
                  Text(T('上拉加载更多'))
                    .fontSize(12).fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                    .padding({ top: 12, bottom: 12 })
                    .onClick(() => { this.loadMore(); })
                } else {
                  Text(T('— 已加载全部结果 —'))
                    .fontSize(11).fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                    .padding({ top: 12, bottom: 12 })
                }
                Column().height(20)
              }
              .width('100%').justifyContent(FlexAlign.Center)
            }
          }
          .width('100%').layoutWeight(1)
          .scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
          .onReachEnd(() => { this.loadMore(); })
          // 沉浸：`onDidScroll` 第一参是**本帧位移量**（不是绝对位置），走增量通道
          .onDidScroll((dy: number, _st: ScrollState) => {
            NavImmersive.onScrollStep(dy);
          })
          .onScrollStop(() => { NavImmersive.onScrollStop(); })
          // 滚到顶一律全显：沉到底之后如果内容到顶了，用户视角就是「看不到东西了」，
          // 此时必须把顶栏/底栏还回来（官方 DynamicHide 也是这个规则）
          .onReachStart(() => { NavImmersive.revealFromEdge(); })
          // 超宽窗口：列表收窄居中。行情 SearchRow 没有绝对宽度，会自然跟随收窄。
          .constraintSize({ maxWidth: this.contentCap() })
        }
      }
      .width('100%').height('100%')
      // 全局壁纸：二级页根背景透明，透出主框架底层壁纸（无壁纸时由 MainView 底层纯色兜底）
      .backgroundColor(Color.Transparent)
      }
      .width('100%')
      .height('100%')
    }
    .backgroundColor($r('app.color.bg_page'))
    .hideTitleBar(true)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
    .width('100%').height('100%')
  }
}
