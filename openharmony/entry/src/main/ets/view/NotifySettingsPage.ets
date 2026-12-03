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
import { promptAction } from '@kit.ArkUI';
import { AppState } from '../common/AppState';
import { PageHeader } from './common/UiKit';
import { MaterialCard } from './common/MaterialCard';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperFill } from './common/WallpaperFill';
import { Theme } from '../common/ThemeUtil';
import { DataStore } from '../common/DataStore';
import { LogStore } from '../common/LogStore';
import { NotifySettings } from '../common/NotifySettings';
import { NotifyScheduler, RescheduleResult } from '../common/NotifyScheduler';
import { PushNotifier } from '../common/PushNotifier';
import { NotifyLevel } from '../model/NotifyModels';
import { ReminderGateway } from '../common/ReminderGateway';
import { CalendarReminder } from '../common/CalendarReminder';
import { LiveViewGateway, LiveViewStatus } from '../common/LiveViewGateway';
import { T } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';

/**
 * 行内状态语气常量。
 *
 * ⚠ 语气必须**由调用点显式给出**，不能像旧实现那样靠「译文子串匹配」判断：
 *   `T()` 返回的是**当前语言**的译文，切到英文/日文后 `'失败'` 这个子串根本不存在，
 *   于是所有告警都会退化成灰色普通文本 —— 用户看到 "Rebuild failed" 却是无所谓的灰色。
 *   凡是「拿 T() 的输出当判断依据」的写法，全项目都不该出现。
 */
const TONE_INFO: number = 0;
const TONE_WARN: number = 1;
const TONE_OK: number = 2;

/** 一句话 + 语气（`noteOf` 的返回类型） */
interface StatusNote {
  text: string;
  kind: number;
}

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
  desc: string = '';
  options: number[] = [];
  suffix: string = '';
  @Prop current: number = 0;
  /** 是否在候选末尾追加「自定义」入口（当前值不在候选里时显示为已选中的自定义值） */
  customEnabled: boolean = false;
  @StorageProp('themeColor') themeColor: string = 'green';
  onPick: (v: number) => void = () => {
  };
  onCustom: () => void = () => {
  };

  /** 当前值是否落在候选列表内（决定「自定义」chip 是否高亮） */
  private inOptions(): boolean {
    return this.options.indexOf(this.current) >= 0;
  }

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
        if (this.desc.length > 0) {
          Text(this.desc)
            .fontSize(11)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: 3 })
        }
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
          if (this.customEnabled) {
            Text(this.inOptions() ? T('自定义') : `${this.current}${this.suffix}`)
              .fontSize(12)
              .fontColor(this.inOptions() ? $r('app.color.text_secondary') : Theme.onColor(Theme.colorOf(this.themeColor)))
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .backgroundColor(this.inOptions() ? $r('app.color.bg_chip') : Theme.colorOf(this.themeColor))
              .borderRadius(14)
              .margin({ right: 8, bottom: 4 })
              .onClick(() => {
                this.onCustom();
              })
          }
        }
        .width('100%')
        .margin({ top: 4 })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    }
  }
}

/**
 * 提醒通道选择行（自动 / 系统日历 / 系统代理提醒）。
 *
 * 为什么必须让用户看见并可选：手机 / 平板上的**代理提醒受管控**（官方：普通应用
 * 没有代理提醒权益时，提醒数量上限被当成 0），发布第一条就抛 1700002；
 * 而**系统日历**不需要任何审核，代价只是课程会出现在系统日历里。
 * 不给选择的话，用户只能看到"排程失败"却不知道该等权益还是换方式。
 */
@Component
struct NotifyChannelRow {
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 'auto' / 'calendar' / 'proxy' */
  @Prop current: string = 'auto';
  /** 日历读写权限是否已授予（未授予时给出「去授权」按钮） */
  @Prop calGranted: boolean = false;
  onPick: (v: string) => void = () => {
  };
  onGrant: () => void = () => {
  };

  /** 候选通道（顺序＝推荐顺序） */
  private options(): string[] {
    return [NotifySettings.CH_AUTO, NotifySettings.CH_CALENDAR, NotifySettings.CH_PROXY];
  }

  private labelOf(v: string): string {
    if (v === NotifySettings.CH_CALENDAR) {
      return T('系统日历');
    }
    if (v === NotifySettings.CH_PROXY) {
      return T('系统代理提醒');
    }
    return T('自动');
  }

  build() {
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
        Text(T('提醒方式'))
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
        Text(T('「自动」会先试系统代理提醒，被系统管控时自动改用系统日历'))
          .fontSize(11)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 3 })
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.options(), (v: string) => {
            Text(this.labelOf(v))
              .fontSize(12)
              .fontColor(this.current === v
                ? Theme.onColor(Theme.colorOf(this.themeColor))
                : $r('app.color.text_secondary'))
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .backgroundColor(this.current === v
                ? Theme.colorOf(this.themeColor)
                : $r('app.color.bg_chip'))
              .borderRadius(14)
              .margin({ right: 8, bottom: 4 })
              .onClick(() => {
                this.onPick(v);
              })
            // key 必须含"是否选中"：ForEach 对 key 未变的项不重跑 itemGenerator，
            // 只写 `${v}` 会让选中态停首次渲染的颜色（本项目已踩七次）
          }, (v: string) => `${v}_${this.current === v ? 1 : 0}`)
        }
        .width('100%')
        .margin({ top: 4 })

        // 走日历时必须先拿到日历读写权限，否则一条都写不进去
        if (this.current === NotifySettings.CH_CALENDAR && !this.calGranted) {
          Row() {
            Text(T('未授予日历权限，课程无法写入系统日历'))
              .fontSize(11)
              .fontColor($r('app.color.text_tertiary'))
              .layoutWeight(1)
            Text(T('去授权'))
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.colorOf(this.themeColor))
              .padding({ left: 10, right: 10, top: 3, bottom: 3 })
              .borderRadius(10)
              .border({ width: 1, color: Theme.colorOf(this.themeColor) })
              .onClick(() => {
                this.onGrant();
              })
          }
          .width('100%')
          .margin({ top: 6 })
        }
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    }
  }
}

