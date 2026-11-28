/**
 * 南医新闻 — 四大板块新闻列表（各自独立懒加载）
 * 点击 → NavPathStack 跳转 NewsDetailPage
 */
import { Anim } from '../common/Anim';
import { SheetUtil } from '../common/SheetUtil';
import { image } from '@kit.ImageKit';
import { webview } from '@kit.ArkWeb';
import { promptAction, mediaquery } from '@kit.ArkUI';
import { ResponsiveUtil } from '../common/ResponsiveUtil';
import { Theme } from '../common/ThemeUtil';
import { WallpaperTone } from '../common/WallpaperTone';
import { Immersive } from './common/Immersive';
import { ImmersiveShift } from './common/ImmersiveShift';
import { Interact } from './common/Interact';
import { DeviceForm } from '../common/DeviceForm';
import { NavImmersive } from '../common/NavImmersive';
import { GlassMaterial } from '../common/GlassMaterial';
import { AppState } from '../common/AppState';
import { DataStore } from '../common/DataStore';
import { Const } from '../common/Constants';
import { NewsApi, NewsItem } from '../api/NewsApi';
import { NetState } from '../common/NetState';
import { LogStore } from '../common/LogStore';
import { JwApi } from '../api/JwApi';
// 沉浸光感：顶栏自绘按钮走 MaterialButton（常驻材质），分类标签用 btnTint 保留选中态，
// 半模态弹窗内容走 MaterialSheetPanel（WebSurface/Web 内容弹窗例外，保持 bg_page 不透底）
import { MaterialButton } from './common/MaterialButton';
import { MaterialSheetPanel } from './common/MaterialCard';
import { MaterialCardLayer } from './common/MaterialCarrier';
import { materialAvailable, sheetBlurStyle } from '../common/SystemMaterial';
import { AppearanceStore } from '../common/AppearanceStore';
import { T } from '../common/I18n';

/** 官网直达入口条目 */
interface QuickLink {
  key: string;
  label: string;
  url: string;
}

/** 功能浏览模式虚拟新闻条目（中性示例数据，不联网） */
function mockNews(prefix: string, idx: number, title: string): NewsItem {
  const it: NewsItem = new NewsItem();
  it.title = title;
  it.date = idx <= 2 ? '2026-09-25' : (idx <= 5 ? '2026-09-24' : '2026-09-23');
  // 唯一假 URL 仅作 ForEach key 使用，详情入口已拦截不会真实打开
  it.url = `mock://njmu-news/${prefix}/${idx}`;
  return it;
}

/** 功能浏览模式虚拟新闻数据：4 板块各 8 条（要闻/综合/科研/媒体） */
const MOCK_NEWS: NewsItem[][] = [
  [
    mockNews('yw', 1, '示例新闻：学校召开新学期工作部署会议'),
    mockNews('yw', 2, '示例新闻：学校举行秋季学期开学典礼'),
    mockNews('yw', 3, '示例新闻：校领导带队开展校园安全检查'),
    mockNews('yw', 4, '示例新闻：学校召开人才工作会议'),
    mockNews('yw', 5, '示例新闻：我校与多家单位签署合作协议'),
    mockNews('yw', 6, '示例新闻：学校举办教师节表彰大会'),
    mockNews('yw', 7, '示例新闻：本科教育教学审核评估动员会召开'),
    mockNews('yw', 8, '示例新闻：校领导走访慰问一线教职工'),
  ],
  [
    mockNews('zh', 1, '示例新闻：校园文化艺术节拉开帷幕'),
    mockNews('zh', 2, '示例新闻：学生社团招新活动顺利举行'),
    mockNews('zh', 3, '示例新闻：志愿服务队开展社区服务活动'),
    mockNews('zh', 4, '示例新闻：校园歌手大赛圆满落幕'),
    mockNews('zh', 5, '示例新闻：运动会各项赛事有序进行'),
    mockNews('zh', 6, '示例新闻：图书馆举办读书分享会'),
    mockNews('zh', 7, '示例新闻：创新创业大赛校内选拔结束'),
    mockNews('zh', 8, '示例新闻：食堂满意度调查活动开展'),
  ],
  [
    mockNews('ky', 1, '示例新闻：科研团队在核心期刊发表研究成果'),
    mockNews('ky', 2, '示例新闻：重点实验室顺利通过年度评估'),
    mockNews('ky', 3, '示例新闻：我校获多项自然科学基金立项'),
    mockNews('ky', 4, '示例新闻：研究生学术论坛成功举行'),
    mockNews('ky', 5, '示例新闻：科研平台开放共享仪式举行'),
    mockNews('ky', 6, '示例新闻：校企联合实验室揭牌成立'),
    mockNews('ky', 7, '示例新闻：学术报告周活动安排发布'),
    mockNews('ky', 8, '示例新闻：科研成果转化项目集中签约'),
  ],
  [
    mockNews('mt', 1, '示例新闻：媒体报道我校教育教学改革'),
    mockNews('mt', 2, '示例新闻：媒体聚焦校园文化建设'),
    mockNews('mt', 3, '示例新闻：多家媒体探访实验实训基地'),
    mockNews('mt', 4, '示例新闻：我校师生事迹获媒体关注'),
    mockNews('mt', 5, '示例新闻：媒体报道毕业生就业工作'),
    mockNews('mt', 6, '示例新闻：社会实践团队事迹获报道'),
    mockNews('mt', 7, '示例新闻：媒体关注智慧校园建设'),
    mockNews('mt', 8, '示例新闻：媒体专访优秀校友代表'),
  ],
];

/**
 * 顶栏三行的高度（vp）—— 列表让位、壳位移量、底衬定位全部读这几个常量，改尺寸只动这里。
 *
 * 2.10.16 重构后的结构（自上而下）：
 *   品牌行 58（标题 + 英文小标 + 搜索胶囊 + 设置）
 *   快捷行 36（官网直达等 5 个胶囊，可横滑）
 *   板块行 46（要闻/综合/科研/媒体/收藏，可横滑，选中态玻璃胶囊）
 * 三行合计 140，比旧版（60+34+44=138）只多 2vp，但视觉上多了「品牌」这一层。
 */
const TITLE_H: number = 58;
const QUICK_BAR_H: number = 36;
const TAB_BAR_H: number = 46;

/** 骨架行的固定下标（提到模块级：放在 build 里的数组字面量每次都会新建，让 diff 白跑） */
const SKEL_ROWS: number[] = [0, 1, 2, 3, 4];

/**
 * 资讯各板块「首屏」缓存键。
 *
 * 改前资讯是全应用**唯一完全没有本地缓存**的数据页：断网进资讯 Tab，四个板块齐刷刷
 * 显示「加载失败，请检查网络」，已经在线的历史一条都看不到。资讯是外部站点的公开列表，
 * 缓存首屏 10 条既没有隐私问题，也让"完全离线可读"这件事真正成立。
 *
 * 只缓存首屏：翻页是低频行为，缓存第 2 页之后的收益远小于维护成本。
 */
const KEY_NEWS_CACHE: string = 'cache_news_first_v1';

/** 资讯首屏缓存体（JSON.parse 需要一个具名类型，ArkTS 不允许 any） */
class NewsCacheBlob {
  /** 落盘时刻（毫秒） */
  at: number = 0;
  /** 四个板块各自的首屏 10 条 */
  lists: NewsItem[][] = [[], [], [], []];
}
const SKEL_MORE: number[] = [0, 1];

/** 背景大卡片滚动偏移的 AppStorage 键：只有卡片组件订阅它，列表页不订阅 */
const KEY_BG_OFF: string = 'newsBgOffY';
/**
 * 「顶栏已离开顶部」的 AppStorage 键（独立组件 `NewsHeadTint` 订阅）。
 *
 * 和 `KEY_BG_OFF` 同一个理由：这个布尔随滚动跨 12vp 翻转，若写成页面 `@State`，
 * 每开始/结束一次滚动就要把整页（顶栏 + Tabs + 几十行新闻）重建两遍。
 * 收进 AppStorage 后，滚动期间页面零重建，只有那两个装饰层换一次透明度。
 */
const KEY_HEAD_SCROLLED: string = 'newsHeadScrolled';
/**
 * 「回到顶部」显隐的 AppStorage 键（独立组件订阅）。
 * 不用页面 @State：这个值随滚动跨阈值翻转，写在页面状态上会把 1600 行的页
 * 连同 Tabs 里所有板块列表一起重建 —— 与 `KEY_BG_OFF` 同一个理由。
 */
const KEY_NEWS_BACK_TOP: string = 'newsListBackTop';
/** 列表滚过这么远才给「回到顶部」（约一屏半，短列表不需要这个按钮） */
const BACK_TOP_AT: number = 720;
/** 顶栏让位高度以外，卡片顶部再留一点，避免材质边线贴着顶栏 */
const BG_TOP_GAP: number = 56;

/** 首条大图卡底部压暗渐变：白字标题压在任何一张图上都保持可读 */
const HEADLINE_FADE: [ResourceColor, number][] = [
  ['#00000000', 0.0], ['#00000000', 0.36], ['#C2000000', 1.0]
];

/**
 * 内容背景大卡片（新闻设置可关）。
 *
 * 独立成组件是关键：滚动跟随原来写的是页面的 @State，等于列表每滚一帧
 * 就把「顶栏 + 快捷栏 + 板块栏 + Tabs + 全部新闻行」重建一遍。
 * 改成订阅 AppStorage 里的偏移后，滚动只重建这一张卡片（布局尺寸恒定，
 * 变化只走 translate，不触发布局重排）。
 */
@Component
struct NewsBgCard {
  @StorageProp('newsBgOffY') offY: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 根容器实测宽/高（vp） */
  @Prop cardW: number = 0;
  @Prop cardH: number = 0;
  /** 顶栏让位高度（vp） */
  @Prop topPad: number = 0;

  build() {
    Column() {
      // 顶部占位恒定：把材质区顶边让到顶栏下方（占位不随滚动变化——跟随靠整卡平移）
      Row().width('100%').height(this.topPad)
      Stack({ alignContent: Alignment.TopStart }) {
        if (materialAvailable()) {
          // layerForce: true 常驻（用户要求：新闻页光感不可关闭）
          MaterialCardLayer({ layerRadius: 18, layerShadow: false, layerForce: true })
        }
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(materialAvailable() ? Color.Transparent
            : GlassMaterial.cardBg($r('app.color.bg_card'), this.isDarkMode))
          .backgroundBlurStyle(materialAvailable() ? BlurStyle.NONE : GlassMaterial.cardBlur())
          .border({
            width: materialAvailable() ? 0 : GlassMaterial.cardBorderWidth(),
            color: GlassMaterial.borderColor()
          })
          .clip(true)
      }
      .width('100%')
      .layoutWeight(1)
    }
    // 宽度加大直接超出屏幕（用户要求）：卡片宽 = 屏宽实测 + 32，translate x=-16 纯绘制左移
    .width(this.cardW > 0 ? this.cardW + 32 : '100%')
    // 恒定高度：跟随全程布局尺寸不变（材质层不重排不重采样，滚动零重排开销）
    .height(this.cardH > 0 ? this.cardH + this.topPad : '100%')
    .translate({ x: -16, y: -this.offY })
    .hitTestBehavior(HitTestMode.None)
  }
}

/**
 * 顶栏「滚动加深 + 底部发丝线」两个装饰层（订阅式小件）。
 *
 * 为什么单独成组件：这两层只在列表离开顶部时显隐，而「离开顶部」这个布尔
 * 在每次滚动的起点/终点各翻转一次。写在页面 `@State` 上就是每滑一次重建两遍整页
 * （顶栏 + Tabs + 全部新闻行）—— 那是列表滚动掉帧的经典来源。
 * 收进这里以后，滚动期间页面零重建，只重建这两个恒定尺寸的装饰层。
 */
@Component
struct NewsHeadTint {
  @StorageProp('newsHeadScrolled') scrolled: boolean = false;
  /** 「透明无色」顶栏样式：用户要的是完全无底色，滚一下又冒出主题色等于偷偷加回来 */
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('themeColor') themeColor: string = 'green';
  /**
   * 界面语言版本号：切换语言后自增，订阅它即可重建本组件。
   *
   * 本组件自己算日期标签（`今天` / `昨天` / `{0} 天前`），父页不会把这三个字传进来，
   * 所以父页重建也带不动它 —— 缺这一行就是「切到 English 后新闻页顶部仍是『今天』」。
   */
  @StorageProp('langRev') langRev: number = 0;
  /** 装饰层高度 = 顶栏整块高度（vp） */
  @Prop tintH: number = 0;

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 滚动加深：竖向主题色 0.22 → 0，给「栏浮在内容之上」一点托底
      Column()
        .width('100%')
        .height(this.tintH)
        .linearGradient({
          angle: 180,
          colors: [[Theme.rgba(Theme.colorOf(this.themeColor), 0.22), 0],
            [Theme.rgba(Theme.colorOf(this.themeColor), 0), 1]]
        })
        .opacity((this.scrolled && this.barStyle !== 'clear') ? 1 : 0)
        .animation(Anim.FADE)
      // 底部发丝线：中间实、两端虚，胶囊行与正文交界处立刻分出层次
      Column()
        .width('100%')
        .height(1)
        .position({ x: 0, y: this.tintH - 1 })
        .linearGradient({
          angle: 90,
          colors: [[Theme.rgba(Theme.colorOf(this.themeColor), 0), 0],
            [Theme.rgba(Theme.colorOf(this.themeColor), 0.45), 0.5],
            [Theme.rgba(Theme.colorOf(this.themeColor), 0), 1]]
        })
        .opacity((this.scrolled && this.barStyle !== 'clear') ? 1 : 0)
        .animation(Anim.FADE)
    }
    .width('100%')
    .height(this.tintH)
    .hitTestBehavior(HitTestMode.None)
    .accessibilityLevel('no')
  }
}

