/**
 * 导出工坊（ExportStudio）—— 所有导出入口的唯一承载层
 *
 * ── 为什么要有它 ─────────────────────────────────────────────────────
 * 改前四个导出入口各写一套：学业页/成绩页是「勾选 → 生成 → 弹相册」，
 * 考试页/课表页干脆是「点了立刻生成 + 直接弹相册保存框」。同一个动作有三种体验，
 * 而且用户在保存之前**看不到自己导出了什么**，参数改一次要重新走一遍全流程。
 *
 * 工坊把这件事收成一处：
 *   · 参数与预览同屏 —— 勾掉一门课，右边的图立刻变，不用"关面板再点开"；
 *   · 先看再存 —— 预览只是预览，保存/分享时才按 1:1 重新出图；
 *   · 一套响应式布局 —— 手机竖排（预览上、参数下）、平板/PC 横排（参数左、预览右）。
 *
 * ── 关键实现约束（改之前先读）────────────────────────────────────────
 *  1. `params` / `card` 是 `@BuilderParam`，但**调用方必须用箭头包一层**：
 *     `params: (): void => { this.exportParams(); }`。
 *     直接传 `this.exportParams`（未绑定的方法引用）时，`@Builder` 生成代码里的
 *     `this.observeComponentCreation2` 会取到 undefined —— 面板点不动、离屏快照直接闪退
 *     （真机日志「Cannot read property observeComponentCreation2 of undefined」，2.10.25 报障）。
 *     箭头捕获页面 this，体内是正常方法调用，页面状态与事件回调才绑得对。
 *  2. 组件自己**观察不到**页面的参数状态，因此靠页面传 `rev`（参数版本号）：
 *     页面任何参数变化都 `rev+1`，本组件 `@Watch('onRev')` 抖动后重画；
 *  3. 重画一律走"防抖 + 代次丢弃"：`genId` 自增，回调里比对，过期结果直接扔，
 *     否则快速连点时后到的旧图会盖掉新图（表现为"改回去反而变了"）；
 *  4. 预览用 `scale=0.7` 离屏渲染：1:1 渲染 1080×6000 的长图在真机上要几百毫秒、
 *     几十 MB 内存，连续改参数必卡；保存/分享时再回 1:1 重出一次（用户只等一次）；
 *  5. 预览图落盘在 `cacheDir/export_img`，被替换后**立刻删旧的**（`ImageExport.discard`），
 *     否则一路改参数会堆出几十张大图。
 */
import { common } from '@kit.AbilityKit';
import { systemShare } from '@kit.ShareKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { T } from '../../common/I18n';
import { Notify } from '../../common/Notify';
import { LogStore } from '../../common/LogStore';
import { DeviceForm } from '../../common/DeviceForm';
import { FileDownloader } from '../../common/FileDownloader';
import { ExportStyle } from '../../common/ExportStyle';
import { Theme } from '../../common/ThemeUtil';
import { ImageExport, ExportResult, ImageSize } from '../../common/ScoreImageExport';

@Component
export struct ExportStudio {
  /** 深浅色订阅：Theme.colorOf 内部读 AppStorage 不登记响应式依赖，必须声明本字段才能重绘 */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /**
   * 「全屏层已打开」的应用级标志。
   *
   * 工坊挂在页面里（Tab 页内），而底部导航栏是 MainView 的**兄弟节点**，
   * 层级永远在页面之上 —— 所以工坊再高也盖不住它。这里用一层 AppStorage 广播：
   * 工坊出现时置 true，FloatingTabBar / 原生 bar 据此直接按「已隐藏」渲染。
   */
  static readonly KEY_OVERLAY: string = 'exportOverlayOpen';

  /**
   * 单张导出图的像素上限（40MP）。
   *
   * 超过这个量级时底层离屏画布要么失败、要么按上限截断 ——
   * 后者就是「图太大时底部信息被遮住」。1080×12000 ≈ 13MP 属常见长图，能过；
   * 更长的图由 safeScale() 降倍保住完整性。
   */
  static readonly MAX_PIXELS: number = 40000000;

  /**
   * 预览图的最大像素高度。
   *
   * 预览只有几百 vp 高，0.7 倍渲一张 1080×12000 的长图会产出约 8400px 高的位图
   * （真机上一张就几十 MB），每次改参数重画都在搬运这些**根本显示不到**的像素 ——
   * 这是切主题色/拨留白时掉帧的主因。
   * 超过这个高度就按比例降倍（最低 0.35，仍够看版式与文字轮廓）。
   */
  static readonly PREVIEW_MAX_PX_H: number = 2600;

  /**
   * 1:1 出图时的最低降倍系数。
   *
   * ⚠ 这里曾经写的是 0.5，与 `safeScale()` 自己的注释（"宁可小一点，也不能少一截"）
   *   自相矛盾：`MAX_PIXELS / px` 开方后若小于 0.5，`Math.max(0.5, k)` 会把它抬回去，
   *   于是实际像素量**仍然超过 40MP** —— 本来就只为防截断才降的倍，被这一抬又白降了，
   *   长图照旧少一截，而且用户完全看不出发生了什么。
   *   改成 0.25：40MP 的上限对应到 640MP 以下都能保住完整性，
   *   再长的图（约 1080×59 万像素）才会真正降不下去，那种长度本来也不该出单张长图。
   */
  static readonly MIN_FULL_SCALE: number = 0.25;

  /** 画框留白三档（vp）：紧凑 / 标准 / 宽松 */
  static readonly PAD_COMPACT: number = 8;
  static readonly PAD_NORMAL: number = 16;
  static readonly PAD_LOOSE: number = 24;

  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  @StorageProp('uiDensity') uiDensity: string = '';
  @StorageProp('uiWinH') uiWinH: number = 0;
  @StorageProp('grayTick') grayTick: number = 0;
  /**
   * App 主题色（设置里选的那个）。工坊的强调色以它为基准 ——
   * 之前这里一律写 `$r('app.color.brand')`，用户把主题换成墨绿/绛红后，工坊里还是品牌蓝，
   * 于是「工坊和 App 不是一套配色」。见 accentFill / accentInk。
   */
  @StorageProp('themeColor') themeColor: string = 'green';
  /**
   * 系统返回键转发（见 handleBack 注释）。
   *
   * 页面的 `onBackPress` 只有 `@Entry`（pages/Index.ets）会被回调，四个导出入口
   * 分处 Tab 页与二级页，页面侧挂不上钩子 —— 统一由 Index 判定「工坊开着」后自增本 tick，
   * 本组件 @Watch 收到再走 handleBack()。走 tick 而不在 Index 里直接关，是因为
   * 「正在写相册」只有工坊自己知道，判定必须留给它。
   */
  @StorageProp('exportBackTick') @Watch('onBackTick') backTick: number = 0;

