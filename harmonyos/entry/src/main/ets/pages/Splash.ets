/**
 * Splash 启动页。
 *
 * ── 视觉（2026-11-05 换稿）──
 * 整页纯白，视觉主体只有一枚徽记：字母由自身骨架线逐笔写出，蛇杖由自身部件装配，
 * 四笔直接上品牌竖向渐变（Canvas 描边），写完即结束 —— 不再有「最后整枚图标浮现」那一段。
 * 动效实现在 `view/splash/LogoDraw.ets`，路径数据在 `LogoPaths.ets`（由徽记位图矢量化生成，勿手改）。
 *
 * ⚠ 纯白**不跟随深色模式**：系统启动窗口背景色是静态资源，若这里按主题变黑，
 *   冷启动会先出现一帧系统白底再跳成深色启动页，比纯白更刺眼；而且徽记的渐变
 *   末端 `#08257A` 在深色底上几乎不可见。
 *
 * ── 三条设计红线（改前必读）──
 *  1. **不做假等待，也不被网络阻塞**。旧版曾固定 `setTimeout(2000)` 硬等，用户盯着
 *     死画面而初始化一点没走。现在跳转时机 = 「动效走完」+ 最多 420ms 的宽限，
 *     宽限只为等一个**马上就要好**的会话恢复，超时就走。
 *  2. **会话预热塞进动效里**。`SessionWarmup` 是单飞的，这里发起后 Index 拿到同一个
 *     Promise，等于把 CAS 桥接（实测 1~3s）的一部分藏进了这段动画。成功即顺手
 *     `refreshAll()`（走数据 TTL，新鲜时几乎零成本），首页首屏数据到位时间明显提前。
 *  3. **任何异常都必须仍然进 Index**，绝不能让用户卡在启动页（见 guardTimer）。
 */
import { router, curves, display } from '@kit.ArkUI';
import { T } from '../common/I18n';
import { SessionWarmup } from '../common/SessionWarmup';
import { SecureCred } from '../common/SecureCred';
import { DataStore } from '../common/DataStore';
import { JwApi } from '../api/JwApi';
import { SplashSpec as S } from '../view/splash/SplashSpec';
import { LogoDraw } from '../view/splash/LogoDraw';

@Entry
@Component
struct Splash {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 主跳转定时器 id */
  private timer: number = 0;
  /** 宽限定时器 id */
  private graceTimer: number = 0;
  /** 硬兜底定时器 id */
  private guardTimer: number = 0;
  /** 是否已跳转（多条路径防重入） */
  private navigated: boolean = false;
  /** 会话恢复是否已有结果（只用于决定要不要吃那 420ms 宽限） */
  private initReady: boolean = false;

  /** 底部免责说明：晚于徽记落定淡入，不抢主体 */
  @State footAlpha: number = 0;

  /**
   * 徽记整体缩放（按屏幕尺寸自适应）。
   *
   * 徽记本体是固定 212vp 宽的矢量：手机竖屏占屏宽 50~60% 正合适，但平板 / 2in1
   * 上只占 10~17%，视觉权重掉到几乎看不见。这里按**短边**换算一个系数，
   * 手机基本维持原样，大屏等比放大。
   *
   * ⚠ 只缩放外层容器，**不动 `MARK_W`**：`LogoPaths` 里的坐标是按 212vp 预缩放的，
   *   改它会让路径与蛇杖位图的定位框脱节。
   */
  @State fitS: number = 1;
  /** 状态栏 / 手势条实际高度（vp）：`expandSafeArea` 后要靠它把内容拉回安全区 */
  @State topPad: number = 0;
  @State bottomPad: number = 0;

  /**
   * 「刚用过」窗口：距上次离开不超过这个时长 → 播速览动效（0.45 倍时长）。
   *
   * 十分钟这个数不是拍的：南依助手的真实使用节奏是「上课前看一眼教室、下课前看一眼
   * 有没有调课」，两次打开往往只隔几分钟。这种情况下用户要的是**信息**，不是品牌动画。
   */
  private static readonly QUICK_WINDOW_MS: number = 10 * 60 * 1000;
  /** 速览模式的时间缩放，与 `LogoDraw.k()` 必须同值（两边各自算总时长，串了会跳早/跳晚） */
  private static readonly QUICK_K: number = 0.45;
  /**
   * 会话恢复宽限：动效走完时恢复还没回，再等这么久。
   * 只等「马上就要好」的那一档；CAS 桥接要 3s 的情况不该让用户看着静止的徽记干等。
   */
  private static readonly GRACE_MS: number = 420;
  /**
   * 硬兜底（原速 / 速览）。
   * 速览模式下总时长本来就短，兜底跟着收紧 —— 否则动画早完了却还要多站 1 秒多。
   */
  private static readonly MAX_WAIT_MS: number = 2600;
  private static readonly MAX_WAIT_QUICK_MS: number = 1600;

