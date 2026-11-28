/**
 * 沉浸光感承载层（公共组件）
 * —— 逐行照抄参考项目 miha_hm（鸿米家）`components/MaterialCard.ets` 的 `MaterialCardLayer`。
 *
 * 为什么必须用 Toggle 承载（参考 README《沉浸光感（API 26）》+《沉浸光感Toggle承载方案》）：
 * 官方《组件适配沉浸光感》把组件分成两类——
 *   - 按钮与选择类（Button / Select / **Toggle** / Slider / ChipGroup / SegmentButton）
 *     **页面内全部区域**都可生效；
 *   - 其余组件（Column / Row 等布局容器）的通用属性 systemMaterial **只在 Navigation /
 *     NavDestination 标题栏，或 barPosition 为 BarPosition.End 的底部 TabBar 中生效**。
 * 卡片位于 NavDestination 内容区，所以把 systemMaterial 直接挂在 Column/Row 上必然无效。
 *
 * 各 ToggleType 的差异（官方原文）：Checkbox 未适配（设置后无效果）；Switch 的材质参数只是
 * 「开启标记」，只覆盖开关本体那片；**Button 覆盖整块矩形** → 卡片只能用 ToggleType.Button。
 *
 * 承载层五条必需属性（缺一不可）：
 *   ① 尺寸 `LayoutPolicy.matchParent`：卡片高度由内容撑开，父容器 Stack 无确定高度，
 *      写 `height('100%')` 会按「父级可用尺寸」解析并把卡片一起顶大；
 *   ② `borderRadius(layerRadius)`：ToggleType.Button 会画自己的按钮图形（自带一圈小圆角 + 描边），
 *      圆角不透传就会在卡片里出现「更小圆角的内嵌边框」；
 *   ③ `backgroundColor(Color.Transparent)`：沉浸光感的视觉层级位于 backgroundColor 之下，
 *      不透明底色会把材质盖住（叠出灰感甚至完全遮住）；
 *   ④ `enabled(false) / focusable(false) / accessibilityLevel('no') / hitTestBehavior(None)`：
 *      承载层只是画布，不能抢走卡片的点击、焦点与无障碍；
 *   ⑤ `systemMaterial` 必须放在其他样式属性（背景色 / 边框 / 阴影）之后 → 用 attributeModifier
 *      挂在属性链最末（见下方 Toggle 的写法）。
 *
 * 本组件**不**自带沾色层：沾色必须压在材质之上、内容之下，由 `MaterialCard.cardBody()` 统一排层
 * （材质不采样同一 Stack 里的兄弟节点，所以任何贴色/流光都必须独立成层）。
 */
import { applyMaterialCarrier, AREA_CARD, AREA_BAR, AREA_SHEET, currentTintColor } from '../../common/SystemMaterial';

@Component
export struct MaterialCardLayer {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 与 MaterialCard 的 cardRadius 保持一致，避免出现内嵌的小圆角边框 */
  /**
   * 承载层圆角：统一数值，或分角对象 `{ topLeft/topRight/bottomRight/bottomLeft }`。
   * 分角场景：日期条/时间条这类「与相邻元素拼接」的条形承载——连接边必须直角，
   * 否则承载层画的材质四角全圆，盖过容器自己的 borderRadius（课程表圆角问题根因）。
   */
  @Prop layerRadius: Length | BorderRadiuses = 20;
  /**
   * 是否让材质自带投影（`ImmersiveMaterial.applyShadow` 默认 true）。
   * 大卡片保留（投影是加分项）；成排的小卡片传 false——
   * 挨得近时投影会在卡间缝隙里叠成一条暗带，看着像「每张卡背后顶了一层影子」。
   */
  @Prop layerShadow: boolean = true;
  /**
   * **常驻材质**：为 true 时跳过「全局沉浸光感」应用内开关（`immersiveEffect`）的判定，
   * 只要 API≥26、应用级系统状态非 DISABLE 且材质构造成功就下发材质。
   *
   * 用途：顶栏按钮、登录页主按钮等要求「固定有效、不随全局开关关闭而消失」的元素
   * （语义见 `SystemMaterial.materialAvailable()`）。默认 false，行为与改动前完全一致。
   */
  @Prop layerForce: boolean = false;
  /**
   * **交互材质**：true 时下发的材质带 `interactive`（按压弹性形变，松手自动恢复）
   * 与 `lightEffect` 跟手流光通道（颜色经 layerLightColor 下发）。
   * 用于标题栏按钮/胶囊等小尺寸控件（类 HdsTab 的灵动反馈）；大卡片保持 false 省算力。
   * 若设备不支持 interactive，材质会整体消失——此时把对应按钮的该参数传 false 降级。
   */
  @Prop layerInteractive: boolean = false;
  /** 跟手流光颜色（仅 layerInteractive=true 时有意义；空串 = 系统默认白光） */
  @Prop layerLightColor: string = '';
  /**
   * 材质档位（0 通透 / 1 轻薄 / 2 标准 / 3 厚重 / 4 极厚）。
   * -1（默认）= 跟随外观设置里的全局档位；传具体值表示这块区域单独定档
   * （半模态面板固定用「厚重」，弹窗本来就是压在页面之上的第二层玻璃）。
   */
  @Prop layerStyle: number = -1;
  /**
   * 材质区域（2.10.12）：`layerStyle = -1` 时按区域取档位。
   *   0 卡片（缺省，绝大多数场景）· 1 底栏 · 2 弹层/半模态
   * 之所以要分区域：官方设计规范对悬浮位置的档位建议不同（顶部 ULTRA_THIN / 底部 THIN /
   * 弹出 THICK / 弹窗 ULTRA_THICK），只有一个全局档位时无法同时满足。
   */
  @Prop layerArea: number = AREA_CARD;
  /**
   * 是否允许这块材质带主题色薄染。**最终是否真的赋色由全局「材质赋色」档位决定**
   * （`matTint`：0 关 / 1 淡 0.08 / 2 中 0.14）。这里只是给个别区域留"不参与赋色"的口子，
   * 比如弹层要绝对压住背景时可以不染。
   */
  @Prop layerTint: boolean = true;

