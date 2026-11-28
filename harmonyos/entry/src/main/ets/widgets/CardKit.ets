/**
 * 卡片取色与断点（CardKit）—— 卡片侧纯常量/纯函数，不含 @Component
 *
 * ⚠ 改色请同步三处：
 *   entry/src/main/resources/base/element/color.json
 *   entry/src/main/resources/dark/element/color.json
 *   本文件 LIGHT / DARK / FG_* / BG_* 常量表
 * 卡片渲染进程不能安全依赖应用内的深色开关（$r 只跟随系统深浅，不认应用内开关），
 * 所以这里内置浅/深两套色值，由 EntryFormAbility 通过 payload.isDark 决定用哪套。
 *
 * 也注意：ArkTS 卡片不支持跨文件引用自定义 @Component，卡片 UI 结构只能各页面自包含，
 * 本文件只提供函数与常量。
 *
 * ── 可读性口径（全部按 WCAG 算过，容器 = 卡片底色 #FFFFFF / #171E26）──
 *  · 文字一律 ≥ 4.5:1。**卡片里没有"第三级灰"**：8~9vp 的小字也必须过 4.5，
 *    所以 textTertiary 取到刚好 4.75，再浅就是「看得见但读不清」的灰雾。
 *  · 图形（进度条、课程色条、描边）≥ 3:1。
 *  · 旧的 warn #E58A2E 在白底只有 2.62 —— 考试倒计时那行 22~26vp 大字看着发虚，
 *    改用 app 的 accent_orange #AD5A0B（4.95），与页内「强调橙」同一支色。
 */

/** 浅色一套（对齐 base/element/color.json） */
const LIGHT: string[] = [
  '#FFFFFF', // 0 card
  '#101820', // 1 textPrimary   17.89
  '#55677C', // 2 textSecondary  5.81
  '#64748B', // 3 textTertiary   4.76（卡片文字下限，不要再调浅）
             //   ⚠ 故意与 resources 的 text_tertiary(#7A8A9E) 不同源：那份对白卡只有 3.53，
             //     而卡片三级字最小到 8vp，必须自己压深一档保住 4.5。
  '#0A66C2', // 4 brand          5.69
  '#FFFFFF', // 5 brandOn        5.69 on brand
  '#EAF1FA', // 6 chip（热区底/进度槽）
  '#DFE8F4', // 7 divider
  '#B25E0D', // 8 warn           4.67
  '#F4F8FD'  // 9 page
];

/** 深色一套（对齐 dark/element/color.json） */
const DARK: string[] = [
  '#171E26', // 0 card
  '#E8EEF6', // 1 textPrimary   14.39
  '#B3C0CF', // 2 textSecondary  9.09
  '#9FAEBE', // 3 textTertiary   7.42
  '#6BA6F0', // 4 brand          6.67
  '#0A121B', // 5 brandOn        7.48 on brand
  '#212A34', // 6 chip
  '#2A3440', // 7 divider
  '#F2A862', // 8 warn           8.9
  '#0D1218'  // 9 page
];

/** 课程前景色（文字 / 色条）：在 course_bg_* 上 ≥4.5，在卡片底上 ≥5.3 */
const FG_LIGHT: string[] = ['#2C5FA8', '#1C7A52', '#9C5310', '#653BAF', '#A93A4E', '#177178', '#846311', '#49546A'];
const FG_DARK: string[] = ['#84B3F5', '#5FCF9A', '#F0A65C', '#B694F5', '#F08698', '#5FD0D6', '#E3C264', '#A8B3C2'];
/** 课程背景色（4*4 周视图的课程块） */
const BG_LIGHT: string[] = ['#E4EEFD', '#E3F5EC', '#FCEEE1', '#EFE8FB', '#FCE8EC', '#E1F3F5', '#FAF1D8', '#E9ECF3'];
const BG_DARK: string[] = ['#152439', '#122A20', '#30220F', '#231A36', '#32161C', '#0F2A2C', '#2B2510', '#1E2229'];

/**
 * #RRGGBB 逐通道从 a 混向 b（t=0 得 a、t=1 得 b）。
 * 卡片进程拿不到 AppStorage / Theme / DataStore，色值只能由本文件的常量派生，
 * 所以这里必须自带一个纯函数（不能复用 ExportStyle.mixHex —— 那会把 DataStore 拉进卡片进程）。
 */
