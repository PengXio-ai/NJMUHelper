/**
 * 防窥保护管理器（静态单例 · 单监听 · 多播到 AppStorage）
 *
 * 基于 HarmonyOS DeviceSecurityKit 的 dlpAntiPeep 模块监听系统防窥状态：
 * 非机主窥屏时把全局 KEY_HIDDEN 置 true，蒙层组件订阅后整块遮住敏感内容。
 *
 * ── 相比旧版（每页 new 一个实例）改了什么 ────────────────────────────────
 *  1. **单例 + 单监听**：旧版每个页面各自 new 一个 → 学业页和成绩页同时活着时
 *     系统里会注册两条 `on('dlpAntiPeep')`；多开几次页面就多几条，回调成倍。
 *     现在全局只有一条监听，页面用 `acquire(tag)` / `release(tag)` 登记"我关心"。
 *  2. **能力结论只探测一次**：旧版 `start()` 在开关未开时直接 return，但下次进页面
 *     仍会重新 IPC 一遍 —— 而缺权限/不支持这两种情况**永远**是同一个错，
 *     旧版等于每次进页面刷一条失败日志。现在结论落 PeepCap，NO_PERMISSION /
 *     UNSUPPORTED 直接短路，只有 ON / OFF 才按 TTL 低频复核。
 *  3. **错误按 BusinessError.code 分流**，不再用 `msg.indexOf('not supported')`
 *     字符串匹配（错误文案随系统语言变，中文机上永远匹配不到 → 全被记成异常）。
 *  4. **状态走 AppStorage 广播**：蒙层组件订阅 KEY_HIDDEN 即可，页面不用再
 *     维护 `@State isPeeped` + 回调，也就没有"页面销毁回调还在写已销毁状态"的问题。
 *  5. **开关被关掉时主动摘监听**：旧版开关关掉后 `listening` 仍为 true，
 *     蒙层会一直停在最后状态。
 *
 * ── 权限说明（重要）────────────────────────────────────────────────────
 *  `ohos.permission.DLP_GET_HIDE_STATUS` 是**ACL 受限权限**（availableLevel=system_basic）。
 *  状态：**已获批并启用**（2026-11-26）。
 *    · AGC「ACL 权限」已过审；Release Profile 已带 `acls.allowed-acls`
 *    · `module.json5` 已取消该权限的注释（此前注释掉是为了避免安装失败）
 *  ⇒ 此后**换 profile 前必须先确认新 profile 的 acls 里仍有这条**，否则安装会直接失败。
 *
 *  运行期仍可能拿不到状态，三种情况各自有明确结论，不要混为一谈：
 *    · 201 → NO_PERMISSION（授权被收回 / 换了不带 acls 的 profile）
 *    · 801 → UNSUPPORTED（设备没有该能力）
 *    · 开关未开 → OFF（权限与能力都正常，纯粹是用户没开）
 *  且 `refresh()` 允许推翻 NO_PERMISSION / UNSUPPORTED，授权到位后无需重装即可自愈。
 *
 *  另需：设备已录入人脸 + 用户已在「设置 > 隐私与安全 > 防窥保护」开启。
 */
import { dlpAntiPeep } from '@kit.DeviceSecurityKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LogStore } from './LogStore';

/** 防窥能力 + 开关状态（一个值同时表达"能不能用"和"开没开"，避免设置页拼两个布尔） */
export enum PeepCap {
  /** 尚未探测出结论 */
  UNKNOWN = 0,
  /** 可用且开关已开启 */
  ON = 1,
  /** 可用但开关未开启 */
  OFF = 2,
  /** 缺少 ohos.permission.DLP_GET_HIDE_STATUS（错误码 201） */
  NO_PERMISSION = 3,
  /** 设备 / 系统不支持（错误码 801） */
  UNSUPPORTED = 4,
  /** 其它异常（1020600001 等） */
  ERROR = 5
}

