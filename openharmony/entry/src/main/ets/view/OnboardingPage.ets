/**
 * 首次启动引导（Onboarding）—— 两步：认识南依助手 → 能做什么。
 *
 * 为什么从三步改成两步（2026-11-21，用户要求）：
 *   原第 3 步「隐私与同意」与系统隐私弹窗**职责重复**：接入华为标准化隐私声明托管后，
 *   系统在首次启动时自己会弹标准弹窗并承接同意，我们再单独占一屏讲隐私 + 画勾选框，
 *   既违反「请勿在应用中自行实现弹窗展示隐私声明」（AGC 曾因此驳回），也让用户在
 *   系统弹窗与我们这一屏之间来回看两遍同样的内容。**这一屏整段删掉。**
 *
 * 但合规红线没有变：**未接托管时，用户必须在应用内有一个明确的同意入口**，
 *   否则「同意隐私政策前不得联网/收集」这条没有落地载体。所以勾选框没有随之消失，
 *   而是**下移到第 2 步底部**（只在未接托管 + 首次启动时出现），并成为主按钮的启用条件。
 *
 * 两步的分工：
 *   第 1 步 认识南依助手：它是什么、数据从哪来、谁做的（含"非学校官方应用"声明）
 *   第 2 步 能做什么：**真实界面截图**（5 张，来自应用市场宣传图素材）+ 一句说明；
 *          未接托管时底部追加两项协议勾选。
 *
 * 两种进入方式（`review` 区分）：
 *   - 首次启动（review=false）：Index 的覆盖层调用；未接托管时第 2 步是**同意硬门槛**。
 *   - 再次查看（review=true）：从「我的 → 关于应用 → 重看新手引导」进入，纯浏览：
 *     不写任何标记、不需要勾选，只给协议入口 + 一句「你已经同意过」，底部按钮为「完成」。
 *
 * 可读性口径（勿随手改小）：
 *   - 类型阶：标题 26 Bold / 卡片标题 16 Medium / 正文 14 行高 22 / 说明 12.5 行高 18；
 *   - 正文一律 `text_secondary`。**不用 `text_tertiary`**：浅色下它在白卡上只有 3.53:1、
 *     在页面底色上 3.31:1，达不到 WCAG AA 的 4.5:1；`text_secondary` 是 5.81 / 5.44；
 *   - 间距阶 4 / 8 / 12 / 16 / 18 / 24，同类元素纵向间距一致（不按视觉随手填）。
 *
 * 截图素材（`resources/base/media/onboard_shot_*.png`）：
 *   由 `tools/oneoff/gen_onboarding_shots.py` 从 `南依助手poster/.../src/phone` 裁切缩放而来，
 *   720×450（16:10）。⚠ 那批源图里姓名/学号已做过脱敏模糊，裁切起点必须避开该区域，
 *   否则会露出一块脏灰。改图请改脚本重跑，不要手工替换单张。
 *
 * 响应式约束（踩过的坑，勿改）：
 *   - 出现 `T()` 的组件必须自带 `@StorageProp('langRev')`；
 *   - 调 `Theme.colorOf` 必须自带 `isDarkMode`；
 *   - `@Builder` 只传「第几项 / 哪个值」，文案与颜色在内部现算；
 *   - 固定高度文本一律配 `maxLines` + `TextOverflow.Ellipsis`（多语言会撑长）；
 *   - 子节点不得写在属性链之后；
 *   - `ForEach` 的 key 必须含 `langRev`（否则切语言不重绘卡片文案）。
 */
import { webview } from '@kit.ArkWeb';
import { PrivacyHosted } from '../common/PrivacyHosted';
import { Theme } from '../common/ThemeUtil';
import { T } from '../common/I18n';
import { DataStore } from '../common/DataStore';
import { DeviceForm } from '../common/DeviceForm';

/** 一个功能条目（只描述「是哪一项」，文案在 @Builder 内现算） */
interface FeatureSpec {
  shot: Resource;
  key: string;
}

/**
 * 5 项功能，与 5 张界面截图一一对应。
 * ⚠ 顺序与 `gen_onboarding_shots.py` 的 MAP 顺序一致（首页 → 课表 → 学业 → 资讯 → 我的）。
 */
