/**
 * Anim — 统一动效参数（2.5.5）
 *
 * 为什么需要它：
 *  改动前全项目 30+ 处 animateTo / .animation 各自手写 duration 与 curve，
 *  同类动作出现 220 / 240 / 250 / 260 / 280 / 300 / 320 七种时长、四种曲线。
 *  同一个 App 里「翻一页」的节奏每次都不一样，观感上就是"不够整"。
 *
 * 分档原则（与前缀一致的语义）：
 *   FAST  — 微交互：展开/收起、开关、小区域位移、提示条进出
 *   BASE  — 标准：面板内翻页、板块切换、弹层内容替换
 *   SLIDE — 位移：底栏指示器、滑块、拖拽落位 —— 用弹簧，起步快、落位带极轻回弹
 *   FADE  — 纯透明度：顶栏/底栏显隐、遮罩
 *   PAGE  — 大转场：整页进入、卡片整体位移
 *   NONE  — 关动画：需要"瞬时改写属性再补间"的场景（先瞬移再滑回）
 *
 * 用法：
 *   this.getUIContext().animateTo(Anim.BASE, () => { this.xxx = yyy; });
 *   .animation(Anim.SLIDE)              // 链式属性动画
 *
 * 注意：只用常量引用，不要就地改这些对象（它们是共享的只读值）。
 */
import { curves } from '@kit.ArkUI';

export class Anim {
  /** 微交互（180ms）：开关、折叠展开、小元素进出 */
  static readonly FAST: AnimateParam = { duration: 180, curve: Curve.FastOutSlowIn };

  /** 标准（260ms）：面板内翻页、板块切换、内容替换 */
  static readonly BASE: AnimateParam = { duration: 260, curve: Curve.FastOutSlowIn };

  /**
   * 位移（弹簧）：底栏指示器、滑块等"跟着手指落位"的元素。
   * springMotion(response, dampingFraction) —— response 0.4s 的响应感最接近系统 Tab 指示器，
   * dampingFraction 0.86 表示轻微欠阻尼：落位时有一次几乎察觉不到的回弹，而不是硬停。
   */
  static readonly SLIDE: AnimateParam = { duration: 320, curve: curves.springMotion(0.4, 0.86) };

  /** 淡入淡出（240ms）：显隐、遮罩 —— 位移用 EaseInOut，透明度变化不需要弹 */
  static readonly FADE: AnimateParam = { duration: 240, curve: Curve.EaseInOut };

  /** 大转场（320ms）：整页进入、大卡片位移 */
  static readonly PAGE: AnimateParam = { duration: 320, curve: Curve.FastOutSlowIn };

  /** 瞬时：用于"先无动画落位、再补间回位"三段式的第一段 */
  static readonly NONE: AnimateParam = { duration: 0 };

  /** 弹簧曲线本体：个别场景要单独取 curve 用（如 .animation({ curve: Anim.spring() })） */
  static spring(): ICurve {
    return curves.springMotion(0.4, 0.86);
  }
}
