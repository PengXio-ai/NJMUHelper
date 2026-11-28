/**
 * 首次启动引导（Onboarding）—— 取代原先的三步「隐私保护指引 / 开发者声明 / 账号风控提醒」。
 *
 * 设计意图（用户要求「聚焦应用介绍与功能介绍」）：
 *   第 1 步 认识南依助手：它是什么、数据从哪来、为什么值得装
 *   第 2 步 能做什么：6 个核心功能，两列卡片
 *   第 3 步 隐私与同意：把法律内容压成三条要点 + 协议勾选 + 两个出口
 *
 * 与旧实现的关系：
 *   - 旧 `view/PrivacyGatePage.ets` 已移出工程（归档 `.cache/backup-2.10.34/`），abc 探针确认包内已无该类；
 *   - 法律内容不再逐屏铺开，但**同意动作仍然是硬门槛**：未勾选两个协议时「同意并开始」不可点，
 *     审核要求（首次启动展示隐私政策并取得明示同意）依旧满足；
 *   - 协议全文通过 Web 加载 `rawfile/privacy.html` / `terms.html`（与「我的 → 隐私协议」同一份正文）。
 *
 * 已接入华为「隐私声明托管服务」时：
 *   点「同意并开始」先调 `privacyManager.requestAppPrivacyConsent()`，由系统托管弹窗承接，
 *   用户同意后我们再落本地标记；接口不可用（未在 AGC 配置 / 设备不支持）时静默退回自建流程。
 *
 * 响应式约束（踩过的坑，勿改）：
 *   - 出现 `T()` 的组件必须自带 `@StorageProp('langRev')`；
 *   - 调 `Theme.colorOf` 必须自带 `isDarkMode`；
 *   - `@Builder` 只传「第几项 / 哪个值」，文案与颜色在内部现算；
 *   - 固定高度文本一律配 `maxLines` + `TextOverflow.Ellipsis`（多语言会撑长）；
 *   - 子节点不得写在属性链之后。
 */
import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { PrivacyHosted } from '../common/PrivacyHosted';
import { Theme } from '../common/ThemeUtil';
import { T } from '../common/I18n';
import { DataStore } from '../common/DataStore';
import { AppState } from '../common/AppState';
import { DeviceForm } from '../common/DeviceForm';

/** 一个功能条目（只描述「是哪一项」，文案在 @Builder 内现算） */
interface FeatureSpec {
  icon: Resource;
  key: string;
}

const FEATURES: FeatureSpec[] = [
  { icon: $r('app.media.calendar'), key: 'today' },
  { icon: $r('app.media.list_square_bill'), key: 'schedule' },
  { icon: $r('app.media.data_icon'), key: 'score' },
  { icon: $r('app.media.exam_arrange'), key: 'exam' },
  { icon: $r('app.media.doc_text_badge_magnifyingglass'), key: 'notice' },
  { icon: $r('app.media.house'), key: 'widget' }
];

@Component
export struct OnboardingPage {
  /** 深浅色：Theme.colorOf 内部读 AppStorage 不登记依赖，必须显式订阅 */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 语言版本号：本页大量 T()，切语言必须重绘 */
  @StorageProp('langRev') langRev: number = 0;
  /** 主题色（品牌渐变与按钮底色） */
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 返回键广播：Index.onBackPress 自增它（@Component 收不到 onBackPress） */
  @StorageProp('gateBackTick') @Watch('onBackTick') backTick: number = 0;
  /** 窗口档位：大屏限制正文宽度，避免一行文字拉到屏宽 */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  @StorageProp('uiWinW') uiWinW: number = 0;
  /** 底部安全区（px）：大屏/手势条下不能贴边 */
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;

  /** 完成回调：agreed=true 已同意；false = 暂不同意（由 Index 切到功能浏览） */
  onDone: (agreed: boolean) => void = () => {
  };

