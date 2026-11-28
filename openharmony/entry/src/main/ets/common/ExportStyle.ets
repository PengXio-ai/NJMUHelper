/**
 * ExportStyle — 导出图的「外观参数」（四个导出入口共用一套）
 *
 * ── 为什么单独一个文件 ──
 * 工坊（ExportStudio）只负责排版与出图，它拿不到各页导出卡内部的结构；
 * 而"留白多少 / 要不要署名 / 圆角 / 什么主题色"这类参数**必须作用在卡片内部**。
 * 两边唯一的公共面就是 AppStorage：
 *   · 工坊里拨开关 → 写 AppStorage；
 *   · 各页导出卡用 `@StorageProp` 读 → 值变即重画，预览自动跟着变。
 *
 * ⚠ 不能让页面把值当参数传给工坊再传回卡片：`@BuilderParam` 的 builder 在页面里，
 *   工坊无从向它注入数据（参见 ExportStudio 文件头第 1 条）。
 *
 * ── 为什么同时要落盘 ──
 * AppStorage 是**内存态**，冷启动就清空。这些是"我调好的出图偏好"，
 * 用户下次打开还要重新拨一遍是说不通的 —— 所以三处同步：工坊 setter 写 AppStorage
 * 的同时写 DataStore；EntryAbility 启动时 `restore()` 把盘上的值灌回 AppStorage。
 *
 * ── 算法为什么留在这里 ──
 * `padHOf` / `radiusOf` / `mixHex` 都是**纯函数**（入参给状态，不读 AppStorage）。
 * 页面不能直接调读 AppStorage 的版本：那会绕过页面的 `@StorageProp`，
 * 值变了不登记依赖、卡片不重画。但算法本身只能有一份 ——
 * 改前四页各抄一遍 `exportPadH`，调一次留白要改四个文件，少改一个就是
 * "三张图宽松、一张图标准"。现在页面只做「订阅 → 传参」，算法在这里。
 *
 * ── 四个参数（2.10.28 起加了主题色）──
 *   ① 留白：紧凑 / 标准 / 宽松 —— 手机会嫌宽、平板会嫌窄，最常被要求的一项；
 *   ② 署名：导出图底部那行「南依助手」—— 自己看不用带、发群里希望带上；
 *   ③ 圆角：直角 / 圆角 —— 直接贴进文档/PPT 时直角更好排；
 *   ④ 主题色：只改**导出图头部渐变**，不动 App 内任何样式（那是「外观设置」的事）。
 *
 * 主题色为什么五档全是深色相：卡片头部压着白字和一行 9~10vp 的小字。
 * 浅色主题一上去那行字立刻掉到 3:1 以下，所以可选色一律低明度、靠**色相**区分，
 * 白字与浅字在所有档位都能稳定过门槛（详见 TINT_MAP 注释）。
 */
import { DataStore } from './DataStore';

export class ExportStyle {
  /** 留白档：'compact' / 'normal' / 'loose' —— 同时是 AppStorage 键 */
  static readonly KEY_PAD: string = 'exportStylePad';
  /** 是否显示底部署名（'1' / '0'） */
  static readonly KEY_SIGN: string = 'exportStyleSign';
  /** 是否圆角（'1' / '0'） */
  static readonly KEY_ROUND: string = 'exportStyleRound';
  /** 导出图主题色键 */
  static readonly KEY_TINT: string = 'exportStyleTint';

  static readonly PAD_COMPACT: string = 'compact';
  static readonly PAD_NORMAL: string = 'normal';
  static readonly PAD_LOOSE: string = 'loose';

  /** 主题色档位（深色相，白字稳定） */
  static readonly TINT_BLUE: string = 'blue';
  static readonly TINT_GREEN: string = 'green';
  static readonly TINT_RED: string = 'red';
  static readonly TINT_PURPLE: string = 'purple';
  static readonly TINT_GRAPHITE: string = 'graphite';

  /** DataStore 里的键（加前缀区分，避免和 AppStorage 键混用同一个命名空间） */
  private static readonly DS_PREFIX: string = 'export_style_';