  /** 本次是否走速览动效（见 QUICK_WINDOW_MS） */
  private quick: boolean = false;
  /** 动效走完的时间点（ms）。`S.FINAL[1]`（显影结束）+ 一点静态停留，别让完成态一闪而过 */
  private animDoneMs: number = 0;

  aboutToAppear(): void {
    this.quick = Splash.isQuickStart();
    this.initFit();
    const hold: number = this.quick ? 80 : 140;
    this.animDoneMs = S.at(S.FINAL[1] * (this.quick ? Splash.QUICK_K : 1)) + hold;
    this.scheduleExit();
    // 硬兜底：动效或恢复万一挂死，这条保证用户不会停在启动页
    this.guardTimer = setTimeout(() => {
      this.goMain();
    }, this.quick ? Splash.MAX_WAIT_QUICK_MS : Splash.MAX_WAIT_MS);
  }

  /**
   * 按短边换算徽记缩放，并读取避让区高度。
   *
   * 短边 400vp 作为「标准手机」基准：360~420vp 的手机落在 0.9~1.05，几乎原样；
   * 平板 / 2in1 放大到 1.75 封顶（再大就失去「一枚印章」的比例感）。
   * `onAreaChange` 之后还会用真实容器尺寸校正一次（2in1 自由缩放要跟着变）。
   */
  private initFit(): void {
    try {
      const d = display.getDefaultDisplaySync();
      const w: number = this.getUIContext().px2vp(d.width);
      const h: number = this.getUIContext().px2vp(d.height);
      this.fitS = Splash.fitOf(w, h);
    } catch (e) {
      this.fitS = 1;
    }
    try {
      const topPx: number = AppStorage.get<number>('topInsetPx') ?? 0;
      const botPx: number = AppStorage.get<number>('bottomInsetPx') ?? 0;
      this.topPad = this.getUIContext().px2vp(topPx);
      this.bottomPad = this.getUIContext().px2vp(botPx);
    } catch (e) {
      this.topPad = 0;
      this.bottomPad = 0;
    }
  }

  /** 短边 → 缩放系数（0.9 ~ 1.75） */
  private static fitOf(w: number, h: number): number {
    const short: number = w < h ? w : h;
    if (!(short > 0)) {
      return 1;
    }
    let s: number = short / 400;
    if (s < 0.9) {
      s = 0.9;
    }
    if (s > 1.75) {
      s = 1.75;
    }
    return s;
  }

  /**
   * 是否「十分钟内刚用过」。
   *
   * ⚠ 读不到 / 解析不出来一律当作**没有**刚用过（播完整动效）：
   *   动效本身是品牌资产，宁可多看一次，也不要因为一次读盘异常让首次安装的用户
   *   看到一个来去匆匆、什么都没看清的启动页。
   */
  private static isQuickStart(): boolean {
    try {
      const raw: string = DataStore.get(DataStore.KEY_LAST_ACTIVE);
      if (raw.length === 0) {
        return false;
      }
      const t: number = Number.parseInt(raw, 10);
      if (Number.isNaN(t) || t <= 0) {
        return false;
      }
      const gap: number = Date.now() - t;
      // gap < 0：系统时间被回拨，别当成"刚用过"
      return gap >= 0 && gap < Splash.QUICK_WINDOW_MS;
    } catch (e) {
      return false;
    }
  }

  aboutToDisappear(): void {
    clearTimeout(this.timer);
    clearTimeout(this.graceTimer);
    clearTimeout(this.guardTimer);
  }

  /**
   * 启动页期间吞掉返回键。
   *
   * Splash 是 `@Entry`，此处返回 true 才会被系统采纳。不写的话，用户在启动那一秒里
   * 误按返回会**直接退出应用**，下一帧却又准备跳 Index —— 表现为「点开就闪退」。
   */
  onBackPress(): boolean {
    return true;
  }

  /**
   * 页面转场。
   *
   * 本页进来时不播任何转场（冷启动的第一帧就是系统启动窗口的白底，无缝接上）；
   * 退出时用 200ms 淡出，与 Index 的淡入叠成一次交叉淡化 —— 徽记就"化"进了首页，
   * 而不是被一次生硬的页面切换切走。
   */
  pageTransition() {
    PageTransitionEnter({ duration: 0, curve: Curve.Linear }).opacity(0)
    PageTransitionExit({ duration: 200, curve: Curve.EaseOut }).opacity(0)
  }

  /** 排程：动效走完 → 看会话恢复有没有结果 → 走或宽限一会儿 */
  private scheduleExit(): void {
    this.timer = setTimeout(() => {
      this.tryExit();
    }, this.animDoneMs);
  }

  private tryExit(): void {
    if (this.navigated) {
      return;
    }
    if (this.initReady) {
      this.goMain();
      return;
    }
    // 恢复还没回：给一小段宽限。这段里徽记已经是完成态，用户看到的是"名牌"而不是空等
    this.graceTimer = setTimeout(() => {
      this.goMain();
    }, Splash.GRACE_MS);
  }

