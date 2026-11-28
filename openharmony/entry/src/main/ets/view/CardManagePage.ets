/**
 * 桌面卡片管理
 *
 * 桌面卡片由系统桌面拉起，应用内无法"一键添加"（HarmonyOS 不允许 App 主动往桌面放卡片），
 * 所以这一页做三件事：
 *   ① 把 6 张卡片长什么样讲清楚（按真实尺寸比例的预览，跟随深浅色）
 *   ② 给出手把手的添加路径（长按桌面 → 服务卡片/卡片 → 南依助手）
 *   ③ 提供「立即刷新卡片」把最新课表/成绩推给已经添加的卡片，并显示当前已添加数量
 */
import { AppState } from '../common/AppState';
import { PageHeader } from './common/UiKit';
import { MaterialCard } from './common/MaterialCard';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperFill } from './common/WallpaperFill';
import { Theme } from '../common/ThemeUtil';
import { T } from '../common/I18n';
import { CardKit } from '../widgets/CardKit';
import { FormRefresh } from '../form/FormRefresh';
import { NavImmersive } from '../common/NavImmersive';

/** 一张卡片的静态描述（管理页只做展示，不参与真实渲染） */
interface CardMeta {
  /** form_config.json 里的 name，仅用于日志/排查 */
  name: string;
  /** 卡片名资源 */
  titleRes: Resource;
  /** 尺寸标签（2*2 / 2*4 / 4*4） */
  size: string;
  /** 预览高度（vp），宽度固定 88 */
  previewH: number;
  /** 预览形态：0 列表 / 1 大数字 / 2 周网格 */
  shape: number;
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

  /** 6 张卡片：顺序与 form_config.json 一致（4 张原有 + 2 张新增） */
  private cards: CardMeta[] = [
    { name: 'class_preview_2x2', titleRes: $r('app.string.class_preview_card_name'), size: '2*2', previewH: 88, shape: 0 },
    { name: 'next_class_2x2', titleRes: $r('app.string.next_class_card_name'), size: '2*2', previewH: 88, shape: 1 },
    { name: 'today_schedule_2x2', titleRes: $r('app.string.today_schedule_card_name'), size: '2*4', previewH: 176, shape: 0 },
    { name: 'weekly_grid_4x4', titleRes: $r('app.string.weekly_grid_card_name'), size: '4*4', previewH: 176, shape: 2 },
    { name: 'exam_countdown_2x2', titleRes: $r('app.string.exam_countdown_card_name'), size: '2*2', previewH: 88, shape: 1 },
    { name: 'score_overview_2x2', titleRes: $r('app.string.score_card_name'), size: '2*2', previewH: 88, shape: 1 }
  ];