function mixHex(a: string, b: string, t: number): string {
  const parts: string[] = [];
  for (let i = 1; i < 7; i += 2) {
    const ca: number = parseInt(a.substring(i, i + 2), 16);
    const cb: number = parseInt(b.substring(i, i + 2), 16);
    const v: number = Math.round(ca + (cb - ca) * t);
    const h: string = v.toString(16).toUpperCase();
    parts.push(h.length === 1 ? `0${h}` : h);
  }
  return `#${parts[0]}${parts[1]}${parts[2]}`;
}

/**
 * 子热区（刷新 / 翻页 / 页码点）点击后，多久内忽略根节点的 onClick。
 *
 * 卡片里给子节点挂 onClick 之后，系统仍可能把同一次点击再补一个 click 给根节点，
 * 表现就是「点刷新反而被拽进应用」。原先每个页面各写一个 260（6 处魔法数，
 * 且 ClassPreview 写成 300），这里统一成一个值：320ms 覆盖手指抬起抖动 + 系统补发延迟，
 * 又不至于让「点了刷新后 0.3 秒内主动进应用」被误吞。
 */
export const TAP_GUARD_MS: number = 320;

/** 热区最小高度（vp）：8vp 字 + 上下 2~3vp 内边距只有 15~17vp，手指按不准 */
export const HIT_H: number = 22;

/** 热区最小宽度（vp）：‹ › 这类单字符热区太窄，补到 20 才点得稳 */
export const HIT_W: number = 20;

/**
 * #RRGGBB / #AARRGGBB → 把 alpha 换成 a（0~1），其余通道不动。
 *
 * 透明卡片拿到的只有一个反色**主文字色**，次级/三级字必须由它派生，
 * 否则壁纸是暖白时主字偏暖、次级字偏冷灰，同一张卡上出现两种色温。
 * 层级靠 alpha 而不是靠换色：任意壁纸上「主 100% > 次级 76% > 三级 60%」的关系都成立。
 */
export function withAlpha(hex: string, a: number): string {
  let body: string = hex;
  if (body.length === 9) {
    body = body.substring(3);
  }
  if (body.length !== 7) {
    return hex;
  }
  const v: number = Math.round(Math.max(0, Math.min(1, a)) * 255);
  const h: string = v.toString(16).toUpperCase();
  return `#${h.length === 1 ? `0${h}` : h}${body.substring(1)}`;
}

/**
 * #RRGGBB / #AARRGGBB 的相对亮度（0~1，sRGB 简化式）。
 * 只用它回答一个问题：壁纸是深的还是浅的 —— 深了就用浅字，浅了就用深字。
 */
