/**
 * `uiMaterial`（系统沉浸材质，HMS ArkUI 扩展）的 OpenHarmony 空实现层。
 *
 * 为什么有这一层：`uiMaterial` 是华为 ArkUI 的系统材质能力，OpenHarmony SDK 的
 * `@kit.ArkUI` 里**没有**这个导出，`systemMaterial()` 属性也不存在。
 *
 * 设计：**不是删功能，是让既有降级链自己生效**。
 *   现有代码（`common/SystemMaterial.ets` / `common/GlassMaterial.ets`）的写法本来就是
 *   「拿不到材质就回落毛玻璃」：
 *       const m = getImmersiveMaterial(...);      // 内部 new uiMaterial.ImmersiveMaterial()
 *       if (m !== null) instance.systemMaterial(m);
 *       else instance.backgroundBlurStyle(BlurStyle.Thin);
 *   所以这里只要让 `ImmersiveMaterial` 构造**抛异常**、`isImmersiveMaterialSupported()` 返 false、
 *   `getMaterialInfo().state = DISABLE`，59 个引用点全部自动走毛玻璃分支，一行调用代码都不用改。
 *
 * ⚠ 为什么用 `namespace` 而不是 `export const uiMaterial = {...}`：
 *   调用方把 `uiMaterial.Material` / `uiMaterial.ImmersiveStyle` 当**类型**用，
 *   把 `uiMaterial.isImmersiveMaterialSupported()` 当**值**用。
 *   ArkTS 里只有 namespace 能同时充当「类型空间 + 值空间」，const 对象只有值空间
 *   （会报 has no exported member named 'uiMaterial'）。
 *
 * ⚠ 刻意让 `ImmersiveMaterial` 构造抛异常（而不是返回空对象）：
 *   调用方是 `try { built = new ... } catch { built = null; lastError = ... }`，
 *   抛异常才会把「不支持」写进诊断信息，返回空对象反而会被当成构造成功、下发一个空材质。
 */

export namespace uiMaterial {
  /** 沉浸档位（数值语义与 HMS 一致，仅用作内部编号） */
  export enum ImmersiveStyle {
    ULTRA_THIN = 0,
    THIN = 1,
    REGULAR = 2,
    THICK = 3,
    ULTRA_THICK = 4
  }

  /** 系统材质开关状态 */
  export enum MaterialState {
    DISABLE = 0,
    ENABLE = 1
  }

  /** 材质句柄。开鸿版永远拿不到实例（构造即抛），保留类型供调用方注解 */
  export class Material {
    readonly style: ImmersiveStyle = ImmersiveStyle.REGULAR;
  }

  export interface LightEffectOptions {
    color?: string;
  }

  export interface ImmersiveOptions {
    style?: ImmersiveStyle;
    applyShadow?: boolean;
    materialColor?: string;
    interactive?: boolean;
    lightEffect?: LightEffectOptions;
  }

  /** 永不成功的材质构造：让调用方的 catch 分支接管，回落毛玻璃 */
  export class ImmersiveMaterial extends Material {
    constructor(_opts: ImmersiveOptions) {
      super();
      throw new Error('uiMaterial unavailable on OpenHarmony');
    }
  }

  export interface MaterialInfo {
    state: MaterialState;
  }

  /** 设备是否支持沉浸材质 —— 开鸿版恒 false */
  export function isImmersiveMaterialSupported(): boolean {
    return false;
  }

  /** 应用级材质状态 —— 恒 DISABLE，配合 isSystemMaterialDisabled() 直接走降级 */
  export function getMaterialInfo(): MaterialInfo {
    return { state: MaterialState.DISABLE };
  }

  /** 全局材质档位 —— 恒 REGULAR（仅用于设置页展示的默认值） */
  export function getGlobalMaterialLevel(): ImmersiveStyle {
    return ImmersiveStyle.REGULAR;
  }
}