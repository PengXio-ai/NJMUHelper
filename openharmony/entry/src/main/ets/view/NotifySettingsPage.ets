/**
 * 通知与提醒设置页
 *
 * 内容：
 *  - 顶部权限提示条（通知未授权时显示，可一键去系统设置）
 *  - 总开关（默认关，开启时才申请通知权限并排程）
 *  - 课前提醒 / 实况窗 / 新成绩 / 教务公告 / 考试临近 / 后台自动刷新
 *  - 提前提醒分钟、实况窗收起延迟、滚动窗口天数
 *  - 底部：实况窗能力状态 + 提醒条数诊断（便于排查）
 *
 * 交互原则：任何一个开关变化都立即调用 NotifyScheduler.rescheduleAll('settings')，
 * 关闭时由 Scheduler 内部成对撤销（撤提醒 / 停实况窗 / 停后台任务）。
 */
import { DeviceForm } from '../common/DeviceForm';
import { common } from '@kit.AbilityKit';
import { AppState } from '../common/AppState';
import { PageHeader } from './common/UiKit';
import { MaterialCard } from './common/MaterialCard';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperFill } from './common/WallpaperFill';
import { Theme } from '../common/ThemeUtil';
import { DataStore } from '../common/DataStore';
import { LogStore } from '../common/LogStore';
import { NotifySettings } from '../common/NotifySettings';
import { NotifyScheduler } from '../common/NotifyScheduler';
import { PushNotifier } from '../common/PushNotifier';
import { ReminderGateway } from '../common/ReminderGateway';
import { LiveViewGateway } from '../common/LiveViewGateway';
import { T } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';

/**
 * 开关行。
 *
 * 为什么必须是 @Component 而不是 @Builder：@Builder 的按值传参在 ArkUI 里不会随状态变化重建，
 * 参数改了界面也不刷新（表现为"点了没反应，退出重进才变"）。@Link 双向 + @Prop 派生才是正解。
 */
@Component
struct NotifySwitchRow {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  title: string = '';
  desc: string = '';
  @Link isOn: boolean;
  @Prop disabled: boolean = false;
  @StorageProp('themeColor') themeColor: string = 'green';
  onToggle: (v: boolean) => void = () => {
  };

  /**
   * 唯一的状态切换入口（行点击调用）。
   *
   * 先回写再回调：界面立刻跟随；父级若判定不允许（如权限被拒）会再改回来。
   */
  private applyToggle(v: boolean): void {
    if (this.disabled) {
      return;
    }
    this.isOn = v;
    this.onToggle(v);
  }

  build() {
    // 这一行含 Toggle 交互控件 → cardGlow:false（跟手流光会写 @State 打断 Toggle 交互）；整卡不做按压缩放。
    MaterialCard({
      cardRadius: 12,
      cardDirection: FlexDirection.Row,
      cardAlignItems: ItemAlign.Center,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMaterialShadow: false,
      cardGlow: false,
      cardClickEffect: false,
      cardMargin: { bottom: 8 }
    }) {
      Row() {
        Column() {
          Text(this.title)
            .fontSize(15)
            .fontColor(this.disabled ? $r('app.color.text_tertiary') : $r('app.color.text_primary'))
          if (this.desc.length > 0) {
            Text(this.desc)
              .fontSize(11)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: 3 })
              .maxLines(2)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.isOn })
          .enabled(!this.disabled)
          .selectedColor(Theme.colorOf(this.themeColor))
          // 点击穿透到整行：唯一入口见下面的 Row.onClick。
          // 不能让开关自己也接手势——行点击改 isOn 后状态回流，开关的 onChange 会再回调一次
          // （权限弹窗会连弹两遍、存盘也写两遍）。
          .hitTestBehavior(HitTestMode.None)
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      // 整行即开关：原来只有右下角那个小开关能点，点标题没反应
      .onClick(() => {
        this.applyToggle(!this.isOn);
      })
      .focusable(!this.disabled)
      .focusOnTouch(false)
    }
  }
}

