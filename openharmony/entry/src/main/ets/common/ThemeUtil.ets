/**
 * 主题工具：顶栏主题色（中国红 / 天空蓝 / 南医蓝 / 自定义 #RRGGBB）
 * AppStorage key: themeColor（'green' | 'red' | 'blue' | 'orange' | 'purple' | '#RRGGBB'，默认 'green'）
 * 顶栏样式 barStyle：
 *  - 'new'    主题色透明渐变（默认）
 *  - 'legacy' 1.3.1 旧版实色 + 磨砂
 *  - 'clear'  透明无色：顶栏不画任何底色，内容与壁纸直接透到屏幕最上沿
 */

import { DataStore } from './DataStore';
import { AppearanceStore } from './AppearanceStore';
import { T } from './I18n';

export class Theme {
  static readonly KEY_DS: string = 'theme_color';

  /** 全透明（顶栏 'clear' 档与点光源关闭时复用，避免各处手写 rgba 串） */
  static readonly CLEAR: string = '#00000000';

  /** 是否合法 hex 主题（#RRGGBB） */
  static isHex(t: string): boolean {
    return /^#[0-9a-fA-F]{6}$/.test(t);
  }

  /** 当前主题标识 */
  static current(): string {
    const t: string = AppStorage.get<string>('themeColor') ?? 'green';
    return t;
  }

  /** 当前主题的顶栏背景色 */
  static color(): string {
    return Theme.colorOf(Theme.current());
  }

  /**
   * 指定主题色（内置五色 + 自定义 hex）。**深色模式自动取深色档**。
   *
   * ── 为什么必须分两档 ──
   * 这五个色是为「白底」选的低明度色相。深色模式下它们当底色时：
   *   green #0A66C2 → 对 bg_page(#0D1218) 3.31:1、对 bg_card(#171E26) 2.95:1（图形门槛 3.0）
   *   red   #C3272B → 3.26 / 2.92
   * 而 `dark/element/color.json` 的 `brand_on` 是 **#0A121B（近黑）**，本意是压在
   * 「浅色档品牌色」上的字色 —— 于是深色模式下「brand_on 字 + colorOf 实底」这对组合
   * 反差只剩 3.3:1，全仓 52 处按钮/胶囊/选中态几乎读不出字（KxjsPage 曾为此单独写
   * `isDarkMode ? Color.White : brand_on` 打补丁）。资源侧本来就是 #6BA6F0，
   * 分档后这些地方自动与 `$r('app.color.brand')` 一致。
   *
   * ⚠ 深色档已按门槛校过（文字 4.5 / 图形 3.0 / 两两 ΔE ≥15），改色请重跑
   *   `tools/oneoff/palette_check.py`。
   * ⚠ **纸面场景（导出图 / 分享图 / 白底预览）必须用 `colorOnPaper()`**：
   *   那些图恒为浅底，深色档压白纸只有 1.9:1。
   */
  static colorOf(theme: string): string {
    // 自定义 hex：无法自动推色相，浅深同值（靠 readableOn() 兜可读性）
    if (Theme.isHex(theme)) {
      return theme;
    }
    if (AppStorage.get<boolean>('isDarkMode') === true && Theme.isBuiltin(theme)) {
      return Theme.DARK_THEME[theme];
    }
    return Theme.colorOnPaper(theme);
  }

  /**
   * 恒返回**浅色档**主题色：导出图 / 分享图 / 白底预览等「纸面」场景专用。
   * 深色模式下也绝不能返回深色档（浅蓝压白纸 1.9:1）。
   */
  static colorOnPaper(theme: string): string {
    if (Theme.isHex(theme)) {
      return theme;
    }
    if (theme === 'red') {
      return '#C3272B'; // 中国红
    }
    if (theme === 'blue') {
      return '#3B82F6'; // 天空蓝
    }
    if (theme === 'orange') {
      return '#E0603A'; // 落日橙（暖色，2026-09-19 新增）
    }
    if (theme === 'purple') {
      return '#7C5CE0'; // 紫罗兰（冷紫，2026-09-19 新增）
    }
    return '#0A66C2'; // 南医蓝
  }

