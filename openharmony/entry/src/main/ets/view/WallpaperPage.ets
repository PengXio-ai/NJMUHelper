/**
 * 外观设置页（二级页）：顶栏主题色 + 全局壁纸 + 沉浸光感 + 字体（移植自参考项目 miha_hm 外观设置）
 *  - 顶栏主题色：中国红/天空蓝/南医蓝/自定义 #RRGGBB（输入 hex 即用）
 *  - 全局壁纸：自定义图片（选择 → 裁剪页裁切后应用）/ 图像地址导入 / 蒙版开关
 *  - 沉浸光感：全局开关（API≥26）+ 卡片沾色 / 主题色流光 / 卡片流光触感 / 高权限自定义主题色
 *  - 字体：字体管理入口（上传/选择/删除）+ 字重模式 + 字号大小（跟随系统 / 自定义）
 *  - 交互：主页页面平滑切换开关
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { AppState } from '../common/AppState';
import { Anim } from '../common/Anim';
import { Const } from '../common/Constants';
import { DataStore, ThemeCombo } from '../common/DataStore';
import { DateUtil } from '../common/DateUtil';
import { WallpaperTone } from '../common/WallpaperTone';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { PageHeader } from './common/UiKit';
import { WallpaperFill } from './common/WallpaperFill';
import { GlassMaterial } from '../common/GlassMaterial';
import { isApi26OrAbove, materialAvailable, materialDiagnostics, materialStyleName,
  materialAreaDiagnostics, presetName, AREA_CARD, AREA_BAR, AREA_SHEET } from '../common/SystemMaterial';
import { useNativeBar, tabBarModeName } from '../common/TabBarMode';
import { MaterialCardLayer } from './common/MaterialCarrier';
import { MaterialCard } from './common/MaterialCard';
import { MaterialButton } from './common/MaterialButton';
import { DissolveBurst } from './common/DissolveBurst';
import { T } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';
import { DeviceForm } from '../common/DeviceForm';

/**
 * 选中胶囊的判定组（见 `pickChip` / `chipSelected`）。
 * 三组「按区域档位」直接复用 AREA_CARD(0) / AREA_BAR(1) / AREA_SHEET(2)，这两个从 10 起避开。
 */
const CHIP_GROUP_PRESET: number = 10;
const CHIP_GROUP_TINT: number = 11;

@Component
export struct WallpaperPage {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 全局壁纸 id（'b1'..'b6' 预置 / 'c:<path>' 自定义 / 'none'=未启用） */
  @StorageProp('wallpaperId') wallpaperId: string = 'none';
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /** 壁纸蒙版开关 */
  @StorageProp('wallpaperMask') wallpaperMask: boolean = true;
  /** URL 导入输入框内容 */
  @State urlText: string = '';
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  /** 顶栏主题色（'green' | 'red' | 'blue' | 'orange' | 'purple' | '#RRGGBB'） */
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 顶栏样式：new=渐变色（默认）/ legacy=毛玻璃 */
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  /** 开关视觉镜像：onChange 先跟随手势，确认弹窗「取消」时强制拨回（否则开关视觉停在开、实际未开启） */
  @State immersiveSwitchOn: boolean = false;
  /**
   * 折叠位掩码（置位 = 已收起）：0 沉浸光感 / 1 光感增强 / 2 材质细节 / 3 灰体文字 / 4 交互 / 5 主题色。
   * 用一个数值而不是六个布尔：单个 @State 变化只触发一次重绘，
   * `@Builder` 里只传常量 bit、体内读 this.foldBits，才能响应状态变化。
   */
  @State foldBits: number = 0;
  /**
   * 窗口档位：正文限宽按它取（`DeviceForm.contentWOf`）。
   * 必须由页面订阅 —— `DeviceForm` 里的静态值不在响应式依赖图里，
   * 只读静态值的话，PC 上拖动窗口跨过断点时正文宽度不会跟着变。
   */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  /**
   * 正文滚动容器：分区索引胶囊要靠它跳转（`Scroll` 不传 Scroller 就没法程序化定位）。
   */
  private secScroller: Scroller = new Scroller();
  /**
   * 各分区标题行在**内容 Column 内**的局部 y（vp），索引即折叠位。
   *
   * 用 `Area.position`（相对父组件）而不是 `globalPosition`：前者在滚动过程中恒定不变，
   * 后者每帧都变 —— 拿 globalPosition 就等于每滚动一帧回调九次，
   * 而且跳转算出来的目标值还会随着滚动自己漂移。
   * 存普通字段而不是 @State：只在折叠/换字号这类**布局变化**时才写，
   * 写 @State 会让整页（2600 行）跟着重建一次，而它对画面没有任何影响。
   */
  private secY: number[] = [];
  /** 按压缩放强度（0 关 / 1 轻 / 2 中 / 3 重）：预览卡与胶囊都读它 */
  @StorageProp('pressLevel') pressLevel: number = 1;
  /** 滚动隐藏顶栏底栏（与「我的 → 设置」共用同一个广播键，两处改动互相同步） */
  @StorageLink('navAutoHide') navAutoHide: boolean = true;
  /** 顶栏是否也跟随滚动隐藏（默认关：只躲底栏；打开后顶栏每帧平移，模糊层会重新采样，代价是滚动更吃性能） */
  @StorageLink('topBarHide') topBarHide: boolean = true;
  /** 跟随系统深色（只读展示用） */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 壁纸亮度（文字自适应用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  /** 自定义主题色输入（rrggbb，可不带 #） */
  @StorageProp('subtitleColor') subtitleColor: string = '';
  /** 已保存的主题组合（背景+顶栏颜色+副标题颜色） */
  @State combos: ThemeCombo[] = [];
  @State comboName: string = '';
  /** 副标题自定义颜色输入 */
  @State subHex: string = '';
  @State hexInput: string = '';
  @State hexOk: boolean = false;
  /** 卡片沾色：卡片底色混入 10% 主题色（沉浸光感增强） */
  @StorageProp('cardTint') cardTint: boolean = false;
  /** 主题色流光：按压沉浸光感卡片的流光/光晕改用主题色 */
  @StorageProp('immersivePressGlow') pressGlow: boolean = true;
  /** 卡片流光触感：按压卡片出现跟手流光 */
  @StorageProp('cardGlowTouch') cardGlowTouch: boolean = true;
  /** 高权限自定义主题色：自定义 hex 也参与页面背景染色 */
  @StorageProp('customAccentFull') customAccentFull: boolean = false;
  // ── 沉浸材质细节（2.10.12）：预设 / 按区域档位 / 投影 / 按压形变 / 赋色 ──
  /** 材质预设 0 通透 / 1 均衡 / 2 厚重 / 3 省电 / -1 自定义 */
  @StorageProp('matPreset') matPreset: number = 1;
  /** 卡片区档位 */
  @StorageProp('matStyleCard') matStyleCard: number = 1;
  /** 底栏档位 */
  @StorageProp('matStyleBar') matStyleBar: number = 1;
  /** 弹层档位 */
  @StorageProp('matStyleSheet') matStyleSheet: number = 3;
  /** 材质赋色强度 0 关 / 1 淡 / 2 中 */
  @StorageProp('matTint') matTint: number = 0;
  /** 材质自带投影（关掉后卡片边缘更"贴"在背景上，深色模式下尤其明显） */
  @StorageProp('matShadow') matShadow: boolean = true;
  /** 按压形变 + 触点光晕（系统接管；关掉后改用自绘跟手光斑） */
  @StorageProp('matInteractive') matInteractive: boolean = true;
  /** 灰体文本显示增强（default=自动 / gray / black / white / custom）与自定义色 */
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  /** 灰字广播计数器：本页根容器表达式引用以登记依赖（拨开关后本页文本即时重算） */
  @StorageProp('grayTick') grayTick: number = 0;
  /** 文字样式增强（''=默认 | italic 斜体 | bold 加粗 | thin 减细 | glow 荧光底） */
  @StorageProp('textStyleMode') textStyleMode: string = '';
  /** 荧光底颜色（#rrggbb；''=内置荧光黄） */
  @StorageProp('textGlowColor') textGlowColor: string = '';
  /** 背景跟随主题色开关（false = 页面底色保持中性，不混入主题色） */
  @StorageProp('pageBgTint') pageBgTint: boolean = true;
  /** 卡片降级样式（mica=云母磨砂 / solid=实色纯底；默认云母） */
  @StorageProp('cardFallback') cardFallback: string = 'mica';
  /** 降级样式切换广播：cardFallbackMica(tick) 静态读值靠 tick 登记依赖，切换后卡片才重渲染 */
  @StorageProp('cardFallbackTick') fallbackTick: number = 0;
  /** 正在删除的组合名（粒子消散 + 淡出收起动画用） */
  @State deletingCombo: string = '';
  /** 粒子消散触发序号（自增触发新一轮爆散） */
  @State comboBurstSeq: number = 0;
  /** 自定义灰字色输入区展开（带动画）与草稿（点「应用」才生效） */
  @State grayCustomExpanded: boolean = false;
  @State grayCustomDraft: string = '';
  /** 字重方案（follow/thin/light/regular/medium/bold） */
  @StorageProp('fontWeightMode') fontWeightMode: string = 'follow';
  /** 字号方案（follow=跟随系统 / custom=自定义） */
  @StorageProp('fontSizeMode') fontSizeMode: string = 'follow';
  /** 自定义字号值（12~28，基准 16） */
  @StorageProp('fontSizeValue') fontSizeValue: number = 16;
  /** 主页页面平滑切换（页签切换滑动过渡） */
  @StorageProp('smoothPageSwitch') smoothPage: boolean = true;

  aboutToAppear(): void {
    this.combos = DataStore.combos();
    // 开关镜像同步当前实际状态（否则已开启时进页面开关显示为关）
    this.immersiveSwitchOn = this.immersiveEffect;
    // 分区折叠状态：上次收起的节这次仍然收起（用户收一遍就够了，不用每次重收）
    this.foldBits = DataStore.appearanceFold();
    // 打开外观设置即恢复字号缩放（自定义字号持久化后应用级生效）
    AppearanceStore.applyFontSizeScale();
    // 「自动」灰字色按壁纸对比度重算（1.5s 防抖；壁纸刚变化时先静止再切换）
    GlassMaterial.scheduleAutoGray();
    // 自定义灰字模式：进入页面时直接展开输入区并预填已存颜色
    if (this.grayTextMode === 'custom') {
      this.grayCustomExpanded = true;
      this.grayCustomDraft = DataStore.loadGrayCustom();
    }
  }