/** 参数选择行（同上的原因，不能用 @Builder 传 current） */
@Component
struct NotifyChipRow {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  label: string = '';
  options: number[] = [];
  suffix: string = '';
  @Prop current: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  onPick: (v: number) => void = () => {
  };

  build() {
    // 材质承载：材质生效时让出卡片底色/磨砂/亮边/阴影，关闭光感回落原来的实色卡。
    MaterialCard({
      cardRadius: 12,
      cardDirection: FlexDirection.Column,
      cardAlignItems: ItemAlign.Start,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMaterialShadow: false,
      cardGlow: false,
      cardClickEffect: false,
      cardMargin: { bottom: 8 }
    }) {
      Column() {
        Text(this.label)
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.options, (v: number) => {
            Text(`${v}${this.suffix}`)
              .fontSize(12)
              .fontColor(this.current === v ? Theme.onColor(Theme.colorOf(this.themeColor)) : $r('app.color.text_secondary'))
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .backgroundColor(this.current === v ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'))
              .borderRadius(14)
              .margin({ right: 8, bottom: 4 })
              .onClick(() => {
                this.onPick(v);
              })
            // key 带上"是否选中"：ForEach 对 key 未变的项不会重新执行 itemGenerator，
            // 只写 `${v}` 会让选中态永远停在首次渲染的颜色上
          }, (v: number) => `${v}_${this.current === v ? 1 : 0}`)
        }
        .width('100%')
        .margin({ top: 4 })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    }
  }
}

@Component
export struct NotifySettingsPage {
  /** 窗口档位 / 窗口宽：超宽窗口把正文居中收窄（见 DeviceForm.bodySidePad） */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  @StorageProp('uiWinW') uiWinW: number = 0;
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 深色模式：告警条要做「实底 + 反色字」，字色必须按模式切（见 alertOnColor） */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;

  @State masterOn: boolean = false;
  @State classOn: boolean = false;
  @State liveOn: boolean = false;
  @State scoreOn: boolean = false;
  @State noticeOn: boolean = false;
  @State examOn: boolean = false;
  @State bgOn: boolean = false;
  /** 后台保持登录态（独立于通知总开关，默认开） */
  @State sessionOn: boolean = true;
  /** 通知正文是否显示明细（默认关＝脱敏，见 NotifySettings.detail） */
  @State detailOn: boolean = false;
  @State leadMin: number = 30;
  @State graceMin: number = 10;
  @State horizonDays: number = 3;
  @State notifyEnabled: boolean = false;
  @State reminderCount: number = 0;
  @State busy: boolean = false;

  /** 页面是否已销毁（延迟回调不再写状态） */
  private disposed: boolean = false;