  /**
   * 内置五色的**深色档**。
   * green 取自 `dark/element/color.json` 的 brand（#6BA6F0）—— 必须同源，否则
   * 「Theme 画的填充」和「$r 画的填充」在同屏是两个蓝。
   * blue 不能再取同比例提亮（#7FB4F7 与 green ΔE 仅 6.8，用户分不清两档），
   * 故偏移到青色相。
   */
  private static readonly DARK_THEME: Record<string, string> = {
    'green': '#6BA6F0',  // = dark brand；对 bg_card 6.67 / 对 bg_page 7.47
    'red': '#F0898B',    // 中国红浅档；6.92 / 7.75
    'blue': '#4FC8E0',   // 天空蓝→青；6.43 / 7.19（与 green ΔE 36.0）
    'orange': '#F0A177', // 落日橙浅档；8.05 / 9.02
    'purple': '#AB92EE'  // 紫罗兰浅档；6.46 / 7.23
  };

  /** 内置主题键列表（用于校验/遍历） */
  static builtinKeys(): string[] {
    return ['green', 'red', 'blue', 'orange', 'purple'];
  }

  /** 是否为内置主题键 */
  static isBuiltin(t: string): boolean {
    return Theme.builtinKeys().indexOf(t) >= 0;
  }

  /** #RRGGBB → rgba(r,g,b,a)，供主题色渐隐渐变用（非法值回落南医蓝） */
  /**
   * 颜色字符串缓存（2.5.5 性能）：rgba 一次要跑正则校验 + 3 次 substring/parseInt + 模板拼接，
   * 而它在单帧内被调用上百次（GlassMaterial.borderColor 一处就 186 个调用点）。
   * 入参只有 color+alpha 两维、取值域极小，缓存命中率接近 100%。
   */
  private static rgbaMemo: Map<string, string> = new Map<string, string>();

  /** #RRGGBB → rgba(r,g,b,alpha)；非法色回落主题蓝 */
  static rgba(color: string, alpha: number): string {
    const key: string = `${color}|${alpha}`;
    const hit: string | undefined = Theme.rgbaMemo.get(key);
    if (hit !== undefined) {
      return hit;
    }
    let hex = color;
    if (!/^#([0-9a-fA-F]{6})$/.test(hex)) {
      hex = '#0A66C2';
    }
    const r = parseInt(hex.substring(1, 3), 16);
    const g = parseInt(hex.substring(3, 5), 16);
    const b = parseInt(hex.substring(5, 7), 16);
    const out: string = `rgba(${r},${g},${b},${alpha})`;
    if (Theme.rgbaMemo.size > 256) {
      Theme.rgbaMemo.clear();
    }
    Theme.rgbaMemo.set(key, out);
    return out;
  }

  /**
   * 顶栏背景色段（按顶栏样式分档）：
   *  - 'new'（渐变色）：主题色 → 底部渐隐透明的竖直渐变（悬浮透明观感）
   *  - 'legacy'（毛玻璃）：**均匀半透明主题色**（两档同色，不做渐变），
   *    配合各页 `backgroundBlurStyle(Thin)` 磨砂形成玻璃观感（磨砂与全局光感开关解耦）
   *  - 'clear'（透明无色）：两端全透明。**注意不是返回空数组**——空色标在部分 API
   *    上会被当作"未设置"，退回组件默认底色（白）；显式给两个 `#00000000` 才是真透明。
   *
   * 「new」档的色标不再是两档 `1 → 0` 线性：
   *  线性 alpha 在**底部 1/4 段斜率最大**（每 vp 掉的透明度最多），肉眼能看出
   *  「中间一层还薄薄的、下沿突然断掉」——这就是顶栏下方那条隐约的亮带/硬边。
   *  改成近似 ease-out 的五档：0 / 0.30 保住品牌色识别，0.62 处已经落到 0.55，
   *  0.86 处只剩 0.16，最后 14% 缓慢收到 0。观感是「颜色从顶上流下来，到栏底刚好化开」。
   */
  static barGradient(key: string, style: string): [ResourceColor, number][] {
    const base: string = Theme.colorOf(key);
    if (style === 'clear') {
      return [[Theme.CLEAR, 0], [Theme.CLEAR, 1]];
    }
    if (style === 'legacy') {
      const c: string = Theme.rgba(base, 0.62);
      return [[c, 0], [c, 1]];
    }
    return [
      [base, 0],
      [Theme.rgba(base, 0.90), 0.30],
      [Theme.rgba(base, 0.55), 0.62],
      [Theme.rgba(base, 0.16), 0.86],
      [Theme.rgba(base, 0), 1]
    ];
  }