  // ── 主题色表 ──────────────────────────────────────────────────────
  //
  // 每档三色 = 头部渐变的三段色标（0 / 0.55 / 1）。
  // 都是「低明度、带色相」：最深端压到 L≈12%，最浅端也只在 L≈33% 上下 ——
  // 白字对比度全程 ≥ 11:1，浅色副标题（混白 72%）也能到 6:1 以上。
  // 换色只换色相、不动明度曲线，所以「深 → 浅」的层次感五档一致。
  private static readonly TINT_MAP: Record<string, string[]> = {
    // 南医蓝（默认）：与 App 品牌色同源
    'blue': ['#12304F', '#1B3A63', '#24496E'],
    // 松绿：课表原本的配色，独立成档
    'green': ['#12352C', '#1A4A3C', '#1D5240'],
    // 绛红：比中国红深得多 —— 暗部不压下来，白字就没有余量
    'red': ['#3A1518', '#4E1D22', '#5C2429'],
    // 黛紫
    'purple': ['#221338', '#301B4E', '#3B235A'],
    // 石墨：无彩色档，打印/黑白文档里最稳
    'graphite': ['#1B1F24', '#262C33', '#2D333C']
  };

  /** 可选主题色（UI 顺序：品牌色 → 邻近色 → 无彩色）。常量数组：避免每次重绘新建一份 */
  private static readonly TINT_ORDER: string[] = [
    'blue', 'green', 'red', 'purple', 'graphite'
  ];

  static tintKeys(): string[] {
    return ExportStyle.TINT_ORDER;
  }

  /** 主题色的显示名（给 UI 画色点时不需要文案；保留给无障碍/调试用） */
  static tintLabel(key: string): string {
    if (key === ExportStyle.TINT_GREEN) {
      return '松绿';
    }
    if (key === ExportStyle.TINT_RED) {
      return '绛红';
    }
    if (key === ExportStyle.TINT_PURPLE) {
      return '黛紫';
    }
    if (key === ExportStyle.TINT_GRAPHITE) {
      return '石墨';
    }
    return '南医蓝';
  }

  /**
   * 校验档位（非法值一律落回品牌蓝，不让一处脏数据把卡片渲成透明）。
   *
   * ⚠ 判断必须走**白名单**，不能写 `TINT_MAP[key] !== undefined`：
   *   那是普通对象，会命中原型链 —— `TINT_MAP['toString']` / `['constructor']`
   *   都返回函数（不是 undefined），于是"校验通过"、`tintStops()` 返回一个函数、
   *   `[2]` 取到 undefined，最终 `.backgroundColor(undefined)`。
   *   而 `restore()` 恰恰是拿盘上的字符串直接喂进来的，历史版本/手改配置都可能命中。
   */
  static tintOf(key: string): string {
    return ExportStyle.TINT_ORDER.indexOf(key) >= 0 ? key : ExportStyle.TINT_BLUE;
  }

  /** 三段渐变色标 —— 纯度由入参决定（页面读自己的 @StorageProp 后传进来） */
  static tintStops(key: string): string[] {
    return ExportStyle.TINT_MAP[ExportStyle.tintOf(key)];
  }

  /** 卡片纯色底（成绩单那种整块底，不画渐变） */
  static tintBase(key: string): string {
    return ExportStyle.tintStops(key)[1];
  }

  /**
   * 头部浅色文字（副标题、日期、统计口径说明）。
   *
   * 不能沿用旧的那几个写死的 `#A9C4E4` / `#BFDCCF`：那是按蓝色/绿色各自调的，
   * 换到绛红上就是"红底压蓝字"，脏且掉对比度。改成**从当前色标混白**派生，
   * 五档共用一条规则，换色时自动协调。
   * 基准取渐变的**最亮端**（索引 2）：文字同时压在三段上，用最亮的做基准才安全。
   */
  static onTintSoft(key: string): string {
    return ExportStyle.mixHex(ExportStyle.tintStops(key)[2], '#FFFFFF', 0.74);
  }

  /** 头部更淡的文字（9~10vp 脚注）。混白比例按"仍要 ≥4.5"反推（实测最差 4.56） */
  static onTintFaint(key: string): string {
    return ExportStyle.mixHex(ExportStyle.tintStops(key)[2], '#FFFFFF', 0.62);
  }

  /** 头部强调色（进度条填充、数值高亮）：比最浅段再亮一档（实测最差 3.27，图形门槛 3.0） */
  static onTintAccent(key: string): string {
    return ExportStyle.mixHex(ExportStyle.tintStops(key)[2], '#FFFFFF', 0.46);
  }

  /** 头部渐变上的分隔线/描边（半透明白，任何色相都成立） */
  static onTintLine(): string {
    return 'rgba(255,255,255,0.18)';
  }

