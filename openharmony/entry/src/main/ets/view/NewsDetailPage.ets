/**
 * 新闻详情页（Navigation 二级页）
 *
 * 2026-10-31 重做正文渲染：
 *  · 图片　等比高度 + 加载骨架 + 失败占位可重试 + 点击全屏可捏合放大
 *  · 附件　正文里的 pdf/docx/zip 链接提成文件卡，可复制直链或在网页版打开
 *  · 表格　正文表格按行列排（原来整张表被压成一行文字）
 *  · 字号　顶栏 Aa 循环切换小/标准/大，写入 DataStore 长期生效
 */
import { image } from '@kit.ImageKit';
import { common, Want } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { NewsApi, ContentBlock, NewsDetail, NewsItem } from '../api/NewsApi';
import { SiteHTML } from '../api/SiteHTML';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { DataStore } from '../common/DataStore';
import { Theme } from '../common/ThemeUtil';
import { WallpaperTone } from '../common/WallpaperTone';
import { Immersive } from './common/Immersive';
import { GlassMaterial } from '../common/GlassMaterial';
import { MaterialButton } from './common/MaterialButton';
import { materialAvailable } from '../common/SystemMaterial';
import { MaterialCard } from './common/MaterialCard';
import { WallpaperFill } from './common/WallpaperFill';
import { BackButton } from './common/BackButton';
import { ImmersiveShift } from './common/ImmersiveShift';
import { AppearanceStore } from '../common/AppearanceStore';
import { DeviceForm } from '../common/DeviceForm';
import { T } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';

/** 阅读字号档位的存储键（与全局字号无关，只作用于新闻正文） */
const KEY_READ_SIZE: string = 'news_read_size';
/** 阅读进度的 AppStorage 键：只有进度条订阅它，父页面不订阅 → 滚动时不重建整篇文章 */
const KEY_READ_PCT: string = 'newsReadPct';
/** 「回到顶部」显隐（独立组件订阅；不要用页面 @State，否则跨阈值整篇重建） */
const KEY_SHOW_BACK_TOP: string = 'newsShowBackTop';
/** 单张图片并发下载的分组数：4 条并行流，每条串行，避免几十张图同时抢带宽 */
const IMG_LANES: number = 4;
/** 图片显示高度上下限（vp）：太矮看不清、太高会把正文整个顶出屏幕 */
const IMG_MIN_H: number = 140;
const IMG_MAX_H: number = 600;
/**
 * 正文图片的**统一框高比例**（高 / 宽）。
 *
 * 骨架、真实图、失败态三者用同一个高度公式，图片下载完成前后块高完全一致 ——
 * 以前骨架按 16:10 估、真图按原图比例算，每张图到达都把正文整体顶一下，
 * 滚动中看到的就是"内容自己往下跳"。0.625 = 16:10，与原来的骨架估值一致，
 * 所以骨架外观没有任何变化，只是真图也改成同一个框（多出的部分裁掉）。
 * 竖版长图裁切靠「点按全屏预览」兜底。
 */
const IMG_FRAME_RATIO: number = 0.625;

/** 已解码图片的驻留上限：超过就按插入顺序淘汰最旧的（只丢引用，见 putImgCache 注释） */
const IMG_KEEP: number = 40;

/**
 * 正文图片的下载结果（key = 图片绝对地址）。
 *
 * 作用有两个：同一篇文章来回切 / 下拉刷新时不必重复下载；
 * 全屏预览与左右切换要跨块取图（图片块自己只管显示）。
 */
const IMG_PM: Map<string, image.PixelMap> = new Map();
const IMG_RATIO: Map<string, number> = new Map();
/** 0 = 待加载 / 1 = 成功 / 2 = 失败 */
const IMG_STATE: Map<string, number> = new Map();

/**
 * 写入一张已解码的图。
 *
 * 淘汰只从表里删、不 release()：这张图可能正被屏上的图片块引用着，
 * 释放了就是"渲染已释放对象"。PixelMap 带引用计数，引用归零后自行回收。
 */
function putImgCache(url: string, pm: image.PixelMap, ratio: number): void {
  IMG_PM.set(url, pm);
  IMG_RATIO.set(url, ratio);
  IMG_STATE.set(url, 1);
  while (IMG_PM.size > IMG_KEEP) {
    const oldest: string | undefined = IMG_PM.keys().next().value;
    if (oldest === undefined) {
      break;
    }
    IMG_PM.delete(oldest);
    IMG_RATIO.delete(oldest);
    IMG_STATE.delete(oldest);
  }
}

/**
 * 图片下载的并发闸门（最多 4 张同时进行）。
 * 正文里的图片块会一起挂载，没有闸门就等于几十个请求同时抢带宽，
 * 首屏正文反而更晚出现。
 */
class ImageGate {
  private active: number = 0;
  private waiters: (() => void)[] = [];

  acquire(): Promise<void> {
    if (this.active < IMG_LANES) {
      this.active++;
      return Promise.resolve();
    }
    return new Promise<void>((resolve: (v: void) => void) => {
      this.waiters.push(() => { resolve(); });
    });
  }

  release(): void {
    const next: (() => void) | undefined = this.waiters.shift();
    if (next !== undefined) {
      next(); // 名额直接转交，active 不变
    } else {
      this.active--;
    }
  }
}

const IMG_GATE: ImageGate = new ImageGate();

/**
 * 正文图片块（自带下载状态）。
 *
 * 独立成组件是为了让"某张图下载完了"只重建这一张，
 * 而不是把整篇正文重新 build 一遍（见上面 IMG_PM 的注释）。
 */
@Component
struct BodyImage {
  @StorageProp('newsImgRev') imgRev: number = 0;
  @StorageProp('grayTick') grayTick: number = 0;
  /** 界面语言版本号：失败态那行 `T('图片加载失败，点击重试')` 在本组件内算，必须自己订阅 */
  @StorageProp('langRev') langRev: number = 0;
  /** 图片绝对地址（唯一 key）。ForEach 复用组件时可能换图，必须跟着重置状态 */
  @Prop @Watch('onUrlChanged') url: string = '';
  /** 这是正文第几张图（0 起）与总张数，用于右下角页码角标 */
  @Prop idx: number = 0;
  @Prop total: number = 0;
  /** 正文可用宽度（vp，由父级实测卡片内宽后传入），高度按原比例换算 */
  @Prop baseW: number = 330;
  /** 0 加载中 / 1 成功 / 2 失败 —— 这三个是组件自己的状态，直接参与 build 判断 */
  @State st: number = 0;
  @State ratio: number = 1.6;
  @State pm: image.PixelMap | null = null;
  onOpen: (i: number) => void = () => {};
  onCopy: (u: string) => void = () => {};

  aboutToAppear(): void {
    this.bindOrLoad();
  }

  /** 换图：清掉上一张的显示状态，重新取 */
  onUrlChanged(): void {
    this.pm = null;
    this.ratio = 1.6;
    this.st = 0;
    this.bindOrLoad();
  }

