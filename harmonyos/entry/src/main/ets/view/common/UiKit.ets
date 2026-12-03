/**
 * 通用小组件：卡片标题、标签、空状态、加载中、统计格
 *
 * SectionHeader / SettingRow / BarTitle 的标题接入全局字体设置
 * （移植自参考项目 miha_hm `pages/FontManagePage.ets` 的字体应用逻辑）：
 *   fontWeightMode/fontWeightValue/fontFamilyZh/fontFamilyEn 变化即时刷新。
 */
import { Theme } from '../../common/ThemeUtil';
import { AppearanceStore } from '../../common/AppearanceStore';
import { Immersive } from './Immersive';
import { GlassMaterial } from '../../common/GlassMaterial';
import { ChevronRight } from './ChevronRight';
import { MaterialButton } from './MaterialButton';
import { MaterialCardLayer } from './MaterialCarrier';
import { materialAvailable } from '../../common/SystemMaterial';
import { WallpaperTone } from '../../common/WallpaperTone';
import { BackButton } from './BackButton';
import { T } from '../../common/I18n';
import { Interact } from './Interact';
import { SensitiveText } from '../../common/PrivacyShield';

/** 区块标题：左侧竖条 + 标题 + 右侧操作 */
@Component
export struct SectionHeader {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('subtitleColor') subtitleColor: string = '';
  // ── 字体管理联动（字体管理页设置后全局生效；这几个键用于登记依赖）──
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @StorageProp('fontFamilyZh') ffZh: string = '';
  @StorageProp('fontFamilyEn') ffEn: string = '';
  @Prop title: string = '';
  @Prop action: string = '';
  onAction: () => void = () => {
  };
  /** 灰字广播依赖登记：广播时本组件重算 grayTertiary 文本色 */
  @StorageProp('grayTick') grayTick: number = 0;

  /** 标题字体族：读 this.ffZh/this.ffEn 登记依赖（字体族切换即时刷新）；空串=跟随系统 */
  private titleFontFamily(): string {
    return AppearanceStore.hasCjk(this.title) ? this.ffZh : this.ffEn;
  }

  build() {
    Row() {
      Row() {
        // 圆角竖条（Divider 不支持圆角，直角在玻璃卡片上很生硬）
        Column()
          .width(3)
          .height(14)
          .borderRadius(2)
          .backgroundColor(Theme.colorOf(this.themeColor))
          .margin({ right: 8 })
        Text(this.title)
          .fontSize(16)
          // 表达式必须读 this.fwMode 才登记依赖（静态函数内读 AppStorage 不登记）
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontFamily(this.titleFontFamily())
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      // ⚠ 让位必须压在「左侧整组」上，不能只压在标题上：
      // 内层 Row 本身没有 layoutWeight 时，它会以父级最大约束宽撑满整行，
      // 于是 Blank() 被压成 0、右侧操作被顶出父容器边界直接裁掉
      // —— 这就是「首页 全部 / 查看更多 显示不全（只剩半截甚至整块不见）」的成因。
      // 原来这里的 Blank() 一并去掉：左侧已吃掉剩余宽度，再留一个同样吃剩余空间的
      // Blank 就是两个弹性兄弟抢同一段空间（SettingRow 里那对是历史写法，别照抄到这里）。
      .layoutWeight(1)
      .margin({ right: 8 })

      if (this.action.length > 0) {
        Row() {
          Text(this.action)
            .fontSize(12)
            .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            // 操作文字自己也要能截断：德语/俄语/繁体下「查看更多」会明显变长
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          ChevronRight({ iconSize: 10 }).margin({ left: 2 })
        }
        // 右侧操作区上限 46%：再长的操作文案也压不垮标题，且自身截断而不溢出屏幕
        .constraintSize({ maxWidth: '46%' })
        .onClick(() => {
          this.onAction();
        })
      }
    }
    .width('100%')
    .padding({ bottom: 10 })
    // 灰字广播依赖登记（恒真，不改变视觉）
    .opacity(this.grayTick >= 0 ? 1 : 1)
  }
}

/** 彩色小标签 */
@Component
export struct TagChip {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @Prop text: string = '';
  color: ResourceColor = $r('app.color.brand');
  bg: ResourceColor = $r('app.color.brand_light');

