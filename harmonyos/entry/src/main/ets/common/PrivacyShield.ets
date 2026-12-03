import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { DataStore } from './DataStore';
import { LogStore } from './LogStore';

/**
 * 应用内隐私保护（不依赖任何受限权限）。
 *
 * ── 为什么需要这一层 ───────────────────────────────────────────────────
 *  `AntiPeepManager` 走的 DLP 防窥需要 `ohos.permission.DLP_GET_HIDE_STATUS`
 *  （ACL 受限权限，apl=system_basic），个人开发者拿不到 → 现网包里它**永远是
 *  「暂不可用」**，等于防窥完全没生效。这里补一套只靠公开 API 就能落地的隐私：
 *
 *  1. **离开时自动遮挡**：切后台超过 `SHIELD_MIN_AWAY_MS` 再回来，先用一层不透明
 *     遮挡盖住整页，用户轻触才揭示。解决「把手机借给同学看一眼消息，回来时成绩单
 *     直接怼在脸上」。
 *  2. **窗口隐私模式**（`window.setWindowPrivacyMode`）：系统截屏/录屏对本应用出黑，
 *     任务切换器里的预览快照也是空白。**常驻开启**，不是切后台时才开（见 apply 注释）。
 *  3. **敏感数值打码**：GPA / 学分 / 余额 / 学号打成马赛克色带（■■■ + 模糊），
 *     见 `SensitiveText.masked()` / `SensitiveText.blurOf()`。
 *
 * ── 与 DLP 防窥的分工 ────────────────────────────────────────────────
 *  - DLP：**旁人正在看**时动态遮罩（需系统权限，将来放开即生效）
 *  - 本类：**静态资产保护**（离开回来 / 快照 / 截屏 / 界面数值），与权限无关
 *  两者叠加不冲突：DLP 遮罩盖在打码后的界面上。
 */
export class PrivacyShield {
  /** 「离开时自动遮挡」开关（只管遮挡，不管截屏）。默认开：`!== '0'`。 */
  static readonly KEY_SHIELD: string = 'privacy_shield';
  /** 「禁止截屏与任务预览」开关（窗口隐私模式）。默认开：`!== '0'`。 */
  static readonly KEY_SHOT: string = 'privacy_shot';
  /** 离开多久回来才遮挡（毫秒）。缺省 30000；白名单由设置页给，脏值回落默认。 */
  static readonly KEY_AWAY_MS: string = 'privacy_away_ms';
  /** 「隐藏敏感数字」开关。默认关（新用户一进来全是方块会以为没加载出来）。 */
  static readonly KEY_NUMBERS: string = 'privacy_numbers';
  /** AppStorage：遮罩是否正在显示（PrivacyShieldOverlay 订阅） */
  static readonly KEY_OVERLAY: string = 'privacyShield';
  /** AppStorage：打码开关版本号（改开关时自增，界面据此重建文案） */
  static readonly KEY_REV: string = 'privacyRev';
  /** AppStorage：窗口隐私模式是否真正生效（false = 系统拒绝/不支持，设置页可如实显示） */
  static readonly KEY_ACTIVE: string = 'privacyShotActive';

  /**
   * 离开多久回来才遮挡（默认值）。
   * 30s 以内算「切出去看一眼消息」，回来还要点一下才能看会烦人；超过 30s 才当作
   * 「用户已经离开过」，此时遮挡才有意义。
   *
   * 这是**默认值**，实际生效值见 `awayMs()`（设置页可选 立即/30 秒/1 分钟/5 分钟）。
   */
  static readonly SHIELD_MIN_AWAY_MS: number = 30 * 1000;

  /** 遮挡阈值白名单（毫秒）。设置页只允许这四档，读写共用同一张表。 */
  static readonly AWAY_OPTIONS: number[] = [0, 30 * 1000, 60 * 1000, 5 * 60 * 1000];

  private static win: window.Window | null = null;
  /** 已成功下发的窗口隐私模式状态（避免重复跨进程调用） */
  private static applied: boolean = false;
  /** 进入后台的时刻（0 = 本次进程还没进过后台，冷启动第一次 onForeground 不该遮挡） */
  private static bgAt: number = 0;

  // ── 设置读写 ────────────────────────────────────────────────────────

  /** 「离开时自动遮挡」是否开启（**默认 true**） */
  static shieldOn(): boolean {
    return DataStore.get(PrivacyShield.KEY_SHIELD) !== '0';
  }

