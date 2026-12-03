/**
 * 桌面卡片管理
 *
 * 桌面卡片由系统桌面拉起，应用内无法"一键添加"（HarmonyOS 不允许 App 主动往桌面放卡片），
 * 所以这一页做四件事：
 *   ① 把 **12 张**卡片长什么样讲清楚 —— 透明 / 不透明是 form_config 里两组**不同的卡片**
 *      （`*_solid_*` 后缀），添加时就能明确选，不是同一个卡片的开关；
 *   ② 两组卡片**分组展示**，并用一句话说明差异（跟随壁纸 vs 固定实底），
 *      否则用户在桌面上根本分不清自己拖的是哪一种；
 *   ③ 每类卡片给出**外观编辑入口**（`CardAppearancePage`）：透明卡与不透明卡的
 *      外观各存各的（注册表里按 formId 存 `ap`），改一张不会带动另一张；
 *   ④ 提供「立即刷新卡片」把最新课表/成绩推给已经添加的卡片，并显示当前已添加数量。
 *
 * ⚠ 单一卡片可能有**多个桌面实例**（同一张卡拖两次）。外观按 formId 存，
 *   所以这里取「最近添加的那个实例」进编辑页，并在行内标出「N 张已添加」，
 *   避免"改了没反应"的错觉（用户改的可能是另一个实例）。
 */
import { common } from '@kit.AbilityKit';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { PageHeader } from './common/UiKit';
import { MaterialCard } from './common/MaterialCard';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperFill } from './common/WallpaperFill';
import { Theme } from '../common/ThemeUtil';
import { T } from '../common/I18n';
import { CardKit, withAlpha, normHex } from '../widgets/CardKit';
import { FormStore, FormRecord } from '../form/FormStore';
import { FormRefresh } from '../form/FormRefresh';
import { NavImmersive } from '../common/NavImmersive';

/** 一张卡片的静态描述（管理页只做展示，不参与真实渲染） */
interface CardMeta {
  /** form_config.json 里的 name，仅用于日志/排查与注册表匹配 */
  name: string;
  /** 卡片名资源 */
  titleRes: Resource;
  /** 一句话说明资源（与 form_config.json 的 description 一致） */
  descRes: Resource;
  /** 尺寸标签（2*2 / 2*4 / 4*4） */
  size: string;
  /** 预览高度（vp），宽度固定 88 */
  previewH: number;
  /** 预览形态：0 列表 / 1 大数字 / 2 周网格 */
  shape: number;
  /** true = 不透明卡（`*_solid_*`） */
  solid: boolean;
}

/** 预览宽度（vp）：与真实卡片的宽度比例一致，高度按尺寸换算 */
const PREVIEW_W: number = 88;

@Component
export struct CardManagePage {
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('langRev') langRev: number = 0;
  /** 已添加到桌面的卡片数（FormStore 注册表） */
  @State addedCount: number = 0;
  /** 「立即刷新」进行中 */
  @State refreshing: boolean = false;
  /**
   * 注册表签名（`name#数量;` 串）。
   *
   * 用它当 ForEach key 的一部分：注册表是**沙箱文件**，改动不会触发任何状态刷新，
   * 用户从桌面加了一张卡再回到本页时，只有签名变了才会重建行（数量/按钮可用性）。
   */
  @State instSig: string = '';
  /** 注册表快照（只读缓存；在 refreshState 里一次性读盘，避免每行都读一遍文件） */
  private insts: FormRecord[] = [];