  /** 标题（如「导出学业情况」） */
  @Prop title: string = '';
  /** 保存/分享用的文件名前缀（不含扩展名） */
  @Prop filePrefix: string = '';
  /** 参数版本号：页面每次改参数都 +1（@Watch 必须挂在变量声明上，不能挂在方法上） */
  @Prop @Watch('onRev') rev: number = 0;
  /** 底部说明（页面的"已选 N 项 · 生成后可预览再保存"） */
  @Prop hint: string = '';
  /** 参数为空 = 无法生成（0 项） */
  @Prop disabled: boolean = false;

  /** 参数面板（页面提供；本组件只负责排版与滚动容器）—— 传参必须用箭头包裹，见文件头第 1 条 */
  @BuilderParam params: () => void;
  /** 导出卡本体（离屏渲染用；页面提供的 @Builder）—— 传参必须用箭头包裹，见文件头第 1 条 */
  @BuilderParam card: () => void;

  onClose: () => void = () => {
  };

  /** 预览图（0.7 倍，仅供看版式） */
  @State private path: string = '';
  @State private generating: boolean = false;
  @State private failed: boolean = false;
  @State private busy: boolean = false;
  /** 'save' / 'share'：按钮上显示哪个在忙（不要靠文案里 indexOf 猜） */
  @State private busyKind: string = '';
  /**
   * 预览适配方式：'fit' 整张塞进去（默认，看版式）/ 'width' 按宽度铺满、纵向可滚（看细节）。
   *
   * 长图按 fit 塞进一屏时字会小到看不清，用户想核对「底部那行到底有没有」就得按宽度看。
   * 这是纯预览侧的事，与导出结果无关，所以不占页面的参数位、也不用 rev 通知重画。
   */
  @State private previewMode: string = 'fit';
  /**
   * 预览图的宽高比（w/h），供「按宽度」模式显式定高。
   *
   * ⚠ 不能只给 `Image.width('100%')` 让它自己算高：`Scroll` 的纵向约束是无限的，
   *   `Image` 在无限约束下会退化成"用原始像素高"—— 一张 0.7 倍的长图在这里仍可能被
   *   按原比例撑到几万 vp，或者被 `objectFit(Fill)` 压扁成一条。显式给比例，
   *   高度 = 可用宽 / 比例，长图才有正确的滚动高度。
   *   `imageSize()` 只读图像头（getImageInfo），不整幅解码，代价很低。
   */
  @State private previewRatio: number = 0;
  /**
   * 外观参数（工坊自己的镜像状态）。
   *
   * 写 AppStorage 后如果只靠 @StorageProp 读回来，第一次点会"没反应"（要等下一轮刷新），
   * 所以本地也留一份：点下去立即变色，同时广播给各页导出卡重画。
   */
  @State private padMode: string = ExportStyle.padMode();
  @State private signOn: boolean = ExportStyle.signOn();
  @State private roundOn: boolean = ExportStyle.roundOn();
  @State private tintKey: string = ExportStyle.tintKey();
  
  private timerId: number = -1;
  private genId: number = 0;
  /** 上一次预览用的倍率与成品像素高：`previewScale()` 据此自适应降倍 */
  private previewScaleUsed: number = 0.7;
  private previewPxH: number = 0;
  /**
   * 与 `this.path` **同一次赋值写下**的倍率。
   *
   * 不能拿 `previewScaleUsed` 反推当前这张预览的倍率：那个字段由
   * `updateRatio()` 的异步回调填（读完图像头才写），在"预览刚生成、尺寸还没读回来"
   * 这段窗口里它是**上一张**的倍率，而 `this.path` 已经是新图 ——
   * `safeScale()` 拿错除数，反推出的 1:1 像素量就会差一个档位，长图照样被截。
   * 这里在 `this.path = p` 的同一行记下来，两者永远成对。
   */
  private pathScale: number = 0;
  /** 本轮 regen 实际用的倍率（异步回调里要按"渲这张时的倍率"记账，不能读可能已变的字段） */
  private previewScaleUsedNow: number = 0.7;
  /** 忙时被推迟的预览重画（见 regen 里的 busy 分支） */
  private pendingRegen: boolean = false;
  /**
   * 组件是否已销毁。
   *
   * `regen()` 里有两次 await（离屏快照 + 写盘），用户在出图中途按返回关掉工坊时，
   * 组件已经 `aboutToDisappear`，但那次 await 还会回来 —— 回来后照样把路径赋给
   * `this.path`，而回收逻辑（`aboutToDisappear` 里的 discard）早就跑完了，
   * 于是这张图永远留在 cacheDir 里。每次"进了就退"漏一张 5~30MB 的长图。
   * 所有异步收尾都必须先看这个标记。
   */
  private destroyed: boolean = false;
  /**
   * 上一次分享用的原图（**故意不立即删**，见 share() 里的说明）。
   *
   * `controller.show()` 一返回不代表目标应用已经读完文件 —— 立刻 unlink
   * 会让分享出去的是张空白图。这里留到下一次分享 / 关闭工坊时再清。
   */
  private shareKeep: string = '';
  private readonly PREVIEW_SCALE: number = 0.7;
  private readonly DEBOUNCE_MS: number = 220;

  aboutToAppear(): void {
    // 全屏层要盖住底部导航：置位后 FloatingTabBar 直接按「已隐藏」渲染
    AppStorage.setOrCreate<boolean>(ExportStudio.KEY_OVERLAY, true);
    // 首帧还没提交时离屏渲染会拍到空白：延后一点再出第一张预览
    this.schedule(140);
  }

  aboutToDisappear(): void {
    // 必须在最前面：后面所有异步收尾都靠它判断"要不要把结果扔掉"
    this.destroyed = true;
    AppStorage.setOrCreate<boolean>(ExportStudio.KEY_OVERLAY, false);
    if (this.timerId >= 0) {
      clearTimeout(this.timerId);
      this.timerId = -1;
    }
    // 关掉就清掉预览图（cacheDir 里不该留垃圾）
    ImageExport.discard(this.path);
    // 分享用的原图也一并清：此时面板早已关掉，删掉不会影响任何在途读取
    if (this.shareKeep.length > 0) {
      ImageExport.discard(this.shareKeep);
      this.shareKeep = '';
    }
  }

  /**
   * 系统返回键 / 侧滑返回：优先关工坊，而不是直接把整个页面 pop 掉。
   *
   * 只能挂在 `@Entry` 上 —— 这四处里 AcademicPage/ScheduleView/ScoreView 是 Tab 页，
   * 本来就没有 onBackPress；但页面侧会在 `onBackPress`/`onBackPressed` 里转调
   * `ExportStudio.handleBack()`，把「全屏层开着时先关层」这条语义补齐。
   *
   * @returns true = 已消费，调用方不要再 pop 页面
   */
  handleBack(): boolean {
    if (this.busy) {
      // 正在写相册/拉起分享：这时候抽掉界面会让 Promise 回调打到已销毁的组件上
      Notify.warn(this.getUIContext(), T('正在处理，请稍候'));
      return true;
    }
    this.onClose();
    return true;
  }

  /**
   * 系统返回键（由 Index.onBackPress 转发过来）。
   *
   * ⚠ 首帧的 tick 是 0、`@Watch` 不会触发；后续每按一次返回自增 1，
   *   这里只管转调，不做「是不是第一次」之类的判断 —— 一次按键对应一次 tick。
   */
  private onBackTick(): void {
    this.handleBack();
  }

