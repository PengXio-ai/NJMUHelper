/**
 * 右箭头图标（chevron_right.svg，用户提供资源）。
 *
 * 颜色策略：**默认不跟随主题色 / 灰字体系**，而是半透明的黑/白 ——
 * 真黑真白在玻璃卡片上太重，会把"可点"的提示做成比正文还抢眼的一块实体。
 * 需要别的颜色（例如强调色的"更多"）时传 `tint`。
 *
 * SVG 原始画布 24×48、箭头垂直居中 → 用 ImageFit.Cover 裁掉上下透明区，
 * 得到正方形视觉（iconSize × iconSize）。
 */
@Component
export struct ChevronRight {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 视觉边长（正方形） */
  @Prop iconSize: number = 16;
  /** 自定义颜色（'#RRGGBB' / 'rgba(...)' 等）；空串＝按深浅色自动取半透明黑/白 */
  @Prop tint: string = '';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;

  private autoColor(): ResourceColor {
    if (this.tint.length > 0) {
      return this.tint;
    }
    return this.isDarkMode ? 'rgba(255,255,255,0.70)' : 'rgba(0,0,0,0.45)';
  }

  build() {
    Image($r('app.media.chevron_right'))
      .width(this.iconSize)
      .height(this.iconSize)
      .objectFit(ImageFit.Cover)
      .fillColor(this.autoColor())
      .draggable(false)
      // 纯装饰：不进无障碍树（否则读屏会在每行末尾念一次「图像」），
      // 也不吃手势（点击交给外层可点行，别在箭头这一小块上断掉）
      .accessibilityLevel('no')
      .hitTestBehavior(HitTestMode.None)
  }
}
