/**
 * ============================================================================
 *  LogoDraw · 徽记书写动效（启动页视觉主体）
 * ----------------------------------------------------------------------------
 *  动效全部来自徽记自身，没有任何外挂装饰：
 *
 *   · N、M   —— 等线字母，骨架中线经平滑后做虚线描边，笔尖走过的就是真实笔画；
 *               笔顺由骨架拓扑推导，逐笔时长按长度分配
 *   · 蛇杖    —— 拆为「杖头 / 双翼 / 杖身」三块，依次弹出、展开、沉降
 *   · 落款    —— NJMU 字标淡入
 *   · 落定    —— 收尾时整枚徽记从 1.008 收回 1
 *
 *  ── 2026-11-05 第二次改稿：去掉「显影」──
 *   原稿在最后 300ms 把一张整枚徽记的 PNG 淡入盖在矢量层上，用来还原品牌渐变。
 *   副作用是蛇杖会二次出现、字母带重影 —— 用户要的是「写完就结束」。
 *
 *   现在四笔改由 `Canvas + createLinearGradient` 直接描边，形与色一次到位：
 *   徽记的品牌渐变是竖向的 `#229FD5 → #08257A`，而 ArkUI 的 `Path.stroke()`
 *   只接受 `ResourceColor`（SDK: common.d.ts `stroke(value: ResourceColor)`），
 *   拿不到渐变 —— 这是必须换 Canvas 的唯一原因。
 *
 *   ⚠ Canvas 的绘制内容**不受 `animateTo` 影响**（属性动画只插值组件属性，
 *     Canvas 内部像素不会跟着重绘），所以四笔的进度必须自己按毫秒算：
 *      · 四笔的缓动本来都是 `Curve.Linear`，线性插值即可，不需要贝塞尔求值；
 *      · 其余部件（蛇杖 / 字标 / 落定）继续走 `animateTo`，两套时间同源于
 *        `play()` 里记录的 `t0` 与 `SplashSpec.at()`，天然对齐。
 *
 *  三条性能约束：
 *   1. 四笔路径在 Canvas 就绪时**只解析一次**（`Path2D` 复用），每帧只做 4 次 stroke；
 *   2. 蛇杖部件只动 opacity / scale / translate；
 *   3. 笔画完成后立即停掉定时器，不再空转。
 * ============================================================================
 */
import { curves } from '@kit.ArkUI';
import { LogoPaths as LP } from './LogoPaths';
import { SplashSpec as S, AnimeOpts } from './SplashSpec';

/** 带轻微过冲的落定曲线，用于杖头与双翼 */
const EASE_SETTLE: ICurve = curves.cubicBezierCurve(0.34, 1.36, 0.64, 1);
/** 克制无过冲，用于字标、杖身与落定 */
const EASE_SMOOTH: ICurve = curves.cubicBezierCurve(0.20, 0, 0, 1);

/** 帧间隔：60fps 留一点余量，避免和 vsync 打架导致隔帧 */
const TICK_MS: number = 16;

/**
 * 把 SVG 路径（本项目只含 `M` 与 `C` 两种指令）解析成 `Path2D`。
 *
 * `Path2D` 没有「从 d 字符串构造」的重载，只能逐条搬指令；解析只在
 * Canvas 就绪时做一次，之后每帧直接复用这个对象。
 */
function buildPath(d: string): Path2D {
  const path: Path2D = new Path2D();
  // 先把指令字符换成逗号，只留数字、小数点与负号
  let norm: string = '';
  for (let i: number = 0; i < d.length; i++) {
    const ch: string = d.charAt(i);
    const isNumChar: boolean = (ch >= '0' && ch <= '9') || ch === '.' || ch === '-';
    norm += isNumChar ? ch : ',';
  }
  const parts: string[] = norm.split(',');
  const nums: number[] = [];
  for (let i: number = 0; i < parts.length; i++) {
    const token: string = parts[i];
    if (token.length === 0) {
      continue;
    }
    const v: number = Number.parseFloat(token);
    if (!Number.isNaN(v)) {
      nums.push(v);
    }
  }
  if (nums.length < 2) {
    return path;
  }
  path.moveTo(nums[0], nums[1]);
  let j: number = 2;
  while (j + 5 < nums.length) {
    path.bezierCurveTo(nums[j], nums[j + 1], nums[j + 2], nums[j + 3], nums[j + 4], nums[j + 5]);
    j += 6;
  }
  return path;
}