  /** rev 变化 = 页面参数变了 → 抖动后重画 */
  private onRev(): void {
    this.schedule(this.DEBOUNCE_MS);
  }

  /**
   * 记录预览图宽高比（'width' 预览定高 + safeScale 反推都用它）。
   *
   * 失败就置 0 —— 调用方看到 0 会退回"自适应/按原尺寸"，不会因为一个读不到的头信息把预览搞崩。
   * 不 await 到 regen 的关键路径上：量尺寸是"锦上添花"，慢一点没关系，但别拖住出图。
   */
  private updateRatio(path: string, usedScale: number): void {
    ImageExport.imageSize(path).then((s: ImageSize) => {
      if (this.path !== path) {
        // 期间又换了新图：这张的尺寸不要覆盖新图的
        return;
      }
      this.previewRatio = (s.width > 0 && s.height > 0) ? s.width / s.height : 0;
      // 供 previewScale() 自适应：记下"这张图是用多大倍率渲的、渲出来有多高"，
      //   下次就知道该不该再降倍（长图每次重画都搬几十 MB 像素是掉帧主因）
      this.previewScaleUsed = usedScale;
      this.previewPxH = s.height;
    }).catch(() => {
      // 期间又换了新图：这张的失败不该把新图已经量好的比例清掉，
      // 否则「按宽度」预览会在下一次成功量尺寸之前突然退化成默认高度
      if (this.path !== path) {
        return;
      }
      this.previewRatio = 0;
    });
  }

  private schedule(delay: number): void {
    // 已销毁：再起定时器只会得到一次"给不存在组件赋值"的回调
    if (this.destroyed) {
      return;
    }
    if (this.timerId >= 0) {
      clearTimeout(this.timerId);
    }
    this.timerId = setTimeout(() => {
      this.timerId = -1;
      // 定时器回调在组件之外执行：任何漏出的异常都会变成进程级崩溃（闪退），必须自己兜住
      this.regen().catch(() => {
      });
    }, delay);
  }

  /**
   * 预览倍率：按上一次预览图的高度自适应，避免长图每次都渲一遍全分辨率。
   *
   * 逻辑：上一次的成品高度已知（`previewPxH`），若超过 `PREVIEW_MAX_PX_H` 就把倍率
   * 按比值压下来，下限 0.35（再低文字就看不清了，那就失去"预览"的意义）。
   * 首次（还没有上次数据）用默认 0.7。
   *
   * 注意：这里改的是**预览倍率**，`safeScale()` 反推 1:1 尺寸时用的也是这个值，
   * 所以两者必须同源 —— 否则算出来的像素量会偏掉一个数量级，长图又被截。
   */
  private previewScale(): number {
    if (this.previewPxH <= 0) {
      return this.PREVIEW_SCALE;
    }
    if (this.previewPxH <= ExportStudio.PREVIEW_MAX_PX_H) {
      return this.PREVIEW_SCALE;
    }
    const k: number = ExportStudio.PREVIEW_MAX_PX_H / this.previewPxH;
    const next: number = this.previewScaleUsed * k;
    return Math.max(0.35, Math.floor(next * 100) / 100);
  }

  private uiCtx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  /**
   * px → vp，带缓存（顶部 / 底部各一个槽位）。
   *
   * `build()` 里两处安全区 padding 都在布局阶段取值，而 `getUIContext()` 是个跨层调用
   * （每次都要过一遍 UI 实例表），一帧里被调两次、连续拨外观时每秒几十次。
   * px 值在窗口不变时是常量，缓存到「入参没变就直接返回」即可，行为完全等价。
   *
   * ⚠ 必须是**两个槽位**，不能共用一个：`build()` 里先读 bottomInset、后读 topInset，
   *   手机上这两个值通常不相等，单槽缓存会每次都被对方冲掉 —— 缓存恒失效，
   *   白多一次比较，等于没做。
   */
  private insetCacheTopPx: number = -1;
  private insetCacheTopVp: number = 0;
  private insetCacheBottomPx: number = -1;
  private insetCacheBottomVp: number = 0;

  private insetTopVp(): number {
    if (this.insetCacheTopPx !== this.topInsetPx) {
      this.insetCacheTopPx = this.topInsetPx;
      this.insetCacheTopVp = this.getUIContext().px2vp(this.topInsetPx);
    }
    return this.insetCacheTopVp;
  }

  private insetBottomVp(): number {
    if (this.insetCacheBottomPx !== this.bottomInsetPx) {
      this.insetCacheBottomPx = this.bottomInsetPx;
      this.insetCacheBottomVp = this.getUIContext().px2vp(this.bottomInsetPx);
    }
    return this.insetCacheBottomVp;
  }

  private wide(): boolean {
    return this.uiSizeClass === DeviceForm.EXPANDED || this.uiSizeClass === DeviceForm.HUGE;
  }

  private paramsWidth(): number {
    return this.uiSizeClass === DeviceForm.HUGE ? 400 : 340;
  }

  // ── 工坊配色（与 App 主题色保持一致） ───────────────────────────────
  //
  // 两条线，各管一件事：
  //   · accentFill —— **填充类**强调色（选中胶囊底、Toggle 选中色、保存按钮、恢复默认）
  //     默认跟 App 主题色；一旦用户把导出主题色切到非默认档（蓝以外的四档），
  //     就跟到那一档，让"工坊里的按钮"和"导出的图"是同一条视觉线。
  //     四档色标都是低明度深色，白字压得住（见 ExportStyle.TINT_MAP 的对比度表）。
  //   · accentInk —— **文字/描边**类强调色，恒用 App 主题色。
  //     不能跟着导出档走：那四档是深色，铺在深色底（bg_page #0D1218）上等于没画。
  private accentFill(): string {
    const k: string = this.tintKey;
    if (k.length > 0 && k !== ExportStyle.TINT_BLUE) {
      return ExportStyle.tintStops(k)[1];
    }
    return Theme.colorOf(this.themeColor);
  }

  /** 强调色实底上的字色：交给 Theme.onColor 按明度选黑/白，别写死 Color.White */
  private accentOn(): string {
    return Theme.onColor(this.accentFill());
  }

  private accentInk(): string {
    return Theme.colorOf(this.themeColor);
  }

  /**
   * 外观参数条（styleParams）的确定高度（vp）。
   *
   * ⚠ 必须是常量：它用于**反推上面那个 Scroll 的显式高度**。
   *   若改成"由内容撑开"，Scroll 拿到的是未知高度，`layoutWeight` 在未知父高下会解析成 0
   *   —— 参数列表整块消失（本项目在「学期档案」「面板百分比高度」上各踩过一次）。
   *   styleParams 里每一行都写了 `.height()`，加起来就是本值，改行高要同步改这里。
   */
  static readonly STYLE_H: number = 186;

