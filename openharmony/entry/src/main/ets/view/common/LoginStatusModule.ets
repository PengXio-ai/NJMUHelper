/**
 * LoginStatusModule —— 登录状态展示模块
 *
 * ── 设计约束（用户明确要求，改动前必读）──
 * 1. **不改变、不破坏现有页面布局与样式**：本组件是纯展示组件，只读现有数据源，
 *    不改任何现有变量、不写 DataStore、不发网络请求（除用户主动点「立即续期」）。
 *    它被追加在 `MineView.avatarCard()` 的 MaterialCard 内容列**末尾**，
 *    MaterialCard 内容容器本身就是 Column，追加一个子节点不影响上方 Row 的既有排布。
 * 2. **数据全部来自已有数据源**，不新增任何存储键：
 *      · `AppState.sessionExpired` / `AppStorage['sessionExpired']` —— 会话是否失效
 *      · `DataStore.getLoginMode()` / `getLoginMethod()` / `KEY_LOGIN_SYSTEM` —— 登录方式
 *      · `CasApi.tgcDaysLeft()` / `tgcTtlDays()` / `hasFingerprint()` —— 凭证有效期
 *      · `NotifySettings.autoRenew()` —— 自动续期开关
 *      · `DataStore.KEY_CAS_RENEW_AT` —— 上次续期尝试时刻
 * 3. **视觉跟随现有体系**：颜色一律取 `app.color.*` 资源（`text_secondary` /
 *    `state_success` / `state_warn` / `state_danger`），字号沿用 11/12/13/15 档，
 *    不引入新色值、不写死 hex（`Theme`/`GlassMaterial` 体系保持不动）。
 *
 * ── 四种状态 ──
 *  未登录    ：没有可用会话（sessionExpired=true 且无登录方式记录）→ 灰点 + 「未登录」
 *  已登录    ：会话正常且凭证剩余充足（≥ 阈值）→ 绿点 + 「已登录」+ 剩余天数
 *  即将过期  ：剩余 < `WARN_DAYS`（默认 3 天，与 `CastgcKeeper.RENEW_THRESHOLD_DAYS` 一致）
 *              → 橙点 + 「即将过期」+ 剩余天数 + 自动续期状态
 *  已过期    ：剩余 ≤ 0 或 `sessionExpired` → 红点 + 「已过期」+ 续期建议
 */
// ⚠ 本文件位于 `ets/view/common/`，比 `ets/common/` 深一层 ⇒ 对外一律用 `../../`
import { DataStore } from '../../common/DataStore';
import { NotifySettings } from '../../common/NotifySettings';
import { AppearanceStore } from '../../common/AppearanceStore';
import { GlassMaterial } from '../../common/GlassMaterial';
import { CasApi } from '../../api/CasApi';
import { CastgcKeeper } from '../../common/CastgcKeeper';
import { JwApi } from '../../api/JwApi';
import { T } from '../../common/I18n';

/** 与 CastgcKeeper.RENEW_THRESHOLD_DAYS 保持一致：剩余低于它就算「即将过期」 */
const WARN_DAYS: number = 3;

/** 展示状态枚举（字符串常量，避免 ArkTS 枚举与 T() 输出的混用歧义） */
const ST_UNKNOWN: string = 'unknown';
const ST_EXPIRED: string = 'expired';
const ST_WARN: string = 'warn';
const ST_OK: string = 'ok';

@Component
export struct LoginStatusModule {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /**
   * 会话过期标记。**必须订阅 AppStorage 而不是读 AppState 静态字段**：
   * `AppState.sessionExpired` 是普通静态字段，改它不会触发 UI 重建，
   * 而 `SessionWarmup.startAndMark()` 两条路径都会 `AppStorage.setOrCreate('sessionExpired', ...)`。
   */
  @StorageProp('sessionExpired') sessionExpiredFlag: boolean = false;
  /** 灰字广播依赖登记（与本页其它文字保持一致的主题/灰字联动） */
  @StorageProp('grayTick') grayTick: number = 0;
  /** 主题色订阅：仅为登记依赖，本模块不使用主题色（保持中性，不抢头像卡的视觉重心） */
  @StorageProp('themeColor') themeColor: string = 'green';
  /** 全局字重订阅（跟随字体管理设置） */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  /**
   * 外部刷新触发器：宿主每次想让本模块重取数据时把它自增。
   *
   * 为什么不用「宿主持有组件引用再调 `refresh()`」：ArkTS 里 `@Builder` 内拿不到子组件实例，
   * 而 `MineView.avatarCard()` 是 `@Builder`，没法调子组件的 `refresh()`。
   * 广播一个自增计数器是本项目已有的成熟做法（`langRev` / `grayTick` 同一机制），
   * 且天然规避了「组件已销毁仍在被调用」的时序问题。
   *
   * `@Watch` 必须直接写在被观察的字段上（不能另立一个字段去观测它）。
   */
  @Prop @Watch('onRefreshTick') refreshTick: number = 0;

