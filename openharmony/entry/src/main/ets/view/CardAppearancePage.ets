/**
 * 桌面卡片外观编辑（CardAppearancePage）
 *
 * 解决什么问题：
 *   此前卡片只有一套「跟随 CardKit 深浅色」的固定外观，用户既不能改底色，
 *   也分不清桌面上那张卡到底是"透明卡"还是"不透明卡"（两者的差异完全由
 *   系统有没有下发反色决定，用户视角完全是随机）。
 *
 * 现在：
 *   · 透明 / 不透明是 form_config 里两个**不同的卡片**（`*_solid_*`），
 *     添加时就能明确选，外观配置各存各的，互不影响；
 *   · 本页负责单张卡的外观：底色（预设 + 自定义色值）、透明度、文字色，
 *     右侧（窄屏为上方）是一个**随选随变**的预览块。
 *
 * ⚠ 预览必须与真实卡片用同一套取色函数（`CardKit.cardBg` / `primaryOn` / `textOnBg`），
 *   否则预览上好看的配色，落到桌面会偏一档 —— 这种"预览骗人"比没有预览更糟。
 *
 * ⚠ 预览是**独立实现**而不是复用卡片 .ets：ArkTS 卡片不支持跨文件引用自定义 @Component
 *   （卡片页只能各页面自包含），应用内无法 import 桌面上那个组件。
 *   所以预览只模拟"外观"，数据用固定示例，不做业务渲染。
 */
import { common } from '@kit.AbilityKit';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { T } from '../common/I18n';
import { Theme } from '../common/ThemeUtil';
import { NavImmersive } from '../common/NavImmersive';
import { CardKit, normHex, withAlpha } from '../widgets/CardKit';
import { FormStore, FormRecord } from '../form/FormStore';
import { FormAppearance, NO_APPEARANCE } from '../form/FormModel';
import { FormRefresh } from '../form/FormRefresh';
import { PageHeader } from './common/UiKit';
import { WallpaperFill } from './common/WallpaperFill';

/** 预设底色（前两个是浅色系、中间四个深色系、后面是彩色浅底，覆盖常见壁纸） */
const PRESETS: string[] = [
  '#FFFFFF', '#F3F5F9', '#EAF1FA', '#E3F5EC',
  '#101820', '#1E3A5F', '#0F3D3E', '#3A2E4F',
  '#FCE8EC', '#FAF1D8', '#E9ECF3', '#2B2510'
];

/** 预览块边长（vp）：与 2*2 真实卡片的视觉比例一致 */
const PREVIEW: number = 172;

@Component
export struct CardAppearancePage {
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('langRev') langRev: number = 0;

  /** 目标卡片（空 = 没能确定，页面会给出明确提示而不是静默） */
  @State formId: string = '';
  @State formName: string = '';
  /**
   * 用户选的底色（6 位 `#RRGGBB`；空串 = 用默认卡底）。
   * ⚠ 这里**只存 RGB**，alpha 单独用 `alpha` 表示：
   *   合成到一个 8 位串里的话，拖滑杆时每帧都要重新切字符串，
   *   而且"上次的 alpha"和"当前色"会互相覆盖（拖动中把色值截断成 5 位，色就变了）。
   */
  @State bg: string = '';
  /** 底色不透明度 0~100（100 = 完全不透明；默认 100，因为"选了底色却看不见"最让人困惑） */
  @State alpha: number = 100;
  /** 文字色档：'auto' 按底色自动推导 / 'dark' 深色字 / 'light' 浅色字 */
  @State fgMode: string = 'auto';
  /** 自定义色值输入框内容（与 bg 分开：输入中途是非法值时不能污染 bg） */
  @State hexInput: string = '';
  /** 输入框校验失败提示（'' = 无错误） */
  @State hexError: string = '';
  /** 保存中（防连点） */
  @State saving: boolean = false;

  aboutToAppear(): void {
    this.loadTarget();
  }

