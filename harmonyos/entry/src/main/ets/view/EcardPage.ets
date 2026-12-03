/**
 * 一卡通（二级页）—— 余额 + 当日流水 + 历史流水，**只读**。
 *
 * 数据来源：`yktcx.njmu.edu.cn`（2011 老查询系统，GBK，表单 POST，算术验证码）→ `api/EcardApi.ets`
 *
 * ── 与图书馆页的关键差别 ──
 *   图书馆复用统一认证登录态（7 天无感），本页**做不到**：老系统只认自己的 JSESSIONID，
 *   登录必须人工答一道算术验证码（`8 + 壹 = ?`）。所以「登录卡」是常驻的一等公民，不是异常兜底：
 *   · 首次进页面、会话过期、用户清缓存 —— 三种情况都落到同一张登录卡；
 *   · 会话失效时**不清空已显示的余额**，只在顶部挂一条黄条 + 下方给登录卡
 *     （让人还能看到上次的余额，而不是整页变白）。
 *
 * ── 金额口径 ──
 *   接口给「元」字符串（`-0.40`），`EcardApi` 里统一转成**分**（整数），本页只做格式化。
 */

import { EcardApi, EcardCaptcha, ECARD_FEN_NA, EcardLoginError } from '../api/EcardApi';
import { JwApi } from '../api/JwApi';
import { SessionExpiredError } from '../api/HttpClient';
import { AppState } from '../common/AppState';
import { CacheTtl } from '../common/CacheTtl';
import { Const } from '../common/Constants';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperTone } from '../common/WallpaperTone';
import { Anim } from '../common/Anim';
import { Immersive } from './common/Immersive';
import { BackButton } from './common/BackButton';
import { WallpaperFill } from './common/WallpaperFill';
import { MaterialCard } from './common/MaterialCard';
import { MaterialCardLayer } from './common/MaterialCarrier';
import { materialActive } from '../common/SystemMaterial';
import { EmptyTip } from './common/UiKit';
import { OfflineBar } from './common/OfflineBar';
import { EcardAccount, EcardBundle, EcardHistPage, EcardTxn } from '../model/EcardModels';
import { LogStore } from '../common/LogStore';
import { SensitiveText } from '../common/PrivacyShield';
import { T } from '../common/I18n';
import { NetState } from '../common/NetState';
import { Interact } from './common/Interact';
import { ImmersiveShift } from './common/ImmersiveShift';
import { DeviceForm } from '../common/DeviceForm';
import { NavImmersive } from '../common/NavImmersive';

const SEG_TODAY: number = 0;
const SEG_HIST: number = 1;
/** 「加载更早」一次最多保留多少条（防止反复往前拉把内存拉爆） */
const HIST_MAX: number = 300;

@Component
export struct EcardPage {
  // ── 订阅键 ──
  // langRev / grayTick / uiSizeClass 这三个即使不当场用也**必须声明**：
  // 少了 langRev 切语言标题不换，少了 grayTick 灰字设置不生效，少了 uiSizeClass 拖窗口不限宽。
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  @StorageProp('glassStrength') glassStrength: number = 70;
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('subtitleColor') subtitleColor: string = '';
  // 不订阅 ecardRev：本页就是它的唯一写入方，订阅会自己触发自己（其余页面才需要它）

  // ── 页面状态 ──
  /** 敏感数值打码开关版本号（订阅它，余额才会跟着开关刷新） */
  @StorageProp('privacyRev') privacyRev: number = 0;

  @State loading: boolean = true;
  /** 网络状态：无网时给离线提示条，并在恢复网络时自动重拉一次（见 onNetBack） */
  @StorageProp('netOnline') @Watch('onNetBack') netOnline: boolean = true;
  @State refreshing: boolean = false;
  /** 需要登录（首次进入 / 会话过期 / 登录失败后） */
  @State needLogin: boolean = false;
  @State bundle: EcardBundle | null = null;
  @State seg: number = SEG_TODAY;
  @State errorMsg: string = '';
  /** 失败原文（9fp 灰字，便于用户截图上报） */
  @State diagMsg: string = '';
  @State loadingMore: boolean = false;

  // ── 登录表单 ──
  @State stuNo: string = '';
  @State pwd: string = '';
  @State captchaInput: string = '';
  @State captchaB64: string = '';
  @State captchaMime: string = 'image/jpeg';
  @State captchaBusy: boolean = false;
  @State loginBusy: boolean = false;
  @State loginError: string = '';
  @State rememberPwd: boolean = false;
  @State showPwd: boolean = false;

  private busy: boolean = false;
  /**
   * 验证码请求代次。
   *
   * 换图有两个入口（点图 / 登录失败后自动换），点得快时会并发两次请求，
   * 而两次响应到达顺序不确定 —— 旧请求晚到就会把新图覆盖成旧图。
   * 结果是屏幕上那张图和服务端记的答案是两回事，用户「算对了还是被判错」。
   * 只让最后一次请求写状态即可根除（不是重试问题，是竞态）。
   */
  private captchaSeq: number = 0;