@Component
export struct LogoDraw {
  /** 动效走完（落定结束）：调用方据此跳转 */
  onDone: () => void = () => {};
  /**
   * 「速览」模式：时间轴再乘 0.45（≈ 400ms），用于"十分钟内刚用过"的二次进入。
   *
   * 完整的书写动效是一次**品牌介绍**，只在用户对应用还陌生时需要；对一天开十几次的
   * 课表工具来说，每次都要看完 1.2s 的书写就是在收过路费。速览模式下每一段仍然是
   * 同一支笔、同一条曲线，只是走得快 —— 观感是"熟练地签个名"，不是"跳过了动画"。
   */
  quick: boolean = false;

  /* 蛇杖三块 */
  @State knobO: number = 0;
  @State knobS: number = 0.2;
  @State wingO: number = 0;
  @State wingS: number = 0.12;
  @State stemO: number = 0;
  @State stemY: number = S.STEM_FROM_Y;

  /* 字标与落定 */
  @State wordO: number = 0;
  @State wordY: number = S.WORD_FROM_Y;
  /** 收尾期间的微落定 */
  @State lockupS: number = S.SETTLE_FROM;

  /* ---------------- Canvas 描边（四笔） ---------------- */
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private grad: CanvasGradient | null = null;
  /** 四笔路径，Canvas 就绪时解析一次 */
  private pens: Path2D[] = [];
  /** 四笔的路径长度（与 N/M 顺序一致），决定虚线间隔 */
  private lens: number[] = [LP.N_LEN[0], LP.N_LEN[1], LP.M_LEN[0], LP.M_LEN[1]];
  /** 四笔的时间区间，与 lens 一一对应 */
  private segs: number[][] = [S.N0, S.N1, S.M0, S.M1];

  /** 时间原点（ms）：由 play() 记录，四笔与属性动画共用 */
  private t0: number = 0;
  /** 最后一笔写完的时刻（相对 t0），到点即停定时器 */
  private strokeEndMs: number = 0;
  private tickTimer: number = -1;
  private ready: boolean = false;
  private started: boolean = false;
  private ticking: boolean = false;
  private alive: boolean = true;

  aboutToDisappear(): void {
    this.alive = false;
    if (this.tickTimer !== -1) {
      clearTimeout(this.tickTimer);
      this.tickTimer = -1;
    }
  }

  /**
   * 起一段属性补间。
   *
   * `delay` / `duration` 在这里统一乘 `TIME_SCALE` —— 时间轴的压缩点只有这一处，
   * 上面那些常数保持与原稿 / `_draw.json` 一致，方便对照预览页调试。
   */
  /** 速览模式的时间缩放（1 = 原速） */
  private k(): number {
    return this.quick ? 0.45 : 1;
  }

  private anime(o: AnimeOpts, apply: () => void): void {
    this.getUIContext().animateTo({
      delay: S.at(o.delay * this.k()),
      duration: S.at(o.duration * this.k()),
      curve: o.curve,
      expectedFrameRateRange: { min: 60, max: 120, expected: 120 },
      onFinish: () => {
        if (o.onEnd !== undefined) {
          o.onEnd();
        }
      }
    }, apply);
  }

  private span(r: number[]): number {
    return r[1] - r[0];
  }

  /* ------------------------------------------------------------------ */
  /*  Canvas：四笔的渐变描边                                             */
  /* ------------------------------------------------------------------ */

  /** 画一帧。进度按毫秒线性换算 —— 四笔本来都是 Linear，不需要缓动求值 */
  private paint(): void {
    if (!this.ready || this.grad === null) {
      return;
    }
    const c: CanvasRenderingContext2D = this.ctx;
    const k: number = this.k();
    const elapsed: number = Date.now() - this.t0;
    c.clearRect(0, 0, S.MARK_W, S.MARK_H);
    c.lineWidth = LP.STROKE_W;
    c.lineCap = 'round';
    c.lineJoin = 'round';
    c.strokeStyle = this.grad;
    for (let i: number = 0; i < this.pens.length; i++) {
      const from: number = S.at(this.segs[i][0] * k);
      const dur: number = S.at(this.span(this.segs[i]) * k);
      let p: number = dur <= 0 ? 1 : (elapsed - from) / dur;
      p = p < 0 ? 0 : (p > 1 ? 1 : p);
      if (p <= 0) {
        continue;
      }
      const len: number = this.lens[i];
      c.setLineDash([len, len]);
      c.lineDashOffset = len * (1 - p);
      c.stroke(this.pens[i]);
    }
  }

  private tick(): void {
    if (!this.alive) {
      return;
    }
    this.paint();
    if (Date.now() - this.t0 >= this.strokeEndMs) {
      // 收尾再画一次，保证最后一笔是 p = 1 的完整形态
      this.paint();
      this.ticking = false;
      return;
    }
    this.tickTimer = setTimeout(() => {
      this.tick();
    }, TICK_MS);
  }

  /** Canvas 就绪后补启绘制（play() 可能先于 onReady 执行） */
  private startTick(): void {
    if (!this.ready || this.ticking || !this.alive) {
      return;
    }
    this.ticking = true;
    this.tick();
  }

