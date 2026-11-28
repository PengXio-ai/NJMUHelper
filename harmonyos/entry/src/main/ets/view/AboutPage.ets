/**
 * 关于页：应用图标 + 版本号 + 更新日志 + 项目链接（独立页面）
 * 隐藏调试入口：连点应用图标 5 次，输入密码 admin——
 *  - 功能浏览模式（USE_MOCK）：开启/关闭调试联网（debugNetwork）
 *  - 真实登录模式：开启/关闭日志调试（logEnabled）
 *
 * 卡片外观接入（照首页 HomeView 的写法推广）：
 *  - 卡片统一用 `MaterialCard` 承载（材质层在卡片内部、位于内容之下），材质生效时卡片自身的
 *    底色/磨砂/亮边/阴影一并让出，每张卡只有一层视觉；关闭光感回落为原来的纯色/毛玻璃卡片；
 *  - 更新日志卡为共享组件 `ChangelogCard`（关于页「最近 5 条」与更新日志页共用），该组件已迁到
 *    `MaterialCard`，两页的更新日志卡因此都带沉浸光感；
 *  - 半模态弹窗（调试模式密码）内容套 `MaterialSheetPanel`，`bindSheet` 显式 `backgroundColor: Color.Transparent`。
 */
import { SheetUtil } from '../common/SheetUtil';
import { http } from '@kit.NetworkKit';
import { AppState } from '../common/AppState';
import { Theme } from '../common/ThemeUtil';
import { ResponsiveUtil } from '../common/ResponsiveUtil';
import { DeviceForm } from '../common/DeviceForm';
import { GlassMaterial } from '../common/GlassMaterial';
import { Const } from '../common/Constants';
import { ICP_QUERY_URL, hasIcp, icpText } from '../common/AppIdentity';
import { LogStore } from '../common/LogStore';
import { JwApi } from '../api/JwApi';
import { DataStore } from '../common/DataStore';
import { common, Want } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { WallpaperTone } from '../common/WallpaperTone';
import { PageHeader } from './common/UiKit';
import { OnboardingPage } from './OnboardingPage';
import { WallpaperFill } from './common/WallpaperFill';
import { ChangelogCard } from './common/ChangelogCard';
// 沉浸光感：卡片统一走 MaterialCard（材质承载层在卡片内容之下，材质生效时卡片底色/磨砂/亮边/阴影一并让出，
// 每张卡只剩一层视觉），胶囊按钮走 MaterialButton，半模态弹窗内容走 MaterialSheetPanel
import { MaterialCard, MaterialSheetPanel } from './common/MaterialCard';
import { MaterialButton } from './common/MaterialButton';
import { Interact } from './common/Interact';
import { materialActive, sheetBlurStyle } from '../common/SystemMaterial';
import { MaterialCardLayer } from './common/MaterialCarrier';
import { CHANGELOG_ALL, CHANGELOG_MAX, ChangelogItem } from '../common/Changelog';
import { AppearanceStore } from '../common/AppearanceStore';
import { T } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';


/**
 * 二维码展示区最大边长（vp）。
 *
 * 三张图都是 1:1，容器跟着 1:1。不夹一个上限的话，平板/折叠屏展开时
 * 二维码会涨到半屏高，把底下的按钮挤出可视区。
 */
const QR_SIDE_MAX: number = 280;
/** 宽屏两栏布局下二维码的固定边长（vp）：左右分栏后右侧还要放标题/说明/分段/按钮 */
const SHEET_QR_WIDE: number = 240;

/** 版本清单解析结果 */
class UpdateInfo {
  version: string = '';
  notes: string = '';
}

@Component
export struct AboutPage {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  /** 灰字广播订阅：颜色表达式需传 this.grayTick 才登记响应式依赖（否则改色不实时刷新） */
  @StorageProp('grayTick') grayTick: number = 0;
  /** 响应式依赖：玻璃/灰字设置变化时触发本页重渲染（取值经 GlassMaterial 静态方法读取） */
  @StorageProp('glassStrength') glassStrength: number = 70;
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 壁纸亮度（文字自适应用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /**
   * 沉浸光感开关：本页若干胶囊/图标的毛玻璃底要跟着它变。
   *
   * 必须走订阅而不是就地 `AppStorage.get('immersiveEffect')` —— 后者**不登记响应式依赖**，
   * 用户在设置里关掉沉浸光感后，这些元素会一直保持旧的毛玻璃，直到页面因为别的原因重建。
   */
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  /** 窗口宽（vp）：驱动「支持与交流」弹层的单列 / 两栏切换（见 wideSheet） */
  @StorageProp('uiWinW') uiWinW: number = 360;
  /** 窗口档位：超宽窗口把正文居中收窄（见 DeviceForm.bodySidePad） */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  /** 应用图标连点计数（5 次内有效） */
  @State iconTapCount: number = 0;
  /** 调试模式密码输入弹窗开关 */
  @State showDebugSheet: boolean = false;
  @State debugPwd: string = '';
  /** 调试模式是否开启（日志/联网任一）：驱动「退出调试」红胶囊显隐（AppState 静态字段非响应式，需本地镜像） */
  @State debugActive: boolean = false;
  /** 「支持与交流」弹层开关（用户群 / 赞赏共用同一个半模态） */
  @State showSupportSheet: boolean = false;
  /**
   * 重看新手引导（整页覆盖层，不进路由栈）。
   * 引导页是「装完就再也进不去」的一次性页面，用户想回看应用介绍或复核同意范围时没有入口；
   * 这里给常驻入口，覆盖层内部走 review 模式：只浏览，不写任何同意状态。
   */
  @State showIntro: boolean = false;
  /** 弹层当前分段：0 = 加入用户群，1 = 支持作者 */
  @State supportTab: number = 0;
  /** 赞赏分段里选中的收款渠道：0 = 微信，1 = 支付宝 */
  @State donateChannel: number = 0;
  /** 当前应用版本（启动时从 bundleManager 读取，见 AppState.appVersion；不再硬编码） */
  private currentVersion(): string {
    return AppState.appVersion;
  }
  /** 检查更新请求进行中 */
  @State checkingUpdate: boolean = false;
  /** 连点计时器（超时重置计数） */
  private iconTapTimer: number = -1;

  aboutToAppear(): void {
    // 进入页面同步一次调试模式状态（「退出调试」红胶囊显隐）
    this.debugActive = AppState.logEnabled || AppState.debugNetwork;
  }