  private onRefreshTick(): void {
    this.refresh();
  }

  /** 剩余天数 / 上次续期时刻 / 自动续期开关：都由 `refresh()` 从数据源同步过来 */
  @State daysLeft: number = -1;
  @State ttlDays: number = 14;
  @State autoRenewOn: boolean = true;
  @State lastRenewAt: number = 0;
  @State hasFp: boolean = false;
  /** 是否已有登录方式记录（区分「未登录」与「有记录但会话已过期」） */
  @State hasLoginMark: boolean = false;

  aboutToAppear(): void {
    this.refresh();
  }

  /**
   * 重新从数据源取值。
   *
   * **触发时机**（4 个，均为现有既有事件，不新增定时器）：
   *   ① 组件出现（本方法由 `aboutToAppear` 调用）
   *   ② 用户切回「我的」页 —— 由宿主 `MineView.load()` 调用（该函数本来就是页面级刷新入口）
   *   ③ `sessionExpired` 变化 —— `@StorageProp` 自动重建，值在 build 里直接读
   *   ④ 用户点击「立即续期」/ 切换自动续期开关后主动调用
   *
   * 刻意**不做轮询**：本模块显示的是天级粒度信息，秒级刷新没有意义且白耗电。
   */
  refresh(): void {
    this.daysLeft = CasApi.tgcDaysLeft();
    this.ttlDays = CasApi.tgcTtlDays();
    this.hasFp = CasApi.hasFingerprint();
    this.autoRenewOn = NotifySettings.autoRenew();
    const at: number = Number.parseInt(DataStore.get(DataStore.KEY_CAS_RENEW_AT), 10);
    this.lastRenewAt = (Number.isNaN(at) || at <= 0) ? 0 : at;
    this.hasLoginMark = DataStore.getLoginMethod().length > 0 ||
      DataStore.get(DataStore.KEY_LOGIN_SYSTEM).length > 0;
  }

  /** 当前状态（纯函数，不做副作用） */
  private state(): string {
    // 功能浏览模式：没有真实会话，按「未登录」呈现，避免被误解为真登录
    if (JwApi.USE_MOCK) {
      return ST_UNKNOWN;
    }
    // 会话被明确判失效 → 已过期（即便本地还留着票）
    if (this.sessionExpiredFlag) {
      return ST_EXPIRED;
    }
    // 凭证剩余天数：-1 = 未知（老版本升级/刚清账），不能当成过期
    if (this.daysLeft === -1) {
      // 未知但有登录记录 → 当作已登录（票可能存在，只是没记账），不误报过期
      return this.hasLoginMark ? ST_OK : ST_UNKNOWN;
    }
    if (this.daysLeft <= 0) {
      return ST_EXPIRED;
    }
    if (this.daysLeft < WARN_DAYS) {
      return ST_WARN;
    }
    return ST_OK;
  }

  /** 状态点颜色（取现有色资源，不新增色值） */
  private dotColor(): ResourceColor {
    const st: string = this.state();
    if (st === ST_OK) {
      return $r('app.color.state_success');
    }
    if (st === ST_WARN) {
      return $r('app.color.state_warn');
    }
    if (st === ST_EXPIRED) {
      return $r('app.color.state_danger');
    }
    return $r('app.color.text_tertiary');
  }

  /** 状态标题文案 */
  private stateText(): string {
    const st: string = this.state();
    if (st === ST_OK) {
      return T('已登录');
    }
    if (st === ST_WARN) {
      return T('即将过期');
    }
    if (st === ST_EXPIRED) {
      return T('已过期');
    }
    return T('未登录');
  }

  /** 剩余有效期文案：未知 / 已过期 / N 天 */
  private validText(): string {
    // ⚠ 会话已被服务端判失效时，即便本地票还「剩 13 天」，也不能显示剩余天数 ——
    //   那会和左侧红点「已过期」自相矛盾（服务端已经拒绝这张票了，票面天数毫无意义）。
    //   等价模型 verify_login_status_state.py 的「会话被服务端判失效」用例专门守这条。
    if (this.sessionExpiredFlag) {
      return T('凭证已失效');
    }
    if (this.daysLeft === -1) {
      return `${T('有效期未知')} · ${T('上限')}${this.ttlDays}${T('天')}`;
    }
    if (this.daysLeft <= 0) {
      return T('凭证已失效');
    }
    // 天级粒度：>1 天取整，<1 天显示一位小数，避免「剩 0 天」误导
    if (this.daysLeft >= 1) {
      return `${T('剩余')} ${Math.floor(this.daysLeft)}${T('天')} / ${this.ttlDays}${T('天')}`;
    }
    return `${T('剩余')} ${this.daysLeft.toFixed(1)}${T('天')} / ${this.ttlDays}${T('天')}`;
  }