/**
 * 自定义提前提醒时长弹窗。
 *
 * 用 `@CustomDialog` 而不是 `bindSheet`：本项目里 bindSheet 要额外挂 `MaterialSheetPanel` 承载
 * 沉浸光感、还要显式透明底，一旦漏掉就变成一块不透明白板；考试页的「设置考试提醒」已经是
 * `@CustomDialog` 的成熟范式，这里跟它保持一致，风险更低。
 *
 * ⚠ `InputType.Number` **不接受负号**，所以范围校验必须放在提交时（`onConfirm` 里做），
 *   不能在输入过程中拦 —— 拦了用户连 "-5" 都打不出来，反而看不出错在哪。
 */
@CustomDialog
struct LeadMinutesDialog {
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  controller?: CustomDialogController;
  /** 输入中的原始字符串（不即时转 number：空串转出来是 NaN，会把输入框清空） */
  @State input: string = '30';
  /** 提交回调：参数是原始字符串，校验交给调用方唯一入口 */
  onConfirm: (raw: string) => void = () => {
  };

  aboutToAppear(): void {
    // 每次打开都读当前生效值：不要在构造时捕获，父级改过之后捕获值会过期
    this.input = `${NotifySettings.leadMinutes()}`;
  }

  build() {
    Column() {
      Text(T('自定义提前提醒'))
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .width('100%')

      Text(T('提前 {0}~{1} 分钟，超出范围会回到 {2} 分钟',
        NotifySettings.LEAD_MIN, NotifySettings.LEAD_MAX, NotifySettings.LEAD_DEFAULT))
        .fontSize(11)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: 4 })

      Row({ space: 8 }) {
        TextInput({ text: this.input, placeholder: `${NotifySettings.LEAD_DEFAULT}` })
          .type(InputType.Number)
          .maxLength(3)
          .height(44)
          .layoutWeight(1)
          .borderRadius(12)
          .fontSize(15)
          .backgroundColor($r('app.color.bg_chip'))
          .caretStyle({ color: Theme.colorOf(this.themeColor) })
          .onChange((v: string) => {
            this.input = v;
          })
        Text(T('分钟'))
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .margin({ top: 14 })

      // 生效规则：不写清楚，用户改完发现「系统日历里旧提醒消失了」一定会当 bug 报上来
      Column() {
        Text(T('改动立即生效，规则如下：'))
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
        Text(T('· 只影响还没开始上课的课，正在进行的那张卡片不会动'))
          .fontSize(11)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 3 })
        Text(T('· 提醒的编号会重新生成，系统日历里旧的条目会消失，这是正常的'))
          .fontSize(11)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 3 })
        Text(T('· 同一个提醒 24 小时内不会重复响'))
          .fontSize(11)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 3 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .margin({ top: 12 })

      Row({ space: 10 }) {
        Text(T('取消'))
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .height(38)
          .textAlign(TextAlign.Center)
          .backgroundColor($r('app.color.bg_chip'))
          .borderRadius(19)
          .onClick(() => {
            this.controller?.close();
          })
        // 主题色实底上的字一律走 onColor，禁写死 #FFFFFF（深色主题下会看不清）
        Text(T('确定'))
          .fontSize(14)
          .fontColor(Theme.onColor(Theme.colorOf(this.themeColor)))
          .layoutWeight(1)
          .height(38)
          .textAlign(TextAlign.Center)
          .backgroundColor(Theme.colorOf(this.themeColor))
          .borderRadius(19)
          .onClick(() => {
            this.onConfirm(this.input);
            this.controller?.close();
          })
      }
      .width('100%')
      .margin({ top: 16 })
    }
    .width('86%')
    .padding(20)
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius(18)
  }
}

@Component
export struct NotifySettingsPage {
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
  /**
   * 「保持登录状态」（`NotifySettings.autoRenew()`）。
   * ⚠ 它**不受 masterOn 约束** —— 管的是「下次打开要不要重新登录」，不是通知。
   * 挂在总开关下会让"关推送"的人顺带丢掉自动登录。
   */
  @State sessionOn: boolean = true;
  /** 通知正文是否显示明细（默认关＝脱敏，见 NotifySettings.detail） */
  @State detailOn: boolean = false;
  /** 提醒通道（'auto' / 'calendar' / 'proxy'） */
  @State channelMode: string = 'auto';
  /** 日历读写权限是否已授予（走日历通道的前提） */
  @State calGranted: boolean = false;
  @State leadMin: number = 30;
  @State graceMin: number = 10;
  /** 考试实况窗提前量（分钟） */
  @State examLeadMin: number = 120;
  /**
   * 实况窗状态：拆成三个标量（`@State` 存对象后改内部字段不触发重建）。
   * `lvState` 是枚举串（'active'/'ready'/'off'/'fallback'/'unsupported'），
   * 配色按它分派 —— **不要**去匹配 `lvTitle` 里的译文子串，切语言就失效。
   */
  @State lvState: string = 'off';
  @State lvTitle: string = '';
  @State lvDetail: string = '';
  /** 诊断详情是否展开（默认收起，保持一屏能看完设置项） */
  @State showDiagMore: boolean = false;
  @State notifyEnabled: boolean = false;
  /**
   * 系统里实际存在的本模块提醒条数。
   * -1 = 未知（读不到），-2 = 尚未开始读。
   * 旧实现用 0 兜底，于是「还没读出来」与「真的一条都没有」在界面上无法区分。
   */
  @State reminderCount: number = -2;
  @State busy: boolean = false;
  /**
   * 重建/重排的行内状态文案（替代"点完什么都没变"）。
   *
   * ⚠ 拆成「文案 + 语气」两个标量而不是一个对象：`@State` 对对象**内部字段**的变化不敏感，
   *   必须整体替换才重建；拆开后每个字段各走各的依赖，颜色随文案同步刷新不会漏。
   */
  @State statusText: string = '';
  @State statusKind: number = 0;
  /**
   * 上次排程失败的系统错误码文案（'' = 没有失败）。
   *
   * 为什么单独存：`noteOf()` 的文案是给人看的「结果」，而错误码是给排查用的「依据」。
   * 只显示「系统提醒名额已满」时，无法区分到底是真超限（1700002）还是通知被关（1700001），
   * 而这两者的处理方式完全相反。
   */
  @State lastErrText: string = '';
  /** 残留占位诊断（'' = 没有矛盾） */
  @State ghostText: string = '';
  /**
   * 「代理提醒在本机被判定为不可用」——配额为 0、一条都发不出去。
   *
   * 为什么要单独存一个布尔而不是让 build 去 `statusText.indexOf(...)` 判断：
   *   文案会随语言变（中/英），拿译文做判断在切换语言后立刻失效（老坑，见 `statusTone` 注释）。
   * 有了它才能在状态行下方长出一个**「改用系统日历」**按钮：
   *   代理提醒不可用是"代码改不了"的事实（配额由 AGC 服务权益下发），
   *   但用户不该被钉死在一句红字上——他需要一步就能走上能用的那条路。
   */
  @State quotaBlocked: boolean = false;
  /**
   * 下一条提醒的时间文案（'' = 没有可排的课）。
   *
   * 只保留 1 条提醒后，"条数"已经没有信息量（永远是 0 或 1）。
   * 真正有用的是**下一条什么时候响、是哪门课** —— 用户能据此一眼核对排得对不对。
   */
  @State nextText: string = '';