  build() {
    Text(this.text)
      .fontSize(10)
      .fontColor(this.color)
      .backgroundColor(this.bg)
      .borderRadius(4)
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
  }
}

/**
 * 空状态。
 *
 * 视觉（2.10.15 改版）：图标不再是一个漂在页面上的大 emoji，而是落进一枚
 * **玻璃圆盘**里 —— 圆底 + 1vp 描边 + 主题色淡染，跟全站卡片/胶囊同一套材质语言。
 *
 * 两条硬约束：
 *   ① 圆盘底色**不能用主题色实底**：空状态本来就是「什么都没有」，
 *      实色块会把注意力抢到"这里有个东西"上，反而更空。只给 0.10~0.14 的淡染。
 *   ② **图示缺省也要给**（`list_bullet`）：各页空状态必须长得一样 —— 只给文案时
 *      每页的留白与行距都不同，看起来像没做完。想区分语义就传 `ico`。
 */
@Component
export struct EmptyTip {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 沉浸光感开关：只用于决定圆盘用「材质底」还是「淡染底」 */
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  /** 圆盘里的图示（SVG 资源）。缺省给通用列表图标，语义更强时由调用点覆盖 */
  @Prop ico: Resource = $r('app.media.list_bullet');
  @Prop text: string = T('暂无数据');
  /** 灰字广播依赖登记：广播时本组件重算 grayTertiary 文本色 */
  @StorageProp('grayTick') grayTick: number = 0;

  /** 圆盘底色：材质可用走玻璃面，否则给一层很淡的主题色 */
  private badgeBg(): ResourceColor {
    if (materialAvailable() && this.immersiveEffect) {
      return GlassMaterial.surface(this.isDarkMode);
    }
    return Theme.rgba(Theme.colorOf(this.themeColor), this.isDarkMode ? 0.16 : 0.09);
  }

  build() {
    Column() {
      Stack() {
        // 图示不随灰字设置变色：它是图示不是正文
        Image(this.ico)
          .width(22)
          .height(22)
          .fillColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
      }
      .width(56)
      .height(56)
      .borderRadius(28)
      .backgroundColor(this.badgeBg())
      .border({ width: GlassMaterial.borderWidth(), color: GlassMaterial.borderColor() })
      .margin({ bottom: 12 })
      Text(this.text)
        .fontSize(13)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .textAlign(TextAlign.Center)
        // 文案在两行以内居中，长文案不贴边
        .constraintSize({ maxWidth: '86%' })
    }
    .width('100%')
    .padding({ top: 36, bottom: 36 })
    .justifyContent(FlexAlign.Center)
    // 灰字广播依赖登记（恒真，不改变视觉）
    .opacity(this.grayTick >= 0 ? 1 : 1)
  }
}

/** 加载中 */
@Component
export struct LoadingTip {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('subtitleColor') subtitleColor: string = '';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  @Prop icon: string = '';
  @Prop text: string = T('正在同步教务数据…');
  /** 灰字广播依赖登记：广播时本组件重算 grayTertiary 文本色 */
  @StorageProp('grayTick') grayTick: number = 0;

  /** 圆盘底色：与 EmptyTip 共用同一套（材质可用走玻璃面，否则一层很淡的主题色） */
  private badgeBg(): ResourceColor {
    if (materialAvailable() && this.immersiveEffect) {
      return GlassMaterial.surface(this.isDarkMode);
    }
    return Theme.rgba(Theme.colorOf(this.themeColor), this.isDarkMode ? 0.16 : 0.09);
  }