  /** 已有解码结果就直接显示（不发请求），否则进闸门排队下载 */
  private bindOrLoad(): void {
    if (this.url.length === 0) {
      return;
    }
    if (IMG_STATE.get(this.url) === 1) {
      const cached: image.PixelMap | undefined = IMG_PM.get(this.url);
      if (cached !== undefined) {
        this.pm = cached;
        const r: number | undefined = IMG_RATIO.get(this.url);
        this.ratio = r === undefined || r <= 0 ? 1.6 : r;
        this.st = 1;
        return;
      }
    }
    this.load();
  }

  /** 下载这一张。结果写进组件状态（只重建自己）与模块表（供预览与复用） */
  private async load(): Promise<void> {
    if (this.url.length === 0) {
      return;
    }
    const target: string = this.url;
    this.st = 0;
    await IMG_GATE.acquire();
    try {
      const pm: image.PixelMap = await NewsApi.fetchImage(target);
      let r: number = 1.6;
      try {
        const info: image.ImageInfo = pm.getImageInfoSync();
        if (info.size.height > 0) {
          r = info.size.width / info.size.height;
        }
      } catch (e) {
        // 拿不到尺寸就按 16:10 显示
      }
      putImgCache(target, pm, r);
      // 组件可能已被复用成另一张图：别把旧图盖上去
      if (this.url === target) {
        this.pm = pm;
        this.ratio = r;
        this.st = 1;
      }
    } catch (e) {
      IMG_STATE.set(target, 2);
      if (this.url === target) {
        this.st = 2;
      }
    } finally {
      IMG_GATE.release();
    }
  }

  /**
   * 统一框高（vp）：骨架 / 真实图 / 失败态全用它。
   * 关键是**与图片本身的比例无关** —— 高度只由框宽决定，所以图片到达时高度不变、正文不跳。
   */
  private frameH(): number {
    const w: number = this.baseW > 80 ? this.baseW : 330;
    return Math.min(IMG_MAX_H, Math.max(IMG_MIN_H, Math.round(w * IMG_FRAME_RATIO)));
  }

  private gray(): ResourceColor {
    return GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'));
  }

  build() {
    Column() {
      if (this.st === 1 && this.pm !== null) {
        Stack({ alignContent: Alignment.BottomEnd }) {
          Image(this.pm as image.PixelMap)
            .width('100%')
            .height(this.frameH())
            // 框高固定 → 统一 Cover 填满；比例不符的部分裁掉，点按可看全图
            .objectFit(ImageFit.Cover)
            .borderRadius(12)
            .backgroundColor($r('app.color.bg_chip'))
            .onClick(() => { this.onOpen(this.idx); })
            .gesture(
              LongPressGesture({ repeat: false })
                .onAction(() => { this.onCopy(this.url); })
            )
          // 多图才给页码：单图加角标反而像水印
          if (this.total > 1) {
            Text(`${this.idx + 1}/${this.total}`)
              .fontSize(10)
              .fontColor('rgba(255,255,255,0.94)')
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
              .backgroundColor('rgba(0,0,0,0.42)')
              .borderRadius(8)
              .margin({ right: 8, bottom: 8 })
              .hitTestBehavior(HitTestMode.None)
          }
        }
        .width('100%')
        .borderRadius(12)
        // 白底图片压在浅色卡片上会糊成一片，细描边给它一条边界
        .border({ width: 1, color: GlassMaterial.borderColor() })
        .clip(true)
      } else if (this.st === 2) {
        Column() {
          Image($r('app.media.picture_damage'))
            .width(26).height(26)
            .fillColor(this.gray())
          Text(T('图片加载失败，点击重试'))
            .fontSize(11)
            .fontColor(this.gray())
            .margin({ top: 6 })
        }
        .width('100%')
        // 失败态也用同一框高：重试成功后高度不变，不会又跳一下
        .height(this.frameH())
        .justifyContent(FlexAlign.Center)
        .borderRadius(12)
        .backgroundColor($r('app.color.bg_chip'))
        .onClick(() => { this.load(); })
      } else {
        // 骨架：定高灰块 + 细转圈，不闪不跳（高度用 16:10 的估计值）
        Column() {
          LoadingProgress().width(20).height(20).color(this.gray())
        }
        .width('100%')
        .height(this.frameH())
        .justifyContent(FlexAlign.Center)
        .borderRadius(12)
        .backgroundColor($r('app.color.bg_chip'))
      }
    }
    .width('100%')
    .margin({ top: 8, bottom: 16 })
  }
}

/**
 * 顶栏底边的阅读进度线。
 *
 * 独立成组件、只订阅 AppStorage 里的进度值——滚动时重建范围就被限制在
 * 这条 2vp 高的线里，正文完全不参与（详见 updateProgress 的注释）。
 */
@Component
struct ReadProgressBar {
  @StorageProp('newsReadPct') pct: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column().width('100%').height(2).backgroundColor('rgba(255,255,255,0.20)')
      Column()
        .width(`${(this.pct * 100).toFixed(2)}%`)
        .height(2)
        .backgroundColor(Theme.colorOf(this.themeColor))
    }
    .width('100%')
    .height(2)
  }
}

/**
 * 「回到顶部」浮动按钮。
 *
 * 独立组件订阅显隐状态：以前显隐挂在父页面的 `@State` 上，跨过 12% / 6% 阈值时
 * 会**整篇重建一次**（正文 ForEach 几十个块全量 diff），长文里能明显感到一顿。
 * 与 ReadProgressBar 同一套路：状态放 AppStorage，订阅方只重建自己。
 */
@Component
struct BackTopButton {
  @StorageProp('newsShowBackTop') on: boolean = false;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  /** 边框宽度/颜色来自 GlassMaterial 静态读取，这两个订阅负责让它们跟着设置变 */
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  @StorageProp('glassStrength') glassStrength: number = 70;
  onTap: () => void = (): void => {
  };

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (this.on) {
        Column() {
          Image($r('app.media.back_arrow'))
            .width(17)
            .height(17)
            .rotate({ angle: 90 })
            .fillColor($r('app.color.text_secondary'))
        }
        .width(42)
        .height(42)
        .borderRadius(21)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor($r('app.color.bg_card'))
        .border({ width: GlassMaterial.borderWidth(), color: GlassMaterial.borderColor() })
        .shadow({ radius: 12, color: 'rgba(0,0,0,0.14)', offsetY: 3 })
        .margin({ right: 16, bottom: this.getUIContext().px2vp(this.bottomInsetPx) + 24 })
        .clickEffect({ level: ClickEffectLevel.LIGHT })
        .onClick(() => {
          this.onTap();
        })
      }
    }
    .width('100%')
    .height('100%')
    // 透明：按钮能点，空白区不拦滚动
    .hitTestBehavior(HitTestMode.Transparent)
  }
}