  /**
   * 确定要编辑哪张卡。
   *
   * 优先用入口写进 AppState 的目标；没有（比如从历史栈恢复）就退到"最近添加的那张"——
   * 与其弹一句"未指定卡片"，不如让用户至少能改到某一张卡。
   */
  private loadTarget(): void {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    let id: string = AppState.formEditId;
    let name: string = AppState.formEditName;
    if (id.length === 0) {
      const list: FormRecord[] = FormStore.list(ctx);
      if (list.length > 0) {
        // 最近添加的那张（addedAt 最大）
        let latest: FormRecord = list[0];
        for (let i: number = 1; i < list.length; i++) {
          if ((list[i].addedAt ?? 0) > (latest.addedAt ?? 0)) {
            latest = list[i];
          }
        }
        id = latest.id;
        name = latest.name;
      }
    }
    this.formId = id;
    this.formName = name;
    if (id.length === 0) {
      return;
    }
    const ap: FormAppearance = FormStore.appearanceOf(ctx, id);
    // 把存量外观拆回「RGB + alpha + 字色档」三个独立状态，UI 才能正确回显
    this.bg = CardAppearancePage.rgbOf(ap.bg);
    this.alpha = CardAppearancePage.alphaOf(ap.bg);
    this.hexInput = this.bg;
    // 字色档还原：直接比对我们写入的两个常量即可。
    // 不要用「亮度反推」—— 一旦以后允许任意前景色，反推会把"用户自定义的中灰"
    // 误判成深/浅其中一档，回显出来的选中态就是错的。
    const fg: string = normHex(ap.fg);
    if (fg === '#101820') {
      this.fgMode = 'dark';
    } else if (fg === '#F5F8FC') {
      this.fgMode = 'light';
    } else {
      this.fgMode = 'auto';
    }
  }

  /** `#RRGGBB` / `#AARRGGBB` → 6 位 RGB（无法解析返回空串） */
  private static rgbOf(v: string): string {
    const n: string = normHex(v);
    if (n.length === 0) {
      return '';
    }
    if (n.length === 9) {
      return `#${n.substring(3)}`;
    }
    return n;
  }

  /** 8 位色串里的 alpha → 0~100；6 位或空视为 100 */
  private static alphaOf(v: string): number {
    const n: string = normHex(v);
    if (n.length !== 9) {
      return 100;
    }
    const a: number = Number.parseInt(n.substring(1, 3), 16);
    if (isNaN(a)) {
      return 100;
    }
    return Math.round(a / 255 * 100);
  }

  // ───────────────────────── 取色（预览与保存共用） ─────────────────────────

  /** 保存/预览用的底色（含 alpha；bg 为空 → 空串 = 默认卡底） */
  private effectiveBg(): string {
    if (this.bg.length === 0) {
      return '';
    }
    if (this.alpha >= 100) {
      return this.bg;
    }
    return withAlpha(this.bg, Math.max(0, Math.min(100, this.alpha)) / 100);
  }

  /** 保存用的前景色（'auto' → 空串，由 Ability 侧按底色推导） */
  private effectiveFg(): string {
    if (this.fgMode === 'dark') {
      return '#101820';
    }
    if (this.fgMode === 'light') {
      return '#F5F8FC';
    }
    return '';
  }

  /** 这张卡是不是不透明版（`*_solid_*`）—— 决定"没设底色时长什么样" */
  private isSolid(): boolean {
    return this.formName.indexOf('_solid_') >= 0;
  }

  /**
   * 预览用的主文字色。
   *
   * 与 Ability 侧的 `resolveAppearance` 保持同一优先级：显式前景 > 按底色推导 > 默认。
   * 这里必须自己算一遍而不是等下发 —— 预览是"保存前"就要看到的。
   *
   * ⚠ 透明卡在**没设底色**时真机上是「壁纸直接透出 + 系统反色浅/深字」，
   *   这里按预览垫底的渐变明暗给一个同向的字色，别退回不透明卡的标准配色
   *   （那会让用户以为透明卡本来就长一张白卡）。
   */
  private previewTextColor(): string {
    const fg: string = this.effectiveFg();
    if (fg.length > 0) {
      return fg;
    }
    if (this.bg.length > 0) {
      const auto: string = CardKit.textOnBg(this.bg);
      if (auto.length > 0) {
        return auto;
      }
    }
    if (this.isSolid()) {
      // 不透明卡：没设外观 ⇒ 走 CardKit 标准深浅两套色
      return '';
    }
    return this.isDarkMode ? '#F5F8FC' : '#101820';
  }