  /**
   * 浅底（白卡/浅色胶囊）上的强调色 —— 卡片**主体**用，不是头部。
   *
   * 头部那套是"深底上的浅字"，主体正好相反：白底上的深字。
   * 不能直接拿渐变末端（`#24496E` 之类）当强调色：它在浅色胶囊上够暗，
   * 但在白底上偏灰，看着像"没上色"。这里单独给一档饱和度高、明度中低的色，
   * 实测白底 ≥7.0、浅胶囊 ≥5.9（见 2.10.28 校样）。
   */
  static onTintOnLight(key: string): string {
    const k: string = ExportStyle.tintOf(key);
    if (k === ExportStyle.TINT_GREEN) {
      return '#166044';
    }
    if (k === ExportStyle.TINT_RED) {
      return '#94262D';
    }
    if (k === ExportStyle.TINT_PURPLE) {
      return '#523597';
    }
    if (k === ExportStyle.TINT_GRAPHITE) {
      return '#333A43';
    }
    return '#2456A8';
  }

  /**
   * 十六进制混色：`a` 与 `b` 按 `t`（b 的占比，0~1）线性混合。
   *
   * 只处理 `#RRGGBB`；任一参数非法就返回 a。逐通道四舍五入 ——
   * 用 `Math.round` 而不是 `|0`，否则 0.5 档会整体偏暗一档。
   */
  static mixHex(a: string, b: string, t: number): string {
    if (!/^#[0-9a-fA-F]{6}$/.test(a) || !/^#[0-9a-fA-F]{6}$/.test(b)) {
      return a;
    }
    const k: number = Math.max(0, Math.min(1, t));
    const ch = (s: string, i: number): number => parseInt(s.substring(i, i + 2), 16);
    const mix = (i: number): string => {
      const v: number = Math.round(ch(a, i) * (1 - k) + ch(b, i) * k);
      const hex: string = v.toString(16).toUpperCase();
      return hex.length === 1 ? `0${hex}` : hex;
    };
    return `#${mix(1)}${mix(3)}${mix(5)}`;
  }

  /**
   * 浅色胶囊/徽章底 —— 卡片主体里的"日期胶囊、待考标记"这类小底块。
   *
   * 从主题渐变末端混白 10% 得到：五档实测最差 6.0（深字压在上面），
   * 且色相跟着主题走 —— 不然绛红主题的卡上会突然冒出一块浅蓝胶囊。
   * 不要直接用 `bg_chip`：那是 App 内资源色（灰蓝），与主题不同源。
   */
  static onTintWash(key: string): string {
    return ExportStyle.mixHex('#FFFFFF', ExportStyle.tintStops(key)[2], 0.10);
  }

  // ── 读写（AppStorage 内存态 + DataStore 落盘）────────────────────

  /**
   * 冷启动把盘上的偏好灌回 AppStorage。
   *
   * 必须在 EntryAbility 的 onCreate 段调用（与 navAutoHide / topBarHide 同批），
   * 早于任何页面构建 —— 否则页面 `@StorageProp` 拿到的是默认值，用户上次的选择白存。
   */
  static restore(): void {
    // 盘上没有（首次安装）时落成 '1'，不要留空串 —— 空串在 `!== '0'` 里虽然也是 true，
    // 但会让人误以为「这个键没被设置过」，排查时白绕一圈
    const sign: string = DataStore.get(ExportStyle.DS_PREFIX + 'sign');
    const round: string = DataStore.get(ExportStyle.DS_PREFIX + 'round');
    const tint: string = DataStore.get(ExportStyle.DS_PREFIX + 'tint');
    AppStorage.setOrCreate<string>(ExportStyle.KEY_PAD,
      ExportStyle.padMode(DataStore.get(ExportStyle.DS_PREFIX + 'pad')));
    AppStorage.setOrCreate<string>(ExportStyle.KEY_SIGN, sign.length > 0 ? sign : '1');
    AppStorage.setOrCreate<string>(ExportStyle.KEY_ROUND, round.length > 0 ? round : '1');
    AppStorage.setOrCreate<string>(ExportStyle.KEY_TINT, ExportStyle.tintOf(tint));
  }

