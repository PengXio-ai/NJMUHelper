/**
 * 南依助手入口（小艺智能体）—— **开源鸿蒙版空实现**。
 *
 * 华为版用 `@kit.AgentFrameworkKit` 的 `FunctionComponent` 把点击交给系统拉起小艺；
 * OpenHarmony SDK 没有 AgentFrameworkKit，也没有小艺。这里保留同名组件与同名参数，
 * 渲染零尺寸占位：视觉由首页那层 SVG 负责，点击会落到外层 Stack 的兜底提示上。
 *
 * ⚠ 本文件是 OH 专属：`tools/sync-oh.py` 的 KEEP_AS_IS 里登记着，
 *   同步华为版源码时不会被覆盖。
 */
@Component
export struct AgentEntry {
  @Prop entryMode: string = 'icon';
  @Prop entryTitle: string = '';

  build() {
    Row()
      .width(0)
      .height(0)
  }
}
