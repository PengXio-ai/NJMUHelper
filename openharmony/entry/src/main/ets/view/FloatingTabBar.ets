/**
 * FloatingTabBar — 悬浮胶囊底栏（自绘，不依赖 HDS）
 *
 * 为什么自绘：
 *  - 之前用 HdsTabs 的 barFloatingStyle（`@since 6.1.0(23)`，华为专有），
 *    在低版本 ROM / 开源鸿蒙上没有该能力时整段配置被忽略 → 底栏退化成通栏甚至不可见
 *    （用户侧表现就是"悬浮导航栏失效"）。沉浸浏览靠 `barBottomMargin: -160` 推出屏幕，
 *    负 Length 属非法值，一次赋值就可能让悬浮样式整体失效且不会自愈。
 *  - 自绘后：位置/尺寸/动画/hitTest 全部自己掌控，两个工程（华为版 / 开源鸿蒙版）共用同一份，
 *    不再出现"鸿蒙版是胶囊、OH 版是通栏"的分叉。
 *
 * 观感（三层叠出来的"沉浸光感"）：
 *  ① 底层：`MaterialCardLayer`（ToggleType.Button 承载系统沉浸材质）—— 只有它能让 API26 的
 *    systemMaterial 在内容区真正渲染，布局容器直接挂 systemMaterial 是无效的；
 *    低版本 / OH 上材质构造失败 → 自动不渲染，由外壳的毛玻璃兜底，不留白块。
 *  ② 中层：主题色斜向渐变光斑（暖光从左上浸入，右下渐隐）+ 细亮边 —— 这是"光感"的来源，
 *    纯系统材质只有灰玻璃，没有主题色。
 *  ③ 上层：图标与文字；选中项背后再压一块主题色圆角块 + 柔光。
 *
 * 隐藏策略：整体平移出屏 + 关掉命中测试（不用负边距，避免把整段样式配置打成非法值）。
 */
import { LengthMetrics, ColorMetrics } from '@kit.ArkUI';
import { AppearanceStore } from '../common/AppearanceStore';
import { Anim } from '../common/Anim';
import { DeviceForm } from '../common/DeviceForm';
import { I18n } from '../common/I18n';
import { ResponsiveUtil } from '../common/ResponsiveUtil';
import { isApi26OrAbove, materialAvailable, pressLightColor, AREA_BAR } from '../common/SystemMaterial';
import { Theme } from '../common/ThemeUtil';
import { WallpaperTone } from '../common/WallpaperTone';
import { MaterialCardLayer } from './common/MaterialCarrier';

/** 材质生效时的空阴影（材质自带阴影，再叠一层会发黑） */
const NO_SHADOW: ShadowOptions = { radius: 0, color: 'rgba(0,0,0,0)', offsetX: 0, offsetY: 0 };

/**
 * 五个 Tab 的序号（模块级常量，避免每次 build 新建数组 → ForEach 每帧重算 diff）。
 */
const TAB_INDEXES: number[] = [0, 1, 2, 3, 4];
/** 条目占比：5 项均分 → 20%（指示块宽度与一格的位移都用它） */
const TAB_SLOT: string = '20%';

@Component
export struct FloatingTabBar {
  /** 深浅色订阅：Theme.colorOf 内部读 AppStorage 不登记响应式依赖，必须声明本字段才能重绘 */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 当前高亮项（点击即时更新，与页面切换解耦） */
  @Prop activeIndex: number = 0;
  /** 沉浸浏览隐藏（首页下滑）：平移出屏 + 关闭命中测试 */
  @Prop hidden: boolean = false;
  /**
   * 跟手沉浸进度（0 显示 / 1 完全滑出），由 NavImmersive 驱动。
   * 订阅它而不是让 MainView 传布尔值：MainView 是整棵 Tab 树的宿主，
   * 一旦它持有这个状态，每滚动一帧就要重建五个页面。
   */
  @StorageProp('navProgress') navProgress: number = 0;
  /**
   * 导出工坊（全屏层）是否打开。见 hideProgress() 的注释：
   * 底栏是 MainView 的兄弟节点，工坊盖不住它，只能由它自己让位。
   */
  @StorageProp('exportOverlayOpen') overlayOpen: boolean = false;
  /** 距窗口底部距离（vp，含系统导航条安全区） */
  @Prop bottomMargin: number = 4;
  @Prop isDark: boolean = false;
  @Prop themeColor: string = 'green';
  /** 壁纸亮度（决定未选中图标的对比色） */
  @Prop wallpaperTone: number = -1;
  /** 字重模式（follow = 跟随系统） */
  @Prop fwMode: string = 'follow';
  /** 语言版本号：切换语言后重建（文案来自 I18n，不是响应式数据） */
  @StorageProp('langRev') langRev: number = 0;
  /** 沉浸开关订阅：拨动后底栏要在「系统材质 / 毛玻璃」之间即时切换 */
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  /** 主题色流光（外观设置）：触点的光晕用主题色还是系统白光 */
  @StorageProp('immersivePressGlow') pressGlowSwitch: boolean = true;
  /**
   * 鼠标悬停到第几项（-1 = 无）。
   * 只在电脑形态生效：触摸设备上 hover 会"粘住"（手指离开不回调），
   * 智慧屏没有指针，都不该出现悬停残留。
   */
  @State hoverIndex: number = -1;
  onSelect: (index: number) => void = () => {
  };

