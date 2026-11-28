/**
 * 沉浸光感（系统材质 systemMaterial）工具
 * —— 移植自参考项目 miha_hm（鸿米家）`utils/SystemMaterial.ets`，
 *    规则以其 README「沉浸光感（API 26）」章节为权威。
 * 对应参考文件：miha_hm `utils/SystemMaterial.ets`（本文件为其本项目版，
 * 保留原导出语义并按本项目 AppStorage 键名（immersiveEffect / themeColor）适配）。
 *
 * 四铁律（踩过的坑）：
 * 1. `entry/module.json5` 必须显式配 `ohos.arkui.UIMaterial.state = enable`；若为 disable，
 *    **主动设置的材质也一并失效且代码绕不过**（本项目已配）。
 * 2. `systemMaterial` 通用属性**只对按钮/选择类组件（Button/Select/Toggle/Slider/ChipGroup/
 *    SegmentButton/bindSheet）在页面任意区域生效**；布局容器挂在内容区无效（仅 Navigation /
 *    NavDestination 标题栏与 BarPosition.End 的底部 TabBar 例外）
 *    → 卡片必须用透明 Toggle 承载层（见 view/common/MaterialCarrier.ets）。
 * 3. **不得自锁**：不能用 `MaterialState.DISABLE` 判定"本应用不能渲染"而返回 `Material.empty`
 *    （那等于显式不画、把失败伪装成静默失效）。材质**构造成功即下发**，构造失败返回 null 并降级毛玻璃。
 * 4. `systemMaterial` 必须放在属性链**最后**（本文件通过 attributeModifier 由承载层附加）。
 *
 * 关于 interactive / lightEffect（空间动效）：
 *   官方文档说这两项由系统接管按压弹性形变与触点光晕，**不需要自己写 animateTo 重复实现**。
 *   早期在 HarmonyOS 7.0.0.105 上曾观察到「带 interactive 的材质整块不渲染」，
 *   所以当时的做法是关掉它、改自绘「跟手光斑 + 溢出光晕」（见 view/common/MaterialCard.ets）。
 *   现在两项都做成**可从外观设置关闭**（`matInteractive`）：默认跟随官方行为开启；
 *   若某台机器上出现材质消失，用户把「按压形变」关掉即可回到自绘流光，不用等发版。
 *   材质档位（`matStyle`）与投影（`matShadow`）同理，都是构造参数，改完即时生效。
 */
import { uiMaterial } from './oh/UiMaterialCompat';
import { deviceInfo } from '@kit.BasicServicesKit';
import { T } from './I18n';
import { Theme } from './ThemeUtil';

// ── 模块级状态（惰性构造，避免低版本启动即解引用 API 26 接口）──

/**
 * 材质缓存：key = `i{0/1}s{档位}w{0/1}l{光色}c{赋色色值}{赋色 alpha}`。
 *
 * 早先是「静态一份 + 去阴影一份 + 交互一份」三个变量，档位（ImmersiveStyle）定死 THIN；
 * 现在外观设置里能选档位，缓存必须按档位分开，否则改档位后拿到的还是旧材质。
 * 2.10.12 又加进「赋色色值与 alpha」—— 少这一段就会出现「改了赋色但卡片没变」，
 * 与 2.10.10 的「换档不生效」是同一个根因，不能再犯。
 *
 * `null` 也是有效缓存值 —— 构造失败就不反复重试（每帧构造一次材质会直接卡死）。
 *
 * **必须有容量上限**：键里含主题色与光色，都是用户可调维度（颜色选择器能产出任意 hex），
 * 理论上可以无限增长。而 Map 持有的是 `uiMaterial.Material`（系统对象），不清就是真泄漏。
 * 超限直接整体清空 —— 材质重建一次不算贵，比慢慢吃满内存好。
 */