@Component
export struct NewsDetailPage {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 窗口档位：决定正文最大阅读宽度（超宽窗口收窄居中） */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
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
  /** 阅读字号：small / normal / large */
  @StorageProp('newsReadSize') readSize: string = 'normal';
  @State detail: NewsDetail | null = null;
  @State loading: boolean = true;
  /** 下拉刷新中 */
  @State refreshing: boolean = false;
  /** 是否已收藏（按当前 url 判断） */
  @State faved: boolean = false;
  /** 正文实测可用宽度（vp）：图片高度按它换算比例，避免硬编码屏宽导致上下留白 */
  @State bodyW: number = 330;
  /** 全屏图片预览：previewIdx = 正文第几张图 */
  @State showPreview: boolean = false;
  @State previewIdx: number = 0;
  @State previewScale: number = 1;
  /** 正文图片地址表（下标 = 第几张图）与"块 → 图序号"映射，loadData 时一次算好 */
  private imgUrls: string[] = [];
  private imgIndexOfBlock: number[] = [];
  /** 阅读时长文案缓存（build 里会调，不能每次都遍历全部文字块） */
  private minKey: string = '';
  private minVal: string = '';
  /** 表格列宽缓存：key 是 ContentBlock 实例本身（正文块在页面生命周期内不重建） */
  private tblW: Map<ContentBlock, number[]> = new Map();
  /** 上次见到的「清缓存」版本号：变了说明用户在设置里清过，本页的图片表也要跟着清 */
  private cacheRev: number = -1;
  /** 正文内容高 / 滚动视口高（算进度用；普通字段，不参与渲染） */
  private contentH: number = 0;
  private viewH: number = 0;
  /** 正文滚动控制器：读绝对偏移算进度 */
  private scrollCtl: Scroller = new Scroller();
  /** 相关阅读（同栏目最新几条）：抓不到就空，页面不显示该区块 */
  @State related: NewsItem[] = [];
  /** 加载失败提示（区别于「0 块的正常空文」） */
  @State errorMsg: string = '';

  aboutToAppear(): void {
    this.syncCacheRev();
    // 字号偏好从 DataStore 灌入 AppStorage（首次进入或冷启动时）
    const saved: string = DataStore.get(KEY_READ_SIZE);
    if (saved.length > 0 && saved !== this.readSize) {
      AppStorage.setOrCreate('newsReadSize', saved);
    }
    this.faved = DataStore.isNewsFav(AppState.currentNewsUrl);
    this.loadData();
  }

  /** 设置页清过缓存：本页缓存的图片表也一并丢弃（内存里的 PixelMap 是这份表在持有） */
  private syncCacheRev(): void {
    const rev: number = AppStorage.get<number>('newsCacheRev') ?? 0;
    if (rev === this.cacheRev) {
      return;
    }
    this.cacheRev = rev;
    IMG_PM.clear();
    IMG_RATIO.clear();
    IMG_STATE.clear();
  }

  /** 加载/刷新详情（重设 loading，重新抓取 + 重新加载图片） */
  private loadData(): void {
    this.syncCacheRev();
    this.loading = true;
    this.errorMsg = '';
    this.imgUrls = [];
    this.imgIndexOfBlock = [];
    this.minKey = '';
    this.tblW.clear();
    const url: string = AppState.currentNewsUrl;
    if (url.length === 0) {
      this.loading = false;
      this.errorMsg = T('缺少新闻地址');
      return;
    }
    NewsApi.fetchDetailByUrl(url).then((d: NewsDetail) => {
      this.detail = d;
      this.loading = false;
      this.loadImages(d);
      // 相关阅读延后取：正文能先看，不跟正文抢带宽
      NewsApi.related(url, 5).then((arr: NewsItem[]) => {
        if (this.detail === d) {
          this.related = arr;
        }
      }).catch(() => {
        this.related = [];
      });
    }).catch(() => {
      this.loading = false;
      this.errorMsg = T('加载失败，请检查网络');
    });
  }

  /** 打开相关阅读：留在当前页换内容（不叠加详情页堆栈），并把滚动拉回顶部 */
  private openRelated(it: NewsItem): void {
    if (it.url.length === 0) {
      return;
    }
    AppState.currentNewsUrl = it.url;
    this.related = [];
    this.detail = null;
    AppStorage.setOrCreate(KEY_READ_PCT, 0);
    AppStorage.setOrCreate(KEY_SHOW_BACK_TOP, false);
    this.faved = DataStore.isNewsFav(it.url);
    this.scrollToTop();
    this.loadData();
  }

  /** 下拉刷新：仅刷新详情正文（不重设全屏 loading） */
  private refreshData(): void {
    const url: string = AppState.currentNewsUrl;
    if (url.length === 0) {
      this.refreshing = false;
      return;
    }
    // 下拉刷新明确要求"要最新的"：跳过内存与磁盘缓存直接取网络
    NewsApi.fetchDetailByUrl(url, true).then((d: NewsDetail) => {
      this.detail = d;
      this.refreshing = false;
      this.loadImages(d);
    }).catch(() => {
      this.refreshing = false;
      this.getUIContext().getPromptAction().showToast({ message: T('刷新失败，请检查网络') });
    });
  }

  /**
   * 算好正文图片的地址表与「块 → 第几张图」映射。
   *
   * 图片本身由每个图片块自己下载（见 BodyImage）：状态收在组件里，
   * 下载完只重建那一张，正文不会跟着重排。
   * 这里一次算好映射，是为了渲染时 O(1) 取序号——原来每个图片块都要从头数一遍，
   * 图片多的长文会退化成平方级。
   */
  private loadImages(d: NewsDetail): void {
    const urls: string[] = [];
    const map: number[] = [];
    for (let i: number = 0; i < d.blocks.length; i++) {
      if (d.blocks[i].type === 'image') {
        map.push(urls.length);
        urls.push(d.blocks[i].value);
      } else {
        map.push(-1);
      }
    }
    this.imgUrls = urls;
    this.imgIndexOfBlock = map;
  }

  /** 某块对应的图片在正文里是第几张（-1 = 不是图片块）；映射已在 loadImages 里算好 */
  private imgIndexOf(i: number): number {
    return i < this.imgIndexOfBlock.length ? this.imgIndexOfBlock[i] : -1;
  }

  /** 打开全屏预览：只对已就绪的图生效（未下载完的点了没意义） */
  private previewImg(idx: number): void {
    if (idx < 0 || idx >= this.imgUrls.length) {
      return;
    }
    if (IMG_STATE.get(this.imgUrls[idx]) !== 1) {
      return;
    }
    this.previewIdx = idx;
    this.previewScale = 1;
    this.showPreview = true;
  }

  /** 当前预览的这张图（读模块表，未就绪返回 null） */
  private previewPm(): image.PixelMap | null {
    if (this.previewIdx < 0 || this.previewIdx >= this.imgUrls.length) {
      return null;
    }
    const p: image.PixelMap | undefined = IMG_PM.get(this.imgUrls[this.previewIdx]);
    return p === undefined ? null : p;
  }

  /** 全屏预览左右切换：跳过尚未下载完的图，越界即不动 */
  private stepPreview(delta: number): void {
    const total: number = this.imgUrls.length;
    let i: number = this.previewIdx + delta;
    while (i >= 0 && i < total && IMG_STATE.get(this.imgUrls[i]) !== 1) {
      i += delta;
    }
    if (i < 0 || i >= total) {
      return;
    }
    this.previewIdx = i;
    this.previewScale = 1;
  }