  build() {
    Column() {
      // 加载态与空状态共用同一枚「玻璃圆盘」，只把图示换成转圈 ——
      // 两者在页面上的位置/留白才能严格对齐，切换时不跳动
      Stack() {
        LoadingProgress()
          .width(28)
          .height(28)
          .color(Theme.colorOf(this.themeColor))
      }
      .width(56)
      .height(56)
      .borderRadius(28)
      .backgroundColor(this.badgeBg())
      .border({ width: GlassMaterial.borderWidth(), color: GlassMaterial.borderColor() })
      .margin({ bottom: 12 })
      Text(this.text)
        .fontSize(12)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .textAlign(TextAlign.Center)
        .constraintSize({ maxWidth: '86%' })
    }
    .width('100%')
    .padding({ top: 36, bottom: 36 })
    .justifyContent(FlexAlign.Center)
    // 灰字广播依赖登记（恒真，不改变视觉）
    .opacity(this.grayTick >= 0 ? 1 : 1)
  }
}

/** 统计格：数值 + 说明 */
@Component
export struct StatCell {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @Prop value: string = '';
  @Prop label: string = '';
  color: ResourceColor = $r('app.color.text_primary');
  /** 可选点击回调：传入时整个统计卡可点（用于展开具体课程清单） */
  onTap?: () => void = undefined;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /** 灰字广播依赖登记：广播时本组件重算 grayTertiary 文本色 */
  @StorageProp('grayTick') grayTick: number = 0;
  /** 「隐藏敏感数字」开关版本号：统计格统一在这里打码，调用方不必各写一遍 */
  @StorageProp('privacyRev') privacyRev: number = 0;