/** 拉起系统防窥设置的结果（供设置页给准确反馈，而不是只刷新一个布尔标签） */
export class PeepOpenResult {
  /** AntiPeepOptionsResult 枚举值；异常时为 -1 */
  code: number = -1;
  /** 给用户看的提示文案（未翻译，调用方过 T()） */
  key: string = '';
}

export class AntiPeepManager {
  /** AppStorage 键：当前是否处于窥屏隐藏态（蒙层组件订阅） */
  static readonly KEY_HIDDEN: string = 'peepHidden';
  /** AppStorage 键：PeepCap 探测结论（设置页订阅） */
  static readonly KEY_CAP: string = 'peepCap';

  /** 关心防窥的场景标记（幂等加入 / 精确移除，避免多页互相拨计数拨错） */
  private static users: string[] = [];
  /** 系统监听回调引用：off 不带回调会摘掉该事件**全部**监听，必须存下来 */
  private static handler: ((info: dlpAntiPeep.DlpAntiPeepStatus) => void) | null = null;
  private static listening: boolean = false;
  /** 探测进行中：防止 acquire 连点导致并发 IPC */
  private static probing: boolean = false;
  /** 探测进行中被要求复核（探测收尾后补跑一次，见 refresh()） */
  private static pendingRefresh: boolean = false;
  private static hidden: boolean = false;
  private static cap: PeepCap = PeepCap.UNKNOWN;
  private static probedAt: number = 0;
  /** 开关状态复核周期：开关只可能在系统设置里改，60s 足够，且只在有页面关心时才跑 */
  private static readonly SWITCH_TTL: number = 60000;

  // ── 页面侧入口 ──────────────────────────────────────────────────────

  /**
   * 登记一个关心防窥的页面 / 场景，并确保监听已就绪。
   * 幂等：同一个 tag 重复调用不会重复注册。
   *
   * @param tag 场景名（'academic' / 'score' …），release 时必须传同一个
   */
  static acquire(tag: string): void {
    if (AntiPeepManager.users.indexOf(tag) < 0) {
      AntiPeepManager.users.push(tag);
    }
    AntiPeepManager.ensure();
  }

  /**
   * 注销场景。全部注销后摘掉系统监听（stop 之后不再有任何回调开销）。
   *
   * @param tag 同 acquire
   */
  static release(tag: string): void {
    const i: number = AntiPeepManager.users.indexOf(tag);
    if (i >= 0) {
      AntiPeepManager.users.splice(i, 1);
    }
    if (AntiPeepManager.users.length === 0) {
      AntiPeepManager.detach();
    }
  }

  /** 应用回到前台 / 用户从系统设置返回时强制复核一次（开关可能刚被改） */
  static refresh(): void {
    if (AntiPeepManager.probing) {
      // ★ 不能直接丢掉：回前台这一次 refresh 恰恰是最重要的（用户可能刚在系统设置里
      //   把防窥开关拨了）。旧写法 `if (probing) return;` 会把它吞掉，于是
      //   「去设置里开了防窥 → 回来还是没生效」要等下一次 TTL 复核（最长 60s）才恢复。
      //   这里只记一个待办，等当前探测收尾后补跑一次。
      AntiPeepManager.pendingRefresh = true;
      return;
    }
    AntiPeepManager.probedAt = 0;
    // 无权限 / 不支持这两个结论允许被推翻：用户可能刚去 AGC 授权或换了设备能力
    if (AntiPeepManager.cap === PeepCap.NO_PERMISSION || AntiPeepManager.cap === PeepCap.UNSUPPORTED) {
      AntiPeepManager.cap = PeepCap.UNKNOWN;
    }
    AntiPeepManager.probe();
  }

  /** 预热探测（设置页展示状态用，不需要登记场景） */
  static warmUp(): void {
    AntiPeepManager.ensure();
  }