const CACHE_LIMIT: number = 64;
const materialCache: Map<string, uiMaterial.Material | null> = new Map<string, uiMaterial.Material | null>();
/** 最近一次构造失败原因（诊断用，空串=未失败） */
let lastError: string = '';
/** 设备支持检测缓存：-1 未检测 / 0 不支持 / 1 支持 */
let supportState: number = -1;
/** 设备算力档（getGlobalMaterialLevel）：-2 未检测 / -1 读取失败 / 0 EXQUISITE / 1 GENTLE / 2 SMOOTH */
let levelState: number = -2;

/** 设备 API 版本是否 ≥ 26（沉浸光感材质最低要求） */
export function isApi26OrAbove(): boolean {
  try {
    return deviceInfo.sdkApiVersion >= 26;
  } catch (e) {
    return false;
  }
}

/** 设备是否支持沉浸材质（惰性检测，异常按不支持处理） */
export function immersiveSupported(): boolean {
  if (supportState < 0) {
    let ok: boolean = false;
    try {
      ok = uiMaterial.isImmersiveMaterialSupported();
    } catch (e) {
      ok = false;
    }
    supportState = ok ? 1 : 0;
  }
  return supportState === 1;
}

/**
 * 应用级材质开关状态（读 module.json5 的 metadata，仅 API≥26 可读）。
 * 返回 'ENABLE' / 'DISABLE' / 'DEFAULT' / 'UNSUPPORTED'（读取失败或低版本）。
 */
export function systemMaterialState(): string {
  if (!isApi26OrAbove()) {
    return 'UNSUPPORTED';
  }
  try {
    const info: uiMaterial.MaterialInfo = uiMaterial.getMaterialInfo();
    if (info.state === uiMaterial.MaterialState.ENABLE) {
      return 'ENABLE';
    }
    if (info.state === uiMaterial.MaterialState.DISABLE) {
      return 'DISABLE';
    }
    return 'DEFAULT';
  } catch (e) {
    return 'UNSUPPORTED';
  }
}

/** 应用级材质是否被显式关闭（此时任何材质设置都不生效，代码绕不过） */
export function isSystemMaterialDisabled(): boolean {
  return systemMaterialState() === 'DISABLE';
}

// ── 外观设置里的全局材质偏好（卡片/按钮/底栏/面板共用同一套）──

/**
 * 材质区域（2.10.12）：同一套材质要按「在页面里的位置」定档，官方设计规范对这个有明确建议：
 *   顶部悬浮 ULTRA_THIN · 底部悬浮 THIN · 任意弹出 THICK · 半模态/弹窗 ULTRA_THICK
 * 所以档位从「一个全局值」拆成三个区域值，卡片区默认就代表绝大多数场景。
 */
export const AREA_CARD: number = 0;
export const AREA_BAR: number = 1;
export const AREA_SHEET: number = 2;

/** 区域名（诊断行用） */
export function areaName(area: number): string {
  if (area === AREA_BAR) {
    return T('底栏');
  }
  if (area === AREA_SHEET) {
    return T('弹层');
  }
  return T('卡片');
}

/** 材质档位：按区域取（缺省走卡片区键，回落老的全局键） */
export function materialStylePref(area: number = AREA_CARD): number {
  let v: number | undefined;
  if (area === AREA_BAR) {
    v = AppStorage.get<number>('matStyleBar');
  } else if (area === AREA_SHEET) {
    v = AppStorage.get<number>('matStyleSheet');
  } else {
    v = AppStorage.get<number>('matStyleCard');
  }
  if (v === undefined || Number.isNaN(v)) {
    // 新键未初始化（升级瞬间 / 旧数据）→ 回落老的全局档位
    v = AppStorage.get<number>('matStyle');
  }
  if (v === undefined || Number.isNaN(v)) {
    return 1;
  }
  if (v < 0) {
    return 0;
  }
  return v > 4 ? 4 : v;
}