  /** 应用图标连点：5 次内累计，满 5 次——
   *  已开启对应模式 → 弹「日志详情 / 退出调试」；未开启 → 弹密码输入 */
  private onIconTapped(): void {
    this.iconTapCount++;
    if (this.iconTapTimer >= 0) {
      clearTimeout(this.iconTapTimer);
    }
    // 3 秒内未继续点击则重置计数
    this.iconTapTimer = setTimeout(() => {
      this.iconTapCount = 0;
    }, 3000);
    if (this.iconTapCount < 5) {
      // 第 2 次点给一句进度提示。入口是**刻意隐藏**的（《审核指南》3.4 不许常驻日志入口），
      // 但完全没有反馈时用户只会认为「图标点了没反应」，入口等于不存在。
      // 只在第 2 次提示：每次都提示会在连点时连刷 4 条 toast。
      if (this.iconTapCount === 2) {
        this.getUIContext().getPromptAction().showToast({
          message: T('再点 {0} 次进入调试模式', 5 - this.iconTapCount),
          duration: 1500
        });
      }
      return;
    }
    this.iconTapCount = 0;
    const active: boolean = AppState.logEnabled || AppState.debugNetwork;
    if (active) {
      // 已开启：给「看日志」与「退出」两个出口。
      // 原来这里直接问「是否退出」——用户想在已开启状态下核对日志，
      // 会被反问要不要退出，误点一下就把已收集的日志清空了。
      this.showDebugActions();
    } else {
      // 未开启：弹密码输入
      this.debugPwd = '';
      this.showDebugSheet = true;
    }
  }

  /** 已开启调试时的三选：取消 / 退出调试模式 / 日志详情 */
  private showDebugActions(): void {
    const isLog: boolean = AppState.logEnabled;
    const tc: string = AppStorage.get<string>('themeColor') ?? 'green';
    this.getUIContext().getPromptAction().showDialog({
      title: isLog ? T('日志调试已开启') : T('调试模式已开启'),
      message: T('可查看已收集的日志详情，或退出调试模式'),
      buttons: [
        { text: T('取消'), color: $r('app.color.text_secondary') },
        { text: T('退出调试模式'), color: '#DB5252' },
        { text: T('日志详情'), color: Theme.colorOf(tc), primary: true }
      ]
    }).then((res) => {
      if (res.index === 2) {
        if (isLog) {
          AppState.stack.pushPath({ name: Const.ROUTE_LOG });
        } else {
          // 只有功能浏览模式的联网调试开着、日志没开：这时没有日志可看
          this.getUIContext().getPromptAction().showToast({ message: T('日志收集未开启') });
        }
      } else if (res.index === 1) {
        AppState.logEnabled = false;
        AppState.debugNetwork = false;
        LogStore.clearAll(); // 退出调试：自动删除已收集日志与附件
        this.debugActive = false;
        this.getUIContext().getPromptAction().showToast({ message: T('已退出调试模式，日志已清除') });
      }
    });
  }

  /** 退出调试模式确认弹窗：应用图标连点 5 次 / 「退出调试」红胶囊共用入口 */
  private confirmExitDebug(): void {
    const isLog: boolean = AppState.logEnabled;
    const isNet: boolean = AppState.debugNetwork;
    this.getUIContext().getPromptAction().showDialog({
      title: isLog ? T('日志调试已开启') : T('调试模式已开启'),
      message: isLog && isNet ? '当前正在收集使用日志，且功能浏览模式允许联网。是否退出调试模式？' :
        (isLog ? '当前正在收集功能使用日志。是否退出日志调试？' : '当前功能浏览模式允许联网。是否退出调试模式？'),
      buttons: [
        { text: T('取消'), color: $r('app.color.text_secondary') },
        { text: T('退出调试模式'), color: '#DB5252', primary: true }
      ]
    }).then((res) => {
      if (res.index === 1) {
        AppState.logEnabled = false;
        AppState.debugNetwork = false;
        LogStore.clearAll(); // 退出调试：自动删除已收集日志与附件
        this.debugActive = false;
        this.getUIContext().getPromptAction().showToast({ message: '已退出调试模式，日志已清除' });
      }
    });
  }

  /** 提交调试模式密码：admin——
   *  功能浏览模式（USE_MOCK）开启调试联网 + 日志收集；真实登录模式开启日志调试 */
  private submitDebugPwd(): void {
    if (this.debugPwd !== 'admin') {
      this.getUIContext().getPromptAction().showToast({ message: T('密码错误') });
      return;
    }
    this.showDebugSheet = false;
    if (AppState.logEnabled || AppState.debugNetwork) {
      // 已开启：提示已开启，避免重复开启
      this.getUIContext().getPromptAction().showToast({ message: AppState.logEnabled ? T('日志调试已开启') : T('调试模式已开启') });
      return;
    }
    if (JwApi.USE_MOCK) {
      // 功能浏览模式：开启调试联网 + 日志收集（联网请求与使用日志一并收集）
      AppState.debugNetwork = true;
      AppState.logEnabled = true;
      LogStore.log('日志调试', '开启', '成功', '功能浏览模式调试开启（联网 + 日志收集）');
      this.getUIContext().getPromptAction().showToast({ message: T('调试模式已开启：功能浏览允许联网并收集日志') });
    } else {
      // 真实登录：开启日志调试
      AppState.logEnabled = true;
      LogStore.log('日志调试', '开启', '成功', '真实登录模式');
      this.getUIContext().getPromptAction().showToast({ message: '日志调试已开启，开始收集使用日志' });
    }
    this.debugActive = true;
  }