  private play(): void {
    if (this.started) {
      return;
    }
    this.started = true;
    this.t0 = Date.now();
    this.strokeEndMs = S.at(this.segs[3][1] * this.k());
    this.startTick();

    /* ---------- ① 蛇杖装配：杖头定基准 → 双翼张开 → 杖身沉降 ---------- */
    this.anime({ delay: S.KNOB[0], duration: this.span(S.KNOB), curve: EASE_SETTLE }, () => {
      this.knobO = 1;
      this.knobS = 1;
    });
    this.anime({ delay: S.WING[0], duration: this.span(S.WING), curve: EASE_SETTLE }, () => {
      this.wingO = 1;
      this.wingS = 1;
    });
    this.anime({ delay: S.STEM[0], duration: this.span(S.STEM), curve: EASE_SMOOTH }, () => {
      this.stemO = 1;
      this.stemY = 0;
    });

    /* ---------- ② 落款 ---------- */
    this.anime({ delay: S.WORD[0], duration: this.span(S.WORD), curve: EASE_SMOOTH }, () => {
      this.wordO = 1;
      this.wordY = 0;
    });

    /* ---------- ③ 落定（最后一段，结束即为「写完了」） ---------- */
    this.anime({
      delay: S.FINAL[0], duration: this.span(S.FINAL), curve: EASE_SMOOTH,
      onEnd: () => {
        if (this.alive) {
          this.onDone();
        }
      }
    }, () => {
      this.lockupS = 1;
    });
  }

  build() {
    Column() {
      Stack({ alignContent: Alignment.TopStart }) {
        /* ---- 四笔：Canvas 渐变描边（书写主体） ---- */
        Canvas(this.ctx)
          .width(S.MARK_W)
          .height(S.MARK_H)
          .onReady(() => {
            this.grad = this.ctx.createLinearGradient(0, 0, 0, S.MARK_H);
            this.grad.addColorStop(0, S.GRAD_TOP);
            this.grad.addColorStop(1, S.GRAD_BOTTOM);
            this.pens = [buildPath(LP.N[0]), buildPath(LP.N[1]),
              buildPath(LP.M[0]), buildPath(LP.M[1])];
            this.ready = true;
            this.startTick();
          })

        /* ---- 杖身（含双蛇与杖尖）---- */
        Image(S.RES_STEM)
          .width(LP.CAD_STEM_BOX[2])
          .height(LP.CAD_STEM_BOX[3])
          .position({ x: LP.CAD_STEM_BOX[0], y: LP.CAD_STEM_BOX[1] })
          .objectFit(ImageFit.Fill)
          .syncLoad(true)
          .draggable(false)
          .opacity(this.stemO)
          .translate({ y: this.stemY })

        /* ---- 双翼：以杖轴为轴向外展开 ---- */
        Image(S.RES_WING)
          .width(LP.CAD_WING_BOX[2])
          .height(LP.CAD_WING_BOX[3])
          .position({ x: LP.CAD_WING_BOX[0], y: LP.CAD_WING_BOX[1] })
          .objectFit(ImageFit.Fill)
          .syncLoad(true)
          .draggable(false)
          .opacity(this.wingO)
          .scale({ x: this.wingS, y: 1 })

        /* ---- 杖头 ---- */
        Image(S.RES_KNOB)
          .width(LP.CAD_KNOB_BOX[2])
          .height(LP.CAD_KNOB_BOX[3])
          .position({ x: LP.CAD_KNOB_BOX[0], y: LP.CAD_KNOB_BOX[1] })
          .objectFit(ImageFit.Fill)
          .syncLoad(true)
          .draggable(false)
          .opacity(this.knobO)
          .scale({ x: this.knobS, y: this.knobS })
      }
      .width(S.MARK_W)
      .height(S.MARK_H)

      /* ---- 落款 ---- */
      Image(S.RES_WORD)
        .width(S.WORD_W)
        .aspectRatio(S.WORD_RATIO)
        .objectFit(ImageFit.Contain)
        .interpolation(ImageInterpolation.High)
        .syncLoad(true)
        .draggable(false)
        .margin({ top: S.WORD_GAP })
        .opacity(this.wordO)
        .translate({ y: this.wordY })
    }
    .translate({ y: S.LOCKUP_OFFSET_Y })
    .scale({ x: this.lockupS, y: this.lockupS })
    .onAppear(() => {
      // ⚠ 不能在 aboutToAppear 里起播：首帧未布局，属性变化与初始值会被合并成一次提交，
      //   入场动画直接被吞（画面瞬间到位）。onAppear 时节点已挂载、即将首绘，
      //   初始值能被真实画出来，补间才有起点。
      this.play();
    })
  }
}