  /** 设置行展示用的状态文案 key（未翻译，调用方过 T()） */
  static statusKey(): string {
    if (AntiPeepManager.cap === PeepCap.ON) {
      return '已开启';
    }
    if (AntiPeepManager.cap === PeepCap.OFF) {
      return '未开启';
    }
    if (AntiPeepManager.cap === PeepCap.NO_PERMISSION) {
      // 受限权限未获 ACL 授权 → 系统永远不会给状态。对用户统一说「暂不可用」，
      // 具体原因（201 + 怎么申请 ACL）只写日志，免得用户跑去系统设置里反复开关。
      return '暂不可用';
    }
    if (AntiPeepManager.cap === PeepCap.UNSUPPORTED) {
      return '本机不支持';
    }
    if (AntiPeepManager.cap === PeepCap.ERROR) {
      return '暂不可用';
    }
    return '检测中';
  }

  /** 当前是否处于窥屏隐藏态 */
  static get isHidden(): boolean {
    return AntiPeepManager.hidden;
  }

  /** 当前探测结论 */
  static get capability(): PeepCap {
    return AntiPeepManager.cap;
  }

  /**
   * 拉起系统防窥设置并引导开启，返回可展示的结果。
   *
   * 注意：`requestAntiPeepOptions` 在未开启时会弹系统自己的引导页，返回
   * SUCCESS / FAIL / ALREADY_ON；录入人脸缺失时抛 1020600004。
   */
  static async requestEnable(context: common.UIAbilityContext): Promise<PeepOpenResult> {
    const r: PeepOpenResult = new PeepOpenResult();
    // 参数校验：调用方写的是 `getContext(this) as common.UIAbilityContext`，
    // 而 `as` 只是编译期断言、**不改运行期类型**（ArkTS 也一样）——
    // 窗口未就绪时它其实是 undefined，直接传下去会在 SDK 内部抛一个
    // 看不出原因的类型错误，用户只看到"点了没反应"。
    if (context === undefined || context === null) {
      r.code = -1;
      r.key = '窗口尚未就绪，请稍后再试';
      LogStore.log('防窥', '拉起设置', '跳过', 'context 为空');
      return r;
    }
    if (AntiPeepManager.cap === PeepCap.NO_PERMISSION || AntiPeepManager.cap === PeepCap.UNSUPPORTED) {
      // 结论已定：调下去也只会再抛一次 201/801，直接给出可理解的答复
      r.code = -1;
      r.key = '当前版本暂不支持自动防窥，已为你开启后台内容保护';
      return r;
    }
    try {
      const res: dlpAntiPeep.AntiPeepOptionsResult = await dlpAntiPeep.requestAntiPeepOptions(context);
      r.code = Number(res);
      if (res === dlpAntiPeep.AntiPeepOptionsResult.SUCCESS) {
        r.key = '防窥保护已开启';
      } else if (res === dlpAntiPeep.AntiPeepOptionsResult.ALREADY_ON) {
        r.key = '防窥保护已开启';
      } else {
        r.key = '未能开启，请到系统设置中手动开启';
      }
      // 系统侧状态刚变过，立刻复核（refresh 内部会跳过并发探测）
      AntiPeepManager.probedAt = 0;
      AntiPeepManager.refresh();
      LogStore.log('防窥', '拉起设置', r.key, `result=${r.code}`);
      return r;
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      const code: number = (err === null || err === undefined) ? -1 : Number(err.code);
      r.code = -1;
      if (code === 1020600004) {
        r.key = '请先在系统中录入人脸';
      } else if (code === 201) {
        // 受限权限未获授权：不是用户能在系统设置里解决的，别往设置页引
        r.key = '当前版本暂不支持自动防窥，已为你开启后台内容保护';
        AntiPeepManager.onProbeError(err);
      } else if (code === 801) {
        r.key = '本机不支持防窥保护';
        AntiPeepManager.onProbeError(err);
      } else {
        r.key = '开启失败，请到系统设置中重试';
      }
      LogStore.log('防窥', '拉起设置', `失败 code=${code}`, String(err?.message ?? ''));
      return r;
    }
  }

  // ── 内部状态机 ──────────────────────────────────────────────────────

