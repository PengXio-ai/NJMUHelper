/**
 * 半模态面板宽度工具。
 * 与课程表页面 ScheduleView 的 sheetWidth 逻辑保持一致：
 *  - 宽窗口（≥ 600vp）：限制为窗口宽度的 70%，且封顶 840vp；
 *  - 窄窗口（手机竖屏 / 窄分屏）：保持 100% 全宽。
 * 全屏设备上的 bindSheet 配合 preferType: SheetType.BOTTOM 会从底部上浮并自动居中。
 *
 * ⚠ 基准必须是**窗口宽**，不是屏幕宽。
 *   改前取 `display.getDefaultDisplaySync().width`（物理屏宽），
 *   在自由窗口 / 分屏下算出的是「屏幕的 70%」——PC 上 1920 屏开一个 520vp 的窄窗口，
 *   弹层会要 840vp，比窗口还宽，右侧被直接裁掉（按钮点不到、滚动条也看不到）。
 *   `uiWinW` 由 DeviceForm 统一广播，取不到时（尚未测量）才退回屏宽。
 */

import { display } from '@kit.ArkUI';

export class SheetUtil {
  static sheetWidth(): Dimension {
    try {
      const d = display.getDefaultDisplaySync();
      const screenVp: number = px2vp(d.width);
      const stored: number | undefined = AppStorage.get<number>('uiWinW');
      // 窗口宽不会大于屏宽；脏值（0 / 负数 / 被子窗口写成更大值）一律回退屏宽
      const winVp: number = stored !== undefined && stored > 0 && stored <= screenVp
        ? stored : screenVp;
      if (winVp < 600) {
        return '100%';
      }
      return `${Math.min(Math.round(winVp * 0.7), 840)}vp`;
    } catch (e) {
      return '100%';
    }
  }
}