  /** 页面自己的参数列表可用的高度（工坊参数区总高减去外观条，再留 10vp 给外层的上下内边距） */
  private paramsScrollH(limit: number): number {
    return Math.max(96, limit - ExportStudio.STYLE_H - 10);
  }

  /**
   * 窄屏参数面板的高度上限（vp，不是百分比）。
   *
   * ⚠ 不要写 `constraintSize({ maxHeight: '36%' })`：百分比按"父组件高度"解析，
   *   而父链是 `Column(高 100%) → Column(高由内容撑开) → Scroll`，
   *   中间那层高度由内容决定 ⇒ 百分比拿不到基准，实测解析成 0 或直接失效，
   *   两种结果都难看（参数面板整块消失 / 把预览压成一条缝）。
   *   这里用窗口实高算一个确定值：手机竖屏约 0.38 屏，夹在 170~340vp。
   *
   *   0.34 → 0.38 → 0.44 的由来：外观那一组一直在长。
   *   0.38 时是三行（留白 + 两个开关）；2.10.28 又加了「配色」一行色点（约 42vp），
   *   0.38 会让最底下的「圆角」滑到折线以下 —— 用户以为没有这一项，就报"开关点不到"。
   *
   *   2.10.31 起外观条**不再随参数列表滚动**（见 paramsBox）：它固定贴在参数区底部，
   *   这里的高度必须再留出 `STYLE_H` 那一块，否则 Scroll 被压到几十 vp、页面自己的
   *   勾选项一屏只看得到两条。下限因此从 190 抬到 `STYLE_H + 96`。
   */
  private paramsLimit(): number {
    const h: number = this.uiWinH > 0 ? this.uiWinH : 720;
    const floor: number = ExportStudio.STYLE_H + 96;
    return Math.min(430, Math.max(floor, Math.round(h * 0.46)));
  }

  /** 宽屏参数列的上限：整屏减去顶栏/操作条/安全区，同样不用百分比（理由见 paramsLimit） */
  private wideParamsLimit(): number {
    const h: number = this.uiWinH > 0 ? this.uiWinH : 720;
    return Math.max(240, Math.round(h - 170));
  }

  /** 重画预览（防抖后调用；本身就是幂等的） */
  private async regen(): Promise<void> {
    if (this.disabled) {
      // 0 项：不出图，直接清掉旧图，避免"明明没勾还显示着上一版"
      ImageExport.discard(this.path);
      this.path = '';
      this.pathScale = 0;
      this.previewRatio = 0;
      this.failed = false;
      this.generating = false;
      return;
    }
    if (this.busy) {
      // 正在出原图（保存/分享）：此时再插一次预览快照＝两份长图位图同时挂在内存里，
      // 真机上就是明显的卡顿甚至 OOM。推迟到忙完再补一次 —— 用户此刻的注意力在
      // "存到哪去了"，不需要预览跟着变。
      this.pendingRegen = true;
      return;
    }
    const my: number = ++this.genId;
    this.generating = true;
    // 本次实际用的倍率要留到回调里（期间 previewScale() 可能已被下一次改动影响）
    const scale: number = this.previewScale();
    this.previewScaleUsedNow = scale;
    try {
      const p: string = await ImageExport.snapshotFromBuilder(
        this.uiCtx(), this.getUIContext(), this.card, 'studio_preview', scale);
      if (my !== this.genId) {
        // 已经有更新的一次请求：这张是过期结果，删掉别留着占地方
        ImageExport.discard(p);
        return;
      }
      if (this.destroyed) {
        // 组件已销毁：回收逻辑早跑完了，这张没人管 —— 当场删掉，否则泄漏在 cacheDir
        ImageExport.discard(p);
        return;
      }
      if (p.length === 0) {
        this.failed = true;
      } else {
        this.failed = false;
        const old: string = this.path;
        this.path = p;
        // 与 path 成对写入：safeScale() 靠它把预览像素还原成 1:1 尺寸
        this.pathScale = this.previewScaleUsedNow;
        // 登记为"在用"：写盘时的 pruneExports 只按 mtime 删最旧的一张，
        // 它不知道哪张正显示在预览区 —— 保存/分享会顺手写一张新图，
        // 那一瞬间"最旧"的往往就是这张预览，删掉就是"存完图回来预览变空白"。
        ImageExport.protect(p);
        ImageExport.discard(old);
        // 顺手记下宽高比与成品高度：'width' 预览、safeScale()、previewScale() 都要用
        // （只读图像头，不整幅解码）
        this.updateRatio(p, this.previewScaleUsedNow);
      }
    } catch (e) {
      if (my === this.genId) {
        this.failed = true;
      }
      LogStore.log('导出', '预览', '失败', LogStore.errorOf(e as Object));
    } finally {
      if (my === this.genId) {
        this.generating = false;
      }
    }
  }

  /**
   * 按 1:1 重新出图（保存/分享用；预览是 0.7 倍，不能直接拿去存）。
   *
   * ── 「图太大时底部被遮住」的成因与对策 ──
   * `createFromBuilder` 会把 builder 渲到一块**独立离屏画布**上，画布高度就是内容高度，
   * 所以长图本身不会被屏幕高度裁掉。但 SDK 在 `SnapshotOptions.scale` 里写明：
   * 「Avoid capturing images that are excessively large … If the size of the image to capture
   *   exceeds device-specific underlying limits, the capture will fail.」
   * 失败有两种表现：直接走 catch（用户看到"生成失败"），或按上限截断后仍返回一张图
   * （用户看到"底部信息没了"）—— 后者正是报障里说的"图片过大时底部被遮挡"。
   *
   * 所以这里**不调 scale，而是先算一个安全 scale**：由预览图（已知 0.7 倍）的像素尺寸
   * 还原 1:1 的总像素，再按上限反推最大可用倍数。像素量控制在限内，
   * 得到的仍是「一张完整长图」，不会被截；只有极端长图才会降分辨率，
   * 而那是唯一能保住"内容完整"的取舍（宁可小一点，也不能少一截）。
   */
  private async fullImage(): Promise<string> {
    return await ImageExport.snapshotFromBuilder(
      this.uiCtx(), this.getUIContext(), this.card, 'studio_full', await this.safeScale());
  }