  /** 6 张透明卡：跟随壁纸，文字由系统反色下发 */
  private tCards: CardMeta[] = [
    { name: 'class_preview_2x2', titleRes: $r('app.string.class_preview_card_name'), descRes: $r('app.string.class_preview_card_desc'), size: '2*2', previewH: 88, shape: 0, solid: false },
    { name: 'next_class_2x2', titleRes: $r('app.string.next_class_card_name'), descRes: $r('app.string.next_class_card_desc'), size: '2*2', previewH: 88, shape: 1, solid: false },
    { name: 'today_schedule_2x2', titleRes: $r('app.string.today_schedule_card_name'), descRes: $r('app.string.today_schedule_card_desc'), size: '2*4', previewH: 176, shape: 0, solid: false },
    { name: 'weekly_grid_4x4', titleRes: $r('app.string.weekly_grid_card_name'), descRes: $r('app.string.weekly_grid_card_desc'), size: '4*4', previewH: 176, shape: 2, solid: false },
    { name: 'exam_countdown_2x2', titleRes: $r('app.string.exam_countdown_card_name'), descRes: $r('app.string.exam_countdown_card_desc'), size: '2*2', previewH: 88, shape: 1, solid: false },
    { name: 'score_overview_2x2', titleRes: $r('app.string.score_card_name'), descRes: $r('app.string.score_card_desc'), size: '2*2', previewH: 88, shape: 1, solid: false }
  ];

  /** 6 张不透明卡：固定实底，不受壁纸与系统反色影响（浅色壁纸上也不会"消失"） */
  private sCards: CardMeta[] = [
    { name: 'class_preview_solid_2x2', titleRes: $r('app.string.class_preview_solid_card_name'), descRes: $r('app.string.class_preview_solid_card_desc'), size: '2*2', previewH: 88, shape: 0, solid: true },
    { name: 'next_class_solid_2x2', titleRes: $r('app.string.next_class_solid_card_name'), descRes: $r('app.string.next_class_solid_card_desc'), size: '2*2', previewH: 88, shape: 1, solid: true },
    { name: 'today_schedule_solid_2x2', titleRes: $r('app.string.today_schedule_solid_card_name'), descRes: $r('app.string.today_schedule_solid_card_desc'), size: '2*4', previewH: 176, shape: 0, solid: true },
    { name: 'weekly_grid_solid_4x4', titleRes: $r('app.string.weekly_grid_solid_card_name'), descRes: $r('app.string.weekly_grid_solid_card_desc'), size: '4*4', previewH: 176, shape: 2, solid: true },
    { name: 'exam_countdown_solid_2x2', titleRes: $r('app.string.exam_countdown_solid_card_name'), descRes: $r('app.string.exam_countdown_solid_card_desc'), size: '2*2', previewH: 88, shape: 1, solid: true },
    { name: 'score_solid_2x2', titleRes: $r('app.string.score_solid_card_name'), descRes: $r('app.string.score_solid_card_desc'), size: '2*2', previewH: 88, shape: 1, solid: true }
  ];