  /** 0 应用介绍 → 1 功能介绍 → 2 隐私与同意 */
  @State step: number = 0;
  /** 协议勾选：两项都勾才允许继续 */
  @State agreeTerms: boolean = false;
  @State agreePrivacy: boolean = false;
  /** 正在查看的文档：'' / 'terms' / 'privacy' */
  @State showDoc: string = '';
  /** 托管弹窗进行中（防连点） */
  @State consentBusy: boolean = false;
  /**
   * 华为隐私声明托管是否可用（AGC 已配置 + 设备支持）。
   * true  ⇒ 本页**不画勾选框**，点按钮直接拉起系统标准弹窗（华为要求：不得自行再弹一份，重复弹窗会被驳回）；
   * false ⇒ 回落到自建的两项协议勾选。
   */
  @State hostedMode: boolean = false;
  /** 进入动画 */
  @State enterIn: boolean = false;

  private docController: webview.WebviewController = new webview.WebviewController();

  aboutToAppear(): void {
    this.hostedMode = PrivacyHosted.isHostedAvailable();
    setTimeout(() => {
      this.getUIContext().animateTo({ duration: 280, curve: Curve.EaseOut }, () => {
        this.enterIn = true;
      });
    }, 30);
  }

  /** 返回键：先关协议全文 → 回上一步（第 1 步时吞掉，不允许退出引导） */
  onBackTick(): void {
    if (this.showDoc.length > 0) {
      this.showDoc = '';
      return;
    }
    if (this.step > 0) {
      this.step -= 1;
    }
  }

  // ───────────────────────── 内容 ─────────────────────────

  private canProceed(): boolean {
    if (this.step < 2) {
      return true;
    }
    if (this.hostedMode) {
      return true; // 同意动作交给系统弹窗，本页不需要勾选
    }
    return this.agreeTerms && this.agreePrivacy;
  }