  /** 胶囊高度：条目高 + 上下内边距 */
  private barHeight(): number {
    return ResponsiveUtil.tabItemHeight() + 14;
  }

  private barRadius(): number {
    return this.barHeight() / 2;
  }

  /**
   * 最终的隐藏进度。
   * 智慧屏恒为 0：遥控器没有连续滚动手势，底栏一旦滑走，用户没有任何办法把它叫回来。
   *
   * ⚠ `exportOverlayOpen` 优先于 TV 判定：导出工坊（ExportStudio）是页面内的全屏层，
   *   而底栏是 MainView 的兄弟节点、层级恒在页面之上 —— 不在这里让位，工坊就永远被它压住一角，
   *   且工坊底部的「保存/分享」按钮正好落在它后面，点不到。
   *   这个键由工坊 onAppear/onDisappear 置位，不参与 NavImmersive 的进度模型
   *   （两者含义不同：一个是"用户滚走了"，一个是"有全屏层开着"）。
   */
  private hideProgress(): number {
    if (this.overlayOpen) {
      return 1;
    }
    if (DeviceForm.isTv()) {
      return 0;
    }
    if (this.hidden) {
      return 1;
    }
    return this.navProgress;
  }

  /**
   * 系统沉浸材质是否生效。
   * 走 `materialAvailable()`（常驻语义）：底栏是常驻玻璃元素，不跟随「全局沉浸光感」开关
   * —— 否则该开关默认关闭时用户永远看不到光感效果（与顶栏按钮同一处理方式）。
   */
  /** 主题色流光开关（外观设置）：开启时触点光晕用主题色，否则用系统白光 */
  private glowAccent(): string {
    return pressLightColor(this.pressGlowSwitch, Theme.colorOf(this.themeColor));
  }

  private materialOn(): boolean {
    if (this.immersiveEffect === undefined) {
      return false;
    }
    return isApi26OrAbove() && materialAvailable();
  }

  private iconOf(index: number): Resource {
    if (index === 1) {
      return $r('app.media.calendar');
    }
    if (index === 2) {
      return $r('app.media.data_icon');
    }
    if (index === 3) {
      return $r('app.media.list_square_bill');
    }
    if (index === 4) {
      return $r('app.media.person');
    }
    return $r('app.media.house');
  }

  /**
   * 五个 Tab 文案。这里显式读一次 langRev：@StorageProp 只有在 build 期间被读取
   * 才会登记依赖，否则切换语言后底栏文字不会跟着变。
   */
  private labels(): string[] {
    if (this.langRev < 0) {
      return [];
    }
    return I18n.tabLabels();
  }

  /** 未选中图标色（壁纸/深浅自适应，与旧底栏一致） */
  private idleColor(): string {
    return WallpaperTone.onWallpaper(this.wallpaperTone, this.isDark);
  }

  /** 未选中文字色 */
  private idleText(): string {
    return this.isDark ? '#FFFFFF' : '#000000';
  }

  /** 胶囊底色：材质生效时让位（材质在 backgroundColor 之下，压色会把它盖住） */
  private surfaceColor(): ResourceColor {
    if (this.materialOn()) {
      return Color.Transparent;
    }
    return this.isDark ? 'rgba(28,30,33,0.58)' : 'rgba(255,255,255,0.62)';
  }

