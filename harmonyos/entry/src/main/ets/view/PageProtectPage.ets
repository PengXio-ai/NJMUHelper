/**
 * 页面保护（隐私保护）设置页
 *
 * ── 这一页管什么 ─────────────────────────────────────────────────────
 * 全部是「**别人能看到什么**」这一件事，所以放在一起：
 *   1. 头像显示   —— 头像比姓名更"认得出人"，借手机给别人看课表时最该关的就是它；
 *   2. 离开时自动遮挡 —— 公开 API 实现，现网包里真正生效的那条；
 *   3. 遮挡触发时机（从属参数）—— 立即 / 30 秒 / 1 分钟 / 5 分钟；
 *   4. 禁止截屏与任务预览 —— `window.setWindowPrivacyMode`，与遮挡**互相独立**；
 *   5. 隐藏敏感数字 —— GPA / 学分 / 余额 / 学号打成马赛克色带（■■■ + 模糊，见 SensitiveText）；
 *   6. 系统防窥（DLP）—— ACL 权限**已获批**（2026-11-26 启用），页面按
 *      「已开启 / 未开启 / 暂不可用 / 本机不支持」四态**如实**展示（见 AntiPeepManager.statusKey）。
 *
 * 为什么 2 与 4 必须拆开：「怕别人拿手机看成绩」和「要不要允许截屏」是两件事，
 * 合成一个开关会让"想截个课表发给同学"变成做不到。
 *
 * ── 为什么入口在「我的」原头像显示那一行 ───────────────────────────────
 * 改前「头像显示」是设置卡里的一行独立开关，而页面保护在它下面另起一个入口，
 * 两者互不相干。但它们本来就是同一件事，所以现在：**入口占原「头像显示」的位置，
 * 头像显示收进本页**。用户在「我的」看到「页面保护 2/4」点时，期待的是"我露在外面的东西"，
 * 而不是一串系统术语。
 *
 * ── 渲染上的硬约束（本页曾整页空白，别改回去）──────────────────────────
 *  · 骨架与 LanguagePage / AboutPage 完全一致：`NavDestination > Stack > WallpaperFill +
 *    Scroll > Column`，卡片一律 `MaterialCard` + 内部 padding 容器；
 *  · 状态行**不用** `@Builder 值参数`、也不用 interface 数组 + ForEach：
 *    `@Builder` 的值参数不随状态重建，而数组方案一旦 key 重复就是空列表。这里全部写成
 *    build 里的内联表达式（读 `this.xxx`），@State 变化时必然重算；
 *  · `aboutToAppear` 里的副作用一律 try/catch，`PrivacyShield.apply()` 必须挂 catch：
 *    抛一次未处理的异常 = 整个组件建不起来 = 白屏。
 */
import { common } from '@kit.AbilityKit';
import { AppState } from '../common/AppState';
import { T } from '../common/I18n';
import { PageHeader, SettingSwitchRow } from './common/UiKit';
import { MaterialCard } from './common/MaterialCard';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperFill } from './common/WallpaperFill';
import { DeviceForm } from '../common/DeviceForm';
import { NavImmersive } from '../common/NavImmersive';
import { ImmersiveShift } from './common/ImmersiveShift';
import { PrivacyShield } from '../common/PrivacyShield';
import { AntiPeepManager, PeepOpenResult } from '../common/AntiPeepManager';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { LogStore } from '../common/LogStore';
import { Notify } from '../common/Notify';
import { DataStore } from '../common/DataStore';
import { JwApi } from '../api/JwApi';

@Component
export struct PageProtectPage {
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  @StorageProp('uiWinW') uiWinW: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('grayTick') grayTick: number = 0;
  /** 窗口隐私模式是否**真正**生效（false = 系统拒绝/不支持，如实显示） */
  @StorageProp('privacyShotActive') shotActive: boolean = false;
  /** 防窥探测结论（AntiPeepManager 写入，设置行据此显示真实状态） */
  @StorageProp('peepCap') peepCap: number = 0;
  /**
   * 头像显示：用 `@StorageLink` 而不是本地 @State。
   * 「我的」与首页都用 `@StorageLink('showAvatar')` 盯着同一个键，这里改完
   * 返回上一页立刻生效，不需要再走一次页面重建。
   */
  @StorageLink('showAvatar') avatarOn: boolean = false;