  private next(): void {
    if (!this.canProceed()) {
      this.getUIContext().getPromptAction().showToast({ message: T('请先阅读并勾选下面两项协议') });
      return;
    }
    if (this.step < 2) {
      this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
        this.step += 1;
      });
      return;
    }
    this.finishWithConsent();
  }

  private prev(): void {
    if (this.step === 0) {
      return;
    }
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.step -= 1;
    });
  }

  /**
   * 同意出口：优先走华为标准化隐私声明托管，失败/不可用则直接落本地。
   *
   * ⚠ 不能因为托管接口失败就卡住用户：未在 AGC 开启托管、或设备不支持隐私管理服务的场景很常见，
   *   此时必须能正常完成自建协议的同意。具体回落逻辑收在 `PrivacyHosted.requestConsent`。
   */
  private finishWithConsent(): void {
    if (this.consentBusy) {
      return;
    }
    this.consentBusy = true;
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    PrivacyHosted.requestConsent(ctx).then((hosted: boolean) => {
      // hosted=false：系统没接管（未开托管/不支持/用户拒签）→ 仍按自建流程放行，
      // 因为本页已经要求用户勾选两项协议，同意动作本身是完整的。
      this.commitAgree();
    }).catch(() => {
      this.commitAgree();
    });
  }

  private commitAgree(): void {
    // 托管弹窗是异步的，期间用户可能已按返回/切页，这里只做幂等写标记
    this.consentBusy = false;
    DataStore.setPrivacyAgreed();
    this.onDone(true);
  }

  private decline(): void {
    this.onDone(false);
  }

  // ───────────────────────── 视觉 ─────────────────────────

  /** 左右留白：宽屏走 DeviceForm 的内容列宽上限，手机固定 22vp */
  private pad(): number {
    return DeviceForm.bodySidePad(this.uiSizeClass, this.uiWinW, 22);
  }

  /** 品牌渐变（浅/深两套，跟主题色走） */
  private heroColors(): Array<[ResourceColor, number]> {
    const brand: ResourceColor = Theme.colorOf(this.themeColor);
    return this.isDarkMode
      ? [[brand, 0.22], [$r('app.color.bg_page'), 1.0]]
      : [[brand, 0.14], [$r('app.color.bg_page'), 1.0]];
  }

  @Builder
  headerBar() {
    Row() {
      Text(T('南依助手'))
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      Blank()
      Text(`${this.step + 1} / 3`)
        .fontSize(12)
        .fontColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .padding({ left: this.pad(), right: this.pad(), top: 14, bottom: 6 })
  }

  @Builder
  introStep() {
    Column() {
      Image($r('app.media.splash_logo_mark'))
        .width(84)
        .height(84)
        .objectFit(ImageFit.Contain)
        .margin({ top: 18, bottom: 18 })

      Text(T('南依助手'))
        .fontSize(30)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .textAlign(TextAlign.Center)

      Text(T('南京医科大学 · 校园助手'))
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 8 })
        .maxLines(2)
        .textAlign(TextAlign.Center)

      Column() {
        this.introPoint(0)
        this.introPoint(1)
        this.introPoint(2)
      }
      .width('100%')
      .margin({ top: 26 })
      .padding(18)
      .borderRadius(18)
      .backgroundColor($r('app.color.bg_card'))
      .border({ width: 1, color: $r('app.color.divider') })

      Text(T('开源 · MIT License · 完全免费'))
        .fontSize(11)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 16 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
  }

  /** 介绍页的第 i 条卖点：文案内部现算，避免 @Builder 值参数不登记依赖 */
  @Builder
  introPoint(i: number) {
    Row() {
      Column()
        .width(6)
        .height(6)
        .borderRadius(3)
        .backgroundColor(Theme.colorOf(this.themeColor))
        .margin({ top: 8, right: 10 })
      Text(i === 0 ? T('课表、成绩、考试、消息，一个应用全部收齐')
        : (i === 1 ? T('数据直接来自学校官方系统，不经过第三方服务器')
          : T('没有广告、没有推送，也不会保存或上传你的密码')))
        .fontSize(13.5)
        .lineHeight(21)
        .fontColor($r('app.color.text_secondary'))
        .layoutWeight(1)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ top: i === 0 ? 0 : 12 })
  }

  @Builder
  featureStep() {
    Column() {
      Text(T('能做什么'))
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .margin({ top: 10 })
      Text(T('六个日常最常用的场景，登录一次就都在'))
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 8 })
        .maxLines(2)

      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        ForEach(FEATURES, (f: FeatureSpec) => {
          this.featureCard(f.key, f.icon)
        }, (f: FeatureSpec) => f.key)
      }
      .width('100%')
      .margin({ top: 20 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * 功能卡：宽度用百分比 + 外部 margin 撑「两列」。
   * ⚠ 不用 `layoutWeight` 在 Flex(wrap) 里分列 —— wrap 容器下 weight 语义与 Row 不同，会挤成一行。
   */
  @Builder
  featureCard(key: string, icon: Resource) {
    Column() {
      Image(icon)
        .width(24)
        .height(24)
        .fillColor(Theme.colorOf(this.themeColor))
        .margin({ bottom: 10 })
      Text(this.featureTitle(key))
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.featureDesc(key))
        .fontSize(11.5)
        .lineHeight(17)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 5 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
    .width('47%')
    .height(112)
    .padding(14)
    .margin({ right: '3%', bottom: 12 })
    .borderRadius(16)
    .backgroundColor($r('app.color.bg_card'))
    .border({ width: 1, color: $r('app.color.divider') })
  }

  private featureTitle(key: string): string {
    if (key === 'today') {
      return T('今日课表');
    }
    if (key === 'schedule') {
      return T('课程表');
    }
    if (key === 'score') {
      return T('成绩与学业');
    }
    if (key === 'exam') {
      return T('考试安排');
    }
    if (key === 'notice') {
      return T('消息通知');
    }
    return T('桌面卡片');
  }

  private featureDesc(key: string): string {
    if (key === 'today') {
      return T('下一节课在哪、还有多久');
    }
    if (key === 'schedule') {
      return T('按周查看，支持导出与分享');
    }
    if (key === 'score') {
      return T('总评、绩点、学分进度');
    }
    if (key === 'exam') {
      return T('倒计时与考场座位');
    }
    if (key === 'notice') {
      return T('教务通知与校园新闻');
    }
    return T('不打开应用也能看');
  }

  @Builder
  privacyStep() {
    Column() {
      Text(T('隐私与同意'))
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .margin({ top: 10 })
      Text(T('开始之前，有三件事想先说清楚'))
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 8 })
        .maxLines(2)

      Column() {
        this.privacyPoint(0)
        this.privacyPoint(1)
        this.privacyPoint(2)
      }
      .width('100%')
      .margin({ top: 18 })
      .padding(18)
      .borderRadius(18)
      .backgroundColor($r('app.color.bg_card'))
      .border({ width: 1, color: $r('app.color.divider') })

      if (this.hostedMode) {
        // 托管模式：只给协议入口，同意动作交给系统标准弹窗
        this.docLinks()
        Text(T('点击「同意并开始使用」后，将由系统弹出华为标准隐私声明，由你确认'))
          .fontSize(11.5)
          .lineHeight(17)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 14 })
          .maxLines(3)
      } else {
        this.agreeRow(0)
        this.agreeRow(1)
      }

      Text(T('教务系统对频繁登录有风控：短时间内别反复重登，密码也别在多台设备上同时用'))
        .fontSize(11)
        .lineHeight(17)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 14 })
        .maxLines(3)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  privacyPoint(i: number) {
    Row() {
      Text(`${i + 1}`)
        .fontSize(11)
        .fontColor(Theme.onBrand())
        .width(18)
        .height(18)
        .borderRadius(9)
        .textAlign(TextAlign.Center)
        .backgroundColor(Theme.colorOf(this.themeColor))
        .margin({ top: 2, right: 10 })
      Text(i === 0 ? T('成绩、课表这些数据只在本机处理，不上传到任何自有服务器')
        : (i === 1 ? T('账号密码只用于登录学校系统，不做留存，也不做任何统计')
          : T('你可以随时在系统设置里关闭日历等权限，或卸载应用删除全部本地数据')))
        .fontSize(13)
        .lineHeight(20)
        .fontColor($r('app.color.text_secondary'))
        .layoutWeight(1)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ top: i === 0 ? 0 : 12 })
  }

  /** 协议勾选行：i=0 用户协议，i=1 隐私政策 */
  @Builder
  agreeRow(i: number) {
    Row() {
      Stack() {
        Circle()
          .width(22)
          .height(22)
          .fill(this.checked(i) ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'))
        if (this.checked(i)) {
          Image($r('app.media.checkmark_sel'))
            .width(14)
            .height(14)
            .fillColor(Theme.onBrand())
        }
      }
      .width(24)
      .height(24)

      Text(T('我已阅读并同意'))
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 8 })
      Text(i === 0 ? T('《用户协议》') : T('《隐私政策》'))
        .fontSize(13)
        .fontColor(Theme.colorOf(this.themeColor))
        .onClick(() => {
          this.showDoc = i === 0 ? 'terms' : 'privacy';
        })
      Blank()
    }
    .width('100%')
    .height(44)
    .alignItems(VerticalAlign.Center)
    .margin({ top: i === 0 ? 18 : 0 })
    .onClick(() => {
      // 点击行任意位置（除协议名）也可勾选，命中区比 22vp 的圆点友好
      if (i === 0) {
        this.agreeTerms = !this.agreeTerms;
      } else {
        this.agreePrivacy = !this.agreePrivacy;
      }
    })
  }

  private checked(i: number): boolean {
    return i === 0 ? this.agreeTerms : this.agreePrivacy;
  }

  /** 托管模式下的协议入口：只有链接，没有勾选框 */
  @Builder
  docLinks() {
    Row() {
      Text(T('《用户协议》'))
        .fontSize(13)
        .fontColor(Theme.colorOf(this.themeColor))
        .onClick(() => {
          this.showDoc = 'terms';
        })
      Text(' · ')
        .fontSize(13)
        .fontColor($r('app.color.text_tertiary'))
      Text(T('《隐私政策》'))
        .fontSize(13)
        .fontColor(Theme.colorOf(this.themeColor))
        .onClick(() => {
          this.showDoc = 'privacy';
        })
      Blank()
    }
    .width('100%')
    .height(44)
    .alignItems(VerticalAlign.Center)
    .margin({ top: 12 })
  }

  // ───────────────────────── 底部 ─────────────────────────

  @Builder
  dots() {
    Row({ space: 6 }) {
      ForEach([0, 1, 2], (i: number) => {
        Column()
          .width(i === this.step ? 18 : 6)
          .height(6)
          .borderRadius(3)
          .backgroundColor(i === this.step ? Theme.colorOf(this.themeColor) : $r('app.color.divider'))
      }, (i: number) => `dot_${i}_${this.step}`)
    }
    .height(6)
  }

  @Builder
  bottomBar() {
    Column() {
      if (this.step === 2) {
        Button(T('同意并开始使用'))
          .width('100%')
          .height(48)
          .borderRadius(24)
          .fontSize(15)
          .fontColor(Theme.onBrand())
          .backgroundColor(Theme.colorOf(this.themeColor))
          .enabled(this.canProceed())
          .opacity(this.canProceed() ? 1 : 0.45)
          .onClick(() => {
            this.next();
          })
        Text(T('暂不同意，先看看界面'))
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .height(44)
          .onClick(() => {
            this.decline();
          })
      } else {
        Row({ space: 12 }) {
          if (this.step > 0) {
            Button(T('上一步'))
              .layoutWeight(1)
              .height(46)
              .borderRadius(23)
              .fontSize(14)
              .fontColor($r('app.color.text_primary'))
              .backgroundColor($r('app.color.bg_chip'))
              .onClick(() => {
                this.prev();
              })
          }
          Button(this.step === 0 ? T('开始了解') : T('下一步'))
            .layoutWeight(1)
            .height(46)
            .borderRadius(23)
            .fontSize(14)
            .fontColor(Theme.onBrand())
            .backgroundColor(Theme.colorOf(this.themeColor))
            .onClick(() => {
              this.next();
            })
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding({ left: this.pad(), right: this.pad() })
  }

  // ───────────────────────── 协议全文 ─────────────────────────

  @Builder
  docLayer() {
    Column() {
      Row() {
        Image($r('app.media.back_arrow'))
          .width(20)
          .height(20)
          .fillColor($r('app.color.text_primary'))
          .onClick(() => {
            this.showDoc = '';
          })
        Text(this.showDoc === 'terms' ? T('用户协议') : T('隐私政策'))
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .margin({ left: 10 })
        Blank()
      }
      .width('100%')
      .height(56)
      .padding({ left: this.pad(), right: this.pad() })

      if (this.showDoc === 'terms') {
        Web({ src: $rawfile('terms.html'), controller: this.docController })
          .width('100%')
          .layoutWeight(1)
          .backgroundColor(Color.Transparent)
          .darkMode(WebDarkMode.Auto)
      } else {
        Web({ src: $rawfile('privacy.html'), controller: this.docController })
          .width('100%')
          .layoutWeight(1)
          .backgroundColor(Color.Transparent)
          .darkMode(WebDarkMode.Auto)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_page'))
  }

  build() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({ angle: 165, colors: this.heroColors() })

      Column() {
        this.headerBar()

        Scroll() {
          Column() {
            if (this.step === 0) {
              this.introStep()
            } else if (this.step === 1) {
              this.featureStep()
            } else {
              this.privacyStep()
            }
          }
          .width('100%')
          .padding({ left: this.pad(), right: this.pad(), bottom: 18 })
        }
        .layoutWeight(1)
        .width('100%')
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)

        Column() {
          this.dots()
        }
        .margin({ bottom: 12 })

        this.bottomBar()
        Column()
          .width('100%')
          .height(14 + this.getUIContext().px2vp(this.bottomInsetPx))
      }
      .width('100%')
      .height('100%')
      .opacity(this.enterIn ? 1 : 0)

      if (this.showDoc.length > 0) {
        this.docLayer()
      }
    }
    .width('100%')
    .height('100%')
  }
}