  /**
   * 反推安全缩放：让 1:1 的像素总量落进 `MAX_PIXELS`。
   *
   * ⚠ 必须**先保证有预览图**：这里靠预览图反推 1:1 的尺寸，预览还没出来
   *   （首次进入立刻点保存、或上次预览失败）时 `this.path` 是空的，直接返回 1
   *   ＝回到"原尺寸出图"，长图照样被截 —— 而用户恰恰是"觉得图长才来点保存的"。
   *   所以路径为空时先补一张预览（只为拿尺寸，不改变 UI），再算。
   *
   * ⚠⚠ **除数必须是"渲这张预览时用的倍率"**，不能写死 PREVIEW_SCALE。
   *   预览倍率现在会按图高自适应降到 0.35（见 previewScale），拿 0.7 去除会让
   *   反推出的 1:1 像素量只有真实值的 1/4，算出来的 k 偏大 ⇒ 以为"还能再大一档" ⇒
   *   一保存又被截。这就是把常量换成 `previewScaleUsedNow` 的原因。
   *
   * 上限取 40MP：1080×12000 ≈ 13MP 属常见长图、能过；再往上就要降倍。
   * 识别不到尺寸时仍保守返回 1（= 老行为，不引入新失败）。
   */
  private async safeScale(): Promise<number> {
    let probe: string = this.path;
    let temp: string = '';
    // 拿现成预览时用它**自己的**倍率（`pathScale` 与 `path` 同批写入）；
    // 临时补拍时用当次倍率（下面覆盖）。都不行才退回常量，绝不拿"上一张的倍率"硬套。
    let baseScale: number = this.pathScale > 0 ? this.pathScale
      : (this.previewScaleUsed > 0 ? this.previewScaleUsed : this.PREVIEW_SCALE);
    if (probe.length === 0) {
      // 只为量尺寸而出一张：用完即删，不写进 this.path（否则会和正在跑的 regen 抢状态）
      const sc: number = this.previewScale();
      try {
        temp = await ImageExport.snapshotFromBuilder(
          this.uiCtx(), this.getUIContext(), this.card, 'studio_probe', sc);
        probe = temp;
        baseScale = sc;
      } catch (e) {
        return 1;
      }
    }
    try {
      if (probe.length === 0) {
        return 1;
      }
      const s: ImageSize = await ImageExport.imageSize(probe);
      if (s.width <= 0 || s.height <= 0) {
        return 1;
      }
      // 1:1 尺寸 = 预览尺寸 / 渲这张预览用的倍率；面积按 scale² 缩放
      const fullW: number = s.width / baseScale;
      const fullH: number = s.height / baseScale;
      const px: number = fullW * fullH;
      if (px <= ExportStudio.MAX_PIXELS) {
        return 1;
      }
      const k: number = Math.sqrt(ExportStudio.MAX_PIXELS / px);
      // 下限见 MIN_FULL_SCALE 的注释：这是"保完整"和"保清晰"之间唯一该让步的方向 ——
      // 图糊一点用户还能放大看，少一截就是数据缺失，且无从补救。
      return Math.max(ExportStudio.MIN_FULL_SCALE, Math.floor(k * 100) / 100);
    } catch (e) {
      return 1;
    } finally {
      // 只为量尺寸的临时图，量完就删（probe 若是 this.path 则 temp 为空，不会误删预览）
      if (temp.length > 0) {
        ImageExport.discard(temp);
      }
    }
  }

  private async save(): Promise<void> {
    if (this.busy || this.disabled) {
      return;
    }
    this.busy = true;
    this.busyKind = 'save';
    let full: string = '';
    try {
      full = await this.fullImage();
      if (full.length === 0) {
        Notify.fail(this.getUIContext(), T('生成'));
        return;
      }
      const r: ExportResult = await ImageExport.saveToAlbum(
        this.uiCtx(), full, this.filePrefix.length > 0 ? this.filePrefix : 'export');
      if (r.success) {
        Notify.ok(this.getUIContext(), r.message);
      } else if (r.message.length > 0) {
        Notify.warn(this.getUIContext(), r.message);
      }
      // saveToAlbum 是**读完内容才返回**（弹窗给的是目标 URI，内容自己 copy / 或走文档选择器），
      // 所以这里删源文件是安全的。但成功/降级/取消都要删 —— 放在 finally 统一收。
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      // 必须记日志：保存链路有两级降级（相册 → 文档选择器），出问题时"点了没反应"
      // 和"降级也失败了"在界面上长得一样，只有日志能分开
      LogStore.log('导出', '保存', '失败', err.code !== undefined ? `${err.code} ${err.message}` : LogStore.errorOf(e as Object));
      Notify.fail(this.getUIContext(), T('保存'));
    } finally {
      // 非空就删：中途失败时这张也是垃圾，留着只会让 cacheDir 里堆长图
      ImageExport.discard(full);
      this.busy = false;
      this.busyKind = '';
      // 忙期间被推迟的预览重画，现在补上（只补一次，多次改动合并成一次出图）
      if (this.pendingRegen) {
        this.pendingRegen = false;
        this.schedule(this.DEBOUNCE_MS);
      }
    }
  }

  private async share(): Promise<void> {
    if (this.busy || this.disabled) {
      return;
    }
    // ⚠ 上一次分享留下的原图必须在**进入本次分享前**取出来。
    //   若等到 finally 再读 `this.shareKeep`，它已经在成功分支里被本次结果覆盖，
    //   `shareKeep !== full` 这个判断就会指向"刚生成、正要分享的那张"
    //   ⇒ 当场 unlink，分享出去是空白图（2.10.28 的回归就出在这里）。
    const prevKeep: string = this.shareKeep;
    this.busy = true;
    this.busyKind = 'share';
    let full: string = '';
    try {
      full = await this.fullImage();
      if (full.length === 0) {
        Notify.fail(this.getUIContext(), T('生成'));
        return;
      }
      const data: systemShare.SharedData = new systemShare.SharedData({
        utd: utd.UniformDataType.PNG,
        uri: FileDownloader.uriOf(full),
        title: this.filePrefix
      });
      const controller: systemShare.ShareController = new systemShare.ShareController(data);
      await controller.show(this.uiCtx(), {
        previewMode: systemShare.SharePreviewMode.DEFAULT,
        selectionMode: systemShare.SelectionMode.SINGLE
      });
      // ⚠ 这里**不能**删 full：`controller.show()` 返回时分享面板可能才刚拉起来，
      //   目标应用拿的是这个 URI，此刻文件没了就是「分享出去是张空白图」。
      //   改成"留着，等下一次分享/关闭工坊时再删" —— 最多滞留一张，不会越堆越多。
      this.shareKeep = full;
      // 同时登记为"在用"：从"交给分享面板"到"目标应用读完"之间，
      // 任何一次写盘都可能触发 pruneExports，把它当成最旧的那张删掉。
      ImageExport.protect(full);
      full = '';
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      LogStore.log('导出', '分享', '失败', `${err.code} ${err.message}`);
      Notify.fail(this.getUIContext(), T('分享'));
    } finally {
      // 只删**上一次**那张。本次成功时 shareKeep 已是新图，不能用它当"要删的对象"。
      if (prevKeep.length > 0 && prevKeep !== this.shareKeep) {
        ImageExport.discard(prevKeep);
      }
      // full 非空 = 中途失败（没交给分享面板），这份可以直接删
      ImageExport.discard(full);
      this.busy = false;
      this.busyKind = '';
      if (this.pendingRegen) {
        this.pendingRegen = false;
        this.schedule(this.DEBOUNCE_MS);
      }
    }
  }

