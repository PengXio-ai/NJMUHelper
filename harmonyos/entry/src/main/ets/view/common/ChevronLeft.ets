/**
 * 左箭头图标（chevron_left.svg，用户提供资源）——与 ChevronRight 成对。
 *
 * 黑白自适应：**不跟随主题色/灰字体系**——深色模式白色、浅色模式黑色。
 * SVG 原始画布 24×48、箭头垂直居中 → 用 ImageFit.Cover 裁掉上下透明区，
 * 得到正方形视觉（iconSize × iconSize）。
 */
@Component
export struct ChevronLeft {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 视觉边长（正方形） */
  @Prop iconSize: number = 12;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;

  build() {
    Image($r('app.media.chevron_left'))
      .width(this.iconSize)
      .height(this.iconSize)
      .objectFit(ImageFit.Cover)
      .fillColor(this.isDarkMode ? Color.White : Color.Black)
      .draggable(false)
      // 纯装饰：不进无障碍树、不吃手势（点击由外层可点行处理）
      .accessibilityLevel('no')
      .hitTestBehavior(HitTestMode.None)
  }
}