  build() {
    Column() {
      Text(SensitiveText.masked(this.value, this.privacyRev))
        .fontSize(20)
        // 表达式必须读 this.fwMode 才登记依赖（静态函数内读 AppStorage 不登记）
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
        .fontColor(this.color)
        // 打码时把方块糊成一条马赛克色带（blur 只改绘制，不改布局 ⇒ 格子宽度不变）
        .blur(SensitiveText.blurOf(this.privacyRev))
        // 统计格只分到 1/n 宽：`100.00`、`¥1234.50` 折行会把同一排的格子撑成高低不齐
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.label)
        .fontSize(11)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .margin({ top: 4 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
    // 灰字广播依赖登记（恒真，不改变视觉）
    .opacity(this.grayTick >= 0 ? 1 : 1)
    .onClick(() => {
      if (this.onTap !== undefined) {
        this.onTap();
      }
    })
  }
}

/** 设置项 */
@Component
export struct SettingRow {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @Prop icon: string = '';
  @Prop title: string = '';
  @Prop value: string = '';
  @Prop showArrow: boolean = true;
  @Prop titleColor: Resource = $r('app.color.text_primary');
  @Prop valueColor: ResourceColor = $r('app.color.text_tertiary');
  // ── 字体管理联动（登记依赖，字体管理页改动后本行实时刷新）──
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @StorageProp('fontFamilyZh') ffZh: string = '';
  @StorageProp('fontFamilyEn') ffEn: string = '';
  /** 灰字广播依赖登记：广播时本组件重算 grayTertiary 文本色 */
  @StorageProp('grayTick') grayTick: number = 0;
  /**
   * 主题色依赖登记：焦点框要跟着换色。
   * ⚠ 原来写 `.focusBox(Interact.ring(Theme.colorOf(AppStorage.get<string>('themeColor') ?? 'green')))`
   *   —— build 链里裸读 AppStorage **不登记依赖**，切主题色后焦点框仍停在旧色。
   */
  @StorageProp('themeColor') tcName: string = 'green';
  onTap: () => void = () => {
  };

  /** 标题字体族：读 this.ffZh/this.ffEn 登记依赖（字体族切换即时刷新）；空串=跟随系统 */
  private titleFontFamily(): string {
    return AppearanceStore.hasCjk(this.title) ? this.ffZh : this.ffEn;
  }

  build() {
    Row() {
      if (this.icon.length > 0) {
        Text(this.icon)
          .fontSize(16)
          .width(28)
      }
      Text(this.title)
        .fontSize(15)
        // 表达式必须读 this.fwMode 才登记依赖（静态函数内读 AppStorage 不登记）
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Normal : AppearanceStore.fontWeight(FontWeight.Normal))
        .fontFamily(this.titleFontFamily())
        .fontColor(this.titleColor)
        // 标题吃掉剩余宽度、最多两行：不设 layoutWeight 时 Row 会把「标题 + 取值 + 箭头」
        // 三者的理想宽度相加，德语/俄语的设置项标题会把取值整段挤出屏幕。
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Blank()
      Text(this.value)
        .fontSize(13)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, this.valueColor)).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        // 取值放右侧，最多占 56%：版本号 / 语言名 / 存储占用都不会撑破整行
        .constraintSize({ maxWidth: '56%' })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.End)
      if (this.showArrow) {
        ChevronRight({ iconSize: 12 }).margin({ left: 6 })
      }
    }
    .width('100%')
    // 用 minHeight 而不是固定 height：系统/自定义大字号下标题会折行，
    // 固定 52 会把第二行和箭头一起裁掉（设置里能调到 16~30fp，必然触发）
    .constraintSize({ minHeight: 52 })
    .padding({ top: 6, bottom: 6 })
    // 灰字广播依赖登记（恒真，不改变视觉）
    .opacity(this.grayTick >= 0 ? 1 : 1)
    .onClick(() => {
      this.onTap();
    })
    // 智慧屏/键盘：整行可获焦并画出焦点框。
    // 「我的」页 42 个条目（考试、成绩、图书馆、设置…）全部走这个组件，
    // 不在这里加，遥控器就永远只能停在首页 —— 这是 TV 端可达性的总闸。
    // focusOnTouch(false)：触摸设备上点一下不该留下焦点框。
    .focusable(true)
    .focusOnTouch(false)
    // 表达式必须读 this.tcName 才登记依赖：切主题色时焦点框跟着换（裸读 AppStorage 不登记）
    .focusBox(Interact.ring(Theme.colorOf(this.tcName)))
  }
}

/**
 * 开关行（设置页里带 Toggle 的条目）。
 *
 * 为什么必须抽成组件：之前在「我的」页是 4 段手写 `Row + Blank + Toggle`，三个毛病一起犯：
 *   1. 整行只有开关本身能点，点标题没反应（设置页最常见的误操作）；
 *   2. `height(52)` 是死高度，本应用支持 16~30fp 自定义字号，标题一放大就被裁掉半行；
 *   3. 标题没有 `layoutWeight`，Row 子组件 flexShrink 默认 0 ⇒ 德语/西语长标题
 *      直接把开关顶出卡片右边界（与首页「查看更多」同一个病）。
 *
 * 交互口径：**整行即开关**。Toggle 挂 `hitTestBehavior(None)` 让点击穿透到行，
 * 这样只有 onClick 一条调用链——不这么做的话「行点击改状态 → 状态回流改 isOn →
 * Toggle 的 onChange 再回调一次」，同一次点击会触发两遍（头像块会抖两下）。
 */
@Component
export struct SettingSwitchRow {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @Prop title: string = '';
  /** 副标题（说明文案）：空串时不占位 */
  @Prop subtitle: string = '';
  @Prop isOn: boolean = false;
  @StorageProp('themeColor') themeColor: string = 'green';
  onChange: (v: boolean) => void = () => {
  };