  /** 自定义灰字色输入区展开/收起（animateTo 中改 @State 才播放 transition） */
  private toggleGrayCustom(open: boolean): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.Friction }, () => {
      this.grayCustomExpanded = open;
    });
  }

  /** 应用自定义灰字色：校验草稿 → 持久化 + AppStorage 同步 + 广播实时生效 */
  private applyGrayCustom(): void {
    const v: string = this.grayCustomDraft.trim();
    const hex: string = v.startsWith('#') ? v.substring(1) : v;
    if (hex.length < 6) {
      this.getUIContext().getPromptAction().showToast({ message: '请输入 6 位十六进制颜色（如 9AA0A6）' });
      return;
    }
    this.grayTextColor = hex;
    AppStorage.setOrCreate('grayTextColor', hex);
    DataStore.saveGrayCustom(hex);
    GlassMaterial.broadcastGray();
    this.getUIContext().getPromptAction().showToast({ message: '已应用自定义灰字色' });
  }


  /** 全局沉浸光感开关（AppStorage 实时 + DataStore 持久化，重启后保持） */
  private setImmersive(on: boolean): void {
    // 显式动画包裹状态写入：下方「卡片降级样式」区块的 if 出现/消失按 .transition 播放
    // （AppStorage 写入同步发生在闭包内，@StorageProp 订阅随之被 animateTo 捕获）
    this.getUIContext().animateTo({ duration: 240, curve: Curve.Friction }, () => {
      AppStorage.setOrCreate('immersiveEffect', on);
    });
    DataStore.setImmersive(on);
  }

  /**
   * 沉浸光感开关的**唯一入口**（整行点击调用）。
   *
   * 镜像先跟随手势（视觉与状态同步），再走确认/应用分支；
   * 首次开启前弹风险确认（确认一次后不再提示），取消时把镜像拨回「关」。
   * 开关本身不再挂 onChange —— 否则行点击写状态后开关回流会再触发一次，弹窗会连弹两遍。
   */
  private toggleImmersive(on: boolean): void {
    this.immersiveSwitchOn = on;
    if (on && !DataStore.immersiveHintShown()) {
      this.confirmImmersive();
    } else {
      this.setImmersive(on);
    }
  }

  /** 滚动隐藏底栏（整行点击的唯一入口）：走广播，MainView 订阅后重新 attach，关掉的瞬间底栏从半隐状态归位 */
  private setNavAutoHide(on: boolean): void {
    AppStorage.setOrCreate('navAutoHide', on);
    DataStore.saveNavAutoHide(on);
  }

  /** 顶栏跟随隐藏（整行点击的唯一入口） */
  private setTopBarHide(on: boolean): void {
    AppStorage.setOrCreate('topBarHide', on);
    DataStore.saveTopBarHide(on);
  }

  /** 壁纸蒙版（整行点击的唯一入口） */
  private setWallpaperMask(on: boolean): void {
    AppStorage.setOrCreate('wallpaperMask', on);
    DataStore.setWallpaperMask(on);
  }

  /** 首次开启沉浸光感前的风险确认弹窗（确认一次后不再提示；取消时 Toggle 受控回弹） */
  private confirmImmersive(): void {
    this.getUIContext().getPromptAction().showDialog({
      title: '开启沉浸光感',
      message: '该效果依赖鸿蒙7（API26+），请确保设备升级至鸿蒙7及以上版本，同时该效果可能导致设备发热、使用应用时卡顿掉帧、部分界面可读性严重降低，请酌情考虑开启！满血沉浸光感需设备为麒麟9020/T92及以上版本的处理器。',
      buttons: [
        { text: '仍要开启', color: Theme.colorOf(this.themeColor) },
        { text: T('取消'), color: $r('app.color.text_secondary') }
      ]
    }).then((res) => {
      if (res.index === 0) {
        this.setImmersive(true);
        DataStore.markImmersiveHintShown();
      } else {
        // 取消：把开关镜像拨回「关」（否则开关视觉停在开、实际未开启）
        this.immersiveSwitchOn = false;
      }
    });
  }

  /**
   * 本页手写卡（含 TextInput，不能走 MaterialCard）的材质是否生效。
   *
   * **必须受全局沉浸光感开关控制**：`this.immersiveEffect`（@StorageProp 订阅）+ materialAvailable()。
   * 旧写法只判 materialAvailable()（常驻），开关关掉后材质仍在——修复点。
   * 方法内读组件响应式属性：build 的属性表达式调用本方法时依赖会登记，拨开关整页重算。
   */
  private matOn(): boolean {
    return this.immersiveEffect && materialAvailable();
  }

  /**
   * 手写卡的沾色叠层颜色（空串=不铺）。
   *
   * 沾色**必须叠在材质之上**（参考项目 MaterialCard.cardBody 铁律）：材质的视觉层级在
   * backgroundColor 之下，把不透明沾色垫在外壳底色会被玻璃滤镜压黑——修复点。
   * 颜色取半透明主题色（与 MaterialCard.tintLayerColor 同源），材质透过它仍可见。
   */
  private tintLayer(): string {
    if (!this.cardTint || !this.matOn()) {
      return '';
    }
    return AppearanceStore.cardTintLayer(this.themeColor);
  }

  /**
   * 本页卡片底色（含输入框的手写卡用；无输入框卡已换 MaterialCard 不再走这里）：
   * 材质生效（受开关控制）→ 透明让材质渲染，沾色由 tintLayer 独立成层叠在材质之上；
   * 材质不可用 → 沾色开=沾色底 / 关=原卡片色兜底。
   */
  private cardBg(orig: ResourceColor): ResourceColor {
    if (this.matOn()) {
      return Color.Transparent;
    }
    const tintOn: boolean = this.cardTint;
    // 卡片降级样式（用户可选）：云母=70% 玻璃底 / 实色=原 bg_card 纯色（默认云母）
    return tintOn ? AppearanceStore.cardBackground(this.isDarkMode, this.themeColor)
      : (AppearanceStore.cardFallbackMica(this.fallbackTick) ? GlassMaterial.cardSurfaceColor(this.isDarkMode) : orig);
  }

  /** 卡片磨砂兜底：云母=Thin（配合玻璃底）；实色=NONE（纯底不需要）；材质生效时让出 */
  private cardBlurFb(): BlurStyle {
    if (this.matOn() || !AppearanceStore.cardFallbackMica(this.fallbackTick)) {
      return BlurStyle.NONE;
    }
    return BlurStyle.Thin;
  }

  /** 手写卡的沾色叠层：压在材质承载层之上、内容之下（对齐 MaterialCard.cardBody 排层） */
  @Builder
  tintOverlayLayer() {
    if (this.tintLayer().length > 0) {
      Column()
        .width(LayoutPolicy.matchParent)
        .height(LayoutPolicy.matchParent)
        .borderRadius(16)
        .backgroundColor(this.tintLayer())
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no')
    }
  }

  /** 跳转壁纸裁剪页（选图 → 缩放/平移 → 按屏幕比例裁切应用） */
  private openCropPage(): void {
    AppState.stack.pushPath({ name: Const.ROUTE_BG_CROP });
  }

  /** 跳转字体管理页（上传 / 选择中英文字体 / 删除已上传字体） */
  private openFontManage(): void {
    AppState.stack.pushPath({ name: Const.ROUTE_FONT_MANAGE });
  }

  /** 当前主题显示名（三色枚举 / 自定义 hex 大写） */
  private themeNameText(): string {
    const t: string = this.themeColor;
    if (Theme.isHex(t)) {
      return t.toUpperCase();
    }
    if (t === 'red') {
      return T('中国红');
    }
    if (t === 'blue') {
      return T('天空蓝');
    }
    if (t === 'orange') {
      return T('落日橙');
    }
    if (t === 'purple') {
      return T('紫罗兰');
    }
    return T('南医蓝');
  }

  /** 应用主题（三色枚举 / hex） */
  private applyTheme(t: string): void {
    if (this.themeColor === t) {
      return;
    }
    Theme.apply(t);
    this.getUIContext().getPromptAction().showToast({ message: t.startsWith('#') ? `已应用自定义主题 ${t.toUpperCase()}` : `已切换为${Theme.label()}` });
  }

  /** 应用输入的 rrggbb 自定义主题 */
  private applyHexTheme(): void {
    let raw: string = this.hexInput.trim();
    if (raw.startsWith('#')) {
      raw = raw.substring(1);
    }
    const hex: string = `#${raw.toLowerCase()}`;
    if (!Theme.isHex(hex)) {
      this.getUIContext().getPromptAction().showToast({ message: '格式有误：请输入 6 位 rrggbb，例如 3b82f6' });
      return;
    }
    this.applyTheme(hex);
    // 保留输入内容与合法态：应用后输入框与「应用」按钮仍以该色显示，便于对照参考
  }

  /** 输入框/「应用」按钮的实时参考色：输入合法时用输入色，否则用当前主题色（边输边预览）。返回 string 以兼容 MaterialButton.btnTint */
  private hexPreviewColor(): string {
    const raw: string = this.hexInput.trim();
    const hex: string = raw.startsWith('#') ? raw : `#${raw}`;
    return Theme.isHex(hex) ? hex : Theme.colorOf(this.themeColor);
  }

  /** 校验输入是否可能为合法 hex（辅助按钮可用态） */
  private validateHex(v: string): void {
    this.hexInput = v;
    let raw: string = v.trim();
    if (raw.startsWith('#')) {
      raw = raw.substring(1);
    }
    this.hexOk = Theme.isHex(`#${raw}`);
  }

  /** 当前壁纸摘要（设置行/提示用） */
  private wallpaperDesc(): string {
    const id: string = this.wallpaperId;
    if (id === 'none' || id.length === 0) {
      return '未设置（默认纯色背景）';
    }
    if (id.startsWith('c:')) {
      return '使用自定义壁纸';
    }
    return `使用内置壁纸 ${id.substring(1)}`;
  }

  /** 应用壁纸（全局响应式 + 持久化） */
  private applyWallpaper(id: string): void {
    if (this.wallpaperId === id) {
      return;
    }
    AppStorage.setOrCreate('wallpaperId', id);
    DataStore.saveWallpaper(id);
    // 清空壁纸：tone 一并失效（持久化写 -1），自动灰字色回落各站点默认灰
    if (id === 'none') {
      AppStorage.setOrCreate('wallpaperTone', -1);
      DataStore.put(WallpaperTone.KEY, '-1');
    }
    // 灰字「自动」色重算+广播（1.5s 防抖）：此前只有裁剪/URL/每日三条 analyze 管线会触发，
    // 直接应用（判重外的切换/清空）与组合应用均无广播 → 换壁纸后其他页面灰字不刷新
    GlassMaterial.scheduleAutoGray();
    this.getUIContext().getPromptAction().showToast({ message: '壁纸已应用' });
  }

  /** 取消壁纸：无背景（'none'），并删除自定义壁纸文件 */
  private cancelWallpaper(): void {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const p: string = `${ctx.filesDir}/wallpaper_user.dat`;
      if (fileIo.accessSync(p)) {
        fileIo.unlinkSync(p);
      }
    } catch (e) {
      // 文件不存在等忽略
    }
    this.applyWallpaper('none');
    this.getUIContext().getPromptAction().showToast({ message: '已取消壁纸背景' });
  }

  /** URL 图片导入壁纸（下载到 filesDir，持久化，无需相册权限） */
  private importByUrl(): void {
    const url: string = this.urlText.trim();
    if (url.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '请输入图片 URL' });
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      this.getUIContext().getPromptAction().showToast({ message: 'URL 需以 http(s):// 开头' });
      return;
    }
    const req: http.HttpRequest = http.createHttp();
    req.request(url, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      readTimeout: 20000
    }).then((resp: http.HttpResponse) => {
      if (resp.responseCode !== 200) {
        this.getUIContext().getPromptAction().showToast({ message: `下载失败(${resp.responseCode})` });
        req.destroy();
        return;
      }
      const arr: ArrayBuffer = resp.result as ArrayBuffer;
      try {
        const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
        const dstPath: string = `${ctx.filesDir}/wallpaper_user.dat`;
        const file: fileIo.File = fileIo.openSync(dstPath,
          fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.READ_WRITE);
        fileIo.writeSync(file.fd, arr);
        fileIo.closeSync(file);
        // 自动分析壁纸明暗 → 适配文字对比度
        WallpaperTone.analyze(arr).then((tone: number) => {
          WallpaperTone.save(tone);
          // 明暗分析完成后重算「自动」灰字色并广播（换壁纸动作处的调度早于本异步分析，用的是旧 tone）
          GlassMaterial.scheduleAutoGray();
        });
        this.applyWallpaper(`c:${dstPath}`);
        // 记录图像地址与更新日期：之后每天首次启动自动下载新壁纸
        DataStore.saveWallpaperUrl(url);
        DataStore.setWallpaperUrlDate(DateUtil.format(new Date()));
        this.getUIContext().getPromptAction().showToast({ message: '壁纸已应用，之后每天自动更新' });
      } catch (e) {
        this.getUIContext().getPromptAction().showToast({ message: '保存壁纸失败' });
      }
      req.destroy();
    }).catch(() => {
      this.getUIContext().getPromptAction().showToast({ message: '下载失败，请检查 URL/网络' });
      req.destroy();
    });
  }

  /** 设置顶栏副标题文字颜色（空=自动） */
  private applySubtitle(color: string): void {
    AppStorage.setOrCreate('subtitleColor', color);
    DataStore.setSubtitleColor(color);
  }

  /** 自定义副标题颜色（#RRGGBB；留空=自动） */
  private applySubtitleHex(): void {
    const v: string = this.subHex.trim();
    if (v.length === 0) {
      this.applySubtitle('');
      return;
    }
    const hex: string = v.startsWith('#') ? v : `#${v}`;
    if (!Theme.isHex(hex)) {
      this.getUIContext().getPromptAction().showToast({ message: '颜色码格式应为 #RRGGBB' });
      return;
    }
    this.applySubtitle(hex);
  }

  /** 保存当前组合（背景 + 顶栏颜色 + 副标题颜色） */
  private saveCombo(): void {
    const name: string = this.comboName.trim();
    if (name.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '请输入组合名称' });
      return;
    }
    const c: ThemeCombo = {
      name: name,
      wallpaper: this.wallpaperId,
      theme: this.themeColor,
      subtitle: this.subtitleColor
    };
    DataStore.saveCombo(c);
    this.combos = DataStore.combos();
    this.comboName = '';
    this.getUIContext().getPromptAction().showToast({ message: `已保存组合「${name}」` });
  }

  /** 应用组合（一次性设置背景/顶栏颜色/副标题颜色） */
  private applyCombo(c: ThemeCombo): void {
    AppStorage.setOrCreate('wallpaperId', c.wallpaper);
    DataStore.saveWallpaper(c.wallpaper);
    Theme.apply(c.theme);
    AppStorage.setOrCreate('subtitleColor', c.subtitle);
    DataStore.setSubtitleColor(c.subtitle);
    // 组合恢复的壁纸可能不是当前 tone 对应的图（tone 只在导入时分析）→ 重读文件分析刷新，
    // 并调度灰字「自动」色重算+广播（此前组合路径完全不触发，其他页面灰字不刷新）
    if (c.wallpaper.startsWith('c:')) {
      try {
        const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
        const f: fileIo.File = fileIo.openSync(c.wallpaper.substring(2), fileIo.OpenMode.READ_ONLY);
        const buf: ArrayBuffer = new ArrayBuffer(fileIo.statSync(f.fd).size);
        fileIo.readSync(f.fd, buf);
        fileIo.closeSync(f);
        WallpaperTone.analyze(buf).then((tone: number) => {
          WallpaperTone.save(tone);
          GlassMaterial.scheduleAutoGray();
        });
      } catch (e) {
        // 读文件/分析失败不影响组合应用本身
        GlassMaterial.scheduleAutoGray();
      }
    } else {
      GlassMaterial.scheduleAutoGray();
    }
    this.getUIContext().getPromptAction().showToast({ message: `已应用「${c.name}」` });
  }

  /** 删除组合：先播粒子消散 + 卡片淡出收起，再真正移除数据 */
  private deleteCombo(name: string): void {
    if (this.deletingCombo.length > 0) {
      return;
    }
    this.getUIContext().animateTo({ duration: 300, curve: Curve.EaseIn }, () => {
      this.deletingCombo = name;
      this.comboBurstSeq++;
    });
    setTimeout(() => {
      // animateTo 包住数据移除：大卡片高度随之缩回（配合卡片 .transition 退出动效）
      this.getUIContext().animateTo({ duration: 260, curve: Curve.EaseOut }, () => {
        DataStore.removeCombo(name);
        this.combos = DataStore.combos();
        this.deletingCombo = '';
      });
    }, 400);
  }

  /** 副标题颜色胶囊：MaterialButton（Toggle 承载层）——选中态材质生效时 btnTint 半透明主题色叠层
   *  （0.85 浓度接近实色）+ 白字；材质关闭回落主题色实底（原观感）。未选中 bg_chip 玻璃胶囊。 */
  @Builder
  subtitleChip(label: string, color: string) {
    MaterialButton({
      btnRadius: 12,
      btnBg: this.subtitleColor === color ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'),
      btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      btnBorderW: GlassMaterial.borderWidth(),
      btnBorderC: GlassMaterial.borderColor(),
      btnTint: this.subtitleColor === color ? Theme.colorOf(this.themeColor) : '',
      btnTintRatio: 0.85,
      btnOnClick: (): void => {
        this.applySubtitle(color);
      }
    }) {
      Text(label)
        .fontSize(12)
        .fontColor(this.subtitleColor === color ? Theme.onBrand() : $r('app.color.text_primary'))
        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
    }
  }

  /** 单张主题色预置块 */
  @Builder
  themeSwatch(key: string, color: string, name: string) {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        Row()
          .width(32)
          .height(32)
          .backgroundColor(color)
          .borderRadius(16)
          .border({
            width: this.themeColor === key ? 2.5 : 0,
            color: this.themeColor === key ? Theme.colorOf(this.themeColor) : Color.Transparent
          })
        // 选中主题色：居中打勾（统一勾图标）
        if (this.themeColor === key) {
          Image($r('app.media.checkmark_sel'))
            .width(18)
            .height(18)
            .fillColor(Theme.onBrand())
        }
      }
      .width(32)
      .height(32)
      Text(name)
        .fontSize(10)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .margin({ top: 6 })
    }
    .onClick(() => {
      this.applyTheme(key);
    })
  }

  /** 顶栏主题色节：三色预设 + 自定义 rrggbb */
  @Builder
  themeSection() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.matOn()) {
        MaterialCardLayer({ layerRadius: 16, layerShadow: false })
      }
      // 沾色叠层：压在材质之上（不透明沾色垫底色会被材质滤镜压黑）
      this.tintOverlayLayer()
    Column() {
      Row() {
        Text(T('顶栏主题色'))
          .fontSize(15)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text(`当前：${this.themeNameText()}`)
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
      }
      .width('100%')
      .margin({ bottom: 12 })

      // 顶栏样式：三档 —— 毛玻璃(1.3.1 实色+磨砂) / 渐变色(默认) / 透明无色
      // 胶囊按钮走 MaterialButton 沉浸光感
      Row() {
        Text(T('顶栏样式'))
          .fontSize(13)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor($r('app.color.text_primary'))
        Blank()
        this.barStyleChip('毛玻璃', 'legacy')
        this.barStyleChip('渐变色', 'new')
        this.barStyleChip('透明', 'clear')
      }
      .width('100%')
      .margin({ bottom: this.barStyle === 'clear' ? 6 : 12 })

      // 选到「透明」时补一句说明：透明顶栏没有底色托着，用户会怀疑是不是出 bug 了；
      // 同时告诉他标题为什么可能是深色 —— 字色跟壁纸明暗走（见 WallpaperTone.onWallpaper）。
      if (this.barStyle === 'clear') {
        Text(T('顶栏不画底色，标题按壁纸明暗自动反色'))
          .fontSize(11)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ bottom: 12 })
      }


      // 顶栏副标题文字颜色（自动=跟随顶栏样式）
      Row() {
        Text(T('副标题颜色'))
          .fontSize(13)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor($r('app.color.text_primary'))
        Blank()
        Row({ space: 8 }) {
          this.subtitleChip('自动', '')
          this.subtitleChip('黑色', '#1B1B1B')
          this.subtitleChip('灰色', '#8A9199')
          this.subtitleChip('白色', '#FFFFFF')
        }
      }
      .width('100%')
      .margin({ bottom: 12 })

      // 副标题自定义颜色（#RRGGBB）
      Row() {
        Text(T('自定义副标题色'))
          .fontSize(12)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ right: 10 })
        // 自定义副标题色输入框：材质承载层包 Stack（材质生效时输入框底色透明让材质透出）
        Stack({ alignContent: Alignment.TopStart }) {
          if (this.matOn()) {
            MaterialCardLayer({ layerRadius: $r('sys.float.corner_radius_level12'), layerShadow: false })
          }
          TextInput({ text: this.subHex, placeholder: '#RRGGBB' })
            .height(48)
            .enterKeyType(EnterKeyType.Done)
            .borderRadius($r('sys.float.corner_radius_level12'))
            .fontSize($r('sys.float.Body_L'))
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Regular : AppearanceStore.fontWeight(FontWeight.Regular))
            .backgroundColor(this.matOn() ? Color.Transparent : $r('sys.color.comp_background_tertiary'))
            .caretStyle({ color: $r('sys.color.font_emphasize') })
            .type(InputType.Normal)
            .fontColor(Theme.colorOf(this.themeColor))
            .placeholderFont({ size: $r('sys.float.Body_L'), weight: FontWeight.Regular })
            .width('100%')
            .onChange((v: string) => {
              this.subHex = v;
            })
        }
        .layoutWeight(1)
        // 副标题「应用」：材质按钮（液态玻璃主题色胶囊）
        MaterialButton({
          btnRadius: 18,
          btnBg: Theme.colorOf(this.themeColor),
          btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
          btnBorderW: GlassMaterial.borderWidth(),
          btnBorderC: GlassMaterial.borderColor(),
          btnTint: Theme.colorOf(this.themeColor),
          btnTintRatio: 0.55,
          btnMargin: { top: 0, right: 0, bottom: 0, left: 10 },
          btnOnClick: (): void => {
            this.applySubtitleHex();
          }
        }) {
          Text(T('应用'))
            .fontSize(13)
            .fontColor(Theme.onBrand())
            .padding({ left: 16, right: 16, top: 9, bottom: 9 })
        }
      }
      .width('100%')
      .margin({ bottom: 12 })

      // 5 个预置色一排、整体居中（紧凑间距，保证窄屏也能放下）
      Row({ space: 12 }) {
        this.themeSwatch('red', '#C3272B', T('中国红'))
        this.themeSwatch('blue', '#3B82F6', T('天空蓝'))
        this.themeSwatch('green', '#0A66C2', T('南医蓝'))
        this.themeSwatch('orange', '#E0603A', T('落日橙'))
        this.themeSwatch('purple', '#7C5CE0', T('紫罗兰'))
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .margin({ bottom: 12 })

      // 自定义 rrggbb 输入
      Row() {
        Text(T('自定义'))
          .fontSize(13)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ right: 10 })
        // 顶栏主题色自定义输入框：材质承载层包 Stack
        Stack({ alignContent: Alignment.TopStart }) {
          if (this.matOn()) {
            MaterialCardLayer({ layerRadius: $r('sys.float.corner_radius_level12'), layerShadow: false })
          }
          TextInput({ text: $$this.hexInput, placeholder: '#RRGGBB' })
            .height(48)
            .enterKeyType(EnterKeyType.Done)
            .borderRadius($r('sys.float.corner_radius_level12'))
            .fontSize($r('sys.float.Body_L'))
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Regular : AppearanceStore.fontWeight(FontWeight.Regular))
            .backgroundColor(this.matOn() ? Color.Transparent : $r('sys.color.comp_background_tertiary'))
            .caretStyle({ color: $r('sys.color.font_emphasize') })
            .type(InputType.Normal)
            // 输入框文本实时跟随输入的颜色（提供参考；不合法时回落主题色）
            .fontColor(this.hexPreviewColor())
            .placeholderFont({ size: $r('sys.float.Body_L'), weight: FontWeight.Regular })
            .width('100%')
            .onChange((v: string) => {
              this.validateHex(v);
            })
        }
        .layoutWeight(1)
        // 顶栏主题色「应用」：材质按钮（默认可点，输入不合法时点击 toast 提示）；
        // 底色/叠色实时跟随输入的颜色，边输边看效果
        MaterialButton({
          btnRadius: 18,
          btnBg: this.hexPreviewColor(),
          btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
          btnBorderW: GlassMaterial.borderWidth(),
          btnBorderC: GlassMaterial.borderColor(),
          btnTint: this.hexPreviewColor(),
          btnTintRatio: 0.55,
          btnMargin: { top: 0, right: 0, bottom: 0, left: 10 },
          btnOnClick: (): void => {
            if (!this.hexOk) {
              this.getUIContext().getPromptAction().showToast({ message: '请输入 6 位十六进制颜色（如 079841）' });
              return;
            }
            this.applyHexTheme();
          }
        }) {
          Text(T('应用'))
            .fontSize(13)
            .fontColor(Color.White)
            .padding({ left: 16, right: 16, top: 9, bottom: 9 })
        }
      }
      .width('100%')
      }
      .padding(16)
    }
    .width('100%')
    .borderRadius(16)
    .clip(true)
    .backgroundColor(this.cardBg($r('app.color.bg_card')))
    .backgroundBlurStyle(this.cardBlurFb())
    .border({ width: this.matOn() ? 0 : (GlassMaterial.borderWidth()), color: GlassMaterial.borderColor() })
    .margin({ top: 14 })
  }

  /**
   * 通用选中胶囊（2.10.12 起供预设与三组档位复用）。
   *
   * 早先这套样式是页内唯一的 Text 胶囊，圆角 10 / 内边距 11-7，和别处的 MaterialButton
   * 胶囊（圆角 12 / 12-5）不一致。这里统一到后者，视觉上才像同一套控件。
   *
   * ── 为什么参数是「组 + 值」两个常量，而不是 `on: boolean` ──
   * `@Builder` 的**值参数不参与状态订阅**：早先调用处传的是 `this.matPreset === 0` 这种
   * "已经算好的布尔"，点完档位后选中块不跟着走，要退出页面再进来才对 ——
   * 用户看到的就是「点了不立即生效」。这里改成传常量，**选中判定在 builder 体内读 this**，
   * 依赖才能登记到本组件上（与同页 `cardFallbackChip` / `barStyleChip` 同一套写法）。
   *
   * @param label  胶囊文案
   * @param group  判定组：`CHIP_GROUP_PRESET` / `CHIP_GROUP_TINT` / 区域 id（AREA_*）
   * @param value  该组的候选值
   * @param onTap  点击回调
   */
  @Builder
  pickChip(label: string, group: number, value: number, onTap: () => void) {
    Text(label)
      .fontSize(12)
      .fontColor(this.chipSelected(group, value) ? Color.White : $r('app.color.text_secondary'))
      .backgroundColor(this.chipSelected(group, value)
        ? Theme.colorOf(this.themeColor)
        : (this.isDarkMode ? 'rgba(255,255,255,0.08)' : 'rgba(0,0,0,0.05)'))
      .borderRadius(12)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .margin({ right: 6, bottom: 6 })
      .clickEffect({ level: ClickEffectLevel.LIGHT })
      .onClick(() => {
        // 换档会重建所有材质（缓存按档位分键），包一层 animateTo 让选中块过渡，不至于"啪"地换色
        this.getUIContext().animateTo(Anim.FAST, () => {
          onTap();
        });
      })
  }

  /**
   * 选中胶囊的判定（builder 体内的读数入口，必须是 `this.` 方法调用才能登记依赖）。
   *
   * `group` 直接复用区域 id：AREA_CARD=0 / AREA_BAR=1 / AREA_SHEET=2，
   * 预设与赋色用 10 / 11 避开。
   */
  private chipSelected(group: number, value: number): boolean {
    if (group === CHIP_GROUP_PRESET) {
      return this.matPreset === value;
    }
    if (group === CHIP_GROUP_TINT) {
      return this.matTint === value;
    }
    return this.areaStyleOf(group) === value;
  }

  /**
   * 按区域取当前档位（@Builder 体内的读数入口）。
   *
   * 为什么不直接把档位当参数传给 areaStyleRow：
   * @Builder 的**值参数不响应状态变化**（本项目已踩过三次：TextInput 光标、赞赏码换图、
   * 校园卡数据不刷新）。这里 `areaStyleRow` 还是嵌套 builder（materialDetailSection 里的 builder
   * 再调一个 builder），传进去的 `cur` 是快照，改档位后选中块可能不跟着走。
   * 所以按项目约定：**传常量（area/title），体内读 this.xxx**。
   */
  private areaStyleOf(area: number): number {
    if (area === AREA_BAR) { return this.matStyleBar; }
    if (area === AREA_SHEET) { return this.matStyleSheet; }
    return this.matStyleCard;
  }

  /** 一行标签 + 胶囊组的小节（三组档位共用，避免重复排版） */
  @Builder
  areaStyleRow(title: string, area: number) {
    Column({ space: 8 }) {
      Row() {
        Text(title)
          .fontSize(13)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text(materialStyleName(this.areaStyleOf(area)))
          .fontSize(12)
          .fontColor(Theme.colorOf(this.themeColor))
      }
      .width('100%')

      Flex({ wrap: FlexWrap.Wrap }) {
        this.pickChip(T('通透'), area, 0, () => {
          AppearanceStore.setMatAreaStyle(area, 0);
        })
        this.pickChip(T('轻薄'), area, 1, () => {
          AppearanceStore.setMatAreaStyle(area, 1);
        })
        this.pickChip(T('标准'), area, 2, () => {
          AppearanceStore.setMatAreaStyle(area, 2);
        })
        this.pickChip(T('厚重'), area, 3, () => {
          AppearanceStore.setMatAreaStyle(area, 3);
        })
        this.pickChip(T('极厚'), area, 4, () => {
          AppearanceStore.setMatAreaStyle(area, 4);
        })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  /**
   * 材质细节节（2.10.12 重写）：预设方案 + 按位置自定义。
   *
   * 为什么按位置拆档：官方设计规范对"悬浮在哪"给的档位建议不同 ——
   *   顶部悬浮 ULTRA_THIN · 底部悬浮 THIN · 任意位置弹出 THICK · 半模态/弹窗 ULTRA_THICK
   * 只给一个全局档位时，要么卡片太实、要么弹层太透（面板边界会消失）。
   *
   * 显示条件从 `isApi26OrAbove() && this.immersiveEffect` 改成只看 API 版本：
   * 之前关掉全局光感后这一整节就消失了，用户没法预先调好再开，体验很怪；
   * 现在常显，关着的时候给一行提示说明"要先开总开关"。
   */
  @Builder
  materialDetailSection() {
    if (isApi26OrAbove()) {
      MaterialCard({
        cardPadding: 16,
        cardRadius: 16,
        cardMargin: { top: 14, right: 0, bottom: 0, left: 0 },
        cardBg: $r('app.color.bg_card'),
        cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
        cardBorderW: GlassMaterial.borderWidth(),
        cardBorderC: GlassMaterial.borderColor()
      }) {
        Column() {
          // 总开关没开时的说明（此时下面所有参数都还在，只是不生效）
          if (!this.immersiveEffect) {
            Text(T('未开启全局沉浸光感，以下设置暂时不会生效；可先调好，开启后即刻应用'))
              .fontSize(11)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ bottom: 10 })
          }

          // ── 预设 ──
          Row() {
            Column({ space: 3 }) {
              Text(T('光感方案'))
                .fontSize(15)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                .fontColor($r('app.color.text_primary'))
              Text(T('按官方设计规范排好的四套：卡片 / 底栏 / 弹层一起调，不用逐项试'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text(this.matPreset < 0 ? T('自定义') : presetName(this.matPreset))
              .fontSize(12)
              .fontColor(Theme.colorOf(this.themeColor))
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Flex({ wrap: FlexWrap.Wrap }) {
            this.pickChip(T('通透'), CHIP_GROUP_PRESET, 0, () => {
              AppearanceStore.setMatPreset(0);
            })
            this.pickChip(T('均衡'), CHIP_GROUP_PRESET, 1, () => {
              AppearanceStore.setMatPreset(1);
            })
            this.pickChip(T('厚重'), CHIP_GROUP_PRESET, 2, () => {
              AppearanceStore.setMatPreset(2);
            })
            this.pickChip(T('省电'), CHIP_GROUP_PRESET, 3, () => {
              AppearanceStore.setMatPreset(3);
            })
          }
          .width('100%')
          .margin({ top: 10 })

          Divider()
            .color($r('app.color.divider'))
            .margin({ top: 8, bottom: 12 })

          // ── 按位置自定义 ──
          this.areaStyleRow(T('卡片'), AREA_CARD)

          Divider()
            .color($r('app.color.divider'))
            .margin({ top: 6, bottom: 12 })

          // 底栏在原生 bar 模式下由系统算力档接管，这里要说清楚，否则用户会以为调了没反应
          this.areaStyleRow(T('底栏'), AREA_BAR)
          if (useNativeBar()) {
            Text(T('当前底栏由系统原生 bar 渲染，外观跟随系统算力档；此处的底栏档位只影响自绘底栏'))
              .fontSize(10)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ top: 2 })
          }

          Divider()
            .color($r('app.color.divider'))
            .margin({ top: 6, bottom: 12 })

          this.areaStyleRow(T('弹层'), AREA_SHEET)
          Text(T('半模态与弹窗压在整页之上，按官方规范默认取最厚一档，透太狠会让面板边界消失'))
            .fontSize(10)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: 2 })

          Divider()
            .color($r('app.color.divider'))
            .margin({ top: 12, bottom: 12 })

          // ── 材质赋色（官方 ImmersiveOptions.materialColor）──
          Row() {
            Column({ space: 3 }) {
              Text(T('材质赋色'))
                .fontSize(14)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor($r('app.color.text_primary'))
              Text(T('给材质滤镜叠一层很淡的主题色，比方块白更贴主题；官方要求必须带透明度'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Flex({ wrap: FlexWrap.Wrap }) {
            this.pickChip(T('不赋色'), CHIP_GROUP_TINT, 0, () => {
              AppearanceStore.setMaterialTintLevel(0);
            })
            this.pickChip(T('淡'), CHIP_GROUP_TINT, 1, () => {
              AppearanceStore.setMaterialTintLevel(1);
            })
            this.pickChip(T('中'), CHIP_GROUP_TINT, 2, () => {
              AppearanceStore.setMaterialTintLevel(2);
            })
          }
          .width('100%')
          .margin({ top: 10 })

          Divider()
            .color($r('app.color.divider'))
            .margin({ top: 8, bottom: 12 })

          // ── 投影 / 按压形变 ──
          Row() {
            Column({ space: 3 }) {
              Text(T('材质投影'))
                .fontSize(14)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor($r('app.color.text_primary'))
              Text(T('关闭后卡片边缘不再有浮起感，深色模式下更"贴"住背景'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Toggle({ type: ToggleType.Switch, isOn: this.matShadow })
              .selectedColor(Theme.colorOf(this.themeColor))
              .hitTestBehavior(HitTestMode.None)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .onClick(() => { AppearanceStore.setMaterialShadow(!this.matShadow); })

          Divider()
            .color($r('app.color.divider'))
            .margin({ top: 12, bottom: 12 })

          Row() {
            Column({ space: 3 }) {
              Text(T('按压形变'))
                .fontSize(14)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor($r('app.color.text_primary'))
              Text(T('交给系统做按下弹性与触点光晕；关掉后改用应用自绘的跟手光斑'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Toggle({ type: ToggleType.Switch, isOn: this.matInteractive })
              .selectedColor(Theme.colorOf(this.themeColor))
              .hitTestBehavior(HitTestMode.None)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .onClick(() => { AppearanceStore.setMaterialInteractive(!this.matInteractive); })

          Divider()
            .color($r('app.color.divider'))
            .margin({ top: 12, bottom: 12 })

          // ── 按压缩放强度：全站 MaterialCard 统一档位（系统渲染层做缩放，不加每帧状态）──
          Row() {
            Column({ space: 3 }) {
              Text(T('按压强度'))
                .fontSize(14)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor($r('app.color.text_primary'))
              Text(T('按住卡片时的缩放幅度：重的更"压得下去"，关闭后完全没有按下反馈'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Flex({ wrap: FlexWrap.Wrap }) {
            this.pressChip(T('关闭'), 0)
            this.pressChip(T('轻'), 1)
            this.pressChip(T('中'), 2)
            this.pressChip(T('重'), 3)
          }
          .width('100%')
          .margin({ top: 10 })

          // 真机诊断：材质到底有没有构造成功、设备算力档是什么。排查"为什么没效果"只看这两行
          Text(materialDiagnostics(this.pressGlow, Theme.colorOf(this.themeColor)))
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .width('100%')
            .margin({ top: 12 })
          Text(materialAreaDiagnostics(tabBarModeName()))
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .width('100%')
            .margin({ top: 2 })
        }
        .width('100%')
      }
    }
  }

  /** 灰体文本显示增强节：全站次要/辅助灰字统一替换（自动 / 灰 / 黑 / 白 / 自定义，custom 含输入框走手写卡） */
  @Builder
  grayTextSection() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.matOn()) {
        MaterialCardLayer({ layerRadius: 16, layerShadow: false })
      }
      // 沾色叠层：压在材质之上（不透明沾色垫底色会被材质滤镜压黑）
      this.tintOverlayLayer()
      Column() {
        Row() {
          Text(T('灰体文本显示增强'))
            .fontSize(15)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
            .fontColor($r('app.color.text_primary'))
          Blank()
          if (this.grayTextMode !== 'default') {
            Text(T('已覆盖'))
              .fontSize(11)
              .fontColor(Theme.colorOf(this.themeColor))
          }
        }
        .width('100%')

        Text(T('将全站次要/辅助灰色文字统一替换为所选颜色（自动=跟随深浅色主题）'))
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .width('100%')
          .margin({ top: 3 })

        Row({ space: 6 }) {
          this.grayChip('自动', 'default')
          this.grayChip('灰', 'gray')
          this.grayChip('黑', 'black')
          this.grayChip('白', 'white')
          this.grayChip(T('自定义'), 'custom')
        }
        .width('100%')
        .margin({ top: 12 })

        // 文字样式增强：全站灰字的斜体 / 加粗 / 减细 / 荧光底，便于区分与阅读
        Row() {
          Text(T('文字样式'))
            .fontSize(12)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          Blank()
          Text(T('作用于全站次要/辅助文字'))
            .fontSize(11)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        }
        .width('100%')
        .margin({ top: 14 })

        Row({ space: 6 }) {
          this.textStyleChip(T('默认'), '')
          this.textStyleChip('斜体', 'italic')
          this.textStyleChip('加粗', 'bold')
          this.textStyleChip('减细', 'thin')
          this.textStyleChip('荧光底', 'glow')
        }
        .width('100%')
        .margin({ top: 8 })

        // 荧光底颜色（选「荧光底」样式时出现）：5 个预设色，实时生效并持久化
        if (this.textStyleMode === 'glow') {
          // ⚠ 必须用可换行的 Flex：5 颗胶囊（圆点 + 3 字色名 + 左右 10vp 内边距）合计约 390vp，
          //   而窄屏卡片内宽只有约 290vp。Row 的子节点 flexShrink 默认 0，
          //   写成 Row 会把「荧光蓝 / 荧光紫」直接裁到卡片外面（点了看不见）。
          Flex({ wrap: FlexWrap.Wrap }) {
            this.glowColorChip(T('荧光黄'), '#FFE95C')
            this.glowColorChip(T('荧光绿'), '#8CF2A5')
            this.glowColorChip(T('荧光粉'), '#FFA8C8')
            this.glowColorChip(T('荧光蓝'), '#9CC8FF')
            this.glowColorChip(T('荧光紫'), '#D3B5FF')
          }
          .width('100%')
          .margin({ top: 8 })
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.translate({ y: 8 }))
            .animation({ duration: 220, curve: Curve.Friction }))
        }

        Text(T('「自动」灰字色按壁纸明暗计算对比度；无壁纸时沿用默认灰。'))
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .width('100%')
          .margin({ top: 10 })

        // 红字告知（用户要求）：自动灰字色随壁纸切换暂不能实时刷新，需重进本页才更新
        Text(T('由于能力有限，需要重新进入外观设置页面，灰体文本自动调整才会刷新。'))
          .fontSize(11)
          .fontColor('#DB5252')
          .width('100%')
          .margin({ top: 4 })

        if (this.grayCustomExpanded) {
          Row() {
            // 自定义色输入框：材质承载层与输入框做「兄弟」（Stack），保证沉浸光感同时输入框可获焦
            Stack({ alignContent: Alignment.TopStart }) {
              if (this.matOn()) {
                MaterialCardLayer({ layerRadius: $r('sys.float.corner_radius_level12'), layerShadow: false })
              }
              TextInput({ text: this.grayCustomDraft, placeholder: T('RRGGBB（如 9AA0A6）') })
                .height(48)
                .enterKeyType(EnterKeyType.Done)
                .borderRadius($r('sys.float.corner_radius_level12'))
                .fontSize($r('sys.float.Body_L'))
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Regular : AppearanceStore.fontWeight(FontWeight.Regular))
                .backgroundColor(this.matOn() ? Color.Transparent : $r('sys.color.comp_background_tertiary'))
                .caretStyle({ color: $r('sys.color.font_emphasize') })
                .type(InputType.Normal)
                .fontColor(Theme.colorOf(this.themeColor))
                .placeholderFont({ size: $r('sys.float.Body_L'), weight: FontWeight.Regular })
                .width('100%')
                .onChange((v: string) => {
                  // 草稿暂存：点「应用」才生效（不再 onChange 即存）
                  this.grayCustomDraft = v;
                })
            }
            .layoutWeight(1)
            // 应用按钮（液态玻璃主题色胶囊，与页内其他操作按钮同款）
            MaterialButton({
              btnRadius: 18,
              btnBg: Theme.colorOf(this.themeColor),
              btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
              btnBorderW: GlassMaterial.borderWidth(),
              btnBorderC: GlassMaterial.borderColor(),
              btnTint: Theme.colorOf(this.themeColor),
              btnTintRatio: 0.55,
              btnMargin: { top: 0, right: 0, bottom: 0, left: 10 },
              btnOnClick: (): void => {
                this.applyGrayCustom();
              }
            }) {
              Text(T('应用'))
                .fontSize(13)
                .fontColor(Theme.onBrand())
                .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            }
          }
          .width('100%')
          .margin({ top: 12 })
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.translate({ y: 8 }))
            .animation({ duration: 220, curve: Curve.Friction }))
        }
      }
      .width('100%')
      .padding(16)
    }
    .width('100%')
    .borderRadius(16)
    .clip(true)
    .backgroundColor(this.cardBg($r('app.color.bg_card')))
    .backgroundBlurStyle(this.cardBlurFb())
    .border({ width: this.matOn() ? 0 : (GlassMaterial.borderWidth()), color: GlassMaterial.borderColor() })
    .margin({ top: 14 })
  }

  /** 灰字模式胶囊：MaterialButton（选中=主题色叠层白字，未选中=bg_chip 玻璃胶囊，与字重胶囊同款） */
  @Builder
  grayChip(label: string, mode: string) {
    MaterialButton({
      btnRadius: 12,
      btnBg: this.grayTextMode === mode ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'),
      btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      btnBorderW: GlassMaterial.borderWidth(),
      btnBorderC: GlassMaterial.borderColor(),
      btnTint: this.grayTextMode === mode ? Theme.colorOf(this.themeColor) : '',
      btnTintRatio: 0.85,
      btnOnClick: (): void => {
        if (this.grayTextMode !== mode) {
          this.grayTextMode = mode;
          AppStorage.setOrCreate('grayTextMode', mode);
          DataStore.saveGrayMode(mode);
          // 实时广播：订阅 grayTick 的页面立即按新模式重算灰字色
          GlassMaterial.broadcastGray();
          // 选中「自动」时按需重算壁纸对比度配色（1.5s 防抖）
          if (mode === 'default') {
            GlassMaterial.scheduleAutoGray();
          }
          // 自定义模式展开输入区（带动画），其他模式收起
          if (mode === 'custom') {
            this.grayCustomDraft = DataStore.loadGrayCustom();
            this.toggleGrayCustom(true);
          } else {
            this.toggleGrayCustom(false);
          }
        }
      }
    }) {
      Text(label)
        .fontSize(12)
        .fontColor(this.grayTextMode === mode ? Color.White : $r('app.color.text_primary'))
        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
    }
  }

  /** 文字样式胶囊：MaterialButton（选中=主题色叠层白字，未选中=bg_chip 玻璃胶囊；作用于全站灰字） */
  @Builder
  textStyleChip(label: string, mode: string) {
    MaterialButton({
      btnRadius: 12,
      btnBg: this.textStyleMode === mode ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'),
      btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      btnBorderW: GlassMaterial.borderWidth(),
      btnBorderC: GlassMaterial.borderColor(),
      btnTint: this.textStyleMode === mode ? Theme.colorOf(this.themeColor) : '',
      btnTintRatio: 0.85,
      btnOnClick: (): void => {
        GlassMaterial.setTextStyle(mode);
      }
    }) {
      Text(label)
        .fontSize(12)
        .fontColor(this.textStyleMode === mode ? Theme.onBrand() : $r('app.color.text_primary'))
        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
    }
  }

  /** 顶栏样式胶囊：MaterialButton（选中=主题色叠层白字；写入 barStyle 并持久化） */
  @Builder
  barStyleChip(label: string, mode: string) {
    MaterialButton({
      btnRadius: 12,
      // 「毛玻璃」是这一排的第一个，只有它不吃左间距（三档排序：毛玻璃 / 渐变 / 透明）
      btnMargin: { left: mode === 'legacy' ? 0 : 8 },
      btnBg: (materialAvailable() && this.immersiveEffect) ? GlassMaterial.surface(this.isDarkMode)
        : (this.barStyle === mode ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip')),
      btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      btnBorderW: GlassMaterial.borderWidth(),
      btnBorderC: GlassMaterial.borderColor(),
      btnTint: Theme.colorOf(this.themeColor),
      btnTintRatio: this.barStyle === mode ? 0.85 : 0,
      btnOnClick: (): void => {
        AppStorage.setOrCreate('barStyle', mode);
        DataStore.setBarStyle(mode);
      }
    }) {
      // label 是常量参数，T() 放在体内求值：语言切换时父组件（订阅了 langRev）重跑 build，
      // 这里跟着重新求一次，不用在调用点写 T()（@Builder 值参数的更新语义更直观）
      Text(T(label))
        .fontSize(12)
        .fontColor(this.barStyle === mode ? Theme.onBrand() : $r('app.color.text_primary'))
        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
    }
  }

  /** 卡片降级样式胶囊：MaterialButton（选中=主题色叠层白字） */
  @Builder
  cardFallbackChip(label: string, mode: string) {
    MaterialButton({
      btnRadius: 12,
      btnBg: this.cardFallback === mode ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'),
      btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      btnBorderW: GlassMaterial.borderWidth(),
      btnBorderC: GlassMaterial.borderColor(),
      btnTint: this.cardFallback === mode ? Theme.colorOf(this.themeColor) : '',
      btnTintRatio: 0.85,
      btnOnClick: (): void => {
        AppearanceStore.setCardFallback(mode);
      }
    }) {
      Text(label)
        .fontSize(12)
        .fontColor(this.cardFallback === mode ? Theme.onBrand() : $r('app.color.text_primary'))
        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
    }
  }

  /** 荧光底颜色胶囊：左侧色点 + 名称，选中描边（点击即生效并持久化） */
  @Builder
  glowColorChip(label: string, hex: string) {
    Row({ space: 5 }) {
      Circle()
        .width(12)
        .height(12)
        .fill(hex)
      Text(label)
        .fontSize(12)
        .fontColor(this.textGlowColor === hex ? Theme.colorOf(this.themeColor) : $r('app.color.text_primary'))
    }
    .padding({ left: 10, right: 10, top: 5, bottom: 5 })
    .backgroundColor(this.textGlowColor === hex ? Theme.rgba(Theme.colorOf(this.themeColor), 0.14) : $r('app.color.bg_chip'))
    .borderRadius(12)
    .border({ width: this.textGlowColor === hex ? 1.5 : 0, color: Theme.colorOf(this.themeColor) })
    // 与 pickChip 同一套间距：换行后行间靠 bottom 撑开，外层不再给 space
    .margin({ right: 6, bottom: 6 })
    .onClick(() => {
      GlassMaterial.setTextGlowColor(hex);
    })
  }

  // ─────────────────────── 折叠 / 预览 / 交互（2.10.14）───────────────────────

  /** 折叠态判定（置位 = 已收起） */
  private isFolded(bit: number): boolean {
    return (this.foldBits & (1 << bit)) !== 0;
  }

  /** 折叠切换：只翻一位，箭头旋转与内容收起在同一次动画里完成 */
  private toggleFold(bit: number): void {
    this.getUIContext().animateTo(Anim.FAST, () => {
      this.foldBits = this.foldBits ^ (1 << bit);
    });
    // 动画之外落盘：持久化本身是同步字符串写，放进 animateTo 里只是白占一帧的预算
    DataStore.setAppearanceFold(this.foldBits);
  }

  /** 已收起的节数（右上角快捷按钮的文案/图标据此翻转） */
  private foldedCount(): number {
    // 只数「本机当前真的会渲染」的那几位：老版本落盘的掩码里可能残留高位，
    // 直接数 bit 会出现「显示已收起 3 节，可肉眼一节都没收」的错位。
    let n: number = 0;
    let bits: number = this.foldBits & this.foldMask();
    while (bits > 0) {
      n += bits & 1;
      bits >>= 1;
    }
    return n;
  }

  /**
   * 可折叠位的全量掩码。
   * bit0 沉浸光感 / bit1 光感增强 / bit2 材质细节 只在 API≥26 渲染，
   * 低版本机器上把它们算进去，用户点「全部展开」后那几位仍留着，
   * 下次进页面看到的是「全展开」但掩码非 0 —— 状态和肉眼不一致，后面 toggle 一次就串味。
   */
  private foldMask(): number {
    // bit3 灰体文字 / bit4 交互与动画 / bit5 主题色 / bit6 全局壁纸 / bit7 字体 / bit8 主题组合 = 0x1F8
    return isApi26OrAbove() ? 0x1FF : 0x1F8;
  }

  /** 全部收起 / 全部展开：只动 foldMask() 覆盖的那几位 */
  private toggleAllFold(): void {
    const full: number = this.foldMask();
    const allFolded: boolean = (this.foldBits & full) === full;
    this.getUIContext().animateTo(Anim.BASE, () => {
      this.foldBits = allFolded ? 0 : full;
    });
    DataStore.setAppearanceFold(this.foldBits);
  }

  /** 当前按压档位的中文名（预览卡副标题用） */
  private pressLevelName(): string {
    if (this.pressLevel <= 0) {
      return T('无按压');
    }
    if (this.pressLevel >= 3) {
      return T('重按压');
    }
    return this.pressLevel === 2 ? T('中按压') : T('轻按压');
  }

  /**
   * 分区索引条（2.10.15）：横向胶囊，点一下直接滚到那一节。
   *
   * 为什么需要它：九节全展开要滑四屏，用户想看「灰体文字」只能凭记忆往下拖，
   * 而「全部收起」只是把页面变短、并不解决"不知道东西在哪"。
   * 胶囊行同时把「全部展开/收起」收进右端，省掉原来独占一行的状态文字条。
   *
   * 为什么不做「当前高亮」：高亮要么跟着滚动实时算（每帧写 @State → 整页重建），
   * 要么靠滚动位置反推当前节（九节的 y 会随折叠变，反推经常指错）。
   * 宁可不标，也不要标错 —— 这行的职责只是"导航"，不是"进度"。
   */
  @Builder
  sectionIndexBar() {
    Row() {
      Scroll() {
        Row({ space: 8 }) {
          this.secChip(T('主题色'), 5)
          this.secChip(T('全局壁纸'), 6)
          this.secChip(T('字体'), 7)
          if (isApi26OrAbove()) {
            this.secChip(T('沉浸光感'), 0)
            this.secChip(T('光感增强'), 1)
            this.secChip(T('材质细节'), 2)
          }
          this.secChip(T('交互与动画'), 4)
          this.secChip(T('灰体文字'), 3)
          this.secChip(T('主题组合'), 8)
        }
        .padding({ left: 2, right: 2 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.None)
      // 必须给显式高度：Scroll 在竖向不受约束的容器里量不到高度，
      // 不给就会塌成 0 —— 胶囊整行直接消失（横向滚动容器只能靠外层定高）
      .height(34)
      .layoutWeight(1)

      // 全部展开 / 收起：固定在右端，不跟着胶囊滚走（滚到最右还在手边才叫快捷）
      Text(this.foldedCount() > 0 ? T('全部展开') : T('全部收起'))
        .fontSize(12)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
        .fontColor(Theme.colorOf(this.themeColor))
        .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.12))
        .borderRadius(13)
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .margin({ left: 10 })
        .onClick(() => {
          this.toggleAllFold();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 6, right: 6, top: 16 })
  }

  /** 单个分区胶囊：点它跳到对应节 */
  @Builder
  secChip(label: string, bit: number) {
    Text(label)
      .fontSize(12)
      .fontWeight(this.fwMode === 'follow' ? FontWeight.Regular : AppearanceStore.fontWeight(FontWeight.Regular))
      .fontColor($r('app.color.text_secondary'))
      .backgroundColor(this.matOn()
        ? Theme.rgba(Theme.colorOf(this.themeColor), 0.10)
        : $r('app.color.bg_chip'))
      .borderRadius(13)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .onClick(() => {
        this.jumpTo(bit);
      })
  }

  /**
   * 滚到某个分区。
   *
   * 目标 y 必须再往上收「顶栏让位」那么多：正文是从悬浮顶栏**下面**开始的，
   * 直接滚到分区标题的绝对 y，标题会正好被顶栏压住 —— 点了跟没点一样。
   * 再留 8vp 余气，让标题和顶栏之间有一道缝，看起来是"停在这一节"而不是"卡住了"。
   */
  private jumpTo(bit: number): void {
    const y: number = this.secY[bit];
    if (y === undefined || y <= 0) {
      return;
    }
    const barH: number = this.getUIContext().px2vp(this.topInsetPx) + 60;
    this.secScroller.scrollTo({
      xOffset: 0,
      yOffset: Math.max(0, y - barH - 8),
      animation: { duration: 320, curve: Curve.FastOutSlowIn }
    });
    // 跳过去是用户主动来调设置的，此刻顶栏/底栏不该还藏着
    NavImmersive.show(true);
  }

  /**
   * 折叠标题行：点整行切换。
   * ⚠ `@Builder` 的值参数不参与状态订阅 —— 这里只传**常量** bit / 文案，
   *   展开态在体内 `isFolded(bit)` 里读 `this.foldBits`，否则箭头永远是首帧方向。
   */
  @Builder
  foldHeader(title: string, sub: string, bit: number) {
    Row() {
      Column({ space: 2 }) {
        Text(title)
          // 与卡片内的小标题同为 15：九节是「章」、卡片内是「条」，同号不同位置靠留白区分层级，
          // 比"章 14 / 条 15"这种反直觉的字号倒挂更稳
          .fontSize(15)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
        Text(sub)
          .fontSize(11.5)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Image($r('app.media.chevron_right'))
        .width(15)
        .height(15)
        .fillColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        // 展开时朝下（90°），收起时朝右（0°）
        .rotate({ angle: this.isFolded(bit) ? 0 : 90 })
    }
    .width('100%')
    .padding({ left: 6, right: 6, top: 20, bottom: 8 })
    // 记录本节标题在内容 Column 里的局部 y，供分区胶囊跳转（见 secY 注释）。
    // 折叠切换、换字号、切语言都会让布局位移 → 这个回调自然会来一次，不需要额外刷新时机。
    .onAreaChange((_o: Area, n: Area) => {
      const y: number = n.position.y as number;
      if (y >= 0 && this.secY[bit] !== y) {
        this.secY[bit] = y;
      }
    })
    .onClick(() => {
      this.toggleFold(bit);
    })
  }

  /**
   * 实时预览：不是画一张示意图，而是**真的挂一张 MaterialCard**。
   * 材质档位、投影、圆角、按压缩放全部走当前设置，按住就能试出手感；
   * 副标题把当前三项关键参数直接写出来，省得来回翻卡片确认。
   */
  @Builder
  previewSection() {
    Column() {
      Row() {
        Text(T('实时预览'))
          .fontSize(15)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text(T('按住卡片可试按压'))
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
      }
      .width('100%')
      .margin({ bottom: 10 })

      MaterialCard({
        cardPadding: 14,
        cardRadius: 16,
        cardBg: $r('app.color.bg_card'),
        cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
        cardBorderW: GlassMaterial.borderWidth(),
        cardBorderC: GlassMaterial.borderColor(),
        cardOnClick: () => {
        }
      }) {
        Row() {
          Stack() {
            Circle()
              .width(40)
              .height(40)
              .fill(Theme.rgba(Theme.colorOf(this.themeColor), 0.16))
            Text(T('预'))
              .fontSize(15)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor(Theme.colorOf(this.themeColor))
          }
          .width(40)
          .height(40)

          Column({ space: 3 }) {
            Text(T('示例卡片'))
              .fontSize(14)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor($r('app.color.text_primary'))
            Text(`${this.matPreset < 0 ? T('自定义') : T(presetName(this.matPreset))} · ${this.pressLevelName()} · ${T('壁纸与主题色实时套用')}`)
              .fontSize(11)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          .margin({ left: 12 })

          // 原先这里是个右箭头，但卡片点了没有任何跳转 —— 箭头在暗示「可进入」，
          // 实际只是演示按压手感，容易让用户以为点坏了。改成明确的「按住试试」提示。
          Text(T('按住试试'))
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .backgroundColor($r('app.color.bg_chip'))
            .borderRadius(9)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
    }
    .width('100%')
    .margin({ top: 14 })
  }

  /** 按压强度胶囊：只传常量档位，选中态在体内读 this.pressLevel（值参数不订阅状态） */
  @Builder
  pressChip(label: string, lv: number) {
    Text(label)
      .fontSize(12)
      .fontColor(this.pressLevel === lv ? Theme.onColor(Theme.colorOf(this.themeColor)) : $r('app.color.text_secondary'))
      .backgroundColor(this.pressLevel === lv ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'))
      .padding({ left: 12, right: 12, top: 5, bottom: 5 })
      .borderRadius(12)
      .margin({ right: 6, bottom: 6 })
      .clickEffect({ level: ClickEffectLevel.LIGHT })
      .onClick(() => {
        AppearanceStore.setPressLevel(lv);
      })
  }

  /**
   * 交互节：滚动隐藏顶栏/底栏。
   * 原来在「我的 → 设置」里，与外观类开关混在功能性设置里不伦不类；
   * 迁到这里后与材质/动画同页，预览卡按住的按压手感也能顺带对照。
   */
  @Builder
  interactionSection() {
    MaterialCard({
      cardPadding: 16,
      cardRadius: 16,
      cardMargin: { top: 14, right: 0, bottom: 0, left: 0 },
      cardBg: $r('app.color.bg_card'),
      cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      cardBorderW: GlassMaterial.borderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      // 含 Toggle / Slider 等交互控件 → 关掉跟手流光与按压缩放：
      // 跟手流光每个 Move 都写 @State 触发整卡重渲染，会打断 Toggle 开关动画与 Slider 拖动。
      cardGlow: false,
      cardClickEffect: false
    }) {
      Column() {
        if (DeviceForm.isTv()) {
          Text(T('智慧屏不提供该开关：遥控器没有连续滚动手势，顶栏与底栏恒为常显'))
            .fontSize(11)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        } else {
          Row() {
            Column({ space: 3 }) {
              Text(T('滚动隐藏底部标签栏'))
                .fontSize(15)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                .fontColor($r('app.color.text_primary'))
              Text(T('下滑浏览时底栏收走，上滑或回到顶部自动回来；关闭后底栏常显'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Toggle({ type: ToggleType.Switch, isOn: this.navAutoHide })
              .selectedColor(Theme.colorOf(this.themeColor))
              .hitTestBehavior(HitTestMode.None)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .onClick(() => { this.setNavAutoHide(!this.navAutoHide); })

          Divider()
            .color(GlassMaterial.borderColor())
            .margin({ top: 12, bottom: 12 })

          // 顶栏跟随隐藏：**默认开启**（2.10.15）。
          //
          // 这里原先挂过 `.enabled(this.navAutoHide)` + `opacity(0.45)`，本意是"底栏都不藏，
          // 顶栏跟着藏没意义"。但实际后果是：只要用户把上一项「滚动隐藏底部标签栏」关掉，
          // 这个开关就变灰**点不动**，副标题还写着「需先开启上方…」——
          // 用户视角就是「标题栏根本藏不起来，开关还是个坏的」。
          // 两者本来就该各管各的：可以只藏顶栏（读长文时最有用），也可以只藏底栏。
          Row() {
            Column({ space: 3 }) {
              Text(T('标题栏也一起隐藏'))
                .fontSize(15)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                .fontColor($r('app.color.text_primary'))
              Text(T('默认开启：滚动时标题栏与底栏一起滑走。关掉后标题栏常显，页面更稳'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Toggle({ type: ToggleType.Switch, isOn: this.topBarHide })
              .selectedColor(Theme.colorOf(this.themeColor))
              .hitTestBehavior(HitTestMode.None)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .onClick(() => { this.setTopBarHide(!this.topBarHide); })

          Divider()
            .color(GlassMaterial.borderColor())
            .margin({ top: 12, bottom: 12 })

          // 页面平滑切换：原先是「交互细节」单独一张卡，和本节只隔六节却语义重叠。
          // 并入同一张卡后，一屏内就能把「滚动行为 + 切页动画」两个手感项一起调完。
          Row() {
            Column({ space: 3 }) {
              Text(T('页面平滑切换'))
                .fontSize(15)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                .fontColor($r('app.color.text_primary'))
              Text(T('底部页签切换时页面平滑滑动过渡，关闭后立即切换'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Toggle({ type: ToggleType.Switch, isOn: this.smoothPage })
              .selectedColor(Theme.colorOf(this.themeColor))
              .hitTestBehavior(HitTestMode.None)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .onClick(() => { AppearanceStore.setSmoothPageSwitch(!this.smoothPage); })
        }
      }
      .width('100%')
    }
  }

  /** 沉浸光感节：全局开关 + 真机诊断行（API≥26 才显示；开关写入后全站卡片/按钮跟随切换） */
  @Builder
  immersiveSection() {
    if (isApi26OrAbove()) {
      MaterialCard({
        cardPadding: 16,
        cardRadius: 16,
        cardMargin: { top: 14, right: 0, bottom: 0, left: 0 },
        cardBg: $r('app.color.bg_card'),
        cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
        cardBorderW: GlassMaterial.borderWidth(),
        cardBorderC: GlassMaterial.borderColor(),
        // 含 Toggle / Slider 等交互控件 → 关掉跟手流光与按压缩放：
        // 跟手流光每个 Move 都写 @State 触发整卡重渲染，会打断 Toggle 开关动画与 Slider 拖动。
        cardGlow: false,
        cardClickEffect: false
      }) {
        Column() {
          Row() {
            Column({ space: 3 }) {
              Text(T('全局沉浸光感'))
                .fontSize(15)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                .fontColor($r('app.color.text_primary'))
              Text(T('沉浸光感需鸿蒙7及以上版本，开启后提升美观度，搭配壁纸更佳！注：开启后会导致掉帧卡顿和发热，请谨慎选择开启。本效果参考开源项目「鸿米家（miha）」实现，特此致谢——没有它就没有这个效果！'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Toggle({ type: ToggleType.Switch, isOn: this.immersiveSwitchOn })
              .selectedColor(Theme.colorOf(this.themeColor))
              .hitTestBehavior(HitTestMode.None)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .onClick(() => { this.toggleImmersive(!this.immersiveSwitchOn); })

          // 背景跟随主题色：光感开启后玻璃会透出底色，绿底/红底观感差 → 可关闭取色
          Row() {
            Column({ space: 3 }) {
              Text(T('背景跟随主题色'))
                .fontSize(14)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor($r('app.color.text_primary'))
              Text(T('关闭后页面底色不再混入主题色，保持中性底色（避免绿底/红底观感）'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Toggle({ type: ToggleType.Switch, isOn: this.pageBgTint })
              .selectedColor(Theme.colorOf(this.themeColor))
              .hitTestBehavior(HitTestMode.None)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .onClick(() => { AppearanceStore.setPageBgTint(!this.pageBgTint); })
          .margin({ top: 12 })

          // 卡片降级样式：仅关闭沉浸光感时展示（开启时降级不生效，展示会冲突）
          if (!this.immersiveEffect) {
          Row() {
            Column({ space: 3 }) {
              Text(T('卡片降级样式'))
                .fontSize(14)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor($r('app.color.text_primary'))
              Text(T('关闭沉浸光感后，卡片使用云母磨砂还是实色纯底'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Row({ space: 6 }) {
              this.cardFallbackChip('云母', 'mica')
              this.cardFallbackChip('实色', 'solid')
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .margin({ top: 12 })
          // 开关沉浸光感时：区块淡入下移出现 / 淡出上收消失（配合 setImmersive 内 animateTo）
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.translate({ y: 8 }))
            .animation({ duration: 240, curve: Curve.Friction }))
          }

        }
        .width('100%')
      }
    }
  }

  /** 沉浸光感增强节：卡片沾色 / 主题色流光 / 卡片流光触感 / 高权限自定义主题色（参考项目同款 4 开关） */
  @Builder
  glowExtraSection() {
    if (isApi26OrAbove()) {
      MaterialCard({
        cardPadding: 16,
        cardRadius: 16,
        cardMargin: { top: 14, right: 0, bottom: 0, left: 0 },
        cardBg: $r('app.color.bg_card'),
        cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
        cardBorderW: GlassMaterial.borderWidth(),
        cardBorderC: GlassMaterial.borderColor(),
        // 含 Toggle / Slider 等交互控件 → 关掉跟手流光与按压缩放：
        // 跟手流光每个 Move 都写 @State 触发整卡重渲染，会打断 Toggle 开关动画与 Slider 拖动。
        cardGlow: false,
        cardClickEffect: false
      }) {
        Column() {
          Row() {
            Column({ space: 3 }) {
              Text(T('卡片沾色'))
                .fontSize(14)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor($r('app.color.text_primary'))
              Text(T('开启后所有卡片底色混入 10% 主题色'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Toggle({ type: ToggleType.Switch, isOn: this.cardTint })
              .selectedColor(Theme.colorOf(this.themeColor))
              .hitTestBehavior(HitTestMode.None)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .onClick(() => { AppearanceStore.setCardTint(!this.cardTint); })

          Divider()
            .color($r('app.color.divider'))
            .margin({ top: 12, bottom: 12 })

          Row() {
            Column({ space: 3 }) {
              Text(T('主题色流光'))
                .fontSize(14)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor($r('app.color.text_primary'))
              Text(T('按压卡片的流光与光晕改用主题色；关闭后为系统默认白光'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Toggle({ type: ToggleType.Switch, isOn: this.pressGlow })
              .selectedColor(Theme.colorOf(this.themeColor))
              .hitTestBehavior(HitTestMode.None)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .onClick(() => { AppearanceStore.setPressGlow(!this.pressGlow); })

          Divider()
            .color($r('app.color.divider'))
            .margin({ top: 12, bottom: 12 })

          Row() {
            Column({ space: 3 }) {
              Text(T('卡片流光触感'))
                .fontSize(14)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor($r('app.color.text_primary'))
              Text(T('开启后按压卡片出现跟手流光；关闭只有卡间缝隙的环境光'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Toggle({ type: ToggleType.Switch, isOn: this.cardGlowTouch })
              .selectedColor(Theme.colorOf(this.themeColor))
              .hitTestBehavior(HitTestMode.None)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .onClick(() => { AppearanceStore.setCardGlowTouch(!this.cardGlowTouch); })

          Divider()
            .color($r('app.color.divider'))
            .margin({ top: 12, bottom: 12 })

          Row() {
            Column({ space: 3 }) {
              Text(T('高权限自定义主题色'))
                .fontSize(14)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor($r('app.color.text_primary'))
              Text(T('默认只有内置主题色会染到页面背景；开启后自定义颜色也会'))
                .fontSize(11)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Toggle({ type: ToggleType.Switch, isOn: this.customAccentFull })
              .selectedColor(Theme.colorOf(this.themeColor))
              .hitTestBehavior(HitTestMode.None)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .onClick(() => { AppearanceStore.setCustomAccentFull(!this.customAccentFull); })
        }
        .width('100%')
      }
    }
  }

  /** 字重模式胶囊：MaterialButton（选中=主题色叠层白字，未选中=bg_chip 玻璃胶囊） */
  @Builder
  fontWeightChip(mode: string, label: string) {
    MaterialButton({
      btnRadius: 12,
      btnBg: this.fontWeightMode === mode ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'),
      btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      btnBorderW: GlassMaterial.borderWidth(),
      btnBorderC: GlassMaterial.borderColor(),
      btnTint: this.fontWeightMode === mode ? Theme.colorOf(this.themeColor) : '',
      btnTintRatio: 0.85,
      btnOnClick: (): void => {
        AppearanceStore.setFontWeightMode(mode);
      }
    }) {
      Text(label)
        .fontSize(12)
        .fontColor(this.fontWeightMode === mode ? Theme.onBrand() : $r('app.color.text_primary'))
        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
    }
  }

  /** 字号模式胶囊：MaterialButton（切换后立即应用全局字号缩放） */
  @Builder
  fontSizeChip(mode: string, label: string) {
    MaterialButton({
      btnRadius: 12,
      btnBg: this.fontSizeMode === mode ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'),
      btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      btnBorderW: GlassMaterial.borderWidth(),
      btnBorderC: GlassMaterial.borderColor(),
      btnTint: this.fontSizeMode === mode ? Theme.colorOf(this.themeColor) : '',
      btnTintRatio: 0.85,
      btnOnClick: (): void => {
        // 在 animateTo 里改模式，下方自定义字号滑条才能播放 .transition 弹出/收回动效
        this.getUIContext().animateTo({ duration: 220, curve: Curve.Friction }, () => {
          AppearanceStore.setFontSizeMode(mode);
          AppearanceStore.applyFontSizeScale();
        });
      }
    }) {
      Text(label)
        .fontSize(12)
        .fontColor(this.fontSizeMode === mode ? Theme.onBrand() : $r('app.color.text_primary'))
        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
    }
  }

  /** 字体节：字体管理入口 + 字重模式 + 字号大小（跟随系统 / 自定义 Slider） */
  @Builder
  fontSection() {
    MaterialCard({
      cardPadding: 16,
      cardRadius: 16,
      cardMargin: { top: 14, right: 0, bottom: 0, left: 0 },
      cardBg: $r('app.color.bg_card'),
      cardBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      cardBorderW: GlassMaterial.borderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      // 含 Toggle / Slider 等交互控件 → 关掉跟手流光与按压缩放：
      // 跟手流光每个 Move 都写 @State 触发整卡重渲染，会打断 Toggle 开关动画与 Slider 拖动。
      cardGlow: false,
      cardClickEffect: false
    }) {
      Column() {
        // 字体管理入口（上传 / 选择中英文字体 / 删除）
        Row() {
          Column({ space: 3 }) {
            Text(T('字体管理'))
              .fontSize(15)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
              .fontColor($r('app.color.text_primary'))
            Text(T('上传字体 / 选择中英文字体 / 删除已上传字体'))
              .fontSize(11)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text(T('前往 ›'))
            .fontSize(13)
            .fontColor(Theme.colorOf(this.themeColor))
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          this.openFontManage();
        })

        Divider()
          .color($r('app.color.divider'))
          .margin({ top: 12, bottom: 12 })

        // 字重模式（跟随 / 细 / 轻 / 常规 / 中等 / 粗）
        Text(T('字体粗细'))
          .fontSize(13)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor($r('app.color.text_primary'))
          .width('100%')
        Row({ space: 8 }) {
          this.fontWeightChip('follow', '跟随')
          this.fontWeightChip('thin', '细')
          this.fontWeightChip('light', '轻')
          this.fontWeightChip('regular', '常规')
          this.fontWeightChip('medium', T('中等'))
          this.fontWeightChip('bold', '粗')
        }
        .width('100%')
        .margin({ top: 8 })

        Divider()
          .color($r('app.color.divider'))
          .margin({ top: 12, bottom: 12 })

        // 字号模式
        Row() {
          Text(T('字体大小'))
            .fontSize(13)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor($r('app.color.text_primary'))
          Blank()
          Row({ space: 8 }) {
            this.fontSizeChip('follow', T('跟随系统'))
            this.fontSizeChip('custom', T('自定义'))
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        // 自定义字号滑杆（12~28，基准 16，应用级缩放即时生效）
        if (this.fontSizeMode === 'custom') {
          Row() {
            Text(T('字号'))
              .fontSize(12)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
              .margin({ right: 10 })
            Slider({
              value: this.fontSizeValue,
              min: 12,
              max: 28,
              step: 1,
              style: SliderStyle.OutSet
            })
              .layoutWeight(1)
              .showSteps(true)
              .onChange((value: number) => {
                AppearanceStore.setFontSizeValue(value);
                AppearanceStore.applyFontSizeScale();
              })
            Text(`${this.fontSizeValue}`)
              .fontSize(13)
              .fontColor(Theme.colorOf(this.themeColor))
              .width(30)
              .textAlign(TextAlign.End)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .margin({ top: 10 })
          // 自定义字号滑条：切「自定义」时淡入下移、切走时收回
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.translate({ y: 8 }))
            .animation({ duration: 220, curve: Curve.Friction }))
        }
      }
      .width('100%')
    }
  }


  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.TopStart }) {
        // 二级页壁纸底层（本页自身也能看到当前壁纸背景）
        WallpaperFill()
        Column() {
        Scroll(this.secScroller) {
          Column() {
            // 悬浮顶栏让位（正文默认从顶栏下方开始，上滑可滚入其渐变下层透出）
            Column().width('100%').height(this.getUIContext().px2vp(this.topInsetPx) + 60)
            // ① 实时预览（最上面）：材质 / 按压 / 主题色一眼可见，按住卡片就是真实手感
            this.previewSection()

            // ② 分区索引条：九节全展开要滑四屏，靠拖找不到东西 —— 胶囊直达 + 右端一键全展开/收起。
            this.sectionIndexBar()

            // ── 分区排序原则：高频在上、低频在下 —— 主题色 / 壁纸 / 字体是「一进来就要调」的三节，
            //    光感三节放中段，交互与灰体文字偏工程味放后面，主题组合是一次性动作压轴。
            //    每节都是「标题行 + 可折叠内容」：默认全展开，收起后只留一行；
            //    标题行点整行切换，bit 从常量传进 @Builder，展开态由体内 this.foldBits 决定。
            // ③ 主题色
            this.foldHeader(T('主题色'), T('顶栏底色与强调色'), 5)
            if (!this.isFolded(5)) {
              this.themeSection()
            }

            // ④ 全局壁纸（原排在第 9 位，要滚两屏才看得到 → 提到主题色之后）
            this.foldHeader(T('全局壁纸'), T('选择图片 / 蒙版 / 图像地址'), 6)
            if (!this.isFolded(6)) {
              // ── 壁纸（卡片）：选择 / 取消 / 蒙版 / 图像地址 ──
              // 含 TextInput（URL 导入），保留 Stack 手写结构（MaterialCard 的 onTouch
              // 写 @State 会打断输入框焦点），材质判定走 matOn()（受全局开关控制）。
              Stack({ alignContent: Alignment.TopStart }) {
                if (this.matOn()) {
                  MaterialCardLayer({ layerRadius: 16, layerShadow: false })
                }
                this.tintOverlayLayer()
                Column() {
                Text(T('全局壁纸'))
                  .fontSize(15)
                  .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
                  .margin({ bottom: 10 })
              // 自定义壁纸（已启用时预览）
              if (this.wallpaperId.startsWith('c:')) {
                Text(T('自定义壁纸'))
                  .fontSize(15)
                  .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
                  .margin({ top: 8, bottom: 10 })

                Image(`file://${this.wallpaperId.substring(2)}`)
                  .width('100%')
                  .height(160)
                  .objectFit(ImageFit.Cover)
                  .borderRadius(12)
                  .backgroundColor($r('app.color.bg_chip'))

                Text(T('已使用自定义壁纸'))
                  .fontSize(12)
                  .fontColor(Theme.colorOf(this.themeColor))
                  .width('100%')
                  .textAlign(TextAlign.Center)
                  .margin({ top: 8 })
              }
              // 操作区：选择图片 → 裁剪页（缩放/平移 → 按屏幕比例裁切应用）；材质按钮整宽
              Row() {
                MaterialButton({
                  btnRadius: 21,
                  btnBg: Theme.colorOf(this.themeColor),
                  btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
                  btnBorderW: GlassMaterial.borderWidth(),
                  btnBorderC: GlassMaterial.borderColor(),
                  btnTint: Theme.colorOf(this.themeColor),
                  btnTintRatio: 0.55,
                  btnOnClick: (): void => {
                    this.openCropPage();
                  }
                }) {
                  Text(T('选择图片并裁剪'))
                    .fontSize(14)
                    .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                    // 彩底按钮固定白字（用户要求：浅色模式下黑字不合适）
                    .fontColor(Theme.onBrand())
                    .width('100%')
                    .textAlign(TextAlign.Center)
                    .height(42)
                }
              }
              // 注意：本 Row 是竖向 Column 的子节点，绝不能挂 layoutWeight(1)
              // （会在主轴上分配竖向空间 → 按钮行被撑高、间距变大）；
              // 整宽由 Row.width('100%') + 按钮内容 width('100%') 共同保证。
              .width('100%')
              .margin({ top: 18 })
              // 取消壁纸：恢复默认纯色背景（淡红玻璃按钮；材质生效时淡红叠层保留颜色语义）
              Row() {
                MaterialButton({
                  btnRadius: 21,
                  btnBg: '#F2A0B5',
                  btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
                  btnBorderW: GlassMaterial.borderWidth(),
                  btnBorderC: GlassMaterial.borderColor(),
                  btnTint: '#F2A0B5',
                  btnTintRatio: 0.55,
                  btnOnClick: (): void => {
                    this.cancelWallpaper();
                  }
                }) {
                  Text(T('取消壁纸'))
                    .fontSize(14)
                    .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                    .fontColor(Color.White)
                    .width('100%')
                    .textAlign(TextAlign.Center)
                    .height(42)
                }
              }
              // 同上：竖向 Column 的子节点不挂 layoutWeight(1)，避免间距被撑大
              .width('100%')
              .margin({ top: 12 })
              // 壁纸蒙版开关：关闭后不叠加可读性遮罩（文字仍会自动适配颜色）
              Row() {
                Column() {
                  Text(T('壁纸蒙版'))
                    .fontSize(13)
                    .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                    .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                  Text(T('在壁纸上叠加可读性遮罩，保证文字清晰'))
                    .fontSize(11)
                    .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
                    .margin({ top: 2 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.wallpaperMask })
                  .selectedColor(Theme.colorOf(this.themeColor))
                  .hitTestBehavior(HitTestMode.None)
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .onClick(() => { this.setWallpaperMask(!this.wallpaperMask); })
              .margin({ top: 12 })
              // URL 导入壁纸：直接填图片链接，下载到应用目录并应用（输入框材质承载层）
              Row() {
                Stack({ alignContent: Alignment.TopStart }) {
                  if (this.matOn()) {
                    MaterialCardLayer({ layerRadius: $r('sys.float.corner_radius_level12'), layerShadow: false })
                  }
                  TextInput({ text: this.urlText, placeholder: '编辑图像地址（支持API地址）' })
                    .height(48)
                    .enterKeyType(EnterKeyType.Done)
                    .borderRadius($r('sys.float.corner_radius_level12'))
                    .fontSize($r('sys.float.Body_L'))
                    .fontWeight(this.fwMode === 'follow' ? FontWeight.Regular : AppearanceStore.fontWeight(FontWeight.Regular))
                    .backgroundColor(this.matOn() ? Color.Transparent : $r('sys.color.comp_background_tertiary'))
                    .caretStyle({ color: $r('sys.color.font_emphasize') })
                    .type(InputType.Normal)
                    .fontColor(Theme.colorOf(this.themeColor))
                    .placeholderFont({ size: $r('sys.float.Body_L'), weight: FontWeight.Regular })
                    .width('100%')
                    .onChange((v: string) => {
                      this.urlText = v;
                    })
                    .onSubmit(() => {
                      this.importByUrl();
                    })
                }
                .layoutWeight(1)
                MaterialButton({
                  btnRadius: 21,
                  btnBg: Theme.colorOf(this.themeColor),
                  btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
                  btnBorderW: GlassMaterial.borderWidth(),
                  btnBorderC: GlassMaterial.borderColor(),
                  btnTint: Theme.colorOf(this.themeColor),
                  btnTintRatio: 0.55,
                  btnMargin: { top: 0, right: 0, bottom: 0, left: 12 },
                  btnOnClick: (): void => {
                    this.importByUrl();
                  }
                }) {
                  Text(T('保存'))
                    .fontSize(14)
                    .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                    // 彩底按钮固定白字（用户要求：浅色模式下黑字不合适）
                    .fontColor(Theme.onBrand())
                    .width(96)
                    .textAlign(TextAlign.Center)
                    .height(42)
                }
              }
              .width('100%')
              .margin({ top: 12 })
              .alignItems(VerticalAlign.Center)
              // URL 行上移到提示文本上方；提示放其下
              Text(T('提示：壁纸应用在主界面五个 Tab 与多数二级页背景，切换后即时生效；课程表页保持纯色底不受影响；各功能卡片保持原有底色以保证可读性。取消壁纸即恢复默认纯色背景。'))
                .fontSize(11)
                .lineHeight(18)
                .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
                .width('100%')
                .margin({ top: 12 })
              }
              .width('100%')
              .padding(16)
              }
              .width('100%')
              .borderRadius(16)
              .clip(true)
              .backgroundColor(this.cardBg($r('app.color.bg_card')))
              .backgroundBlurStyle(this.cardBlurFb())
              .border({ width: this.matOn() ? 0 : (GlassMaterial.borderWidth()), color: GlassMaterial.borderColor() })
              .margin({ top: 14 })
            }

            // ⑤ 字体（原为裸卡片、不参与折叠 → 现在纳入折叠体系）
            this.foldHeader(T('字体'), T('字体管理 / 字体粗细 / 字号'), 7)
            if (!this.isFolded(7)) {
              this.fontSection()
            }

            // ⑥ 沉浸光感三节（沉浸光感 / 光感增强 / 材质细节）只在 API≥26 出现，标题行跟着一起判，避免留一个点不开的空标题
            if (isApi26OrAbove()) {
              this.foldHeader(T('沉浸光感'), T('总开关 / 底色跟随 / 卡片降级样式'), 0)
              if (!this.isFolded(0)) {
                this.immersiveSection()
              }

              this.foldHeader(T('光感增强'), T('卡片沾色 / 主题色流光 / 流光触感'), 1)
              if (!this.isFolded(1)) {
                this.glowExtraSection()
              }

              this.foldHeader(T('材质细节'), T('光感方案 / 三区域档位 / 赋色 / 投影与按压'), 2)
              if (!this.isFolded(2)) {
                this.materialDetailSection()
              }
            }

            // ⑦ 交互与动画：原「交互」与「交互细节」两张卡语义重叠且隔了六节，
            //    现在合并到同一节（页面平滑切换已并入 interactionSection 卡片内）。
            this.foldHeader(T('交互与动画'), T('底栏自动隐藏 / 标题栏跟随 / 页面平滑切换'), 4)
            if (!this.isFolded(4)) {
              this.interactionSection()
            }

            // ⑧ 灰体文字
            this.foldHeader(T('灰体文字'), T('次要 / 辅助文字的配色与样式'), 3)
            if (!this.isFolded(3)) {
              this.grayTextSection()
            }


            // ⑨ 主题组合（压轴：一次性动作，用得最少）
            this.foldHeader(T('主题组合'), T('保存当前外观 / 一键套用'), 8)
            if (!this.isFolded(8)) {
              // ── 主题组合（卡片）──
              // 含 TextInput（组合名称），同壁纸卡：Stack 手写结构 + 受开关控制的承载层。
              Stack({ alignContent: Alignment.TopStart }) {
                if (this.matOn()) {
                  MaterialCardLayer({ layerRadius: 16, layerShadow: false })
                }
                this.tintOverlayLayer()
                Column() {
              // ── 主题组合：保存/应用（背景 + 顶栏颜色 + 副标题颜色）──
              Text(T('主题组合'))
                .fontSize(15)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                .fontColor($r('app.color.text_primary'))
                .width('100%')
                .margin({ top: 4, bottom: 10 })
              Row() {
                Stack({ alignContent: Alignment.TopStart }) {
                  if (this.matOn()) {
                    MaterialCardLayer({ layerRadius: $r('sys.float.corner_radius_level12'), layerShadow: false })
                  }
                  TextInput({ text: this.comboName, placeholder: '组合名称（如：夜间阅读）' })
                    .height(48)
                    .enterKeyType(EnterKeyType.Done)
                    .borderRadius($r('sys.float.corner_radius_level12'))
                    .fontSize($r('sys.float.Body_L'))
                    .fontWeight(this.fwMode === 'follow' ? FontWeight.Regular : AppearanceStore.fontWeight(FontWeight.Regular))
                    .backgroundColor(this.matOn() ? Color.Transparent : $r('sys.color.comp_background_tertiary'))
                    .caretStyle({ color: $r('sys.color.font_emphasize') })
                    .type(InputType.Normal)
                    .fontColor(Theme.colorOf(this.themeColor))
                    .placeholderFont({ size: $r('sys.float.Body_L'), weight: FontWeight.Regular })
                    .width('100%')
                    .onChange((v: string) => {
                      this.comboName = v;
                    })
                }
                .layoutWeight(1)
                MaterialButton({
                  btnRadius: 20,
                  btnBg: Theme.colorOf(this.themeColor),
                  btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
                  btnBorderW: GlassMaterial.borderWidth(),
                  btnBorderC: GlassMaterial.borderColor(),
                  btnTint: Theme.colorOf(this.themeColor),
                  btnTintRatio: 0.55,
                  btnMargin: { top: 0, right: 0, bottom: 0, left: 10 },
                  btnOnClick: (): void => {
                    this.saveCombo();
                  }
                }) {
                  Text(T('保存当前组合'))
                    .fontSize(14)
                    .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                    .fontColor(Theme.onBrand())
                    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
                }
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              ForEach(this.combos, (c: ThemeCombo) => {
                // 卡片套 Stack：DissolveBurst 覆盖其上，删除时从卡片中心爆散主题色粒子
                Stack() {
                Row() {
                  // 壁纸缩略图（自定义壁纸走 file://；未设置时显示占位块）
                  if (c.wallpaper.startsWith('c:')) {
                    Image(`file://${c.wallpaper.substring(2)}`)
                      .width(40)
                      .height(40)
                      .borderRadius(10)
                      .objectFit(ImageFit.Cover)
                      .backgroundColor($r('app.color.bg_chip'))
                      .margin({ right: 12 })
                  } else if (c.wallpaper !== 'none' && c.wallpaper.length > 0) {
                    // 旧内置壁纸 id（已移除资源）：仅显示占位块
                    Column()
                      .width(40)
                      .height(40)
                      .borderRadius(10)
                      .backgroundColor($r('app.color.bg_chip'))
                      .margin({ right: 12 })
                  } else {
                    Column()
                      .width(40)
                      .height(40)
                      .borderRadius(10)
                      .backgroundColor($r('app.color.bg_chip'))
                      .margin({ right: 12 })
                  }
                  Column() {
                    Text(c.name)
                      .fontSize(14)
                      .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                      .fontColor($r('app.color.text_primary'))
                    // 颜色预览点：顶栏色 + 副标题色（空=自动，显示描边空点）
                    Row({ space: 6 }) {
                      Row()
                        .width(12)
                        .height(12)
                        .borderRadius(6)
                        .backgroundColor(Theme.colorOf(c.theme))
                      Row()
                        .width(12)
                        .height(12)
                        .borderRadius(6)
                        .backgroundColor(c.subtitle.length > 0 ? c.subtitle : Color.Transparent)
                        .border({ width: 1, color: $r('app.color.divider') })
                    }
                    .margin({ top: 4 })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  Text(T('应用'))
                    .fontSize(12)
                    .fontColor(Theme.onColor(Theme.colorOf(this.themeColor)))
                    .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                    .backgroundColor(Theme.colorOf(this.themeColor))
                    .borderRadius(12)
                    .onClick(() => {
                      this.applyCombo(c);
                    })
                  Text(T('删除'))
                    .fontSize(12)
                    .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                    .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                    .backgroundColor($r('app.color.bg_chip'))
                    .borderRadius(12)
                    .margin({ left: 8 })
                    .onClick(() => {
                      this.deleteCombo(c.name);
                    })
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 10, bottom: 10 })
                .backgroundColor($r('app.color.bg_chip'))
                .borderRadius(14)
                // 删除中的卡片淡出收起
                .opacity(this.deletingCombo === c.name ? 0 : 1)
                DissolveBurst({ trigger: this.deletingCombo === c.name ? this.comboBurstSeq : 0 })
                }
                .width('100%')
                .margin({ top: 10 })
                // 卡片增删转场：删除时高度收缩淡出（大卡片随之缩回），保存时淡入
                .transition(TransitionEffect.OPACITY
                  .combine(TransitionEffect.translate({ y: 16 }))
                  .animation({ duration: 260, curve: Curve.EaseOut }))
              }, (c: ThemeCombo) => c.name + '|' + c.wallpaper + '|' + c.theme + '|' + c.subtitle)
              }
              .width('100%')
              .padding(16)
              }
              .width('100%')
              .borderRadius(16)
              .clip(true)
              .backgroundColor(this.cardBg($r('app.color.bg_card')))
              .backgroundBlurStyle(this.cardBlurFb())
              .border({ width: this.matOn() ? 0 : (GlassMaterial.borderWidth()), color: GlassMaterial.borderColor() })
              .margin({ top: 14 })
            }


          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 24 })
        }
        .width(DeviceForm.contentWOf(this.uiSizeClass))
        .constraintSize({ maxWidth: '100%' })
        .height('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
        .edgeEffect(EdgeEffect.Spring)
        // 沉浸：外观设置正文下滑时让顶栏与底栏一起滑走
        .onScroll((_x: number, offY: number) => {
          NavImmersive.onScrollStep(offY);
        })
        .onScrollStop(() => { NavImmersive.onScrollStop(); })
        // 滚到顶一律全显：沉到底之后如果内容到顶了，用户视角就是「看不到东西了」，
        // 此时必须把顶栏/底栏还回来（官方 DynamicHide 也是这个规则）
        .onReachStart(() => { NavImmersive.revealFromEdge(); })
        }
        .width('100%')
        .height('100%')
        .alignItems(HorizontalAlign.Center)

        // 顶栏悬浮（最上层）：正文顶部已让位，上滑可滚入其渐变下层透出
        // 副标题顺序与页内分区顺序一致（主题色 → 壁纸 → 字体 → 光感），且走 T() 支持多语言
        PageHeader({
          title: T('外观设置'),
          subtitle: T('主题色 · 壁纸 · 字体 · 光感'),
          onBack: () => {
            AppState.stack.pop();
          }
        })
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.bg_page'))
    }
    .hideTitleBar(true)
    .backgroundColor($r('app.color.bg_page'))
    // 灰字广播依赖登记：表达式引用 grayTick（恒真不改变视觉），广播时本页整体重算
    .opacity(this.grayTick >= 0 ? 1 : 1)
  }
}