  /**
   * 会话预热 + 首屏数据预取。
   *
   * ⚠ **不 await**：启动页是过渡页，绝不能被网络拖住。
   * ⚠ 手动重登模式 / 浏览模式的判断在 SessionWarmup 内部（它会给 source='manual'/'mock'
   *   直接返回），所以这里可以无条件调用 —— 但 `shouldPrewarm()` 那层仍要拦一次：
   *   无缓存资料的用户会被 Index 送去网页登录，那边自己会发登录请求，这里再并行跑一次
   *   就是两次并发登录，教务侧会触发风控。
   */
  private prewarm(): void {
    // ⚠⚠ 凭据预热必须**先于** Index 挂载：`pages/Index.aboutToAppear` 是同步的，
    //   它会用 `SecureCred.pwdSync()` 判「本机有没有保存的账号密码」。密码存在系统
    //   密钥库里（`asset` 只有 Promise API），prime 没跑完时 pwdSync 拿不到值，
    //   Index 就会把"有凭据"判成"没凭据" → 冷启动每次都掉回手动登录页。
    //   所以两条分支都要等 prime 落地后才置 initReady（prime 自身不抛，最多几毫秒）。
    if (!SessionWarmup.shouldPrewarm()) {
      // 没有可恢复的凭据：不预热，但要等密码读出内存后才算"恢复已有结果"
      SecureCred.ready().then((): void => {
        this.initReady = true;
      });
      return;
    }
    SessionWarmup.startAndMark()
      .then((ok: boolean) => {
        this.initReady = true;
        if (ok) {
          // 会话已可用 → 立刻把首屏数据拉起来（内部有 2s 节流与数据 TTL，
          // Index 那边随后再调一次会被节流吞掉，不会重复请求）
          JwApi.refreshAll().catch((): void => {
          });
        }
      })
      .catch((): void => {
        this.initReady = true;
      });
  }

  private goMain(): void {
    if (this.navigated) {
      return;
    }
    this.navigated = true;
    clearTimeout(this.timer);
    clearTimeout(this.graceTimer);
    clearTimeout(this.guardTimer);
    // replaceUrl：Splash 从路由栈销毁，返回键不回启动页
    router.replaceUrl({ url: 'pages/Index' }).catch((): void => {
      // 路由失败（极少数时序问题）再补一次，避免白屏
      router.pushUrl({ url: 'pages/Index' }).catch((): void => {
      });
    });
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // ── 徽记书写动效 ──
      // 外层只负责按屏幕尺寸缩放；`lockupS` 的微落定在 LogoDraw 内部，两者相乘
      Column() {
        LogoDraw({
          quick: this.quick,
          onDone: () => {
            // 动效自己报告"写完了"。正常路径由 scheduleExit 的定时器推进，
            // 这里只在定时器被系统节流（后台/低电量）时兜一下，保证不会停在完成态。
            if (!this.navigated && this.initReady) {
              this.goMain();
            }
          }
        })
      }
      .scale({ x: this.fitS, y: this.fitS })

      // ── 底部：免责说明（与首页「非官方客户端」口径一致，晚一点淡入）──
      Column() {
        Text(T('非官方客户端 · 数据来自学校官网'))
          .fontSize(10)
          .fontColor('#9AA3AE')
          .opacity(this.footAlpha)
      }
      .width('100%')
      .height('100%')
      .padding({ bottom: 40 })
      .justifyContent(FlexAlign.End)
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(S.BG)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    // 背景仍铺满整屏（expandSafeArea + backgroundColor），内容按避让区缩回安全区：
    // 否则 100% 高度把状态栏和手势条也算了进去，而两者并不等高，徽记会偏下 5vp 左右。
    .padding({ top: this.topPad, bottom: this.bottomPad })
    .onAreaChange((_old: Area, now: Area) => {
      // 2in1 自由缩放窗口时，display 尺寸不会变，只有这里能拿到真实的容器尺寸。
      // ⚠ Area 的 width/height 声明为 Length，运行时可能是 number 也可能是 "360.00vp"
      //   这样的字符串 —— 统一走 parseFloat，两种形态都能拿到数值。
      const w: number = Number.parseFloat(`${now.width}`);
      const h: number = Number.parseFloat(`${now.height}`);
      if (w > 0 && h > 0) {
        const s: number = Splash.fitOf(w, h);
        if (Math.abs(s - this.fitS) > 0.001) {
          this.fitS = s;
        }
      }
    })
    .onAppear(() => {
      // 预热放在 onAppear：此时 Ability 已就绪、DataStore 可读，
      // 且不会与首帧渲染抢同一轮宏任务。
      this.prewarm();
      this.getUIContext().animateTo({ duration: 320, curve: curves.cubicBezierCurve(0.2, 0, 0, 1),
        delay: S.at(660 * (this.quick ? Splash.QUICK_K : 1)) }, () => {
        this.footAlpha = 1;
      });
    })
  }
}