  /** 「禁止截屏与任务预览」是否开启（**默认 true**：这是现网包里唯一真正生效的保护） */
  static shotOn(): boolean {
    return DataStore.get(PrivacyShield.KEY_SHOT) !== '0';
  }

  /** 「隐藏敏感数字」是否开启（默认 false） */
  static maskNumbers(): boolean {
    return DataStore.get(PrivacyShield.KEY_NUMBERS) === '1';
  }

  /**
   * 遮挡阈值（毫秒）。0 = 立即遮挡。
   * 不在白名单里的值（老版本写坏 / 手工改文件）一律回落默认 30 秒 ——
   * 否则一个 9999999 会把功能变成"永远不遮挡"，用户以为开着却毫无保护。
   */
  static awayMs(): number {
    const raw: string = DataStore.get(PrivacyShield.KEY_AWAY_MS);
    if (raw.length === 0) {
      return PrivacyShield.SHIELD_MIN_AWAY_MS;
    }
    const n: number = Number(raw);
    if (isNaN(n) || PrivacyShield.AWAY_OPTIONS.indexOf(n) < 0) {
      return PrivacyShield.SHIELD_MIN_AWAY_MS;
    }
    return n;
  }

  /** 设置遮挡阈值（只接受白名单值） */
  static setAwayMs(ms: number): void {
    if (PrivacyShield.AWAY_OPTIONS.indexOf(ms) < 0) {
      return;
    }
    DataStore.put(PrivacyShield.KEY_AWAY_MS, String(ms));
    // 摘要文案（「离开 1 分钟后遮挡」）在页面 build 里现算，需要一次广播才会重算
    PrivacyShield.bumpRev();
  }

  /** 阈值的人话文案（设置页当前值展示用） */
  static awayLabel(ms: number): string {
    if (ms <= 0) {
      return '立即';
    }
    if (ms < 60 * 1000) {
      return `${Math.round(ms / 1000)} 秒`;
    }
    return `${Math.round(ms / (60 * 1000))} 分钟`;
  }

  /** 保护设置版本号：任何一项开关变化都自增（摘要类界面订阅它即可跟着刷新） */
  private static bumpRev(): void {
    AppStorage.setOrCreate<number>(PrivacyShield.KEY_REV, PrivacyShield.rev() + 1);
  }

  /** 打码开关版本号：界面把它传给 `SensitiveText.masked()` 以登记响应式依赖 */
  static rev(): number {
    return AppStorage.get<number>(PrivacyShield.KEY_REV) ?? 0;
  }

  static setMaskNumbers(on: boolean): void {
    DataStore.put(PrivacyShield.KEY_NUMBERS, on ? '1' : '0');
    // 只广播版本号：各页把自己声明的 @StorageProp 读进 build 就能跟着变，
    // 不用每页再监听一个布尔（布尔还得各自维护默认值）
    PrivacyShield.bumpRev();
  }

  /** 「离开时自动遮挡」开关：只管遮挡，不再连带窗口隐私模式（后者独立开关） */
  static async setShield(on: boolean): Promise<boolean> {
    DataStore.put(PrivacyShield.KEY_SHIELD, on ? '1' : '0');
    if (!on) {
      // 关掉开关要立刻撤掉可能正显示的遮罩，否则用户等于被自己锁在门外
      PrivacyShield.reveal();
    }
    // 窗口隐私模式是否生效与遮挡无关，这里仍然调一次：attach 之前设置过的值需要补下发
    const ok: boolean = await PrivacyShield.apply();
    // 广播一次版本号：「我的」页那行「页面保护 2/3」是在 build 里现算的，
    // 没有可观察的状态变化就只会在下次重建时才更新（用户会以为没生效）。
    PrivacyShield.bumpRev();
    return ok;
  }

  /** 「禁止截屏与任务预览」开关：强制重下发一次窗口隐私模式 */
  static async setShotMode(on: boolean): Promise<boolean> {
    DataStore.put(PrivacyShield.KEY_SHOT, on ? '1' : '0');
    // 设置项的"想要的值"和 applied 可能相同（比如上次下发失败），必须先破缓存再下发
    PrivacyShield.applied = !on;
    const ok: boolean = await PrivacyShield.apply();
    PrivacyShield.bumpRev();
    return ok;
  }


  // ── 遮挡状态（离开 / 回来） ─────────────────────────────────────────

  /** 进入后台：只记时间，不立刻遮挡（立刻遮挡没有意义，用户看不到） */
  static engage(reason: string): void {
    PrivacyShield.bgAt = Date.now();
    LogStore.log('隐私', '后台', '已记录离开时间', reason);
  }