  /** 是否显示署名（默认显示：历史行为就是带署名） */
  /**
   * 读「当前真正生效」的外观值：**AppStorage 实时值优先，页面订阅值兜底**。
   *
   * 为什么要两路：页面侧用 `@StorageProp` 订阅这四个键（负责"值变了要重画"），
   * 但订阅只是**通知**，不保证页面手里的那份原始串已经刷新 —— 离屏快照是主动取帧，
   * 万一订阅链路出岔子（键名写错、装饰器参数不是字面量、页面还没重跑），
   * 出图就会用旧值，用户看到的就是「拨了没反应」。
   * 这里优先读 AppStorage，快照那一刻一定是新值；订阅值只用于**登记依赖**
   * （调用方把它当参数传进来，getter 里读一次 `this.xxxRaw`，依赖才建立）。
   *
   * @param key     AppStorage 键（ExportStyle.KEY_*）
   * @param fallback 页面 @StorageProp 订阅到的值
   */
  static live(key: string, fallback: string): string {
    const v: string | undefined = AppStorage.get<string>(key);
    return v !== undefined && v.length > 0 ? v : fallback;
  }

  static signOn(): boolean {
    const v: string = AppStorage.get<string>(ExportStyle.KEY_SIGN) ?? '1';
    return v !== '0';
  }

  /** 是否圆角（默认圆角） */
  static roundOn(): boolean {
    const v: string = AppStorage.get<string>(ExportStyle.KEY_ROUND) ?? '1';
    return v !== '0';
  }

  /** 留白档（入参可选：`restore()` 从盘上读到的原始串，非法值一律落到标准档） */
  static padMode(raw: string = ''): string {
    const v: string = raw.length > 0 ? raw : (AppStorage.get<string>(ExportStyle.KEY_PAD) ?? '');
    if (v === ExportStyle.PAD_COMPACT || v === ExportStyle.PAD_LOOSE || v === ExportStyle.PAD_NORMAL) {
      return v;
    }
    return ExportStyle.PAD_NORMAL;
  }

  /** 当前主题色档位 */
  static tintKey(): string {
    return ExportStyle.tintOf(AppStorage.get<string>(ExportStyle.KEY_TINT) ?? '');
  }

  /**
   * 卡片左右留白（vp）—— 纯函数，入参由调用方给（页面读自己的 @StorageProp，见文件头）。
   *
   * 四页卡片基准宽不同（课表窄、学业宽），所以传自己的基准，这里只给系数。
   * 下限 6vp：再小文字会贴到卡片圆角上，看起来像被裁了。
   */
  static padHOf(mode: string, base: number = 16): number {
    if (mode === ExportStyle.PAD_COMPACT) {
      return Math.max(6, Math.round(base * 0.55));
    }
    if (mode === ExportStyle.PAD_LOOSE) {
      return Math.round(base * 1.5);
    }
    return base;
  }

  /** 卡片圆角（vp）：直角时给 0 —— 纯函数，理由同上 */
  static radiusOf(on: boolean, v: number = 16): number {
    return on ? v : 0;
  }

  // ── 落盘（工坊 setter 调用；内存态由调用方自己写 AppStorage）──
  static savePad(mode: string): void {
    DataStore.put(ExportStyle.DS_PREFIX + 'pad', mode);
  }

  static saveSign(on: boolean): void {
    DataStore.put(ExportStyle.DS_PREFIX + 'sign', on ? '1' : '0');
  }

  static saveRound(on: boolean): void {
    DataStore.put(ExportStyle.DS_PREFIX + 'round', on ? '1' : '0');
  }

  static saveTint(key: string): void {
    DataStore.put(ExportStyle.DS_PREFIX + 'tint', ExportStyle.tintOf(key));
  }

  /** 恢复默认（工坊的「恢复默认」按钮用）：同时写内存与盘 */
  static resetAll(): void {
    AppStorage.setOrCreate<string>(ExportStyle.KEY_PAD, ExportStyle.PAD_NORMAL);
    AppStorage.setOrCreate<string>(ExportStyle.KEY_SIGN, '1');
    AppStorage.setOrCreate<string>(ExportStyle.KEY_ROUND, '1');
    AppStorage.setOrCreate<string>(ExportStyle.KEY_TINT, ExportStyle.TINT_BLUE);
    ExportStyle.savePad(ExportStyle.PAD_NORMAL);
    ExportStyle.saveSign(true);
    ExportStyle.saveRound(true);
    ExportStyle.saveTint(ExportStyle.TINT_BLUE);
  }
}