  /** 页面是否已销毁（延迟回调不再写状态） */
  private disposed: boolean = false;

  /** 自定义提前量弹窗（写法对齐 ExamPage.reminderDialog） */
  private leadDialog: CustomDialogController = new CustomDialogController({
    builder: LeadMinutesDialog({
      onConfirm: (raw: string) => {
        this.applyLeadInput(raw);
      }
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    customStyle: true
  });

  aboutToAppear(): void {
    this.disposed = false;
    this.reload();
    // 主动探一次实况窗能力：status() 同步读不到"没探测过"与"探测不通"的区别，
    // 不探就会在无实况窗服务的设备上亮绿灯（真机已复现）
    this.probeLiveView().catch(() => { /* 探测失败不影响页面，状态卡会按已知信息显示 */ });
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
    this.examLeadMin = NotifySettings.examLeadMinutes();
    this.notifyEnabled = PushNotifier.enabled();
    this.channelMode = NotifySettings.channel();
    this.refreshCalPermission();
    this.refreshLiveStatus();
    this.refreshCount();
  }

  /** 读一次日历权限状态（异步，不阻塞首帧） */
  private refreshCalPermission(): void {
    CalendarReminder.hasPermission().then((ok: boolean) => {
      if (!this.disposed) {
        this.calGranted = ok;
      }
    }).catch(() => {
      // 读失败按未授权显示，用户点「去授权」还能再走一次
    });
  }

  /**
   * 切换提醒通道。
   *
   * 选「系统日历」时先要权限：没权限就写不进日历，切过去也只是一片"0 条"。
   * 所以授权失败**不切换**，并明确告知原因 —— 而不是让用户以为设置成功了。
   */
  private async pickChannel(v: string): Promise<void> {
    if (v === this.channelMode) {
      return;
    }
    if (v === NotifySettings.CH_CALENDAR && !this.calGranted) {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const ok: boolean = await CalendarReminder.requestPermission(ctx);
      this.calGranted = ok;
      if (!ok) {
        this.getUIContext().getPromptAction().showToast({
          message: T('未授予日历权限，课程无法写入系统日历'),
          duration: 2800
        });
        return;
      }
    }
    NotifySettings.setChannel(v);
    this.channelMode = v;
    await this.apply();
  }

  /** 单独补授权（已在日历通道但权限被撤销时） */
  private async grantCalendar(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const ok: boolean = await CalendarReminder.requestPermission(ctx);
    this.calGranted = ok;
    if (ok) {
      await this.apply();
    } else {
      this.getUIContext().getPromptAction().showToast({
        message: T('未授予日历权限，课程无法写入系统日历'),
        duration: 2800
      });
    }
  }

  /** 实况窗状态 → 三个标量（拆开存，避免对象内部字段变化不触发重建） */
  private refreshLiveStatus(): void {
    const s: LiveViewStatus = LiveViewGateway.status();
    this.lvState = s.state;
    this.lvTitle = s.title;
    this.lvDetail = s.detail;
  }

  /**
   * 主动探测一次实况窗能力，探测完再刷新状态卡。
   *
   * ⚠ 为什么必须主动探：
   *   `status()` 是同步的，只能读「已探测过」的结果。若不在这里触发 `probe()`，
   *   页面永远停在「没探测过 → 乐观显示已就绪」，于是在**根本没有实况窗服务的设备**
   *   上也会亮绿灯（真机 MatePad Edge / ADY-AL00 均复现）。
   *   probe() 有 60s 缓存 + 7 天不支持标记，重复调用几乎零成本。
   */
  private async probeLiveView(): Promise<void> {
    await LiveViewGateway.probe();
    this.refreshLiveStatus();
  }

  /**
   * 提交自定义提前量（**唯一校验入口**在 NotifySettings.normalizeLead）。
   *
   * 非法输入（空 / 0 / 负数 / >180 / 非数字）一律回落默认值并明确告知，
   * 不能静静地变成 30 —— 用户会以为"我填的 999 生效了"。
   */
  private applyLeadInput(raw: string): void {
    const n: number = Number.parseInt(raw, 10);
    const valid: boolean = !isNaN(n) && n >= NotifySettings.LEAD_MIN && n <= NotifySettings.LEAD_MAX;
    NotifySettings.setLeadMinutes(n);
    const applied: number = NotifySettings.leadMinutes();
    this.leadMin = applied;
    if (!valid) {
      this.getUIContext().getPromptAction().showToast({
        message: T('超出 {0}~{1} 分钟，已设为 {2} 分钟',
          NotifySettings.LEAD_MIN, NotifySettings.LEAD_MAX, applied),
        duration: 2600
      });
    }
    this.apply();
  }

  /**
   * 读一次真实条数。
   *
   * ⚠ 这是「通知重建始终为 0」的关键：`ReminderGateway.count()` 是**异步**的，
   * 而 `apply()` / `rebuildReminders()` 在 `await rescheduleAll()` 之后立刻调 `reload()`。
   * 旧代码用 `.then()` 写入但**没有版本号**，且 `rebuildReminders` 的 finally 里
   * 读到的仍是发布前的列表 —— 于是界面上永远停在 0。
   * 现在改成：调用方拿到 rescheduleAll 返回的真实 total 直接写，
   * 再叠加一次「稍后回读」兜底（系统写入有延迟）。
   */
  private refreshCount(): void {
    // 走日历通道时"条数"的含义是日历里的事件数 —— 拿代理提醒的计数会永远显示 0，
    // 而用户明明刚刚看到"已写入 32 条"，两张脸对不上。
    const p: Promise<number> = NotifySettings.effectiveChannel() === NotifySettings.CH_CALENDAR
      ? CalendarReminder.count()
      : ReminderGateway.count();
    p.then((n: number) => {
      if (!this.disposed) {
        this.reminderCount = n < 0 ? -1 : n;
      }
    }).catch(() => {
      if (!this.disposed) {
        this.reminderCount = -1;
      }
    });
  }

  /**
   * 回读真实条数，直到稳定或超时。
   *
   * 为什么需要轮询：`publishReminder` 返回成功不等于 `getAllValidReminders` 立即可见，
   * 实测有几百 ms 的延迟。旧实现只等一次 900ms，慢机型上就永远读到 0。
   */
  private async pollCount(tries: number): Promise<number> {
    let last: number = -1;
    for (let i: number = 0; i < tries; i++) {
      if (this.disposed) {
        return last;
      }
      try {
        last = NotifySettings.effectiveChannel() === NotifySettings.CH_CALENDAR
          ? await CalendarReminder.count()
          : await ReminderGateway.count();
      } catch (e) {
        last = -1;
      }
      if (last > 0) {
        return last;
      }
      // 逐步拉长：200 / 350 / 500 / 700ms
      const wait: number = 200 + i * 150;
      await new Promise<void>((resolve: () => void) => {
        setTimeout(resolve, wait);
      });
    }
    return last;
  }

  /** 改任意设置后统一重排 */
  private async apply(): Promise<void> {
    this.busy = true;
    try {
      const r: RescheduleResult = await NotifyScheduler.rescheduleAll('settings');
      // 直接用对账结果里的真实条数，不再等"过一会儿再读"
      if (r.total >= 0) {
        this.reminderCount = r.total;
      }
      this.setNote(r);
    } finally {
      this.busy = false;
      NotifySettingsPage.broadcastChanged();
      // 兜底回读：系统侧可见性有延迟，最多再补 4 次
      this.pollCount(4).then((n: number) => {
        if (!this.disposed && n >= 0) {
          this.reminderCount = n;
        }
      });
      this.reloadFlags();
    }
  }

  /** 只重读开关类状态，不动计数（避免把刚拿到的真实条数覆盖回旧值） */
  private reloadFlags(): void {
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
    this.examLeadMin = NotifySettings.examLeadMinutes();
    this.notifyEnabled = PushNotifier.enabled();
    this.channelMode = NotifySettings.channel();
    this.refreshLiveStatus();
  }

  /**
   * 把对账结果翻译成「文案 + 语气」。
   *
   * 旧实现只有"已排程 N 条"，用户看到 0 无法判断是：
   *   课表为空 / 假期 / 今天的课上完了 / 数据没就绪 / 系统限额 / 读不到列表。
   * 这几种的处理方式完全不同，必须分别说清楚。
   *
   * ⚠ 语气在这里**随文案一起给出**，不要留给界面层去猜。
   *   返回 `StatusNote`（text + kind）而不是裸字符串：界面层拿到裸字符串就只能靠
   *   子串匹配反推该用哪种颜色，而那正是切语言后静默失效的来源。
   */
  private noteOf(r: RescheduleResult): StatusNote {
    if (!r.ran) {
      return { text: T('正在排程中，请稍候'), kind: TONE_INFO };
    }
    if (r.masterOff) {
      return { text: T('总开关已关闭'), kind: TONE_INFO };
    }
    if (r.classOff) {
      return { text: T('课前提醒已关闭'), kind: TONE_INFO };
    }
    // 日历通道的语义与代理提醒完全不同（条数＝日历里的事件数），文案也得分家
    if (r.channel === NotifySettings.CH_CALENDAR) {
      return this.noteOfCalendar(r);
    }
    // 读不到列表是故障，必须告警：显示"0 条"会让人以为一切正常
    if (r.unreadable) {
      return { text: T('读取系统提醒列表失败，请稍后重试'), kind: TONE_WARN };
    }
    if (r.limitHit) {
      // ⚠ 2026-11-26 二次订正（真机实证）：原先这里写「当前安装包的 Profile 可能未包含该能力，
      //   请到 AGC 重新下载 Profile」——**已被证伪**。用 `hap-sign-tool verify-app` 反解
      //   装机包内的 profile，`app-services-capabilities` 明确含
      //   `com.huawei.service.notification.agentreminder`，四项能力齐全。
      //   既然声明白纸黑字在包里，再让用户去 AGC 重下 profile 只是白折腾一轮。
      //   真实成因收窄到"服务侧额度没有下发到本机"（权益刚开通需时间同步 / 手动安装包
      //   不享受该额度），这条代码改不了 ⇒ 文案必须把用户导向**能用的那条路**（系统日历），
      //   而不是让他在 AGC 与打包之间来回跑。
      //
      // 判据：`totalAll`/`total` 都是本应用在系统里的条数。0 条却报 1700002 ⇒ 配额为 0；
      //   >0 才是真的条数上限（那时删旧的腾位置才有意义）。
      const quota: boolean = r.totalAll === 0 || (r.totalAll < 0 && r.total === 0);
      if (quota) {
        return {
          text: T('代理提醒在本机暂不可用：安装包已包含该能力，但系统仍把提醒额度判为 0，多为服务权益尚未下发到本机；改用系统日历即可正常提醒'),
          kind: TONE_WARN
        };
      }
      return {
        text: T('系统提醒条数已达上限，暂时只保留最靠前的几条；下次唤醒会自动换到新的课'),
        kind: TONE_WARN
      };
    }
    if (r.lastErrCode === ReminderGateway.ERR_NOTIFY_OFF) {
      // 1700001 与超限是两回事：通知被系统关掉时一条都发不出去，必须给出可操作的指引
      return { text: T('系统通知已被关闭，提醒无法送达；请在系统设置中重新允许通知'), kind: TONE_WARN };
    }
    if (!r.planReady) {
      return { text: T('课表或学期数据还没就绪，稍后会自动重试'), kind: TONE_INFO };
    }
    if (r.planned === 0) {
      // 窗口内没有"还没结束"的课 ≠ 故障
      if (r.skipped > 0) {
        return { text: T('今天需要提醒的课都已上完，下次上课前会自动排程'), kind: TONE_INFO };
      }
      return { text: T('接下来 {0} 天内没有需要提醒的课程', NotifySettings.PLAN_DAYS), kind: TONE_INFO };
    }
    if (r.total === 0) {
      // ⚠ 三种 0 必须分开，否则用户晚上打开设置页会被吓一跳：
      //   ① 全被跳过（今天的课都上完了）→ 正常，别报故障；
      //   ② 本次确实发布成功但列表还没可见（几百 ms 级延迟）→ 也不是故障；
      //   ③ 既没发出去、也没跳过 → 真排不上，才引导重建。
      if (r.skipped >= r.planned) {
        return { text: T('今天需要提醒的课都已上完，下次上课前会自动排程'), kind: TONE_INFO };
      }
      if (r.published > 0) {
        return { text: T('已提交 {0} 条，等待系统生效', r.published), kind: TONE_INFO };
      }
      return {
        text: T('有 {0} 节课待提醒，但系统未接受排程，可点下方「重建全部课前提醒」', r.planned),
        kind: TONE_WARN
      };
    }
    if (r.failed > 0) {
      return { text: T('已排程 {0} 条，另有 {1} 条失败', r.total, r.failed), kind: TONE_WARN };
    }
    // 成功态：条数之外必须报**下一条什么时候响**——"12 条"用户无法核对排得对不对
    if (r.nextText.length > 0) {
      return { text: T('已排程 {0} 条 · 下一条 {1}', r.total, r.nextText), kind: TONE_OK };
    }
    return { text: T('检查完成，{0} 条提醒已就绪', r.total), kind: TONE_OK };
  }

  /**
   * 日历通道的文案。
   *
   * 与代理提醒的关键差异：条数是"系统日历里有几条课程日程"，不是"排了几条提醒"；
   * 缺权限是最常见的第一现场，必须给出可操作入口（上方通道行的「去授权」）。
   */
  private noteOfCalendar(r: RescheduleResult): StatusNote {
    if (r.needCalAuth) {
      return { text: T('未授予日历权限，课程无法写入系统日历'), kind: TONE_WARN };
    }
    if (r.unreadable) {
      return { text: T('读取系统日历失败，请稍后重试'), kind: TONE_WARN };
    }
    if (!r.planReady) {
      return { text: T('课表或学期数据还没就绪，稍后会自动重试'), kind: TONE_INFO };
    }
    if (r.planned === 0) {
      if (r.skipped > 0) {
        return { text: T('今天需要提醒的课都已上完，下次上课前会自动排程'), kind: TONE_INFO };
      }
      return { text: T('接下来 {0} 天内没有需要提醒的课程', NotifySettings.PLAN_DAYS), kind: TONE_INFO };
    }
    if (r.total <= 0) {
      if (r.failed > 0) {
        return { text: T('写入系统日历失败，请检查日历权限后重试'), kind: TONE_WARN };
      }
      return {
        text: T('有 {0} 节课待提醒，但还没写进系统日历，可点下方「重建全部课前提醒」', r.planned),
        kind: TONE_WARN
      };
    }
    if (r.nextText.length > 0) {
      return { text: T('已写入系统日历 {0} 条 · 下一条 {1}', r.total, r.nextText), kind: TONE_OK };
    }
    return { text: T('检查完成，系统日历里已有 {0} 条课程日程', r.total), kind: TONE_OK };
  }

  /**
   * 把 `noteOf` 的结果写进两个状态。
   *
   * 单点入口，避免调用方各自 `statusText = ...; statusKind = ...` 漏掉其中一个
   * （漏了 kind 就会用上一次的语气着色，比如"重建失败"显示成成功色）。
   */
  private setNote(r: RescheduleResult): void {
    const n: StatusNote = this.noteOf(r);
    this.statusText = n.text;
    this.statusKind = n.kind;
    // 代理提醒被判定不可用（配额 0）且**用户当前就选着代理提醒** ⇒ 给出「改用系统日历」的出口。
    // 判据与 `noteOf()` 的 limitHit 分支保持同一份：本应用在系统里 0 条却报超限。
    // ⚠ 只在用户显式选了 proxy 时提示换路：auto 模式已经自己回落日历了，
    //   再弹这个按钮等于让用户去确认一件已经完成的事。
    const zeroInSystem: boolean = r.totalAll === 0 || (r.totalAll < 0 && r.total === 0);
    this.quotaBlocked = r.limitHit && zeroInSystem
      && NotifySettings.channel() === NotifySettings.CH_PROXY;
    // 错误码单独一路：它不参与语气判断，只作为排查依据挂在「详情」里
    this.lastErrText = r.lastErrCode > 0
      ? T('上次排程的系统错误码：{0}', `${r.lastErrCode}`)
      : '';
    // 只有「撞超限」且「系统里本应用的实际条数明显多于我们认得的」才提示残留占位，
    // 否则会把正常的"已排满"也说成异常
    this.ghostText = r.limitHit && r.totalAll > r.total && r.totalAll >= 0
      ? T('系统里本应用有 {0} 条提醒，其中 {1} 条读不出分组（占用了名额）', `${r.totalAll}`, `${r.total}`)
      : '';
    this.nextText = r.nextText;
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
  /**
   * 清空本应用全部提醒并重排（解决"系统名额被历史提醒占满"导致排不上）。
   *
   * ⚠ 「重建后始终显示 0 条」的根因就在这里（旧实现）：
   *   1. `ReminderGateway.resetAll()` 与 `rescheduleAll()` 都是异步的，`resetAll` 内部
   *      清空 + `sync` 内部逐条 `publishReminder`，最后才写回系统列表；
   *   2. 旧 finally 里立刻 `reload()` → `ReminderGateway.count()` 读到的是**发布前**的空列表，
   *      值是 0，而且 `reload()` 还把这个 0 写进了 `@State`；
   *   3. 之后没有任何重试，页面就永远停在 0。
   *   即使系统里其实已经排好了，界面也一直显示 0 —— 这就是"重建始终为 0"。
   *
   * 现在的做法：
   *   - 先 resetAll，再 rescheduleAll，从它的返回值里拿**对账后的真实条数**；
   *   - 若返回值不可用（-1），用 pollCount 主动回读若干次；
   *   - 无论成败都给一句明确的状态文案（成功 / 0 条的原因 / 失败原因）。
   */
  private async rebuildReminders(): Promise<void> {
    if (this.busy) {
      return;
    }
    // 重建会清空正在生效的提醒：给出确认，避免误触后一段时间收不到课前提醒
    const ok: boolean = await this.confirmRebuild();
    if (!ok) {
      return;
    }
    this.busy = true;
    this.statusText = T('正在清空并重建…');
    this.statusKind = TONE_INFO;
    try {
      // 先清残留：真机上出现过「本应用 0 条却报 1700002」——配额被读不出 groupId 的
      // 旧提醒占着。这一步只清本应用（SDK 保证），不动别的应用。
      await ReminderGateway.clearGhostReminders();
      await ReminderGateway.resetAll();
      // 清空后立刻把界面归零，别让用户看着旧数字以为没重建
      this.reminderCount = 0;
      const r: RescheduleResult = await NotifyScheduler.rescheduleAll('manual');
      let total: number = r.total;
      if (total < 0) {
        // rescheduleAll 没给可用值（被节流/内部异常）→ 自己回读
        total = await this.pollCount(5);
      } else if (total === 0 && r.planned > 0 && r.skipped < r.planned) {
        // 「计划有课、且不是全被跳过、却一条都没有」才是可疑的读取延迟，值得再等等。
        // ⚠ 不能只用 planned > 0 判断：晚上重建时计划里的课已全部上完（skipped 全中），
        //   系统里本来就该是 0 条，再轮询 4 次纯属白等 1.5 秒，用户还以为卡住了。
        total = await this.pollCount(4);
      }
      if (!this.disposed) {
        this.reminderCount = total < 0 ? -1 : total;
        this.setNote(r);
      }
      // toast 与行内状态同源：再调一次 noteOf 会重复算，用已落盘的两个状态拼
      const msg: string = total > 0
        ? T('已重建，当前排程 {0} 条', total)
        : this.statusText;
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 3200 });
    } catch (e) {
      if (!this.disposed) {
        this.statusText = T('重建失败，请稍后重试');
        this.statusKind = TONE_WARN;
      }
      this.getUIContext().getPromptAction().showToast({
        message: T('重建失败，请稍后重试'),
        duration: 2600
      });
    } finally {
      this.busy = false;
      if (!this.disposed) {
        this.reloadFlags();
      }
      NotifySettingsPage.broadcastChanged();
    }
  }

  /** 重建前的二次确认（清空会让进行中的提醒短暂消失） */
  private async confirmRebuild(): Promise<boolean> {
    try {
      const res: promptAction.ShowDialogSuccessResponse =
        await this.getUIContext().getPromptAction().showDialog({
          title: T('重建全部课前提醒'),
          message: T('将清空本应用已排程的全部提醒并重新生成。若系统名额被历史提醒占满，这一步可以让提醒恢复。'),
          buttons: [
            { text: T('取消'), color: '#666666' },
            { text: T('重建'), color: '#0A59F7' }
          ]
        });
      return res.index === 1;
    } catch (e) {
      return false;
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
      open: 'schedule',
      // 用户主动点的测试：要能听到/看到，否则以为没发出去
      level: NotifyLevel.URGENT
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

  /**
   * 「已排程课前提醒」那一行。
   *
   * 三态必须分开说，不能都显示数字：
   *   -2 还没读出来 → 「正在读取…」
   *   -1 读不到     → 「未知（读取失败）」
   *    0 真没有     → 「0 条」+ 由 statusText 解释原因
   */
  private countLine(): string {
    if (this.reminderCount === -2) {
      return T('已排程课前提醒：正在读取…');
    }
    if (this.reminderCount < 0) {
      return T('已排程课前提醒：未知（读取失败）');
    }
    if (this.reminderCount === 0) {
      return T('已排程课前提醒：0 条（当前没有可排的课）');
    }
    return this.nextText.length > 0
      ? T('已排程课前提醒：{0} 条 · {1}', `${this.reminderCount}`, this.nextText)
      : T('已排程课前提醒：{0} 条', `${this.reminderCount}`);
  }

  /** 计数行颜色：有值用次要色，未知/失败用告警色，避免"0"被读成坏消息 */
  private countColor(): ResourceColor {
    if (this.reminderCount < 0) {
      return $r('app.color.state_danger');
    }
    return $r('app.color.text_secondary');
  }

  /** 摘要卡里的短计数（「12 条」/「正在读取…」/「未知」），不带前缀 */
  private countBrief(): string {
    if (this.reminderCount === -2) {
      return T('正在读取…');
    }
    if (this.reminderCount < 0) {
      return T('未知（读取失败）');
    }
    return T('{0} 条', `${this.reminderCount}`);
  }

  /**
   * 实况窗状态的配色。
   * ⚠ 按 `lvState` 这个**枚举串**分派，不要去匹配 `lvTitle` 里的译文子串：
   *   `T()` 输出随语言变化，切到英文后匹配不上 ⇒ 告警全变灰。
   */
  private lvTone(): ResourceColor {
    if (this.lvState === 'unsupported' || this.lvState === 'fallback') {
      return $r('app.color.state_danger');
    }
    if (this.lvState === 'active' || this.lvState === 'ready') {
      return $r('app.color.text_secondary');
    }
    return $r('app.color.text_tertiary');
  }

  /**
   * 行内状态文案颜色。
   *
   * ⚠ 按 `statusKind` 分派，**不再用 `statusNote.indexOf(T('失败'))` 这类"译文子串匹配"**：
   *   `T()` 输出随语言变化，切到英文后 `'失败'` 这个子串不存在 ⇒ 所有告警都变灰。
   *   这类判断只在本语言下成立，属于会随用户切语言而静默失效的写法。
   */
  private statusTone(): ResourceColor {
    if (this.statusKind === TONE_WARN) {
      return $r('app.color.state_danger');
    }
    if (this.statusKind === TONE_OK) {
      return $r('app.color.text_secondary');
    }
    return $r('app.color.text_tertiary');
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

            // ── 状态摘要：一进页面先看到"现在到底能不能收到提醒" ──
            this.sectionTitle(T('当前状态'))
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
              Column() {
                Row() {
                  Text(T('实况窗'))
                    .fontSize(13)
                    .fontColor($r('app.color.text_secondary'))
                    .layoutWeight(1)
                  Text(this.lvTitle.length > 0 ? this.lvTitle : T('未开启'))
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.lvTone())
                }
                .width('100%')

                // 实况窗的**原因**紧贴它自己那一行，不要另起一段再说一遍「本机实况窗未生效」——
                // 旧版两处都说同一件事（一处"已降级为通知"，一处"未生效，已改用常驻通知"），
                // 既占高度又让人以为是两个不同的问题。
                if (this.lvDetail.length > 0) {
                  Text(this.lvDetail)
                    .fontSize(11)
                    .fontColor($r('app.color.text_tertiary'))
                    .width('100%')
                    .margin({ top: 4 })
                }

                Row() {
                  Text(T('课前提醒'))
                    .fontSize(13)
                    .fontColor($r('app.color.text_secondary'))
                    .layoutWeight(1)
                  Text(this.countBrief())
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.countColor())
                }
                .width('100%')
                .margin({ top: 6 })

                // 只保留 1 条提醒后，"1 条"没有信息量 —— 直接把**下一条什么时候响**写出来，
                // 用户才能核对排得对不对（旧版显示"12 条"，既无法核对也无从发现问题）
                if (this.nextText.length > 0) {
                  Text(T('下一条：{0}', this.nextText))
                    .fontSize(11)
                    .fontColor($r('app.color.text_tertiary'))
                    .width('100%')
                    .margin({ top: 4 })
                }

                // 上一次操作的结果：没有这行时，"点完什么都没变"无法与"成功了"区分
                if (this.statusText.length > 0) {
                  Text(this.statusText)
                    .fontSize(11)
                    .fontColor(this.statusTone())
                    .width('100%')
                    .margin({ top: 8 })
                }

                // 代理提醒被判"额度为 0"时的**出口**，不是又一段解释。
                // 只给红字等于把用户钉在原地：他会以为"这功能坏了、只能等"，
                // 而实际上同一条链路换个通道立刻就能用（日历对账逻辑与代理提醒共用同一份计划）。
                if (this.quotaBlocked) {
                  Text(T('改用系统日历'))
                    .fontSize(12)
                    .fontColor(Theme.colorOf(this.themeColor))
                    .height(28)
                    .padding({ left: 14, right: 14 })
                    .margin({ top: 8 })
                    .borderRadius(14)
                    .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.10))
                    .onClick(() => {
                      this.pickChannel(NotifySettings.CH_CALENDAR);
                    })
                }
              }
              .width('100%')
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