export function luminanceOf(hex: string): number {
  const body: string = hex.length === 9 ? hex.substring(3) : hex;
  if (body.length !== 7) {
    return -1;
  }
  const r: number = parseInt(body.substring(1, 3), 16) / 255;
  const g: number = parseInt(body.substring(3, 5), 16) / 255;
  const b: number = parseInt(body.substring(5, 7), 16) / 255;
  if (isNaN(r) || isNaN(g) || isNaN(b)) {
    return -1;
  }
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

/**
 * 规范化颜色串：`#RGB` / `#RRGGBB` / `#AARRGGBB` → 大写 `#RRGGBB` / `#AARRGGBB`。
 *
 * 非法一律返回空串，调用方据此退回默认配色。
 * 为什么必须校验：卡片侧 `.backgroundColor(非法值)` 不报错，而是**画成透明**——
 * 一张自定义成 `#12` 的卡会整张消失，用户只会说"卡片没了"，根本查不到是色值问题。
 */
export function normHex(v: string): string {
  let s: string = (v ?? '').trim();
  if (s.length === 0 || s.charAt(0) !== '#') {
    return '';
  }
  s = s.substring(1).toUpperCase();
  if (s.length === 3) {
    // #RGB → #RRGGBB（每位复制一遍，与 CSS 的短写法同义）
    s = `${s.charAt(0)}${s.charAt(0)}${s.charAt(1)}${s.charAt(1)}${s.charAt(2)}${s.charAt(2)}`;
  }
  if (s.length !== 6 && s.length !== 8) {
    return '';
  }
  for (let i: number = 0; i < s.length; i++) {
    const c: string = s.charAt(i);
    const digit: boolean = (c >= '0' && c <= '9') || (c >= 'A' && c <= 'F');
    if (!digit) {
      return '';
    }
  }
  return `#${s}`;
}

export class CardKit {
  /**
   * 卡片底色：**不透明**。
   * 之前用 #F2FFFFFF（95% 白）+ form_config 的 transparencyEnabled，部分桌面/主题下
   * 会把卡片窗口做成透明，两种半透叠加后整张卡在壁纸上"看不见"。
   * 不透明底色 + 系统模糊（enableBlurBackground）既保证可见，视觉上也不闷。
   *
   * ⚠ 背板透明卡片（API 22+）走 {@link CardKit.cardBg}，不要直接改这里：
   * 那是个「有系统反色才透明、没有就退回不透明」的开关，一刀切改透明会在
   * 不下发反色的机型上变成「透明底 + 深色字」，深色壁纸下整张卡消失。
   */
  static card(dark: boolean): string {
    return dark ? DARK[0] : LIGHT[0];
  }

  /**
   * 卡片根节点底色 —— 背板透明卡片与自定义外观的**唯一入口**。
   *
   * 优先级：**用户自定义底色 > 系统透明（反色）> 默认不透明卡底**。
   * 顺序不能反：用户显式设了底色就该以他为准，哪怕系统同时下发了反色
   * （那说明这张透明卡上用户还选了实色底，属于"我要半透明也自己配"的正常诉求）。
   *
   * @param textColor 系统下发的反色主文字色（`HOST_BG_INVERSE_COLOR_KEY` 的 mTextColor）。
   *   **空串 = 系统没有下发**（旧机型 / 未开通权益 / 非透明场景 / 不透明版卡片）
   *   ⇒ 保持不透明卡底。非空 ⇒ 全透明，让壁纸直接透出，文字由 {@link CardKit.primaryOn} 反色。
   * @param customBg 用户自定义的卡片底色（空串 = 没设）。
   *
   * 为什么必须带反色判据：`transparencyEnabled` 只是「声明支持」，
   * 系统是否真的下发反色取决于机型与壁纸。没有反色却透明，
   * 就等于白卡时代那个坑的翻版（这次是黑卡）—— 用户会以为卡片坏了。
   */
  static cardBg(dark: boolean, textColor: string, customBg: string = ''): string {
    if (customBg.length > 0) {
      return customBg;
    }
    if (textColor.length > 0) {
      return '#00000000';
    }
    return CardKit.card(dark);
  }

  /**
   * 按背景色推导一个能读的前景色 —— 用户只设了底色、没设字色时用它。
   *
   * 阈值取 0.5 的相对亮度：再低会把中灰底判成"深底配浅字"，8vp 的小字直接糊掉。
   * 输出的两个值不是纯黑纯白，而是与 `LIGHT[1]` / `DARK[1]` 同源，
   * 免得自定义底色上出现「比系统其它文字更刺眼」的纯白。
   *
   * @param bg `#RRGGBB` / `#AARRGGBB`；带 alpha 时按去 alpha 的 RGB 判断
   *   （半透明底叠在壁纸上的真实亮度卡片侧算不出来，取 RGB 是本机可做的最稳近似）
   * @returns 前景色；无法解析返回空串（调用方应退回默认配色）
   */
  static textOnBg(bg: string): string {
    const lum: number = luminanceOf(bg);
    if (lum < 0) {
      return '';
    }
    return lum > 0.5 ? LIGHT[1] : '#F5F8FC';
  }

  /** 主文字：有反色用反色（精确贴合壁纸），没有就退回标准卡底配色 */
  static primaryOn(dark: boolean, textColor: string): string {
    return textColor.length > 0 ? textColor : CardKit.textPrimary(dark);
  }

  /** 次级文字：反色主字的 76% alpha（对比度仍 > 4.5） */
  static secondaryOn(dark: boolean, textColor: string): string {
    return textColor.length > 0 ? withAlpha(textColor, 0.76) : CardKit.textSecondary(dark);
  }

  /** 三级文字：反色主字的 58% alpha（8~9vp 小字，卡面文字下限） */
  static tertiaryOn(dark: boolean, textColor: string): string {
    return textColor.length > 0 ? withAlpha(textColor, 0.58) : CardKit.textTertiary(dark);
  }

  /**
   * 面（热区底 / 进度槽 / 分隔线）：透明卡片上没有「卡底」可叠，
   * 只能拿反色主字压成极淡的一层。0.12 在深浅壁纸上都刚好"看得见但不抢字"。
   */
  static surfaceOn(dark: boolean, textColor: string, base: string): string {
    return textColor.length > 0 ? withAlpha(textColor, 0.12) : base;
  }

  /**
   * 品牌淡底（状态胶囊 / 选中行底的透明版）。
   *
   * 不透明卡上用 brandSoft 是一块淡蓝底；透明卡上那块淡蓝底会浮在壁纸中间，
   * 像贴了个小色块。这里改成品牌色的 18% 叠加 —— 颜色语义不变（还是"品牌色的一层"），
   * 只是从"调过的实色"换成"真正带 alpha 的半透"。
   */
  static brandSoftOn(dark: boolean, textColor: string): string {
    if (textColor.length === 0) {
      return CardKit.brandSoft(dark);
    }
    return withAlpha(CardKit.brand(dark), 0.18);
  }

  /** 强调橙淡底的透明版（考试卡「当前场」行底） */
  static warnSoftOn(dark: boolean, textColor: string): string {
    if (textColor.length === 0) {
      return CardKit.warnSoft(dark);
    }
    return withAlpha(CardKit.warn(dark), 0.18);
  }

  /**
   * 品牌强调色 —— 当**文字色**直接画在卡面上时的唯一入口。
   *
   * 不透明卡上有卡底可算对比度，`brand` 两套都过 4.5；
   * 透明卡上没有卡底，文字直接坐在壁纸上，而壁纸深浅未知：
   * 深色壁纸上 #0A66C2 只有 2.4 左右，等于把状态文字弄丢了。
   *
   * 反色 textColor 是壁纸背景的**取反**，正好可以反推壁纸深浅：
   * textColor 亮 ⇒ 壁纸深 ⇒ 用浅色品牌蓝（DARK[4] #6BA6F0），反之用 LIGHT[4]。
   * 这样不管壁纸多花，强调色都保持可读，且仍是"品牌蓝"这一支色。
   */
  static accentOn(dark: boolean, textColor: string): string {
    if (textColor.length === 0) {
      return CardKit.brand(dark);
    }
    const lum: number = luminanceOf(textColor);
    if (lum < 0) {
      return CardKit.brand(dark);
    }
    return lum > 0.5 ? DARK[4] : LIGHT[4];
  }

  /** 卡片实底（空态/图片底） */
  static cardSolid(dark: boolean): string {
    return dark ? DARK[0] : LIGHT[0];
  }

  static textPrimary(dark: boolean): string {
    return dark ? DARK[1] : LIGHT[1];
  }

  static textSecondary(dark: boolean): string {
    return dark ? DARK[2] : LIGHT[2];
  }

  static textTertiary(dark: boolean): string {
    return dark ? DARK[3] : LIGHT[3];
  }

  static brand(dark: boolean): string {
    return dark ? DARK[4] : LIGHT[4];
  }

  static brandOn(dark: boolean): string {
    return dark ? DARK[5] : LIGHT[5];
  }

  /** 热区底 / 进度槽 / 骨架条（与卡片底只差 1.1:1，是"面"不是"字"） */
  static chip(dark: boolean): string {
    return dark ? DARK[6] : LIGHT[6];
  }

  static divider(dark: boolean): string {
    return dark ? DARK[7] : LIGHT[7];
  }

  /** 强调橙（考试倒计时）：4.95 / 8.24，够大字也够标签 */
  static warn(dark: boolean): string {
    return dark ? DARK[8] : LIGHT[8];
  }

  /** 课程前景色（标题/色条） */
  static fg(dark: boolean, idx: number): string {
    const arr: string[] = dark ? FG_DARK : FG_LIGHT;
    const i: number = ((Math.floor(idx) % 8) + 8) % 8;
    return arr[i];
  }

  /** 课程背景色（4*4 周视图的课程块） */
  static bg(dark: boolean, idx: number): string {
    const arr: string[] = dark ? BG_DARK : BG_LIGHT;
    const i: number = ((Math.floor(idx) % 8) + 8) % 8;
    return arr[i];
  }

  /**
   * 品牌色的淡底（胶囊/选中行底）。
   * 浅色 10% 叠加 → #E6F0F9，brand 文字 4.93；深色 13% → #223040，brand 文字 5.33。
   * 深色原先用 18%（#2E…），叠出来 brand 只有 4.42 —— 9vp 字正好卡在门槛下。
   */
  static brandSoft(dark: boolean): string {
    // ★ 由 LIGHT[4] / DARK[4] 派生（改前是写死的 `#1A005BAC` / `#225B9AE8` —— 里面还是
    //   旧主色 #005BAC，品牌色换到 #0A66C2/#6BA6F0 后这里就一直是旧蓝）。
    //   浅色 10% 品牌色叠白底；深色 13% 叠卡底（18% 时 brand 文字只有 4.42，9vp 字卡在门槛下）。
    return dark ? mixHex(DARK[0], DARK[4], 0.13) : mixHex(LIGHT[0], LIGHT[4], 0.10);
  }

  /**
   * 强调橙的淡底（考试卡"当前场"行底）。
   * 浅色 #FCF4EA 上 warn 文字 4.54；深色 #33260F 上 7.14。
   * 不能直接用 brandSoft 代替：考试卡的语义色是橙，蓝底会让"当前场"和"上课中"混成一件事。
   */
  static warnSoft(dark: boolean): string {
    return dark ? '#33260F' : '#FCF4EA';
  }

  /**
   * 4*4 周视图的「今天」整列底。
   * 用中性灰而不是品牌淡蓝：8 色课程块里已经有一块是 #E4EEFD（浅蓝），
   * 列底再用蓝就分不清"这是今天"还是"这是第 1 门课"。
   */
  static todayCol(dark: boolean): string {
    // 中性灰而不是品牌淡蓝：8 色课程块里已经有一块是浅蓝（BG_LIGHT[0]），
    // 列底再用蓝就分不清"这是今天"还是"这是第 1 门课"。
    // ★ 取值对齐 color.json 的 bg_chip（改前是旧品牌时代的灰绿 #ECF0EE / #242A29）。
    return dark ? DARK[6] : LIGHT[6];
  }

  /** 可点热区的底：比 chip 稍微显眼一点，让「这里能点」一眼可见 */
  static hit(dark: boolean): string {
    // 对齐 color.json 的 divider —— 比 chip 深一档，正好是"稍微显眼"
    return dark ? DARK[7] : LIGHT[7];
  }
}

/**
 * 子热区点击后是否应忽略这一下（给根节点的 onClick 用）。
 * 传 0 表示没点过热区 → 正常进应用。
 */
export function tapBlocked(tappedAt: number): boolean {
  return tappedAt > 0 && Date.now() - tappedAt < TAP_GUARD_MS;
}

/** 一节课（payload 里 todayJson / tomorrowJson / nextDayJson / weeklyJson 的元素） */
export interface CardSlot {
  /** 课程名 */
  n: string;
  /** 时间文本 08:00-09:40 */
  t: string;
  /** 教室 */
  r: string;
  /** 颜色索引 0-7 */
  c: number;
  /** 起始节次 */
  s: number;
  /** 开始时刻（当日分钟数，-1/缺省 = 未知）：卡片侧判「正在上」用 */
  sm?: number;
  /** 结束时刻（当日分钟数） */
  em?: number;
}

/** 待考考试（payload.examJson 的元素） */
export interface ExamCardItem {
  /** 课程名 */
  n: string;
  /** 距今天数（0=今天） */
  d: number;
  /** 已翻译的相对天数：3天后 / 今天 */
  dl: string;
  /** 日期 yyyy-MM-dd */
  dt: string;
  /** 时间区间 10:00-12:00（可能为空） */
  tt: string;
  /** 考场（可能为空） */
  l: string;
}

/** 本周课表 */
export interface WeekGrid {
  /** 第几周 */
  w: number;
  /** 7 天，每天若干门 */
  days: CardSlot[][];
}

/** 下一节课 */
export interface NextSlot {
  n: string;
  r: string;
  /** 开始 08:00 */
  s: string;
  /** 结束 09:40 */
  e: string;
  /** 距上课/距下课分钟数 */
  m: number;
  /** 相对今天的天数 */
  d: number;
  /** 开始时刻（当日分钟数，-1 = 未知）：卡片侧重算倒计时用 */
  sm?: number;
  /** 结束时刻（当日分钟数，-1 = 未知） */
  em?: number;
}

/**
 * 卡片侧的占位替换（{0} / {1}）。
 * 卡片进程没有 I18n，带参数的文案（「待考 {0} 场」「{0}/{1}」）只能由 Ability 预翻译成
 * 带占位符的模板下发，再由卡片把数字填进去 —— 这样中英文语序都不用卡片操心。
 * 任何异常都原样返回模板，宁可显示「待考 {0} 场」也不白屏。
 */
export function fill2(tpl: string, a: string, b: string): string {
  try {
    return tpl.replace('{0}', a).replace('{1}', b);
  } catch (e) {
    return tpl;
  }
}

/** 解析一天的课程数组（失败返回空数组，绝不抛异常） */
export function parseSlots(json: string): CardSlot[] {
  try {
    const arr: CardSlot[] = JSON.parse(json) as CardSlot[];
    return Array.isArray(arr) ? arr : [];
  } catch (e) {
    return [];
  }
}

/** 解析本周课表 */
export function parseWeek(json: string): WeekGrid {
  const empty: WeekGrid = { w: 0, days: [] };
  try {
    const g: WeekGrid = JSON.parse(json) as WeekGrid;
    if (g !== null && g !== undefined && Array.isArray(g.days)) {
      return g;
    }
    return empty;
  } catch (e) {
    return empty;
  }
}

/** 解析待考考试列表（失败返回空数组） */
export function parseExams(json: string): ExamCardItem[] {
  try {
    const arr: ExamCardItem[] = JSON.parse(json) as ExamCardItem[];
    return Array.isArray(arr) ? arr : [];
  } catch (e) {
    return [];
  }
}

/** 当前时刻的当日分钟数（卡片侧自算：payload 是生成时刻的快照，两次刷新之间会失真） */
export function nowMinutes(): number {
  const now: Date = new Date();
  return now.getHours() * 60 + now.getMinutes();
}

/**
 * 「正在上」的课下标；没有则返回 -1。
 * 判据用 sm/em（当日分钟），不看节次 —— 作息表被用户改过时（夏季/冬季时间不同），
 * 用节次推算出来的时间会和卡片上写的时间自相矛盾。
 */
export function activeSlotIndex(slots: CardSlot[], nowMin: number): number {
  for (let i: number = 0; i < slots.length; i++) {
    const a: number = slots[i].sm === undefined ? -1 : slots[i].sm as number;
    const b: number = slots[i].em === undefined ? -1 : slots[i].em as number;
    if (a >= 0 && b > a && nowMin >= a && nowMin < b) {
      return i;
    }
  }
  return -1;
}

/** 一节课的完成进度 0~100（不在进行中返回 -1） */
export function slotProgress(slot: CardSlot, nowMin: number): number {
  const a: number = slot.sm === undefined ? -1 : slot.sm as number;
  const b: number = slot.em === undefined ? -1 : slot.em as number;
  if (a < 0 || b <= a) {
    return -1;
  }
  const p: number = Math.round((nowMin - a) * 100 / (b - a));
  return p < 0 ? -1 : (p > 100 ? 100 : p);
}

/** 解析下一节课（无数据返回 null） */
export function parseNext(json: string): NextSlot | null {
  try {
    const n: NextSlot = JSON.parse(json) as NextSlot;
    if (n === null || n === undefined || typeof n.n !== 'string' || n.n.length === 0) {
      return null;
    }
    return n;
  } catch (e) {
    return null;
  }
}