  @State shieldOn: boolean = PrivacyShield.shieldOn();
  @State shotOn: boolean = PrivacyShield.shotOn();
  @State maskOn: boolean = PrivacyShield.maskNumbers();
  /** 遮挡阈值（毫秒），0 = 立即 */
  @State awayMs: number = PrivacyShield.awayMs();
  /** 头像预览用的 base64（读缓存，不联网） */
  @State photo: string = '';

  aboutToAppear(): void {
    try {
      this.photo = JwApi.loadCachedPhoto();
    } catch (e) {
      this.photo = '';
    }
    this.reload();
  }

  /** 从系统设置返回 / 页面重新可见时重读一次（系统侧状态可能已变） */
  private reload(): void {
    try {
      this.shieldOn = PrivacyShield.shieldOn();
      this.shotOn = PrivacyShield.shotOn();
      this.maskOn = PrivacyShield.maskNumbers();
      this.awayMs = PrivacyShield.awayMs();
      // 窗口隐私模式可能在后台被系统重置：补一次下发，让开关与实际一致。
      // 必须 catch：apply() 会碰 window 相关 API，首帧窗口没就绪时可能抛。
      PrivacyShield.apply().catch(() => {
      });
      AntiPeepManager.warmUp();
    } catch (e) {
      LogStore.log('隐私', '页面保护', '读取设置失败', LogStore.errorOf(e as Object));
    }
  }

  private sidePad(): number {
    return DeviceForm.bodySidePad(this.uiSizeClass, this.uiWinW, 16);
  }

  /** 顶栏让位（px → vp），单独抽出来并兜底：build 里抛异常等于整页空白 */
  private topSpacer(): number {
    let inset: number = 0;
    try {
      inset = this.getUIContext().px2vp(this.topInsetPx);
    } catch (e) {
      inset = 0;
    }
    return inset + 60;
  }

  private bottomSpacer(): number {
    let inset: number = 0;
    try {
      inset = this.getUIContext().px2vp(this.bottomInsetPx);
    } catch (e) {
      inset = 0;
    }
    return inset + 28;
  }

  /** 防窥状态文案（与本页其它项同口径：能不能用，而不是"你开没开"） */
  private peepText(): string {
    return T(AntiPeepManager.statusKey());
  }

  /** 点击系统防窥行：拉起系统防窥设置，按返回结果给准确反馈 */
  private async onPeepTap(): Promise<void> {
    try {
      const r: PeepOpenResult = await AntiPeepManager.requestEnable(
        getContext(this) as common.UIAbilityContext);
      // 走统一提示出口：本行结论要么是"已开启"要么是"机型不支持"，都属于需要用户知道的状态
      Notify.warn(this.getUIContext(), T(r.key));
    } catch (e) {
      // 首帧窗口未就绪 / 系统侧不支持：忽略
    }
  }

  /** 遮挡阈值摘要（开关副标题） */
  private awaySummary(): string {
    if (!this.shieldOn) {
      return T('已关闭');
    }
    if (this.awayMs <= 0) {
      return T('离开后立即遮挡');
    }
    return `${T('离开')} ${T(PrivacyShield.awayLabel(this.awayMs))} ${T('后遮挡')}`;
  }

  /** 截屏保护摘要：真正生效 / 已开启但本机不支持 / 已关闭 */
  private shotSummary(): string {
    if (!this.shotOn) {
      return T('允许截屏与任务预览');
    }
    return this.shotActive ? T('已禁止截屏与任务预览') : T('本机不支持，已尽量遮挡');
  }

  /** 已开启项数（用于卡头状态胶囊） */
  private onCount(): number {
    return (this.shieldOn ? 1 : 0) + (this.shotOn ? 1 : 0) + (this.maskOn ? 1 : 0) + (this.avatarOn ? 0 : 1);
  }