  /**
   * 顶栏「点光源」色标（配合各页顶栏 `radialGradient` 使用）。
   *
   * 为什么需要它：顶栏只有一层竖直渐变时，颜色是**一维**的——从左到右完全一样，
   * 观感像一块色纸贴在屏幕顶部。真实玻璃/亚克力在环境光下会有一个高光中心，
   * 叠一层以顶部中点为圆心的极淡径向白晕，整条栏立刻有「受光的曲面」感。
   *
   * 强度刻意压得很低（白 0.18 → 0.05 → 0）：这是锦上添花的一层，
   * 一旦能明确看出「有个白圈」就过头了。深色模式下白晕再降一档，避免发灰。
   *
   * `style === 'clear'` 时整层收成全透明：点光源的作用是**照亮一块底色**，
   * 顶栏既然已经没有底色，再压一层白晕只会让"无色"看起来脏了一点。
   */
  static barLightColors(key: string, isDark: boolean, style: string): [ResourceColor, number][] {
    if (style === 'clear') {
      return [[Theme.CLEAR, 0], [Theme.CLEAR, 1]];
    }
    const tint: string = '#FFFFFF';
    const hi: number = isDark ? 0.10 : 0.18;
    const mid: number = isDark ? 0.03 : 0.05;
    return [
      [Theme.rgba(tint, hi), 0],
      [Theme.rgba(tint, mid), 0.55],
      [Theme.rgba(tint, 0), 1]
    ];
  }

  /** 点光源圆心：横向居中、纵向压在屏幕最上沿（光源从屏幕外打进来） */
  static readonly BAR_LIGHT_CENTER: [string, string] = ['50%', '-30%'];