  aboutToAppear(): void {
    this.stuNo = EcardApi.savedStuNo();
    const saved: string = EcardApi.savedPwd();
    this.pwd = saved;
    this.rememberPwd = saved.length > 0;

    const cached: EcardBundle | null = EcardApi.loadCached();
    if (cached !== null) {
      this.bundle = cached;
      this.loading = false;
    }
    // 功能浏览模式：直接铺演示数据，不去走必然被拦的真实链路，
    // 也不要弹登录卡 —— 浏览模式本来就没有账号，弹卡等于把页面变成登录页。
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      this.bundle = EcardApi.mockBundle();
      this.needLogin = false;
      this.loading = false;
      this.busy = false;
      this.refreshing = false;
      return;
    }
    // 用 isLoggedIn 而不是 hasSession：验证码那一步也会下发匿名 JSESSIONID，
    // 只看「罐子非空」会在没登录的情况下直接去拉数据（必然 302 → 弹「加载失败」）
    if (!EcardApi.isLoggedIn()) {
      // 没有登录态就不必去试接口：直接亮登录卡，省一次必然 302 的请求
      this.needLogin = true;
      this.loading = false;
      // 离线时不要取验证码：那是一次必然失败的请求，只会在登录卡上多挂一行红字。
      // 有缓存的话下面的流水照常显示（见 build 里的注释），恢复网络后点「刷新」再取。
      if (this.netOnline) {
        this.loadCaptcha();
      }
      return;
    }
    // force=false：缓存仍在 TTL 内就跳过请求（见 refresh 的注释）
    this.refresh(false);
  }

  // ─────────────────────────── 数据 ───────────────────────────

  private weight(bold: boolean): FontWeight {
    return this.fwMode === 'follow'
      ? (bold ? FontWeight.Bold : FontWeight.Medium)
      : AppearanceStore.fontWeight(bold ? FontWeight.Bold : FontWeight.Medium);
  }

  private async refresh(force: boolean = true): Promise<void> {
    if (this.busy) {
      return;
    }
    // 进页面（aboutToAppear）传 force=false：缓存还新鲜就直接用，不再打一遍一卡通接口。
    // 余额/当日流水属于"看一眼就走"的数据，反复进出页面时每次都发请求毫无意义
    // （而且一卡通登录态比教务更脆，请求越勤越容易被踢）。手动下拉/点刷新/登录成功后传 true。
    if (!force && this.bundle !== null && this.bundle.at > 0
      && Date.now() - this.bundle.at < CacheTtl.NORMAL_MS) {
      this.loading = false;
      this.refreshing = false;
      return;
    }
    this.busy = true;
    this.errorMsg = '';
    this.diagMsg = '';
    try {
      const b: EcardBundle = await EcardApi.loadAll();
      this.bundle = b;
      this.needLogin = false;
      this.loginError = '';
    } catch (e) {
      const msg: string = (e as Error).message ?? '';
      this.diagMsg = msg;
      if (e instanceof SessionExpiredError) {
        // 会话失效：余额保留（不清 bundle），只在顶部挂黄条 + 下方给登录卡
        this.needLogin = true;
        this.loginError = '';
        this.loadCaptcha();
      } else {
        this.errorMsg = msg.length > 0 ? msg : T('一卡通加载失败');
      }
      LogStore.log('一卡通', '刷新', '失败', LogStore.errorOf(e as Object));
    } finally {
      this.busy = false;
      this.loading = false;
      this.refreshing = false;
    }
  }

  private onRefresh(): void {
    this.refreshing = true;
    this.refresh();
  }

  /**
   * 离线提示条的第二行。
   *
   * ⚠ 不能用 `NetState.cacheAgeDetail(['ecard_cache_v1'], ...)`：一卡通缓存是用
   * `DataStore.put` 写的，**没有分键时间戳**（只有 `cacheJSON` 才写戳），那边会永远返回
   * "从没同步过"。一卡通自己把落盘时刻记在 `EcardBundle.at` 里，这里用它。
   */
  private offlineDetail(): string {
    const b: EcardBundle | null = this.bundle;
    if (b === null || b.at <= 0) {
      return T('本机还没有成功同步过{0}', T('一卡通'));
    }
    return T('数据更新于 {0}', NetState.ageLabel(Date.now() - b.at));
  }

  /** 网络恢复：重跑 refresh()（内部有 NORMAL_MS 节流，缓存还新时不会重复打接口） */
  private onNetBack(): void {
    if (!this.netOnline) {
      return;
    }
    this.refresh();
  }

  /** 「加载更早」：老系统按时间窗查，不是翻页，所以每次都要重跑完整 4 跳链 */
  private async loadEarlier(): Promise<void> {
    // 先取一份局部引用：`this.bundle` 是属性，跨 await 之后 TS 的空值收窄会失效
    const cur: EcardBundle | null = this.bundle;
    if (this.loadingMore || cur === null) {
      return;
    }
    this.loadingMore = true;
    try {
      const page: EcardHistPage = await EcardApi.loadEarlier(cur);
      const seen: Map<string, boolean> = new Map();
      const merged: EcardTxn[] = [];
      for (let i: number = 0; i < page.items.length; i++) {
        if (!seen.has(page.items[i].key)) {
          seen.set(page.items[i].key, true);
          merged.push(page.items[i]);
        }
      }
      for (let i: number = 0; i < cur.hist.length; i++) {
        const t: EcardTxn = cur.hist[i];
        if (!seen.has(t.key)) {
          seen.set(t.key, true);
          merged.push(t);
        }
      }
      // 整包重建再赋值：@State 对「对象属性的原地修改」观察不可靠，赋值最稳
      const next: EcardBundle = {
        schema: cur.schema,
        at: cur.at,
        balance: cur.balance,
        today: cur.today,
        hist: merged.length > HIST_MAX ? merged.slice(0, HIST_MAX) : merged,
        histStart: page.start,
        histEnd: cur.histEnd,
        // 这一段是「加载更早」追加成功：把之前那条历史失败标记清掉
        histError: ''
      };
      EcardApi.saveCache(next);
      this.bundle = next;
    } catch (e) {
      if (e instanceof SessionExpiredError) {
        this.needLogin = true;
        this.loadCaptcha();
      } else {
        this.errorMsg = (e as Error).message ?? T('一卡通加载失败');
      }
    } finally {
      this.loadingMore = false;
    }
  }

  /**
   * 取（换）一张验证码。
   *
   * @param fresh 强制重建服务端会话。登录被判错后必须传 true —— 老系统在那之后
   *   会话半失效，沿用旧会话取到的新图与答案不对应，越输越错。
   */
  private loadCaptcha(fresh: boolean = false): void {
    // 连点换图：正在取图就忽略这次点击（不该为一个手势发两次请求）。
    // 但 `fresh` 例外 —— 它是登录失败后的强制换图，此刻必须发出新请求，
    // 否则「刚点过换图 → 立刻点登录 → 登录失败」会沿用那张已作废的图，接着再错一次。
    if (this.captchaBusy && !fresh) {
      return;
    }
    this.captchaBusy = true;
    this.captchaInput = '';
    this.captchaB64 = '';
    // 代次守卫：只有最后发起的这一次允许写状态（并发换图时旧响应会晚到）
    const seq: number = ++this.captchaSeq;
    EcardApi.fetchCaptcha(fresh).then((c: EcardCaptcha) => {
      if (seq !== this.captchaSeq) {
        return;
      }
      this.captchaB64 = c.b64;
      this.captchaMime = c.mime;
      this.captchaBusy = false;
    }).catch((e: Object) => {
      if (seq !== this.captchaSeq) {
        return;
      }
      this.captchaBusy = false;
      this.loginError = (e as Error).message ?? T('验证码获取失败，请点击重试');
      LogStore.log('一卡通', '验证码', '失败', LogStore.errorOf(e as Object));
    });
  }

  /** 答案可能是负数：± 按钮负责补/去负号（数字键盘本身没有负号键） */
  private toggleCaptchaSign(): void {
    const v: string = this.captchaInput;
    if (v.startsWith('-')) {
      this.captchaInput = v.substring(1);
    } else {
      // -0 之类无意义形态不拦：提交前统一归一化，用户看到的永远是他自己敲的内容
      this.captchaInput = `-${v}`;
    }
  }

  private doLogin(): void {
    if (this.loginBusy) {
      return;
    }
    const ans: string = this.captchaInput.trim();
    if (this.stuNo.length === 0 || this.pwd.length !== 6 || ans.length === 0) {
      this.loginError = this.pwd.length !== 6
        ? T('查询密码必须是 6 位数字')
        : T('请填写学号、查询密码与验证码');
      return;
    }
    // 只接受整数（可带负号）：`-` 单独一个、夹杂字母都会让服务端直接判「验证码错误」，
    // 提前拦下来比白跑一次请求、白刷一张图划算（刷图还会覆盖服务端答案）。
    if (!/^-?\d{1,3}$/.test(ans)) {
      this.loginError = T('验证码请填整数（答案是负数时先点「±」）');
      return;
    }
    this.loginBusy = true;
    this.loginError = '';
    EcardApi.login(this.stuNo, this.pwd, ans).then(() => {
      EcardApi.rememberPwd(this.rememberPwd ? this.pwd : '');
      this.loginBusy = false;
      this.loading = true;
      this.refresh();
    }).catch((e: Object) => {
      this.loginBusy = false;
      if (e instanceof EcardLoginError) {
        // 登录失败不是会话失效：留在登录卡，换一张新验证码即可
        this.loginError = (e as Error).message;
      } else {
        this.loginError = (e as Error).message ?? T('登录失败，请检查学号与查询密码');
      }
      // fresh = true：失败后必须重开会话再取图。这一条是「验证码怎么输都错」的根治点
      this.loadCaptcha(true);
      LogStore.log('一卡通', '登录', '失败', LogStore.errorOf(e as Object));
    });
  }

  /** 兜底出口：网页版（明文 HTTP 被系统拦、或校园网外访问时用） */
  private openWeb(): void {
    AppState.webUrl = Const.ECARD_BASE_URL;
    AppState.webTitle = T('一卡通');
    AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
  }

  private contentCap(): Length {
    // 必须真读一次 this.uiSizeClass：DeviceForm 的静态值不在响应式依赖图里，
    // 只调 contentMaxWidth() 的话，拖动窗口改档位后本页不会重排。
    const s: string = this.uiSizeClass;
    const cap: number = DeviceForm.contentMaxWidth();
    return cap > 0 ? cap : '100%';
  }

  // ─────────────────────────── 顶栏 ───────────────────────────

  @Builder
  header() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column()
        .width('100%')
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .linearGradient({ angle: 180, colors: Theme.barGradient(this.themeColor, this.barStyle) })
        .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
      Row() {
        BackButton({
          onBack: () => {
            AppState.stack.pop();
          }
        })
        Column() {
          Text(T('一卡通'))
            .fontSize(20)
            .fontWeight(this.weight(true))
            .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .height(28)
            .lineHeight(28)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.subtitleText())
            .fontSize(11)
            .fontColor(this.subtitleColor.length > 0 ? this.subtitleColor
              : WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .height(15)
            .margin({ top: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 6 })
        .layoutWeight(1)

        if (this.loading) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
        } else if (!this.needLogin) {
          Text(T('刷新'))
            .fontSize(13)
            .fontColor(this.subtitleColor.length > 0 ? this.subtitleColor
              : WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .border({ width: 1, color: 'rgba(255,255,255,0.5)' })
            .borderRadius(12)
            .onClick(() => {
              this.onRefresh();
            })
            .focusable(true)
            .focusOnTouch(false)
            .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 10, right: 16, bottom: 12, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
      .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
    }
    .width('100%')
  }

  private subtitleText(): string {
    if (this.needLogin) {
      return T('校园卡查询系统');
    }
    const b: EcardBundle | null = this.bundle;
    if (b === null || b.balance === null) {
      return T('校园卡查询系统');
    }
    const no: string = this.stuNo.length > 0 ? this.stuNo : b.balance.cardNo;
    const acc: string = b.balance.accounts.length > 0 ? b.balance.accounts[0].name : '';
    return acc.length > 0 ? `${no} · ${acc}` : no;
  }

  // ─────────────────────────── 骨架 ───────────────────────────

  @Builder
  skelBar(w: string, h: number) {
    Row()
      .width(w)
      .height(h)
      .borderRadius(h / 2)
      .backgroundColor($r('app.color.bg_chip'))
  }

  @Builder
  skelCard() {
    Column() {
      this.skelBar('40%', 14)
      this.skelBar('72%', 30)
      this.skelBar('88%', 10)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius(16)
    .margin({ bottom: 12 })
  }

  // ─────────────────────────── 登录卡 ───────────────────────────

  @Builder
  loginCard() {
    // ⚠ 这里刻意**不用 MaterialCard**，改成「材质承载层 + 内容层」的 Stack 兄弟结构。
    // 原因：MaterialCard 的外壳挂了 onTouch / onClick / clickEffect / hoverEffect，
    // 即便传 cardGlow:false 让流光不再写状态，这些手势依然在参与触摸竞争，
    // 卡内的 TextInput 抢不到输入法焦点 —— 真机表现就是「点密码框不弹键盘」，
    // 或者「刚敲一个字键盘就收起」。登录页 LoginView 早就是这套结构，同一个原因。
    // 以后凡是要放输入框的地方，一律照这个写法，别再套 MaterialCard。
    Stack() {
      // 纯视觉承载层：材质生效时铺在内容之下；不可用时它自己透明，由外壳的底色兜底
      if (materialActive()) {
        MaterialCardLayer({ layerRadius: 16, layerShadow: false })
      }
      Column() {
        Text(this.needLogin && this.bundle !== null ? T('一卡通登录已失效') : T('登录一卡通'))
          .fontSize(16)
          .fontWeight(this.weight(true))
          .fontColor($r('app.color.text_primary'))
        Text(T('查询密码为 6 位数字，与统一认证密码、支付密码都不是同一个'))
          .fontSize(12)
          .lineHeight(18)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
          .margin({ top: 6, bottom: 14 })

        // 学号框内联写（不经 @Builder 传值参数）：@Builder 的值参数是快照，
        // 每次 this.stuNo 变化都会让该 Builder 重建，进而重建 TextInput —— 光标会跳。
        TextInput({ placeholder: T('学号'), text: this.stuNo })
          .type(InputType.Number)
          .height(46)
          .enterKeyType(EnterKeyType.Next)
          .fontSize(15)
          .fontColor(Theme.colorOf(this.themeColor))
          .placeholderFont({ size: 15, weight: FontWeight.Regular })
          .placeholderColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .backgroundColor(this.isDarkMode ? 'rgba(255,255,255,0.10)' : 'rgba(0,0,0,0.04)')
          .borderRadius(12)
          .padding({ left: 14, right: 12 })
          .width('100%')
          .margin({ bottom: 10 })
          // 长度上限交给组件自己：不要在 onChange 里 substring 截断再写回，
          // 那等于「拒收刚敲的字符」，回写的旧值会让光标跳回开头。
          .maxLength(20)
          .onChange((v: string) => {
            this.stuNo = v;
          })

        // 密码框单独写、不经 @Builder 参数：text 必须直接引用响应式 this.pwd，
        // 否则切换明文/密文导致 TextInput 重建时会取到过期快照，把密码清空（LoginView 踩过）。
        Row() {
          TextInput({ placeholder: T('查询密码'), text: this.pwd })
            .type(this.showPwd ? InputType.Normal : InputType.Password)
            .showPasswordIcon(false)
            .height(46)
            .enterKeyType(EnterKeyType.Done)
            .fontSize(15)
            .fontColor(Theme.colorOf(this.themeColor))
            .placeholderFont({ size: 15, weight: FontWeight.Regular })
            .placeholderColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .backgroundColor(Color.Transparent)
            .padding({ left: 14, right: 6 })
            .layoutWeight(1)
            // 6 位由 maxLength 管住（服务端硬限 6 位）；
            // 这里**不能**用 substring 截断回写，否则第 7 次按键会让光标跳回开头，看着像输不进去
            .maxLength(6)
            .onChange((v: string) => {
              this.pwd = v;
            })
          Text(this.showPwd ? T('隐藏') : T('显示'))
            .fontSize(12)
            .fontColor(Theme.colorOf(this.themeColor))
            .padding({ left: 10, right: 14, top: 6, bottom: 6 })
            .onClick(() => {
              this.showPwd = !this.showPwd;
            })
            .focusable(true)
            .focusOnTouch(false)
            .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .backgroundColor(this.isDarkMode ? 'rgba(255,255,255,0.10)' : 'rgba(0,0,0,0.04)')
        .borderRadius(12)
        .margin({ bottom: 10 })

        this.captchaRow()

        // 「记住查询密码」用纯文字开关，不用 Checkbox：
        // 6 位查询密码本来就是弱口令，这里只是省一次手输，做成一整行可点更好按，也少一个组件依赖。
        Row() {
          // 用自绘方形勾选框而不是 '☑/☐' 字形：字形在不同字体下宽高不一致，
          // 且无法跟随主题色描边；这里 18vp 圆角方框与其他控件的圆角语言一致。
          Stack() {
            if (this.rememberPwd) {
              Image($r('app.media.checkmark_sel'))
                .width(12)
                .height(12)
                .fillColor(Color.White)
            }
          }
          .width(18)
          .height(18)
          .borderRadius(5)
          .backgroundColor(this.rememberPwd ? Theme.colorOf(this.themeColor) : Color.Transparent)
          .border({
            width: this.rememberPwd ? 0 : 1.5,
            color: GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))
          })
          Text(T('记住查询密码'))
            .fontSize(12)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .margin({ left: 6 })
          Blank()
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ top: 6, bottom: 6 })
        .margin({ top: 4, bottom: 6 })
        .onClick(() => {
          this.rememberPwd = !this.rememberPwd;
          if (!this.rememberPwd) {
            EcardApi.rememberPwd('');
          }
        })
        .focusable(true)
        .focusOnTouch(false)
        .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))

        if (this.loginError.length > 0) {
          Text(this.loginError)
            .fontSize(12)
            .fontColor($r('app.color.state_danger'))
            .width('100%')
            .margin({ bottom: 10 })
        }

        // 登录按钮：常驻焦点开关（智慧屏上这是本页唯一的入口）
        Row() {
          Text(this.loginBusy ? T('正在登录…') : T('登录并查询'))
            .fontSize(15)
            .fontWeight(this.weight(true))
            .fontColor($r('app.color.brand_on'))
            .textAlign(TextAlign.Center)
            .width('100%')
            .height(46)
            .borderRadius(14)
            .backgroundColor(this.loginBusy ? 'rgba(0,0,0,0.15)' : Theme.colorOf(this.themeColor))
            .onClick(() => {
              if (!this.loginBusy) {
                this.doLogin();
              }
            })
            .focusable(true)
            .focusOnTouch(false)
            .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
        }
        .width('100%')

        Text(T('在网页版中打开'))
          .fontSize(12)
          .fontColor(Theme.colorOf(this.themeColor))
          .margin({ top: 12 })
          .onClick(() => {
            this.openWeb();
          })

        if (this.diagMsg.length > 0) {
          Text(this.diagMsg)
            .fontSize(9)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .width('100%')
            .margin({ top: 10 })
        }
      }
      .width('100%')
      .padding(18)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .borderRadius(16)
    // 材质生效时让出底色（否则底色垫在材质之下会叠出灰感）；关闭光感回落原实色卡
    .backgroundColor(materialActive() ? Color.Transparent
      : GlassMaterial.homeCardBg($r('app.color.bg_card')))
    .backgroundBlurStyle(materialActive() ? BlurStyle.NONE : GlassMaterial.cardBlur())
    .border({ width: GlassMaterial.cardBorderWidth(), color: GlassMaterial.borderColor() })
    .margin({ top: 12, bottom: 12 })
  }

  /** 验证码行：输入框 + 正负号 + 图片（点图片换一张） */
  @Builder
  captchaRow() {
    Row() {
      // ⚠ 这里**不能**用 `InputType.Number`：SDK 明确写着它「Negative numbers and decimals
      //   are not supported」—— 算术题是减法时答案是负数，用户根本没有键可敲，
      //   只能把 3-8 算成 -5 却输不进去 ⇒ 反复被判「验证码错误」。
      //   改用 `PhoneNumber`（允许 digits / + / - / * / #，其余一律不让敲），
      //   既保住了紧凑键盘，又给负号留了入口。
      TextInput({ placeholder: T('答案（可为负）'), text: this.captchaInput })
        .type(InputType.PhoneNumber)
        .height(46)
        .enterKeyType(EnterKeyType.Done)
        .fontSize(15)
        .fontColor(Theme.colorOf(this.themeColor))
        .placeholderFont({ size: 15, weight: FontWeight.Regular })
        .placeholderColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .backgroundColor(Color.Transparent)
        .padding({ left: 14, right: 6 })
        .layoutWeight(1)
        // 答案是 1~3 位（负数多一位负号）：用 maxLength 限制，**不要**在 onChange 里
        // substring 回写（回写旧值会让光标跳回开头，输第 3 位时看着像"打不进字"）
        .maxLength(3)
        .onChange((v: string) => {
          this.captchaInput = v;
        })
        .onSubmit(() => {
          this.doLogin();
        })

      // ± 按钮：数字键盘没有负号键，这个按钮是「负答案」的最后一道保险。
      // 命中区按 40×40 给（视觉上只有一枚 30 高的胶囊），避免窄屏上点不中。
      Row() {
        Text('±')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.colorOf(this.themeColor))
          .width(30)
          .height(30)
          .textAlign(TextAlign.Center)
          .borderRadius(9)
          .backgroundColor(this.isDarkMode ? 'rgba(255,255,255,0.10)' : 'rgba(0,0,0,0.05)')
          .focusable(true)
          .focusOnTouch(false)
          .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
      }
      .width(40)
      .height(40)
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.toggleCaptchaSign();
      })

      if (this.captchaBusy) {
        LoadingProgress()
          .width(20)
          .height(20)
          .color(Theme.colorOf(this.themeColor))
          .margin({ left: 10, right: 14 })
      } else if (this.captchaB64.length > 0) {
        // 用真 mime：服务端响应头里没有 Content-Type，套错前缀（PNG 配 jpeg）会显示不出来
        Image(`data:${this.captchaMime};base64,${this.captchaB64}`)
          .width(88)
          .height(38)
          .borderRadius(8)
          .objectFit(ImageFit.Contain)
          .margin({ left: 10, right: 8 })
          .onClick(() => {
            this.loadCaptcha();
          })
      } else {
        Text(T('点击获取验证码'))
          .fontSize(12)
          .fontColor(Theme.colorOf(this.themeColor))
          .padding({ left: 10, right: 12, top: 8, bottom: 8 })
          .margin({ left: 6, right: 6 })
          .onClick(() => {
            this.loadCaptcha();
          })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.isDarkMode ? 'rgba(255,255,255,0.10)' : 'rgba(0,0,0,0.04)')
    .borderRadius(12)
    .margin({ bottom: 4 })
  }

  // ─────────────────────────── 余额卡 ───────────────────────────

  @Builder
  balanceCard() {
    MaterialCard({
      cardRadius: 18,
      cardPadding: 18,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardMargin: { bottom: 12 }
    }) {
      Column() {
        Row() {
          Text(T('电子账户余额'))
            .fontSize(12)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .layoutWeight(1)
          if (this.bundle !== null) {
            Text(`${T('更新于')} ${EcardApi.updatedText(this.bundle.at)}`)
              .fontSize(10)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          }
        }
        .width('100%')

        Row() {
          // 余额是大字号主数值：开了「敏感数值打码」时打成马赛克色带（见 SensitiveText）
          Text(SensitiveText.masked(EcardApi.yuanText(this.mainFen()), this.privacyRev))
            .fontSize(38)
            .fontWeight(this.weight(true))
            .fontColor(Theme.colorOf(this.themeColor))
            // 38vp 大字必须给更大的模糊半径：3.2 对 20vp 以下够糊，对 38vp 只能糊掉一半笔画
            .blur(SensitiveText.blurOf(this.privacyRev) * 1.8)
            // 只写 maxLines 不写 textOverflow 时超长按 Clip 硬切（金额会被切掉半个数字）
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(T('元'))
            .fontSize(13)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .margin({ left: 4, bottom: 6 })
          Blank()
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)
        .margin({ top: 6 })

        // 其余子账户（本账号实测只有「电子账户」一条，电费/网费子账户未开通）。
        // 直接遍历缓存里的 accounts 引用，不在 ForEach 数据源位置现算新数组。
        if (this.accounts().length > 1) {
          Column() {
            ForEach(this.accounts(), (a: EcardAccount) => {
              Row() {
                Text(a.name.length > 0 ? a.name : a.code)
                  .fontSize(12)
                  .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
                  .layoutWeight(1)
                Text(EcardApi.yuanText(a.balanceFen))
                  .fontSize(12)
                  .fontColor($r('app.color.text_primary'))
              }
              .width('100%')
              .margin({ top: 6 })
            }, (a: EcardAccount) => `${a.code}_${a.name}`)
          }
          .width('100%')
          .margin({ top: 6 })
        }

        Text(T('数据来自校园卡查询系统，仅显示电子账户余额'))
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .margin({ top: 10 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  private mainFen(): number {
    const b: EcardBundle | null = this.bundle;
    if (b === null || b.balance === null) {
      return ECARD_FEN_NA;
    }
    return b.balance.mainFen;
  }

  private accounts(): EcardAccount[] {
    const b: EcardBundle | null = this.bundle;
    return b !== null && b.balance !== null ? b.balance.accounts : [];
  }

  // ─────────────────────────── 分段器 ───────────────────────────

  @Builder
  segPill(index: number, label: string) {
    Text(label)
      .fontSize(13)
      .fontWeight(this.seg === index ? this.weight(true) : FontWeight.Normal)
      .fontColor(this.seg === index ? Theme.onColor(Theme.colorOf(this.themeColor)) : $r('app.color.text_secondary'))
      .padding({ left: 16, right: 16, top: 6, bottom: 6 })
      .backgroundColor(this.seg === index ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'))
      .borderRadius(15)
      .margin({ right: 8 })
      .onClick(() => {
        if (this.seg !== index) {
          this.getUIContext().animateTo(Anim.BASE, () => {
            this.seg = index;
          });
        }
      })
      .focusable(true)
      .focusOnTouch(false)
      .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
  }

  @Builder
  segBar() {
    Row() {
      this.segPill(SEG_TODAY, T('当日'))
      this.segPill(SEG_HIST, T('历史'))
      Blank()
    }
    .width('100%')
    .margin({ bottom: 10 })
  }

  // ─────────────────────────── 流水 ───────────────────────────

  @Builder
  txnRow(t: EcardTxn) {
    MaterialCard({
      cardRadius: 14,
      cardPadding: 12,
      cardBg: GlassMaterial.cardBg($r('app.color.bg_card'), this.isDarkMode),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardMargin: { bottom: 8 }
    }) {
      Row() {
        Column() {
          Text(t.kind.length > 0 ? t.kind : '--')
            .fontSize(14)
            .fontWeight(this.weight(false))
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`${t.subsystem.length > 0 ? t.subsystem : '--'} · ${this.clockOf(t.time)}`)
            .fontSize(11)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 3 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Column() {
          Text(`${t.amountFen > 0 ? '+' : ''}${EcardApi.yuanText(t.amountFen)}`)
            .fontSize(15)
            .fontWeight(this.weight(true))
            .fontColor(t.amountFen < 0 ? $r('app.color.state_danger') : $r('app.color.state_success'))
          Text(`余额 ${EcardApi.yuanText(t.balanceFen)}`)
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .margin({ top: 3 })
        }
        .alignItems(HorizontalAlign.End)
        .margin({ left: 10 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
  }

  /** `2026/10/31 12:03:11` → `12:03`（表格里时间已带日期，行内只留时刻） */
  private clockOf(time: string): string {
    const sp: number = time.indexOf(' ');
    if (sp < 0) {
      return time;
    }
    const rest: string = time.substring(sp + 1);
    return rest.length >= 5 ? rest.substring(0, 5) : rest;
  }

  @Builder
  todayPane() {
    Column() {
      if (this.todayList().length === 0) {
        EmptyTip({ ico: $r('app.media.wallet'), text: T('今日暂无消费') })
      } else {
        ForEach(this.todayList(), (t: EcardTxn) => {
          this.txnRow(t)
        }, (t: EcardTxn) => t.key)
      }
    }
    .width('100%')
  }

  /** 历史流水单独失败的说明（空串 = 正常）。取缓存时字段可能缺失，统一兜空。 */
  private histErrorText(): string {
    const b: EcardBundle | null = this.bundle;
    if (b === null) {
      return '';
    }
    // 缓存里的旧数据可能没有这个字段，用宽类型接一下再判空
    const e: string | undefined = b.histError as string | undefined;
    return e !== undefined && e.length > 0 ? e : '';
  }

  @Builder
  histPane() {
    Column() {
      // 历史流水要跳 4 次、最容易单独挂；余额与当日已拿到时不该整页报错，
      // 在这里挂一条可重试的提示，其余内容照常显示
      if (this.histErrorText().length > 0) {
        Row() {
          Text(`${T('流水暂时查不到')}：${this.histErrorText()}`)
            .fontSize(12)
            .fontColor($r('app.color.state_warn'))
            .layoutWeight(1)
            .maxLines(2)
          Text(T('重试'))
            .fontSize(12)
            .fontColor(Theme.colorOf(this.themeColor))
            .padding({ left: 10, right: 4, top: 4, bottom: 4 })
            .onClick(() => {
              this.onRefresh();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ left: 12, right: 8, top: 8, bottom: 8 })
        .backgroundColor($r('app.color.bg_chip'))
        .borderRadius(10)
        .margin({ bottom: 10 })
      }
      if (this.histList().length === 0) {
        EmptyTip({ ico: $r('app.media.list_square_bill'), text: this.histErrorText().length > 0 ? T('流水暂时查不到') : T('近 30 天暂无记录') })
      } else {
        ForEach(this.histList(), (t: EcardTxn) => {
          this.txnRow(t)
        }, (t: EcardTxn) => t.key)

        Row() {
          Text(this.loadingMore ? T('正在加载…') : T('加载更早 30 天'))
            .fontSize(13)
            .fontColor(Theme.colorOf(this.themeColor))
            .textAlign(TextAlign.Center)
            .width('100%')
            .padding({ top: 10, bottom: 10 })
            .backgroundColor($r('app.color.bg_chip'))
            .borderRadius(12)
            .onClick(() => {
              this.loadEarlier();
            })
            .focusable(true)
            .focusOnTouch(false)
            .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
        }
        .width('100%')
        .margin({ top: 4 })
      }
    }
    .width('100%')
  }

  private todayList(): EcardTxn[] {
    return this.bundle !== null ? this.bundle.today : [];
  }

  private histList(): EcardTxn[] {
    return this.bundle !== null ? this.bundle.hist : [];
  }

  /** 会话失效但还有旧数据时，顶部挂一条黄条（不遮住余额） */
  @Builder
  staleBanner() {
    Row() {
      Text(T('登录已失效，下面是上次查询到的数据'))
        .fontSize(12)
        .fontColor($r('app.color.state_warn'))
        .layoutWeight(1)
      Text(T('重新登录'))
        .fontSize(12)
        .fontColor(Theme.colorOf(this.themeColor))
        .padding({ left: 10, right: 4, top: 4, bottom: 4 })
        .onClick(() => {
          this.loadCaptcha();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .backgroundColor($r('app.color.bg_chip'))
    .borderRadius(10)
    .margin({ bottom: 10 })
  }

  // ─────────────────────────── 主体 ───────────────────────────

  build() {
    NavDestination() {
      Stack() {
        WallpaperFill()
        Column() {
          ImmersiveShift({ shiftH: this.getUIContext().px2vp(this.topInsetPx) + 60 }) {
            this.header()
          }

          if (this.loading && this.bundle === null) {
            Scroll() {
              Column() {
                this.skelCard()
                this.skelCard()
                this.skelCard()
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 8 })
            }
            .layoutWeight(1)
            .scrollBar(BarState.Off)
            .align(Alignment.Top)
          } else if (this.needLogin && this.bundle === null) {
            // 首次进入 / 无缓存：整页就是登录卡
            Scroll() {
              Column() {
                this.loginCard()
                Column().height(this.getUIContext().px2vp(this.bottomInsetPx) + 24)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 8 })
            }
            .layoutWeight(1)
            .scrollBar(BarState.Off)
            .align(Alignment.Top)
            .edgeEffect(EdgeEffect.Spring)
          } else if (this.errorMsg.length > 0 && this.bundle === null) {
            Column() {
              EmptyTip({ ico: $r('app.media.wallet'), text: this.errorMsg })
              Text(T('重试'))
                .fontSize(13)
                .fontColor($r('app.color.brand_on'))
                .backgroundColor(Theme.colorOf(this.themeColor))
                .borderRadius(14)
                .padding({ left: 18, right: 18, top: 8, bottom: 8 })
                .margin({ top: 12 })
                .onClick(() => {
                  this.loading = true;
                  this.refresh();
                })
                .focusable(true)
                .focusOnTouch(false)
                .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else {
            Refresh({ refreshing: $$this.refreshing }) {
              Scroll() {
                Column() {
                  // 离线提示：余额/流水全部来自磁盘缓存（EcardBundle.at），必须说明数据年龄，
                  // 否则「昨天刚充的钱没显示」会被当成应用故障
                  if (!this.netOnline && !JwApi.USE_MOCK) {
                    OfflineBar({
                      detail: this.offlineDetail(),
                      onAction: () => {
                        this.onRefresh();
                      }
                    })
                  }
                  if (this.needLogin) {
                    this.staleBanner()
                  }
                  this.balanceCard()
                  // ⚠ 缓存存在时**流水照常渲染**，登录卡沉到最下面。
                  //   旧实现是「needLogin 就不画 segBar/流水」，于是离线或会话过期时
                  //   用户看到只剩一个余额数字 —— 明明磁盘里有整份流水，却一片空白
                  //   （用户反馈的"一卡通离线时没有数据"就是这里）。
                  this.segBar()
                  if (this.seg === SEG_TODAY) {
                    this.todayPane()
                  } else {
                    this.histPane()
                  }
                  if (this.needLogin) {
                    // 失效态：缓存数据留在上面，登录卡放下面（不整页清空）
                    this.loginCard()
                  }
                  // 离线时不再叠一条原始异常文案：离线条已经说明了"这是本机缓存"，
                  // 再挂一行「网络不可达（2300006）」只会把页面变成报错面板
                  if (this.errorMsg.length > 0 && this.netOnline) {
                    Text(this.errorMsg)
                      .fontSize(12)
                      .fontColor($r('app.color.state_danger'))
                      .width('100%')
                      .margin({ top: 8 })
                  }
                  Column().height(this.getUIContext().px2vp(this.bottomInsetPx) + 24)
                }
                .width('100%')
                .padding({ left: 16, right: 16, top: 8 })
              }
              .layoutWeight(1)
              .height('100%')
              .scrollBar(BarState.Off)
              .align(Alignment.Top)
              // 沉浸：顶栏跟着交易流水滑走（key 唯一）
              .onScroll((_x: number, y: number) => { NavImmersive.onScrollStep(y); })
              .onScrollStop(() => { NavImmersive.onScrollStop(); })
              .onReachStart(() => { NavImmersive.revealFromEdge(); })
              .edgeEffect(EdgeEffect.Spring)
            }
            .layoutWeight(1)
            .pullToRefresh(true)
            .onRefreshing(() => {
              this.onRefresh();
            })
            // 超宽窗口：内容列收窄居中。链上必须先有确定宽度，否则百分比限宽没有基准。
            .width('100%')
            .constraintSize({ maxWidth: this.contentCap() })
          }
        }
        .width('100%')
        .height('100%')
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
  }
}