  aboutToAppear(): void {
    this.refreshCount();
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

            Text(T('全部卡片'))
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .margin({ top: 18, bottom: 8, left: 4 })

            ForEach(this.cards, (c: CardMeta) => {
              this.cardRow(c)
            }, (c: CardMeta) => `${c.name}_${this.isDarkMode ? 1 : 0}_${this.langRev}`)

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
      this.refreshCount();
    })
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
      cardMargin: { bottom: 10 }
    }) {
      Column() {
        Row() {
          Column() {
            Text(T('已添加卡片'))
              .fontSize(12)
              .fontColor(GlassText.secondary(this.isDarkMode))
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
          .fontColor(GlassText.tertiary(this.isDarkMode))
          .width('100%')
          .margin({ top: 10 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(16)
    }
  }

  /** 单张卡片：左侧尺寸预览，右侧名称/尺寸/说明 */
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

          Text(T('长按桌面添加'))
            .fontSize(11)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(2)
            .margin({ top: 8 })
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

  /** 尺寸预览：用 CardKit 的真实配色画一个缩小版（随深浅色切换） */
  @Builder
  preview(c: CardMeta) {
    Column() {
      Row() {
        Text(T('预览'))
          .fontSize(9)
          .fontColor(CardKit.textTertiary(this.isDarkMode))
        Blank()
        Circle()
          .width(6)
          .height(6)
          .fill(CardKit.brand(this.isDarkMode))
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
                .backgroundColor(CardKit.bg(this.isDarkMode, d))
                .margin({ bottom: 3 })
              Column()
                .width('100%')
                .height(10)
                .borderRadius(2)
                .backgroundColor(CardKit.bg(this.isDarkMode, d + 3))
            }
            .layoutWeight(1)
            .margin({ right: 2 })
          }, (d: number) => `pv_${d}`)
        }
        .width('100%')
        .margin({ top: 6 })
      } else if (c.shape === 1) {
        // 大数字卡：一个大号数值占位 + 两条说明
        Text('08:00')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(CardKit.brand(this.isDarkMode))
          .margin({ top: 8 })
        Column()
          .width('80%')
          .height(6)
          .borderRadius(3)
          .backgroundColor(CardKit.chip(this.isDarkMode))
          .margin({ top: 6 })
        Column()
          .width('55%')
          .height(6)
          .borderRadius(3)
          .backgroundColor(CardKit.chip(this.isDarkMode))
          .margin({ top: 4 })
      } else {
        // 列表卡：3~5 条彩色课程条
        ForEach([0, 1, 2, 3], (i: number) => {
          Row() {
            Column()
              .width(3)
              .height(12)
              .borderRadius(2)
              .backgroundColor(CardKit.fg(this.isDarkMode, i))
            Column()
              .layoutWeight(1)
              .height(6)
              .borderRadius(3)
              .backgroundColor(CardKit.chip(this.isDarkMode))
              .margin({ left: 4 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .margin({ top: i === 0 ? 8 : 5 })
        }, (i: number) => `pvl_${i}`)
      }
    }
    .width(PREVIEW_W)
    .height(c.previewH)
    .alignItems(HorizontalAlign.Start)
    .padding(7)
    .backgroundColor(CardKit.card(this.isDarkMode))
    .borderRadius(10)
    .border({ width: 1, color: CardKit.divider(this.isDarkMode) })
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

        Text(T('卡片内容由应用内数据生成，未登录时显示占位提示。'))
          .fontSize(11)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 10 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(16)
    }
  }

  /** 读取已添加卡片数量（注册表里没有记录就是 0） */
  private refreshCount(): void {
    try {
      this.addedCount = FormRefresh.count();
    } catch (e) {
      this.addedCount = 0;
    }
  }

  /** 立即刷新：推完给出明确反馈，失败也让用户知道原因 */
  private async doRefresh(): Promise<void> {
    if (this.refreshing) {
      return;
    }
    this.refreshing = true;
    try {
      await FormRefresh.refreshAll('manual', true);
      this.refreshCount();
      if (this.addedCount === 0) {
        this.getUIContext().getPromptAction().showToast({
          message: T('还没有添加卡片，请先长按桌面添加'),
          duration: 2200
        });
      } else {
        const r: string = FormRefresh.result();
        if (r === 'fail') {
          this.getUIContext().getPromptAction().showToast({
            message: T('刷新失败，请稍后重试'),
            duration: 2200
          });
        } else {
          const parts: string[] = r.split('/');
          const ok: string = parts.length === 2 ? parts[0] : r;
          this.getUIContext().getPromptAction().showToast({
            message: T('已刷新 {0} 张卡片', ok),
            duration: 2000
          });
        }
      }
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({
        message: T('刷新失败，请稍后重试'),
        duration: 2200
      });
    } finally {
      this.refreshing = false;
    }
  }
}

/**
 * 管理页内部的灰字取值。
 * 直接转发 CardKit，不再自带一份色值 —— 之前这里写死 #9AA4A1（白底 2.56），
 * 卡片真身上早就换成 4.75 的 #6B7573，预览与实体两套灰对不上。
 */
class GlassText {
  static secondary(dark: boolean): ResourceColor {
    return CardKit.textSecondary(dark);
  }

  static tertiary(dark: boolean): ResourceColor {
    return CardKit.textTertiary(dark);
  }
}