  // ── 外观设置的三个材质偏好：声明即订阅，用户改完已画出的卡片立刻重下发材质 ──
  /** 修饰器缓存（键没变就复用，避免每帧重新下发材质） */
  private modCache: AttributeModifier<ToggleAttribute> | null = null;
  private modCacheKey: string = '';

  @StorageProp('matStyle') matStyle: number = 1;
  @StorageProp('matStyleCard') matStyleCard: number = 1;
  @StorageProp('matStyleBar') matStyleBar: number = 1;
  @StorageProp('matStyleSheet') matStyleSheet: number = 1;
  /**
   * 赋色档位（0 关 / 1 淡 / 2 中）。
   * **默认必须与 DataStore 的缺省一致（0 = 不赋色）**：AppearanceStore.init() 写入之前
   * 的首帧会先按这里的初值渲染，写成 1 会让卡片在第一帧带上主题色再褪回去（闪一下）。
   */
  @StorageProp('matTint') matTint: number = 0;
  @StorageProp('themeColor') themeColor: string = '#0A59F7';
  @StorageProp('matShadow') matShadow: boolean = true;
  @StorageProp('matInteractive') matInteractive: boolean = true;

  /**
   * 承载层的材质属性修饰器。
   *
   * 这三个订阅值必须在这个方法里读（方法在 build 期间执行 → 登记依赖）；
   * 如果放到 applyNormalAttribute 的闭包里读，依赖登记不上，改档位后卡片不会刷新。
   */
  private carrierModifier(): AttributeModifier<ToggleAttribute> {
    // 区域档位：layerStyle >= 0 时用显式值，否则按区域取（读订阅值才会登记依赖）
    let areaStyle: number = this.matStyleCard;
    if (this.layerArea === AREA_BAR) {
      areaStyle = this.matStyleBar;
    } else if (this.layerArea === AREA_SHEET) {
      areaStyle = this.matStyleSheet;
    }
    const st: number = this.layerStyle >= 0 ? this.layerStyle : areaStyle;
    const shadow: boolean = this.layerShadow && this.matShadow;
    const inter: boolean = this.layerInteractive && this.matInteractive;
    const tint: string = this.layerTint ? this.themeColor : '';
    /**
     * 缓存这个修饰器：**它一变，ArkUI 就会重新执行 applyNormalAttribute**，也就是重新下发一次
     * `systemMaterial`。卡片在按压时会逐帧改 @State（跟手光斑），如果每帧都新建修饰器，
     * 材质就每帧重挂一遍 —— 真机上表现为「按住卡片拖动有点糊/发热」。
     * 参数没变就复用同一个实例，只在真的换档 / 换色 / 换赋色时才重建。
     */
    const key: string = `${st}|${shadow ? 1 : 0}|${inter ? 1 : 0}|${this.layerLightColor}|` +
      `${this.layerForce ? 1 : 0}|${tint}|${this.matTint}`;
    if (this.modCache !== null && this.modCacheKey === key) {
      return this.modCache;
    }
    const mod: AttributeModifier<ToggleAttribute> = {
      applyNormalAttribute: (instance: ToggleAttribute): void => {
        applyMaterialCarrier(instance, false, inter, shadow, this.layerLightColor, this.layerForce, st,
          this.layerArea, tint);
      }
    };
    this.modCacheKey = key;
    this.modCache = mod;
    return mod;
  }

  build() {
    Toggle({ type: ToggleType.Button, isOn: false })
      .width(LayoutPolicy.matchParent)
      .height(LayoutPolicy.matchParent)
      .borderRadius(this.layerRadius)
      // 必须显式透明：不透明背景色会盖在材质层之上
      .backgroundColor(Color.Transparent)
      .enabled(false)
      .focusable(false)
      .accessibilityLevel('no')
      .hitTestBehavior(HitTestMode.None)
      // systemMaterial 放在所有样式属性之后；材质不可用时由外壳自己降级（毛玻璃/纯色），
      // 所以这里 fallbackBlur 传 false，避免与外壳的 backgroundBlurStyle 叠加。
      .attributeModifier(this.carrierModifier())
  }
}