  /** 往 delta 方向是否还有已就绪的图（决定预览里左右箭头显隐） */
  private hasStep(delta: number): boolean {
    const total: number = this.imgUrls.length;
    let i: number = this.previewIdx + delta;
    while (i >= 0 && i < total) {
      if (IMG_STATE.get(this.imgUrls[i]) === 1) {
        return true;
      }
      i += delta;
    }
    return false;
  }

  /**
   * 更新阅读进度。
   *
   * 进度值写 AppStorage（只有顶栏那条 2vp 细线订阅它），父页面不订阅 →
   * 滚动过程中一帧只重建那条线，正文（几十个块 + ForEach 全量 diff）不参与重建。
   * 原来写的是 @State readProgress，等于每 1% 就把整篇文章重排一次，长文必掉帧。
   */
  private updateProgress(): void {
    const off: number = this.scrollCtl.currentOffset().yOffset;
    const max: number = Math.max(1, this.contentH - this.viewH);
    const p: number = Math.min(1, Math.max(0, off / max));
    const prev: number = AppStorage.get<number>(KEY_READ_PCT) ?? 0;
    // 0.5% 一档：比原来的 1% 更连贯，而每次代价只是那条线重绘
    if (Math.abs(p - prev) >= 0.005 || (p <= 0 && prev > 0) || (p >= 1 && prev < 1)) {
      AppStorage.setOrCreate(KEY_READ_PCT, p);
    }
    // 回到顶部的显隐只跨越阈值时写一次。
    // 写 AppStorage 而不是 @State：@State 一变整篇（几十个正文块）就要 diff 一遍。
    const on: boolean = AppStorage.get<boolean>(KEY_SHOW_BACK_TOP) ?? false;
    if (!on && p > 0.12) {
      AppStorage.setOrCreate(KEY_SHOW_BACK_TOP, true);
    } else if (on && p < 0.06) {
      AppStorage.setOrCreate(KEY_SHOW_BACK_TOP, false);
    }
  }

  /** 正文总字数（阅读时长估算用）：只数 text 块，中英文混排按字符计 */
  private charCount(): number {
    const bs: ContentBlock[] = this.blocksOf();
    let n: number = 0;
    for (let i: number = 0; i < bs.length; i++) {
      if (bs[i].type === 'text' || bs[i].type === 'heading') {
        n += bs[i].value.length;
      }
    }
    return n;
  }

  /**
   * 预计阅读时长文案：中文按每分钟 350 字，不足 1 分钟也显示 1 分钟。
   * 元信息区每次 build 都会问一次，所以按「文章 + 语言」缓存结果，
   * 不能每次都把全部文字块遍历一遍。
   */
  private readMinutes(): string {
    const key: string = `${this.langRev}|${this.detail === null ? -1 : this.detail.blocks.length}`;
    if (key === this.minKey) {
      return this.minVal;
    }
    const n: number = this.charCount();
    this.minKey = key;
    this.minVal = n < 60 ? '' : T('约 {0} 分钟').replace('{0}', `${Math.max(1, Math.round(n / 350))}`);
    return this.minVal;
  }

  /** 字号切换：小 → 标准 → 大 → 小，循环 */
  private cycleFont(): void {
    const next: string = this.readSize === 'small' ? 'normal' : (this.readSize === 'normal' ? 'large' : 'small');
    AppStorage.setOrCreate('newsReadSize', next);
    DataStore.put(KEY_READ_SIZE, next);
    const label: string = next === 'small' ? T('小号字') : (next === 'large' ? T('大号字') : T('标准字号'));
    this.getUIContext().getPromptAction().showToast({ message: label });
  }

  /** 正文块（detail 可能为 null，ForEach 数据源统一走这里） */
  private blocksOf(): ContentBlock[] {
    return this.detail !== null ? this.detail.blocks : [];
  }

  private fontOf(): number {
    return this.readSize === 'small' ? 15 : (this.readSize === 'large' ? 18 : 16);
  }

  private lineOf(): number {
    return Math.round(this.fontOf() * 1.82);
  }

  private weight(bold: boolean): FontWeight {
    return this.fwMode === 'follow'
      ? (bold ? FontWeight.Bold : FontWeight.Normal)
      : AppearanceStore.fontWeight(bold ? FontWeight.Bold : FontWeight.Normal);
  }

  private gray(): ResourceColor {
    return GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'));
  }

  /** 加入收藏 / 取消收藏（写入 DataStore，按钮文案与颜色联动） */
  private toggleFav(): void {
    const url: string = AppState.currentNewsUrl;
    if (url.length === 0) {
      return;
    }
    if (this.faved) {
      DataStore.removeNewsFav(url);
      this.faved = false;
      this.getUIContext().getPromptAction().showToast({ message: T('已取消收藏') });
    } else {
      const item: NewsItem = new NewsItem();
      if (this.detail !== null) {
        item.title = this.detail.title;
        item.date = this.detail.date;
      } else {
        item.title = T('新闻');
      }
      item.url = url;
      item.thumb = '';
      DataStore.addNewsFav(JSON.stringify(item));
      this.faved = true;
      this.getUIContext().getPromptAction().showToast({ message: T('已加入收藏') });
    }
  }
  /** 分享新闻（标题 + 链接）。开源鸿蒙没有 ShareKit，走系统 sendData，失败退剪贴板 */
  private async shareNews(): Promise<void> {
    if (this.detail === null) { return; }
    const content: string = `${this.detail.title}\n${AppState.currentNewsUrl}`;
    try {
      const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const want: Want = {
        action: 'ohos.want.action.sendData',
        type: 'text/plain',
        parameters: { 'ohos.extra.param.key.content': content }
      };
      await context.startAbility(want);
    } catch (e) {
      // 设备不支持系统分享：退回复制（比弹一句「分享失败」有用）
      try {
        pasteboard.getSystemPasteboard().setDataSync(pasteboard.createPlainTextData(content));
        this.getUIContext().getPromptAction().showToast({ message: T('链接已复制') });
      } catch (e2) {
        this.getUIContext().getPromptAction().showToast({ message: T('分享失败') });
      }
    }
  }