  // ── 顶栏：左「返回」、中标题、右「保存 / 分享」──
  //
  // 布局为什么把操作挪到顶栏：
  //   · 它们是这张图的**终点动作**，用户看完整张图才去按，而底部那条操作栏
  //     一直占着 60~80vp（还带安全区），把预览高度吃掉一截 —— 长图恰恰最缺高度；
  //   · 顶栏右上是"页面级动作"的固定位置（各页的「导出」胶囊也在右上），
  //     两个动作放这里不用重新学。
  //   · 底部只留一行提示（已选 N 项），它是要读的，不是要按的。
  //
  // 按钮尺寸：原来主按钮 46 高整宽、次按钮 46 高 1/3 宽；现在是 30 高的胶囊，
  // 顶栏一行放得下。**命中区没有缩到 30**：见下方的 hitPad。
  @Builder
  header() {
    Row() {
      // 返回：工坊的唯一退出入口。
      //   ⚠ 原来这里是「左返回 + 右 ×」两个按钮，但两者都调 onClose —— 同一个动作给两个按钮，
      //     用户会以为"是不是有区别"，反而两个都不敢点。现在只留返回：位置在左上，
      //     和各二级页的 BackButton 一致，比缩在右上角的 × 好找得多。
      Row() {
        Image($r('app.media.chevron_left'))
          .width(18)
          .height(18)
          .fillColor($r('app.color.text_primary'))
      }
      .width(34)
      .height(34)
      .justifyContent(FlexAlign.Center)
      .borderRadius(17)
      .backgroundColor($r('app.color.bg_chip'))
      // 忙时置灰：抽掉界面会让写相册的 Promise 回调打到已销毁的组件上（handleBack 里还会拦一次）
      .opacity(this.busy ? 0.45 : 1)
      .onClick(() => {
        this.handleBack();
      })

      Column() {
        Text(this.title)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        // 副标题：窄屏太窄时不硬塞说明文字（说明是"可选的"），让位给标题。
        //   ⚠ 不要在这里再放一遍 `hint`：底部已经有一份，同一句话上下各一条像界面出错。
        Text(this.wide() ? T('左侧调整参数，右侧实时预览') : T('上方为预览，下方可随时调整参数'))
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 2 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .padding({ left: 10, right: 8 })

      // 右上：保存（主）
      this.topAction('save')

      // 右上：分享（次）
      this.topAction('share')
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 12, right: 12, top: 6, bottom: 6 })
  }