  aboutToAppear(): void {
    this.refreshState();
  }

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.TopStart }) {
        WallpaperFill()

        Scroll() {
          Column() {
            Column()
              .width('100%')
              .height(this.getUIContext().px2vp(this.topInsetPx) + 60)

            this.overviewCard()

            this.sectionTitle(T('透明卡片'), T('跟随壁纸，文字自动反色；壁纸花或更换壁纸时观感会变。'))

            ForEach(this.tCards, (c: CardMeta) => {
              this.cardRow(c)
            }, (c: CardMeta) => this.rowKey(c))

            this.sectionTitle(T('不透明卡片'), T('固定实底，不受壁纸影响；怕卡片在浅色壁纸上「消失」就选这组。'))

            ForEach(this.sCards, (c: CardMeta) => {
              this.cardRow(c)
            }, (c: CardMeta) => this.rowKey(c))

            this.tipsCard()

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
        .onScrollStop(() => { NavImmersive.onScrollStop(); })
        // 滚到顶一律全显：沉到底之后如果内容到顶了，用户视角就是「看不到东西了」，
        // 此时必须把顶栏/底栏还回来（官方 DynamicHide 也是这个规则）
        .onReachStart(() => { NavImmersive.revealFromEdge(); })

        PageHeader({
          title: T('桌面卡片'),
          onBack: () => {
            AppState.stack.pop();
          }
        })
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .onShown(() => {
      this.refreshState();
    })
  }

  /**
   * 行 key：必须含「当前交互态 + 内容摘要」。
   * 这里的关键变量是 isDarkMode（预览配色）、langRev（文案）、
   * 以及 instSig（该卡是否已添加 / 添加了几张 / **已保存的自定义外观**）。
   *
   * ⚠ instSig 不带外观的话，从外观页返回时这一行不会重建：
   *   预览还是旧配色，用户会以为"改了半天没生效"（2.10.44 的「调整外观无效」）。
   */
  private rowKey(c: CardMeta): string {
    return `${c.name}_${this.isDarkMode ? 1 : 0}_${this.langRev}_${this.countOf(c.name)}_${this.instSig}`;
  }

  /** 顶部概览：已添加数量 + 立即刷新 */
  @Builder
  overviewCard() {
    MaterialCard({
      cardRadius: 16,
      cardDirection: FlexDirection.Column,
      cardAlignItems: ItemAlign.Start,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMaterialShadow: true,
      cardGlow: false,
      cardMargin: { bottom: 4 }
    }) {
      Column() {
        Row() {
          Column() {
            Text(T('已添加卡片'))
              .fontSize(12)
              .fontColor(CardKit.textSecondary(this.isDarkMode))
            Text(`${this.addedCount}`)
              .fontSize(30)
              .fontWeight(FontWeight.Bold)
              .fontColor(Theme.colorOf(this.themeColor))
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text(this.refreshing ? T('刷新中…') : T('立即刷新'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.onColor(Theme.colorOf(this.themeColor)))
            .padding({ left: 16, right: 16, top: 9, bottom: 9 })
            .backgroundColor(Theme.colorOf(this.themeColor))
            .opacity(this.refreshing ? 0.6 : 1)
            .onClick(() => {
              this.doRefresh();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(this.addedCount === 0
          ? T('长按桌面添加')
          : T('下拉刷新、改开学日、选考试后会自动同步'))
          .fontSize(11)
          .fontColor(CardKit.textTertiary(this.isDarkMode))
          .width('100%')
          .margin({ top: 10 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(16)
    }
  }

  /** 分组标题（透明 / 不透明） */
  @Builder
  sectionTitle(title: string, desc: string) {
    Column() {
      Text(title)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
      Text(desc)
        .fontSize(11)
        .fontColor(CardKit.textTertiary(this.isDarkMode))
        .margin({ top: 3 })
        .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .margin({ top: 16, bottom: 8, left: 4 })
  }

  /** 单张卡片：左侧尺寸预览，右侧名称/尺寸/说明/外观入口 */
  @Builder
  cardRow(c: CardMeta) {
    MaterialCard({
      cardRadius: 16,
      cardDirection: FlexDirection.Row,
      cardAlignItems: ItemAlign.Start,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMaterialShadow: false,
      cardGlow: false,
      cardMargin: { bottom: 10 }
    }) {
      Row() {
        this.preview(c)

        Column() {
          Text(c.titleRes)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(2)

          Row() {
            Text(c.size)
              .fontSize(10)
              .fontColor(Theme.colorOf(this.themeColor))
              .border({ width: 1, color: Theme.colorOf(this.themeColor) })
              .borderRadius(6)
              .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            Text(c.size === '4*4' ? T('大号') : (c.size === '2*4' ? T('中号') : T('小号')))
              .fontSize(10)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ left: 6 })
          }
          .margin({ top: 6 })

          Text(c.descRes)
            .fontSize(11)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 8 })

          // 外观入口：已添加才能改（外观按 formId 存，没有实例就无处可写）
          Row() {
            Text(this.countOf(c.name) > 0 ? T('调整外观') : T('添加到桌面后可调整'))
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.countOf(c.name) > 0
                ? Theme.onColor(Theme.colorOf(this.themeColor))
                : $r('app.color.text_tertiary'))
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              .backgroundColor(this.countOf(c.name) > 0
                ? Theme.colorOf(this.themeColor)
                : withAlpha(CardKit.textTertiary(this.isDarkMode), 0.14))
              .borderRadius(8)
              .onClick(() => {
                this.openAppearance(c);
              })

            if (this.countOf(c.name) > 1) {
              Text(T('已添加 {0} 张', this.countOf(c.name)))
                .fontSize(10)
                .fontColor(CardKit.textTertiary(this.isDarkMode))
                .margin({ left: 8 })
            }
          }
          .margin({ top: 10 })
          .width('100%')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 14 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .padding(14)
    }
  }

  /**
   * 尺寸预览：用 CardKit 的真实配色画一个缩小版（随深浅色切换）。
   *
   * ⚠ 透明卡必须**先铺一层壁纸**再叠半透卡面，否则在白色页面背景上只是"变浅"，
   *   用户看不出"透明"是什么效果，甚至会以为色板不准。
   */
  @Builder
  preview(c: CardMeta) {
    Stack({ alignContent: Alignment.TopStart }) {
      if (!c.solid) {
        // 模拟一块深色壁纸：透明卡在真机上文字是系统反色（浅字），
        // 白底页面上不铺这一层就看不出"透明"，只会觉得色块变浅了
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: 140,
            colors: [['#1B2A41', 0], ['#37536B', 0.55], ['#7C6A8A', 1]]
          })
      }

      Column() {
        Row() {
          Text(T('预览'))
            .fontSize(9)
            .fontColor(this.pvSub(c))
          Blank()
          Circle()
            .width(6)
            .height(6)
            .fill(this.pvBrand(c))
        }
        .width('100%')

        if (c.shape === 2) {
          // 4*4 周网格：7 列小方块
          Row() {
            ForEach([0, 1, 2, 3, 4, 5, 6], (d: number) => {
              Column() {
                Column()
                  .width('100%')
                  .height(10)
                  .borderRadius(2)
                  .backgroundColor(this.pvGrid(c, d))
                  .margin({ bottom: 3 })
                Column()
                  .width('100%')
                  .height(10)
                  .borderRadius(2)
                  .backgroundColor(this.pvGrid(c, d + 3))
              }
              .layoutWeight(1)
              .margin({ right: 2 })
            }, (d: number) => `pv_${c.name}_${d}`)
          }
          .width('100%')
          .margin({ top: 6 })
        } else if (c.shape === 1) {
          // 大数字卡：一个大号数值占位 + 两条说明
          Text('08:00')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.pvBrand(c))
            .margin({ top: 8 })
          Column()
            .width('80%')
            .height(6)
            .borderRadius(3)
            .backgroundColor(this.pvChip(c))
            .margin({ top: 6 })
          Column()
            .width('55%')
            .height(6)
            .borderRadius(3)
            .backgroundColor(this.pvChip(c))
            .margin({ top: 4 })
        } else {
          // 列表卡：3~5 条彩色课程条
          ForEach([0, 1, 2, 3], (i: number) => {
            Row() {
              Column()
                .width(3)
                .height(12)
                .borderRadius(2)
                .backgroundColor(this.pvBar(c, i))
              Column()
                .layoutWeight(1)
                .height(6)
                .borderRadius(3)
                .backgroundColor(this.pvChip(c))
                .margin({ left: 4 })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .margin({ top: i === 0 ? 8 : 5 })
          }, (i: number) => `pvl_${c.name}_${i}`)
        }
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(7)
      // 优先级与真实卡片一致：已保存的自定义底色 > 不透明卡 CardKit 卡底 >
      // 透明卡 16% 白叠在壁纸上（系统还会加模糊，这里省略）
      .backgroundColor(this.pvCardBg(c))
    }
    .width(PREVIEW_W)
    .height(c.previewH)
    .borderRadius(10)
    .clip(true)
    .border({ width: 1, color: CardKit.divider(this.isDarkMode) })
  }

  /**
   * 预览卡面底色。
   *
   * 已保存的自定义底色必须在这里生效 —— 用户从外观页返回后，预览就是他能看到的
   * 唯一"结果回执"；预览不跟着变，他会认为设置根本没写进去。
   */
  private pvCardBg(c: CardMeta): ResourceColor {
    const bg: string = this.apBgOf(c.name);
    if (bg.length > 0) {
      return bg;
    }
    return c.solid ? CardKit.cardBg(this.isDarkMode, '') : withAlpha('#FFFFFF', 0.16);
  }

  /** 预览次级文字：自定义配色优先，其次不透明卡跟随主题 / 透明卡半透浅字 */
  private pvSub(c: CardMeta): ResourceColor {
    const tc: string = this.apTextOf(c.name);
    if (tc.length > 0) {
      return withAlpha(tc, 0.78);
    }
    if (this.apBgOf(c.name).length > 0) {
      return withAlpha('#F5F8FC', 0.78);
    }
    return c.solid ? CardKit.textTertiary(this.isDarkMode) : withAlpha('#F5F8FC', 0.78);
  }

  /** 预览强调色：透明卡在深壁纸上统一用亮青绿，不透明卡跟随 CardKit 品牌色 */
  private pvBrand(c: CardMeta): ResourceColor {
    return c.solid ? CardKit.brand(this.isDarkMode) : '#8FE3C4';
  }

  /** 预览占位条：自定义字色 → 用它压成 16% 淡面；否则透明卡用 32% 浅色条 */
  private pvChip(c: CardMeta): ResourceColor {
    const tc: string = this.apTextOf(c.name);
    if (tc.length > 0) {
      return withAlpha(tc, 0.16);
    }
    return c.solid ? CardKit.chip(this.isDarkMode) : withAlpha('#F5F8FC', 0.34);
  }

  /** 预览课程色条：透明卡固定取深色档（深壁纸上亮色才看得见） */
  private pvBar(c: CardMeta, i: number): ResourceColor {
    return c.solid ? CardKit.fg(this.isDarkMode, i) : CardKit.fg(true, i);
  }

  /** 预览网格格：透明卡同样走深色档 + 半透 */
  private pvGrid(c: CardMeta, d: number): ResourceColor {
    return c.solid ? CardKit.bg(this.isDarkMode, d) : withAlpha(CardKit.bg(true, d), 0.82);
  }

  /** 使用说明 */
  @Builder
  tipsCard() {
    MaterialCard({
      cardRadius: 16,
      cardDirection: FlexDirection.Column,
      cardAlignItems: ItemAlign.Start,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMaterialShadow: true,
      cardGlow: false,
      cardMargin: { top: 8 }
    }) {
      Column() {
        Text(T('添加步骤'))
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
          .margin({ bottom: 8 })
        ForEach([
          T('回到桌面长按空白处进入编辑状态'),
          T('选择「服务卡片」（或「卡片」/「窗口小工具」）'),
          T('找到「南依助手」选好尺寸拖到桌面'),
          T('点击卡片可切换内容，长按可调整')
        ], (line: string) => {
          Text(line)
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ top: 4 })
        }, (line: string) => line)

        Text(T('透明与不透明是两组不同的卡片，添加时可分别拖取；各自的外观分开保存，改一张不影响另一张。'))
          .fontSize(11)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 10 })

        Text(T('卡片内容由应用内数据生成，未登录时显示占位提示。'))
          .fontSize(11)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 6 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(16)
    }
  }

  /** 某类卡片在桌面上有几个实例（走内存快照，不重复读盘） */
  private countOf(name: string): number {
    let n: number = 0;
    for (let i: number = 0; i < this.insts.length; i++) {
      if (this.insts[i].name === name) {
        n++;
      }
    }
    return n;
  }

  /** 该卡片最近添加的那个实例（找不到返回 null） */
  private newestOf(name: string): FormRecord | null {
    let hit: FormRecord | null = null;
    for (let i: number = 0; i < this.insts.length; i++) {
      const r: FormRecord = this.insts[i];
      if (r.name !== name) {
        continue;
      }
      if (hit === null || (r.addedAt ?? 0) >= (hit.addedAt ?? 0)) {
        hit = r;
      }
    }
    return hit;
  }

  /**
   * 这张卡「已保存的自定义外观」签名（`bg|fg`，都没设过是 `|`）。
   *
   * 两个用途：① 并进 instSig，从外观页返回时行会重建；
   * ② 预览按用户实际保存的配色画，用户当场就能看到"改没改上"。
   */
  private apSigOf(name: string): string {
    const r: FormRecord | null = this.newestOf(name);
    if (r === null || r.ap === undefined || r.ap === null) {
      return '|';
    }
    return `${normHex(r.ap.bg ?? '')}|${normHex(r.ap.fg ?? '')}`;
  }

  /** 已保存的自定义底色（'' = 没设过 / 非法） */
  private apBgOf(name: string): string {
    const r: FormRecord | null = this.newestOf(name);
    if (r === null || r.ap === undefined || r.ap === null) {
      return '';
    }
    return normHex(r.ap.bg ?? '');
  }

  /**
   * 已保存的自定义主文字色（'' = 没设过）。
   * 与 `FormModel.resolveAppearance` 同一优先级：显式字色 > 按底色推导。
   */
  private apTextOf(name: string): string {
    const r: FormRecord | null = this.newestOf(name);
    if (r === null || r.ap === undefined || r.ap === null) {
      return '';
    }
    const fg: string = normHex(r.ap.fg ?? '');
    if (fg.length > 0) {
      return fg;
    }
    const bg: string = normHex(r.ap.bg ?? '');
    return bg.length > 0 ? CardKit.textOnBg(bg) : '';
  }

  /** 打开外观编辑：把目标写进 AppState（编辑页不接参数，沿用它读 AppState 的惯例） */
  private openAppearance(c: CardMeta): void {
    const r: FormRecord | null = this.newestOf(c.name);
    if (r === null) {
      this.toast(T('请先在桌面添加这张卡片，再调整外观'));
      return;
    }
    AppState.formEditId = r.id;
    AppState.formEditName = c.name;
    AppState.stack.pushPath({ name: Const.ROUTE_CARD_APPEARANCE });
  }

  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2200 });
  }

  /**
   * 读注册表 + 刷新签名。
   *
   * 只在进页面 / onShown 时调用（不轮询）：注册表是文件，没有变更通知，
   * 用户从桌面加卡回来正好触发 onShown，够用且不烧 CPU。
   */
  private refreshState(): void {
    try {
      this.insts = FormStore.list(getContext(this) as common.UIAbilityContext);
    } catch (e) {
      this.insts = [];
    }
    this.addedCount = this.insts.length;
    let sig: string = '';
    for (let i: number = 0; i < this.tCards.length; i++) {
      sig = `${sig}${this.tCards[i].name}#${this.countOf(this.tCards[i].name)}`
        + `#${this.apSigOf(this.tCards[i].name)};`;
    }
    for (let i: number = 0; i < this.sCards.length; i++) {
      sig = `${sig}${this.sCards[i].name}#${this.countOf(this.sCards[i].name)}`
        + `#${this.apSigOf(this.sCards[i].name)};`;
    }
    this.instSig = sig;
  }

  /** 立即刷新：推完给出明确反馈，失败也让用户知道原因 */
  private async doRefresh(): Promise<void> {
    if (this.refreshing) {
      return;
    }
    this.refreshing = true;
    try {
      await FormRefresh.refreshAll('manual', true);
      this.refreshState();
      if (this.addedCount === 0) {
        this.toast(T('还没有添加卡片，请先长按桌面添加'));
      } else {
        const r: string = FormRefresh.result();
        if (r === 'fail') {
          this.toast(T('刷新失败，请稍后重试'));
        } else {
          const parts: string[] = r.split('/');
          const ok: string = parts.length === 2 ? parts[0] : r;
          this.toast(T('已刷新 {0} 张卡片', ok));
        }
      }
    } catch (e) {
      this.toast(T('刷新失败，请稍后重试'));
    } finally {
      this.refreshing = false;
    }
  }
}