  /**
   * 预览卡面底色。
   *
   * 自定义底色 > 不透明卡的默认实底 > 透明卡的全透明（壁纸透出）。
   * 不透明卡**绝不能**在这里画成半透：它的卖点就是"外貌固定"，
   * 预览画成透的，用户保存后会以为设置没生效。
   */
  private previewCardBg(): string {
    const bg: string = this.effectiveBg();
    if (bg.length > 0) {
      return bg;
    }
    if (this.isSolid()) {
      return CardKit.card(this.isDarkMode);
    }
    return '#00000000';
  }

  // ───────────────────────── UI ─────────────────────────

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.TopStart }) {
        WallpaperFill()

        Scroll() {
          Column() {
            Column()
              .width('100%')
              .height(this.getUIContext().px2vp(this.topInsetPx) + 60)

            this.previewBlock()

            if (this.formId.length === 0) {
              Text(T('这张卡片还没添加到桌面，添加后才能编辑外观'))
                .fontSize(12)
                .fontColor($r('app.color.state_warn'))
                .width('100%')
                .margin({ top: 14 })
            } else {
              this.sectionTitle(T('底色'))
              this.presetGrid()

              this.sectionTitle(T('自定义色值'))
              this.hexRow()

              this.sectionTitle(T('透明度'))
              this.alphaRow()

              this.sectionTitle(T('文字颜色'))
              this.fgRow()

              this.actions()
            }

            Text('')
              .height(30 + this.getUIContext().px2vp(this.bottomInsetPx))
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .onDidScroll((_x: number, offY: number) => {
          NavImmersive.onScrollStep(offY);
        })
        .onScrollStop(() => {
          NavImmersive.onScrollStop();
        })
        .onReachStart(() => {
          NavImmersive.revealFromEdge();
        })

        PageHeader({
          title: T('卡片外观'),
          onBack: () => {
            AppState.stack.pop();
          }
        })
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
  }

  /**
   * 预览块：底层铺一条渐变模拟壁纸，上层是卡面。
   *
   * 为什么底层必须有"壁纸"：透明度和透明卡片的效果只有在有背景时才看得出来。
   * 直接在白底上画半透明色块，用户只会看到"颜色变浅了"，误以为是色板不准。
   */
  @Builder
  previewBlock() {
    Column() {
      // 标题行带上"这张卡属于哪一类"：透明卡与不透明卡在桌面上的默认长相完全不同，
      // 不标出来用户会在"预览看着是白卡"时怀疑自己拖错了卡。
      Row() {
        Text(this.formId.length > 0 ? T('实时预览') : T('预览'))
          .fontSize(12)
          .fontColor($r('app.color.text_tertiary'))
        Blank()
        if (this.formName.length > 0) {
          Text(this.isSolid() ? T('不透明卡片') : T('透明卡片'))
            .fontSize(10)
            .fontColor(Theme.colorOf(this.themeColor))
            .border({ width: 1, color: Theme.colorOf(this.themeColor) })
            .borderRadius(6)
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 10 })

      Stack() {
        // 模拟壁纸：两色渐变，深浅两套都取中性色，不抢卡面配色
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: 135,
            colors: [[this.isDarkMode ? '#2B3A4A' : '#8FA8C0', 0.0],
              [this.isDarkMode ? '#3F2E4A' : '#C9A9C0', 1.0]]
          })

        // 卡面（结构与真实 2*2 卡一致：标题行 + 两行课 + 底部标签）
        Column() {
          Row() {
            Text(T('课程预告'))
              .fontSize(13)
              .fontWeight(FontWeight.Bold)
              .fontColor(CardKit.primaryOn(this.isDarkMode, this.previewTextColor()))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(' 2 ')
              .fontSize(9)
              .fontColor(CardKit.brandOn(this.isDarkMode))
              .backgroundColor(CardKit.brand(this.isDarkMode))
              .height(15)
              .constraintSize({ minWidth: 17 })
              .borderRadius(8)
              .textAlign(TextAlign.Center)
              .margin({ left: 4 })
            Blank()
            Text(T('今天'))
              .fontSize(9)
              .fontColor(CardKit.accentOn(this.isDarkMode, this.previewTextColor()))
              .padding({ left: 6, right: 6, top: 3, bottom: 3 })
              .borderRadius(8)
              .backgroundColor(CardKit.surfaceOn(this.isDarkMode, this.previewTextColor(),
                CardKit.hit(this.isDarkMode)))
          }
          .width('100%')

          this.previewRow(T('高等数学'), '08:00', 0)
          this.previewRow(T('大学英语'), '10:30', 1)

          Blank()

          Row() {
            Text(T('更新于 12:30'))
              .fontSize(9)
              .fontColor(CardKit.tertiaryOn(this.isDarkMode, this.previewTextColor()))
            Blank()
            Text('›')
              .fontSize(11)
              .fontColor(CardKit.tertiaryOn(this.isDarkMode, this.previewTextColor()))
          }
          .width('100%')
        }
        .width(PREVIEW)
        .height(PREVIEW)
        .padding(13)
        .borderRadius(18)
        .backgroundColor(this.previewCardBg())
        .border({ width: 1, color: CardKit.divider(this.isDarkMode) })
        .shadow({ radius: 18, color: '#33000000', offsetX: 0, offsetY: 6 })
      }
      .width(PREVIEW + 28)
      .height(PREVIEW + 28)
      .borderRadius(24)
      .clip(true)
      .border({ width: 1, color: $r('app.color.divider') })

      Text(this.bg.length === 0
        ? T('默认底色（跟随深色模式）')
        : (this.formName.indexOf('_solid_') >= 0 ? T('不透明卡片') : T('透明卡片')))
        .fontSize(11)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 10 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .margin({ top: 4 })
  }

  /** 预览里的一行课（色条 + 课名 + 时间） */
  @Builder
  previewRow(name: string, time: string, colorIdx: number) {
    Row() {
      Column()
        .width(3)
        .height(26)
        .borderRadius(2)
        .backgroundColor(CardKit.fg(this.isDarkMode, colorIdx))
      Column() {
        Text(name)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(CardKit.primaryOn(this.isDarkMode, this.previewTextColor()))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${time} · ${T('第 1-2 节')}`)
          .fontSize(9)
          .fontColor(CardKit.tertiaryOn(this.isDarkMode, this.previewTextColor()))
          .maxLines(1)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 8 })
    }
    .width('100%')
    .margin({ top: 8 })
  }

  @Builder
  sectionTitle(t: string) {
    Text(t)
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .margin({ top: 18, bottom: 8, left: 2 })
  }

  /** 预设色板：每行 6 个圆角方块 */
  @Builder
  presetGrid() {
    Column() {
      Row() {
        ForEach(PRESETS.slice(0, 6), (c: string) => {
          this.swatch(c)
        }, (c: string) => `p1_${c}_${this.bg === c ? 1 : 0}`)
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Row() {
        ForEach(PRESETS.slice(6), (c: string) => {
          this.swatch(c)
        }, (c: string) => `p2_${c}_${this.bg === c ? 1 : 0}`)
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
      .margin({ top: 10 })

      Text(this.bg.length === 0 ? T('当前：默认底色') : T('当前：{0}', this.effectiveBg()))
        .fontSize(11)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: 10 })
    }
    .width('100%')
  }

  /** 单个色块：选中态用主题色描边 + 外圈留白 */
  @Builder
  swatch(c: string) {
    Stack() {
      Column()
        .width(38)
        .height(38)
        .borderRadius(11)
        .backgroundColor(c)
        .border({
          width: 1,
          color: c === '#FFFFFF' || c === '#F3F5F9' ? $r('app.color.divider') : '#00000000'
        })
      // 选中勾：颜色本身可能是深可能是浅，勾色跟着走，否则深色块上看不见
      if (this.bg === c) {
        Text('✓')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(CardKit.textOnBg(c))
      }
    }
    .width(44)
    .height(44)
    .borderRadius(13)
    .border({ width: this.bg === c ? 2 : 0, color: Theme.colorOf(this.themeColor) })
    .onClick(() => {
      this.bg = c;
      this.hexInput = c;
      this.hexError = '';
    })
  }

  /** 自定义色值：输入 `#RRGGBB` 立即生效，非法值只提示不改当前色 */
  @Builder
  hexRow() {
    Column() {
      Row() {
        TextInput({ text: this.hexInput, placeholder: '#RRGGBB' })
          .fontSize(13)
          .height(38)
          .layoutWeight(1)
          .backgroundColor($r('app.color.bg_chip'))
          .borderRadius(10)
          .onChange((v: string) => {
            this.hexInput = v;
            const n: string = normHex(CardAppearancePage.rgbOf(v));
            if (n.length === 0) {
              this.hexError = v.trim().length === 0 ? '' : T('颜色格式不正确，请输入 #RRGGBB');
              return;
            }
            this.hexError = '';
            this.bg = n;
          })
        Text(T('应用'))
          .fontSize(12)
          .fontColor(Theme.onColor(Theme.colorOf(this.themeColor)))
          .height(38)
          .padding({ left: 14, right: 14 })
          .borderRadius(10)
          .backgroundColor(Theme.colorOf(this.themeColor))
          .margin({ left: 8 })
          .onClick(() => {
            const n: string = normHex(CardAppearancePage.rgbOf(this.hexInput));
            if (n.length === 0) {
              this.hexError = T('颜色格式不正确，请输入 #RRGGBB');
              return;
            }
            this.hexError = '';
            this.bg = n;
          })
      }
      .width('100%')

      if (this.hexError.length > 0) {
        Text(this.hexError)
          .fontSize(11)
          .fontColor($r('app.color.state_warn'))
          .width('100%')
          .margin({ top: 6 })
      }
    }
    .width('100%')
  }

  /** 透明度滑杆（只在选了底色时才有意义） */
  @Builder
  alphaRow() {
    Column() {
      Row() {
        Text(T('不透明度'))
          .fontSize(13)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text(`${this.alpha}%`)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.colorOf(this.themeColor))
      }
      .width('100%')

      Slider({
        value: this.alpha,
        min: 0,
        max: 100,
        step: 5,
        style: SliderStyle.OutSet
      })
        .width('100%')
        .margin({ top: 6 })
        .enabled(this.bg.length > 0)
        .onChange((v: number) => {
          this.alpha = Math.round(v);
        })

      Text(this.bg.length === 0
        ? T('先选一个底色，再调透明度')
        : T('100% 为纯色，越低越透出壁纸'))
        .fontSize(11)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: 2 })
    }
    .width('100%')
  }

  /** 文字颜色三档：自动最省心，深浅两档给"自动判断偏了"的情况 */
  @Builder
  fgRow() {
    Row() {
      this.fgChip('auto', T('自动'))
      this.fgChip('dark', T('深色字'))
      this.fgChip('light', T('浅色字'))
    }
    .width('100%')
  }

  @Builder
  fgChip(mode: string, label: string) {
    Text(label)
      .fontSize(12)
      .fontColor(this.fgMode === mode
        ? Theme.onColor(Theme.colorOf(this.themeColor))
        : $r('app.color.text_secondary'))
      .textAlign(TextAlign.Center)
      .height(34)
      .layoutWeight(1)
      .borderRadius(10)
      .backgroundColor(this.fgMode === mode
        ? Theme.colorOf(this.themeColor)
        : $r('app.color.bg_chip'))
      .margin({ right: mode === 'light' ? 0 : 8 })
      .onClick(() => {
        this.fgMode = mode;
      })
  }

  /** 保存 / 恢复默认 */
  @Builder
  actions() {
    Column() {
      Text(this.saving ? T('保存中…') : T('保存并应用'))
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.onColor(Theme.colorOf(this.themeColor)))
        .textAlign(TextAlign.Center)
        .width('100%')
        .height(44)
        .borderRadius(12)
        .backgroundColor(Theme.colorOf(this.themeColor))
        .opacity(this.saving ? 0.6 : 1)
        .enabled(!this.saving)
        .onClick(() => {
          this.save();
        })

      Text(T('恢复默认外观'))
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
        .width('100%')
        .height(40)
        .margin({ top: 10 })
        .borderRadius(12)
        .backgroundColor($r('app.color.bg_chip'))
        .onClick(() => {
          this.bg = '';
          this.hexInput = '';
          this.hexError = '';
          this.alpha = 100;
          this.fgMode = 'auto';
        })

      Text(T('保存后桌面上的这张卡片会立即更新，无需重新添加'))
        .fontSize(11)
        .fontColor($r('app.color.text_tertiary'))
        .textAlign(TextAlign.Center)
        .width('100%')
        .margin({ top: 10 })
    }
    .width('100%')
    .margin({ top: 20 })
  }

  /**
   * 保存外观并立刻推一次卡。
   *
   * 写的是 `FormStore`（注册表文件）而不是 Preferences：卡片进程要读同一份配置，
   * 而两个进程的 Preferences 内存快照互不可见（详见 FormStore 文件头）。
   *
   * ⚠ 全流程必须**可验证**，否则用户只会看到「已保存」但桌面没变（2.10.44 的
   *   「桌面卡片调整外观无效」就是这么来的）：
   *     ① 目标卡片不在注册表 → 明说"这张卡已不在桌面"，不要装作写成功；
   *     ② 写完**回读** `appearanceIs`，不一致就是没落盘，报错并留在本页；
   *     ③ 推卡用 `force=true` 跳过节流，并回读 `FormRefresh.result()` ——
   *        `updateForm` 失败原来是 fire-and-forget 被静默吞掉，用户看到"已保存"、
   *        桌面纹丝不动，两种结果在界面上必须能区分开。
   */
  private async save(): Promise<void> {
    if (this.saving) {
      return;
    }
    if (this.formId.length === 0) {
      // 原先这里直接 return：点了没反应，用户以为按钮坏了
      this.toast(T('没有找到要调整的卡片，请回到卡片管理页重新选择'));
      return;
    }
    this.saving = true;
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const ap: FormAppearance = { bg: this.effectiveBg(), fg: this.effectiveFg() };

      // ① 目标卡片必须还在注册表里（用户可能刚在桌面上把它删了）
      const rec: FormRecord | null = FormStore.find(ctx, this.formId);
      if (rec === null) {
        this.toast(T('这张卡片已不在桌面，请回到卡片管理页重新选择'));
        this.saving = false;
        return;
      }

      // ② 写 + 回读校验
      FormStore.setAppearance(ctx, this.formId, ap);
      if (!FormStore.appearanceIs(ctx, this.formId, ap)) {
        this.toast(T('外观没能保存成功，请稍后重试'));
        this.saving = false;
        return;
      }

      // ③ 立刻推一次：用户改完颜色不该等系统的下一次定时刷新（最长 30 分钟）
      let pushed: string = '';
      try {
        await FormRefresh.refreshAll('card-appearance', true);
        pushed = FormRefresh.result();
      } catch (e) {
        pushed = 'fail';
      }

      AppState.formEditId = '';
      AppState.formEditName = '';
      const parts: string[] = pushed.split('/');
      const okCount: number = parts.length === 2 ? Number.parseInt(parts[0], 10) : -1;
      if (pushed === 'fail' || okCount === 0) {
        // 存下来了但没推到桌面：明确告诉用户「已保存、未生效」，别让他以为设置丢了
        this.toast(T('外观已保存，但推送桌面失败，请回卡片管理页点「立即刷新」'));
      } else {
        this.toast(T('已保存，{0} 张卡片已更新', parts.length === 2 ? parts[0] : ''));
      }
      AppState.stack.pop();
    } catch (e) {
      this.toast(T('保存失败，请稍后重试'));
    } finally {
      this.saving = false;
    }
  }

  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2400 });
  }
}