  /** 判断是否需要重新探测：结论新鲜且监听在位时直接跳过 */
  private static ensure(): void {
    if (AntiPeepManager.probing) {
      return;
    }
    if (AntiPeepManager.cap === PeepCap.NO_PERMISSION || AntiPeepManager.cap === PeepCap.UNSUPPORTED) {
      // 结论已定：再调也是同一个错，别刷日志也别浪费 IPC
      return;
    }
    const fresh: boolean = Date.now() - AntiPeepManager.probedAt < AntiPeepManager.SWITCH_TTL;
    // ON 且监听已在：TTL 内没有任何事可做
    if (AntiPeepManager.cap === PeepCap.ON && AntiPeepManager.listening && fresh) {
      return;
    }
    // OFF：开关根本没开，本来就不该有监听，TTL 内也不必再问一次系统。
    // 旧写法把 listening 写进条件，而 OFF 时 listening 恒为 false →
    // 每进一次关心防窥的页面就白调一次 isDlpAntiPeepSwitchOn()。
    if (AntiPeepManager.cap === PeepCap.OFF && fresh) {
      return;
    }
    AntiPeepManager.probe();
  }

  private static probe(): void {
    // 先用 canIUse 判能力：设备不支持时这里直接短路，不必让 API 抛 801 再 catch
    let supported: boolean = false;
    try {
      supported = canIUse('SystemCapability.Security.DlpAntiPeep');
    } catch (e) {
      supported = false;
    }
    if (!supported) {
      AntiPeepManager.probedAt = Date.now();
      AntiPeepManager.setCap(PeepCap.UNSUPPORTED);
      AntiPeepManager.apply(false);
      LogStore.log('防窥', '能力', '设备不支持 DlpAntiPeep（已降级）', '');
      return;
    }
    AntiPeepManager.probing = true;
    dlpAntiPeep.isDlpAntiPeepSwitchOn().then((on: boolean) => {
      AntiPeepManager.probedAt = Date.now();
      if (!on) {
        AntiPeepManager.setCap(PeepCap.OFF);
        AntiPeepManager.detach();
        AntiPeepManager.apply(false);
        AntiPeepManager.settle();
        return;
      }
      AntiPeepManager.setCap(PeepCap.ON);
      AntiPeepManager.attach();
      AntiPeepManager.settle();
    }).catch((e: BusinessError) => {
      AntiPeepManager.probedAt = Date.now();
      AntiPeepManager.onProbeError(e);
      AntiPeepManager.settle();
    });
  }

  /**
   * 探测收尾：放开 probing，并补跑一次被丢弃的 refresh()。
   * 放在这里而不是每个分支各写一遍，是为了将来加分支时不会再漏掉 pendingRefresh。
   */
  private static settle(): void {
    AntiPeepManager.probing = false;
    if (!AntiPeepManager.pendingRefresh) {
      return;
    }
    AntiPeepManager.pendingRefresh = false;
    AntiPeepManager.probedAt = 0;
    AntiPeepManager.probe();
  }

  /** 注册系统监听并同步一次当前状态 */
  private static attach(): void {
    if (AntiPeepManager.listening) {
      return;
    }
    try {
      const st: dlpAntiPeep.DlpAntiPeepStatus = dlpAntiPeep.getDlpAntiPeepInfo();
      const h: (info: dlpAntiPeep.DlpAntiPeepStatus) => void =
        (info: dlpAntiPeep.DlpAntiPeepStatus) => {
          AntiPeepManager.apply(info === dlpAntiPeep.DlpAntiPeepStatus.HIDE);
        };
      AntiPeepManager.handler = h;
      dlpAntiPeep.on('dlpAntiPeep', h);
      AntiPeepManager.listening = true;
      AntiPeepManager.probedAt = Date.now();
      AntiPeepManager.apply(st === dlpAntiPeep.DlpAntiPeepStatus.HIDE);
      LogStore.log('防窥', '监听', '已启动', '');
    } catch (e) {
      AntiPeepManager.handler = null;
      AntiPeepManager.listening = false;
      AntiPeepManager.onProbeError(e as BusinessError);
    }
  }