/** 列表日期相对化：今天 / 昨天 / N 天前，超过一周或跨年回落到原始日期 */
function relDate(d: string): string {
  if (d.length < 10) {
    return d;
  }
  const y: number = Number.parseInt(d.substring(0, 4), 10);
  const m: number = Number.parseInt(d.substring(5, 7), 10);
  const day: number = Number.parseInt(d.substring(8, 10), 10);
  if (Number.isNaN(y) || Number.isNaN(m) || Number.isNaN(day)) {
    return d;
  }
  const now: Date = new Date();
  const that: number = new Date(y, m - 1, day).getTime();
  const today: number = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
  const diff: number = Math.round((today - that) / 86400000);
  if (diff === 0) {
    return T('今天');
  }
  if (diff === 1) {
    return T('昨天');
  }
  if (diff > 1 && diff < 7) {
    return T('{0} 天前').replace('{0}', `${diff}`);
  }
  // 同年只显示月-日，跨年补全年份
  return y === now.getFullYear() ? d.substring(5) : d;
}

/**
 * 新闻列表的 `LazyForEach` 数据源。
 *
 * ── 为什么必须换掉 ForEach（2026-11-05）──
 * `ForEach` 在**一次构建里把所有条目全部实例化**：翻到第 8 页时列表已有 80 条，
 * 此后每次 `lists[index]` 赋值（加载更多 / 下拉刷新 / 切板块）都要把这 80 个
 * `NewsRow` 连同缩略图、渐变文字、焦点框整体 diff 一遍。表现就是「滑到底、
 * 加载更多的那一下卡一下」，而且**滑得越久越卡**——节点只增不减，
 * 已滚出屏幕的行仍然占着位图与渲染节点。
 *
 * `LazyForEach` 只创建「可视区 + cachedCount」的那十几个节点，滚出去的会被回收，
 * `NewsRow.aboutToDisappear` 随之把缩略图放掉。
 *
 * ⚠ 两个必须记住的点：
 *  1. **数据变化要显式通知**：改 `lists` 本身不会让 `LazyForEach` 知道任何事，
 *     每个写入点后面都得跟一次 `syncSource()`（见各处的调用）；
 *  2. **节点会被复用**：所以 `NewsRow.aboutToAppear` 每次都要把 `disposed` 复位，
 *     否则复用的行永远不再加载缩略图，一滑就满屏占位图。
 */
class NewsSource implements IDataSource {
  private items: NewsItem[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): NewsItem {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const pos: number = this.listeners.indexOf(listener);
    if (pos >= 0) {
      this.listeners.splice(pos, 1);
    }
  }

  /**
   * 与页面状态对账（调用方不必区分首屏 / 追加 / 刷新）：
   *  - 变短或等长 → 内容被整体替换，全量重载；
   *  - 变长 → 只对新增的尾部逐个 `onDataAdd`，已渲染的行一个都不动。
   */
  sync(next: NewsItem[]): void {
    const oldLen: number = this.items.length;
    if (next.length <= oldLen) {
      if (next.length === 0 && oldLen === 0) {
        return;
      }
      this.items = next.slice();
      this.notifyReload();
      return;
    }
    this.items = next.slice();
    for (let i: number = oldLen; i < next.length; i++) {
      for (let k: number = 0; k < this.listeners.length; k++) {
        this.listeners[k].onDataAdd(i);
      }
    }
  }

  private notifyReload(): void {
    for (let k: number = 0; k < this.listeners.length; k++) {
      this.listeners[k].onDataReloaded();
    }
  }
}

/**
 * 多列网格「行起始下标」的 `LazyForEach` 数据源。
 *
 * 多列模式下每个 `ListItem` 是一整行（内含 2~3 条新闻），行数 = 条数 ÷ 列数。
 * 换掉 `ForEach` 的理由与 `NewsSource` 相同：平板/PC 上翻几页之后同样是几十行一起构建。
 * ⚠ 行起始下标由「条数 + 列数 + 是否有通栏头条」共同决定，三者任一变化都要重算并
 *   重新下发（见 `syncSource` 与 `applyLayout`）。
 */
class IndexSource implements IDataSource {
  private items: number[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): number {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const pos: number = this.listeners.indexOf(listener);
    if (pos >= 0) {
      this.listeners.splice(pos, 1);
    }
  }

  /** 变长只补尾部；变短或重排（列数/头条变化）→ 全量重载 */
  sync(next: number[]): void {
    const oldLen: number = this.items.length;
    if (oldLen > 0 && next.length > oldLen && next[0] === this.items[0]) {
      this.items = next.slice();
      for (let i: number = oldLen; i < next.length; i++) {
        for (let k: number = 0; k < this.listeners.length; k++) {
          this.listeners[k].onDataAdd(i);
        }
      }
      return;
    }
    if (next.length === 0 && oldLen === 0) {
      return;
    }
    this.items = next.slice();
    for (let k: number = 0; k < this.listeners.length; k++) {
      this.listeners[k].onDataReloaded();
    }
  }
}

@Component
struct NewsRow {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @Prop item: NewsItem | null = null;
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 主题色订阅：缩略图占位图标（picture_damage / livephoto_slash）跟随主题色 */
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /**
   * 疏密档：矮屏（折叠内屏横屏约 400 高、手机横屏）每行收紧一点，
   * 阔直板 / 平板每行放宽一点。订阅它，窗口形状变化时本组件自行重排。
   */
  @StorageProp('uiDensity') uiDensity: string = 'normal';
  @Prop showThumb: boolean = true;
  /** 首条大图卡（仅竖屏第一行）：有图时用 16:9 大图 + 标题，无图自动退化成普通行 */
  @Prop featured: boolean = false;
  /** 调试联网开关：功能浏览模式下不抓缩略图（假地址抓不到） */
  @StorageProp('debugNetwork') debugNetwork: boolean = false;
  /** 缩略图加载失败标记（区分「失败」与「本来就没有图」两种占位） */
  @State thumbFailed: boolean = false;
  @State thumb: image.PixelMap | null = null;
  /** 鼠标悬停（仅电脑形态生效）：PC 上鼠标划过一行毫无回应，是很明显的"没适配" */
  @State hovered: boolean = false;
  private disposed: boolean = false;
  /** 缩略图延时抓取定时器（-1 = 没有待执行的） */
  private thumbTimer: number = -1;
  onTap: () => void = () => {};

  aboutToAppear(): void {
    // ⚠ `LazyForEach` 会**复用**行节点：上一次滚出屏幕时 aboutToDisappear 把 disposed
    //   置成了 true，这里不复位的话复用的行永远不再抓缩略图 —— 一滑就是满屏占位图。
    this.disposed = false;
    const it: NewsItem | null = this.item;
    if (!this.showThumb || it === null) {
      return;
    }
    // 功能浏览模式的假地址抓不到图：直接走「本来就没有图」占位，不要显示成加载失败
    if (JwApi.USE_MOCK && !this.debugNetwork) {
      return;
    }
    // 缓存命中（同一条已经在内存里）就直接出图，不用等
    if (it.thumb.length > 0) {
      this.loadThumb(it.thumb);
      return;
    }
    if (it.url.length === 0) {
      return;
    }
    /*
     * 停 150ms 再去抓图 —— **这是新闻列表卡顿的主要来源**。
     *
     * 列表里没有首图地址的行，要「抓一次详情页 HTML → 正则抠出图片地址 → 再下载解码」，
     * 一次快滑会创建几十个行实例，每行 aboutToAppear 立刻发一个完整页面请求，
     * 主线程被解码和 DOM 正则挤满，滑动手感直接掉到个位数帧。
     * 延时之后，飞过去没停住的行根本不会发请求（滚出屏幕时被 clearTimeout 取消），
     * 真正停下来的行 150ms 后照常出图，肉眼几乎无感。
     */
    this.thumbTimer = setTimeout(() => {
      this.thumbTimer = -1;
      if (this.disposed) {
        return;
      }
      NewsApi.thumbFor(it.url).then((u: string) => {
        if (u.length > 0) {
          this.loadThumb(u);
        } else {
          this.thumbFailed = true;
        }
      }).catch(() => {
        this.thumbFailed = true;
      });
    }, 150);
  }

  aboutToDisappear(): void {
    this.disposed = true;
    if (this.thumbTimer !== -1) {
      clearTimeout(this.thumbTimer);
      this.thumbTimer = -1;
    }
  }

  /**
   * 缩略图解码目标宽度（px）。
   *
   * 列表行里的图只有 100×75vp，头条大图也就整屏宽；而原图常常 1200px 以上。
   * 按原尺寸解码时单张位图 3~4MB，列表一次保留十几行就是几十 MB，
   * GC 一跑就掉帧 —— 这是「越滑越卡」最主要的一块。这里按显示宽度 ×1.15 解码。
   */
  private thumbPx(): number {
    try {
      const w: number = this.featured ? this.getUIContext().vp2px(400) : this.getUIContext().vp2px(100);
      return Math.round(w * 1.15);
    } catch (e) {
      // 取不到 UIContext（极少数时序）：回落到保守值，宁可糊一点也不炸内存
      return this.featured ? 1100 : 320;
    }
  }

  private loadThumb(url: string): void {
    NewsApi.fetchImage(url, this.thumbPx()).then((pm: image.PixelMap) => {
      if (!this.disposed) {
        this.thumb = pm;
      }
    }).catch(() => {
      if (!this.disposed) {
        this.thumbFailed = true;
      }
    });
  }

  /** 今天发的新闻：日期用主题色标出来，扫列表时比一排灰日期更容易被看见 */
  private isToday(): boolean {
    if (this.item === null || this.item.date.length < 10) {
      return false;
    }
    const now: Date = new Date();
    const m: number = now.getMonth() + 1;
    const d: number = now.getDate();
    const today: string =
      `${now.getFullYear()}-${m < 10 ? '0' : ''}${m}-${d < 10 ? '0' : ''}${d}`;
    return this.item.date.substring(0, 10) === today;
  }