  build() {
    Row() {
      Column() {
        Text(this.title)
          .fontSize(15)
          .fontColor($r('app.color.text_primary'))
          // 让位压在「标题+副标题」整组上，不压标题本身（外层没确定宽度时 maxLines 形同虚设）
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.Start)
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(11)
            // 副标题解释"这个开关在干什么"，是要读的信息：tertiary(3.12) 在 11fp 下等于没写
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ top: 2 })
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .textAlign(TextAlign.Start)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ right: 10 })

      Toggle({ type: ToggleType.Switch, isOn: this.isOn })
        .selectedColor(Theme.colorOf(this.themeColor))
        // 点击穿透：整行统一接手势，避免行点击与开关自切换各回调一次
        .hitTestBehavior(HitTestMode.None)
    }
    .width('100%')
    // minHeight 而非 height：大字号下标题折行不该被硬切
    .constraintSize({ minHeight: this.subtitle.length > 0 ? 56 : 52 })
    .padding({ top: 6, bottom: 6 })
    .onClick(() => {
      this.onChange(!this.isOn);
    })
    // 智慧屏/键盘可达：与 SettingRow 同一套焦点口径
    .focusable(true)
    .focusOnTouch(false)
    .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
  }
}

/** 选择行（点击弹选择器）。value 用 @Prop 单向同步：父组件 @State 变化后文本实时刷新
 *  （与 SettingRow 同款响应式机制；不能用 @Builder 值传递，否则状态更新后显示不刷新）
 *  value 过长（多选结果）时 Marquee 滚动显示，避免溢出屏幕 */
@Component
export struct PickRow {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @Prop label: string = '';
  @Prop value: string = '';
  @Prop placeholder: string = '';
  /** 卡片沾色底色（广播键）：沾色开关变化时由 AppearanceStore.broadcastDerived() 重写 */
  @StorageProp('cardTintBg') tintBg: string = '';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 全局沉浸光感开关：开 + 材质可用时用 Toggle 承载层画材质，否则回落原玻璃底 */
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  /** 灰字广播依赖登记：广播时本组件重算 graySecondary/grayTertiary 文本色 */
  @StorageProp('grayTick') grayTick: number = 0;
  onTap: () => void = () => {
  };

  /** 材质是否生效（与 KxjsPage.matOn 同判定链：全局开关 + API + 材质构造结果） */
  private matOn(): boolean {
    return this.immersiveEffect && materialAvailable();
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.matOn()) {
        // 材质承载层：只画材质不参与交互（材质生效时内容行透明让材质透出）
        MaterialCardLayer({ layerRadius: 10, layerShadow: false })
      }
      Row() {
        Text(this.label)
          .fontSize(13)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          // 标签固定 86：德/俄等语言标签远长于中文，不截断就会压到右侧取值上（定宽容器里只写 maxLines 会被硬切）
          .width(86)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Blank()
        Text(this.value.length > 0 ? this.value : this.placeholder)
          .fontSize(13)
          .fontColor(this.value.length > 0 ? $r('app.color.text_primary') : $r('app.color.text_tertiary'))
          .layoutWeight(1)
          .maxLines(1)
          .textAlign(TextAlign.End)
          .textOverflow({ overflow: TextOverflow.MARQUEE })
        ChevronRight({ iconSize: 12 }).margin({ left: 6 })
      }
      .width('100%')
      // 同 SettingRow：大字号下标签/取值都会折行，固定高度必裁
      .constraintSize({ minHeight: 46 })
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      // 材质生效时透明（不透明底会盖住材质）；关闭时回落玻璃底（沾色广播键优先）。
      .backgroundColor(this.matOn() ? Color.Transparent
        : (this.tintBg.length > 0
          ? this.tintBg
          : GlassMaterial.cardBg($r('app.color.bg_chip'), this.isDarkMode)))
      // 磨砂仅回落态保留（避免叠在材质上发灰）；亮边/阴影同理，材质生效时去掉
      .backgroundBlurStyle(this.matOn() ? BlurStyle.NONE : GlassMaterial.cardBlur())
      .border({ width: this.matOn() ? 0 : GlassMaterial.cardBorderWidth(), color: GlassMaterial.borderColor() })
      .shadow(GlassMaterial.shadowEx(GlassMaterial.cardShadowStyle()))
      .clip(true)
      // 圆角 10：与材质层(10) 一致——23 会在关闭光感后与材质态圆角不一致（开关跳变），
      // 且教室查询页座位数/场地名称行同为 10，整页统一
      .borderRadius(10)
      .onClick(() => {
        this.onTap();
      })
    }
    .width('100%')
    // 行间距必须挂在 Stack 根上：Stack 子组件重叠布局，挂在内部 Row 上的
    // margin({bottom}) 不参与排列也不撑高 Stack → 行与行挤在一起（教室查询实测）
    .margin({ bottom: 12 })
    // 灰字广播依赖登记（恒真，不改变视觉）
    .opacity(this.grayTick >= 0 ? 1 : 1)
  }
}

