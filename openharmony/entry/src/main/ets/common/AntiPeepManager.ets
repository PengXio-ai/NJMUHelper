/**
 * 防窥保护管理器（开源鸿蒙 OH 版）
 *
 * OH 版说明：`dlpAntiPeep`（DeviceSecurityKit / SystemCapability.Security.DlpAntiPeep）
 * 是华为专有能力，开源鸿蒙 SDK 不提供，因此本版不做前台窥屏检测。
 *
 * 本文件**对外接口与华为版逐字一致**（AntiPeepManager / PeepCap / PeepOpenResult /
 * acquire / release / refresh / warmUp / suspend / statusKey / requestEnable），
 * 这样页面代码在两端可以完全共用，不必出现 `if (isOH)` 分支。
 *
 * ⚠ 本文件不在 `tools/sync-oh.py` 的同步范围（按能力差异手工维护），
 * 所以华为版 AntiPeepManager 新增任何 public 方法，这里都要手工补一个同签名实现，
 * 否则调用方（EntryAbility 等 KEEP_AS_IS 文件）会在 OH 端编译失败。
 *
 * 能力缺口由「窗口隐私模式」兜底：EntryAbility 在应用切后台时打开隐私模式，
 * 多任务预览与录屏都拿不到成绩等敏感内容（见 EntryAbility.setPrivacyMode）。
 */
import { common } from '@kit.AbilityKit';
import { LogStore } from './LogStore';

/** 防窥能力 + 开关状态（与华为版同构，OH 版恒为 UNSUPPORTED） */
export enum PeepCap {
  UNKNOWN = 0,
  ON = 1,
  OFF = 2,
  NO_PERMISSION = 3,
  UNSUPPORTED = 4,
  ERROR = 5
}

/** 拉起系统防窥设置的结果（OH 版恒为失败，保持接口一致） */
export class PeepOpenResult {
  code: number = -1;
  key: string = '';
}

export class AntiPeepManager {
  static readonly KEY_HIDDEN: string = 'peepHidden';
  static readonly KEY_CAP: string = 'peepCap';

  private static users: string[] = [];
  private static initialized: boolean = false;

  /** 登记场景（OH 版无需监听，只做首次状态广播） */
  static acquire(tag: string): void {
    if (AntiPeepManager.users.indexOf(tag) < 0) {
      AntiPeepManager.users.push(tag);
    }
    AntiPeepManager.warmUp();
  }

  /** 注销场景 */
  static release(tag: string): void {
    const i: number = AntiPeepManager.users.indexOf(tag);
    if (i >= 0) {
      AntiPeepManager.users.splice(i, 1);
    }
  }

  /** 无系统能力可复核，保持空实现（接口对齐华为版） */
  static refresh(): void {
    AntiPeepManager.warmUp();
  }

  /**
   * 应用切后台时调用（接口对齐华为版）。
   *
   * OH 版没有前台窥屏监听，理论上没有隐藏态可复位；但**必须保留这个方法** ——
   * EntryAbility 是 KEEP_AS_IS 文件（双端手工维护），它无条件调用 suspend()。
   * 少了这个方法 OH 版直接编译失败：Property 'suspend' does not exist。
   *
   * 仍然显式写一次 false 而不是空函数：万一将来 OH 侧补上监听，
   * 这里就是现成的收敛点；且保证"切后台必定不残留蒙层"这条不变量两端一致。
   */
  static suspend(): void {
    AppStorage.setOrCreate<boolean>(AntiPeepManager.KEY_HIDDEN, false);
  }

  /** 首次调用时把结论写进 AppStorage，供设置页展示「本机不支持」 */
  static warmUp(): void {
    if (AntiPeepManager.initialized) {
      return;
    }
    AntiPeepManager.initialized = true;
    AppStorage.setOrCreate<boolean>(AntiPeepManager.KEY_HIDDEN, false);
    AppStorage.setOrCreate<number>(AntiPeepManager.KEY_CAP, Number(PeepCap.UNSUPPORTED));
    LogStore.log('防窥', '能力', 'OH 版不支持 DlpAntiPeep（后台隐私模式兜底）', '');
  }

  /** 设置行状态文案（未翻译，调用方过 T()） */
  static statusKey(): string {
    return '本机不支持';
  }

  static get isHidden(): boolean {
    return false;
  }

  static get capability(): PeepCap {
    return PeepCap.UNSUPPORTED;
  }

  /** 开源鸿蒙无对应系统能力，直接返回不可用，不弹任何系统界面 */
  static async requestEnable(_context: common.UIAbilityContext): Promise<PeepOpenResult> {
    const r: PeepOpenResult = new PeepOpenResult();
    r.code = -1;
    r.key = '本机不支持防窥保护';
    return r;
  }
}