  /** 高亮块底色（主题色低透明度） */
  private activeFill(): string {
    return Theme.rgba(Theme.colorOf(this.themeColor), this.isDark ? 0.30 : 0.16);
  }

  /** 主题色光斑：左上暖光 → 右下渐隐，让玻璃有"光"而不只是灰 */
  @Builder
  glowLayer() {
    Column()
      .width('100%')
      .height('100%')
      .borderRadius(this.barRadius())
      .linearGradient({
        angle: 120,
        colors: [
          [Theme.rgba(Theme.colorOf(this.themeColor), this.isDark ? 0.26 : 0.16), 0],
          [Theme.rgba(Theme.colorOf(this.themeColor), this.isDark ? 0.08 : 0.05), 0.42],
          [this.isDark ? 'rgba(0,0,0,0)' : 'rgba(255,255,255,0)', 1]
        ]
      })
      .hitTestBehavior(HitTestMode.None)
  }

  /**
   * 滑动高亮胶囊（2.5.3）：
   * 之前每个条目自己画一块背景色，点 tab 时是"这一块灭、那一块亮"的硬切；
   * 现在改成一整块独立的高亮，用 translate 平移到当前项 —— 胶囊在各 tab 之间滑过去。
   *
   * 位移算法：`translate` 的百分比**相对自身尺寸**，所以宽度取 20%（= 一格的宽），
   * 位移取 `activeIndex * 100%`（= activeIndex 格），正好落在第 index 格上，
   * 不用去测容器宽度，5 列/不同屏宽都成立。
   *
   * 与内容的层级：贴在内容之下（先声明），文字与图标始终压在上面；
   * 指示块本身不接手势，点击穿透（hitTest None）。
   */
  @Builder
  indicator() {
    Row() {
      Column()
        .width(TAB_SLOT)
        .height(ResponsiveUtil.tabItemHeight())
        .borderRadius(this.barRadius() - 4)
        .backgroundColor(this.activeFill())
        .translate({ x: `${this.activeIndex * 100}%` })
        // 挂在自己的属性链末：只跟随 translate/底色变化，不波及外壳的显隐动画。
        // 走统一的弹簧参数（2.5.5）：位移类动效由 EaseOut 换成弹簧后，
        // 起步快、落位有极轻微回弹，与系统 Tab 指示器同一套手感（纯缓动显得"机械"）。
        .animation(Anim.SLIDE)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 6, right: 6, top: 4, bottom: 4 })
    .alignItems(VerticalAlign.Center)
    .hitTestBehavior(HitTestMode.None)
    .accessibilityLevel('no')
  }

  /** 悬停底色（仅电脑形态；已有高亮的项不再叠色，避免"双重选中"的错觉） */
  private itemBg(index: number): ResourceColor {
    if (this.hoverIndex !== index || this.activeIndex === index) {
      return Color.Transparent;
    }
    return Theme.rgba(Theme.colorOf(this.themeColor), this.isDark ? 0.16 : 0.08);
  }

  @Builder
  item(index: number, label: string) {
    Column() {
      Image(this.iconOf(index))
        .width(ResponsiveUtil.tabIconSize())
        .height(ResponsiveUtil.tabIconSize())
        .fillColor(this.activeIndex === index ? Theme.colorOf(this.themeColor) : this.idleColor())
      Text(label)
        .fontSize(ResponsiveUtil.tabFontSize())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .fontWeight(this.fwMode === 'follow'
          ? (this.activeIndex === index ? FontWeight.Medium : FontWeight.Normal)
          : AppearanceStore.fontWeight(this.activeIndex === index ? FontWeight.Medium : FontWeight.Normal))
        .fontColor(this.activeIndex === index ? Theme.colorOf(this.themeColor) : this.idleText())
        .margin({ top: 3 })
    }
    .layoutWeight(1)
    .height(ResponsiveUtil.tabItemHeight())
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .borderRadius(14)
    .backgroundColor(this.itemBg(index))
    // 键盘 / 遥控器焦点框（智慧屏是唯一操作方式，必须看得见焦点在哪）：
    // 用系统 focusBox 而不是自己写 onFocus 状态 —— 焦点进出由 ArkUI 精确管理，
    // 手写 @State 在长按连续移动焦点时会漏掉一次 onBlur，焦点框就会"粘"在旧项上。
    .focusBox({
      margin: LengthMetrics.vp(-6),
      strokeWidth: LengthMetrics.vp(DeviceForm.isTv() ? 3 : 2),
      strokeColor: ColorMetrics.resourceColor(Theme.colorOf(this.themeColor))
    })
    .focusable(true)
    .focusOnTouch(false)
    // 智慧屏上默认焦点落在当前 Tab：遥控器一上手就有可操作对象，不用先摸索
    .defaultFocus(DeviceForm.isTv() && this.activeIndex === index)
    .accessibilityText(label)
    .onHover((isHover: boolean) => {
      if (!DeviceForm.hoverEnabled()) {
        return;
      }
      if (isHover) {
        this.hoverIndex = index;
      } else if (this.hoverIndex === index) {
        this.hoverIndex = -1;
      }
    })
    .onClick(() => {
      if (this.activeIndex !== index) {
        this.activeIndex = index;
        this.onSelect(index);
      }
    })
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // ① 沉浸材质承载层（材质不可用时自身不渲染）
      if (this.materialOn()) {
        // 底栏是「空间动效」最合适的载体：整块常驻、面积可控、天然是点击目标。
        // 走「底栏」区域档位（官方规范：底部悬浮推荐 THIN，比卡片略实一点压住正文）
        // + 系统接管的按压形变与触点光晕，不再自己用 animateTo 去模拟"按下去弹一下"。
        MaterialCardLayer({
          layerRadius: this.barRadius(),
          layerShadow: true,
          layerForce: true,
          layerArea: AREA_BAR,
          layerInteractive: true,
          layerLightColor: this.glowAccent()
        })
      }
      // ② 主题色光斑
      this.glowLayer()
      // ③ 滑动高亮胶囊（在内容之下，跟随 activeIndex 平移）
      this.indicator()
      // ④ 内容
      Row() {
        ForEach(TAB_INDEXES, (i: number) => {
          this.item(i, this.labels()[i])
          // key 必须带上语言版本号：`item(index, label)` 的 label 是**值参数**，
          // 不登记响应式依赖；而 ForEach 对已存在的 key 复用节点、不重跑生成器
          // ⇒ 只写 `${i}` 的话切换语言后五个 Tab 文字仍是旧语言，得重启才变。
        }, (i: number) => `${i}_${this.langRev}`)
      }
      .width('100%')
      .height('100%')
      .padding({ left: 6, right: 6, top: 4, bottom: 4 })
    }
    // 智慧屏：3 米开外看，底栏太窄会显得又小又难瞄 → 单独放宽到 1000，条目也更高（见 ResponsiveUtil）
    .width(DeviceForm.isTv() ? '72%' : (ResponsiveUtil.isLargeScreen() ? '86%' : 340))
    .constraintSize({ maxWidth: DeviceForm.isTv() ? 1000 : 720 })
    .height(this.barHeight())
    .borderRadius(this.barRadius())
    .backgroundColor(this.surfaceColor())
    // 毛玻璃兜底：无沉浸材质时让底栏下的内容透出模糊层次（有材质时让位，否则叠成灰雾）
    .backgroundBlurStyle(this.materialOn() ? BlurStyle.NONE : BlurStyle.COMPONENT_THICK)
    .border({ width: 0.5, color: this.isDark ? 'rgba(255,255,255,0.20)' : 'rgba(255,255,255,0.62)' })
    .shadow(this.materialOn() ? NO_SHADOW : {
      radius: 18,
      color: this.isDark ? 'rgba(0,0,0,0.45)' : 'rgba(0,0,0,0.14)',
      offsetY: 6
    })
    // 隐藏：按进度平移出屏。跟手阶段零延迟，松手后的补间由 NavImmersive 逐帧推进，
    // 所以这里**不能**再挂 .animation()——那会把手指的每一次写入插值成慢半拍，手感发粘。
    .translate({ y: (this.barHeight() + 48) * this.hideProgress() })
    .opacity(1 - this.hideProgress())
    .hitTestBehavior(this.hideProgress() > 0.5 ? HitTestMode.None : HitTestMode.Default)
    .margin({ bottom: this.bottomMargin })
  }
}
