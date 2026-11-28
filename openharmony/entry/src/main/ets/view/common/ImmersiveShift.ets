/**
 * 顶栏沉浸位移包装层（2.10.13）。
 *
 * 用法：把页面原有的顶栏 `@Builder` 包一层即可，**页面内部一行都不用改**：
 * ```
 * ImmersiveShift({ shiftH: this.topBarHeight() }) {
 *   this.topBar()
 * }
 * ```
 *
 * 为什么需要这层包装：顶栏要跟着滚动一起滑走，必须订阅 `navProgress`（每帧变）。
 * ArkUI v1 的 `@StorageProp` 是**组件级**订阅，没有"部分重建"——
 * 页面根节点一旦订阅，每帧就要重跑整页 build()（首页 3400 行、课表 3270 行），
 * 滚动会直接卡到个位数帧率。所以订阅必须下沉到一个极小的壳组件，
 * 每帧只更新这个壳的 translate，页面其余部分一次都不重建。
 *
 * 关于 `@BuilderParam` 的 `this` 绑定（这是本方案的关键前提）：
 *   ArkUI v1 里 builder 的 `this` 解析的是**声明位置**的实例，不是调用位置的。
 *   这里内容是页面自己用 `this.xxx` 声明的 `@Builder`，传进来后 `this` 仍指向页面，
 *   所以顶栏里 `this.showSettingsSheet = true` 这类语句照常生效。
 *   （这也是为什么不能用"在外面新建 struct 再把 builder 传进去"以外的写法 ——
 *   如果是新建 struct 内部现写 UI，`this` 就是新 struct 的，页面状态一律访问不到。）
 *
 * 关于 `$$` 双向绑定：`bindSheet($$this.xxx)` 必须挂在页面自己的节点上，
 * 壳组件只是把它包起来，`$$` 仍由页面满足，编译期就能过。
 */
@Component
export struct ImmersiveShift {
  /** 沉浸进度（0~1）：与悬浮底栏共用同一个值，见 common/NavImmersive.ets */
  @StorageProp('navProgress') navP: number = 0;
  /**
   * 位移量（vp）= 顶栏整体高度，含状态栏 inset。
   *
   * 必须是**真实高度**，不能一律写 `px2vp(topInsetPx) + 60`：
   * 全工程该表达式有 76 处且并不统一（+60 / +68 / +86 / +104，legacy 主题再 +14）。
   * 差几个 vp 就会在屏幕顶端残留一条顶栏（legacy 下 Theme.barGradient 返回的是实色，
   * 残留特别刺眼）。传 0 时退化为「按实测高度」，见下方 onAreaChange。
   */
  @Prop shiftH: number = 0;
  /**
   * 外壳层级。为 0 时不设 zIndex（课表页那种"在布局流内"的顶栏就该留在原位）；
   * 页面顶栏原本靠 `.position() + .zIndex(2)` 浮在滚动内容之上时，必须在这里补回层级——
   * 否则壳会把顶栏降成一个普通兄弟节点，后声明的列表窗口直接把它盖住，表现为"顶栏消失"。
   */
  @Prop shiftZ: number = 0;
  /**
   * 绝对定位模式：壳自己 `.position({x:0,y:0})` 并**给一个真实高度**，脱离布局流。
   *
   * 为什么需要它（2026-11-01 第二次报障的根因）：
   * 新闻页的两块悬浮栏内部都用 `.position()` 定位，`position` **不参与父布局**，
   * 于是壳 Column 的实测高度是 **0**。0 尺寸节点上的 `translate` 在部分 ROM 上会被
   * 渲染层的「空节点跳过」优化吃掉 —— 位移写了但画面不动，表现就是
   * **「别的页面都能藏，就这页滑到底纹丝不动」**。
   * 传 `absTop: true` + `blockH` 后，壳是有明确尺寸的实体节点，transform 必定生效，
   * 内部子节点按正常布局流自上而下排（不再需要各自 `position`）。
   */
  @Prop absTop: boolean = false;
  /** absTop 模式的壳高（vp）= 这一整块的真实总高，同时就是位移量 */
  @Prop blockH: number = 0;
  /**
   * 顶栏是否跟随滚动隐藏（全局开关 `topBarHide`，外观设置里可切）。
   *
   * **2.10.15 起默认开启**（2.10.14 曾默认关闭"只躲底栏"，用户实际感受就是「顶栏藏不起来」）。
   * 关闭时下面那个位移表达式走三元短路 —— `this.navP` **一次都不会被读**，
   * 组件不会登记这个依赖，滚动时一次都不重建。这是"标题栏固定但也不卡"的关键：
   * 顶栏里是渐变 + 背景模糊，每帧平移会让模糊层对冻结的背景重新采样。
   */
  @StorageProp('topBarHide') topHide: boolean = true;
  @BuilderParam content: () => void;

  /** 实测高度兜底：shiftH 传 0 时用这个 */
  @State measuredH: number = 0;

  build() {
    if (this.absTop) {
      Column() {
        this.content()
      }
      .width('100%')
      .height(this.blockH)
      .alignItems(HorizontalAlign.Start)
      .position({ x: 0, y: 0 })
      .zIndex(this.shiftZ)
      // 用 `offset` 而不是 `translate`：offset 是**布局阶段的相对位移**，直接改节点的
      // 绘制原点，不走图形变换（transform）合成管线。而 `.position()` 定位的节点在
      // 部分 ROM 的渲染优化里会被归进"脱离布局流的浮层"，transform 那一层有概率被当成
      // 空节点跳过 —— 位移值写了、画面纹丝不动。这正是「别的页面都能藏，就这页不动」的
      // 第二类成因（第一类是壳高为 0，见上方 absTop 注释）。
      // offset 不参与父容器布局计算，只影响自身绘制与命中测试，每帧写不会引起重排。
      .offset({ y: this.topHide ? -this.navP * this.blockH : 0 })
    } else {
    Column() {
      this.content()
    }
    .width('100%')
    .zIndex(this.shiftZ)
    // 只做位移，不做淡出：官方 DynamicHide 的语义就是纯位移（hideRatio），
    // 顶栏是"被推出视野"而不是"融化掉"。少一个每帧属性 = 少一次重绘。
    // 另外这里**不能**挂 .animation()：跟手属性挂动画，插值会和手指抢方向盘。
    .onAreaChange((_o: Area, n: Area) => {
      const h: number = n.height as number;
      if (h > 0 && Math.abs(h - this.measuredH) > 0.5) {
        this.measuredH = h;
      }
    })
    .translate({ y: this.topHide ? -this.navP * (this.shiftH > 0 ? this.shiftH : this.measuredH) : 0 })
    }
  }
}