  /**
   * 状态卡的一句话结论。
   *
   * 不把「3 / 4」当主角：数字得先在脑子里翻译（3 分之 4 算好还是差？），
   * 而这一行直接把答案说出来，读数交给右边的胶囊。
   */
  private statusHeadline(): string {
    const n: number = this.onCount();
    if (n <= 0) {
      return T('四项防护都没开启，切到后台时内容可能被人看到');
    }
    if (n >= 4) {
      return T('四项防护全部开启');
    }
    return T('{0} 项已开启，还有 {1} 项可以继续打开', n, 4 - n);
  }

  /** 状态胶囊文案：全面 / 部分 / 未防护 */
  private statusBadge(): string {
    const n: number = this.onCount();
    if (n >= 4) {
      return T('已全面防护');
    }
    return n <= 0 ? T('未防护') : T('部分防护');
  }

  /** 胶囊色：全开＝成功、部分＝警告、全关＝危险（都用 theme 里的语义色，不自创） */
  private statusBadgeColor(): ResourceColor {
    const n: number = this.onCount();
    if (n >= 4) {
      return $r('app.color.state_success');
    }
    return n <= 0 ? $r('app.color.state_danger') : $r('app.color.state_warn');
  }

  // ── 卡片统一的材质参数（与「我的」「通知设置」同一套，别自创）──
  /**
   * 卡片顺序＝使用逻辑，不要再凭"当初写的顺序"排：
   *   ① 当前保护状态 —— 进门第一件事是"我现在暴露了什么"，先给结论；
   *   ② 头像显示 —— 用户明确要求放在第二位（它决定"我的"页是否露出长相，属于一眼可见的信息暴露）；
   *   ③④⑤ 三个开关按防护强度排：离开时自动遮挡（含触发时机）→ 禁止截屏 → 隐藏敏感数字；
   *   ⑥ 系统防窥 —— 能不能用取决于机型与授权，放在可控项之后（否则用户先去戳它，戳不出结果）；
   *   ⑦ 说明脚注。
   * 更早的顺序是「头像显示在最上、状态垫底」：进页先给一个开关、再告诉他现状，等于倒着来。
   */
  @Builder
  cardShell() {
    Column() {
      this.statusBlock()
      this.avatarBlock()
      this.protectBlock()
      this.peepBlock()
      this.footNote()
    }
    .width('100%')
  }