const FEATURES: FeatureSpec[] = [
  { shot: $r('app.media.onboard_shot_today'), key: 'today' },
  { shot: $r('app.media.onboard_shot_schedule'), key: 'schedule' },
  { shot: $r('app.media.onboard_shot_academic'), key: 'academic' },
  { shot: $r('app.media.onboard_shot_notice'), key: 'notice' },
  { shot: $r('app.media.onboard_shot_mine'), key: 'mine' }
];

/** 类型阶（vp）：全页只从这里取值，避免各处 13 / 13.5 / 14 混着写 */
const FS_HERO: number = 30;
const FS_TITLE: number = 26;
const FS_CARD_TITLE: number = 16;
const FS_BODY: number = 14;
const FS_CAPTION: number = 12.5;
const LH_BODY: number = 22;
const LH_CAPTION: number = 18;

@Component
export struct OnboardingPage {
  /** 深浅色：Theme.colorOf 内部读 AppStorage 不登记依赖，必须显式订阅 */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 语言版本号：本页大量 T()，切语言必须重绘 */
  @StorageProp('langRev') langRev: number = 0;
  /** 主题色（品牌渐变与按钮底色） */
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 返回键广播：Index / AboutPage 自增它（@Component 收不到 onBackPress） */
  @StorageProp('gateBackTick') @Watch('onBackTick') backTick: number = 0;
  /** 窗口档位：大屏限制正文宽度 / 功能卡两列 */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  @StorageProp('uiWinW') uiWinW: number = 0;
  /** 底部安全区（px）：大屏/手势条下不能贴边 */
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;

  /** 完成回调：agreed=true 已同意；false = 暂不同意（由 Index 关掉引导层） */
  onDone: (agreed: boolean) => void = () => {
  };
  /** 关闭回调：仅 review=true 时使用（从「关于应用」进入的再次查看） */
  onClose: () => void = () => {
  };
  /** true = 再次查看模式：纯浏览，不写同意标记、不需要勾选 */
  review: boolean = false;

  /** 0 应用介绍 → 1 功能介绍（原第 3 步「隐私与同意」已删除） */
  @State step: number = 0;
  /** 协议勾选：两项都勾才允许继续（仅非托管、非复查模式） */
  @State agreeTerms: boolean = false;
  @State agreePrivacy: boolean = false;
  /** 正在查看的文档：'' / 'terms' / 'privacy' */
  @State showDoc: string = '';
  /** 提交中（防连点） */
  @State consentBusy: boolean = false;
  /**
   * 华为隐私声明托管是否**真正接管**了同意动作（官方判定：`getAppPrivacyMgmtInfo().type === FULL_MODE`）。
   *
   * ⚠ hosted=true ⇒ 本页**一个同意控件都不给**（勾选框、同意按钮、主动拉起的弹窗全部不出现），
   *   同意动作全部由系统弹窗承接；这是 AGC「应用出现两个隐私弹窗」驳回的直接整改要求。
   */
  @State hostedMode: boolean = false;
  /** 进入动画 */
  @State enterIn: boolean = false;

  private docController: webview.WebviewController = new webview.WebviewController();

  aboutToAppear(): void {
    // 复查模式不需要知道托管是否可用：它只浏览，不发起同意
    this.hostedMode = this.review ? false : PrivacyHosted.hostedActive();
    setTimeout(() => {
      this.getUIContext().animateTo({ duration: 280, curve: Curve.EaseOut }, () => {
        this.enterIn = true;
      });
    }, 30);
  }

  /** 返回键：先关协议全文 → 回上一步 → 复查模式下第 1 步再返回就关闭 */
  onBackTick(): void {
    if (this.showDoc.length > 0) {
      this.showDoc = '';
      return;
    }
    if (this.step > 0) {
      this.step -= 1;
      return;
    }
    if (this.review) {
      this.onClose();
    }
  }

  // ───────────────────────── 逻辑 ─────────────────────────

  /** 最后一步能否继续：复查模式与托管模式都不需要勾选 */
  private canProceed(): boolean {
    if (this.step < 1) {
      return true;
    }
    if (this.review || this.hostedMode) {
      return true;
    }
    return this.agreeTerms && this.agreePrivacy;
  }