  /** 底部链接 + 开源等级 */
  @Builder
  footer() {
    // MaterialCard 承载：材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时卡片底色/磨砂/亮边/阴影让出；
    // 原卡片上的 padding / alignItems / margin 改走 cardPadding / cardAlignItems / cardMargin
    // （尾随闭包初始化的自定义组件之后不能再链式加属性）。
    MaterialCard({
      cardRadius: 16,
      cardPadding: 16,
      cardAlignItems: ItemAlign.Start,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { top: 0 }
    }) {
    Column() {
      Text(T('项目链接'))
        .fontSize(13)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .margin({ bottom: 10 })
      // 本项目入口：仓库 / 问题反馈 / 官网（地址以本应用实际仓库为准，勿再指向其它项目的同名仓库）
      this.linkRow(T('GitHub 开源仓库'), 'https://github.com/PengXio-ai/NJMU-Helper')
      this.linkRow(T('问题反馈') + ' · Issues', 'https://github.com/PengXio-ai/NJMU-Helper/issues')
      // 「官方网站」原本指向上游项目 XJAU-Helper 的域名，已撤掉：
      // 站点还没上线，指向别人的站点会让审核怀疑主体一致性。
      // 自己的站点上线后把 SITE_BASE 填上，这里自动出现这一行。
      if (AboutPage.SITE_BASE.length > 0) {
        this.linkRow(T('官方网站'), AboutPage.SITE_BASE)
      }
      // 上游与参考项目（如实署名，链接需可达）
      this.linkRow(T('上游项目') + ' · XJAU-Helper', 'https://github.com/FengHDSL/XJAU-Helper')
      this.linkRow('miha_hm', 'https://github.com/MrCashmere/miha_hm')
      this.linkRow('zhengfang-apk', 'https://github.com/znjhahaha/zhengfang-apk')
      this.linkRow('HiXD', 'https://github.com/PollenWang6/HiXD')
      this.linkRow('Traintime PDA', 'https://github.com/BenderBlog/traintime_pda')

      Text(T('开源等级: MIT License'))
        .fontSize(12)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 18 })

      // 备案号**只在页头（版本号正下方）展示一处**，即工信部要的「显著位置」。
      // 这里曾经还有一段 `${T('备案号')}：${Const.APP_ICP}`，但 Const.APP_ICP 从未被填过
      // （真源是 AppIdentity.ICP_NUMBER），于是那一行永远不渲染 —— 同一份信息两处各算一次的下场。
      // 现在只留 AppIdentity 一个真源，删掉这段重复展示。
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    }
  }

  // ─────────────────────── 支持与交流 ───────────────────────

  /** 打开外部链接：优先交给系统（浏览器 / 已装的 QQ），失败再退回应用内网页 */
  private openExternal(url: string, title: string): void {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const want: Want = {
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: url
      };
      ctx.startAbility(want).catch((): void => {
        this.openInAppWeb(url, title);
      });
    } catch (e) {
      this.openInAppWeb(url, title);
    }
  }

  private openInAppWeb(url: string, title: string): void {
    AppState.webUrl = url;
    AppState.webTitle = title;
    AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
  }

  private copyGroupNo(): void {
    try {
      pasteboard.getSystemPasteboard().setDataSync(pasteboard.createPlainTextData(Const.QQ_GROUP_NO));
      this.getUIContext().getPromptAction().showToast({ message: T('群号已复制') });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: T('复制失败，请手动记下群号') });
    }
  }

  /**
   * 「支持与交流」卡片。
   *
   * 两个入口都**不直接跳转**，而是开半模态：二维码比链接直观，用户能当场扫；
   * 弹层里再给「浏览器打开 / 复制群号」兜底，扫不动时也有退路。
   * 整块受 `Const.SHOW_USER_GROUP` / `Const.SHOW_DONATE` 控制（上架被驳回时可单独关掉赞赏）。
   */
  @Builder
  supportCard() {
    MaterialCard({
      cardRadius: 16,
      cardPadding: 16,
      cardAlignItems: ItemAlign.Start,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { top: 14 }
    }) {
      Column() {
        Text(T('支持与交流'))
          .fontSize(13)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
          .width('100%')
          .margin({ bottom: 6 })

        if (Const.SHOW_USER_GROUP) {
          this.supportRow($r('app.media.group'), T('加入用户群'),
            `${T('群号')} ${Const.QQ_GROUP_NO}`, (): void => {
              this.supportTab = 0;
              this.showSupportSheet = true;
            })
        }
        if (Const.SHOW_DONATE) {
          this.supportRow($r('app.media.heart'), T('支持作者'), T('扫码支持，完全自愿'), (): void => {
              this.supportTab = 1;
              this.showSupportSheet = true;
            })
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  /**
   * 一行入口：圆角图标块 + 标题/副标题 + 箭头。
   *
   * 图标套主题色 12% 淡底，与首页校园服务卡同一套视觉（纯线条图标直接贴玻璃会发飘）。
   * 两行之间不再画分割线 —— 行高本身已经留白，加线反而把一张卡切成两块。
   */
  @Builder
  supportRow(icon: Resource, title: string, sub: string, onTap: () => void) {
    Row() {
      Row() {
        Image(icon)
          .width(16)
          .height(16)
          .objectFit(ImageFit.Contain)
          .fillColor(Theme.colorOf(this.themeColor))
      }
      .width(34)
      .height(34)
      .borderRadius(11)
      .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.12))
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)

      Column() {
        Text(title)
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(sub)
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 3 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 11 })

      Image($r('app.media.chevron_right'))
        .width(12)
        .height(12)
        .fillColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
    }
    .width('100%')
    .padding({ top: 9, bottom: 9 })
    .alignItems(VerticalAlign.Center)
    .onClick(onTap)
  }

  /** 弹层里的分段胶囊（用户群 / 赞赏；两项都关时整段不渲染） */
  @Builder
  supportSeg(idx: number, label: string) {
    Text(label)
      .fontSize(13)
      .fontColor(this.supportTab === idx ? Theme.onColor(Theme.colorOf(this.themeColor)) : $r('app.color.text_secondary'))
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .height(32)
      .borderRadius(10)
      .backgroundColor(this.supportTab === idx ? Theme.colorOf(this.themeColor) : Color.Transparent)
      .onClick(() => {
        this.supportTab = idx;
      })
  }

  /**
   * 赞赏渠道切换（微信 / 支付宝）。
   *
   * 做成**轻量文字 tab** 而不是第二个胶囊组：上面已经有一组「用户群 / 赞赏」胶囊，
   * 再来一组同款会把层级压平，用户分不清哪层管什么。这里只用颜色和字重区分选中。
   */
  @Builder
  donateSeg(idx: number, label: string) {
    Text(label)
      .fontSize(13)
      .fontColor(this.donateChannel === idx ? Theme.colorOf(this.themeColor)
        : GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
      .fontWeight(this.donateChannel === idx
        ? (this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
        : FontWeight.Regular)
      .padding({ left: 16, right: 16, top: 3, bottom: 3 })
      .onClick(() => {
        this.donateChannel = idx;
      })
  }

  /**
   * 二维码展示区（正方形）。
   *
   * ⚠ **刻意不接参数**：@Builder 的值参数是构建时快照，`donateChannel` 变了不会重建它 ——
   * 之前把图片源当参数传进来，表现就是「点微信/支付宝毫无反应，图还是那一张」。
   * 改成在 builder 内部直接读 state，依赖才登记得上，切换立刻换图。
   *
   * 三张图现在都是 1:1：容器也做成 1:1，图用 Cover 铺满后圆角裁切 ——
   * 图本身就是一张卡片，不再需要额外底板去兜留白。
   */
  @Builder
  qrFrame() {
    Row() {
      Column() {
        Image(this.supportTab === 0
          ? $r('app.media.qq_group_qr')
          : (this.donateChannel === 0 ? $r('app.media.donate_wechat') : $r('app.media.donate_alipay')))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          // 二维码是硬边图，放大后要 Sharp 才不糊（默认插值在缩放时会糊成灰边）
          .interpolation(ImageInterpolation.High)
          .draggable(false)
      }
      .width('100%')
      .aspectRatio(1)
      .borderRadius(16)
      .clip(true)
      .border({ width: GlassMaterial.borderWidth(), color: GlassMaterial.borderColor() })
    }
    .width('100%')
    // 大屏/平板下不让二维码涨到半屏高：夹在 280 并居中
    .constraintSize({ maxWidth: QR_SIDE_MAX })
    .justifyContent(FlexAlign.Center)
  }

  /**
   * 宽屏（平板 / 折叠展开 / 手机横屏）判断。
   *
   * 阈值 720（推导见下），用窗口宽而不是屏幕宽 —— 分屏和折叠屏的内外屏切换时，屏幕宽不变、窗口宽会变。
   */
  private wideSheet(): boolean {
    // 720 而不是 560：弹层宽度是「屏幕宽 × 0.7」（SheetUtil.sheetWidth，上限 840），
    // 720 对应面板约 504、内容区约 468 —— 减掉 240 的图和 20 的间距，右侧还剩 208，
    // 放得下一列文字与竖排按钮。再窄就会把说明挤成每行两三个字。
    return this.uiWinW >= 720;
  }

  /** 弹层标题行：主题色图标块 + 标题（与卡片里的入口呼应） */
  @Builder
  sheetHeader() {
    Row() {
      Row() {
        Image(this.supportTab === 0 ? $r('app.media.group') : $r('app.media.heart'))
          .width(16)
          .height(16)
          .objectFit(ImageFit.Contain)
          .fillColor(Theme.colorOf(this.themeColor))
      }
      .width(30)
      .height(30)
      .borderRadius(10)
      .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.12))
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)

      Text(this.supportTab === 0 ? T('加入用户群') : T('支持作者'))
        .fontSize(17)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
        .margin({ left: 10 })
    }
    .width('100%')
    .margin({ top: 16, bottom: 10 })
    .alignItems(VerticalAlign.Center)
  }

  /** 弹层说明行（两种分段的文案不同） */
  @Builder
  sheetHint() {
    Text(this.supportTab === 0
      ? `${Const.QQ_GROUP_NAME} · ${T('群号')} ${Const.QQ_GROUP_NO}`
      : T('扫码支持，完全自愿；不影响任何功能'))
      .fontSize(12)
      .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
      .width('100%')
      .maxLines(2)
      .margin({ bottom: 12 })
  }

  /** 用户群 / 赞赏 分段（两项都关时整段不渲染） */
  @Builder
  sheetTabs() {
    if (Const.SHOW_USER_GROUP && Const.SHOW_DONATE) {
      Row() {
        this.supportSeg(0, T('用户群'))
        this.supportSeg(1, T('赞赏'))
      }
      .width('100%')
      .padding(4)
      .borderRadius(12)
      .backgroundColor(this.isDarkMode ? 'rgba(255,255,255,0.06)' : 'rgba(0,0,0,0.04)')
      .margin({ bottom: 14 })
    }
  }

  /** 赞赏渠道：微信 / 支付宝 */
  @Builder
  sheetChannels() {
    Row() {
      this.donateSeg(0, T('微信'))
      Divider()
        .vertical(true)
        .height(12)
        .color(GlassMaterial.borderColor())
      this.donateSeg(1, T('支付宝'))
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .margin({ bottom: 12 })
  }

  /**
   * 主按钮：用浏览器打开加群链接。
   *
   * 与登录页主按钮同一套规范：`btnPersistent`（固定出材质）+ 主题色 `btnTint`
   * （材质让出底色后靠这层半透明主题色保住颜色语义）+ 内容 Row 固定 44 高、居中。
   * 以前只有一段带上下 padding 的 Text，高度靠字数撑、宽度靠父容器，两个按钮永远对不齐。
   */
  @Builder
  groupBtnPrimary() {
    MaterialButton({
      btnRadius: 12,
      btnPersistent: true,
      btnMaterialShadow: true,
      btnBg: $r('app.color.brand'),
      btnTint: Theme.colorOf(this.themeColor),
      btnTintRatio: 0.55,
      btnFocusable: true,
      btnOnClick: (): void => {
        this.openExternal(Const.QQ_GROUP_URL, T('加入用户群'));
      }
    }) {
      Row() {
        Text(T('用浏览器打开'))
          .fontSize(14)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor(Theme.onBrand())
      }
      .width('100%')
      .height(44)
      .justifyContent(FlexAlign.Center)
    }
  }

  /**
   * 次按钮：复制群号。
   *
   * 走「卡片表面 + 1vp 细边」的次要样式（与登录页返回键一致），而不是一块灰底 ——
   * 灰底在深色模式下几乎看不见边界，细边在任何背景上都立得住。
   */
  @Builder
  groupBtnSecondary() {
    MaterialButton({
      btnRadius: 12,
      btnPersistent: true,
      btnBg: GlassMaterial.cardSurface(this.isDarkMode),
      btnBlur: BlurStyle.Thin,
      btnBorderW: 1,
      btnBorderC: GlassMaterial.borderColor(),
      btnFocusable: true,
      btnOnClick: (): void => {
        this.copyGroupNo();
      }
    }) {
      Row() {
        Text(T('复制群号'))
          .fontSize(14)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor($r('app.color.text_primary'))
      }
      .width('100%')
      .height(44)
      .justifyContent(FlexAlign.Center)
    }
  }

  /**
   * 弹层操作区：群给两个按钮，赞赏给一行保存提示。
   * 宽屏两栏时右侧只有 200 出头，两个按钮并排会各自挤成一小块 → 改竖排。
   */
  @Builder
  sheetActions() {
    if (this.supportTab === 0) {
      if (this.wideSheet()) {
        Column({ space: 8 }) {
          this.groupBtnPrimary()
          this.groupBtnSecondary()
        }
        .width('100%')
        .margin({ top: 14 })
      } else {
        Row({ space: 10 }) {
          Column() {
            this.groupBtnPrimary()
          }
          .layoutWeight(1)

          Column() {
            this.groupBtnSecondary()
          }
          .layoutWeight(1)
        }
        .width('100%')
        .margin({ top: 14 })
      }
    } else {
      Text(T('长按可保存图片；感谢每一份支持'))
        .fontSize(11)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 12 })
    }
  }

  /**
   * 用户群 / 赞赏半模态。
   *
   * **两种排布**：
   * · 手机竖屏（窗口宽 < 720）：单列，标题 → 说明 → 分段 → 二维码 → 操作，一屏到底；
   * · 平板 / 折叠展开 / 手机横屏：**左图右文两栏** —— 二维码固定 240 边长，
   *   文字与按钮收到右侧一列。宽屏下单列会把文字拉成一条超长的行，
   *   按钮也会变成半屏宽的巨型条，两栏才撑得住。
   */
  @Builder
  supportSheet() {
    // 与调试弹窗同构：内容套 MaterialSheetPanel 渲染沉浸光感，bindSheet 显式透明底
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelFillHeight: false, panelShowClose: true, panelOnClose: (): void => { this.showSupportSheet = false; } }) {
      Column() {
        if (this.wideSheet()) {
          Row({ space: 20 }) {
            Column() {
              this.qrFrame()
            }
            .width(SHEET_QR_WIDE)
            // 内容区只有左右下三边 padding（panelPadding: 0），窄版靠 sheetHeader 的 margin-top
            // 撑出上边距；宽版第一行是二维码，不给它 margin 就会紧贴面板顶边。
            .margin({ top: 16 })

            Column() {
              this.sheetHeader()
              this.sheetHint()
              this.sheetTabs()
              if (this.supportTab === 1) {
                this.sheetChannels()
              }
              this.sheetActions()
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
        } else {
          this.sheetHeader()
          this.sheetHint()
          this.sheetTabs()
          if (this.supportTab === 1) {
            this.sheetChannels()
          }
          this.qrFrame()
          this.sheetActions()
        }
      }
      .width('100%')
      .padding({ left: 18, right: 18, bottom: 22 })
      .alignItems(HorizontalAlign.Start)
    }
  }

  /**
   * 自己的站点根地址（App 备案通过、站点上线后填这里，一处改完全局生效）。
   *
   * ⚠ 原来是 `https://www.sydxky.cn` —— 那是**上游项目 XJAU-Helper 的域名**，不是本项目的。
   * 后果很严重，且都会被应用市场审核发现：
   *   ① 「检查更新」去拉别人服务器上的 version.json → 可能拿到别的应用的版本号，
   *      提示用户升级到一个不存在的版本；
   *   ② 「去应用市场看看」跳到别人的应用详情页 → 用户点一下就被导流到别的应用，
   *      这在审核里属于「应用信息与实际不符 / 导流」，是明确驳回项；
   *   ③ 隐私政策里的「官方网站」写着别人的域名 → 主体一致性存疑。
   * 站点未上线期间留空，下方所有联网动作都会走「暂不可用」降级分支，不请求任何外部地址。
   */
  private static readonly SITE_BASE: string = '';

  /** 新版本清单地址（站点上线后自动生效；留空则跳过联网检查） */
  private static readonly VERSION_JSON_URL: string = '';
  /** 详情页地址（同上） */
  private static readonly DETAIL_PAGE_URL: string = '';
  /** 检查结果缓存时长（30 分钟内重复点击直接给结论，不重复请求） */
  private static readonly CHECK_TTL: number = 30 * 60 * 1000;

  /**
   * 检查更新（优化版）：
   *  1) 30 分钟内已检查过 → 直接复用结果（避免频繁请求、也防止用户连点）
   *  2) 优先读 version.json（带更新说明），失败回退详情页 HTML 解析
   *  3) 超时 6 秒 + 自动重试 1 次
   */
  private checkUpdate(): void {
    if (this.checkingUpdate) {
      return;
    }
    // 站点未上线（VERSION_JSON_URL 为空）→ 不发起任何请求。
    // 之前这里会去请求上游域名，用户点「检查更新」被提示升级到别的应用的版本号。
    if (AboutPage.VERSION_JSON_URL.length === 0) {
      this.getUIContext().getPromptAction().showToast({
        message: T('当前已是最新版本（应用市场版本会自动更新）'),
        duration: 2200
      });
      return;
    }
    const lastAt: number = Number.parseInt(DataStore.get('update_last_check_at'), 10);
    const lastVer: string = DataStore.get('update_last_check_ver');
    if (lastAt > 0 && Date.now() - lastAt < AboutPage.CHECK_TTL && lastVer.length > 0) {
      this.presentUpdateResult(lastVer, '');
      return;
    }
    this.checkingUpdate = true;
    this.fetchVersionJson().then((info: UpdateInfo | null) => {
      if (info !== null) {
        this.finishCheck(info.version, info.notes);
        return;
      }
      // 清单不可用 → 回退 HTML 解析
      this.fetchVersionFromHtml(1).then((v: string) => {
        this.finishCheck(v, '');
      });
    }).catch(() => {
      this.fetchVersionFromHtml(1).then((v: string) => {
        this.finishCheck(v, '');
      });
    });
  }

  /** 拉取 version.json；失败返回 null（不抛错，交由上层兜底） */
  private async fetchVersionJson(): Promise<UpdateInfo | null> {
    let req: http.HttpRequest | null = null;
    try {
      req = http.createHttp();
      const resp: http.HttpResponse = await req.request(AboutPage.VERSION_JSON_URL, {
        method: http.RequestMethod.GET,
        connectTimeout: 6000,
        readTimeout: 6000,
        header: { 'User-Agent': 'Mozilla/5.0 (HarmonyOS) 南依助手', 'Cache-Control': 'no-cache' }
      });
      if (resp.responseCode !== 200) {
        return null;
      }
      const body: string = typeof resp.result === 'string' ? resp.result : '';
      if (body.length === 0 || body.indexOf('{') < 0) {
        return null;
      }
      const root: Record<string, Object> = JSON.parse(body) as Record<string, Object>;
      const v: string = String(root['version'] ?? '');
      if (v.length === 0) {
        return null;
      }
      const info: UpdateInfo = new UpdateInfo();
      info.version = v;
      const rawNotes: Object = root['notes'] ?? '';
      if (Array.isArray(rawNotes)) {
        const arr: Object[] = rawNotes as Object[];
        const lines: string[] = [];
        for (let i: number = 0; i < arr.length && i < 4; i++) {
          lines.push(`· ${String(arr[i])}`);
        }
        info.notes = lines.join('\n');
      }
      return info;
    } catch (e) {
      LogStore.log('更新', '清单', '读取失败', LogStore.errorOf(e as Object));
      return null;
    } finally {
      // 无论成功、失败还是抛异常都释放底层句柄，避免请求对象泄漏
      if (req !== null) {
        req.destroy();
      }
    }
  }

  /** 从详情页 HTML 解析版本号（带一次重试） */
  private async fetchVersionFromHtml(retryLeft: number): Promise<string> {
    let req: http.HttpRequest | null = null;
    let got: string = '';
    try {
      req = http.createHttp();
      const resp: http.HttpResponse = await req.request(AboutPage.DETAIL_PAGE_URL, {
        method: http.RequestMethod.GET,
        connectTimeout: 6000,
        readTimeout: 6000,
        header: { 'User-Agent': 'Mozilla/5.0 (HarmonyOS) 南依助手' }
      });
      const html: string = typeof resp.result === 'string' ? resp.result : '';
      got = this.parseRemoteVersion(html);
    } catch (e) {
      got = '';
    } finally {
      // 先释放句柄再做重试，避免重试期间旧请求仍被持有
      if (req !== null) {
        req.destroy();
      }
    }
    if (got.length === 0 && retryLeft > 0) {
      return await this.fetchVersionFromHtml(retryLeft - 1);
    }
    return got;
  }

  /** 收尾：缓存结果 + 按比对结果给出界面反馈 */
  private finishCheck(remote: string, notes: string): void {
    this.checkingUpdate = false;
    if (remote.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: T('检查更新失败，请检查网络后重试') });
      return;
    }
    DataStore.put('update_last_check_at', `${Date.now()}`);
    DataStore.put('update_last_check_ver', remote);
    this.presentUpdateResult(remote, notes);
  }

  /** 展示检查结果（有更新弹窗 + 更新说明，否则轻提示） */
  private presentUpdateResult(remote: string, notes: string): void {
    const cmp: number = this.compareVersion(this.currentVersion(), remote);
    if (cmp < 0) {
      const noteText: string = notes.length > 0 ? `\n\n更新内容：\n${notes}` : '';
      this.getUIContext().getPromptAction().showDialog({
        title: `发现新版本 v${remote}`,
        message: `当前版本 v${this.currentVersion()}${noteText}`,
        buttons: [
          { text: T('前往更新'), color: '#0A66C2' },
          { text: T('稍后'), color: $r('app.color.text_secondary') }
        ]
      }).then((res) => {
        if (res.index === 0) {
          this.openUpdateSite();
        }
      });
    } else if (cmp > 0) {
      this.getUIContext().getPromptAction().showToast({
        message: `当前已是最新发布版本（线上 v${remote}）`, duration: 2200
      });
    } else {
      this.getUIContext().getPromptAction().showToast({ message: `已是最新版本（v${this.currentVersion()}）` });
    }
  }

  /** 从资源站 HTML 解析最新版本号（优先版本徽标锚点，兜底全页第一个 span vX.Y.Z；取不到返回空串） */
  private parseRemoteVersion(html: string): string {
    const anchor: number = html.indexOf('fa-code-branch');
    if (anchor >= 0) {
      const seg: string = html.substring(anchor, Math.min(anchor + 400, html.length));
      const m: RegExpMatchArray | null = seg.match(/<span>v(\d+\.\d+(?:\.\d+)?)<\/span>/);
      if (m !== null && m.length > 1) {
        return m[1];
      }
    }
    const m2: RegExpMatchArray | null = html.match(/<span>v(\d+\.\d+(?:\.\d+)?)<\/span>/);
    if (m2 !== null && m2.length > 1) {
      return m2[1];
    }
    return '';
  }

  /** 版本号比较：a>b 返回 1，a<b 返回 -1，相等返回 0（按数字段逐段比较） */
  private compareVersion(a: string, b: string): number {
    const pa: string[] = a.split('.');
    const pb: string[] = b.split('.');
    const n: number = Math.max(pa.length, pb.length);
    for (let i = 0; i < n; i++) {
      const x: number = i < pa.length ? parseInt(pa[i], 10) : 0;
      const y: number = i < pb.length ? parseInt(pb[i], 10) : 0;
      if (x !== y) {
        return x > y ? 1 : -1;
      }
    }
    return 0;
  }

  /** 用系统浏览器打开更新页；站点未上线时给明确提示，不跳转到任何第三方地址 */
  private openUpdateSite(): void {
    if (AboutPage.DETAIL_PAGE_URL.length === 0) {
      this.getUIContext().getPromptAction().showToast({
        message: T('应用上架后可在应用市场查看与评价'),
        duration: 2200
      });
      return;
    }
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const want: Want = {
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: AboutPage.DETAIL_PAGE_URL
      };
      ctx.startAbility(want);
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: T('打开浏览器失败') });
    }
  }

  /** 检查更新胶囊：主题色液态玻璃（材质开=主题色叠层玻璃绿，关=主题色实底绿） */
  @Builder
  checkUpdateChip() {
    MaterialButton({
      btnRadius: 18,
      btnBg: Theme.colorOf(this.themeColor),
      btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      btnBorderW: GlassMaterial.borderWidth(),
      btnBorderC: GlassMaterial.borderColor(),
      btnTint: Theme.colorOf(this.themeColor),
      btnTintRatio: 0.55,
      btnOnClick: (): void => {
        this.checkUpdate();
      }
    }) {
      Row({ space: 5 }) {
        if (this.checkingUpdate) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color(Color.White)
        }
        Text(this.checkingUpdate ? T('检查中…') : T('检查更新'))
          .fontSize(13)
          .fontColor(Color.White)
      }
      .alignItems(VerticalAlign.Center)
      .padding({ left: 18, right: 18, top: 8, bottom: 8 })
    }
  }

  /** 「退出调试」红胶囊：调试模式开启时常驻（免去连点 5 次应用图标退出） */
  @Builder
  exitDebugChip() {
    MaterialButton({
      btnRadius: 18,
      btnBg: '#DB5252',
      btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
      btnBorderW: GlassMaterial.borderWidth(),
      btnBorderC: GlassMaterial.borderColor(),
      btnTint: '#DB5252',
      btnTintRatio: 0.85,
      btnOnClick: (): void => {
        this.confirmExitDebug();
      }
    }) {
      Text(T('退出调试'))
        .fontSize(13)
        .fontColor($r('sys.color.font_primary'))
        .padding({ left: 18, right: 18, top: 8, bottom: 8 })
    }
  }

  /** 链接行右侧展示用：去掉协议与末尾斜杠，过长的靠省略号截断 */
  private static shortUrl(url: string): string {
    let s: string = url;
    if (s.startsWith('https://')) {
      s = s.substring(8);
    } else if (s.startsWith('http://')) {
      s = s.substring(7);
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  @Builder
  linkRow(title: string, url: string) {
    Row() {
      Text(title)
        .fontSize(13)
        .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .layoutWeight(1)
        // 行高固定 38：折行的长仓库名会被垂直裁掉
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(AboutPage.shortUrl(url))
        .fontSize(12)
        .fontColor(Theme.colorOf(this.themeColor))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(38)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4, right: 4 })
    .borderRadius(8)
    .onClick(() => {
      // 所有开源链接直接用应用内网页打开（GitHub 页面在功能浏览模式下也可访问）
      AppState.webUrl = url;
      AppState.webTitle = title;
      AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
    })
  }

  /** 取消同意：询问是否清除数据 → 取消同意并退出应用（功能浏览模式不提供） */
  private cancelAgreement(): void {
    if (JwApi.USE_MOCK) {
      return;
    }
    this.getUIContext().getPromptAction().showDialog({
      title: T('取消同意'),
      message: T('取消同意后将无法使用本应用，下次打开需重新同意。是否同时清除本地数据？'),
      buttons: [
        // 用户指定配色：「清除数据并退出」红、「保留数据并退出」天蓝、「取消」绿
        { text: T('清除数据并退出'), color: '#DB5252' },
        { text: T('保留数据并退出'), color: '#1E90FF' },
        { text: T('取消'), color: '#4CAF50' }
      ]
    }).then((res) => {
      if (res.index === 2) {
        return;
      }
      if (res.index === 0) {
        DataStore.clearAll();
      }
      DataStore.clearPrivacyAgreed();
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      ctx.terminateSelf();
    });
  }

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.TopStart }) {
        // 二级页壁纸底层（无壁纸回 bg_page，不透下层）
        WallpaperFill()
        // 内容全屏：顶部占位随内容滚走，让上滑的内容进入悬浮顶栏下层
        Scroll() {
          Column() {
            // 顶栏占位（滚动时随内容滚走）：初始内容位于渐变顶栏下方
            Column()
              .width('100%')
              .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
            // 应用图标 + 名称 + 版本（连点 5 次进入隐藏调试模式）
            Column() {
              Image($r('app.media.startIcon'))
                .width(88)
                .height(88)
                .borderRadius(20)
                .backgroundColor('#FFFFFF').backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
                .onClick(() => {
                  this.onIconTapped();
                })
              Text(T('南依助手'))
                .fontSize(20)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                .margin({ top: 12 })
              Text(`版本 ${this.currentVersion()} · ${DeviceForm.describe()}`)
                .fontSize(12)
                .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
                .margin({ top: 4 })
                .textAlign(TextAlign.Center)
                .maxLines(2)
              // 工信部信管〔2023〕105 号第八条：App 须在「显著位置」标明备案编号，
              // 并在编号下方链接备案系统供公众查询。未标注会被应用市场审核驳回或已上架被下架。
              // 号码唯一真源是 AppIdentity.ICP_NUMBER；这里只负责显示，不写死号码。
              // 加「备案号」前缀是为了让审核员在壁纸背景上也能一眼认出这行是什么（词条已有多语言）。
              Text(`${T('备案号')}：${icpText()}`)
                .fontSize(11)
                .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
                .margin({ top: 4 })
                .textAlign(TextAlign.Center)
                .maxLines(2)
                .decoration({ type: hasIcp() ? TextDecorationType.Underline : TextDecorationType.None, color: WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode) })
                .onClick(() => {
                  // 备案号未下发时不可点，避免点出一个查不到的号码
                  if (!hasIcp()) {
                    return;
                  }
                  AppState.webUrl = ICP_QUERY_URL;
                  AppState.webTitle = T('备案查询');
                  AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
                })
              Text(T('仅供学习交流使用，严禁用于商业用途！'))
                .fontSize(11)
                .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
                .margin({ top: 8 })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Center)
            .padding({ top: 10, bottom: 16 })

            // 检查更新胶囊（应用介绍上方）；调试模式开启时右侧并列「退出调试」红胶囊
            Row({ space: 10 }) {
              this.checkUpdateChip()
              if (this.debugActive) {
                this.exitDebugChip()
              }
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .padding({ top: 2, bottom: 12 })

            // 应用简介（单独卡片）
            // MaterialCard 承载：材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时卡片底色让出；
            // 原来的 16vp 内边距走 cardPadding、12vp 下间距走 cardMargin。
            MaterialCard({
              cardRadius: 16,
              cardPadding: 16,
              cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
              cardBlur: GlassMaterial.cardBlur(),
              cardBorderW: GlassMaterial.cardBorderWidth(),
              cardBorderC: GlassMaterial.borderColor(),
              cardShadow: GlassMaterial.cardShadowStyle(),
              cardMargin: { bottom: 12 }
            }) {
            Column() {
              Text(T('南依助手（NJMU Helper）是一款专为南京医科大学学生打造的校园工具：原生鸿蒙开发，完全开源，完全免费，轻量小巧。课表、成绩、考试、学业、教室查询一站集成，南医新闻、校公众号随时掌握校园动态。数据来源于学校官方网页，不经过也不保存于非学校官方服务器。南依助手，让你的校园生活更便利！'))
                .fontSize(12)
                .lineHeight(20)
                .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                .textAlign(TextAlign.Center)
                .width('100%')
              // 独立开发者免责声明（红色醒目；措辞与 PrivacyText.ets 独立开发声明保持一致）
              Text(T('本应用由学生独立开发，非学校官方应用，与校方无任何隶属或合作关系！'))
                .fontSize(12)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                .fontColor('#DB5252')
                .textAlign(TextAlign.Center)
                .width('100%')
                .margin({ top: 8 })
            }
            .width('100%')
            }

            // 更新日志：只放最近一条（CHANGELOG_MAX = 1），其余历史都收进「更新日志」页
            ForEach(CHANGELOG_ALL.slice(0, CHANGELOG_MAX), (e: ChangelogItem) => {
              ChangelogCard({ version: e.version, date: e.date, items: e.items })
            }, (e: ChangelogItem) => e.version)

            // 入口：查看全部历史更新日志
            // 纯 Row + onClick 在智慧屏/键盘上是「够不着」的：必须显式可获焦并画出焦点框，
            // 否则遥控器按方向键会直接跳过这一行，历史版本就再也打不开。
            Row() {
              Text(T('更多更新日志 ›'))
                .fontSize(12)
                .fontColor(Theme.colorOf(this.themeColor))
            }
            .width('100%')
            .constraintSize({ minHeight: 40 })
            .justifyContent(FlexAlign.Center)
            .padding({ top: 2, bottom: 6 })
            .focusable(true)
            .focusOnTouch(false)
            .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
            .clickEffect({ level: ClickEffectLevel.LIGHT })
            .onClick(() => {
              AppState.stack.pushPath({ name: Const.ROUTE_CHANGELOG });
            })

            this.footer()

            // 支持与交流（用户群 / 赞赏）：两项都关时整卡不渲染
            if (Const.SHOW_USER_GROUP || Const.SHOW_DONATE) {
              this.supportCard()
            }

            // 重看新手引导：MaterialCard 与上下卡片同一套材质参数，行内左侧标题+说明、右侧箭头
            MaterialCard({
              cardRadius: 16,
              cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
              cardBlur: GlassMaterial.cardBlur(),
              cardBorderW: GlassMaterial.cardBorderWidth(),
              cardBorderC: GlassMaterial.borderColor(),
              cardShadow: GlassMaterial.cardShadowStyle(),
              cardMargin: { top: 14, bottom: 12 }
            }) {
            Row() {
              Column() {
                Text(T('重看新手引导'))
                  .fontSize(13)
                  .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                  .fontColor($r('app.color.text_primary'))
                Text(T('应用介绍与功能介绍，随时可以再看一遍'))
                  .fontSize(11.5)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 4 })
                  .maxLines(2)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Image($r('app.media.chevron_right'))
                .width(16)
                .height(16)
                .fillColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            .focusable(true)
            .focusOnTouch(false)
            .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
            .clickEffect({ level: ClickEffectLevel.LIGHT })
            .onClick(() => {
              this.showIntro = true;
            })
            }

            // 用户协议 & 隐私政策（居中，可分别查看）
            // MaterialCard 承载（居中卡片同样走材质卡；内边距挂内部内容容器、上下间距走 cardMargin）
            MaterialCard({
              cardRadius: 16,
              cardAlignItems: ItemAlign.Center,
              cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
              cardBlur: GlassMaterial.cardBlur(),
              cardBorderW: GlassMaterial.cardBorderWidth(),
              cardBorderC: GlassMaterial.borderColor(),
              cardShadow: GlassMaterial.cardShadowStyle(),
              cardMargin: { top: 14, bottom: 12 }
            }) {
            Column() {
              Row({ space: 22 }) {
                Text(T('《用户协议》'))
                  .fontSize(12)
                  .fontColor(Theme.colorOf(this.themeColor))
                  .onClick(() => {
                    AppState.stack.pushPath({ name: Const.ROUTE_TERMS });
                  })
                Text(T('《隐私政策》'))
                  .fontSize(12)
                  .fontColor(Theme.colorOf(this.themeColor))
                  .onClick(() => {
                    AppState.stack.pushPath({ name: Const.ROUTE_PRIVACY });
                  })
              }
              .margin({ top: 8 })

              // 取消同意（胶囊按钮：材质走 MaterialButton 的 Toggle 承载层，点击行为不变；
              // 原 .margin({ top: 12 }) 改走 btnMargin——尾随闭包之后不能再链式加属性）
              if (!JwApi.USE_MOCK) {
                MaterialButton({
                  btnRadius: 14,
                  btnBg: 'rgba(219,82,82,0.10)',
                  btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
                  btnBorderW: GlassMaterial.borderWidth(),
                  btnBorderC: GlassMaterial.borderColor(),
                  btnMargin: { top: 12 },
                  btnOnClick: () => {
                    this.cancelAgreement();
                  }
                }) {
                  Text(T('取消同意并退出'))
                    .fontSize(12)
                    .fontColor('#DB5252')
                    .padding({ left: 16, right: 16, top: 6, bottom: 6 })
                }
              }
            }
            .width('100%')
            .padding({ top: 12, bottom: 12, left: 16, right: 16 })
            }

            Column()
              .height(this.getUIContext().px2vp(this.bottomInsetPx) + 24)
          }
          .width('100%')
          // 超宽窗口把正文收回到可读宽度：关于页正文是长段落，全屏铺满时一行能到 60+ 字
          .padding({
            left: DeviceForm.bodySidePad(this.uiSizeClass, this.uiWinW),
            right: DeviceForm.bodySidePad(this.uiSizeClass, this.uiWinW),
            top: 4
          })
        }
        .scrollBar(BarState.Off)
        .width('100%')
        .height('100%')
        .align(Alignment.Top)
        .edgeEffect(EdgeEffect.Spring)
        .onDidScroll((_x: number, offY: number) => {
          NavImmersive.onScrollStep(offY);
        })
        .onScrollStop(() => { NavImmersive.onScrollStop(); })
        // 滚到顶一律全显：沉到底之后如果内容到顶了，用户视角就是「看不到东西了」，
        // 此时必须把顶栏/底栏还回来（官方 DynamicHide 也是这个规则）
        .onReachStart(() => { NavImmersive.revealFromEdge(); })

        // 「支持与交流」弹层的挂载点。
        // 刻意挂在独立节点上而不是 NavDestination：同一个组件多次 bindSheet 在部分版本
        // 只有最后一个生效，那样会把调试弹窗顶掉。这里 1×1 且透明，不参与布局。
        Column()
          .width(1)
          .height(1)
          .opacity(0)
          .bindSheet($$this.showSupportSheet, this.supportSheet(), {
            width: SheetUtil.sheetWidth(),
            preferType: SheetType.BOTTOM,
            height: SheetSize.FIT_CONTENT,
            dragBar: false,
            showClose: false,
            backgroundColor: Color.Transparent,
            blurStyle: sheetBlurStyle()
          })

        // 悬浮顶栏：主题色渐变到透明，内容可滚入其下层
        PageHeader({
          title: T('关于应用'),
          subtitle: T('南依助手'),
          onBack: () => {
            AppState.stack.pop();
          }
        })

        // 重看引导覆盖层：整页盖在本页之上，不进路由栈
        if (this.showIntro) {
          OnboardingPage({
            review: true,
            onClose: () => {
              this.showIntro = false;
            }
          })
        }
      }
      .width('100%')
      .height('100%')
      // 全局壁纸：二级页根背景透明，透出主框架底层壁纸（无壁纸时由 MainView 底层纯色兜底）
      .backgroundColor(Color.Transparent)
    }
    .backgroundColor($r('app.color.bg_page'))
    .hideTitleBar(true)
    // 重看引导开着时，系统返回只作用于覆盖层：自增 gateBackTick 由引导页自己
    // 「先退一步、第 1 步再关」，避免一按返回就整页 pop 掉关于页
    .onBackPressed(() => {
      if (this.showIntro) {
        AppStorage.setOrCreate('gateBackTick', (AppStorage.get<number>('gateBackTick') ?? 0) + 1);
        return true;
      }
      return false;
    })
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
    .width('100%')
    .height('100%')
    // 调试模式密码输入弹窗（连点图标 5 次触发）
    .bindSheet($$this.showDebugSheet, this.debugSheet(), {
      width: SheetUtil.sheetWidth(),
      preferType: SheetType.BOTTOM,
      height: SheetSize.FIT_CONTENT,
      dragBar: false,
      // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
      showClose: false,
      // 必须显式透明：BindOptions.backgroundColor 默认 Color.White，而沉浸光感材质的视觉层级位于
      // backgroundColor **之下**，白底会把面板材质整块盖住（表现为「弹窗一点光感都没有」）。
      backgroundColor: Color.Transparent,
      blurStyle: sheetBlurStyle()
    })
  }

  /** 隐藏调试入口：输入密码开启对应模式的调试能力（功能浏览=联网；真实登录=日志） */
  @Builder
  debugSheet() {
    // 弹窗内容套 MaterialSheetPanel：bindSheet 自身的 systemMaterial 挂在面板上、内容区不生效，
    // 由 MaterialSheetPanel 的 Toggle 承载层渲染材质；配套要求是 bindSheet 显式 backgroundColor: Color.Transparent。
    // 本弹窗高度随内容（SheetSize.FIT_CONTENT），传 panelFillHeight: false（不写 height('100%')，避免被撑成整屏）。
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelFillHeight: false, panelShowClose: true, panelOnClose: (): void => { this.showDebugSheet = false; } }) {
    Column() {
      Text(T('调试模式'))
        .fontSize(17)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .margin({ top: 16, bottom: 8 })

      Text(JwApi.USE_MOCK ? T('输入密码以开启功能浏览模式的联网能力') : T('输入密码以开启日志调试（收集使用日志）'))
        .fontSize(12)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .width('100%')
        .margin({ bottom: 12 })

      // 密码输入框：TextInput 属表单控件，不能走 Toggle 承载层 → Stack 兄弟结构：
      // MaterialCardLayer 纯视觉承载层画沉浸光感（受全局开关控制），输入框自身透明底；
      // 材质关闭时回落原 comp_background_tertiary 实色底（与全站输入框一致）。
      Stack() {
        if (materialActive()) {
          MaterialCardLayer({ layerRadius: $r('sys.float.corner_radius_level12'), layerShadow: false })
        }
        TextInput({ text: this.debugPwd, placeholder: T('请输入密码') })
          .height(48)
          .enterKeyType(EnterKeyType.Done)
          .borderRadius($r('sys.float.corner_radius_level12'))
          .fontSize($r('sys.float.Body_L'))
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Regular : AppearanceStore.fontWeight(FontWeight.Regular))
          .backgroundColor(materialActive() ? Color.Transparent : $r('sys.color.comp_background_tertiary'))
          .caretStyle({ color: $r('sys.color.font_emphasize') })
          .type(InputType.Normal)
          .fontColor(Theme.colorOf(this.themeColor))
          .placeholderFont({ size: $r('sys.float.Body_L'), weight: FontWeight.Regular })
          .width('100%')
          .onChange((v: string) => {
            this.debugPwd = v;
          })
          .onSubmit(() => {
            this.submitDebugPwd();
          })
      }
      .width('100%')
      .borderRadius($r('sys.float.corner_radius_level12'))

      // 确认按钮：材质走 MaterialButton 的 Toggle 承载层（普通 Button 直接挂材质真机不渲染）；
      // 绿色语义在材质生效时靠 btnTint 叠回（比例 0.85），文字随系统深浅色自动黑白
      MaterialButton({
        btnRadius: 20,
        btnBg: $r('app.color.brand'),
        btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
        btnBorderW: GlassMaterial.borderWidth(),
        btnBorderC: GlassMaterial.borderColor(),
        btnTint: '#0A66C2',
        btnTintRatio: 0.85,
        btnMargin: { top: 12, bottom: 16 },
        btnOnClick: () => {
          this.submitDebugPwd();
        }
      }) {
        Text(T('确认'))
          .fontSize(14)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .fontColor($r('sys.color.font_primary'))
          .width('100%')
          .height(40)
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20 })
    }
  }
}