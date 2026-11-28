/**
 * Interact — 多端交互反馈的统一出口（焦点框 / 悬停底色 / 点击区放大）
 *
 * 三类设备的反馈方式完全不同，写错比不写更糟：
 *   · 智慧屏（遥控器）：没有任何指针，「悬停」不存在，唯一能表达"我现在选中的是这一项"
 *     的手段就是**焦点框**。焦点框必须比 PC 上更粗（3m 外看电视，2vp 的线是看不见的）。
 *   · 电脑（鼠标）：需要 hover 反馈，但要避免"点过之后 hover 残留"——触摸设备上 onHover
 *     的离开事件不一定会触发，所以 `hoverEnabled()` 为 false 时直接返回透明，不做状态写入。
 *   · 手机 / 平板：两者都不需要，保持原样（加了反而会改变既有观感）。
 *
 * 用法：
 *   .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
 *   .backgroundColor(Interact.hover(themeColor, isDark, this.hovered))
 */
import { ColorMetrics, LengthMetrics } from '@kit.ArkUI';
import { DeviceForm } from '../../common/DeviceForm';
import { Theme } from '../../common/ThemeUtil';

export class Interact {
  /** 统一焦点框样式：智慧屏 3vp，其余 2vp；描边用主题色，负 margin 让框画在组件内侧不挤邻项 */
  static ring(color: string): FocusBoxStyle {
    return {
      margin: LengthMetrics.vp(-6),
      strokeWidth: LengthMetrics.vp(DeviceForm.isTv() ? 3 : 2),
      strokeColor: ColorMetrics.resourceColor(color)
    };
  }

  /** 悬停底色：非电脑形态或未悬停时返回透明（不写状态 = 不触发重绘） */
  static hover(themeColor: string, isDark: boolean, hovered: boolean): ResourceColor {
    if (!hovered || !DeviceForm.hoverEnabled()) {
      return Color.Transparent;
    }
    return Theme.rgba(Theme.colorOf(themeColor), isDark ? 0.10 : 0.05);
  }

  /** 悬停是否应被记录（触摸设备不记录，避免 hover 状态"粘住"） */
  static trackHover(): boolean {
    return DeviceForm.hoverEnabled();
  }

  /**
   * 智慧屏字号放大：远距离观看，正文类文字按 1.15 倍走；其余设备原样返回。
   * 只放大「读」的字（标题 / 正文），不放大「量」的尺寸（格子、图表），否则排版会崩。
   */
  static tvText(size: number): number {
    return DeviceForm.isTv() ? Math.round(size * 1.15 * 10) / 10 : size;
  }
}