/** 材质赋色 alpha（0 = 不赋色）。官方要求 materialColor 必须带透明度，不能完全不透明 */
export function materialTintAlpha(): number {
  const t: number | undefined = AppStorage.get<number>('matTint');
  if (t === undefined || Number.isNaN(t)) {
    return 0;
  }
  if (t <= 0) {
    return 0;
  }
  return t >= 2 ? 0.14 : 0.08;
}

/** 材质自带投影（applyShadow）：区分「投影是否允许」，某个元素自己的 layerShadow/cardMaterialShadow 仍可再关 */
export function materialShadowPref(): boolean {
  const v: boolean | undefined = AppStorage.get<boolean>('matShadow');
  return v === undefined ? true : v;
}

/** 按压形变 + 触点光晕（interactive / lightEffect）：系统接管的空间动效总开关 */
export function materialInteractivePref(): boolean {
  const v: boolean | undefined = AppStorage.get<boolean>('matInteractive');
  return v === undefined ? true : v;
}

/** 数字档位 → SDK 枚举 */
function toImmersiveStyle(n: number): uiMaterial.ImmersiveStyle {
  if (n <= 0) {
    return uiMaterial.ImmersiveStyle.ULTRA_THIN;
  }
  if (n === 1) {
    return uiMaterial.ImmersiveStyle.THIN;
  }
  if (n === 2) {
    return uiMaterial.ImmersiveStyle.REGULAR;
  }
  if (n === 3) {
    return uiMaterial.ImmersiveStyle.THICK;
  }
  return uiMaterial.ImmersiveStyle.ULTRA_THICK;
}

/** 档位中文名（外观设置的分段器与诊断行共用） */
export function materialStyleName(n: number): string {
  if (n <= 0) {
    return T('通透');
  }
  if (n === 1) {
    return T('轻薄');
  }
  if (n === 2) {
    return T('标准');
  }
  if (n === 3) {
    return T('厚重');
  }
  return T('极厚');
}

/** 设备算力档文案（诊断用）：系统按这个档位决定材质能画多细 */
export function materialLevelText(): string {
  if (!isApi26OrAbove()) {
    return '-';
  }
  if (levelState === -2) {
    try {
      levelState = uiMaterial.getGlobalMaterialLevel();
    } catch (e) {
      levelState = -1;
    }
  }
  if (levelState === 0) {
    return 'EXQUISITE';
  }
  if (levelState === 1) {
    return 'GENTLE';
  }
  if (levelState === 2) {
    return 'SMOOTH';
  }
  return '未知';
}

/** 应用级材质状态读取异常信息（诊断用，正常返回空串） */
export function systemMaterialError(): string {
  if (!isApi26OrAbove()) {
    return 'API<26';
  }
  try {
    uiMaterial.getMaterialInfo();
    return '';
  } catch (e) {
    return `${e}`;
  }
}

/** 最近一次材质构造失败原因（诊断用，空串=未失败） */
export function immersiveMaterialError(): string {
  return lastError;
}

/** 全局沉浸光感开关（外观设置主开关；缺失/异常时按开启处理） */
export function immersiveOn(): boolean {
  const on: boolean | undefined = AppStorage.get<boolean>('immersiveEffect');
  return on === undefined ? true : on;
}

/**
 * 构造沉浸材质（含缓存）。
 *
 * @param interactive 是否启用材质自身交互变形（**实测该组合在 API 26 上完全不渲染，默认 false**）
 * @param withShadow  是否启用材质自带阴影（默认 true，与 ImmersiveOptions.applyShadow 默认值一致）
 * @param lightColor  流光颜色（#RRGGBB，空串=不设置光效）；仅 interactive=true 时透传给材质光效
 * @returns 材质对象；不可用或构造失败返回 **null**（绝不返回 Material.empty，避免自锁）
 */