            this.sectionTitle(T('上课提醒'))
            NotifySwitchRow({
              title: T('实况窗'),
              desc: T('上课前显示卡片，进度条跟着课程走；下课后保留 {0} 分钟', this.graceMin),
              isOn: $liveOn,
              disabled: !this.masterOn,
              onToggle: (v: boolean) => {
                NotifySettings.setLiveView(v);
                if (v) {
                  // 用户手动打开＝"我现在就要它生效"：清掉 7 天不支持标记并重探，
                  // 否则要等标记过期（旧实现没有任何入口，等于坏了就得等一周）
                  LiveViewGateway.resetCapability();
                  LiveViewGateway.invalidateProbe();
                }
                this.apply();
                this.refreshLiveStatus();
              }
            })
            // 参数折进开关：开关开着才露出参数，关掉即收起（不再单独占一段）
            if (this.liveOn) {
              NotifyChipRow({
                label: T('下课后保留实况窗'),
                desc: T('下课多久后收起卡片'),
                options: NotifySettings.GRACE_OPTIONS,
                current: this.graceMin,
                suffix: T(' 分钟'),
                onPick: (v: number) => {
                  NotifySettings.setLiveViewGrace(v);
                  this.apply();
                }
              })
            }
            NotifySwitchRow({
              title: T('课前提醒'),
              desc: T('上学前推送提醒，应用未打开也会准时送达；提前量为 {0} 分钟', this.leadMin),
              isOn: $classOn,
              disabled: !this.masterOn,
              onToggle: (v: boolean) => {
                NotifySettings.setClassReminder(v);
                this.apply();
              }
            })
            // 通道选择只在课前提醒开着时露出：关着的时候选它没有意义
            if (this.classOn) {
              NotifyChannelRow({
                current: this.channelMode,
                calGranted: this.calGranted,
                onPick: (v: string) => {
                  this.pickChannel(v);
                },
                onGrant: () => {
                  this.grantCalendar();
                }
              })
            }
            if (this.classOn || this.liveOn) {
              NotifyChipRow({
                label: T('提前提醒时间'),
                desc: T('课前提醒与实况窗共用这个提前量'),
                options: NotifySettings.LEAD_OPTIONS,
                current: this.leadMin,
                suffix: T(' 分钟'),
                customEnabled: true,
                onPick: (v: number) => {
                  NotifySettings.setLeadMinutes(v);
                  this.leadMin = v;
                  this.apply();
                },
                onCustom: () => {
                  this.leadDialog.open();
                }
              })
            }