  /** ② 头像：预览 + 「显示头像」开关（从「我的」搬进来的那一项；第二位＝一眼可见的信息暴露） */
  @Builder
  avatarBlock() {
    MaterialCard({
      cardRadius: 16,
      cardPadding: 14,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { bottom: 14 }
    }) {
      Row() {
        // 预览：照片 → 功能浏览模式演示头像 → 姓名首二字。关掉时画一个空心圈，
        // 让"关掉之后长什么样"一眼可见，比纯文字说明有效。
        //
        // ⚠ 几何尺寸（44×44 圆、虚线边框）必须挂在**外层 Stack** 上，不能挂在 Text 上：
        //   系统字体放大（无障碍/大字号）时 fp 会变大而 vp 不变，Text 自己带 width/height
        //   就会出现"字撑满盒子、圆角与虚线框被字顶开"的错位（2.10.25 报障的真因）。
        //   外层固定 44、内层只负责居中绘制，字再大也只会在圈里挤，不会改变版式。
        Stack({ alignContent: Alignment.Center }) {
          if (this.avatarOn) {
            if (this.photo.length > 0) {
              Image(AppState.photoDataUrl(this.photo))
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.Cover)
            } else if (JwApi.USE_MOCK) {
              Image($r('app.media.mock_avatar'))
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.Cover)
            } else {
              Text(AppState.avatarText())
                .fontSize(15)
                .fontWeight(this.fwMode === 'follow'
                  ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor(Theme.colorOf(this.themeColor))
                // 头像里是 1~2 个字：锁住缩放，放大字号时宁可字小也不要顶破圆
                .maxFontScale(1.15)
                .maxLines(1)
                .textAlign(TextAlign.Center)
                .width('100%')
            }
          } else {
            Text('—')
              .fontSize(15)
              .fontColor($r('app.color.text_secondary'))
              .maxFontScale(1.15)
              .maxLines(1)
              .textAlign(TextAlign.Center)
          }
        }
        .width(44)
        .height(44)
        .borderRadius(22)
        .backgroundColor(this.avatarOn ? $r('app.color.bg_chip') : Color.Transparent)
        .border({
          width: 1,
          color: $r('app.color.divider'),
          style: this.avatarOn ? BorderStyle.Solid : BorderStyle.Dashed
        })
        .clip(true)

        Column() {
          Text(T('头像显示'))
            .fontSize(15)
            .fontWeight(this.fwMode === 'follow'
              ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor($r('app.color.text_primary'))
            // 大字号下折行，不要硬裁成半行（原来 maxLines(1) 会切掉下半截）
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          Text(this.avatarOn ? T('「我的」页会显示上面的头像') : T('「我的」页只显示姓名与学号'))
            .fontSize(11)
            // 副标题是解释"开关在干什么"，不是装饰：11fp 下 tertiary(3.12) 会糊成一团
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .margin({ top: 2 })
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 12 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 4 })

      // 整行即开关由 SettingSwitchRow 保证（见 UiKit 注释：手写 Row+Blank+Toggle 必犯三错）
      SettingSwitchRow({
        title: T('显示头像'),
        subtitle: T('关掉后头像不占位置，只有姓名、学号与学院'),
        isOn: this.avatarOn,
        onChange: (isOn: boolean) => {
          this.avatarOn = isOn;
          // `@StorageLink` 已经把 AppStorage 一起改了（「我的」/首页立刻跟着变），这里只补落盘
          DataStore.put(DataStore.KEY_SHOW_AVATAR, isOn ? '1' : '0');
        }
      })
    }
  }