  /**
   * 回到前台：离开超过阈值才遮挡。
   * 必须在 onForeground 里同步调用（不能 await），因为界面首帧就会用到这个状态。
   */
  static onForeground(): void {
    const away: number = PrivacyShield.bgAt <= 0 ? 0 : Date.now() - PrivacyShield.bgAt;
    PrivacyShield.bgAt = 0;
    if (!PrivacyShield.shieldOn()) {
      PrivacyShield.publish(false);
      return;
    }
    // 冷启动（away === 0）不遮挡：那是正常打开应用
    if (away > 0 && away >= PrivacyShield.awayMs()) {
      PrivacyShield.publish(true);
      LogStore.log('隐私', '遮挡', '已遮挡', `离开 ${Math.round(away / 1000)}s`);
      return;
    }
    PrivacyShield.publish(false);
  }

  /** 用户轻触揭示（也用于「关掉开关」时强行撤掉） */
  static reveal(): void {
    PrivacyShield.publish(false);
  }

  /** 当前是否处于遮挡态 */
  static get shielded(): boolean {
    return AppStorage.get<boolean>(PrivacyShield.KEY_OVERLAY) === true;
  }

  private static publish(v: boolean): void {
    if (PrivacyShield.shielded === v) {
      return;
    }
    try {
      AppStorage.setOrCreate<boolean>(PrivacyShield.KEY_OVERLAY, v);
    } catch (e) {
      // 非 UI 上下文（后台任务进程）忽略
    }
  }

  // ── 窗口隐私模式 ────────────────────────────────────────────────────

  /** Ability 拿到主窗口后绑定一次 */
  static attach(win: window.Window): void {
    PrivacyShield.win = win;
    PrivacyShield.apply();
  }

  static detach(): void {
    PrivacyShield.win = null;
    PrivacyShield.applied = false;
  }

  /**
   * 按当前设置下发窗口隐私模式（跟随「禁止截屏与任务预览」开关，**与遮挡开关互相独立**）。
   *
   * 为什么要拆成两个开关（2.10.21）：
   *   窗口隐私模式会让**截屏/录屏出黑**，用户有时就是想截个课表发给同学；
   *   而"离开回来先遮挡"是另一回事（怕别人拿你手机看）。绑在一个开关上，
   *   想要其中一样就必须接受另一样。
   *
   * 为什么不像"防窥"那样在切后台时临时开：`setWindowPrivacyMode` 是**异步**的，
   * 而 `onBackground` 到系统截快照之间的窗口极短，等 Promise 回来快照早已生成完 ——
   * 那样写等于没写（还会让人以为已经保护了）。这里改成**常驻**，进出后台都不用管。
   */
  static async apply(): Promise<boolean> {
    const win: window.Window | null = PrivacyShield.win;
    if (win === null) {
      // 窗口还没就绪（Ability 启动早期）→ 交给 attach 时那次调用
      return false;
    }
    const want: boolean = PrivacyShield.shotOn();
    if (want === PrivacyShield.applied) {
      return want;
    }
    return PrivacyShield.forceWindowMode(want);
  }

  /**
   * 临时放开隐私模式，跑完再恢复 —— 应用内「导出图片/分享」用。
   *
   * 为什么必须这么做：导出走的是 `UIContext.getComponentSnapshot()`。窗口隐私模式
   * 生效时系统会把该窗口的取帧结果做屏蔽，快照可能返回**全黑图**，于是用户看到
   * 「导出成功但图片是黑的」。导出是低频操作，两次跨进程调用换"隐私模式可以默认开"
   * 是划算的。
   */
  static async withSnapshot<T>(fn: () => Promise<T>): Promise<T> {
    const restore: boolean = PrivacyShield.applied;
    if (restore) {
      await PrivacyShield.forceWindowMode(false);
      // 让渲染侧真正切过来（跨进程调用返回不代表帧已解封）
      await PrivacyShield.sleep(40);
    }
    try {
      return await fn();
    } finally {
      if (restore) {
        await PrivacyShield.forceWindowMode(true);
      }
    }
  }