  /**
   * 顶栏动作胶囊。
   *
   * ⚠ `kind` 只做常量区分（'save' / 'share'），**所有会变的量都在体内读 this**
   *   —— `@Builder` 的值参数不登记依赖，把 `busy` / `busyKind` 当参数传进来，
   *   按下之后按钮上的文字永远不会变成"保存中…"（这正是上一版的问题）。
   */
  @Builder
  topAction(kind: string) {
    // 外圈 40 高（只负责命中区）+ 内圈 30 高的胶囊（负责视觉）——
    // 不能靠给胶囊本身加 padding 来放大命中区：那会把胶囊也一起撑大，顶栏就回到原来的高度了
    Row() {
      Row() {
        if (this.busy && this.busyKind === kind) {
          LoadingProgress()
            .width(12)
            .height(12)
            .color(kind === 'save' ? this.accentOn() : $r('app.color.text_primary'))
            .margin({ right: 4 })
        } else if (kind === 'share') {
          Image($r('app.media.share'))
            .width(13)
            .height(13)
            .fillColor($r('app.color.text_primary'))
            .margin({ right: 4 })
        }
        Text(this.busy && this.busyKind === kind
          ? this.busyShort(kind)
          : (kind === 'save' ? T('保存') : T('分享')))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(kind === 'save' ? this.accentOn() : $r('app.color.text_primary'))
          .maxLines(1)
      }
      .height(30)
      .padding({ left: 12, right: 12 })
      .borderRadius(15)
      .backgroundColor(kind === 'save' ? this.accentFill() : $r('app.color.bg_chip'))
      .opacity(this.disabled || this.busy ? 0.55 : 1)
    }
    .height(40)
    .padding({ left: 8 })
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      if (this.disabled || this.busy) {
        return;
      }
      if (kind === 'save') {
        this.save();
      } else {
        this.share();
      }
    })
  }

  /**
   * 顶栏胶囊内的忙态短文案。
   *
   * 顶栏一行放不下"正在生成原图…"（会和标题、另一个胶囊抢宽度，最后全被省略号截掉），
   * 这里只给两个字 + "中"，具体在做什么由转圈图标表达。
   */
  private busyShort(kind: string): string {
    return kind === 'save' ? T('保存中') : T('分享中');
  }

  // ── 预览工具条：适配方式 + 当前页数 ──
  //
  // 「整张塞进去」看得全但看不清字，「按宽度铺满」能逐行核对细节 ——
  // 用户报过「图太大时底部信息被遮住」，先给他一个能拉到底看清楚的视图，
  // 再看导出结果，才能分清是"预览没显示"还是"生成的图真被裁了"。
  @Builder
  previewTools() {
    Row() {
      Text(T('预览'))
        .fontSize(11)
        .fontColor($r('app.color.text_secondary'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Row() {
        Text(T('整张'))
          .fontSize(11)
          .fontColor(this.previewMode === 'fit' ? this.accentOn() : $r('app.color.text_secondary'))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(11)
          .backgroundColor(this.previewMode === 'fit' ? this.accentFill() : Color.Transparent)
          .onClick(() => {
            this.previewMode = 'fit';
          })
        Text(T('按宽度'))
          .fontSize(11)
          .fontColor(this.previewMode === 'width' ? this.accentOn() : $r('app.color.text_secondary'))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(11)
          .backgroundColor(this.previewMode === 'width' ? this.accentFill() : Color.Transparent)
          .onClick(() => {
            this.previewMode = 'width';
          })
      }
      .padding(2)
      .borderRadius(13)
      .backgroundColor($r('app.color.bg_chip'))
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 2, right: 2, bottom: 6 })
  }

  // ── 预览区 ──
  @Builder
  previewBox() {
    Column() {
      // 工具条只在有图时给：空态/失败态没有"适配方式"可讲，多一行按钮只会让人以为坏了
      if (this.path.length > 0) {
        this.previewTools()
      }
      Stack({ alignContent: Alignment.Center }) {
        if (this.path.length > 0) {
          if (this.previewMode === 'width') {
            // 按宽度：宽度铺满、纵向可滚 —— 长图底部那几行终于能看到
            Scroll() {
              Image(FileDownloader.uriOf(this.path))
                .width('100%')
                // 有比例就按比例定高（长图才能正确滚动）。
                //   用 aspectRatio 而不是 calc：ArkUI 的 calc 不支持乘除，写 `100% * 3` 会解析成 0。
                //   比例未就绪时给一个近似的卡片比例兜底（`objectFit(Contain)` 只会留白、不会变形），
                //   不要传 undefined —— `aspectRatio` 收到 undefined 的行为没有明确契约。
                .aspectRatio(this.previewRatio > 0 ? this.previewRatio : 0.45)
                .objectFit(ImageFit.Contain)
                .interpolation(ImageInterpolation.High)
                .draggable(false)
            }
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Auto)
            .edgeEffect(EdgeEffect.Spring)
            .align(Alignment.Top)
          } else {
            Image(FileDownloader.uriOf(this.path))
              .width('100%')
              .height('100%')
              .objectFit(ImageFit.Contain)
              .interpolation(ImageInterpolation.High)
              .draggable(false)
          }
        } else if (this.disabled) {
          Text(T('请至少选择一项内容'))
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
        } else if (this.failed) {
          Column() {
            Text(T('预览生成失败'))
              .fontSize(13)
              .fontColor($r('app.color.state_warn'))
            Text(T('点这里重试'))
              .fontSize(12)
              .fontColor(this.accentInk())
              .margin({ top: 8 })
              .padding({ left: 14, right: 14, top: 5, bottom: 5 })
              .borderRadius(12)
              .backgroundColor($r('app.color.bg_chip'))
              .onClick(() => {
                this.schedule(0);
              })
          }
        } else {
          // 首次出图：骨架位（没有它，空白区看起来像"卡死"）
          Column() {
            LoadingProgress()
              .width(24)
              .height(24)
              .color($r('app.color.text_secondary'))
            Text(T('正在生成预览…'))
              .fontSize(11)
              .fontColor($r('app.color.text_secondary'))
              .margin({ top: 8 })
          }
        }

        // 重画中的角标：不遮内容（用户要能对比新旧），只提示"还在更新"
        if (this.generating && this.path.length > 0) {
          Row() {
            LoadingProgress()
              .width(12)
              .height(12)
              .color($r('app.color.text_secondary'))
            Text(T('更新中…'))
              .fontSize(11)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: 5 })
          }
          .padding({ left: 8, right: 10, top: 4, bottom: 4 })
          .borderRadius(12)
          .backgroundColor($r('app.color.bg_card'))
          .position({ x: 10, y: 10 })
        }
      }
      .width('100%')
      .layoutWeight(1)
      .padding(8)
      .borderRadius(14)
      .backgroundColor($r('app.color.bg_chip'))
      .clip(true)
    }
    .width('100%')
    .height('100%')
  }

  // ── 参数面板（滚动容器由本组件统一给，页面只管往里放行） ──
  //
  // ⚠ 滚动条必须是 Auto，不能是 Off：窄屏下这个面板只有约 1/3 屏高，
  //   而四页的参数（勾选项 + 三个外观开关）加起来一定超出 —— 不露出滚动条，
  //   用户根本不知道下面还有「外观」那一组，会以为工坊只有半屏功能。
  @Builder
  paramsBox() {
    Column() {
      // ⚠ 外观条**不能**放进下面这个 Scroll —— 它就是「留白 / 底部署名 / 圆角点了没反应」的一半真因：
      //   页面自己的勾选项一多（学业页八项、成绩页几十门课），外观那四行就被推到滚动区最底部，
      //   得先滚到底才看得见；而 Scroll 的惯性/回弹期内的点击会被吞掉，用户点了就是"没反应"。
      //   改成：上面一屏滚页面参数（显式高度，不靠 layoutWeight 赌父高），下面固定一条外观条。
      Scroll() {
        Column() {
          this.params()
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 6, right: 6, bottom: 6 })
      }
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring)
      .width('100%')
      .height(this.paramsScrollH(this.wide() ? this.wideParamsLimit() : this.paramsLimit()))
      .align(Alignment.Top)

      this.styleParams()
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // ── 外观参数（工坊统一提供，四页共用） ──
  //
  // 值写 AppStorage，各页导出卡用 @StorageProp 读 —— 拨一下，卡片内部真的会变，
  // 而工坊拿不到卡片内部结构（builder 在页面里），这是唯一可行的通道。
  // 见 common/ExportStyle.ets 的注释。
  //
  // ⚠⚠ 分隔控件**不能**写成 `segItem(label, on: boolean, tap)`。
  //   带值参数的 `@Builder` 只按传入的那份快照画，**不登记响应式依赖**：
  //   点「紧凑」后 `this.padMode` 变了、AppStorage 也写了、预览图重画了，
  //   但这个胶囊的高亮永远停在旧值上 —— 就是用户报的「点了没反应」。
  //   正确写法：只传「这一格代表哪个值」，`on` 在 builder 体内由 `this.padMode` 现算，
  //   读 state 时才建立依赖，值一变这格才真的重画。
  @Builder
  segItem(label: string, mode: string) {
    Text(label)
      .fontSize(12)
      // 体内读 this.padMode：依赖在此登记（值参数做不到这件事）
      .fontColor(this.padMode === mode ? this.accentOn() : $r('app.color.text_secondary'))
      .height(30)
      .textAlign(TextAlign.Center)
      .padding({ left: 12, right: 12 })
      .borderRadius(15)
      .backgroundColor(this.padMode === mode ? this.accentFill() : Color.Transparent)
      .maxLines(1)
      .onClick(() => {
        this.setPad(mode);
      })
  }

  /**
   * 主题色色点。
   *
   * 同样只传「这一格代表哪个色」，选中态在体内读 `this.tintKey` 现算（理由见 segItem）。
   * 色点不用文字标签：五个色块并排，色相本身就是信息；加标签反而要五个新词条，
   * 且中英文下宽度不可控。选中态用**外圈环**而不是勾 —— 深色底上画白勾，
   * 在白/浅色主题下会糊成一块。
   */
  @Builder
  tintDot(key: string) {
    Stack({ alignContent: Alignment.Center }) {
      // 外环：只在选中时出现（未选中留空位，避免选中时整行宽度跳动）
      //   环色恒用 App 主题色（accentInk），不能跟 accentFill：填色跟到导出档时，
      //   环和它圈住的那个色点同色，选中态就直接消失了。
      Circle()
        .width(30)
        .height(30)
        .fill(Color.Transparent)
        .stroke(this.tintKey === key ? this.accentInk() : Color.Transparent)
        .strokeWidth(2)
      Circle()
        .width(22)
        .height(22)
        .fill(ExportStyle.tintStops(key)[1])
        .stroke('rgba(0,0,0,0.08)')
        .strokeWidth(1)
    }
    .width(34)
    .height(34)
    .onClick(() => {
      this.setTint(key);
    })
  }

  @Builder
  styleParams() {
    // ⚠ 每行都写死 `.height()`：`STYLE_H` 是这些行高的和，Scroll 的显式高度靠它反推。
    //   改行高必须同步改 STYLE_H（否则参数列表底部被切掉一条，或下面留一块空白）。
    Column() {
      Row() {
        Text(T('外观'))
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
        // 复位入口贴在同一行右侧：几项调乱后不必逐项拨回去。
        //   只在真的改过时才出现 —— 一进来就有"恢复默认"按钮，会让人以为默认值不是默认。
        if (this.styleDirty()) {
          Text(T('恢复默认'))
            .fontSize(11)
            .fontColor(this.accentOn())
            .padding({ left: 8, right: 8, top: 2, bottom: 2 })
            .borderRadius(10)
            .backgroundColor(this.accentFill())
            .maxLines(1)
            .margin({ left: 8 })
            .onClick(() => {
              this.resetStyle();
            })
        }
        Blank()
        Text(T('这些只影响导出的图片，不改 App 内样式'))
          .fontSize(10)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '52%' })
          .textAlign(TextAlign.End)
      }
      .width('100%')
      .height(26)
      .alignItems(VerticalAlign.Center)
      .padding({ left: 4, right: 4 })

      // ① 主题色：五档色点，点一下预览图立刻换色
      Row() {
        Text(T('配色'))
          .fontSize(13)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .maxLines(1)
        Row() {
          ForEach(ExportStyle.tintKeys(), (k: string) => {
            this.tintDot(k)
          },
            // key 必须带选中态：选中环画在生成器里，key 不变则节点复用、环永远不出现
            (k: string) => `tint_${k}_${this.tintKey === k ? 's' : 'n'}`)
        }
        .padding({ left: 2, right: 2 })
      }
      .width('100%')
      .height(36)
      .alignItems(VerticalAlign.Center)
      .padding({ left: 4, right: 4 })

      // ② 留白
      Row() {
        Text(T('留白'))
          .fontSize(13)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .maxLines(1)
        Row() {
          this.segItem(T('紧凑'), ExportStyle.PAD_COMPACT)
          this.segItem(T('标准'), ExportStyle.PAD_NORMAL)
          this.segItem(T('宽松'), ExportStyle.PAD_LOOSE)
        }
        .padding(2)
        .borderRadius(16)
        .backgroundColor($r('app.color.bg_chip'))
      }
      .width('100%')
      .height(36)
      .alignItems(VerticalAlign.Center)
      .padding({ left: 4, right: 4 })

      // ③ 署名
      Row() {
        Column() {
          Text(T('底部署名'))
            .fontSize(13)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
            .maxLines(1)
          Text(T('关掉后图片底部不带「南依助手」字样'))
            .fontSize(10)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 1 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ right: 10 })

        Toggle({ type: ToggleType.Switch, isOn: this.signOn })
          .selectedColor(this.accentFill())
          .onChange((on: boolean) => {
            this.setSign(on);
          })
      }
      .width('100%')
      .height(40)
      .alignItems(VerticalAlign.Center)
      .padding({ left: 4, right: 4 })

      // ④ 圆角
      Row() {
        Column() {
          Text(T('圆角'))
            .fontSize(13)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
            .maxLines(1)
          Text(T('贴进文档或 PPT 时直角更好排'))
            .fontSize(10)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 1 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ right: 10 })

        Toggle({ type: ToggleType.Switch, isOn: this.roundOn })
          .selectedColor(this.accentFill())
          .onChange((on: boolean) => {
            this.setRound(on);
          })
      }
      .width('100%')
      .height(40)
      .alignItems(VerticalAlign.Center)
      .padding({ left: 4, right: 4 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 4, right: 4, bottom: 8 })
  }

  private setPad(m: string): void {
    if (this.padMode === m) {
      return;
    }
    this.padMode = m;
    AppStorage.setOrCreate<string>(ExportStyle.KEY_PAD, m);
    ExportStyle.savePad(m);
    // 外观变了要重画预览：卡片内部读的是 AppStorage，值变化本身会触发重画，
    // 但离屏快照是"主动取帧"，不重新排一次就还是旧图（见文件头 rev 契约）
    this.schedule(this.DEBOUNCE_MS);
  }

  private setSign(on: boolean): void {
    if (this.signOn === on) {
      return;
    }
    this.signOn = on;
    AppStorage.setOrCreate<string>(ExportStyle.KEY_SIGN, on ? '1' : '0');
    ExportStyle.saveSign(on);
    this.schedule(this.DEBOUNCE_MS);
  }

  private setRound(on: boolean): void {
    if (this.roundOn === on) {
      return;
    }
    this.roundOn = on;
    AppStorage.setOrCreate<string>(ExportStyle.KEY_ROUND, on ? '1' : '0');
    ExportStyle.saveRound(on);
    this.schedule(this.DEBOUNCE_MS);
  }

  private setTint(key: string): void {
    const k: string = ExportStyle.tintOf(key);
    if (this.tintKey === k) {
      return;
    }
    this.tintKey = k;
    AppStorage.setOrCreate<string>(ExportStyle.KEY_TINT, k);
    ExportStyle.saveTint(k);
    this.schedule(this.DEBOUNCE_MS);
  }

  /** 几项里有没有偏离默认（决定「恢复默认」要不要露出来） */
  private styleDirty(): boolean {
    return this.padMode !== ExportStyle.PAD_NORMAL || !this.signOn || !this.roundOn
      || this.tintKey !== ExportStyle.TINT_BLUE;
  }

  /** 复位到默认：本地镜像、AppStorage、盘上三处一起改（漏一处就是"看着复位了、下次打开又回来"） */
  private resetStyle(): void {
    if (!this.styleDirty()) {
      return;
    }
    this.padMode = ExportStyle.PAD_NORMAL;
    this.signOn = true;
    this.roundOn = true;
    this.tintKey = ExportStyle.TINT_BLUE;
    ExportStyle.resetAll();
    this.schedule(this.DEBOUNCE_MS);
  }

  // ── 底部：只剩一行提示 ──
  //
  // 保存 / 分享已挪到顶栏右上（理由见 header 注释）。这里保留 `hint`
  // （"已选 3 / 8 项"这种），它是**要读的信息**、不是要按的动作，放底部最省顶部空间。
  // 高度压到 24 + 安全区：原来那 46 高的按钮行一走，预览能多吃 70vp 左右。
  @Builder
  footerHint() {
    if (this.hint.length > 0) {
      Text(this.hint)
        .fontSize(11)
        .lineHeight(15)
        .fontColor(this.disabled ? $r('app.color.state_warn') : $r('app.color.text_secondary'))
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.Center)
        .padding({
          left: 16,
          right: 16,
          top: 6,
          bottom: this.insetBottomVp() + 8
        })
    }
  }

  build() {
    Column() {
      this.header()

      if (this.wide()) {
        // 宽屏：参数左、预览右（参数面板高度撑满，内部滚动）
        Row() {
          Column() {
            this.paramsBox()
          }
          .width(this.paramsWidth())
          .height('100%')
          .constraintSize({ maxHeight: this.wideParamsLimit() })
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 6, right: 4 })

          Column() {
            this.previewBox()
          }
          .layoutWeight(1)
          .height('100%')
          .padding({ left: 4, right: 8 })
        }
        .width('100%')
        .layoutWeight(1)
        .alignItems(VerticalAlign.Top)
        .padding({ top: 4 })
      } else {
        // 窄屏：预览在上（吃掉剩余高度）、参数在下（最多约三分之一屏高，内部滚动）
        Column() {
          this.previewBox()
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 12, right: 12, top: 4 })

        Column() {
          this.paramsBox()
        }
        .width('100%')
        .constraintSize({ maxHeight: this.paramsLimit() })
        .padding({ left: 10, right: 10, top: 6 })
      }

      this.footerHint()
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_page'))
    .padding({ top: this.insetTopVp() })
    // 吃掉穿透点击：工坊是全屏层，点空白不该落到下面的列表上
    .onClick(() => {
    })
  }
}