  /** ① 当前保护状态：进页先给结论（暴露了什么），再给四行明细 */
  @Builder
  statusBlock() {
    MaterialCard({
      cardRadius: 16,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { bottom: 14 }
    }) {
      Column() {
        // 头部：左边「标题 + 一句话结论」，右边状态胶囊。
        // 不用「N/4」当主角：数字得先被翻译（4 分之几算好？），一句话结论直接给答案。
        Row() {
          Column() {
            Text(T('当前保护状态'))
              .fontSize(13)
              .fontWeight(this.fwMode === 'follow'
                ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .maxLines(1)
            Text(this.statusHeadline())
              .fontSize(11)
              .lineHeight(16)
              // 结论是要读的信息，不是脚注：tertiary(3.12) 在 11fp 下基本看不见
              .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
              .width('100%')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 3 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          .margin({ right: 10 })

          Text(this.statusBadge())
            .fontSize(11)
            .fontColor(this.statusBadgeColor())
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(8)
            .backgroundColor($r('app.color.bg_chip'))
            // 徽标是固定小胶囊：锁缩放，大字号下宁可字小也别把圆角撑开
            .maxFontScale(1.2)
            .maxLines(1)
            .flexShrink(0)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)

        // 明细四行：状态点 + 名称 + 读数。
        // 刻意去掉行间 Divider —— 四行同构，点已经锚住行首，画线只会把卡切成一格一格。
        Row() {
          // 状态点：空 Column 当圆点（与 OfflineBar 同一写法，Row/Column 空节点给死尺寸是稳的）
          Column()
            .width(6)
            .height(6)
            .borderRadius(3)
            .backgroundColor(this.avatarOn ? $r('app.color.divider') : $r('app.color.state_success'))
            .margin({ right: 8, top: 5 })
          Text(T('头像'))
            .fontSize(12)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .layoutWeight(1)
            .maxLines(1)
          Text(this.avatarOn ? T('显示') : T('已隐藏'))
            .fontSize(12)
            .fontColor(this.avatarOn ? $r('app.color.text_secondary') : $r('app.color.state_success'))
            // 右侧读数：限宽 + 锁缩放；左侧标签 layoutWeight(1) 先让位，值绝不被挤出卡片
            .maxFontScale(1.2)
            .maxLines(1)
            .constraintSize({ maxWidth: '56%' })
            .textAlign(TextAlign.End)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .padding({ top: 6, bottom: 6 })

        Row() {
          // 状态点：空 Column 当圆点（与 OfflineBar 同一写法，Row/Column 空节点给死尺寸是稳的）
          Column()
            .width(6)
            .height(6)
            .borderRadius(3)
            .backgroundColor(this.shieldOn ? $r('app.color.state_success') : $r('app.color.divider'))
            .margin({ right: 8, top: 5 })
          Text(T('离开回来遮挡'))
            .fontSize(12)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .layoutWeight(1)
            .maxLines(1)
          Text(this.shieldOn ? (this.awayMs <= 0 ? T('立即') : PrivacyShield.awayLabel(this.awayMs)) : T('已关闭'))
            .fontSize(12)
            .fontColor(this.shieldOn ? $r('app.color.state_success') : $r('app.color.text_secondary'))
            .maxFontScale(1.2)
            .maxLines(1)
            .constraintSize({ maxWidth: '56%' })
            .textAlign(TextAlign.End)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .padding({ top: 6, bottom: 6 })

        Row() {
          // 状态点：空 Column 当圆点（与 OfflineBar 同一写法，Row/Column 空节点给死尺寸是稳的）
          Column()
            .width(6)
            .height(6)
            .borderRadius(3)
            .backgroundColor(this.shotOn && this.shotActive
              ? $r('app.color.state_success') : $r('app.color.divider'))
            .margin({ right: 8, top: 5 })
          Text(T('截屏与任务预览'))
            .fontSize(12)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .layoutWeight(1)
            .maxLines(1)
          Text(this.shotOn ? (this.shotActive ? T('已禁止') : T('本机不支持')) : T('允许'))
            .fontSize(12)
            .fontColor(this.shotOn && this.shotActive
              ? $r('app.color.state_success') : $r('app.color.text_secondary'))
            .maxFontScale(1.2)
            .maxLines(1)
            .constraintSize({ maxWidth: '56%' })
            .textAlign(TextAlign.End)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .padding({ top: 6, bottom: 6 })

        Row() {
          // 状态点：空 Column 当圆点（与 OfflineBar 同一写法，Row/Column 空节点给死尺寸是稳的）
          Column()
            .width(6)
            .height(6)
            .borderRadius(3)
            .backgroundColor(this.maskOn ? $r('app.color.state_success') : $r('app.color.divider'))
            .margin({ right: 8, top: 5 })
          Text(T('敏感数字'))
            .fontSize(12)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .layoutWeight(1)
            .maxLines(1)
          Text(this.maskOn ? T('已打码') : T('明文显示'))
            .fontSize(12)
            .fontColor(this.maskOn ? $r('app.color.state_success') : $r('app.color.text_secondary'))
            .maxFontScale(1.2)
            .maxLines(1)
            .constraintSize({ maxWidth: '56%' })
            .textAlign(TextAlign.End)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .padding({ top: 6, bottom: 6 })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 8 })
      .alignItems(HorizontalAlign.Start)
    }
  }

  /** ③④⑤ 三个开关 + 阈值（按防护强度排：遮挡 → 截屏 → 敏感数字） */
  @Builder
  protectBlock() {
    MaterialCard({
      cardRadius: 16,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { bottom: 14 }
    }) {
      // ⚠ MaterialCard 的 cardPadding 默认是 0：不给内边距，行内容会直接顶到卡片圆角上，
      //   大字号时文字看起来"溢出卡片"（2.10.25 报障）。这里统一 14，与头像卡同口径；
      //   Divider 跟着内缩，视觉上是"内容在卡里"，不是"文字贴边"。
      Column() {
        // ③ 离开时自动遮挡
        SettingSwitchRow({
          title: T('离开时自动遮挡'),
          subtitle: this.awaySummary(),
          isOn: this.shieldOn,
          onChange: (isOn: boolean) => {
            // 先回写界面（开关手感要跟手），再落盘并把结果同步回来
            this.shieldOn = isOn;
            PrivacyShield.setShield(isOn).then(() => {
              this.shieldOn = PrivacyShield.shieldOn();
            }).catch(() => {
            });
            LogStore.log('隐私', '设置', isOn ? '开启自动遮挡' : '关闭自动遮挡', '');
          }
        })
        Divider().color($r('app.color.divider'))

        // ② 遮挡阈值：只在遮挡开启时可选
        Column() {
          Text(T('遮挡触发时机'))
            .fontSize(12)
            // 标题始终二级；"不可选"用胶囊自身的 disabled 底色表达，不靠把标题调灰到 3.12
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .width('100%')
            .maxLines(1)
          // ⚠ 必须 Flex + wrap，不能 Row：4 枚胶囊（立即/30 秒/1 分钟/5 分钟）总宽约 300vp，
          //   手机卡片内宽只剩 280 出头，Row 不换行 ⇒ 最右那枚被裁掉半个字（"错位"的来源之一）。
          //   子项 flexShrink(0)：遇到窄屏宁可换行，也不要把胶囊压扁到文字折行。
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(PrivacyShield.AWAY_OPTIONS, (ms: number) => {
              Text(T(PrivacyShield.awayLabel(ms)))
                .fontSize(12)
                // 选中态是「主题色实底 + 文字」：主题色可由用户改成任意 hex（如 #FFEE00），
                // 写死 '#FFFFFF' 一旦撞上浅色主题色就直接糊掉 → 必须走 onColor()
                .fontColor(!this.shieldOn
                  ? $r('app.color.text_tertiary')
                  : (this.awayMs === ms
                    ? Theme.onColor(Theme.colorOf(this.themeColor))
                    : $r('app.color.text_secondary')))
                .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                .borderRadius(12)
                .backgroundColor(!this.shieldOn
                  ? $r('app.color.bg_chip')
                  : (this.awayMs === ms ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip')))
                .margin({ right: 8, top: 8 })
                .flexShrink(0)
                // 胶囊宽度由内容决定：锁缩放，否则大字号下四枚会挤成一列、把卡撑高
                .maxFontScale(1.2)
                .maxLines(1)
                .onClick(() => {
                  if (!this.shieldOn) {
                    return;
                  }
                  this.awayMs = ms;
                  PrivacyShield.setAwayMs(ms);
                })
            }, (ms: number) => `away_${ms}`)
          }
          .width('100%')

          Text(T('「立即」适合经常把手机借给别人的场景；「5 分钟」适合频繁切应用时不想被反复遮挡'))
            .fontSize(11)
            .lineHeight(17)
            // 这行是"该选哪一个"的说明，属于要读的内容；tertiary + 10fp 在真机上基本看不见
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .width('100%')
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 8 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ top: 10, bottom: 12 })

        Divider().color($r('app.color.divider'))

        // ④ 禁止截屏与任务预览
        SettingSwitchRow({
          title: T('禁止截屏与任务预览'),
          subtitle: this.shotSummary(),
          isOn: this.shotOn,
          onChange: (isOn: boolean) => {
            this.shotOn = isOn;
            PrivacyShield.setShotMode(isOn).then((ok: boolean) => {
              // 系统不认（PC 浮动窗口 / 老设备）→ 提示，但**不回退开关**：
              // 回退会让用户以为是自己没点到，实际是设备不支持
              if (isOn && !ok) {
                // 走统一提示：裸 showToast 的时长/字号与别处不一致，且失败文案口径散落在各页
                Notify.warn(this.getUIContext(), T('本机不支持禁止截屏'));
              }
            }).catch(() => {
            });
            LogStore.log('隐私', '设置', isOn ? '开启截屏保护' : '关闭截屏保护', '');
          }
        })
        Divider().color($r('app.color.divider'))

        // ⑤ 隐藏敏感数字
        SettingSwitchRow({
          title: T('隐藏敏感数字'),
          subtitle: T('GPA、学分、余额、学号等数字显示为马赛克'),
          isOn: this.maskOn,
          onChange: (isOn: boolean) => {
            this.maskOn = isOn;
            PrivacyShield.setMaskNumbers(isOn);
          }
        })
      }
      .width('100%')
      .padding({ left: 14, right: 14 })
    }
  }

  /** ⑥ 系统防窥（DLP）：能点进去拉起系统设置，状态如实反映"能不能用" */
  @Builder
  peepBlock() {
    MaterialCard({
      cardRadius: 16,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { bottom: 14 }
    }) {
      Row() {
        Column() {
          Text(T('系统防窥（DLP）'))
            .fontSize(15)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
          Text(T('旁人正在看屏幕时由系统动态模糊，需要机型支持与人脸防窥开关'))
            .fontSize(11)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .margin({ top: 2 })
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ right: 10 })

        Text(this.peepText())
          .fontSize(12)
          .fontColor(this.peepCap === 1
            ? $r('app.color.state_success') : $r('app.color.text_secondary'))
          .maxLines(1)
        // 用矢量箭头，不用字符 '›'：字符箭头依赖字体，缺字时变成方块、不同字体下还会错位
        Image($r('app.media.chevron_right'))
          .width(13)
          .height(13)
          .fillColor($r('app.color.text_secondary'))
          .margin({ left: 6 })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 13, bottom: 13 })
      .alignItems(VerticalAlign.Center)
      // 点击挂在内容行上，不用 cardOnClick：卡片级别的点击会和材质层的按压反馈抢手势
      .onClick(() => {
        this.onPeepTap();
      })
    }
  }

  @Builder
  footNote() {
    Text(T('说明：以上保护只作用于本应用。系统防窥需机型支持、系统防窥开关开启、且本应用已获授权，三者任一不满足时状态处会如实标注，不会假装已开启。'))
      .fontSize(11)
      .lineHeight(18)
      // 脚注也要能读：10fp + tertiary 是最容易"看起来像没渲染"的组合
      .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
      .width('100%')
      // 脚注允许折行到底，但仍限一档缩放：无限放大时整个页面只剩这段说明
      .maxFontScale(1.4)
      .margin({ top: 2 })
  }

  build() {
    // 作为二级页由 Navigation 承载：根节点必须是 NavDestination（`hideTitleBar` / `onShown`
    // 都是它的属性，挂在 Stack 上会编译报属性不存在）
    NavDestination() {
      Stack({ alignContent: Alignment.TopStart }) {
        WallpaperFill()
        Scroll() {
          Column() {
            // 悬浮顶栏让位
            Column()
              .width('100%')
              .height(this.topSpacer())

            this.cardShell()

            Column()
              .width('100%')
              .height(this.bottomSpacer())
          }
          .width('100%')
          .padding({ left: this.sidePad(), right: this.sidePad() })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .align(Alignment.Top)
        .onScroll((_x: number, offY: number) => {
          // 第一参是本帧位移量（不是绝对位置），见 NavImmersive 约定
          NavImmersive.onScrollStep(offY);
        })
        .onScrollStop(() => {
          NavImmersive.onScrollStop();
        })
        .onReachStart(() => {
          NavImmersive.revealFromEdge();
        })

        ImmersiveShift({ shiftH: this.topSpacer(), shiftZ: 2 }) {
          PageHeader({
            title: T('页面保护'),
            showBack: true,
            onBack: () => {
              AppState.stack.pop();
            }
          })
        }
      }
      .width('100%')
      .height('100%')
      // 兜底底色：壁纸组件异常时整页也不至于透明成"空白"
      .backgroundColor($r('app.color.bg_page'))
    }
    .hideTitleBar(true)
    .backgroundColor($r('app.color.bg_page'))
    // 从系统设置返回后，系统侧状态可能已变（防窥被打开 / 隐私模式被重置）
    .onShown(() => {
      this.reload();
    })
  }
}