  /** 无图 / 加载失败时的占位块 */  @Builder
  thumbPlaceholder(w: number, h: number) {
    Column() {
      Image($r(this.thumbFailed ? 'app.media.picture_damage' : 'app.media.livephoto_slash'))
        .width(w > 80 ? 26 : 24)
        .height(w > 80 ? 26 : 24)
        .fillColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.55))
    }
    .width(w).height(h).borderRadius(12)
    .backgroundColor($r('app.color.bg_chip'))
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** 日期颜色：今天用主题色标出，其余跟随壁纸亮度 */
  private dateColor(): ResourceColor {
    return this.isToday() ? Theme.colorOf(this.themeColor)
      : WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode);
  }

  build() {
    // 首条大图卡：图片通栏 + 底部压暗 + 白字标题压图，作为整屏列表的"头条"。
    // 关键：图还没下载完时也占住同样的高度（灰底 + 转圈），否则图片一到，
    // 下面十几行新闻会整体往下跳一次。真的没有封面图（thumbFailed）才退回普通行。
    if (this.featured && this.item !== null && this.showThumb && !this.thumbFailed) {
      Stack({ alignContent: Alignment.BottomStart }) {
        if (this.thumb !== null) {
          Image(this.thumb)
            .width('100%')
            .height(212)
            .objectFit(ImageFit.Cover)
        } else {
          Column() {
            LoadingProgress().width(22).height(22)
              .color(Theme.rgba(Theme.colorOf(this.themeColor), 0.7))
          }
          .width('100%')
          .height(212)
          .justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.bg_chip'))
        }
        // 压暗层：图片明暗不可控，没有这层白字在亮图上会糊成一片
        Column()
          .width('100%')
          .height(212)
          .linearGradient({ angle: 180, colors: HEADLINE_FADE })
        Column() {
          Text(this.item.title)
            .fontSize(19)
            .lineHeight(27)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor(Color.White)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          Row() {
            Text(relDate(this.item.date))
              .fontSize(11)
              .fontColor('rgba(255,255,255,0.82)')
            Blank()
            Text(T('阅读 ›'))
              .fontSize(11)
              .fontColor('rgba(255,255,255,0.94)')
          }
          .width('100%')
          .margin({ top: 6 })
        }
        .width('100%')
        .padding({ left: 14, right: 14, bottom: 14 })
        .alignItems(HorizontalAlign.Start)
        // 头条角标
        Text(T('头条'))
          .fontSize(10)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor(Theme.onColor(Theme.colorOf(this.themeColor)))
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .backgroundColor(Theme.colorOf(this.themeColor))
          .borderRadius(7)
          .position({ x: 12, y: 12 })
      }
      .width('100%')
      .height(212)
      .borderRadius(14)
      .clip(true)
      .margin({ left: 16, right: 16, top: 12, bottom: 6 })
      .clickEffect({ level: ClickEffectLevel.LIGHT })
      .onClick(() => { this.onTap(); })
    } else {
      Row() {
        if (this.item !== null) {
          Column() {
            Text(this.item.title)
              // 智慧屏远距离观看：标题按 1.15 倍放大（Interact.tvText 在其它设备上原样返回）
              .fontSize(Interact.tvText(this.featured ? 16 : 15.5))
              .lineHeight(Interact.tvText(this.featured ? 24 : 23))
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor($r('app.color.text_primary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            // 元信息只留日期（带小日历图标）：原来右侧还有一句「阅读 ›」，
            // 十几行重复同一个词纯属噪音，省下的横向空间正好让标题多容纳两三个字
            Row() {
              Image($r('app.media.calendar'))
                .width(11)
                .height(11)
                .fillColor(this.dateColor())
                .margin({ right: 4 })
              Text(relDate(this.item.date))
                .fontSize(11.5)
                .fontWeight(this.isToday() && this.fwMode === 'follow' ? FontWeight.Medium
                  : AppearanceStore.fontWeight(FontWeight.Normal))
                .fontColor(this.dateColor())
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .margin({ top: 9 })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          if (this.showThumb) {
            Column() {
              if (this.thumb !== null) {
                Image(this.thumb)
                  .width(100).height(75)
                  .borderRadius(12)
                  .objectFit(ImageFit.Cover)
              } else {
                this.thumbPlaceholder(100, 75)
              }
            }
            .margin({ left: 12 })
          } else {
            // 没有缩略图的板块（媒体南医）：行末补一个细箭头，说明这一行可以点进去
            Image($r('app.media.chevron_right'))
              .width(13)
              .height(13)
              .fillColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
              .margin({ left: 8 })
          }
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .padding({
        left: this.uiDensity === 'compact' ? 12 : (this.uiDensity === 'roomy' ? 20 : 16),
        right: this.uiDensity === 'compact' ? 12 : (this.uiDensity === 'roomy' ? 20 : 16),
        top: this.uiDensity === 'compact' ? 10 : (this.uiDensity === 'roomy' ? 16 : 14),
        bottom: this.uiDensity === 'compact' ? 10 : (this.uiDensity === 'roomy' ? 16 : 14)
      })
      .backgroundColor(Interact.hover(this.themeColor, this.isDarkMode, this.hovered))
      .clickEffect({ level: ClickEffectLevel.LIGHT })
      // 焦点框 + focusable：智慧屏上遥控器必须能落到每一行，否则列表只能看不能点
      .focusable(true)
      .focusOnTouch(false)
      .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
      .onHover((isHover: boolean) => {
        if (!Interact.trackHover()) {
          return;
        }
        this.hovered = isHover;
      })
      .onClick(() => { this.onTap(); })
    }
  }
}

/**
 * 顶栏搜索框。
 *
 * 独立组件而不是写在页面 build 里：输入内容原本是页面的 @State，
 * 每敲一个字都会让整页（顶栏 + 快捷栏 + 板块栏 + Tabs + 几十条新闻行）重建一遍，
 * 输入时列表会明显发涩。状态收到组件内部后，打字只重建这个胶囊。
 */
@Component
struct NewsSearchBox {
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  /**
   * 界面语言版本号：切换语言后自增，订阅它即可重建本组件。
   * 搜索框的 placeholder 与「清空」无障碍文案都是本组件内算的，
   * 不订阅就会出现「切语言后搜索框里还写着『搜索新闻』」。
   */
  @StorageProp('langRev') langRev: number = 0;
  @State kw: string = '';
  onSubmit: (kw: string) => void = () => {};

  private matOn(): boolean {
    return materialAvailable();
  }

  build() {
    Stack() {
      if (this.matOn()) {
        // layerForce: true 常驻（承载层内部缺省会判全局沉浸开关，开关关→无光感）
        MaterialCardLayer({ layerRadius: 16, layerShadow: false, layerForce: true })
      }
      Row() {
        Image($r('app.media.doc_text_badge_magnifyingglass'))
          .width(14)
          .height(14)
          .fillColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
          .margin({ left: 9 })
        TextInput({ text: this.kw, placeholder: T('搜索新闻') })
          .height(32)
          .enterKeyType(EnterKeyType.Done)
          .fontSize(13)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Regular : AppearanceStore.fontWeight(FontWeight.Regular))
          .caretStyle({ color: $r('sys.color.font_emphasize') })
          .type(InputType.Normal)
          .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
          .placeholderColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
          .backgroundColor(Color.Transparent)
          .layoutWeight(1)
          .padding({ left: 6, right: 4 })
          .onChange((v: string) => { this.kw = v; })
          .onSubmit(() => { this.onSubmit(this.kw.trim()); })
        // 清除按钮：有输入才出现，省得为了重搜一路退格
        if (this.kw.length > 0) {
          Image($r('app.media.xmark'))
            .width(12)
            .height(12)
            .fillColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
            .padding({ left: 3, right: 3 })
            .margin({ left: 2, right: 6 })
            // 纯图标按钮：没有朗读名时读屏只会说「图像」，等于一个无标签的按钮
            .accessibilityText(T('清空'))
            .onClick(() => { this.kw = ''; })
        }
      }
      .width('100%')
      .padding({ left: 4, right: 4 })
      .backgroundColor(this.matOn() ? Color.Transparent
        : (this.isDarkMode ? 'rgba(255,255,255,0.16)' : 'rgba(255,255,255,0.24)'))
      .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, !this.matOn() && this.immersiveEffect))
      .borderRadius(16)
      .height(32)
    }
    .height(32)
    .width('100%')
  }
}

/**
 * 新闻列表「回到顶部」悬浮按钮。
 *
 * 独立组件订阅显隐：显隐状态随滚动跨阈值翻转，若放在页面的 `@State` 上，
 * 每次翻转都会重建 1600 行的 NewsPage（连同 Tabs 里所有板块的列表）——
 * 长列表里那一下卡顿就是在翻阈值时发生的。与详情页的 BackTopButton 同一套路。
 *
 * 位置刻意抬到悬浮底栏之上（bottomInset + 88）：底栏是悬浮层，压在按钮上就点不到了。
 * （底栏内容高 46 + 上下 padding 8，原生 bar 模式是 46 + 14；顶端距屏底最多 inset + 64，
 *   所以 88 起步仍有 24vp 空隙，两种底栏模式都不会压住。）
 *
 * 质感（2.10.15）：此前是 `bg_card` 纯实底 —— 在壁纸 + 深色下是一块突兀的白/黑圆点，
 * 与全站玻璃卡片完全不是一套语言。改为 GlassMaterial 玻璃面 + 磨砂 + 胶囊投影，
 * 图标取主题色（不是次要文字色：这是"操作"，不是"信息"）。
 */
@Component
struct NewsBackTop {
  // 订阅键**必须写字面量**（工程约定，见 GlassMaterial.KEY_GRAY_TICK 的注释：
  // @StorageProp 的参数不做常量求值，传常量在部分 API 版本上静默订阅不到）
  @StorageProp('newsListBackTop') on: boolean = false;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  /** 这两个订阅只负责让边框宽度/颜色跟着外观设置变 */
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  @StorageProp('glassStrength') glassStrength: number = 70;
  /** 玻璃面与磨砂随深浅色 / 沉浸开关（与其它悬浮按钮同一口径） */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 点击反馈：图标转一圈（360° 与 0° 视觉等价，收尾直接归零，不会看到回弹） */
  @State spin: number = 0;
  onTap: () => void = (): void => {
  };

  /** 点一下：图标转一圈作为"正在回卷"的反馈，同时把滚动交给页面 */
  private goTop(): void {
    this.getUIContext().animateTo({
      duration: 320,
      curve: Curve.FastOutSlowIn,
      onFinish: () => {
        // 归零不带动画：360° 与 0° 是同一角度，肉眼无差
        this.spin = 0;
      }
    }, () => {
      this.spin = 360;
    });
    this.onTap();
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (this.on) {
        Column() {
          Image($r('app.media.back_arrow'))
            .width(17)
            .height(17)
            .rotate({ angle: this.spin === 0 ? 90 : 90 + this.spin })
            .fillColor(Theme.colorOf(this.themeColor))
        }
        .width(42)
        .height(42)
        .borderRadius(21)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor(GlassMaterial.surface(this.isDarkMode))
        .backgroundBlurStyle(GlassMaterial.bgBlur(this.immersiveEffect))
        .border({ width: GlassMaterial.borderWidth(), color: GlassMaterial.borderColor() })
        .shadow(GlassMaterial.capsuleShadow())
        .margin({ right: 16, bottom: this.getUIContext().px2vp(this.bottomInsetPx) + 88 })
        .clickEffect({ level: ClickEffectLevel.LIGHT })
        .onClick(() => {
          this.goTop();
        })
        // 出现/消失用轻微位移 + 缩放，不做纯淡入：贴着底栏出现，纯淡入会像"凭空亮一块玻璃"
        .transition(TransitionEffect.OPACITY
          .combine(TransitionEffect.translate({ y: 12 }))
          .combine(TransitionEffect.scale({ x: 0.9, y: 0.9 }))
          .animation(Anim.FAST))
      }
    }
    .width('100%')
    .height('100%')
    // 透明：按钮能点，空白区不拦滚动
    .hitTestBehavior(HitTestMode.Transparent)
  }
}

@Component
export struct NewsPage {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  /** 壁纸亮度（顶栏文字自适应用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  /** 沉浸光感：标签胶囊磨砂背景随该开关（与其它按钮质感统一） */
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  /** 灰字覆盖响应（grayTextMode 变化时触发本页重渲染，取值经 GlassMaterial 读取） */
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  /** 灰字广播依赖登记：根容器 opacity 恒真表达式登记依赖，广播时本页重算灰字色 */
  @StorageProp('grayTick') grayTick: number = 0;
  /** 卡片材质响应（开关变化时触发本页重渲染） */
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /** 调试模式（AppStorage 响应式）：开启后功能浏览模式允许加载新闻 */
  @StorageProp('debugNetwork') @Watch('onDebugNetworkChanged') debugNetwork: boolean = false;
  /** 新闻设置面板显隐 */
  @State showNewsSetting: boolean = false;
  /** 是否获取封面缩略图（设置项，默认开） */
  @StorageProp('newsThumb') newsThumb: boolean = true;
  /** 内容背景大卡片（设置项，默认开）：顶栏下方延伸到屏幕底的材质大卡 */
  @StorageProp('newsBgCard') newsBgCard: boolean = true;
  /** 大卡片存活开关：false 时卸载大卡片分支，80ms 后重新挂载——强制重建组件树，材质随新节点重新下发（偶发不显示的恢复手段，用户要求） */
  @State bgCardAlive: boolean = true;
  @State currentTab: number = 0;
  @State showWeb: boolean = false;
  @State refreshing: boolean = false;
  /** 板块栏视口宽 / 胶囊内容总宽（onAreaChange 实测 vp 值）：内容窄于视口时居中、超宽时左对齐可滚。
   *  不用 minWidth '100%'——横向 Scroll 滚动方向无确定约束，百分比 minWidth 解析不可靠 */
  @State tabViewportW: number = 0;
  @State tabContentW: number = 0;
  /** 背景大卡片基准：根 Stack 实测宽/高（vp）——超屏宽 = 实测宽+32；高 = 卡片恒定高度基准（跟随全程尺寸不变，防每帧重排卡顿） */
  @State bgCardW: number = 0;
  @State bgCardH: number = 0;
  /**
   * 各板块大卡片的滚动偏移（vp，0=贴顶）。
   * 普通字段而不是 @State：真正驱动界面的那份偏移写在 AppStorage 里由 NewsBgCard 订阅，
   * 这里只负责"切板块时恢复上一次的位置"，不需要参与重建。
   */
  private bgOffsets: number[] = [0, 0, 0, 0, 0];
  /** 横屏两列的行起始下标缓存（数据源引用 + 布局标记一起作键） */
  private rowStarts: number[] = [];
  private rowStartsFor: NewsItem[] | null = null;
  /** rowStarts 的缓存附加键：列数 / 起始下标；任一变化都要重算分组 */
  private rowStartsCols: number = 0;
  private rowStartsFrom: number = 0;
  /** colSlots 的缓存（列槽位数组 + 产出它的列数） */
  private slotCache: number[] = [0];
  private slotCols: number = 1;
  /** 各板块 List 滚动控制器：onDidScroll 每帧读绝对偏移用（每板块独立实例，防绑定互相覆盖） */
  private listScrollers: Scroller[] = [
    new Scroller(), new Scroller(), new Scroller(), new Scroller(), new Scroller()
  ];
  /** 上次处理滚动的时间戳（节流用） */
  private lastScrollAt: number = 0;
  /** 「回到顶部」当前显隐（只在跨阈值时写广播，避免每帧写） */
  private backTopShown: boolean = false;
  /** 上一次写进 AppStorage 的卡片偏移：差不到 1vp 不写，省掉一次整卡重建 */
  private lastBgOut: number = -1;
  /**
   * 各板块列表的**绝对滚动位置**累加器（vp，0 = 贴顶）。
   *
   * 为什么需要它：`List.onDidScroll` 给的是**本帧位移量**，不是绝对位置
   * （SDK `OnScrollCallback`：`offset this frame did scroll`）。而视差大卡片和
   * 「回到顶部」都问「一共滚了多远」，所以在这里按增量累加。
   * 累加不会漂移：每帧位移之和恒等于总位移；越界回弹时钳到 0，
   * 回到顶部 / 下拉刷新时直接清零。
   */
  private listOff: number[] = [0, 0, 0, 0, 0];
  /** 每个板块的新闻列表 */
  @State lists: NewsItem[][] = [[], [], [], []];
  /**
   * 每个板块的 `LazyForEach` 数据源（只服务渲染；业务判断仍读 `lists`）。
   *
   * 普通字段而不是 `@State`：它不参与页面重建，也不该参与 —— 数据变化由
   * `NewsSource.sync()` 直接通知列表，比"页面重建 → 列表重建 → 全部行重建"省两级。
   */
  private sources: NewsSource[] = [new NewsSource(), new NewsSource(), new NewsSource(), new NewsSource()];
  /** 多列网格的行起始下标数据源（单列模式下不用，但保持同长便于统一同步） */
  private rowSources: IndexSource[] = [new IndexSource(), new IndexSource(), new IndexSource(), new IndexSource()];
  /** 每个板块的加载状态 */
  @State listLoading: boolean[] = [false, false, false, false];
  /** 每个板块当前已加载到的官方页页码（1 起） */
  @State pageIdx: number[] = [1, 1, 1, 1];
  /** 每个板块是否还有下一页 */
  @State hasMore: boolean[] = [true, true, true, true];
  /** 每个板块"加载更多"进行中 */
  @State loadingMore: boolean[] = [false, false, false, false];
  /** 官方页每页 14 条，展示每批 10 条后溢出的剩余（跨页补足，不漏新闻） */
  @State pendingMore: NewsItem[][] = [[], [], [], []];
  /** 各板块最近一次加载是否失败（区分「真没新闻」与「网络挂了」） */
  @State loadErr: boolean[] = [false, false, false, false];
  /** 网络状态：无网时空态换成离线口径，恢复网络时重拉当前板块 */
  @StorageProp('netOnline') @Watch('onNetBack') netOnline: boolean = true;
  /** 每个板块是否已加载过（懒加载去重） */
  private loadedTabs: boolean[] = [false, false, false, false];
  /** 真实新闻板块（用于 Tabs 内容，避免为"收藏"创建空 TabContent） */
  private newsTabs: string[] = [T('要闻'), T('综合'), T('科研'), T('媒体')];
  /** 板块栏标签（最后一项为"收藏"，与其它板块一致：点击或左右滑动均可进入） */
  private tabs: string[] = [T('要闻'), T('综合'), T('科研'), T('媒体'), T('收藏')];
  /** 收藏板块列表（本地读取，滑入该板块时刷新） */
  @State favs: NewsItem[] = [];
  /** 收藏变化信号（AppStorage）：详情页收藏/取消后即时刷新收藏板块 */
  @StorageProp('newsFavVersion') @Watch('onFavVersionChanged') newsFavVersion: number = 0;
  /** 板块切换控制器：自绘板块栏点击 / 列表滑动联动 Tabs 切页 */
  private tabsController: TabsController = new TabsController();
  controller: webview.WebviewController = new webview.WebviewController();
  /** 两列标记（平板横屏 / 平板竖屏 / 折叠屏展开 下每个板块新闻分两列） */
  @State isLandscape: boolean = false;
  /**
   * 列表是否已离开顶部（仅用于顶栏「滚动加深层」的显隐）。
   *
   * ⚠ 这里**只存布尔**，不存偏移量。存偏移量就等于每帧写一次 @State，
   * 本页会连 Tabs 和几十行 NewsRow 一起重建 —— 那正是「一滑就发涩」的老毛病。
   * 布尔只在越过阈值那一刻翻转，一次滑动最多两次重建。
   */
  private headScrolled: boolean = false;
  /** 窗口列数（DeviceForm 广播）：值变化时重算布局，不再只认「宽 + 横向」 */
  @StorageProp('uiColumns') @Watch('applyLayout') uiColumns: number = 1;
  /**
   * 窗口档位订阅（compact / medium / expanded / huge）。
   * 只用于「超宽窗口给列表加左右留白」——PC 全屏 2560 宽时，一行标题横跨两千多像素，
   * 目光回到下一行会丢掉位置。订阅而不是每次现算，切窗口宽度时才会重排。
   */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  private landscapeListener: mediaquery.MediaQueryListener | null = null;
  /** 窗口宽度断点监听（PC 窗口缩放时切换布局） */
  private wideListener: mediaquery.MediaQueryListener | null = null;
  /** 当前窗口是否横向 / 是否宽 ≥ 600vp（两者组合出布局判定） */
  private landscapeMq: boolean = false;
  private wideMq: boolean = false;

  aboutToAppear(): void {
    this.listenLandscape();
    // 缓存先上屏：离线时这就是用户能看到的全部资讯
    this.restoreCache();
    this.ensureLoaded(0);
  }

  /** 回填首屏缓存（无缓存 / 解析失败 → 什么都不做，走正常加载） */
  private restoreCache(): void {
    const raw: string = DataStore.loadJSON(KEY_NEWS_CACHE);
    if (raw.length === 0) {
      return;
    }
    try {
      const b: NewsCacheBlob = JSON.parse(raw) as NewsCacheBlob;
      if (b.lists === undefined || b.lists === null) {
        return;
      }
      for (let i: number = 0; i < this.lists.length; i++) {
        const l: NewsItem[] = b.lists[i];
        if (l !== null && l !== undefined && l.length > 0) {
          this.lists[i] = l;
          this.pageIdx[i] = 1;
          this.hasMore[i] = true;
          // 数据源必须跟着同步：LazyForEach 只认 source，画面读的是 source 不是 lists
          this.syncSource(i);
        }
      }
    } catch (e) {
      LogStore.log('资讯', '缓存', '解析失败', LogStore.errorOf(e as Object));
    }
  }

  /** 落盘首屏（只在非追加且拿到的确实是非空新数据时调用） */
  private saveCache(): void {
    const b: NewsCacheBlob = new NewsCacheBlob();
    b.at = Date.now();
    b.lists = [this.lists[0], this.lists[1], this.lists[2], this.lists[3]];
    let total: number = 0;
    for (let i: number = 0; i < b.lists.length; i++) {
      total += b.lists[i].length;
    }
    // 全空不落盘：一次抖动不能把离线可读的那一屏清成空
    if (total === 0) {
      return;
    }
    DataStore.cacheJSON(KEY_NEWS_CACHE, JSON.stringify(b));
  }

  /** 网络恢复：重拉当前板块（其它板块在切换时按需加载） */
  private onNetBack(): void {
    if (!this.netOnline) {
      return;
    }
    const i: number = this.currentTab;
    if (i < 0 || i >= this.lists.length) {
      return;
    }
    this.loadedTabs[i] = false;
    this.loadErr[i] = false;
    this.ensureLoaded(i);
  }

  /** 空态文案：离线且本机没有任何资讯缓存时，不要把"检查网络"当成唯一解释 */
  private emptyNewsText(index: number): string {
    if (!this.loadErr[index]) {
      return T('暂无新闻');
    }
    return NetState.emptyText(T('加载失败，请检查网络'), [KEY_NEWS_CACHE]);
  }

  /** 页面消失：注销横竖屏监听 */
  aboutToDisappear(): void {
    // 注销 MediaQuery 监听（只置 null 不会取消注册，回调会持续持有已销毁的组件）
    if (this.landscapeListener !== null) {
      this.landscapeListener.off('change');
      this.landscapeListener = null;
    }
    if (this.wideListener !== null) {
      this.wideListener.off('change');
      this.wideListener = null;
    }

    this.landscapeListener = null;
    this.wideListener = null;
  }

  /** 监听窗口尺寸/方向变化：窗口缩放或旋转时实时切换布局（判定规则见 ResponsiveUtil） */
  private listenLandscape(): void {
    const mq = this.getUIContext().getMediaQuery();
    this.landscapeMq = mq.matchMediaSync(ResponsiveUtil.QUERY_LANDSCAPE).matches;
    this.wideMq = mq.matchMediaSync(ResponsiveUtil.QUERY_WIDE).matches;
    this.applyLayout();
    this.landscapeListener = mq.matchMediaSync(ResponsiveUtil.QUERY_LANDSCAPE);
    this.landscapeListener.on('change', (res: mediaquery.MediaQueryResult) => {
      this.landscapeMq = res.matches;
      this.applyLayout();
    });
    this.wideListener = mq.matchMediaSync(ResponsiveUtil.QUERY_WIDE);
    this.wideListener.on('change', (res: mediaquery.MediaQueryResult) => {
      this.wideMq = res.matches;
      this.applyLayout();
    });
  }

  /**
   * 两列判定。宽 ≥ 600vp 就两列，**不再要求横向**——
   * 平板竖屏（800×1280）与折叠屏展开态（如 700×420）都落在这一档，
   * 旧口径把它们判成手机单列，两侧白空一片。
   * 窗口尚未测量时退回 mediaquery 的 wide 兜底。
   */
  private applyLayout(): void {
    if (this.uiColumns >= 2) {
      this.isLandscape = true;
    } else {
      this.isLandscape = this.wideMq;
    }
    // 列数一变，网格行分组整个失效（行数、每行条数、是否有通栏头条都不同）：
    // 这里必须重算并下发给 LazyForEach，否则旋转屏幕后网格会停在旧分组上
    for (let i: number = 0; i < this.rowSources.length; i++) {
      this.rowSources[i].sync(this.gridRowStarts(i));
    }
  }

  /** 调试模式状态变化：功能浏览 ↔ 调试联网切换 → 清空当前板块并按新模式重新加载（虚拟数据 / 真实新闻） */
  private onDebugNetworkChanged(): void {
    if (JwApi.USE_MOCK) {
      for (let i = 0; i < this.loadedTabs.length; i++) {
        this.loadedTabs[i] = false;
      }
      // 清空当前板块列表并直接重新加载（不依赖 ensureLoaded 去重，保证 UI 进入加载态）
      this.lists[this.currentTab] = [];
      this.syncSource(this.currentTab);
      this.pendingMore[this.currentTab] = [];
      this.pageIdx[this.currentTab] = 1;
      this.hasMore[this.currentTab] = true;
      this.loadPage(this.currentTab, 1, false);
    }
  }

  /**
   * 把 `lists[index]` 的最新内容推给渲染数据源。
   *
   * **每个 `lists[index]` 赋值点后面都必须跟一次**，漏一处就是「数据到了但列表不刷新」。
   * 与页面状态共用一份数组，不额外维护第二份真相（旧实现如果两边各存一份，
   * 迟早出现「加载更多后条数对不上」）。
   */
  private syncSource(index: number): void {
    if (index < 0 || index >= this.sources.length) {
      return;
    }
    this.sources[index].sync(this.lists[index]);
    this.rowSources[index].sync(this.gridRowStarts(index));
  }

  /** 懒加载指定板块（每个板块只加载一次） */
  private ensureLoaded(index: number): void {
    if (this.loadedTabs[index] || this.listLoading[index]) { return; }
    this.loadedTabs[index] = true;
    this.loadPage(index, 1, false);
  }

  /**
   * 加载指定官方页并补足 10 条展示（跨页补足：官方页 14 条，多出的暂存 pendingMore）
   * @param officialPage 官方列表页页码（1 起）
   * @param append 是否追加到现有列表（false = 首次/刷新重置）
   */
  private async loadPage(index: number, officialPage: number, append: boolean): Promise<void> {
    // 功能浏览模式（不联网）：填充虚拟新闻数据，页面保持完整可浏览的演示态
    if (JwApi.USE_MOCK && !this.debugNetwork) {
      this.lists[index] = MOCK_NEWS[index].slice(0, 10);
      this.syncSource(index);
      this.pendingMore[index] = [];
      this.hasMore[index] = false;
      this.listLoading[index] = false;
      return;
    }
    // 离线短路：没有网络时这一路请求必然失败，只会把一屏缓存换成"加载失败"。
    // 保留已有列表与缓存，等网络恢复（onNetBack）再拉。
    if (!NetState.online()) {
      this.listLoading[index] = false;
      this.loadErr[index] = this.lists[index].length === 0;
      return;
    }
    this.listLoading[index] = true;
    try {
      const raw: NewsItem[] = await NewsApi.fetchPage(this.tabs[index], officialPage);
      this.loadErr[index] = false;
      if (raw.length === 0) {
        this.hasMore[index] = false; // 官方页空 → 到底
        this.listLoading[index] = false;
        return;
      }
      this.pageIdx[index] = officialPage;
      const merged: NewsItem[] = this.pendingMore[index].concat(raw);
      const take: NewsItem[] = merged.slice(0, 10);
      const rest: NewsItem[] = merged.slice(10);
      if (append) {
        this.lists[index] = this.lists[index].concat(take);
      } else {
        this.lists[index] = take;
      }
      this.syncSource(index);
      this.pendingMore[index] = rest;
      if (!append && officialPage === 1) {
        this.saveCache();
      }
    } catch (e) {
      this.loadErr[index] = true;
    }
    this.listLoading[index] = false;
  }

  /** 滚动到底加载下一页 */
  private loadMore(index: number): void {
    if (this.loadingMore[index] || this.listLoading[index] || !this.hasMore[index]) { return; }
    this.loadingMore[index] = true;
    const next: number = this.pageIdx[index] + 1;
    NewsApi.fetchPage(this.tabs[index], next).then((raw: NewsItem[]) => {
      if (raw.length === 0) {
        this.hasMore[index] = false;
      } else {
        this.pageIdx[index] = next;
        const merged: NewsItem[] = this.pendingMore[index].concat(raw);
        const take: NewsItem[] = merged.slice(0, 10);
        const rest: NewsItem[] = merged.slice(10);
        this.lists[index] = this.lists[index].concat(take);
        this.syncSource(index);
        this.pendingMore[index] = rest;
      }
      this.loadingMore[index] = false;
    }).catch(() => {
      this.loadingMore[index] = false;
    });
  }

  /** 强制重建大卡片组件树：先卸载再挂载，材质层随新节点重新下发（下拉刷新/新闻设置开关时调用） */
  private rebuildBgCard(): void {
    this.bgCardAlive = false;
    setTimeout(() => {
      this.bgCardAlive = true;
    }, 80);
  }

  /** 封面缩略图开关（整行点击的唯一入口）：AppStorage 实时 + DataStore 持久化 */
  private setNewsThumb(on: boolean): void {
    AppStorage.setOrCreate('newsThumb', on);
    DataStore.setNewsThumb(on);
  }

  /** 内容背景大卡片开关（整行点击的唯一入口）：切换即强制重建大卡片 */
  private setNewsBgCard(on: boolean): void {
    AppStorage.setOrCreate('newsBgCard', on);
    DataStore.setNewsBgCard(on);
    // 开关切换即强制重建大卡片（用户要求：偶发不显示时开关一次即可恢复显示）
    this.rebuildBgCard();
  }

  /** 下拉刷新当前板块（重置分页从第 1 页重新加载） */
  private async refreshCurrent(): Promise<void> {
    const index: number = this.currentTab;
    // 刷新后列表会被整体替换、滚动位置归零：绝对偏移基准一并清零
    if (index >= 0 && index < this.listOff.length) {
      this.listOff[index] = 0;
    }
    // 大卡片刷新重建（用户要求：偶发不显示时下拉刷新即可恢复；mock 短路之前也要执行）
    this.rebuildBgCard();
    // 功能浏览模式：不联网，直接用虚拟数据重灌当前板块（否则 fetchPage 返回 [] 会把列表清空）
    if (JwApi.USE_MOCK && !this.debugNetwork) {
      // 收藏板块（index=4）无虚拟数据：来自本地，无需刷新，直接收尾
      if (index >= 0 && index < MOCK_NEWS.length) {
        this.lists[index] = MOCK_NEWS[index].slice(0, 10);
        this.syncSource(index);
        this.pendingMore[index] = [];
        this.pageIdx[index] = 1;
        this.hasMore[index] = false;
      }
      this.refreshing = false;
      return;
    }
    try {
      this.pageIdx[index] = 1;
      this.pendingMore[index] = [];
      this.loadErr[index] = false;
      this.hasMore[index] = true;
      const raw: NewsItem[] = await NewsApi.fetchPage(this.tabs[index], 1);
      const take: NewsItem[] = raw.slice(0, 10);
      const rest: NewsItem[] = raw.slice(10);
      this.lists[index] = take;
      this.syncSource(index);
      this.pendingMore[index] = rest;
      this.hasMore[index] = raw.length > 0;
    } catch (e) { /* ignore */ }
    this.refreshing = false;
  }

  /** 打开新闻：本站走详情页，外链用 WebView 打开 */
  private openDetail(item: NewsItem): void {
    // 功能浏览模式：`mock://` 演示条目允许点开（详情页已内置演示正文，不联网）；
    // 其它条目仍然拦住 —— 它们的 url 指向真实站点，点开会真的发请求。
    if (JwApi.USE_MOCK && !this.debugNetwork) {
      if (item.url.indexOf('mock://') === 0) {
        AppState.currentNewsUrl = item.url;
        AppState.stack.pushPath({ name: Const.ROUTE_NEWS_DETAIL });
        return;
      }
      this.getUIContext().getPromptAction().showToast({ message: T('示例数据，暂不支持查看详情') });
      return;
    }
    if (NewsApi.isLocalUrl(item.url)) {
      AppState.currentNewsUrl = item.url;
      AppState.stack.pushPath({ name: Const.ROUTE_NEWS_DETAIL });
    } else {
      AppState.webUrl = item.url;
      AppState.webTitle = T('外部链接');
      AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
    }
  }

  /** 收藏变化（详情页收藏/取消）→ 即时刷新收藏板块 */
  private onFavVersionChanged(): void {
    this.reloadFavs();
  }

  /** 收藏板块：从本地读取收藏并解析为 NewsItem（每次滑入该板块刷新） */
  private reloadFavs(): void {
    const raws: string[] = DataStore.loadNewsFavs();
    const list: NewsItem[] = [];
    for (let i = 0; i < raws.length; i++) {
      try {
        const o: Record<string, string> = JSON.parse(raws[i]) as Record<string, string>;
        const it: NewsItem = new NewsItem();
        it.title = o['title'] ?? '';
        it.url = o['url'] ?? '';
        it.date = o['date'] ?? '';
        it.thumb = o['thumb'] ?? '';
        if (it.url.length > 0) {
          list.push(it);
        }
      } catch (e) {
        // ignore：单条解析失败不影响其它
      }
    }
    this.favs = list;
  }

  /** 取消收藏（带确认），成功后刷新收藏板块 */
  private removeFav(item: NewsItem): void {
    this.getUIContext().getPromptAction().showDialog({
      title: T('取消收藏'),
      message: T('确定将该新闻从收藏中移除吗？'),
      buttons: [
        { text: T('取消'), color: $r('app.color.text_secondary') },
        { text: T('取消收藏'), color: '#DB5252', primary: true }
      ]
    }).then((res: promptAction.ShowDialogSuccessResponse) => {
      if (res.index === 1) {
        DataStore.removeNewsFav(item.url);
        this.getUIContext().getPromptAction().showToast({ message: T('已取消收藏') });
        this.reloadFavs();
      }
    });
  }

  /** 收藏板块列表：可左右滑动进入（无需点击跳转）；左滑可取消收藏，点击进详情 */
  @Builder
  favList() {
    if (this.favs.length === 0) {
      Column() {
        Blank()
        Image($r('app.media.checkmark_circle'))
          .width(36)
          .height(36)
          .fillColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.45))
        Text(T('暂无收藏'))
          .fontSize(14)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ top: 14 })
        Text(T('在新闻详情页点击「收藏」即可加入'))
          .fontSize(11.5)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ top: 7 })
        Blank()
        Column().height(this.getUIContext().px2vp(this.bottomInsetPx) + 16)
      }
      .width('100%').height('100%')
      .alignItems(HorizontalAlign.Center)
    } else {
      List({ scroller: this.listScrollers[4] }) {
        // 顶栏让位（与其它板块同一套，见 tabNewsList）：浮层不占布局空间，列表自己让出来
        ListItem() {
          Column().width('100%').height(this.barsH())
        }
        ForEach(this.favs, (item: NewsItem) => {
          ListItem() {
            Column() {
              NewsRow({
                item: item,
                showThumb: true,
                onTap: () => { this.openDetail(item); }
              })
              Divider().color($r('app.color.divider')).margin({ left: 16, right: 16 })
            }
          }
          .swipeAction({ end: this.favDeleteBtn(item) })
        }, (item: NewsItem) => item.url)
        ListItem() {
          Column().height(this.getUIContext().px2vp(this.bottomInsetPx) + 120)
        }
      }
      .edgeEffect(EdgeEffect.Spring)
      .width('100%').height('100%')
      // 收藏板块大卡片同样跟随滚动（板块序号固定 4，与 listScrollers/bgOffsets 分桶对齐）。
      // **List 的第一个参数是本帧位移量**（SDK：offset this frame did scroll），
      // 走增量通道喂沉浸、自己累加成绝对位置给视差/回顶判阈值（详见 accOffset 注释）
      .onDidScroll((dy: number, _state: ScrollState) => {
        NavImmersive.onScrollStep(dy);
        const off: number = this.accOffset(4, dy);
        this.syncBgCardOffset(4, off);
        this.updateBackTop(off);
      })
      .onScrollStop(() => { NavImmersive.onScrollStop(); })
      .onReachStart(() => {
        NavImmersive.revealFromEdge();
        this.listOff[4] = 0;
      })
      // 收藏一般不长，但预渲染 2 条能让"取消收藏"后的补位不露白
      .cachedCount(2)
    }
  }

  /** 收藏项左滑「取消收藏」按钮 */
  @Builder
  favDeleteBtn(item: NewsItem) {
    Text(T('取消收藏'))
      .fontSize(13)
      .fontColor(Color.White)
      .backgroundColor('#DB5252')
      .height('100%')
      .padding({ left: 18, right: 18 })
      .textAlign(TextAlign.Center)
      .onClick(() => {
        this.removeFav(item);
      })
  }

  /**
   * 累加某板块的绝对滚动位置（见 listOff 注释）。
   * @param index 板块下标
   * @param dy 本帧位移量（vp，内容上翻为正）
   * @returns 累加后的绝对位置（≥ 0）
   */
  private accOffset(index: number, dy: number): number {
    const v: number = this.listOff[index] + dy;
    this.listOff[index] = v < 0 ? 0 : v;
    return this.listOff[index];
  }

  /**
   * 顶栏「已离开顶部」广播。
   *
   * 只在**翻转那一刻**写一次 AppStorage：订阅者只有顶栏的 `NewsHeadTint`，
   * 页面本身不是订阅者 —— 所以滚动全程本页一次都不重建。
   */
  private setHeadScrolled(v: boolean): void {
    if (v === this.headScrolled) {
      return;
    }
    this.headScrolled = v;
    AppStorage.setOrCreate<boolean>(KEY_HEAD_SCROLLED, v);
  }

  /** 大卡片跟随上限 = 顶栏让位高度：覆盖满屏后钳住，列表继续滑卡片不再动 */
  private bgMaxOffset(): number {
    return this.getUIContext().px2vp(this.topInsetPx) + BG_TOP_GAP;
  }

  /**
   * 大卡片滚动跟随（跟随列表上下滑动、上滑覆盖完屏幕就停止；防卡顿）：
   * 偏移来自页面按帧增量累加出来的绝对位置（见 listOff/accOffset），
   * 只驱动 translate.y 平移（渲染级变换，卡片布局尺寸全程恒定 → 材质层零重排）。
   *
   * 偏移写进 AppStorage 而不是页面 @State：订阅者只有 NewsBgCard 一个组件，
   * 列表页本身不参与重建。原来每 16ms 写一次 @State，等于每帧把顶栏、快捷栏、
   * 板块栏、Tabs 和几十条新闻行全部 diff 一遍，这才是列表滚动掉帧的主因。
   */
  private syncBgCardOffset(index: number, offset: number): void {
    // 节流：onDidScroll 在内层联动/回弹时会一帧多次回调，合并成一段时间一次
    const now: number = Date.now();
    // 40ms ≈ 25fps：视差是慢跟随，25fps 肉眼分不出，却省掉六成整卡重建
    if (this.lastScrollAt !== 0 && now - this.lastScrollAt < 40) {
      return;
    }
    this.lastScrollAt = now;
    const v: number = Math.min(Math.max(offset, 0), this.bgMaxOffset());
    this.bgOffsets[index] = v;
    if (index === this.currentTab && Math.abs(v - this.lastBgOut) >= 1) {
      this.lastBgOut = v;
      AppStorage.setOrCreate(KEY_BG_OFF, v);
    }
  }

  /** 切板块：把大卡片恢复成该板块上一次的滚动位置 */
  private restoreBgOffset(index: number): void {
    const v: number = index >= 0 && index < this.bgOffsets.length ? this.bgOffsets[index] : 0;
    this.lastBgOut = v;
    AppStorage.setOrCreate(KEY_BG_OFF, v);
  }

  /**
   * 「回到顶部」显隐：只在**跨过阈值那一刻**写一次广播。
   * 每帧比一次布尔没什么成本，但每帧写 AppStorage 会让订阅者重建 —— 那是掉帧的经典来源。
   */
  private updateBackTop(offset: number): void {
    const show: boolean = offset > BACK_TOP_AT;
    if (show === this.backTopShown) {
      return;
    }
    this.backTopShown = show;
    AppStorage.setOrCreate(KEY_NEWS_BACK_TOP, show);
  }

  /** 切板块：按钮跟着换一块列表，先收起，等新板块滚起来再判 */
  private resetBackTop(): void {
    this.backTopShown = false;
    AppStorage.setOrCreate(KEY_NEWS_BACK_TOP, false);
  }

  /**
   * 回到顶部：走 `Scroller.scrollTo` 自带动画（320ms），而不是 `scrollToIndex(0)`。
   * 后者是瞬跳，滚了几十屏之后瞬跳会让人彻底失去位置感；
   * 顺带把顶栏与底栏叫回来（回顶本来就不需要沉浸）。
   */
  private scrollListToTop(): void {
    const i: number = this.currentTab;
    if (i < 0 || i >= this.listScrollers.length) {
      return;
    }
    try {
      this.listScrollers[i].scrollTo({
        xOffset: 0,
        yOffset: 0,
        // 与 Anim.PAGE 同档（320ms / FastOutSlowIn）；这里要纯数值，不能再套 AnimateParam
        animation: { duration: 320, curve: Curve.FastOutSlowIn }
      });
    } catch (e) {
      // 列表尚未挂载（首次进页面立刻点）：忽略
    }
    this.listOff[i] = 0;
    NavImmersive.show(true);
    this.resetBackTop();
  }

  /** 站内搜索：跳转搜索结果页（原生页面，点击结果进详情） */
  private doSearch(kw: string): void {
    if (kw.length === 0) { return; }
    AppState.currentSearchKeyword = kw;
    AppState.stack.pushPath({ name: Const.ROUTE_SEARCH });
  }

  /** 自绘板块按钮（视觉同原 Tabs bar：选中主题色/白字；点击/滑动共用 TabsController 切换）。
   *  颜色固定浅色观感，不受深色模式影响（新闻页自身为白字/主题渐变风格）。
   *  → MaterialButton（Toggle 承载层）：**常驻沉浸光感**（用户定论 2026-09-26：搜索框 + 5 个板块
   *    标签的光感不可关闭，不受全局沉浸开关影响）。选中态 = 玻璃胶囊 + btnTint 叠主题色 0.85
   *    （承载白字对比度），未选中比例 0（材质+玻璃胶囊，无色叠层）；不能用实色底——材质生效时
   *    底色让出会把选中态吃掉。仅设备不支持材质时选中回落实色主题底（无玻璃可用）。 */
  @Builder tabPill(index: number, name: string) {
    MaterialButton({
      btnRadius: 17,
      btnMargin: { right: 7 },
      // btnPersistent: true 常驻（用户要求 2026-09-26：标签光感不可关闭）——缺省时按钮内部
      // 判 immersiveEffect && materialActive()，开关一关材质层消失只剩半透明深底 = 纯黑胶囊
      btnPersistent: true,
      // 常驻玻璃胶囊（材质可用即开，不看 immersiveEffect）；设备不支持时选中回落实色主题底
      btnBg: materialAvailable() ? GlassMaterial.surface(this.isDarkMode)
        : (this.currentTab === index ? Theme.colorOf(this.themeColor) : GlassMaterial.surface(this.isDarkMode)),
      btnBlur: GlassMaterial.bgBlur(materialAvailable()),
      btnBorderW: GlassMaterial.borderWidth(),
      btnBorderC: GlassMaterial.borderColor(),
      btnTint: Theme.colorOf(this.themeColor),
      btnTintRatio: this.currentTab === index ? 0.85 : 0,
      btnOnClick: () => {
        // 「收藏」为最后一个板块：与其它板块一致，点击或左右滑动均可进入（不再跳转独立页）
        if (this.currentTab !== index) {
          this.getUIContext().animateTo(Anim.BASE, () => {
            this.currentTab = index;
          });
          this.tabsController.changeIndex(index);
        }
      }
    }) {
      Row() {
        Text(name)
          .fontSize(13.5)
          .fontWeight(this.fwMode === 'follow' ? (this.currentTab === index ? FontWeight.Bold : FontWeight.Normal) : AppearanceStore.fontWeight(this.currentTab === index ? FontWeight.Bold : FontWeight.Normal))
          .fontColor(this.currentTab === index ? Color.White
            : WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
          // Tab 是胶囊形：文字折行会把胶囊撑成两倍高
          .maxLines(1)
        // 收藏板块带上数量：不用切进去就知道攒了几条
        if (index === this.tabs.length - 1 && this.favs.length > 0) {
          Text(`${this.favs.length}`)
            .fontSize(10)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
            .fontColor(this.currentTab === index ? Theme.onBrand() : Theme.colorOf(this.themeColor))
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .backgroundColor(this.currentTab === index ? 'rgba(255,255,255,0.30)'
              : Theme.rgba(Theme.colorOf(this.themeColor), 0.15))
            .borderRadius(8)
            .margin({ left: 5 })
        }
      }
      .alignItems(VerticalAlign.Center)
      .padding({ left: 15, right: 15, top: 8, bottom: 8 })
    }
  }

  @Builder webSheet() {
    // ⚠ bindSheet 例外（保持 $r('app.color.bg_page') 不透底）：本弹窗内容为 Web 组件（网页端浏览），
    // Web 需要不透明底色渲染，沉浸材质面板对网页无意义且透底会出现白屏闪烁，故不套 MaterialSheetPanel。
    Web({ src: AppState.webUrl, controller: this.controller })
      .width('100%').height('100%').javaScriptAccess(true).domStorageAccess(true)
  }

  /** 官网直达入口列表（南医新闻页顶部快捷栏） */
  private quickLinks: QuickLink[] = [
    { key: 'notice', label: T('官网公告'), url: Const.JWC_LIST_URL },
    { key: 'animal', label: T('动物中心'), url: Const.ANIMAL_CENTER_URL },
    { key: 'instrument', label: T('创新器械'), url: Const.INSTRUMENT_URL }
  ];

  /** 打开官网直达入口：动物中心/创新器械/官网公告走 WebView */
  private openQuickLink(link: QuickLink): void {
    if (JwApi.USE_MOCK && !this.debugNetwork) {
      this.getUIContext().getPromptAction().showToast({ message: T('当前模式禁止使用') });
      return;
    }
    AppState.webUrl = link.url;
    AppState.webTitle = link.label;
    AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
  }

  /** 打开新闻网网页版（原顶栏按钮，移入快捷栏给搜索框让出宽度） */
  private openWebHome(): void {
    if (JwApi.USE_MOCK && !this.debugNetwork) {
      this.getUIContext().getPromptAction().showToast({ message: T('当前模式禁止使用') });
      return;
    }
    AppState.webUrl = 'https://www.njmu.edu.cn/';
    AppState.webTitle = T('南医新闻 · 网页端');
    AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
  }

  /** 打开学院公告订阅页 */
  private openCollegeNotice(): void {
    if (JwApi.USE_MOCK && !this.debugNetwork) {
      this.getUIContext().getPromptAction().showToast({ message: T('当前模式禁止使用') });
      return;
    }
    AppState.stack.pushPath({ name: Const.ROUTE_COLLEGE_NOTICE });
  }

  /**
   * 顶栏整块（2.10.16 重构）。
   *
   * 结构（自上而下三行，总高 = barsH()）：
   *   ① 品牌行 58：主题色竖条 + 「南医新闻」+ NJMU · NEWS 小标 + 搜索胶囊 + 设置
   *   ② 快捷行 36：官网公告 / 动物中心 / 创新器械 / 学院公告 / 网页版（横滑胶囊）
   *   ③ 板块行 46：要闻 / 综合 / 科研 / 媒体 / 收藏（横滑玻璃胶囊，选中态叠主题色）
   *
   * 背景由四层纯装饰叠成（自下而上）：竖直主题渐变 → 左上点光源 → 滚动加深层 → 底部发丝线。
   * 前两层常驻；后两层只在「离开顶部」时淡入 —— 只翻一个布尔、不跟手写值，
   * 所以滚动期间这一整块最多重建一次（跨 12vp 那一刻）。
   *
   * 整块交给 `ImmersiveShift` 做跟手位移：页面自己不订阅 navProgress，
   * 滚动时只有壳里的一个 offset 在变，下面的列表零重建。
   */
  @Builder
  topBars() {
    Stack({ alignContent: Alignment.TopStart }) {
      // ① 竖直主题渐变（legacy 档次才需要模糊：其余档渐变本身已足够透）
      Column()
        .width('100%')
        .height(this.barsH())
        .linearGradient({ angle: 180, colors: Theme.barGradient(this.themeColor, this.barStyle) })
        .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no')
      // ② 左上点光源：行里控件多，只有竖直渐变会显得平（与 PageHeader 同一套）
      Column()
        .width('100%')
        .height(this.barsH())
        .radialGradient({
          center: Theme.BAR_LIGHT_CENTER,
          radius: this.barsH() * 0.92,
          colors: Theme.barLightColors(this.themeColor, this.isDarkMode, this.barStyle)
        })
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no')
      // ③+④ 滚动加深层 + 底部发丝线：交给订阅式小件，滚动时本页不重建
      //     （顶栏样式选「透明无色」时它内部整层关掉）
      NewsHeadTint({ tintH: this.barsH() })

      Column() {
        this.brandRow()
        this.quickLinkBar()
        this.segBar()
      }
      .width('100%')
    }
    .width('100%')
    .height(this.barsH())
  }

  /**
   * 品牌行：主题色竖条 + 双语标题 + 搜索胶囊 + 设置按钮。
   *
   * 竖条是这一版最关键的一处改动：旧版只有一行「南医新闻」，压在渐变上跟其它页的
   * 标题栏没有任何区别；加一根 3vp 主题色短竖条后，标题立刻变成"有标头的版块"，
   * 下面两行胶囊也就有了归属，不再是三行各自为政。
   *
   * 英文小标刻意做到 8.5sp / 字距 1.7：字号太小会糊，太大又抢中文标题的重心，
   * 这个尺寸在 2x 屏上刚好是一行清晰的"辅助线"。
   */
  @Builder
  brandRow() {
    Row() {
      Column()
        .width(3)
        .height(19)
        .borderRadius(2)
        .backgroundColor(Theme.colorOf(this.themeColor))
        .margin({ right: 9 })
      Column() {
        Text(T('南医新闻'))
          .fontSize(20)
          .height(25)
          .lineHeight(25)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('NJMU · NEWS')
          .fontSize(8.5)
          .height(11)
          .lineHeight(11)
          .letterSpacing(1.7)
          .opacity(0.72)
          .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
      }
      .alignItems(HorizontalAlign.Start)
      .justifyContent(FlexAlign.Center)

      // 搜索框（NewsSearchBox，状态收在组件内部：打字不带动整页重建）
      Row() {
        NewsSearchBox({
          onSubmit: (kw: string): void => { this.doSearch(kw); }
        })
      }
      .height(32)
      .layoutWeight(1)
      .margin({ left: 12, right: 10 })
      // 设置面板挂在搜索行上：$$ 由页面满足，壳组件只是把它包起来（见 ImmersiveShift 注释）
      .bindSheet($$this.showNewsSetting, this.newsSettingSheet(), {
        height: SheetSize.FIT_CONTENT,
        // 关闭按钮由 MaterialSheetPanel 自绘，系统 showClose 必须关掉避免双按钮
        showClose: false,
        preferType: SheetType.BOTTOM,
        // 必须显式透明：BindOptions.backgroundColor 默认 Color.White，会把材质整块盖住
        backgroundColor: Color.Transparent,
        blurStyle: sheetBlurStyle()
      })

      // 设置入口：gearshape 图标比「设置」两字省 20vp，宽全给搜索框
      MaterialButton({
        btnRadius: 16,
        btnPersistent: true,
        btnBg: this.isDarkMode ? 'rgba(255,255,255,0.16)' : 'rgba(255,255,255,0.24)',
        btnBlur: Immersive.blur(BlurStyle.Thin, this.immersiveEffect),
        btnBorderW: 1,
        btnBorderC: 'rgba(255,255,255,0.28)',
        btnOnClick: () => {
          this.showNewsSetting = true;
        }
      }) {
        Stack() {
          Image($r('app.media.gearshape'))
            .width(17)
            .height(17)
            .fillColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
        }
        .width(32)
        .height(32)
      }
    }
    .width('100%')
    .height(this.insetVp() + TITLE_H)
    .padding({ left: 16, right: 14, top: this.insetVp() + 7, bottom: 7 })
    .alignItems(VerticalAlign.Center)
  }

  /**
   * 快捷胶囊：主题色小点 + 文案。
   *
   * 用"点"而不是图标：五个入口各配一套图标要为两端各加五个 media 资源，
   * 而 resources/base/media 不在双端同步脚本范围内 —— 漏一个就是白块。
   * 一个 4vp 主题色圆点在玻璃胶囊里已经足够指示"这是可点的入口"。
   */
  @Builder
  quickPill(label: string, onTap: () => void) {
    Row() {
      Column()
        .width(4)
        .height(4)
        .borderRadius(2)
        .backgroundColor(Theme.colorOf(this.themeColor))
        .margin({ right: 6 })
      Text(label)
        .fontSize(11.5)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
        .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
    }
    .height(27)
    .padding({ left: 10, right: 11 })
    .backgroundColor(GlassMaterial.surface(this.isDarkMode))
    .backgroundBlurStyle(GlassMaterial.bgBlur(this.immersiveEffect))
    .border({ width: GlassMaterial.borderWidth(), color: GlassMaterial.borderColor() })
    .borderRadius(14)
    .alignItems(VerticalAlign.Center)
    .clickEffect({ level: ClickEffectLevel.LIGHT })
    .onClick(() => { onTap(); })
  }

  /** 官网直达快捷栏（品牌行下方，横向滚动胶囊） */
  @Builder
  quickLinkBar() {
    Scroll() {
      Row() {
        this.quickPill(T('官网公告'), () => { this.openQuickLink(this.quickLinks[0]); })
        Column().width(7)
        this.quickPill(T('动物中心'), () => { this.openQuickLink(this.quickLinks[1]); })
        Column().width(7)
        this.quickPill(T('创新器械'), () => { this.openQuickLink(this.quickLinks[2]); })
        Column().width(7)
        this.quickPill(T('学院公告'), () => { this.openCollegeNotice(); })
        Column().width(7)
        this.quickPill(T('网页版'), () => { this.openWebHome(); })
      }
      .alignItems(VerticalAlign.Center)
      .height(QUICK_BAR_H)
      .padding({ left: 16, right: 16 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.None)
    .width('100%')
    .height(QUICK_BAR_H)
  }

  /**
   * 板块行：横向滚动的玻璃胶囊。
   *
   * 内容窄于视口 → 用实测视口宽撑满后居中；内容超宽 → minWidth 失效、Center 自动失效，
   * 退回 Start 左对齐可正常左滚。用实测数值而不是 `minWidth('100%')`：
   * 横向 Scroll 的滚动方向没有确定约束，百分比 minWidth 解析不可靠。
   */
  @Builder
  segBar() {
    Scroll() {
      Row() {
        Row() {
          ForEach(this.tabs, (name: string, index: number) => {
            this.tabPill(index, name)
          }, (name: string) => name)
        }
        .alignItems(VerticalAlign.Top)
        .onAreaChange((_o: Area, n: Area) => {
          // Area.width 类型是 Length（运行时为 vp 数值），需断言成 number
          this.tabContentW = n.width as number;
        })
      }
      .height(TAB_BAR_H)
      .alignItems(VerticalAlign.Top)
      .padding({ left: 8, right: 8, top: 6 })
      .constraintSize({ minWidth: this.tabViewportW > 0 ? this.tabViewportW : 0 })
      .justifyContent(this.tabContentW < this.tabViewportW ? FlexAlign.Center : FlexAlign.Start)
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.None)
    .width('100%')
    .height(TAB_BAR_H)
    .onAreaChange((_o: Area, n: Area) => {
      this.tabViewportW = n.width as number;
    })
  }

  /** 新闻设置面板：封面缩略图开关 */
  @Builder newsSettingSheet() {
    // 弹窗内容套 MaterialSheetPanel：材质由 Toggle 承载层渲染；配套硬要求（见 build 的 bindSheet 选项）
    // 是显式 backgroundColor: Color.Transparent（默认白底会把材质整块盖住）。
    // SheetSize.FIT_CONTENT（高度随内容）→ panelFillHeight: false；内边距原样保留。
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelFillHeight: false, panelTitle: T('新闻设置'), panelShowClose: true, panelOnClose: (): void => { this.showNewsSetting = false; } }) {
      Column() {
        Row() {
          Column() {
            Text(T('获取新闻封面缩略图'))
              .fontSize(14)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor($r('app.color.text_primary'))
            Text(T('关闭后列表不再加载封面图片，可节省流量、加快加载'))
              .fontSize(11)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.newsThumb })
            .selectedColor(Theme.colorOf(this.themeColor))
            .hitTestBehavior(HitTestMode.None)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 14 })
        // 整行即开关：原来只有右下角小开关能点，点标题没反应
        .onClick(() => { this.setNewsThumb(!this.newsThumb); })

        // 内容背景大卡片开关
        Row() {
          Column() {
            Text(T('内容背景大卡片'))
              .fontSize(14)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor($r('app.color.text_primary'))
            Text(T('新闻列表底部显示一张延伸到屏幕底的大卡片（沉浸光感材质）'))
              .fontSize(11)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.newsBgCard })
            .selectedColor(Theme.colorOf(this.themeColor))
            .hitTestBehavior(HitTestMode.None)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 14 })
        .onClick(() => { this.setNewsBgCard(!this.newsBgCard); })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 12, bottom: 26 })
    }
  }

  /** 加载更多的骨架行：比转圈更能说明"下面还有内容正在来"，也不会让列表突然跳高 */
  @Builder
  skelRow() {
    Row() {
      Column() {
        Column().width('88%').height(13).borderRadius(4).backgroundColor($r('app.color.bg_chip'))
        Column().width('62%').height(13).borderRadius(4).backgroundColor($r('app.color.bg_chip'))
          .margin({ top: 8 })
        Column().width(46).height(10).borderRadius(3).backgroundColor($r('app.color.bg_chip'))
          .margin({ top: 10 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Column()
        .width(100).height(75).borderRadius(12)
        .backgroundColor($r('app.color.bg_chip'))
        .margin({ left: 12 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
  }

  /** 通用新闻列表（index = 板块下标），支持下拉刷新；
   *  功能浏览模式展示虚拟示例数据（loadPage 短路填充），调试模式开启后加载真实新闻 */
  @Builder tabNewsList(index: number) {
    if (this.listLoading[index]) {
      Column() {
        ForEach(SKEL_ROWS, (k: number) => {
          this.skelRow()
        }, (k: number) => `sk0_${index}_${k}`)
      }
      // 顶栏改成浮层后，骨架屏也得让位：否则第一行骨架直接被标题栏压住，
      // 加载中的那半秒看起来像"页面错位"
      .padding({ top: this.barsH() })
      .width('100%').height('100%')
    } else if (this.lists[index].length === 0) {
      Column() {
        // 空态也放个图标：纯一行灰字在整屏空白里容易被当成"页面坏了"
        Image($r(this.loadErr[index] ? 'app.media.picture_damage' : 'app.media.list_square_bill'))
          .width(34)
          .height(34)
          .fillColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.35))
        Text(this.emptyNewsText(index))
          .fontSize(14)
          .margin({ top: 10 })
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        if (this.loadErr[index]) {
          Text(T('点击重试'))
            .fontSize(13)
            .fontColor(Theme.colorOf(this.themeColor))
            .margin({ top: 14 })
            .padding({ left: 20, right: 20, top: 7, bottom: 7 })
            .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.10))
            .border({ width: 1, color: Theme.rgba(Theme.colorOf(this.themeColor), 0.45) })
            .borderRadius(16)
            .clickEffect({ level: ClickEffectLevel.LIGHT })
            .onClick(() => {
              this.loadErr[index] = false;
              this.loadedTabs[index] = true;
              this.loadPage(index, 1, false);
            })
        }
      }
      .width('100%').height('100%').justifyContent(FlexAlign.Center)
      // 居中留白同样要让出顶栏：空态文案落在浮层底下就成"看不见的重试按钮"了
      .padding({ top: this.barsH() })
      .onAppear(() => {
        // 列表为空：功能浏览+调试模式下强制触发加载（兜底 @Watch/懒加载标记时序问题）
        if (JwApi.USE_MOCK && this.debugNetwork && !this.listLoading[index]) {
          this.pageIdx[index] = 1;
          this.pendingMore[index] = [];
          this.hasMore[index] = true;
          this.loadPage(index, 1, false);
        }
      })
    } else {
      Refresh({ refreshing: $$this.refreshing }) {
        List({ scroller: this.listScrollers[index] }) {
          // 顶栏让位：顶栏是 `.position` 浮层（不占布局空间），列表必须自己让出这一块。
          // 用「首个 ListItem」而不是 `List.padding({ top })`，与首页同一套做法 ——
          // padding 只是把内容区下移，滚动时内容到内容区上沿就被裁掉，
          // 会出现「顶栏半透明，却看不到下面滚过来的新闻」。留一个真的 list item，
          // 它随内容一起滚走，正文就能真正从顶栏底下穿过。
          ListItem() {
            Column().width('100%').height(this.barsH())
          }
          // 功能浏览模式：虚拟数据标识
          if (JwApi.USE_MOCK && !this.debugNetwork) {
            ListItem() {
              Text(T('示例数据 · 功能浏览模式'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                .width('100%')
                .textAlign(TextAlign.Center)
                .margin({ bottom: 4 })
            }
          }
          // 多列：每 ListItem 一行 N 列新闻（N 由 cols() 按窗口档位给出）；
          // 单列：逐条渲染，首条走 featured 大图卡。
          if (this.cols() > 1) {
            // 通栏头条：多列网格里如果第一条也挤进一列，整屏就没有视觉落点。
            // 门槛与单列 featured 一致（该板块显示缩略图、且不是「媒体南医」）。
            if (this.heroFirst(index)) {
              ListItem() {
                NewsRow({
                  item: this.lists[index][0],
                  showThumb: true,
                  featured: true,
                  onTap: () => { this.openDetail(this.lists[index][0]); }
                })
              }
            }
            // 网格同样懒加载：平板/PC 上翻几页后也是几十行一起构建，同样是掉帧源
            LazyForEach(this.rowSources[index], (start: number) => {
              ListItem() {
                Row() {
                  ForEach(this.colSlots(), (k: number) => {
                    if (start + k < this.lists[index].length) {
                      Column() {
                        NewsRow({
                          item: this.lists[index][start + k],
                          showThumb: index !== 3 && this.newsThumb,
                          onTap: () => { this.openDetail(this.lists[index][start + k]); }
                        })
                      }
                      .layoutWeight(1)
                    } else {
                      // 末行不满：留等宽空列，避免最后一张卡被拉伸成半宽
                      Blank().layoutWeight(1)
                    }
                  }, (k: number) => `c${k}`)
                }
                .width('100%')
                .alignItems(VerticalAlign.Top)
              }
            }, (start: number) => `row-${start}-${this.cols()}`)
          } else {
            // 懒加载：只建可视区 + cachedCount 的行。原来这里是 ForEach，滑到第 8 页时
            // 一次构建要实例化 80 个 NewsRow（每个含缩略图位图与渐变文字），
            // 「加载更多」的那一下必然掉帧，且滑越久越卡。
            LazyForEach(this.sources[index], (item: NewsItem, i: number) => {
              ListItem() {
                Column() {
                  // 分隔线画在「本条之上」（i>0），不是「上一条之下」：
                  // LazyForEach 追加时已有条目的 key 不变、不会重建，
                  // 原来作为末条的那一项就补不上分隔线，加载更多后列表中间会缺一道线。
                  if (i > 0) {
                    Divider().color($r('app.color.divider')).margin({ left: 16, right: 16 })
                  }
                  // 媒体南医（index=3）不显示缩略图
                  NewsRow({
                    item: item,
                    showThumb: index !== 3 && this.newsThumb,
                    featured: i === 0 && !this.isLandscape,
                    onTap: () => { this.openDetail(item); }
                  })
                }
              }
            // key 带下标：同一篇文章可能同时出现在两个板块（官网转发），只用 url 会出现重复 key，
            // 重复 key 的 ForEach 行为未定义（漏渲染 / 错位），滚动时更明显
            }, (item: NewsItem, i: number) => `${item.url}#${i}`)
          }
          // 尾部：加载状态 + 数据来源标注 + 空隙（保证最后一条能滚到悬浮底栏上方）
          ListItem() {
            Column() {
              if (this.loadingMore[index]) {
                ForEach(SKEL_MORE, (k: number) => {
                  this.skelRow()
                }, (k: number) => `sk_${index}_${k}`)
              } else if (!this.hasMore[index]) {
                Text(T('已加载全部新闻')).fontSize(12).fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) }).margin({ top: 14 })
              } else {
                // 到底自动加载之外，再给一个明确的入口：滚到末尾没触发时（例如惯性没到底）也能点
                Text(T('加载更多'))
                  .fontSize(12.5)
                  .fontColor(Theme.colorOf(this.themeColor))
                  .padding({ left: 20, right: 20, top: 7, bottom: 7 })
                  .border({ width: 1, color: Theme.rgba(Theme.colorOf(this.themeColor), 0.45) })
                  .borderRadius(16)
                  .margin({ top: 14 })
                  .clickEffect({ level: ClickEffectLevel.LIGHT })
                  .onClick(() => { this.loadMore(index); })
              }
              Text(T('数据来源: 南京医科大学新闻网'))
                .fontSize(10.5).fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
                .margin({ top: 14 })
              Column().height(110)
            }
            .width('100%').alignItems(HorizontalAlign.Center)
          }
        }
        .edgeEffect(EdgeEffect.Spring)
        .padding({ left: this.listSidePad(), right: this.listSidePad() })
        .width('100%').layoutWeight(1)
        // 边界回弹只声明一次：这里原先又写了一遍 edgeEffect，和上面那行重复（同一属性设两遍，
        // 后一次覆盖前一次，纯冗余；排查手感问题时还会误以为有两个来源）
        .scrollBar(BarState.Off)
        .onReachEnd(() => { this.loadMore(index); })
        // 滚动跟随 + 沉浸导航共用一次回调。
        // **第一个参数是本帧位移量**（`OnScrollCallback`：`offset this frame did scroll`，
        // 内容上翻为正），所以：
        //   · 沉浸导航走增量通道 `onScrollStep(dy)`（与首页 Scroll 同一套语义）；
        //   · 需要「滚了多远」的两个消费者（视差大卡片、回顶阈值）自己累加绝对位移位。
        // 早先这里误当绝对位置喂 `onScrollOffset()` → 每帧求二次差、差值恒为 0 →
        // 顶栏底栏「只抖不藏」，这是新闻页沉浸长期失效的真根因（2026-11-02 修）。
        .onDidScroll((dy: number, _state: ScrollState) => {
          // **沉浸先喂**：视差卡片那一步有 40ms 节流、还会写 AppStorage，
          // 万一它内部抛错（数组越界、订阅者回调异常），后面的沉浸就整段不执行了，
          // 表现正是「这一页滑不动顶栏和底栏」而别的页面正常。顺序换一下即可彻底避免。
          NavImmersive.onScrollStep(dy);
          const off: number = this.accOffset(index, dy);
          this.syncBgCardOffset(index, off);
          this.updateBackTop(off);
          // 顶栏加深层：越 12vp 才算「离开了顶部」。留 12 的缓冲是因为
          // 回弹时 offset 会在 0 附近小幅抖动，卡在 0 判会看到顶栏一明一暗地闪。
          this.setHeadScrolled(off > 12);
        })
        .onScrollStop(() => { NavImmersive.onScrollStop(); })
        // 拉回顶部就把底栏还回去：这里已经不需要"沉浸"，也是用户最容易找底栏的时刻
        .onReachStart(() => {
          NavImmersive.revealFromEdge();
          // 到顶必复位：回弹越界时累加器会略小于 0（已钳住），这里把基准彻底清零
          this.listOff[index] = 0;
          this.setHeadScrolled(false);
        })
        // 预渲染屏幕外的 4 条：快滑时减少「边滚边建」（2 条在高刷屏上仍会露白）
        .cachedCount(4)
      }
      .width('100%').height('100%')
      .onRefreshing(() => { this.refreshCurrent(); })
    }
  }

  /**
   * 超宽窗口的列表左右留白：PC 全屏 / 智慧屏上把行宽收回到可读范围。
   * 读订阅值而不是现测窗口宽 —— 现测不进依赖图，拖动窗口宽度后不会重排。
   */
  private listSidePad(): number {
    return DeviceForm.sideInsetOf(this.uiSizeClass);
  }

  /**
   * 顶栏总高（vp）= 状态栏 inset + 品牌行 58 + 快捷行 36 + 板块行 46。
   *
   * 两个用途，必须同源，改尺寸只动这一处：
   *   · `ImmersiveShift` 的位移量（滑走多少才算完全藏起来）；
   *   · 列表首项的让位高度（内容从顶栏下沿开始，而不是被标题栏压住）。
   */
  private barsH(): number {
    return this.insetVp() + TITLE_H + QUICK_BAR_H + TAB_BAR_H;
  }

  /** 状态栏 inset（vp）：顶栏每一行都要用它做顶部让位 */
  private insetVp(): number {
    return this.getUIContext().px2vp(this.topInsetPx);
  }


  /**
   * 当前窗口该排几列。
   *  - 窄（< 600vp：手机竖屏 / 折叠外屏）→ 1 列
   *  - 中（600 ~ 1439：平板竖屏、折叠展开、平板横屏、PC 半宽）→ 2 列
   *  - 超宽（≥ 1440：PC 全屏、智慧屏）→ 3 列
   *
   * 上限跟 `uiSizeClass` 走而不是自己量窗口宽：它与底部导航的档位同源，
   * 拖动 PC 窗口跨过断点时两者一起翻，不会出现「导航已经变宽、列表还两列」的错位。
   * 三列的判据刻意定在 1440：640/3 ≈ 470vp 一列，缩略图 100 + 标题两行正好排得开；
   * 更早切三列会让 840~1200 那一档每列只有 300 出头，标题全被截成省略号。
   */
  private cols(): number {
    if (!this.isLandscape) {
      return 1;
    }
    return this.uiSizeClass === DeviceForm.HUGE ? 3 : 2;
  }

  /** 列槽位（0..cols-1）：缓存数组，避免每行 ForEach 都新建一次 */
  private colSlots(): number[] {
    const c: number = this.cols();
    if (c === this.slotCols) {
      return this.slotCache;
    }
    const res: number[] = [];
    for (let i: number = 0; i < c; i++) {
      res.push(i);
    }
    this.slotCache = res;
    this.slotCols = c;
    return res;
  }

  /**
   * 多列时是否把第一条提为通栏头条。
   * 与单列 featured 同一套门槛：该板块要显示缩略图（媒体南医没有图），且确实有数据。
   */
  private heroFirst(index: number): boolean {
    return this.cols() > 1 && index !== 3 && this.newsThumb && this.lists[index].length > 0;
  }

  /**
   * 多列网格的每行起始下标。
   * 头条通栏时从 1 起（第 0 条已经被头条吃掉），步长 = 当前列数。
   * 缓存键带上「数组 + 列数 + 是否有头条」：三者任一变化都要重算，
   * 只按数组身份缓存会在窗口跨断点时留下上一档的分组。
   */
  private gridRowStarts(index: number): number[] {
    const arr: NewsItem[] = this.lists[index];
    const cols: number = this.cols();
    const from: number = this.heroFirst(index) ? 1 : 0;
    if (this.rowStartsFor === arr && this.rowStartsCols === cols && this.rowStartsFrom === from) {
      return this.rowStarts;
    }
    const res: number[] = [];
    for (let i: number = from; i < arr.length; i += cols) {
      res.push(i);
    }
    this.rowStartsFor = arr;
    this.rowStartsCols = cols;
    this.rowStartsFrom = from;
    this.rowStarts = res;
    return res;
  }

  build() {
    // 根容器改 Stack：内容背景大卡片挂在「根 Stack 首子节点」才是真底层——
    // 此前误放进下方 zIndex(2) 的顶栏悬浮 Stack，跟着顶栏一起盖在了新闻列表上（2026-09-25 修复）
    Stack({ alignContent: Alignment.TopStart }) {
      // 内容背景大卡片（新闻设置可关）：从顶栏下方延伸到屏幕底部。
      // 宽度加大直接超出屏幕：卡片宽 = 屏宽实测 + 32，translate x=-16 纯绘制左移，
      // 视觉左右各出屏 16，边缘与圆角完全在屏外，形成全宽延伸底板。
      // 滚动跟随的偏移由组件内部订阅 AppStorage，本页不参与重建（见 NewsBgCard）。
      if (this.newsBgCard && this.bgCardAlive) {
        NewsBgCard({
          cardW: this.bgCardW,
          cardH: this.bgCardH,
          topPad: this.getUIContext().px2vp(this.topInsetPx) + BG_TOP_GAP
        })
      }
      // 底层大卡片之上的原内容包裹层（原根 Column，内部结构不变）
      Column() {
      // 顶栏整块（2.10.16 重构）：品牌行 + 官网快捷行 + 板块胶囊行，三层合成一个浮层，
      // 交给 ImmersiveShift 跟手滑走（内容见 this.topBars()）。
      //
      // 用 `absTop: true + blockH` 而不是普通壳：壳里的背景层是铺满整块的装饰，
      // 内容层用正常布局流；一旦壳的高度算不出来（0），0 尺寸节点上的位移
      // 会被渲染层当"空节点"跳过 → 位移写了、画面不动。给壳明确高度后必定生效。
      //
      // ⚠ 2026-11-02 定案：这一页"怎么改都藏不住"的真根因不在这里，
      // 而是列表把 `List.onDidScroll` 的**本帧位移量**当绝对位置喂进了
      // `NavImmersive.onScrollOffset()`（二阶差分 → navProgress 恒在 0 附近）。
      // 现在改走 `onScrollStep()`，位移链路本身没有动过。
      //
      // 为什么不卡：订阅下沉在这个壳里（页面根节点一次都不订阅 navProgress），
      // 而且非 legacy 档 `Immersive.blur` 返回 BlurStyle.NONE —— 没有模糊层要重新采样，
      // 每帧只是把这一个节点的 offset 改掉（布局阶段的相对位移，不触发布局重排）。
      ImmersiveShift({
        shiftH: this.barsH(),
        absTop: true,
        blockH: this.barsH(),
        // 内容区在它下面铺：absTop 把壳摘出布局流，不补 zIndex 就会被后声明的 Tabs 盖住
        shiftZ: 2
      }) {
        this.topBars()
      }
      // ↑ 关闭 ImmersiveShift 的内容闭包：壳自己 `.position({x:0,y:0})`，
      // 不占布局空间，所以下面 Tabs 直接 `layoutWeight(1)` 铺满整个包裹层即可，
      // 不需要再套一层 Stack（套了反而让 Tabs 变成壳的子节点，被 blockH 裁掉）。

      Tabs({ barPosition: BarPosition.Start, index: this.currentTab, controller: this.tabsController }) {
        ForEach(this.newsTabs, (name: string, index: number) => {
          TabContent() { this.tabNewsList(index) }
            .onAppear(() => { this.ensureLoaded(index); })
        }, (name: string) => name)
        // 第 5 个板块「收藏」：与其它板块并列，左右滑动即可进入（无需点击跳转）
        TabContent() { this.favList() }
          .onAppear(() => { this.reloadFavs(); })
      }
      .vertical(false).barMode(BarMode.Fixed).barWidth('100%')
      .barHeight(0) // 系统 tabBar 已隐藏：板块栏由上方自绘栏承担
      .animationDuration(200)
      .onChange((index: number) => {
        // 左右滑动/点击切页：胶囊选中态随动画淡出淡入（颜色过渡，无跳变）
        this.getUIContext().animateTo(Anim.BASE, () => {
          this.currentTab = index;
        });
        // 大卡片回到该板块上次的滚动位置（偏移存在 AppStorage，只有卡片组件跟着变）
        this.restoreBgOffset(index);
        // 换了一块列表，先按「在顶部」处理；真正的值由随后的 onDidScroll 纠正
        this.setHeadScrolled(false);
        // 切板块是一次明确的操作：不管上一个板块把底栏推到哪，先还回来
        NavImmersive.show(true);
        this.resetBackTop(); // 「回到顶部」跟着换一块列表，先收起
        // 收藏板块（第 5 个）：每次滑入/切页刷新一次（TabContent.onAppear 仅首次触发）
        if (index === 4) {
          this.reloadFavs();
        }
      })
      .layoutWeight(1).width('100%')
    }
    .width('100%').height('100%')
    // 跟随全局主题（透明：透出主框架壁纸/底色；深色时随 bg_page 兜底）
    // ⚠ 此 sheet 例外保持 bg_page 不透底：内容为 Web 组件（网页端），需不透明底渲染（见 webSheet 注释）
    .bindSheet($$this.showWeb, this.webSheet(), {
      width: SheetUtil.sheetWidth(),
      preferType: SheetType.BOTTOM,
      height: SheetSize.LARGE, dragBar: true,
      backgroundColor: $r('app.color.bg_page'), title: { title: T('南医新闻 · 网页端') }
    })
    // 灰字广播依赖登记：grayTick 变化触发整页重算 grayTertiary 文本色（恒真不改变视觉）
    .opacity(this.grayTick >= 0 ? 1 : 1)

    // 回到顶部：列表滚过一屏半才出现（显隐由组件自己订阅，本页不参与重建）。
    // 必须挂在根 Stack **内部**（放在 `}` 之后会把 Stack 的 width/height 链到按钮上，根节点就散了）
    NewsBackTop({
      onTap: (): void => {
        this.scrollListToTop();
      }
    })
    }
    // 根 Stack 铺满：底层大卡片 height('100%') 以此为基准解析（直达屏幕底）
    .width('100%')
    .height('100%')
    .onAreaChange((_o: Area, n: Area) => {
      // 实测根 Stack 宽/高：背景大卡片超屏宽 = 宽+32；高 = 卡片恒定高度基准（屏幕高+顶栏让位）
      this.bgCardW = n.width as number;
      this.bgCardH = n.height as number;
    })
  }
}