  aboutToAppear(): void {
    this.disposed = false;
    this.reload();
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  private reload(): void {
    this.masterOn = NotifySettings.master();
    this.classOn = NotifySettings.classReminder();
    this.liveOn = NotifySettings.liveView();
    this.scoreOn = NotifySettings.score();
    this.noticeOn = NotifySettings.notice();
    this.examOn = NotifySettings.exam();
    this.bgOn = NotifySettings.bgRefresh();
    this.sessionOn = NotifySettings.autoRenew();
    this.detailOn = NotifySettings.detail();
    this.leadMin = NotifySettings.leadMinutes();
    this.graceMin = NotifySettings.liveViewGrace();
    this.horizonDays = NotifySettings.horizonDays();
    this.notifyEnabled = PushNotifier.enabled();
    ReminderGateway.count().then((n: number) => {
      this.reminderCount = n;
    });
  }

  /** 改任意设置后统一重排 */
  private async apply(): Promise<void> {
    this.busy = true;
    try {
      await NotifyScheduler.rescheduleAll('settings');
    } finally {
      this.busy = false;
      this.reload();
      NotifySettingsPage.broadcastChanged();
      // 排程是异步的：稍后再取一次条数，否则"已排程 N 条"停在旧值
      setTimeout(() => {
        if (!this.disposed) {
          this.reload();
        }
      }, 900);
    }
  }

  /** 通知"我的"页刷新摘要（该页是常驻 Tab，不会重新 aboutToAppear） */
  private static broadcastChanged(): void {
    const n: number = AppStorage.get<number>('notifyRev') ?? 0;
    AppStorage.setOrCreate<number>('notifyRev', n + 1);
  }

  /** 打开总开关：先申请通知权限 + 建槽，再排程 */
  private async enableMaster(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const ok: boolean = await PushNotifier.requestPermission(ctx);
    if (!ok) {
      // 没有通知权限时不能"开启"：否则开关显示已开，提醒却一条都送不出去
      this.masterOn = false;
      this.notifyEnabled = false;
      this.getUIContext().getPromptAction().showToast({
        message: T('未获得通知权限，已保持关闭；可点上方「去开启」到系统设置授权'),
        duration: 2800
      });
      return;
    }
    await PushNotifier.ensureSlot();
    NotifySettings.setMaster(true);
    this.masterOn = true;
    this.notifyEnabled = true;
    await this.apply();
  }

  private async disableMaster(): Promise<void> {
    NotifySettings.setMaster(false);
    this.masterOn = false;
    await this.apply();
  }

  /** 发送一条测试通知（验证权限/渠道）；未授权则引导申请 */
  /** 清空本应用全部提醒并重排（解决"系统名额被历史提醒占满"导致排不上） */
  private async rebuildReminders(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      await ReminderGateway.resetAll();
      await NotifyScheduler.rescheduleAll('manual');
      this.getUIContext().getPromptAction().showToast({ message: T('已清空并重建提醒'), duration: 2000 });
    } finally {
      this.busy = false;
      this.reload();
      NotifySettingsPage.broadcastChanged();
    }
  }

  private async sendTest(): Promise<void> {
    if (!this.notifyEnabled) {
      this.goSystemSettings();
      return;
    }
    const ok: boolean = await PushNotifier.push({
      id: 1999,
      group: 'test',
      title: T('测试通知'),
      text: T('如果你看到这条通知，说明提醒功能已就绪'),
      open: 'schedule'
    });
    this.getUIContext().getPromptAction().showToast({
      message: ok ? T('已发送，请查看通知栏') : T('发送失败，请检查通知权限')
    });
  }

  private goSystemSettings(): void {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    PushNotifier.requestPermission(ctx).then((ok: boolean) => {
      this.notifyEnabled = ok;
    });
  }

  /**
   * 告警实底上的字色。
   *
   * `state_danger` 在浅色模式是深红 #C43A2C（压白字 5.0:1），深色模式是浅红 #F08484
   * （压白字只有 1.9:1，等于看不见）—— 所以按模式给字色，别写死白。
   */
  private alertOnColor(): string {
    return this.isDarkMode ? '#0D1218' : '#FFFFFF';
  }