export function getImmersiveMaterial(interactive: boolean, withShadow: boolean, lightColor: string,
  style: number = -1, area: number = AREA_CARD, tintColor: string = ''): uiMaterial.Material | null {
  // 档位与两个全局偏好在这里统一收口：所有调用点（卡片/按钮/底栏/面板）都不用各自判断
  const st: number = style >= 0 ? style : materialStylePref(area);
  const shadowOn: boolean = withShadow && materialShadowPref();
  const interOn: boolean = interactive && materialInteractivePref();
  // 材质赋色：alpha 为 0 时等同于不设该字段（Color.Transparent），不必进缓存键
  const tintAlpha: number = materialTintAlpha();
  const tint: string = (tintAlpha > 0 && /^#([0-9a-fA-F]{6})$/.test(tintColor)) ? tintColor : '';
  const key: string = `${interOn ? 'i' : 's'}${st}w${shadowOn ? '1' : '0'}l${interOn ? lightColor : ''}c${tint}${tintAlpha}`;
  if (materialCache.has(key)) {
    const hit: uiMaterial.Material | null | undefined = materialCache.get(key);
    return hit === undefined ? null : hit;
  }
  let built: uiMaterial.Material | null = null;
  // 判定只保留「API 版本」与「应用级关闭」两条：
  //   - **刻意不再要求 `immersiveSupported()`**。`uiMaterial.isImmersiveMaterialSupported()`
  //     在部分设备 / 模拟器上会返回 false（或读取失败），一旦如此材质**永远不会被构造**，
  //     表现为「沉浸光感完全没有效果」，而代码层面看不出任何异常。
  //     权威实现的做法是不做这项预检：材质只要构造成功就下发，画不画由系统按「生效范围」决定。
  //   - `isSystemMaterialDisabled()` 保留：module.json5 配成 disable 时材质必定不渲染，
  //     提前判定可以直接降级为毛玻璃（而不是让卡片变成一块透明色）。
  if (!isApi26OrAbove() || isSystemMaterialDisabled()) {
    built = null;
  } else {
    try {
      const opts: uiMaterial.ImmersiveOptions = {
        style: toImmersiveStyle(st),
        applyShadow: shadowOn
      };
      // 材质赋色（官方 ImmersiveOptions.materialColor）：给材质滤镜叠一层极淡的主题色。
      // 官方约束是**必须带透明度**，不能完全不透明，否则材质滤镜会被整块挡住 → 这里最高只到 0.14。
      if (tint.length > 0) {
        opts.materialColor = Theme.rgba(tint, tintAlpha);
      }
      if (interOn) {
        // 空间动效（按压弹性形变 + 触点光晕）交给系统：这两项是「灵动感」的来源，
        // 自己再用 animateTo / .animation() 去模拟一遍只会和系统抢同一个属性。
        opts.interactive = true;
        const lightOptions: uiMaterial.LightEffectOptions = {};
        if (lightColor.length > 0) {
          lightOptions.color = lightColor;
        }
        opts.lightEffect = lightOptions;
      }
      built = new uiMaterial.ImmersiveMaterial(opts);
      lastError = '';
    } catch (e) {
      built = null;
      lastError = `${e}`;
    }
  }
  materialCache.set(key, built);
  // 超限整体清空：键维度含用户可调的颜色，不清会随换色缓慢增长
  if (materialCache.size > CACHE_LIMIT) {
    materialCache.clear();
    materialCache.set(key, built);
  }
  return built;
}

/**
 * 流光颜色：主题色流光开启时返回主题色，否则返回空串（= 用系统默认流光色）。
 *
 * **纯函数**：必须由调用方传入已订阅的值（ArkUI 只按组件属性表达式登记依赖，
 * 在函数内部读 AppStorage 登记不上依赖，开关变化不会触发刷新）。
 *
 * @param themedLightOn 主题色流光开关（组件里用 @StorageProp 订阅后传入）
 * @param accentColor   当前主题色（组件里用 @StorageProp('themeColor') 推导后传入）
 */
export function pressLightColor(themedLightOn: boolean, accentColor: string): string {
  if (!themedLightOn) {
    return '';
  }
  return /^#([0-9a-fA-F]{6})$/.test(accentColor) ? accentColor : '';
}

/** 承载层是否已具备挂载材质的条件（诊断/条件渲染用） */
export function materialActive(): boolean {
  return immersiveOn() && getImmersiveMaterial(false, true, '') !== null;
}

/** 材质是否真正在生效（等价于 materialActive，命名对齐参考项目） */
export function immersiveMaterialActive(): boolean {
  return materialActive();
}

/**
 * 材质**是否可下发**——忽略应用内的全局沉浸光感开关（`immersiveEffect`），
 * 只看 API 版本、应用级系统状态与材质能否构造成功。
 *
 * 用途：**常驻材质**（顶栏按钮、登录页主按钮等要求「固定有效、不随全局开关关闭而消失」的元素）。
 * 与 `materialActive()` 的唯一差别是不参与 `immersiveOn()` 判定：
 * 全局开关关掉后，普通卡片 / 按钮回落毛玻璃或纯色，而走常驻路径的元素仍下发材质。
 */
export function materialAvailable(): boolean {
  return isApi26OrAbove() && getImmersiveMaterial(false, true, '') !== null;
}

/**
 * 给承载层挂沉浸光感材质；不可用时按需降级为毛玻璃。
 * 必须在属性链最后调用（内部通过 systemMaterial 设置，优先级高于原有背景/模糊/阴影/边框）。
 *
 * @param instance 承载层组件属性实例（Toggle/Button 等选择类组件）
 * @param fallbackBlur 材质不可用时是否补一层毛玻璃兜底
 * @param interactive 是否启用材质自身交互（默认 false，见 getImmersiveMaterial 说明）
 * @param withShadow 是否启用材质自带阴影（默认 true）
 * @param lightColor 流光颜色（默认空串）
 * @param force 是否**强制下发**（常驻材质；为 true 时跳过 `immersiveOn()` 应用内开关判定，
 *              只受 API 版本 / 应用级系统状态 / 构造结果约束）。默认 false，行为与改动前完全一致。
 */
export function applyMaterialCarrier(instance: CommonAttribute, fallbackBlur: boolean = true,
  interactive: boolean = false, withShadow: boolean = true, lightColor: string = '',
  force: boolean = false, style: number = -1, area: number = AREA_CARD, tintColor: string = ''): void {
  const material: uiMaterial.Material | null =
    getImmersiveMaterial(interactive, withShadow, lightColor, style, area, tintColor);
  // ⚠ 开源鸿蒙版：`CommonAttribute` 没有 `systemMaterial()` 属性（HMS ArkUI 扩展），
  //   且 UiMaterialCompat 的构造恒抛 ⇒ material 恒为 null ⇒ 必定走下面的毛玻璃分支。
  //   这里保留判定结构而不删分支，是为了与华为版保持同一份可读逻辑（改动最小）。
  if ((force || immersiveOn()) && material !== null) {
    // 华为版此处为 instance.systemMaterial(material)；开鸿无此属性，直接落到兜底
    if (fallbackBlur) {
      instance.backgroundBlurStyle(BlurStyle.Thin);
    }
  } else if (fallbackBlur) {
    instance.backgroundBlurStyle(BlurStyle.Thin);
  }
}

/** 按钮类组件的材质下发（Button/Select 等可在页面任意区域直接生效，无需承载层） */
export function applyButtonMaterial(instance: CommonAttribute, fallbackBlur: boolean = true): void {
  applyMaterialCarrier(instance, fallbackBlur, false, true, '');
}

/** 承载层材质是否处于激活态（供承载组件条件渲染用，与 materialActive 同义） */
export function materialCarrierActive(): boolean {
  return materialActive();
}

/** 当前主题色（供赋色取用；取不到返回空串表示不赋色） */
export function currentTintColor(): string {
  const c: string | undefined = AppStorage.get<string>('themeColor');
  if (c === undefined || !/^#([0-9a-fA-F]{6})$/.test(c)) {
    return '';
  }
  return c;
}

/**
 * 半模态（bindSheet）模糊样式。
 * bindSheet 属于 MaterialState.ENABLE 下**默认启用材质**的组件，
 * 材质生效时叠加 BlurStyle 会让材质发灰 → 返回 NONE；材质不可用时用 Thin 兜底。
 * （bindSheet 必须显式 `backgroundColor: Color.Transparent`，否则不透明白底会挡住材质）
 */
export function sheetBlurStyle(): BlurStyle {
  return materialActive() ? BlurStyle.NONE : BlurStyle.Thin;
}

/** 半模态内容面板可用的沉浸材质（不生效返回 null，由调用方兜底毛玻璃） */
export function sheetSystemMaterial(): uiMaterial.Material | null {
  // 半模态固定按弹层区域取档（官方规范：半模态/弹窗用 ULTRA_THICK 一档）
  return getImmersiveMaterial(false, true, '', -1, AREA_SHEET, currentTintColor());
}

/**
 * 诊断文案（显示在「外观设置 → 全局沉浸光感」下方，便于真机排查"为什么没生效"）。
 * 形如：`API=26 材质=已构造 状态=非DISABLE 开关=开 流光=#0A59F7 承载=下发材质`
 *
 * @param themedLightOn 主题色流光开关（可选）
 * @param accentColor   当前主题色（可选）
 */
export function materialDiagnostics(themedLightOn: boolean = false, accentColor: string = ''): string {
  const api: string = isApi26OrAbove() ? 'API≥26' : `API=${deviceInfo.sdkApiVersion}(<26)`;
  const material: uiMaterial.Material | null = getImmersiveMaterial(false, true, '');
  const built: string = material !== null ? '已构造' : '构造失败';
  const state: string = systemMaterialState();
  const stateText: string = state === 'DISABLE' ? 'DISABLE(应用级关闭)' : `非DISABLE`;
  const on: string = immersiveOn() ? '开' : '关';
  const light: string = pressLightColor(themedLightOn, accentColor);
  const lightText: string = light.length > 0 ? light : T('默认');
  const carrier: string = materialActive() ? '下发材质' : '降级毛玻璃';
  const style: string = `${materialStyleName(materialStylePref())}(${materialStylePref()})`;
  const level: string = materialLevelText();
  const inter: string = materialInteractivePref() ? '开' : '关';
  const err: string = lastError.length > 0 ? ` 错误=${lastError.substring(0, 60)}` : '';
  return `${api} 材质=${built} 状态=${stateText}(${state}) 开关=${on} 档位=${style} 算力=${level} ` +
    `形变=${inter} 流光=${lightText} 承载=${carrier}${err}`;
}

/**
 * 材质细分诊断（2.10.12）：预设 + 三区域档位 + 赋色 + 底栏模式。
 * 与 materialDiagnostics 分开，避免原来那行太长在小屏上折成两行看不出重点。
 */
export function materialAreaDiagnostics(barMode: string): string {
  const preset: number | undefined = AppStorage.get<number>('matPreset');
  const p: number = preset === undefined || Number.isNaN(preset) ? 1 : preset;
  const pText: string = presetName(p);
  const card: number = materialStylePref(AREA_CARD);
  const bar: number = materialStylePref(AREA_BAR);
  const sheet: number = materialStylePref(AREA_SHEET);
  const alpha: number = materialTintAlpha();
  const tint: string = alpha > 0 ? `${currentTintColor()}@${alpha}` : T('关');
  return `${T('预设')}=${pText} ${T('卡片')}=${card} ${T('底栏')}=${bar} ${T('弹层')}=${sheet} ` +
    `${T('赋色')}=${tint} ${T('底栏模式')}=${barMode}`;
}

/** 预设档名（诊断与设置页共用，避免两处文案不一致） */
export function presetName(n: number): string {
  if (n === 0) {
    return T('通透');
  }
  if (n === 2) {
    return T('厚重');
  }
  if (n === 3) {
    return T('省电');
  }
  if (n === 1) {
    return T('均衡');
  }
  return T('自定义');
}