  private next(): void {
    if (!this.canProceed()) {
      this.getUIContext().getPromptAction().showToast({ message: T('请先阅读并勾选下面两项协议') });
      return;
    }
    if (this.step < 1) {
      this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
        this.step += 1;
      });
      return;
    }
    // 复查模式走到最后一步：只关闭，不动任何同意状态
    if (this.review) {
      this.onClose();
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
   * 同意出口。
   *
   * ⚠ 托管接管时**本页根本不该走到这里** —— 第 2 步不画勾选、不画同意按钮，Index 也不会显示本页。
   *   这里保留一条防御分支：万一被路由进来，也**不再主动拉起系统弹窗**，
   *   只按「系统是否已签」静默落标记，绝不制造第二个弹窗。
   * 非托管（未接托管 / 不支持 / 无网）才走自建的两项勾选同意，那是唯一合法的同意入口。
   */
  private finishWithConsent(): void {
    if (this.consentBusy) {
      return;
    }
    if (this.hostedMode) {
      // 托管模式：同意动作属于系统弹窗，这里只做状态同步，不弹任何东西
      if (PrivacyHosted.isAgreedInSystem()) {
        this.commitAgree();
      }
      return;
    }
    this.consentBusy = true;
    // 非托管：本页已要求勾选两项协议，同意动作本身完整，直接落本地标记
    this.commitAgree();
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

  /**
   * 功能卡宽度（vp）。
   *
   * ⚠ 不能直接写百分比：卡宽决定图高（16:10），而**横向 Scroll 必须给固定高度**；
   *   百分比宽度在平板上会让图高算到 360+，Scroll 高度就对不上，图会被裁一半。
   *   这里把卡宽夹在 260~320vp：手机取 84% 内容宽并低于上限，平板上就是 320 封顶。
   */
  private cardW(): number {
    const contentW: number = this.uiWinW > 0 ? this.uiWinW - this.pad() * 2 : 346;
    return Math.min(320, Math.max(260, Math.round(contentW * 0.84)));
  }

  /** 图片高度：卡宽减左右 padding(10×2) 后按 16:10 反算 */
  private shotH(): number {
    return Math.round((this.cardW() - 20) / 1.6);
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
      if (this.review) {
        // 复查模式：右上角给明确的关闭出口，避免用户只能靠返回手势退出
        Row() {
          Image($r('app.media.xmark'))
            .width(18)
            .height(18)
            .fillColor($r('app.color.text_secondary'))
        }
        .width(38)
        .height(38)
        .justifyContent(FlexAlign.End)
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          this.onClose();
        })
      } else {
        Text(`${this.step + 1} / 2`)
          .fontSize(FS_CAPTION)
          .fontColor($r('app.color.text_secondary'))
      }
    }
    .width('100%')
    .height(56)
    .alignItems(VerticalAlign.Center)
    .padding({ left: this.pad() - 8, right: this.pad() - 8 })
  }

  @Builder
  introStep() {
    Column() {
      Image($r('app.media.splash_logo_mark'))
        .width(76)
        .height(76)
        .objectFit(ImageFit.Contain)
        .margin({ top: 10, bottom: 16 })

      Text(T('南依助手'))
        .fontSize(FS_HERO)
        .fontWeight(FontWeight.Bold)
        .lineHeight(40)
        .fontColor($r('app.color.text_primary'))
        .textAlign(TextAlign.Center)

      Text(T('南京医科大学 · 校园助手'))
        .fontSize(FS_BODY)
        .lineHeight(21)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 6 })
        .maxLines(2)
        .textAlign(TextAlign.Center)

      Column() {
        this.introPoint(0)
        this.introPoint(1)
        this.introPoint(2)
      }
      .width('100%')
      .margin({ top: 22 })
      .padding(18)
      .borderRadius(18)
      .backgroundColor($r('app.color.bg_card'))
      .border({ width: 1, color: $r('app.color.divider') })

      // 上架要求：必须让用户一眼看出这不是学校官方应用（与会「关于应用」页的表述同一句）
      Text(T('本应用由学生独立开发，非学校官方应用，与校方无任何隶属或合作关系！'))
        .fontSize(FS_CAPTION)
        .lineHeight(LH_CAPTION)
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
        .margin({ top: 18 })
        .maxLines(3)

      Text(T('开源 · MIT License · 完全免费'))
        .fontSize(FS_CAPTION)
        .lineHeight(LH_CAPTION)
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
        .margin({ top: 8 })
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
        .fontSize(FS_BODY)
        .lineHeight(LH_BODY)
        .fontColor($r('app.color.text_secondary'))
        .layoutWeight(1)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ top: i === 0 ? 0 : 14 })
  }

  @Builder
  featureStep() {
    Column() {
      Text(T('能做什么'))
        .fontSize(FS_TITLE)
        .fontWeight(FontWeight.Bold)
        .lineHeight(34)
        .fontColor($r('app.color.text_primary'))
        .margin({ top: 6 })
      Text(T('五个高频场景，登录一次就都在'))
        .fontSize(FS_BODY)
        .lineHeight(21)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 6 })
        .maxLines(2)

      // 横向滑动看 5 张真实界面：右侧露出下一张的边（peek），用户自己会知道能划。
      // ⚠ 用横向 Scroll 而不是 Swiper：Swiper 必须给固定高度，而多语言下文案行数不确定，
      //   固定高度 + 没有 maxLines 就是"裁字"（本项目踩过的坑）。这里卡片高度随内容走，
      //   Scroll 只给一个够用的高度上限，每段文字都已配 maxLines。
      Scroll() {
        Row({ space: 10 }) {
          ForEach(FEATURES, (f: FeatureSpec) => {
            this.featureCard(f)
          }, (f: FeatureSpec) => `${f.key}_${this.langRev}`)
        }
        .padding({ right: 10 })
      }
      .width('100%')
      .height(this.shotH() + 104)
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .margin({ top: 14 })

      // 同意区块：只在「首次启动 + 未接托管」出现。
      // ⚠ 删掉第 3 步后这是唯一的应用内同意入口，别再当成遗留物清理掉。
      if (!this.review && !this.hostedMode) {
        this.consentBlock()
      } else if (this.review) {
        this.docLinks()
        Text(T('你已经同意过本应用的用户协议与隐私政策，这里可以随时回看'))
          .fontSize(FS_CAPTION)
          .lineHeight(LH_CAPTION)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 6 })
          .maxLines(3)
      } else {
        // 托管模式：同意由系统弹窗完成，这里只留协议入口，不给任何同意控件。
        // ⚠ 文案不能写「点击下方按钮后由系统弹出」—— 本页没有那个按钮，
        //   那样写就是承诺一个不存在的交互（审核也会当成"自行实现隐私弹窗"的痕迹）。
        this.docLinks()
        Text(T('隐私声明由华为应用市场统一托管，同意动作在系统弹窗中完成，这里可以随时回看协议全文'))
          .fontSize(FS_CAPTION)
          .lineHeight(LH_CAPTION)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 6 })
          .maxLines(3)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * 功能卡：截图在上（16:10），标题与说明在下。
   *
   * ⚠ 卡宽略小于内容宽（84% 并夹在 260~320vp），右侧自然露出下一张一角 —— 这是
   *   「可以横向划」的唯一提示，不用再加第二套圆点（外层已有 1/2 步骤圆点，
   *   再加会分不清哪套管什么）。
   * ⚠ 图高与 Scroll 高度必须**由同一个 `shotH()` 推出来**：图高变了而 Scroll 没变，
   *   图会被裁一半；这就是不用 `aspectRatio` 的原因（拿不到它算出来的实际高度）。
   */
  @Builder
  featureCard(f: FeatureSpec) {
    Column() {
      Image(f.shot)
        .width('100%')
        .height(this.shotH())
        .objectFit(ImageFit.Cover)
        .borderRadius(12)
        .backgroundColor($r('app.color.bg_chip'))

      Text(this.featureTitle(f.key))
        .fontSize(FS_CARD_TITLE)
        .fontWeight(FontWeight.Medium)
        .lineHeight(22)
        .fontColor($r('app.color.text_primary'))
        .margin({ top: 10 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Text(this.featureDesc(f.key))
        .fontSize(FS_CAPTION)
        .lineHeight(LH_CAPTION)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 4 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
    .width(this.cardW())
    .padding(10)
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
    if (key === 'academic') {
      return T('成绩与学业');
    }
    if (key === 'notice') {
      return T('消息通知');
    }
    return T('我的');
  }

  private featureDesc(key: string): string {
    if (key === 'today') {
      return T('下一节课在哪、还有多久');
    }
    if (key === 'schedule') {
      return T('按周查看，支持导出与分享');
    }
    if (key === 'academic') {
      return T('总评、绩点、学分进度');
    }
    if (key === 'notice') {
      return T('教务通知与校园新闻');
    }
    return T('教室、考试、一卡通与设置');
  }

  /**
   * 同意区块（未接托管时唯一的合法同意入口）。
   *
   * 内容刻意写短：这一屏的主角是功能截图，隐私细节交给协议全文。
   * 但「数据只在本机处理 / 密码不留存」这两条必须留 —— 那是用户决定勾不勾的依据。
   */
  @Builder
  consentBlock() {
    Column() {
      Divider()
        .strokeWidth(1)
        .color($r('app.color.divider'))
        .margin({ top: 4, bottom: 12 })

      Text(T('开始使用前，请先阅读并同意以下两项协议'))
        .fontSize(FS_BODY)
        .fontWeight(FontWeight.Medium)
        .lineHeight(21)
        .fontColor($r('app.color.text_primary'))
        .maxLines(2)

      this.agreeRow(0)
      this.agreeRow(1)

      Text(T('数据只在本机处理，不上传任何自有服务器；密码只用于登录学校系统，不做留存'))
        .fontSize(FS_CAPTION)
        .lineHeight(LH_CAPTION)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 8 })
        .maxLines(3)

      Text(T('教务系统对频繁登录有风控：短时间内别反复重登，密码也别在多台设备上同时用'))
        .fontSize(FS_CAPTION)
        .lineHeight(LH_CAPTION)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 6 })
        .maxLines(3)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 协议勾选行：i=0 用户协议，i=1 隐私政策（命中区整行 46vp） */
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
        .fontSize(13.5)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 8 })
      Text(i === 0 ? T('《用户协议》') : T('《隐私政策》'))
        .fontSize(13.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.colorOf(this.themeColor))
        .onClick(() => {
          this.showDoc = i === 0 ? 'terms' : 'privacy';
        })
      Blank()
    }
    .width('100%')
    .height(46)
    .alignItems(VerticalAlign.Center)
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

  /** 托管 / 复查模式下的协议入口：只有链接，没有勾选框 */
  @Builder
  docLinks() {
    Row() {
      Text(T('《用户协议》'))
        .fontSize(13.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.colorOf(this.themeColor))
        .onClick(() => {
          this.showDoc = 'terms';
        })
      Text(' · ')
        .fontSize(13.5)
        .fontColor($r('app.color.text_secondary'))
      Text(T('《隐私政策》'))
        .fontSize(13.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.colorOf(this.themeColor))
        .onClick(() => {
          this.showDoc = 'privacy';
        })
      Blank()
    }
    .width('100%')
    .height(38)
    .alignItems(VerticalAlign.Center)
    .margin({ top: 8 })
  }

  // ───────────────────────── 底部 ─────────────────────────

  @Builder
  dots() {
    Row({ space: 6 }) {
      ForEach([0, 1], (i: number) => {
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
      if (this.step === 1) {
        Button(this.review ? T('完成') : T('同意并开始使用'))
          .width('100%')
          .height(48)
          .borderRadius(24)
          .fontSize(15.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.onBrand())
          .backgroundColor(Theme.colorOf(this.themeColor))
          .enabled(this.canProceed())
          .opacity(this.canProceed() ? 1 : 0.45)
          .onClick(() => {
            this.next();
          })
        if (this.review) {
          // 复查模式不提供「暂不同意」——同意状态在首次启动时已经确定
          Column()
            .width('100%')
            .height(12)
        } else {
          Text(T('暂不同意，先看看界面'))
            .fontSize(FS_BODY)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .height(46)
            .onClick(() => {
              this.decline();
            })
        }
      } else {
        Row({ space: 12 }) {
          // 复查模式不是「新用户」，第一步不该叫「开始了解」
          Button(this.review ? T('下一步') : T('开始了解'))
            .layoutWeight(1)
            .height(46)
            .borderRadius(23)
            .fontSize(FS_BODY)
            .fontWeight(FontWeight.Medium)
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
            } else {
              this.featureStep()
            }
          }
          .width('100%')
          .padding({ left: this.pad(), right: this.pad(), top: 4, bottom: 20 })
        }
        .layoutWeight(1)
        .width('100%')
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)

        Column() {
          this.dots()
        }
        .margin({ bottom: 14 })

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