  /**
   * 指定背景色上「可读性最优」的文字色（深 / 浅二选一）。
   * 依据 WCAG 相对亮度计算：亮度 > 0.179 时用深色文字，否则用浅色文字，
   * 保证主题色（含用户自定义 hex）改变时按钮文字始终清晰可读。
   */
  static onColor(bg: string): string {
    let hex: string = bg;
    if (!/^#([0-9a-fA-F]{6})$/.test(hex)) {
      hex = '#0A66C2';
    }
    const r: number = parseInt(hex.substring(1, 3), 16);
    const g: number = parseInt(hex.substring(3, 5), 16);
    const b: number = parseInt(hex.substring(5, 7), 16);
    const toLin = (c: number): number => {
      const s: number = c / 255;
      return s <= 0.03928 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4);
    };
    const lum: number = 0.2126 * toLin(r) + 0.7152 * toLin(g) + 0.0722 * toLin(b);
    // 0.179 为"白字/黑字"对比度相等点，超过该亮度用深色文字更清晰
    return lum > 0.179 ? '#101413' : '#FFFFFF';
  }

  /** 品牌色实底上的文字色。
   *  ⚠ 不能写死 `onColor('#0A66C2')`：深色档品牌色是 #6BA6F0（亮色），
   *    压白字只有 2.5:1。必须跟着**当前实际填充色**算，与 brand_on 同口径。 */
  static onBrand(): string {
    return Theme.onColor(Theme.colorOf(Theme.current()));
  }

  /**
   * 把任意色调整到在 `bg` 上**可读**（对比度 ≥ target），用于「主题色当文字色」。
   *
   * 为什么需要：主题色可以是用户在设置里填的任意 `#RRGGBB`。`#0A66C2` 当文字是 6.79，
   * 但用户填 `#FFEE00` 时对白卡只有 **1.20** —— 文字基本等于消失，而代码里没有任何守卫。
   * `onColor()` 只能二选一（深字/浅字），解决不了"整段文字就是主题色"这种用法。
   *
   * 算法：只动明度、不动色相 —— 浅底上按 3% 步长向黑混，深底上向白混，
   * 命中 target 即返回。这样品牌色仍然"看起来是那个颜色"，只是沉下去一档。
   * 入参只有 color/bg/target 三维、取值域极小，加 memo 与 rgba 同款。
   */
  private static readableMemo: Map<string, string> = new Map<string, string>();

  static readableOn(color: string, bg: string, target: number = 4.5): string {
    const key: string = `${color}|${bg}|${target}`;
    const hit: string | undefined = Theme.readableMemo.get(key);
    if (hit !== undefined) {
      return hit;
    }
    let hex: string = color;
    if (!/^#([0-9a-fA-F]{6})$/.test(hex)) {
      hex = '#0A66C2';
    }
    let bgHex: string = bg;
    if (!/^#([0-9a-fA-F]{6})$/.test(bgHex)) {
      bgHex = '#FFFFFF';
    }
    // 底色亮 → 往黑压；底色暗 → 往白提
    const towardWhite: boolean = Theme.lum(bgHex) < 0.5;
    let out: string = hex;
    if (Theme.contrast(hex, bgHex) < target) {
      for (let i: number = 1; i <= 32; i++) {
        const t: number = i * 0.03;
        out = Theme.mix(hex, towardWhite ? '#FFFFFF' : '#101413', t);
        if (Theme.contrast(out, bgHex) >= target) {
          break;
        }
      }
    }
    if (Theme.readableMemo.size > 256) {
      Theme.readableMemo.clear();
    }
    Theme.readableMemo.set(key, out);
    return out;
  }

  /** 相对亮度（WCAG） */
  private static lum(hex: string): number {
    const toLin = (c: number): number => {
      const s: number = c / 255;
      return s <= 0.03928 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4);
    };
    return 0.2126 * toLin(parseInt(hex.substring(1, 3), 16))
      + 0.7152 * toLin(parseInt(hex.substring(3, 5), 16))
      + 0.0722 * toLin(parseInt(hex.substring(5, 7), 16));
  }

  /** 对比度（WCAG） */
  private static contrast(a: string, b: string): number {
    const la: number = Theme.lum(a);
    const lb: number = Theme.lum(b);
    const hi: number = Math.max(la, lb);
    const lo: number = Math.min(la, lb);
    return (hi + 0.05) / (lo + 0.05);
  }

  /** 按比例把 a 向 b 混合（t=0 得 a，t=1 得 b） */
  private static mix(a: string, b: string, t: number): string {
    const ch = (h: string, i: number): number => parseInt(h.substring(i, i + 2), 16);
    const blend = (i: number): string => {
      const v: number = Math.round(ch(a, i) + (ch(b, i) - ch(a, i)) * t);
      const s: string = v.toString(16);
      return s.length < 2 ? `0${s}` : s;
    };
    return `#${blend(1)}${blend(3)}${blend(5)}`;
  }

  /** 主题显示名（自定义 hex 原样大写返回） */
  static label(): string {
    const t: string = Theme.current();
    if (Theme.isHex(t)) {
      return t.toUpperCase();
    }
    if (t === 'red') {
      return T('中国红');
    }
    if (t === 'blue') {
      return T('天空蓝');
    }
    if (t === 'orange') {
      return T('落日橙');
    }
    if (t === 'purple') {
      return T('紫罗兰');
    }
    return T('南医蓝');
  }

  /** 切换主题并写入 AppStorage + 持久化 */
  static apply(theme: string): void {
    AppStorage.setOrCreate('themeColor', theme);
    DataStore.put(Theme.KEY_DS, theme);
    // 主题色变化 → 卡片沾色/页面背景派生色重算并广播（订阅端即时刷新）
    AppearanceStore.broadcastDerived();
  }

  /** 启动时从持久化恢复主题（内置枚举或合法 hex，否则回退绿） */
  static restore(): void {
    const t: string = DataStore.get(Theme.KEY_DS);
    if (Theme.isBuiltin(t) || Theme.isHex(t)) {
      AppStorage.setOrCreate('themeColor', t);
    } else {
      AppStorage.setOrCreate('themeColor', 'green');
    }
    AppearanceStore.broadcastDerived();
  }
}