            this.sectionTitle(T('考试与消息'))
            NotifySwitchRow({
              title: T('考试提醒'),
              desc: T('考试前 7 天、3 天、1 天各提醒一次（写入系统日历）'),
              isOn: $examOn,
              disabled: !this.masterOn,
              onToggle: (v: boolean) => {
                NotifySettings.setExam(v);
                this.apply();
              }
            })
            // 与上面那条不是一回事：这条只决定考试实况窗**提前多久**出现
            if (this.liveOn) {
              NotifyChipRow({
                label: T('考试实况窗提前量'),
                desc: T('开考前多久出现考试卡片（收卷即消失）'),
                options: NotifySettings.EXAM_LEAD_OPTIONS,
                current: this.examLeadMin,
                suffix: T(' 分钟'),
                onPick: (v: number) => {
                  NotifySettings.setExamLeadMinutes(v);
                  this.examLeadMin = v;
                  this.apply();
                }
              })
            }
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

            this.sectionTitle(T('其它'))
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

            // 诊断：默认只露两行，详情按需展开（原来一大块常驻，把设置项挤到两屏外）
            this.sectionTitle(T('状态与排查'))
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
              Column() {
                Row() {
                  Text(T('实况窗'))
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                    .layoutWeight(1)
                  Text(this.lvTitle)
                    .fontSize(12)
                    .fontColor(this.lvTone())
                }
                .width('100%')

                Row() {
                  Text(this.countLine())
                    .fontSize(12)
                    .fontColor(this.countColor())
                    .layoutWeight(1)
                  Text(this.showDiagMore ? T('收起') : T('详情'))
                    .fontSize(12)
                    .fontColor(Theme.colorOf(this.themeColor))
                    .onClick(() => {
                      this.showDiagMore = !this.showDiagMore;
                    })
                }
                .width('100%')
                .margin({ top: 6 })

                if (this.showDiagMore) {
                  Text(T('说明：在系统设置里"强行停止"本应用后提醒会暂停，重新打开即恢复。'))
                    .fontSize(11)
                    .fontColor($r('app.color.text_tertiary'))
                    .width('100%')
                    .margin({ top: 8 })
                  // 上次排程的系统错误码：真机排查时这一行比任何猜测都准，
                  // 截图报障也能直接给出数字（1700001 通知被关 / 1700002 超限）
                  if (this.lastErrText.length > 0) {
                    Text(this.lastErrText)
                      .fontSize(11)
                      .fontColor($r('app.color.state_danger'))
                      .width('100%')
                      .margin({ top: 4 })
                  }
                  // 撞超限时把「系统里本应用实际有多少条」也说出来：
                  // 认得的 0 条 vs 实际 N 条，差额就是读不出 groupId 的残留占位。
                  if (this.ghostText.length > 0) {
                    Text(this.ghostText)
                      .fontSize(11)
                      .fontColor($r('app.color.state_danger'))
                      .width('100%')
                      .margin({ top: 4 })
                  }
                  Text(this.lvDetail.length > 0 ? this.lvDetail : T('无更多信息'))
                    .fontSize(11)
                    .fontColor($r('app.color.text_tertiary'))
                    .width('100%')
                    .margin({ top: 4 })
                  // 权益刚开通 / 用户刚在系统设置里打开实况窗时，给一个"立刻重试"的入口
                  Text(T('重新检测实况窗'))
                    .fontSize(12)
                    .fontColor(Theme.colorOf(this.themeColor))
                    .width('100%')
                    .margin({ top: 8 })
                    .onClick(() => {
                      LiveViewGateway.resetCapability();
                      LiveViewGateway.invalidateProbe();
                      this.refreshLiveStatus();
                      this.getUIContext().getPromptAction().showToast({
                        message: T('已清除"不支持"标记，下次排程会重新尝试'),
                        duration: 2400
                      });
                    })
                }

                // 兜底：名额被历史提醒占满、怎么都排不上时，一键清空本应用提醒再重建
                Text(this.busy ? T('处理中…') : T('重建全部课前提醒'))
                  .fontSize(13)
                  .fontColor(this.busy ? $r('app.color.text_tertiary') : $r('app.color.text_secondary'))
                  .width('100%')
                  .textAlign(TextAlign.Center)
                  .height(36)
                  .margin({ top: 10 })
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
              .width('100%')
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
      this.reloadFlags();
      this.refreshCount();
      // 从系统设置授权后回来，补一次排程（总开关未开时无需重排）
      if (NotifySettings.master()) {
        // 用返回值刷新真实条数：这是"从系统设置返回后仍显示旧数字"的同一处根因
        NotifyScheduler.rescheduleAll('settings').then((r: RescheduleResult) => {
          if (!this.disposed && r.ran) {
            this.setNote(r);
            if (r.total >= 0) {
              this.reminderCount = r.total;
            }
          }
        }).catch(() => {
        });
      }
    })
  }
}