/** 二级页面统一头部（简约白底 + 返回）；可选右侧按钮（actionText + onAction） */
@Component
/**
 * 统一顶栏标题：大标题固定同一高度（所有页面顶端对齐），副标题独立一行位于其下。
 */
@Component
export struct BarTitle {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @Prop title: string = '';
  @Prop subtitle: string = '';
  /** 长标题是否跑马灯滚动（默认省略号） */
  @Prop marquee: boolean = false;
  /** 副标题右侧是否显示下拉图标（学期选择入口） */
  @Prop showChevron: boolean = false;
  /** 副标题（学年学期）点击回调（如打开学期选择） */
  onSubtitleTap: () => void = () => {
  };
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('subtitleColor') subtitleColor: string = '';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 壁纸亮度（顶栏文字自适应用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  // ── 字体管理联动（字体管理页设置后，各页顶栏标题实时刷新）──
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @StorageProp('fontFamilyZh') ffZh: string = '';
  @StorageProp('fontFamilyEn') ffEn: string = '';

  /** 顶栏文字颜色：始终按壁纸明暗自适应（两档顶栏样式均生效） */
  private titleColor(): ResourceColor {
    return WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode);
  }

  /** 标题字体族：读 this.ffZh/this.ffEn 登记依赖（字体族切换即时刷新）；空串=跟随系统 */
  private titleFontFamily(): string {
    return AppearanceStore.hasCjk(this.title) ? this.ffZh : this.ffEn;
  }

  build() {
    Column() {
      Text(this.title)
        .fontSize(20)
        // 表达式必须读 this.fwMode 才登记依赖（静态函数内读 AppStorage 不登记）
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
        .fontFamily(this.titleFontFamily())
        .fontColor(this.titleColor())
        .height(28)
        .lineHeight(28)
        .maxLines(1)
        .textOverflow({ overflow: this.marquee ? TextOverflow.MARQUEE : TextOverflow.Ellipsis })
      if (this.subtitle.length > 0) {
        Row() {
          Text(this.subtitle)
            .fontSize(11)
            .height(15)
            .lineHeight(15)
            // 副标题高度写死 15（与顶栏基线对齐），文字一旦能折行就会被硬切
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontColor(this.subtitleColor.length > 0 ? this.subtitleColor :
              WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
          if (this.showChevron) {
            Image($r('app.media.list_bullet'))
              .width(14)
              .height(14)
              .fillColor(this.subtitleColor.length > 0 ? this.subtitleColor :
                WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
              .margin({ left: 3 })
          }
        }
        .height(15)
        .alignItems(VerticalAlign.Center)
        .margin({ top: 2 })
        .onClick(() => {
          this.onSubtitleTap();
        })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .justifyContent(FlexAlign.Start)
  }
}

@Component
export struct PageHeader {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /** 壁纸亮度（文字自适应用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('subtitleColor') subtitleColor: string = '';
  /**
   * 沉浸浏览进度（0~1，与悬浮底栏共用同一个值，见 common/NavImmersive.ets）。
   *
   * **订阅必须留在本组件内**：顶栏若让页面根节点订阅，每帧（约 66 步）都要重跑整页
   * build()，3400 行的首页和 3270 行的课表页会直接卡到个位数帧率。本组件是叶子节点，
   * 每帧只更新 2 个属性，代价与已上线的 FloatingTabBar / NavHotZone 同级。
   */
  @StorageProp('navProgress') navP: number = 0;
  /** 顶栏是否跟随滚动隐藏（全局开关，2.10.15 起默认开；关闭时不读 navP → 不登记依赖、不重建，见 ImmersiveShift） */
  @StorageProp('topBarHide') topHide: boolean = true;
  /** 顶栏实测高度（vp），位移量按它算 —— 绝不能用 `topInsetPx + 60` 硬算，见下 */
  @State headerH: number = 0;
  @Prop title: string = '';
  @Prop subtitle: string = '';
  /** 是否显示返回按钮（tab 内嵌页面传 false 隐藏） */
  @Prop showBack: boolean = true;
  /** 右侧按钮文字（空 = 不显示按钮） */
  @Prop actionText: string = '';
  /** 按钮色调：'red'=警示红（默认，用于清空等）/ 'theme'=主题色（用于刷新等中性操作） */
  @Prop actionTone: string = 'red';
  /** 右侧是否显示收集开关（Toggle；与 actionText 可并存） */
  @Prop showActionToggle: boolean = false;
  /** 收集开关状态 */
  @Prop actionToggleOn: boolean = false;
  /** 开关标签文字（空 = 沿用默认「收集中 / 已暂停」，可用于「深色 / 浅色」等通用开关） */
  @Prop actionToggleLabel: string = '';
  onBack: () => void = () => {
  };
  onAction: () => void = () => {
  };
  onActionToggle: (on: boolean) => void = () => {
  };

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 中：全透明模糊层（已取消：见用户要求）
      // 顶：主题色渐变（最上层视觉）
      Column()
        .width('100%')
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .linearGradient({
          angle: 180,
          colors: Theme.barGradient(this.themeColor, this.barStyle)
        })
        .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
      // 点光源：以顶栏中点为圆心的极淡白晕，把「一块色纸」变成「受光的曲面」。
      // 纯绘制层，既不吃手势也不进无障碍树 —— 否则顶栏整条会变成点击热区。
      Column()
        .width('100%')
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .radialGradient({
          center: Theme.BAR_LIGHT_CENTER,
          radius: (this.getUIContext().px2vp(this.topInsetPx) + 60) * 1.15,
          colors: Theme.barLightColors(this.themeColor, this.isDarkMode, this.barStyle)
        })
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no')
      Row() {
        // 官方风格圆形返回按钮（tab 内嵌模式隐藏）
        if (this.showBack) {
          BackButton({
            onBack: () => {
              this.onBack();
            }
          })
        }

        // ⚠ 标题组必须包在带 layoutWeight 的壳里：直接放 BarTitle 时它是内容宽度，
        // Row 子组件 flexShrink 默认 0 ⇒ 长标题不会让位，Blank() 被压成 0，
        // 右侧「全部已读 / 刷新 / 清空」按钮被顶出顶栏右边界直接裁掉。
        // 套一层 layoutWeight(1) 的 Row 后，标题拿到「父宽 - 返回按钮 - 操作按钮」的确定宽度，
        // Text 的 maxLines(1)+Ellipsis 才真正生效（在拿到确定宽度前它是按父级最大约束撑开的）。
        Row() {
          BarTitle({ title: this.title, subtitle: this.subtitle })
        }
        .layoutWeight(1)
        .margin({ left: 6 })

      // 右侧操作区：文字按钮（红底白字）与收集开关可并存（如日志页：清空 + 开关）
      // 整体高 34 与左侧返回按钮一致 → 中心中线对齐
      if (this.showActionToggle) {
        Row() {
          Text(this.actionToggleLabel.length > 0 ? this.actionToggleLabel : (this.actionToggleOn ? T('收集中') : T('已暂停')))
            .fontSize(11)
            .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .margin({ right: 8 })
            // 自定义长标签不能把开关挤出顶栏
            .constraintSize({ maxWidth: 84 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Toggle({ type: ToggleType.Switch, isOn: this.actionToggleOn })
            .selectedColor(Theme.colorOf(this.themeColor))
            .onChange((on: boolean) => {
              this.onActionToggle(on);
            })
        }
        .height(34)
        .alignItems(VerticalAlign.Center)
      }
      if (this.actionText.length > 0) {
        // 顶栏操作按钮：沉浸光感**常驻**（btnPersistent=true，不随全局开关/按压消失），
        // 且保留原色语义：theme=主题色 / red=警示红（经 btnTint 叠层与材质共存，见 MaterialButton 注释）
        MaterialButton({
          btnRadius: 17,
          btnPersistent: true,
          btnTint: this.actionTone === 'theme' ? Theme.colorOf(this.themeColor) :
            (this.actionTone === 'red' ? '#DB5252' : ''),
          btnTintRatio: this.actionTone === 'glass' ? 0 : 0.85,
          btnMargin: { left: 10 },
          btnOnClick: (): void => {
            this.onAction();
          }
        }) {
          Text(this.actionText)
            .fontSize(13)
            // 表达式必须读 this.fwMode 才登记依赖（静态函数内读 AppStorage 不登记）
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            // 实底语义（主题色/警示红）用白字；玻璃底用顶栏自适应字色，保证可读
            .fontColor(this.actionTone === 'glass' ? WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode) : Theme.onBrand())
            .height(34)
            .padding({ left: 14, right: 14 })
            .textAlign(TextAlign.Center)
            // 操作文字自身的上限：多语言/无障碍大字号下「全部标为已读」这类文案
            // 不能无限膨胀去挤压标题，超出就省略号（此前没有 maxLines，会直接折行被 height(34) 硬切）
            .constraintSize({ maxWidth: 112 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
    }
      .width('100%')
      .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
      .alignItems(VerticalAlign.Top)
      .padding({ left: 10, right: 16, bottom: 12, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
    }
    .width('100%')
    .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
    // ── 沉浸浏览：下滑整条顶栏移出屏幕，上滑按 1.8 倍回显（见 NavImmersive）──
    //
    // 位移量取 **实测高度** 而不是 `px2vp(topInsetPx) + 60`：全工程这个表达式有 76 处，
    // 且并不统一（本页 +60、NoticePage +68、ScoreView 横屏 +86、KxjsPage 横屏 +104、
    // legacy 主题还要 +14）。按 +60 硬算会在 legacy 主题下于屏幕顶端残留 14vp，
    // 而 Theme.barGradient 的 legacy 分支返回的是 rgba(主题色,0.62) **实色**（不是渐变到透明），
    // 残留下来就是一条刺眼的实色横条。实测一次就永远对，也免去追 76 处字面量。
    //
    // 刻意只做位移、不做淡出：官方 DynamicHide 的语义就是纯位移（hideRatio），
    // 顶栏是被"推出视野"而非"融化掉"。少一个每帧属性也就少一次重绘。
    // 另注：这里**不能**挂 .animation() —— 跟手属性一旦挂动画，每帧插值会和手指抢方向盘。
    .onAreaChange((_o: Area, n: Area) => {
      const h: number = n.height as number;
      if (h > 0 && Math.abs(h - this.headerH) > 0.5) {
        this.headerH = h;
      }
    })
    .translate({ y: this.topHide ? -this.navP * this.headerH : 0 })
  }
}