  /** 摘掉系统监听（回调引用必须一起带上，否则会摘掉别人的监听） */
  private static detach(): void {
    if (AntiPeepManager.listening && AntiPeepManager.handler !== null) {
      try {
        dlpAntiPeep.off('dlpAntiPeep', AntiPeepManager.handler);
      } catch (e) {
        // 清理失败不阻断：下次 attach 前 listening 已是 false，不会双注册
      }
    }
    AntiPeepManager.handler = null;
    AntiPeepManager.listening = false;
  }

  /** 错误按错误码分流，不再靠文案字符串猜 */
  private static onProbeError(e: BusinessError): void {
    const code: number = (e === null || e === undefined) ? -1 : Number(e.code);
    const msg: string = (e === null || e === undefined) ? 'unknown' : String(e.message ?? '');
    if (code === 201) {
      AntiPeepManager.setCap(PeepCap.NO_PERMISSION);
      LogStore.log('防窥', '权限', '缺少 DLP_GET_HIDE_STATUS（已降级）', msg);
    } else if (code === 801) {
      AntiPeepManager.setCap(PeepCap.UNSUPPORTED);
      LogStore.log('防窥', '能力', '设备不支持（已降级）', msg);
    } else {
      AntiPeepManager.setCap(PeepCap.ERROR);
      LogStore.log('防窥', '探测异常', `code=${code}`, msg);
    }
    // 这里**不能**无差别 apply(false)。
    //
    // 探测失败不等于系统解除了窥屏：如果此刻正处于隐藏态（用户正被旁边的人看着），
    // 一次 IPC 抖动就把蒙层撤掉，等于当场把成绩单亮出去 —— 安全组件必须 fail-closed。
    //
    // 但 NO_PERMISSION / UNSUPPORTED 是"这个包/这台设备永远收不到 HIDE 回调"的终局结论：
    // 此时若还留着隐藏态，就再也等不到系统回调来撤销，整屏蒙层会永久卡死、用户只能卸载。
    // 所以只对这两种终局放开，其余异常保持现状，交给 60s 后的 TTL 复核自我修复。
    if (AntiPeepManager.cap !== PeepCap.ERROR) {
      AntiPeepManager.apply(false);
    }
  }

  /**
   * 应用切后台时调用：摘监听并把隐藏态复位。
   *
   * 为什么必须复位：后台期间系统可能仍报 HIDE（锁屏前那一刻被判成非机主）。
   * 用户自己拿回设备点开应用，第一帧就是整屏蒙层，要等他正对屏幕、系统重新判定成机主
   * 才会消失 —— 中间那几秒看起来就是"应用坏了"。
   * 回前台由 EntryAbility.onForeground → refresh() 重新探测并 attach，状态跟系统重新对齐。
   */
  static suspend(): void {
    AntiPeepManager.detach();
    AntiPeepManager.probedAt = 0;
    AntiPeepManager.pendingRefresh = false;
    // 结论（ON/OFF）保留：开关不会因为切后台而改变，回前台只需重新 attach
    AntiPeepManager.apply(false);
    // ⚠ 这里撤遮罩是**安全**的，因为「切后台瞬间」不再依赖 DLP 遮罩兜底：
    //   `PrivacyShield` 的窗口隐私模式是常驻开启的，系统截的任务快照本身就是空白。
    //   （反过来说：如果哪天把窗口隐私模式默认关掉，这里就会出现
    //   「切出去的一瞬间任务预览里能看到成绩单」的洞。）
  }

  private static setCap(v: PeepCap): void {
    if (v === AntiPeepManager.cap) {
      return;
    }
    AntiPeepManager.cap = v;
    AppStorage.setOrCreate<number>(AntiPeepManager.KEY_CAP, Number(v));
  }

  /** 唯一写隐藏态的地方：写 AppStorage 即完成对全部蒙层的广播 */
  private static apply(v: boolean): void {
    if (v === AntiPeepManager.hidden) {
      return;
    }
    AntiPeepManager.hidden = v;
    AppStorage.setOrCreate<boolean>(AntiPeepManager.KEY_HIDDEN, v);
    LogStore.log('防窥', '状态', v ? '已隐藏' : '可显示', '');
  }
}