  /** 复制图片直链（长按图片触发）；图文站的图常被二次转载丢掉，能给到直链就够用 */
  private copyImageLink(url: string): void {
    try {
      pasteboard.getSystemPasteboard().setDataSync(
        pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, url));
      this.getUIContext().getPromptAction().showToast({ message: T('图片链接已复制') });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: T('复制失败') });
    }
  }

  /** 回到顶部（长文读到下半段时不必一路往回滑） */
  private scrollToTop(): void {
    this.scrollCtl.scrollTo({ xOffset: 0, yOffset: 0, animation: { duration: 320, curve: Curve.EaseOut } });
  }

  /** 附件点击：复制直链 / 在应用内网页版打开（网页版带登录态才能下载） */
  private onFileTap(name: string, url: string): void {
    this.getUIContext().getPromptAction().showDialog({
      title: name,
      message: T('附件下载需要站点登录态。可在应用内网页版打开后下载，或复制直链到浏览器。'),
      buttons: [
        { text: T('取消'), color: $r('app.color.text_secondary') },
        { text: T('复制链接'), color: '#4A7C59' },
        { text: T('网页版打开'), color: '#4A7C59', primary: true }
      ]
    }).then((res: promptAction.ShowDialogSuccessResponse) => {
      if (res.index === 1) {
        try {
          pasteboard.getSystemPasteboard().setDataSync(
            pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, url));
          this.getUIContext().getPromptAction().showToast({ message: T('链接已复制') });
        } catch (e) {
          this.getUIContext().getPromptAction().showToast({ message: T('复制失败') });
        }
      } else if (res.index === 2) {
        AppState.webUrl = url;
        AppState.webTitle = name;
        AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
      }
    });
  }

  private openWebOriginal(): void {
    AppState.webUrl = AppState.currentNewsUrl;
    AppState.webTitle = T('新闻原文');
    AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
  }

  @Builder
  topBar() {
    Column() {
      Stack({ alignContent: Alignment.TopStart }) {
        Column()
          .width('100%')
          .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
          .linearGradient({ angle: 180, colors: Theme.barGradient(this.themeColor, this.barStyle) })
          .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
        Row() {
          BackButton({ onBack: () => { AppState.stack.pop(); } })
          Text(T('新闻详情'))
            .fontSize(16.5)
            .fontWeight(this.weight(true))
            .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .margin({ left: 4 })
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          // Aa：字号快速循环（精确三档在正文底部）
          MaterialButton({
            btnRadius: 15,
            btnBg: GlassMaterial.surface(this.isDarkMode),
            btnBlur: GlassMaterial.bgBlur(materialAvailable()),
            btnBorderW: GlassMaterial.borderWidth(),
            btnBorderC: GlassMaterial.borderColor(),
            btnPersistent: true,
            btnOnClick: (): void => { this.cycleFont(); }
          }) {
            Text('Aa')
              .fontSize(13)
              .fontWeight(this.weight(true))
              .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
              .height(30)
              .padding({ left: 9, right: 9 })
          }
          // 收藏：文字换成图标（顶栏三段文字挤掉标题宽度，图标更省且是详情页惯例）
          MaterialButton({
            btnRadius: 15,
            btnMargin: { left: 6 },
            btnBg: GlassMaterial.surface(this.isDarkMode),
            btnBlur: GlassMaterial.bgBlur(materialAvailable()),
            btnBorderW: GlassMaterial.borderWidth(),
            btnBorderC: GlassMaterial.borderColor(),
            btnPersistent: true,
            btnOnClick: (): void => { this.toggleFav(); }
          }) {
            Stack() {
              Image($r('app.media.checkmark_circle'))
                .width(18).height(18)
                .fillColor(this.faved ? Theme.colorOf(this.themeColor)
                  : WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            }
            .height(30).padding({ left: 8, right: 8 })
          }
          MaterialButton({
            btnRadius: 15,
            btnMargin: { left: 6 },
            btnBg: GlassMaterial.surface(this.isDarkMode),
            btnBlur: GlassMaterial.bgBlur(materialAvailable()),
            btnBorderW: GlassMaterial.borderWidth(),
            btnBorderC: GlassMaterial.borderColor(),
            btnPersistent: true,
            btnOnClick: (): void => { this.shareNews(); }
          }) {
            Stack() {
              Image($r('app.media.share'))
                .width(18).height(18)
                .fillColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            }
            .height(30).padding({ left: 8, right: 8 })
          }
        }
        .width('100%').alignItems(VerticalAlign.Center)
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .padding({ left: 12, right: 12, bottom: 12, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
      }
      .width('100%')
      .height(this.getUIContext().px2vp(this.topInsetPx) + 60)

      // 阅读进度：贴在顶栏底边的一条细线，读到哪一眼可见（独立组件，见 ReadProgressBar）
      ReadProgressBar()
    }
    .width('100%')
    .position({ x: 0, y: 0 })
    .zIndex(2)
  }

  /** 元信息区：来源做成主题色浅底胶囊 + 日期；右侧给阅读时长，第二行放作者与浏览量 */
  @Builder
  metaRow() {
    Column() {
      Row() {
        if (this.detail !== null && this.detail.source.length > 0) {
          Text(this.detail.source)
            .fontSize(11)
            .fontColor(Theme.colorOf(this.themeColor))
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.13))
            .borderRadius(9)
            // 同一行还有日期 + Blank + 阅读数。来源名最长的（「南京医科大学教务处」）
            // 在 360vp 屏会把阅读数挤出右边界，Row 子节点 flexShrink 默认 0
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: '52%' })
          Column().width(8)
        }
        if (this.detail !== null && this.detail.date.length > 0) {
          Text(this.detail.date).fontSize(12).fontColor(this.gray())
        }
        Blank()
        if (this.detail !== null && this.detail.views.length > 0) {
          Row() {
            Image($r('app.media.eye'))
              .width(13).height(13)
              .fillColor(this.gray())
            Text(this.detail.views).fontSize(12).fontColor(this.gray()).margin({ left: 4 })
          }
          .alignItems(VerticalAlign.Center)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.readMinutes().length > 0 || (this.detail !== null && this.detail.author.length > 0)) {
        Row() {
          if (this.readMinutes().length > 0) {
            Text(this.readMinutes())
              .fontSize(11)
              .fontColor(Theme.colorOf(this.themeColor))
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
              .border({ width: 1, color: Theme.rgba(Theme.colorOf(this.themeColor), 0.42) })
              .borderRadius(8)
          }
          if (this.detail !== null && this.detail.author.length > 0) {
            Text(this.detail.author)
              .fontSize(12)
              .fontColor(this.gray())
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ left: 8 })
              .layoutWeight(1)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 8 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 12, bottom: 2 })
  }

  /** 小标题：主题色竖条 + 加粗文字 */
  @Builder
  headingBlock(b: ContentBlock) {
    Row() {
      Column()
        .width(3)
        .height(b.level <= 2 ? 17 : 15)
        .borderRadius(2)
        .backgroundColor(Theme.colorOf(this.themeColor))
        .margin({ right: 8, top: 3 })
      Text(b.value)
        .fontSize(b.level <= 2 ? 17 : 16)
        .fontWeight(this.weight(true))
        .fontColor($r('app.color.text_primary'))
        .lineHeight(b.level <= 2 ? 26 : 24)
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ top: 18, bottom: 8 })
  }

  /**
   * 正文图片：交给 BodyImage 自持状态渲染。
   * 这里只负责把地址、序号与实测宽度传下去，图片下载完成不会再牵动整篇正文重建。
   */
  @Builder
  imageBlock(url: string, idx: number) {
    BodyImage({
      url: url,
      idx: idx,
      total: this.imgUrls.length,
      baseW: this.bodyW,
      onOpen: (i: number): void => { this.previewImg(i); },
      onCopy: (u: string): void => { this.copyImageLink(u); }
    })
  }

  /** 附件卡：扩展名方块 + 文件名 */
  @Builder
  fileBlock(b: ContentBlock) {
    MaterialCard({
      cardRadius: 12,
      cardPadding: 12,
      cardBg: GlassMaterial.cardBg($r('app.color.bg_card'), this.isDarkMode),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardMargin: { top: 8, bottom: 8 },
      cardOnClick: () => { this.onFileTap(b.value, b.href); }
    }) {
      Row() {
        Column() {
          Text(SiteHTML.fileExt(b.href).length > 0 ? SiteHTML.fileExt(b.href) : 'FILE')
            .fontSize(9)
            .fontWeight(this.weight(true))
            .fontColor(Theme.onColor(Theme.colorOf(this.themeColor)))
        }
        .width(34).height(34)
        .borderRadius(8)
        .backgroundColor(Theme.colorOf(this.themeColor))
        .justifyContent(FlexAlign.Center)

        Column() {
          Text(b.value.length > 0 ? b.value : SiteHTML.fileNameOf(b.href))
            .fontSize(13)
            .fontColor($r('app.color.text_primary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          Text(T('附件 · 点击查看或复制链接'))
            .fontSize(10)
            .fontColor(this.gray())
            .margin({ top: 3 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 10 })

        Image($r('app.media.chevron_right'))
          .width(13)
          .height(13)
          .fillColor(this.gray())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
  }

  /**
   * 单元格文本宽度（半角为 1、全角按 2 计）。
   * 表格列宽按它估算，不再一律给 76——教务排课表那种「课程名很长、周次很短」的表格，
   * 等宽会让短列白占地方、长列挤成两行。
   */
  private textUnits(s: string): number {
    let u: number = 0;
    for (let i: number = 0; i < s.length; i++) {
      u += s.charCodeAt(i) > 0x2E80 ? 2 : 1;
    }
    return u;
  }

  /** 每列的最小宽度（vp）：按该列最长内容估算，夹在 64~220 之间 */
  private colWidthsOf(b: ContentBlock): number[] {
    const hit: number[] | undefined = this.tblW.get(b);
    if (hit !== undefined) {
      return hit;
    }
    const cols: number = b.rows.length > 0 ? b.rows[0].length : 0;
    const out: number[] = [];
    for (let c: number = 0; c < cols; c++) {
      let units: number = 4;
      for (let r: number = 0; r < b.rows.length; r++) {
        const row: string[] = b.rows[r];
        if (c < row.length) {
          const u: number = this.textUnits(row[c]);
          if (u > units) {
            units = u;
          }
        }
      }
      // 13vp 字号：半角约 6.9vp，左右内边距共 20vp
      out.push(Math.min(220, Math.max(64, Math.round(units * 6.9) + 20)));
    }
    this.tblW.set(b, out);
    return out;
  }

  /** 第 ci 列的最小宽度（越界回落到 76） */
  private colW(b: ContentBlock, ci: number): number {
    const ws: number[] = this.colWidthsOf(b);
    return ci < ws.length ? ws[ci] : 76;
  }

  /**
   * 正文表格：横向可滚 + 按内容分配列宽 + 表头主题色浅底 + 隔行浅底。
   * 首列左对齐、其余居中，读起来比全部左对齐更像表格。
   */
  @Builder
  tableBlock(b: ContentBlock) {
    Column() {
      Scroll() {
        Column() {
          ForEach(b.rows, (row: string[], ri: number) => {
            Row() {
              ForEach(row, (cell: string, ci: number) => {
                Text(cell.length > 0 ? cell : ' ')
                  .fontSize(ri === 0 ? 12.5 : 13)
                  .fontWeight(ri === 0 ? this.weight(true) : this.weight(false))
                  .fontColor(ri === 0 ? Theme.colorOf(this.themeColor) : $r('app.color.text_primary'))
                  .lineHeight(19)
                  .textAlign(ci === 0 ? TextAlign.Start : TextAlign.Center)
                  .layoutWeight(1)
                  .constraintSize({ minWidth: this.colW(b, ci) })
                  .padding({ left: 10, right: 10, top: 9, bottom: 9 })
                  .border({
                    width: { right: ci < row.length - 1 ? 1 : 0 },
                    color: $r('app.color.divider')
                  })
              }, (cell: string, ci: number) => `c_${ri}_${ci}`)
            }
            .width('100%')
            .backgroundColor(ri === 0 ? Theme.rgba(Theme.colorOf(this.themeColor), 0.10)
              : (ri % 2 === 0 ? $r('app.color.bg_chip') : Color.Transparent))
            .border({
              width: { bottom: ri < b.rows.length - 1 ? 1 : 0 },
              color: $r('app.color.divider')
            })
          }, (row: string[], ri: number) => `r_${ri}_${b.rows.length}`)
        }
        .border({ width: 1, color: $r('app.color.divider') })
        .borderRadius(10)
        .clip(true)
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.None)
      .width('100%')

      // 列多到一屏放不下时给一句提示，否则右侧被裁掉的部分没人知道还能滑
      if (b.rows.length > 0 && b.rows[0].length >= 4) {
        Text(T('← 左右滑动查看完整表格 →'))
          .fontSize(10.5)
          .fontColor(this.gray())
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ top: 6 })
      }
    }
    .width('100%')
    .margin({ top: 12, bottom: 16 })
  }

  /**
   * 图注 / 表注识别："图 1 ×××" "（图 3）" "摄影：×××" 这类短句。
   * 正文里它们本来是和段落一起的文本块，混排在正文中会把图片说明挤成正文的一部分；
   * 单独按居中灰字排出来，才像正式文章的版式。
   */
  private isCaption(v: string): boolean {
    const s: string = v.trim();
    if (s.length === 0 || s.length > 42) {
      return false;
    }
    if (/^(图|表)\s*[0-9一二三四五六七八九十]/.test(s)) {
      return true;
    }
    if (/^[（(]\s*(图|表)/.test(s)) {
      return true;
    }
    return /^(摄影|摄影[:：]|来源[:：]|供图)/.test(s);
  }

  /** 正文块分发 */
  @Builder
  bodyBlocks() {
    ForEach(this.blocksOf(), (b: ContentBlock, i: number) => {
      if (b.type === 'image') {
        this.imageBlock(b.value, this.imgIndexOf(i))
      } else if (b.type === 'heading') {
        this.headingBlock(b)
      } else if (b.type === 'file') {
        this.fileBlock(b)
      } else if (b.type === 'table') {
        this.tableBlock(b)
      } else if (this.isCaption(b.value)) {
        Text(b.value.trim())
          .fontSize(this.fontOf() - 3)
          .lineHeight(Math.round(this.fontOf() * 1.6))
          .fontColor(this.gray())
          .textAlign(TextAlign.Center)
          .width('100%')
          // 向上收紧：图注要贴着它说明的那张图，不能像新段落一样另起
          .margin({ top: -6, bottom: 14 })
      } else {
        Text(b.value)
          .fontSize(this.fontOf())
          .lineHeight(this.lineOf())
          .fontColor($r('app.color.text_primary'))
          // 中文排版惯例：自然段首行缩进两个字。不缩进的话整段就是一块方砖，
          // 长文里段落起点找不到，读起来极易串行
          .textIndent(this.fontOf() * 2)
          .width('100%')
          .margin({ bottom: 14 })
      }
    }, (b: ContentBlock, i: number) => `blk_${i}_${b.type}_${b.value.length}`)
  }

  /** 字号档位胶囊（底部三档直选，比顶栏 Aa 循环更直观） */
  @Builder
  sizeChip(label: string, value: string) {
    Text(label)
      .fontSize(12)
      .fontWeight(this.weight(this.readSize === value))
      .fontColor(this.readSize === value ? Theme.onColor(Theme.colorOf(this.themeColor)) : $r('app.color.text_secondary'))
      .padding({ left: 13, right: 13, top: 5, bottom: 5 })
      .backgroundColor(this.readSize === value ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'))
      .borderRadius(13)
      .margin({ left: 7 })
      .onClick(() => {
        if (this.readSize === value) {
          return;
        }
        AppStorage.setOrCreate('newsReadSize', value);
        DataStore.put(KEY_READ_SIZE, value);
      })
  }

  /** 正文读完后的操作区：收藏 / 分享不用再滚回顶栏；字号三档直选 */
  @Builder
  footerActions() {
    Column() {
      Divider().color($r('app.color.divider')).margin({ top: 20, bottom: 16 })

      Row() {
        Row() {
          Image($r('app.media.checkmark_circle'))
            .width(17).height(17)
            .fillColor(this.faved ? Theme.onBrand() : Theme.colorOf(this.themeColor))
          Text(this.faved ? T('已收藏') : T('收藏'))
            .fontSize(13.5)
            .fontWeight(this.weight(true))
            .fontColor(this.faved ? Theme.onBrand() : Theme.colorOf(this.themeColor))
            .margin({ left: 6 })
        }
        .layoutWeight(1)
        .height(40)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.faved ? Theme.colorOf(this.themeColor) : Color.Transparent)
        .border({ width: 1, color: Theme.colorOf(this.themeColor) })
        .borderRadius(20)
        .onClick(() => { this.toggleFav(); })

        Column().width(10)

        Row() {
          Image($r('app.media.share'))
            .width(16).height(16)
            .fillColor($r('app.color.text_secondary'))
          Text(T('分享'))
            .fontSize(13.5)
            .fontWeight(this.weight(true))
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 6 })
        }
        .layoutWeight(1)
        .height(40)
        .justifyContent(FlexAlign.Center)
        .border({ width: 1, color: GlassMaterial.borderColor() })
        .borderRadius(20)
        .onClick(() => { this.shareNews(); })
      }
      .width('100%')

      Row() {
        Text(T('阅读字号'))
          .fontSize(12.5)
          .fontColor(this.gray())
          .layoutWeight(1)
        this.sizeChip(T('小'), 'small')
        this.sizeChip(T('标准'), 'normal')
        this.sizeChip(T('大'), 'large')
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 18 })
    }
    .width('100%')
  }

  /** 相关阅读：同栏目最新几条，点进去在当前页换内容 */
  @Builder
  relatedBlock() {
    Column() {
      Row() {
        Column()
          .width(3).height(15).borderRadius(2)
          .backgroundColor(Theme.colorOf(this.themeColor))
        Text(T('相关阅读'))
          .fontSize(15)
          .fontWeight(this.weight(true))
          .fontColor($r('app.color.text_primary'))
          .margin({ left: 8 })
        Blank()
        Text(T('同栏目'))
          .fontSize(11)
          .fontColor(this.gray())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 20, bottom: 4 })

      ForEach(this.related, (it: NewsItem, i: number) => {
        Row() {
          Text(`${i + 1}`)
            .fontSize(11)
            .fontWeight(this.weight(true))
            .fontColor(Theme.colorOf(this.themeColor))
            .width(18)
            .textAlign(TextAlign.Center)
            .margin({ top: 2 })
          Column() {
            Text(it.title)
              .fontSize(13.5)
              .lineHeight(20)
              .fontColor($r('app.color.text_primary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            if (it.date.length > 0) {
              Text(it.date)
                .fontSize(10.5)
                .fontColor(this.gray())
                .margin({ top: 3 })
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          .margin({ left: 6 })
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .padding({ top: 9, bottom: 9 })
        .clickEffect({ level: ClickEffectLevel.LIGHT })
        .onClick(() => { this.openRelated(it); })
      }, (it: NewsItem) => `rel_${it.url}`)
    }
    .width('100%')
  }

  /** 全屏图片预览：黑底、捏合缩放、单击关闭、多图左右切换 */
  @Builder
  previewOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%').height('100%')
        .backgroundColor('#000000')
        .onClick(() => { this.showPreview = false; })

      if (this.previewPm() !== null) {
        Image(this.previewPm() as image.PixelMap)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .scale({ x: this.previewScale, y: this.previewScale })
          .gesture(
            PinchGesture({ fingers: 2 })
              .onActionUpdate((e: GestureEvent) => {
                const s: number = this.previewScale * (1 + (e.scale - 1) * 0.12);
                this.previewScale = Math.min(4, Math.max(1, s));
              })
          )
          .onClick(() => { this.showPreview = false; })
      }

      // 顶部：页码 + 关闭
      Row() {
        Text(`${this.previewIdx + 1} / ${this.imgUrls.length}`)
          .fontSize(12)
          .fontColor('rgba(255,255,255,0.92)')
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .backgroundColor('rgba(255,255,255,0.16)')
          .borderRadius(11)
        Blank()
        Text(T('关闭'))
          .fontSize(13)
          .fontColor(Color.White)
          .padding({ left: 14, right: 14, top: 7, bottom: 7 })
          .backgroundColor('rgba(255,255,255,0.18)')
          .borderRadius(16)
          .onClick(() => { this.showPreview = false; })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
      .position({ x: 0, y: 0 })

      // 左右切换（只在还有已就绪的相邻图时出现）
      Row() {
        if (this.hasStep(-1)) {
          // 用 SVG 箭头而不是 '‹' 字形：字形自带基线偏移，在 42vp 圆里永远偏下几像素
          Stack() {
            Image($r('app.media.chevron_left'))
              .width(16)
              .height(16)
              .fillColor(Color.White)
          }
          .width(42).height(42)
          .borderRadius(21)
          .backgroundColor('rgba(255,255,255,0.18)')
          .border({ width: 1, color: 'rgba(255,255,255,0.22)' })
          .accessibilityText(T('上一张'))
          .onClick(() => { this.stepPreview(-1); })
        }
        Blank().layoutWeight(1)
        if (this.hasStep(1)) {
          Stack() {
            Image($r('app.media.chevron_right'))
              .width(16)
              .height(16)
              .fillColor(Color.White)
          }
          .width(42).height(42)
          .borderRadius(21)
          .backgroundColor('rgba(255,255,255,0.18)')
          .border({ width: 1, color: 'rgba(255,255,255,0.22)' })
          .accessibilityText(T('下一张'))
          .onClick(() => { this.stepPreview(1); })
        }
      }
      .width('100%')
      .padding({ left: 12, right: 12 })
    }
    .width('100%')
    .height('100%')
  }

  /**
   * 正文最大阅读宽度（vp）；返回 '100%' 表示不限制。
   * 阅读页与列表页不同：一行文字超过约 40 个汉字后，视线回扫的成本会明显上升，
   * 所以 PC/智慧屏这类超宽窗口上把正文收窄居中，顶栏与背景仍满宽。
   * 注意图片高度是按实测宽度换算的（bodyW），收窄后图片会同步缩小，不会留白。
   */
  private readCap(): Length {
    // 必须真读一次订阅值：DeviceForm 的静态值不在响应式依赖图里，
    // 只调 contentMaxWidth() 的话，拖动窗口改档位后本页不会重排（收窄/放开都不生效）。
    const s: string = this.uiSizeClass;
    const cap: number = DeviceForm.contentMaxWidth();
    return cap > 0 ? cap : '100%';
  }

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.TopStart }) {
        // 底层壁纸填充：透出全局壁纸，无壁纸时页面底色兜底
        WallpaperFill()
        Column() {
          ImmersiveShift({ shiftH: this.getUIContext().px2vp(this.topInsetPx) + 60, shiftZ: 2 }) {
            this.topBar()
          }

          if (this.loading) {
            Column() {
              LoadingProgress().width(32).height(32).color(Theme.colorOf(this.themeColor))
              Text(T('正在加载新闻…'))
                .fontSize(12).fontColor(this.gray()).margin({ top: 10 })
            }
            .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
          } else if (this.detail === null) {
            Column() {
              Text(this.errorMsg.length > 0 ? this.errorMsg : T('加载失败'))
                .fontSize(14).fontColor(this.gray())
              Text(T('重试'))
                .fontSize(13)
                .fontColor(Theme.colorOf(this.themeColor))
                .margin({ top: 12 })
                .padding({ left: 16, right: 16, top: 6, bottom: 6 })
                .border({ width: 1, color: Theme.colorOf(this.themeColor) })
                .borderRadius(14)
                .onClick(() => { this.loadData(); })
            }
            .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
          } else {
            Refresh({ refreshing: $$this.refreshing }) {
              Scroll(this.scrollCtl) {
                Column() {
                  // 顶栏让位（悬浮顶栏之下才开始正文卡片）
                  Column()
                    .width('100%')
                    .height(this.getUIContext().px2vp(this.topInsetPx) + 60)

                  MaterialCard({
                    cardRadius: 16,
                    cardPadding: 16,
                    cardMargin: { left: 14, right: 14, bottom: 24 },
                    cardAlignItems: ItemAlign.Start,
                    // 整篇正文都在这张卡里：按住正文拖动时 LIGHT 按压会把整页缩到 0.95，
                    // 阅读时像"被吸一下"。关掉（其它页面的卡片仍保留默认的按压缩放）
                    cardClickEffect: false,
                    cardBg: $r('app.color.bg_card'),
                    cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
                    cardBorderW: GlassMaterial.borderWidth(),
                    cardBorderC: GlassMaterial.borderColor()
                  }) {
                    Column() {
                      Text(this.detail.title.length > 0 ? this.detail.title : T('新闻'))
                        .fontSize(21)
                        .lineHeight(31)
                        .fontWeight(this.weight(true))
                        .fontColor($r('app.color.text_primary'))
                        .width('100%')

                      this.metaRow()
                      Divider().color($r('app.color.divider')).margin({ top: 12, bottom: 6 })

                      // 正文解析不出块（正文是 iframe / PDF 直链 / 模板改版）时的兜底出口
                      if (this.detail.blocks.length === 0) {
                        Text(T('这篇内容无法直接排版显示，可在网页版中查看原文'))
                          .fontSize(14).width('100%').margin({ top: 10, bottom: 14 })
                          .fontColor(this.gray())
                      } else {
                        this.bodyBlocks()
                      }

                      // 编辑 / 审核人
                      if (this.detail.editor.length > 0) {
                        Divider().color($r('app.color.divider')).margin({ top: 16, bottom: 12 })
                        Text(this.detail.editor)
                          .fontSize(12).fontColor(this.gray()).width('100%')
                      }

                      // 读完即操作：收藏 / 分享 / 字号，不用滚回顶栏
                      this.footerActions()

                      // 相关阅读：读完这一篇自然想看下一篇
                      if (this.related.length > 0) {
                        Divider().color($r('app.color.divider')).margin({ top: 16 })
                        this.relatedBlock()
                      }

                      // 原文出口常驻：排版有损（图表 / 附件 / 富媒体）时用户永远有路可走
                      Divider().color($r('app.color.divider')).margin({ top: 18, bottom: 14 })
                      Row() {
                        Text(T('在网页版中查看原文'))
                          .fontSize(13)
                          .fontColor(Theme.colorOf(this.themeColor))
                        Blank()
                        Image($r('app.media.chevron_right'))
                          .width(12)
                          .height(12)
                          .fillColor(Theme.colorOf(this.themeColor))
                      }
                      .width('100%')
                      .onClick(() => { this.openWebOriginal(); })

                      Column().height(8)
                    }
                    .width('100%')
                    .alignItems(HorizontalAlign.Start)
                    // 实测正文可用宽度：图片高度按它换算比例，硬编码 330 在宽屏/平板上会留白
                    .onAreaChange((_o: Area, n: Area) => {
                      const w: number = n.width as number;
                      if (w > 0 && Math.abs(w - this.bodyW) > 1) {
                        this.bodyW = w;
                      }
                    })
                  }
                  Column().height(this.getUIContext().px2vp(this.bottomInsetPx) + 24)
                }
                .width('100%')
                // 内容实测高：阅读进度的分母是「内容高 - 视口高」，图片陆续加载完会不断变化
                .onAreaChange((_o: Area, n: Area) => {
                  this.contentH = n.height as number;
                })
              }
              .width('100%').layoutWeight(1).scrollBar(BarState.Off)
              // 大屏阅读宽：PC 全屏 2560 宽时正文一行横跨两千多像素，看完一行要回头找下一行。
              // 只约束正文滚动区（顶栏仍满宽），父级 Column 默认居中，于是自动收窄居中。
              .constraintSize({ maxWidth: this.readCap() })
              .edgeEffect(EdgeEffect.Spring)
              .onDidScroll((offset: number, _state: ScrollState) => {
                this.updateProgress();
                // 沉浸：顶栏跟着正文滑走（key 唯一，二级页之间互跳时必须分开）
                NavImmersive.onScrollStep(offset);
              })
              .onScrollStop(() => { NavImmersive.onScrollStop(); })
              .onReachStart(() => { NavImmersive.revealFromEdge(); })
              .onAreaChange((_o: Area, n: Area) => {
                this.viewH = n.height as number;
              })
            }
            .width('100%').height('100%')
            .onRefreshing(() => { this.refreshData(); })
          }
        }
        .width('100%').height('100%')
        .backgroundColor(Color.Transparent)

        // 回到顶部：正文过半才出现，长文里最能救人的一个按钮（显隐由组件自己订阅，见 BackTopButton）
        BackTopButton({
          onTap: (): void => {
            this.scrollToTop();
          }
        })
      }
      .width('100%')
      .height('100%')
      .bindContentCover($$this.showPreview, this.previewOverlay(), {
        modalTransition: ModalTransition.DEFAULT
      })
    }
    .backgroundColor($r('app.color.bg_page'))
    .hideTitleBar(true)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
    .width('100%').height('100%')
  }
}