  @Builder
  sectionTitle(text: string) {
    Text(text)
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      // 分组标题是"要读的结构"，不是脚注：text_tertiary 对页底只有 3.3:1，与它下面
      // 主文字的 text_primary 拉开后看着像没加载完。统一提到 text_secondary。
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .margin({ top: 16, bottom: 6, left: 4 })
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

            // 权限提示：原来是「硬编码 #B3261E + 10% 红底」，深色模式下红底压在深页面上几乎看不见，
            // 浅色模式下也只是块淡淡的粉 —— 一进页面最该被看到的一条反而最不显眼。
            // 改成实底告警色 + 反色字（浅色模式白字、深色模式深字，见 alertOnColor）。
            if (!this.notifyEnabled) {
              Row() {
                Text(T('系统通知权限未开启，提醒与通知无法送达'))
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.alertOnColor())
                  .layoutWeight(1)
                Text(T('去开启'))
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.alertOnColor())
                  .padding({ left: 10, right: 10, top: 3, bottom: 3 })
                  .borderRadius(10)
                  .border({ width: 1, color: this.alertOnColor() })
                  .onClick(() => {
                    this.goSystemSettings();
                  })
              }
              .width('100%')
              .padding({ left: 12, right: 12, top: 10, bottom: 10 })
              .backgroundColor($r('app.color.state_danger'))
              .borderRadius(12)
              .margin({ bottom: 10 })
            }

            this.sectionTitle(T('总开关'))
            NotifySwitchRow({
              title: T('通知与提醒'),
              desc: T('开启后才会排程课前提醒与后台检查'),
              isOn: $masterOn,
              onToggle: (v: boolean) => {
                if (v) {
                  this.enableMaster();
                } else {
                  this.disableMaster();
                }
              }
            })

            this.sectionTitle(T('提醒内容'))
            NotifySwitchRow({
              title: T('课前提醒'),
              desc: T('上课前推送提醒，即使应用未打开也会准时送达'),
              isOn: $classOn,
              disabled: !this.masterOn,
              onToggle: (v: boolean) => {
                NotifySettings.setClassReminder(v);
                this.apply();
              }
            })
            NotifySwitchRow({
              title: T('实况窗'),
              desc: T('上课前显示倒计时，上课 10 分钟后自动收起'),
              isOn: $liveOn,
              disabled: !this.masterOn,
              onToggle: (v: boolean) => {
                NotifySettings.setLiveView(v);
                this.apply();
              }
            })
            NotifySwitchRow({
              title: T('新成绩公布'),
              desc: T('后台检查到新成绩时通知'),
              isOn: $scoreOn,
              disabled: !this.masterOn,
              onToggle: (v: boolean) => {
                NotifySettings.setScore(v);
                this.apply();
              }
            })
            NotifySwitchRow({
              title: T('教务公告'),
              desc: T('教务处发布新通知时提醒'),
              isOn: $noticeOn,
              disabled: !this.masterOn,
              onToggle: (v: boolean) => {
                NotifySettings.setNotice(v);
                this.apply();
              }
            })
            NotifySwitchRow({
              title: T('考试临近'),
              desc: T('考试前 7 天、3 天、1 天各提醒一次'),
              isOn: $examOn,
              disabled: !this.masterOn,
              onToggle: (v: boolean) => {
                NotifySettings.setExam(v);
                this.apply();
              }
            })
            NotifySwitchRow({
              title: T('后台自动刷新'),
              desc: T('系统空闲时检查（通常几小时一次，时间不精确）'),
              isOn: $bgOn,
              disabled: !this.masterOn,
              onToggle: (v: boolean) => {
                NotifySettings.setBgRefresh(v);
                this.apply();
              }
            })
            // 这个开关**不受总开关约束**：它管的是「下次打开要不要重新登录」，
            // 不是通知。挂在总开关下会让"关推送"的人顺带丢掉自动登录。
            NotifySwitchRow({
              title: T('保持登录状态'),
              desc: T('后台静默维持登录态，并在登录凭据到期前自动续期；不发送任何通知'),
              isOn: $sessionOn,
              onToggle: (v: boolean) => {
                NotifySettings.setAutoRenew(v);
                this.apply();
              }
            })

            this.sectionTitle(T('隐私'))
            NotifySwitchRow({
              title: T('通知显示明细'),
              desc: T('开启后通知正文会写出课程名、通知标题与考场；关闭则只给数量，锁屏上不暴露具体内容'),
              isOn: $detailOn,
              disabled: !this.masterOn,
              onToggle: (v: boolean) => {
                NotifySettings.setDetail(v);
                // 只影响文案，不影响排程
              }
            })

            this.sectionTitle(T('时间参数'))
            NotifyChipRow({
              label: T('提前提醒'),
              options: NotifySettings.LEAD_OPTIONS,
              current: this.leadMin,
              suffix: T(' 分钟'),
              onPick: (v: number) => {
                NotifySettings.setLeadMinutes(v);
                this.apply();
              }
            })
            NotifyChipRow({
              label: T('实况窗上课后收起'),
              options: NotifySettings.GRACE_OPTIONS,
              current: this.graceMin,
              suffix: T(' 分钟'),
              onPick: (v: number) => {
                NotifySettings.setLiveViewGrace(v);
                this.apply();
              }
            })
            NotifyChipRow({
              label: T('滚动排程窗口'),
              options: NotifySettings.HORIZON_OPTIONS,
              current: this.horizonDays,
              suffix: T(' 天'),
              onPick: (v: number) => {
                NotifySettings.setHorizonDays(v);
                this.apply();
              }
            })

            // 诊断
            this.sectionTitle(T('状态'))
            MaterialCard({
              cardRadius: 12,
              cardAlignItems: ItemAlign.Start,
              cardPadding: 14,
              cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
              cardBlur: GlassMaterial.cardBlur(),
              cardBorderW: GlassMaterial.cardBorderWidth(),
              cardBorderC: GlassMaterial.borderColor(),
              cardShadow: GlassMaterial.cardShadowStyle(),
              cardMaterialShadow: false,
              cardGlow: false,
              cardClickEffect: false
            }) {
              Text(LiveViewGateway.diagnostics())
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
              Text(`已排程课前提醒：${this.reminderCount < 0 ? '未知' : `${this.reminderCount} 条`}${this.busy ? '（更新中…）' : ''}`)
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .margin({ top: 4 })
              Text(T('说明：在系统设置里"强行停止"本应用后提醒会暂停，重新打开即恢复。'))
                .fontSize(11)
                .fontColor($r('app.color.text_tertiary'))
                .width('100%')
                .margin({ top: 8 })
              // 兜底：名额被历史提醒占满、怎么都排不上时，一键清空本应用提醒再重建
              Text(T('重建全部课前提醒'))
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .textAlign(TextAlign.Center)
                .height(36)
                .margin({ top: 8 })
                .backgroundColor($r('app.color.bg_chip'))
                .borderRadius(18)
                .enabled(!this.busy)
                .onClick(() => {
                  this.rebuildReminders();
                })

              // 诊断：发一条测试通知，验证权限与渠道是否正常
              Text(this.notifyEnabled ? T('发送测试通知') : T('开启系统通知权限'))
                .fontSize(13)
                .fontColor(Theme.colorOf(this.themeColor))
                .width('100%')
                .textAlign(TextAlign.Center)
                .height(36)
                .margin({ top: 10 })
                .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.10))
                .borderRadius(18)
                .onClick(() => {
                  this.sendTest();
                })
            }

            Text('')
              .height(30 + this.getUIContext().px2vp(this.bottomInsetPx))
          }
          .width('100%')
          .padding({ left: DeviceForm.bodySidePad(this.uiSizeClass, this.uiWinW), right: DeviceForm.bodySidePad(this.uiSizeClass, this.uiWinW) })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .onScroll((_x: number, offY: number) => {
          NavImmersive.onScrollStep(offY);
        })
        .onScrollStop(() => { NavImmersive.onScrollStop(); })
        // 滚到顶一律全显：沉到底之后如果内容到顶了，用户视角就是「看不到东西了」，
        // 此时必须把顶栏/底栏还回来（官方 DynamicHide 也是这个规则）
        .onReachStart(() => { NavImmersive.revealFromEdge(); })

        PageHeader({
          title: T('通知与提醒'),
          onBack: () => {
            AppState.stack.pop();
          }
        })
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    // 从系统通知设置返回、或页面重新可见时，重读权限与实际排程数量
    .onShown(() => {
      this.reload();
      // 从系统设置授权后回来，补一次排程（总开关未开时无需重排）
      if (NotifySettings.master()) {
        NotifyScheduler.rescheduleAll('settings').catch(() => {
        });
      }
    })
  }
}
