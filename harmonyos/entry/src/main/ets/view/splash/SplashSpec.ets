/**
 * ============================================================================
 *  SplashSpec · 徽记书写动效规格
 * ----------------------------------------------------------------------------
 *  时间单位 ms（相对启动页首帧），尺寸单位 vp。
 *  路径几何在 LogoPaths.ets（由徽记位图矢量化生成，勿手改）。
 *
 *  时间轴总览（原始 1450ms，实际按 TIME_SCALE 压缩，见下）：
 *    0 ─ 567   N 两笔书写
 *  110 ─ 702   M 两笔书写，与 N 重叠 457ms
 *  340 ─ 600   杖头弹出
 *  430 ─ 760   双翼自杖轴向外展开
 *  530 ─ 780   杖身自上而下沉降
 *  720 ─ 960   落款 NJMU 浮现
 *  780 ─1080   渐变显影 + 整体微落定
 * 1080 ─1200   静止（留出看清的余地）
 * 1200 ─1450   退场：启动层淡出并微推近
 *
 *  ── TIME_SCALE（本项目自定义，2026-11-05）──
 *  原稿按「展示动画」的节奏排的，1450ms 对工具类应用偏长：冷启动还叠着 300~800ms
 *  系统耗时，合计接近 2.2s。这里整体压到 0.82 倍 ≈ 1189ms，只动时间轴、不动空间与
 *  曲线形状 —— 笔速从 2.7 提到 3.29 视图单位/ms，观感仍然是同一支笔在匀速走。
 *  ⚠ 只允许在 `LogoDraw.anime()` 里统一乘，别去改下面这些常数本身：
 *   它们是与 `_draw.json` / 预览页共享的设计值，改了就没法跟原稿对照。
 * ============================================================================
 */

/** 单段动画参数，统一交给 animateTo 执行 */
export interface AnimeOpts {
  delay: number;
  duration: number;
  curve: Curve | ICurve;
  onEnd?: () => void;
}

export class SplashSpec {
  /* ------------------------------- 颜色 ------------------------------- */
  /**
   * 与系统启动页 `start_window_background` 严格一致。
   *
   * ⚠ 这里**恒为白色**，不跟随深色模式：系统启动窗口的背景色是静态资源，
   *   若这里按主题变化（深色下变黑），冷启动会先出现一帧「系统白底」再跳成
   *   「深色启动页」，比纯白更刺眼。原徽记的渐变末端 `#08257A` 在深色底上
   *   几乎看不见，显影段会失效 —— 所以深色模式也走白底，作为品牌时刻呈现。
   */
  static readonly BG: string = '#FFFFFF';
  /**
   * 书写阶段的墨色（Canvas 就绪前的兜底纯色）。
   *
   * ⚠ 2026-11-05 起四笔**不再用这个纯色终态**：Canvas 就绪后由
   *   `GRAD_TOP → GRAD_BOTTOM` 的竖向渐变接管描边。保留常量是为了
   *   Canvas 尚未 ready 的那一帧有颜色，以及外部预览页对照。
   */
  static readonly INK: string = '#1268AE';
  /**
   * 徽记的品牌竖向渐变（与设计包 `_draw.json` / `icon_mark.svg` 一致）。
   *
   * 此前靠「最后 300ms 把整枚含渐变的 PNG 淡入」还原颜色 —— 副作用是整枚图标
   * 会二次出现（蛇杖重复、字母重影）。现在改为 Canvas 描边直接上渐变，
   * 形与色一次到位，不再需要那张显影图。
   */
  static readonly GRAD_TOP: string = '#229FD5';
  static readonly GRAD_BOTTOM: string = '#08257A';

  /* ------------------------------- 尺寸 ------------------------------- */
  /** 徽记显示尺寸，对应矢量化时的 689×354 视图（比例 1.9455） */
  static readonly MARK_W: number = 212;
  static readonly MARK_H: number = 108.9;
  static readonly WORD_W: number = 76;
  static readonly WORD_RATIO: number = 3.5714;
  static readonly WORD_GAP: number = 15;
  /** 整体重心上移，符合启动页光学居中惯例 */
  static readonly LOCKUP_OFFSET_Y: number = -6;

  /* ------------------------------ 书写节奏 ----------------------------- */
  /** 每笔时长 = 路径长度 ÷ 书写速度（2.7 视图单位/ms） */
  static readonly N0: number[] = [0, 183];       // 起笔：N 主体折返
  static readonly N1: number[] = [183, 568];     // 换笔后走完剩余笔画
  static readonly M0: number[] = [110, 257];     // M 起笔（与 N 重叠 457ms）
  static readonly M1: number[] = [257, 702];     // M 主体

  /* ------------------------------ 蛇杖装配 ----------------------------- */
  /** 杖头先落，定下整枚徽记的基准 */
  static readonly KNOB: number[] = [340, 600];
  /** 双翼自杖轴向外张开 */
  static readonly WING: number[] = [430, 760];
  /** 杖身自上而下沉降 */
  static readonly STEM: number[] = [530, 780];
  static readonly STEM_FROM_Y: number = -3.7;    // 起始上移量（对应视图 12 单位）

  /* ------------------------------ 落款与显影 ---------------------------- */
  static readonly WORD: number[] = [720, 960];
  static readonly WORD_FROM_Y: number = 3.1;
  /** 真图淡入，把品牌渐变还原回来。必须晚于最后一笔落地（702） */
  static readonly FINAL: number[] = [780, 1080];
  /** 显影期间的微落定：整枚徽记从 1.008 收回 1，给「落定」一点重量 */
  static readonly SETTLE_FROM: number = 1.008;

  /* -------------------------------- 退场 ------------------------------- */
  static readonly EXIT: number[] = [1200, 1450];
  /** 退场时整层微推近 */
  static readonly EXIT_SCALE: number = 1.012;
  /** 显影完成到退场之间留白，别让完成态一闪而过 */
  static readonly MIN_SPLASH_MS: number = 1080;

  /* ------------------------------ 时间轴压缩 ---------------------------- */
  /** 全局时间缩放（见文件头说明）。1 = 原稿节奏，0.82 ≈ 总长 1189ms */
  static readonly TIME_SCALE: number = 0.82;

  /* ------------------------------- 资源 ------------------------------- */
  static readonly RES_MARK: Resource = $r('app.media.splash_logo_mark');
  static readonly RES_WORD: Resource = $r('app.media.splash_logo_wordmark');
  static readonly RES_KNOB: Resource = $r('app.media.splash_cad_knob');
  static readonly RES_WING: Resource = $r('app.media.splash_cad_wing');
  static readonly RES_STEM: Resource = $r('app.media.splash_cad_stem');

  /** 按 TIME_SCALE 换算后的时间点（供外部排程用） */
  static at(ms: number): number {
    return Math.round(ms * SplashSpec.TIME_SCALE);
  }
}