  /** 无视 applied 缓存强制下发一次（内部用） */
  private static async forceWindowMode(on: boolean): Promise<boolean> {
    const win: window.Window | null = PrivacyShield.win;
    if (win === null) {
      return false;
    }
    try {
      await win.setWindowPrivacyMode(on);
      PrivacyShield.applied = on;
      AppStorage.setOrCreate<boolean>(PrivacyShield.KEY_ACTIVE, on);
      LogStore.log('隐私', '快照保护', on ? '已开启' : '已关闭', '窗口隐私模式');
      return on;
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      const code: number = (err === null || err === undefined) ? -1 : Number(err.code);
      PrivacyShield.applied = false;
      AppStorage.setOrCreate<boolean>(PrivacyShield.KEY_ACTIVE, false);
      // 不抛给调用方：设不上就是设不上（部分设备/PC 窗口不支持），功能照常用
      LogStore.log('隐私', '快照保护', `设置失败 code=${code}`, String(err?.message ?? ''));
      return false;
    }
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(resolve, ms);
    });
  }
}

/**
 * 敏感数值打码工具。
 *
 * 用法（`rev` 必须传，否则界面不会跟着开关刷新 —— 与 `GlassMaterial.graySecondary(tick, …)`
 * 是同一套约定：build() 里读到 `this.privacyRev` 才算登记了响应式依赖）：
 * ```ts
 * @StorageProp('privacyRev') privacyRev: number = 0;
 * Text(SensitiveText.masked(this.gpaText, this.privacyRev))
 * ```
 *
 * 为什么不做成 `@Component`：调用点有十几处，且大多是 `Text(...)` 上的 fontSize/color/
 * fontWeight 一长串链式修饰；改成组件要重写每个调用点的整条样式链。静态函数 + 显式
 * rev 参数能在**不动样式**的前提下拿到同一份响应式能力。
 */
export class SensitiveText {
  /**
   * 打码占位符：实心方块（马赛克像素块），与数字位数相当但封顶。
   *
   * ⚠ 不复用 `█░`（U+2588 等 Block Elements）：那些码位在鸿蒙默认中文字体里缺字，
   *   会渲染成豆腐块。`■`(U+25A0) 属 GB2312 第 1 区符号，与 `●` 同一 EAW=Ambiguous
   *   量宽档，换过来不会改变任何格子的宽度预算。
   */
  private static readonly BLOCK: string = '■';
  private static readonly MAX_BLOCKS: number = 6;
  /**
   * 马赛克上的高斯模糊半径。
   *
   * 3.2 是"够糊但不成一团"的临界：方块边缘被抹平连成一条色带，既读不出位数节奏，
   * 也不会糊到发灰看起来像加载失败。**必须配合 `blurOf()` 用**，只换字符不糊，
   * 观感仍然是"一排方块"，不是马赛克。
   */
  private static readonly BLUR: number = 3.2;

  static needMask(): boolean {
    return PrivacyShield.maskNumbers();
  }

  /**
   * 马赛克模糊半径（0 = 不打码，调用点直接 `.blur(...)`）。
   *
   * 用法：
   * ```ts
   * Text(SensitiveText.masked(this.value, this.privacyRev))
   *   .blur(SensitiveText.blurOf(this.privacyRev))
   * ```
   * `blur` 只影响绘制、不影响布局，所以打码前后数值占的宽度完全一致，
   * 不会因为开了开关就把同一排统计格撑得高低不齐。
   */
  static blurOf(rev: number): number {
    // rev 同 masked()：只用来登记响应式依赖
    if (rev < 0 || !PrivacyShield.maskNumbers()) {
      return 0;
    }
    return SensitiveText.BLUR;
  }

  /**
   * 按开关决定返回原文还是打码文本。
   *
   * 只把**数字**换成 ■：小数点、百分号、斜杠、括号保留，这样 `3.62` → `■.■■`、
   * `85.5%` → `■■.■%`，既能看出"这里是个数值"，又读不出具体值。
   * 配合 `blurOf()` 的模糊，最终呈现是一条马赛克色带。
   * 非数字内容（"暂无"、"未公布"）原样返回 —— 打码一个不存在的数值没有意义。
   */
  static masked(value: string, rev: number): string {
    // rev 只用来登记响应式依赖（build() 里读它才算订阅），不参与计算
    if (rev < 0 || !PrivacyShield.maskNumbers() || value.length === 0) {
      return value;
    }
    let out: string = '';
    let blocks: number = 0;
    for (let i: number = 0; i < value.length; i++) {
      const ch: string = value.charAt(i);
      if (ch >= '0' && ch <= '9') {
        blocks++;
        out += blocks <= SensitiveText.MAX_BLOCKS ? SensitiveText.BLOCK : '';
      } else {
        out += ch;
      }
    }
    return out.length > 0 ? out : value;
  }
}