  /** 续期方式文案：自动续期开/关 + 上次尝试时刻 */
  private renewText(): string {
    // 缺指纹时自动续期必然失败（密码登录会被判新设备并弹 MFA），如实说明
    if (!this.hasFp) {
      return T('自动续期不可用（缺少设备指纹）');
    }
    if (!this.autoRenewOn) {
      return T('自动续期已关闭');
    }
    if (this.lastRenewAt > 0) {
      return `${T('自动续期已开启')} · ${T('上次尝试')} ${LoginStatusModule.agoText(this.lastRenewAt)}`;
    }
    return T('自动续期已开启');
  }

  /** 相对时间文案（1 小时内显示分钟，1 天内显示小时，再久显示天数） */
  private static agoText(at: number): string {
    const diff: number = Date.now() - at;
    if (diff < 0) {
      return T('刚刚');
    }
    const min: number = Math.floor(diff / 60000);
    if (min < 1) {
      return T('刚刚');
    }
    if (min < 60) {
      return `${min}${T('分钟前')}`;
    }
    const hr: number = Math.floor(min / 60);
    if (hr < 24) {
      return `${hr}${T('小时前')}`;
    }
    return `${Math.floor(hr / 24)}${T('天前')}`;
  }

  /** 是否显示「立即续期」按钮：仅「即将过期 / 已过期」且自动续期开着、有指纹 */
  private canRenewNow(): boolean {
    const st: string = this.state();
    if (st !== ST_WARN && st !== ST_EXPIRED) {
      return false;
    }
    return this.hasFp && this.autoRenewOn;
  }

  /** 手动触发一次续期（复用 CastgcKeeper 的单飞 + 节流，不会重复敲认证） */
  private renewNow(): void {
    CastgcKeeper.renew('手动').then((ok: boolean): void => {
      // 不论成败都重取一次：失败时「上次尝试」时刻已被 renew() 写过
      this.refresh();
      const msg: string = ok ? T('已更新登录凭证') : T('续期未成功，请稍后重试');
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2000 });
    }).catch((): void => {
      this.refresh();
    });
  }

  @Builder
  statusRow() {
    Row() {
      // 状态圆点：6vp，颜色随状态
      Row()
        .width(6)
        .height(6)
        .borderRadius(3)
        .backgroundColor(this.dotColor())
      Text(this.stateText())
        .fontSize(12)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
        .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
        .fontStyle(GlassMaterial.styleItalic(this.grayTick))
        .fontWeight(GlassMaterial.styleWeight(this.grayTick))
        .linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .margin({ left: 6 })
        .maxLines(1)
      Blank()
      // 剩余有效期：右对齐，等宽数字感更好读
      Text(this.validText())
        .fontSize(11)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .fontStyle(GlassMaterial.styleItalic(this.grayTick))
        .fontWeight(GlassMaterial.styleWeight(this.grayTick))
        .linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .textAlign(TextAlign.End)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  renewRow() {
    Row() {
      Text(this.renewText())
        .fontSize(11)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .fontStyle(GlassMaterial.styleItalic(this.grayTick))
        .fontWeight(GlassMaterial.styleWeight(this.grayTick))
        .linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (this.canRenewNow()) {
        // 「立即续期」：沿用现有胶囊按钮观感（小尺寸，与 13vp 文字同高）
        Text(T('立即续期'))
          .fontSize(11)
          .fontColor($r('app.color.brand'))
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(11)
          .backgroundColor($r('app.color.bg_chip'))
          .margin({ left: 8 })
          .onClick((): void => {
            this.renewNow();
          })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    // ⚠ margin 必须写在 builder 内部：`@Builder` 调用点后面不能再链式加属性
    .margin({ top: 4 })
  }

  build() {
    // 极淡的一条分隔 + 两行信息，纵向排布、居中交叉轴对齐。
    // 间距只有 8/4vp，与头像卡原有信息区（昵称→学号→学制）的紧凑节奏一致。
    Column() {
      Divider()
        .color($r('app.color.divider'))
        .strokeWidth(0.5)
        .margin({ top: 12, bottom: 8 })
      this.statusRow()
      this.renewRow()
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}