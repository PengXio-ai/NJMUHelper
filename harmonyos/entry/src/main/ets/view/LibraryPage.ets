/**
 * 图书馆（二级页 v2）
 *
 * 结构：读者卡 + 概览四格（固定在顶部）→ 分段器 [在借][历史][服务] → 三块内容
 *
 * 数据来源：
 *   meta.njmu.edu.cn（我的图书馆，CAS 会话）→ api/LibApi.ets
 *   lib.njmu.edu.cn（图书馆官网，公开）    → api/LibPublicApi.ets
 *
 * 续借（写接口）：二次确认 → 单发不重试 → 成功只重拉在借 + 额度。
 *   · 业务失败是 HTTP 200 + code!==0，msg 原样提示
 *   · 401 空体 = 会话过期，给黄条重登入口
 *   · 网络异常/空响应 = 结果未知，提示去网页确认，**绝不自动重发**
 */
import { LibApi, LibBizError, LibHistPage } from '../api/LibApi';
import { LibPublicApi, LibPublicItem } from '../api/LibPublicApi';
import { HttpClient, SessionExpiredError } from '../api/HttpClient';
import { CasReauthRequiredError } from '../api/CasApi';
import { JwApi } from '../api/JwApi';
import { NetState } from '../common/NetState';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { DataStore } from '../common/DataStore';
import { SecureCred } from '../common/SecureCred';
import { CacheTtl } from '../common/CacheTtl';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperTone } from '../common/WallpaperTone';
import { DateUtil } from '../common/DateUtil';
import { Anim } from '../common/Anim';
import { Immersive } from './common/Immersive';
import { BackButton } from './common/BackButton';
import { WallpaperFill } from './common/WallpaperFill';
import { MaterialCard } from './common/MaterialCard';
import { EmptyTip, LoadingTip } from './common/UiKit';
import { OfflineBar } from './common/OfflineBar';
import { LibBundleV2, LibCircRule, LibFine, LibHistItem, LibLoanV2, LibQuota } from '../model/LibModels';
import { LogStore } from '../common/LogStore';
import { promptAction } from '@kit.ArkUI';
import { SensitiveText } from '../common/PrivacyShield';
import { T } from '../common/I18n';
import { Interact } from './common/Interact';
import { ImmersiveShift } from './common/ImmersiveShift';
import { DeviceForm } from '../common/DeviceForm';
import { NavImmersive } from '../common/NavImmersive';

/** 分段器：服务 / 在借 / 历史
 * 顺序按用户指定：服务（开馆时间、借阅规则等公共信息，无需登录即可看）排第一，
 * 打开图书馆默认落在服务页。数值只在内部比较，改顺序时三个常量一起改即可。 */
const SEG_SERVICE: number = 0;
const SEG_LOAN: number = 1;
const SEG_HIST: number = 2;
/** 历史一次多加载多少条 */
const HIST_PAGE_SIZE: number = 20;

@Component
export struct LibraryPage {
  /** 窗口档位：超宽窗口（电脑/智慧屏）下内容列收窄居中 */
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
  /** 网页版登录成功回写会话后自增：本页据此立刻重拉（Navigation 栈内页面没有 onPageShow） */
  @StorageProp('libRev') @Watch('onLibRev') libRev: number = 0;

  /** 敏感数值打码开关版本号（欠款金额跟随「敏感数值打码」开关） */
  @StorageProp('privacyRev') privacyRev: number = 0;

  @State loading: boolean = true;
  /** 网络状态：无网时给离线提示条，恢复网络时自动重拉（借还数据比别的页面更容易被当成实时值） */
  @StorageProp('netOnline') @Watch('onNetBack') netOnline: boolean = true;
  @State refreshing: boolean = false;
  /** 会话失效：显示重新登录入口 */
  @State loginNeeded: boolean = false;
  /** 失效根因是统一认证 CASTGC 本身过期（此时「重新登录」只是空转，必须回网页版） */
  @State ssoDead: boolean = false;
  /** 失败原文（排查用：卡片底部灰字显示，用户截图即可定位） */
  @State diagMsg: string = '';
  /** 非会话类错误文案（网络/接口异常） */
  @State errorMsg: string = '';

  /** 读者 */
  @State readerName: string = '';
  @State readerNo: string = '';
  @State idStatus: string = '';
  @State idExpire: string = '';
  /** 概览 */
  @State loanCount: number = 0;
  @State soonCount: number = 0;
  @State expireCount: number = 0;
  @State fineSum: number = 0;
  @State quotaUsed: number = 0;
  @State quotaLimit: number = 0;
  @State quotaText: string = '';
  /** 在借（按 loanStatus 分三组） */
  @State loans: LibLoanV2[] = [];
  @State loansTotal: number = 0;
  @State overdueLoans: LibLoanV2[] = [];
  @State soonLoans: LibLoanV2[] = [];
  @State normalLoans: LibLoanV2[] = [];
  /** 历史 */
  @State hists: LibHistItem[] = [];
  @State histTotal: number = 0;
  @State histPage: number = 1;
  @State histLoadingMore: boolean = false;
  /** 罚款 / 规则 */
  @State fines: LibFine[] = [];
  @State circ: LibCircRule | null = null;

  /** 分段 */
  @State seg: number = SEG_SERVICE;
  /** 正在续借的 loanId（0 = 空闲；非 0 时全部续借按钮禁用并显示转圈） */
  @State renewingLoanId: number = 0;
  /** 展开出版信息的 barCode（一次只展开一条） */
  @State expandedCode: string = '';

  /** 服务页签（公开站） */
  @State pubLoading: boolean = false;
  @State pubLoaded: boolean = false;
  @State hours: string[][] = [];
  @State libNotices: LibPublicItem[] = [];

  /** 数据时间（毫秒） */
  @State fetchedAt: number = 0;

  private busy: boolean = false;
  private queued: boolean = false;

  aboutToAppear(): void {
    const cached: LibBundleV2 | null = LibApi.loadCached();
    if (cached !== null && cached.reader !== null) {
      this.applyBundle(cached);
      this.loading = false;
    }
    // force=false：磁盘缓存仍在 TTL 内就跳过请求（见 refresh 的注释）
    this.refresh(false);
    // 默认落在「服务」页：开馆时间/借阅规则不依赖读者会话，必须自己拉一次，
    // 否则首屏服务页是空的（原来只在 segPill 点击时按需加载）
    this.loadPublic(false);
  }

  // ── 数据 ──

  private applyBundle(b: LibBundleV2): void {
    this.readerName = b.reader !== null ? b.reader.displayName : '';
    this.readerNo = b.reader !== null ? b.reader.userId : '';
    this.idStatus = b.reader !== null ? b.reader.idStatusDesc : '';
    this.idExpire = b.reader !== null ? b.reader.idExpireDate : '';
    this.loans = b.loans;
    this.loansTotal = b.loansTotal;
    this.hists = b.hist;
    this.histTotal = b.histTotal;
    this.fines = b.fines;
    this.circ = b.circ;
    this.quotaUsed = b.quota.used;
    this.quotaLimit = b.quota.limit;
    this.quotaText = b.quota.text;
    this.fineSum = b.stats !== null ? b.stats.fineSum : 0;
    this.expireCount = b.stats !== null ? b.stats.expireCount : 0;
    // 在借数优先用服务端统计；统计接口失败时用列表长度兜底（不会显示 0 而实际有书）
    this.loanCount = b.stats !== null && b.stats.loanCount > 0 ? b.stats.loanCount : b.loans.length;
    this.fetchedAt = b.at;
    this.recomputeGroups();
  }

  /** 按服务端 loanStatus 分组（不自己按「剩余天数 < 3」重算，否则与网页标色不一致） */
  private recomputeGroups(): void {
    const od: LibLoanV2[] = [];
    const sn: LibLoanV2[] = [];
    const nm: LibLoanV2[] = [];
    for (let i: number = 0; i < this.loans.length; i++) {
      const l: LibLoanV2 = this.loans[i];
      if (l.loanStatus === 'overdue') {
        od.push(l);
      } else if (l.loanStatus === 'soon') {
        sn.push(l);
      } else {
        nm.push(l);
      }
    }
    this.overdueLoans = od;
    this.soonLoans = sn;
    this.normalLoans = nm;
    this.soonCount = sn.length;
    // 逾期数优先信服务端统计（可能 > 当前页条数），否则用分组长度
    if (this.expireCount < od.length) {
      this.expireCount = od.length;
    }
  }

  private async refresh(force: boolean = true): Promise<void> {
    if (this.busy) {
      this.queued = true;
      return;
    }
    // 进页面（aboutToAppear）传 force=false：缓存还新鲜就直接用。
    // 在借/罚金属于低频变化数据，反复进出图书馆每次都打一遍接口既慢又容易触发图书馆侧风控；
    // 手动下拉 / 点刷新 / 重新登录 / 网页版返回 都传 true。
    //
    // ⚠ 但"缓存新鲜"必须同时满足**已经有读者信息**才算真的可用：
    //   从未登录成功过时，缓存里只有服务页数据（reader 为空），此时若也按 TTL 跳过，
    //   用户进来看到的就是「请登录」且永远不会自动去登录 —— 这正是"图书馆不能自动登录"的由来。
    const hasReader: boolean = this.readerNo.length > 0;
    if (!force && hasReader && this.fetchedAt > 0 && Date.now() - this.fetchedAt < CacheTtl.NORMAL_MS) {
      this.loading = false;
      this.refreshing = false;
      return;
    }
    this.busy = true;
    this.errorMsg = '';
    this.loginNeeded = false;
    this.ssoDead = false;
    this.diagMsg = '';
    try {
      const b: LibBundleV2 = await LibApi.loadAll();
      this.applyBundle(b);
      // 拉通了就顺手清掉全局的「登录已过期」横幅，避免两个地方说法不一致
      HttpClient.clearSessionExpired();
    } catch (e) {
      const msg: string = (e as Error).message ?? '';
      this.diagMsg = msg;
      LogStore.log('图书馆', '拉取', '失败', msg);
      const needSso: boolean = e instanceof CasReauthRequiredError;
      if (needSso || e instanceof SessionExpiredError) {
        this.loginNeeded = true;
        this.ssoDead = needSso || msg.indexOf('统一认证登录态已失效') >= 0;
        // 注意：**不要**在这里标全局会话失效。图书馆是独立子系统，
        // 它失败不代表教务会话废了；标了会触发一次全量自动重登（每次进图书馆都掉线一次）。
      } else {
        this.errorMsg = msg.length > 0 ? msg : T('图书馆加载失败');
      }
    } finally {
      this.busy = false;
      this.loading = false;
      this.refreshing = false;
      if (this.queued) {
        this.queued = false;
        this.refresh();
      }
    }
  }

  /**
   * 离线提示条的第二行。
   *
   * 用 `fetchedAt`（本次 bundle 的成功拉取时刻）而不是 `DataStore.cacheStamp`：
   * 图书馆缓存 `lib_cache_v2` 走 `DataStore.put`，没有分键时间戳，那边只会返回"从没同步过"。
   */
  private offlineDetail(): string {
    if (this.fetchedAt <= 0) {
      return T('本机还没有成功同步过{0}', T('借阅数据'));
    }
    return T('数据更新于 {0}', NetState.ageLabel(Date.now() - this.fetchedAt));
  }

  /** 网络恢复：重跑 refresh()（内部有节流，缓存还新时不重复打接口） */
  private onNetBack(): void {
    if (!this.netOnline) {
      return;
    }
    this.refresh();
  }

  private async onRefresh(): Promise<void> {
    this.refreshing = true;
    await this.refresh();
    if (this.seg === SEG_SERVICE) {
      this.loadPublic(true);
    }
  }

  /** 重新登录：丢掉旧会话，重走一次 CAS 引导（CASTGC 有效时无感） */
  private async relogin(): Promise<void> {
    LibApi.clearSession();
    this.loading = true;
    await this.refresh();
  }

  private openWebLib(): void {
    AppState.webPrefillAccount = DataStore.get(DataStore.KEY_AUTO_ACCOUNT);
    AppState.webPrefillPassword = SecureCred.pwdSync();
    AppState.webLibSync = true;
    AppState.webUrl = `${Const.LIB_BASE_URL}/space/reader/lendList`;
    AppState.webTitle = T('图书馆（网页版）');
    AppState.webLoginMode = false;
    AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
  }

  onLibRev(): void {
    this.loading = true;
    this.refresh();
  }

  /** 网页版（续借失败兜底、复杂操作） */
  private openWeb(): void {
    AppState.webUrl = `${Const.LIB_BASE_URL}/space/reader/lendList`;
    AppState.webTitle = T('图书馆（网页版）');
    AppState.webLoginMode = false;
    AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
  }

  private openUrl(url: string, title: string): void {
    AppState.webUrl = url;
    AppState.webTitle = title;
    AppState.webLoginMode = false;
    AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
  }

  /** 图书馆公告 → 原生详情页（NewsApi.parseDetail 已兼容 v_news_content） */
  private openPublicNotice(item: LibPublicItem): void {
    AppState.currentNewsUrl = item.url;
    AppState.stack.pushPath({ name: Const.ROUTE_NEWS_DETAIL });
  }

  /** 服务页签数据（懒加载：切到「服务」时才请求公开站） */
  private async loadPublic(force: boolean): Promise<void> {
    if (this.pubLoading) {
      return;
    }
    if (this.pubLoaded && !force) {
      return;
    }
    this.pubLoading = true;
    try {
      const jobs: Promise<void>[] = [];
      jobs.push(LibPublicApi.fetchOpenHours().then((rows: string[][]): void => {
        if (rows.length > 0) {
          this.hours = rows;
        }
      }));
      jobs.push(LibPublicApi.fetchPage(LibPublicApi.NOTICE, 1).then((items: LibPublicItem[]): void => {
        if (items.length > 0) {
          this.libNotices = items.slice(0, 10);
        }
      }));
      await Promise.all(jobs);
      this.pubLoaded = true;
    } catch (e) {
      LogStore.log('图书馆', '服务数据', '失败', LogStore.errorOf(e as Object));
    } finally {
      this.pubLoading = false;
    }
  }

  // ── 历史分页 ──

  private async loadMoreHist(): Promise<void> {
    if (this.histLoadingMore || this.hists.length >= this.histTotal) {
      return;
    }
    this.histLoadingMore = true;
    try {
      const p: LibHistPage = await LibApi.loadHistPage(this.histPage + 1);
      if (p.items.length > 0) {
        this.hists = this.hists.concat(p.items);
        this.histPage = this.histPage + 1;
      }
      if (p.total > 0) {
        this.histTotal = p.total;
      }
    } catch (e) {
      LogStore.log('图书馆', '历史', '加载更多失败', LogStore.errorOf(e as Object));
    } finally {
      this.histLoadingMore = false;
    }
  }

  // ── 续借 ──

  /** 是否显示「续借」按钮（fail-closed：任何一项不确定就不显示） */
  private canRenew(l: LibLoanV2): boolean {
    if (l.loanId <= 0) {
      return false;
    }
    if (l.loanType === 'loan.rele.arri') {
      return false;
    }
    if (l.canRenewTimes <= 0) {
      return false;
    }
    if (this.circ !== null && this.circ.canRenew !== 1) {
      return false;
    }
    return this.renewingLoanId === 0;
  }

  private confirmRenew(l: LibLoanV2): void {
    const msg: string = `${l.title}\n${T('应还')} ${l.dueDay} · ${T('已续')} ${l.renewTimes} ${T('次')}，`
      + `${T('还可续')} ${l.canRenewTimes} ${T('次')}。\n`
      + T('续借会消耗一次机会，应还日期以图书馆系统为准。确认续借？');
    this.getUIContext().getPromptAction().showDialog({
      title: T('确认续借'),
      message: msg,
      buttons: [
        { text: T('取消'), color: $r('app.color.text_secondary') },
        { text: T('确认续借'), color: Theme.colorOf(this.themeColor), primary: true }
      ]
    }).then((res: promptAction.ShowDialogSuccessResponse) => {
      if (res.index === 1) {
        this.doRenew(l);
      }
    });
  }

  private async doRenew(l: LibLoanV2): Promise<void> {
    if (this.renewingLoanId !== 0) {
      return;
    }
    // 浏览模式：续借是真实写操作（会扣掉一次续借机会），必须先拦住，
    // 否则用户点一下就等于拿自己的借阅机会替演示数据试错。
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      this.getUIContext().getPromptAction().showToast({
        message: T('功能浏览模式：演示数据不支持续借')
      });
      return;
    }
    this.renewingLoanId = l.loanId;
    try {
      await LibApi.renew(l.loanId);
      this.getUIContext().getPromptAction().showToast({ message: T('续借成功') });
      // 只重拉在借 + 额度，不打全量 8 个接口
      const fresh: LibLoanV2[] = await LibApi.refreshLoans();
      this.loans = fresh;
      this.recomputeGroups();
      try {
        const q: LibQuota = await LibApi.getLoanInfo();
        this.quotaUsed = q.used;
        this.quotaLimit = q.limit;
        this.quotaText = q.text;
      } catch (e) {
        // 额度刷新失败不影响列表
      }
    } catch (e) {
      const msg: string = (e as Error).message ?? T('续借失败');
      if (e instanceof SessionExpiredError) {
        this.loginNeeded = true;
        this.diagMsg = msg;
      }
      // LibBizError 的 msg 是服务端原文（如「loan为空」），原样提示，不改写
      this.getUIContext().getPromptAction().showToast({ message: msg });
      LogStore.log('图书馆', '续借', '失败', `loanId=${l.loanId} ${LogStore.errorOf(e as Object)}`);
    } finally {
      this.renewingLoanId = 0;
    }
  }

  // ── 格式化 ──

  /** 距应还日期还有几天（负数 = 已超期；解析失败返回 NaN 让调用方跳过） */
  private daysLeft(day: string): number {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) {
      return NaN;
    }
    return DateUtil.diffDays(new Date(), DateUtil.parse(day));
  }

  private dueText(l: LibLoanV2): string {
    if (l.dueDay.length === 0) {
      return '';
    }
    const d: number = this.daysLeft(l.dueDay);
    if (isNaN(d)) {
      return `${T('应还')} ${l.dueDay}`;
    }
    if (d < 0) {
      return `${T('应还')} ${l.dueDay} · ${T('已逾期 {0} 天', -d)}`;
    }
    if (d === 0) {
      return `${T('应还')} ${l.dueDay} · ${T('今天到期')}`;
    }
    return `${T('应还')} ${l.dueDay} · ${T('剩 {0} 天', d)}`;
  }

  private dueColor(l: LibLoanV2): ResourceColor {
    if (l.loanStatus === 'overdue') {
      return $r('app.color.state_danger');
    }
    if (l.loanStatus === 'soon') {
      return $r('app.color.state_warn');
    }
    return Theme.colorOf(this.themeColor);
  }

  private money(v: number): string {
    if (v <= 0) {
      return '0';
    }
    return v.toFixed(2).replace(/\.00$/, '');
  }

  private weight(bold: boolean): FontWeight {
    if (this.fwMode === 'follow') {
      return bold ? FontWeight.Bold : FontWeight.Medium;
    }
    return AppearanceStore.fontWeight(bold ? FontWeight.Bold : FontWeight.Medium);
  }

  // ── UI ──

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
          Text(T('图书馆'))
            .fontSize(20)
            .fontWeight(this.weight(true))
            .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .height(28)
            .lineHeight(28)
            // 固定 28 高（与顶栏基线对齐）：不限行时多语言长标题会垂直被裁
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.readerNo.length > 0 ? `${this.readerName} · ${this.readerNo}` : T('我的图书馆'))
            .fontSize(11)
            .fontColor(this.subtitleColor.length > 0 ? this.subtitleColor
              : WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .height(15)
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 6 })
        .layoutWeight(1)

        if (this.loading) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
        } else {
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
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 10, right: 16, bottom: 12, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
      .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
    }
    .width('100%')
  }

  /** 缓存兜底横幅：有上次数据时不清空页面，只在顶部提示「登录已失效」 */
  @Builder
  staleBanner() {
    Row() {
      Text(T('图书馆登录已失效'))
        .fontSize(11)
        .fontColor('#FFFFFF')
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.ssoDead ? T('去重登') : T('重新登录'))
        .fontSize(11)
        .fontColor('#FFFFFF')
        .padding({ left: 10, right: 10, top: 4, bottom: 4 })
        .backgroundColor('rgba(255,255,255,0.24)')
        .borderRadius(10)
        .onClick(() => {
          if (this.ssoDead) {
            this.openWebLib();
          } else {
            this.relogin();
          }
        })
    }
    .width('100%')
    .padding({ left: 12, right: 8, top: 7, bottom: 7 })
    .backgroundColor('#E08A00')
    .borderRadius(10)
    .margin({ bottom: 10 })
  }

  /** 读者卡：姓名 / 证号 / 证件状态 / 有效期 + 额度进度条 */
  @Builder
  readerCard() {
    MaterialCard({
      cardRadius: 16,
      cardPadding: 14,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardMargin: { top: 6, bottom: 10 }
    }) {
      Column() {
        Row() {
          Text(this.readerName.length > 0 ? this.readerName : T('读者'))
            .fontSize(17)
            .fontWeight(this.weight(true))
            .fontColor($r('app.color.text_primary'))
            // 同一行还有「证件状态」角标与「有效期至」：姓名单行限宽，不能把有效期顶出去
            .constraintSize({ maxWidth: '52%' })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.idStatus.length > 0) {
            Text(this.idStatus)
              .fontSize(10)
              .fontColor(this.idStatus.indexOf('有效') >= 0 ? $r('app.color.state_success')
                : $r('app.color.state_danger'))
              .backgroundColor($r('app.color.bg_chip'))
              .borderRadius(4)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .margin({ left: 8 })
          }
          Blank()
          if (this.idExpire.length > 0) {
            Text(`${T('有效期至')} ${this.idExpire}`)
              .fontSize(10)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row() {
          Text(T('借阅额度'))
            .fontSize(11)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
          Blank()
          Text(this.quotaLimit > 0 ? `${this.quotaUsed} / ${this.quotaLimit}` : (this.quotaText.length > 0 ? this.quotaText : '--'))
            .fontSize(11)
            .fontColor(Theme.colorOf(this.themeColor))
            .constraintSize({ maxWidth: '62%' })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .margin({ top: 10 })

        // 额度进度条（超过上限按满格画，不溢出）
        Stack({ alignContent: Alignment.Start }) {
          Row()
            .width('100%')
            .height(5)
            .borderRadius(3)
            .backgroundColor($r('app.color.bg_chip'))
          Row()
            .width(this.quotaLimit > 0 ? `${Math.min(100, Math.round(this.quotaUsed * 100 / this.quotaLimit))}%` : '0%')
            .height(5)
            .borderRadius(3)
            .backgroundColor(Theme.colorOf(this.themeColor))
        }
        .width('100%')
        .height(5)
        .margin({ top: 6 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  statCell(value: string, label: string, tone: string) {
    Column() {
      Text(value)
        .fontSize(18)
        .fontWeight(this.weight(true))
        .fontColor(tone === 'danger' ? $r('app.color.state_danger')
          : (tone === 'warn' ? $r('app.color.state_warn') : Theme.colorOf(this.themeColor)))
      Text(label)
        .fontSize(10)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .margin({ top: 3 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  overviewCard() {
    MaterialCard({
      cardRadius: 16,
      cardPadding: 12,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardMargin: { bottom: 10 }
    }) {
      Row() {
        this.statCell(`${this.loanCount}`, T('在借'), 'theme')
        Divider().vertical(true).height(24).color($r('app.color.divider'))
        this.statCell(`${this.soonCount}`, T('即将到期'), this.soonCount > 0 ? 'warn' : 'theme')
        Divider().vertical(true).height(24).color($r('app.color.divider'))
        this.statCell(`${this.expireCount}`, T('逾期'), this.expireCount > 0 ? 'danger' : 'theme')
        Divider().vertical(true).height(24).color($r('app.color.divider'))
        this.statCell(`¥${this.money(this.fineSum)}`, T('欠款'), this.fineSum > 0 ? 'danger' : 'theme')
      }
      .width('100%')
    }
  }

  /** 分段胶囊 */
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
          if (index === SEG_SERVICE) {
            this.loadPublic(false);
          }
        }
      })
      // 智慧屏：三个页签必须可获焦，否则在借/历史/服务切不过去
      .focusable(true)
      .focusOnTouch(false)
      .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
  }

  @Builder
  segBar() {
    Row() {
      this.segPill(SEG_SERVICE, T('服务'))
      this.segPill(SEG_LOAN, T('在借'))
      this.segPill(SEG_HIST, T('历史'))
    }
    .width('100%')
    .margin({ bottom: 10 })
  }

  /** 在借卡片（点整卡展开/收起出版信息） */
  @Builder
  loanCard(l: LibLoanV2) {
    MaterialCard({
      cardRadius: 14,
      cardPadding: 12,
      cardBg: GlassMaterial.cardBg($r('app.color.bg_card'), this.isDarkMode),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardMargin: { bottom: 8 },
      // 智慧屏：在借卡可获焦，遥控器「确定」展开书目详情（ISBN / 条码 / 价格）
      cardFocusable: true,
      cardOnClick: () => {
        this.expandedCode = this.expandedCode === l.barCode ? '' : l.barCode;
      }
    }) {
      Column() {
        Text(l.title.length > 0 ? l.title : '--')
          .fontSize(15)
          .fontWeight(this.weight(false))
          .fontColor($r('app.color.text_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        if (this.dueText(l).length > 0) {
          Text(this.dueText(l))
            .fontSize(12)
            .fontColor(this.dueColor(l))
            .width('100%')
            .margin({ top: 6 })
        }

        if (l.callNo.length > 0 || l.location.length > 0) {
          Text(`${l.callNo}${l.callNo.length > 0 && l.location.length > 0 ? ' · ' : ''}${l.location}`)
            .fontSize(11)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 4 })
        }

        Row() {
          Text(this.renewLabel(l))
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })

          if (this.renewingLoanId === l.loanId) {
            LoadingProgress()
              .width(16)
              .height(16)
              .color(Theme.colorOf(this.themeColor))
          } else if (this.canRenew(l)) {
            Text(T('续借'))
              .fontSize(11)
              .fontColor(Theme.colorOf(this.themeColor))
              .padding({ left: 12, right: 12, top: 4, bottom: 4 })
              .border({ width: 1, color: Theme.colorOf(this.themeColor) })
              .borderRadius(11)
              .onClick(() => {
                this.confirmRenew(l);
              })
              // 智慧屏：续借可获焦。它嵌在已可获焦的在借卡内（方向键下移即进入），
              // 不加则遥控器只能展开书目详情、永远续不了借 —— 而续借是本页唯一的写操作。
              .focusable(true)
              .focusOnTouch(false)
              .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
          } else if (l.loanId > 0 && l.canRenewTimes === 0) {
            Text(T('已续满'))
              .fontSize(10)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 8 })

        if (this.expandedCode === l.barCode) {
          Column() {
            if (l.bib.publisher.length > 0) {
              this.bibRow(T('出版社'), l.bib.publisher)
            }
            if (l.bib.pubYear.length > 0) {
              this.bibRow(T('出版年'), l.bib.pubYear)
            }
            if (l.bib.isbn.length > 0) {
              this.bibRow('ISBN', l.bib.isbn)
            }
            if (l.bib.price.length > 0) {
              this.bibRow(T('价格'), l.bib.price)
            }
            if (l.barCode.length > 0) {
              this.bibRow(T('条码'), l.barCode)
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ top: 6 })
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  private renewLabel(l: LibLoanV2): string {
    const parts: string[] = [];
    if (l.canRenewTimes >= 0) {
      parts.push(`${T('续借')} ${l.renewTimes}/${l.renewTimes + l.canRenewTimes}`);
    } else if (l.renewTimes > 0) {
      parts.push(`${T('已续')} ${l.renewTimes} ${T('次')}`);
    }
    if (l.loanTypeDesc.length > 0) {
      parts.push(l.loanTypeDesc);
    }
    return parts.join(' · ');
  }

  @Builder
  bibRow(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(10)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .width(52)
      Text(value)
        .fontSize(10)
        .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ top: 3 })
  }

  /** 分组标题 */
  @Builder
  groupTitle(text: string, tone: string, count: number) {
    Row() {
      Text(text)
        .fontSize(12)
        .fontWeight(this.weight(false))
        .fontColor(tone === 'danger' ? $r('app.color.state_danger')
          : (tone === 'warn' ? $r('app.color.state_warn') : $r('app.color.text_secondary')))
      Text(`${count}`)
        .fontSize(11)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .margin({ left: 6 })
    }
    .width('100%')
    .margin({ bottom: 6, top: 4 })
  }

  @Builder
  loansPane() {
    Column() {
      if (this.loginNeeded && this.loans.length === 0) {
        Text(T('登录后可查看在借图书'))
          .fontSize(12)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 30, bottom: 30 })
      } else if (this.loans.length === 0) {
        EmptyTip({ ico: $r('app.media.book'), text: T('暂无在借图书') })
      } else {
        if (this.fines.length > 0 || this.fineSum > 0) {
          this.fineCard()
        }
        if (this.overdueLoans.length > 0) {
          this.groupTitle(T('已逾期'), 'danger', this.overdueLoans.length)
          ForEach(this.overdueLoans, (item: LibLoanV2) => {
            this.loanCard(item)
          }, (item: LibLoanV2) => `od_${item.loanId}_${item.barCode}`)
        }
        if (this.soonLoans.length > 0) {
          this.groupTitle(T('即将到期'), 'warn', this.soonLoans.length)
          ForEach(this.soonLoans, (item: LibLoanV2) => {
            this.loanCard(item)
          }, (item: LibLoanV2) => `sn_${item.loanId}_${item.barCode}`)
        }
        if (this.normalLoans.length > 0) {
          this.groupTitle(T('正常在借'), 'normal', this.normalLoans.length)
          ForEach(this.normalLoans, (item: LibLoanV2) => {
            this.loanCard(item)
          }, (item: LibLoanV2) => `nm_${item.loanId}_${item.barCode}`)
        }
        if (this.loansTotal > this.loans.length) {
          Text(`${T('共')} ${this.loansTotal} ${T('册，仅显示前')} ${this.loans.length} ${T('册')}`)
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .width('100%')
            .textAlign(TextAlign.Center)
            .margin({ top: 4, bottom: 4 })
        }
      }
    }
    .width('100%')
  }

  /** 罚款警示卡 */
  @Builder
  fineCard() {
    MaterialCard({
      cardRadius: 14,
      cardPadding: 12,
      cardBg: 'rgba(240,82,77,0.10)',
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: 1,
      cardBorderC: 'rgba(240,82,77,0.35)',
      cardMargin: { bottom: 10 }
    }) {
      Column() {
        Row() {
          Text(T('欠款'))
            .fontSize(13)
            .fontWeight(this.weight(false))
            .fontColor($r('app.color.state_danger'))
          Blank()
          Text(SensitiveText.masked(`¥${this.money(this.fineSum)}`, this.privacyRev))
            .fontSize(14)
            .fontWeight(this.weight(true))
            .fontColor($r('app.color.state_danger'))
            .blur(SensitiveText.blurOf(this.privacyRev))
        }
        .width('100%')
        ForEach(this.fines.slice(0, 3), (f: LibFine) => {
          Row() {
            Text(f.title.length > 0 ? f.title : T('罚款'))
              .fontSize(11)
              .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(f.amount >= 0 ? `¥${this.money(f.amount)}` : '--')
              .fontSize(11)
              .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
          }
          .width('100%')
          .margin({ top: 5 })
        }, (f: LibFine) => `fine_${f.id}`)
        Text(T('欠款请在图书馆网页版缴纳，App 内暂不支持支付'))
          .fontSize(9)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .width('100%')
          .margin({ top: 6 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  /** 历史一行（字段与在借不同：有 returnDate/loanDate，没有 dueDate/loanId） */
  @Builder
  histRow(h: LibHistItem) {
    Column() {
      Text(h.title.length > 0 ? h.title : '--')
        .fontSize(14)
        .fontColor($r('app.color.text_primary'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      Row() {
        Text(`${T('借出')} ${h.loanDate.length > 0 ? h.loanDate.substring(0, 10) : '--'}`)
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        Blank()
        if (h.returnDay.length > 0) {
          Text(`${T('归还')} ${h.returnDay}`)
            .fontSize(10)
            .fontColor($r('app.color.state_success'))
        }
      }
      .width('100%')
      .margin({ top: 5 })
      if (h.author.length > 0 || h.callNo.length > 0) {
        Text(`${h.author}${h.author.length > 0 && h.callNo.length > 0 ? ' · ' : ''}${h.callNo}`)
          .fontSize(9)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 3 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 9, bottom: 9 })
  }

  @Builder
  histPane() {
    Column() {
      if (this.hists.length === 0) {
        EmptyTip({ ico: $r('app.media.book'), text: T('暂无借阅历史') })
      } else {
        ForEach(this.hists, (h: LibHistItem) => {
          this.histRow(h)
          Divider().color($r('app.color.divider')).opacity(0.6)
        }, (h: LibHistItem) => `h_${h.barCode}_${h.loanDate}`)

        if (this.hists.length < this.histTotal) {
          Row() {
            if (this.histLoadingMore) {
              LoadingProgress().width(16).height(16).color(Theme.colorOf(this.themeColor))
            } else {
              Text(T('加载更多'))
                .fontSize(12)
                .fontColor(Theme.colorOf(this.themeColor))
            }
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .padding({ top: 12, bottom: 12 })
          .onClick(() => {
            this.loadMoreHist();
          })
          // 智慧屏：历史列表靠它翻页，没有焦点就永远只能看第一页
          .focusable(true)
          .focusOnTouch(false)
          .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
        } else {
          Text(`${T('共')} ${this.histTotal} ${T('条')}`)
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 10, bottom: 10 })
        }
      }
    }
    .width('100%')
  }

  /** 服务页签：借阅规则 + 开放时间 + 图书馆公告 + 快捷入口 */
  @Builder
  servicePane() {
    Column() {
      if (this.circ !== null) {
        this.ruleCard()
      }

      // 开放时间
      MaterialCard({
        cardRadius: 14,
        cardPadding: 14,
        cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
        cardBlur: GlassMaterial.cardBlur(),
        cardBorderW: GlassMaterial.cardBorderWidth(),
        cardBorderC: GlassMaterial.borderColor(),
        cardMargin: { bottom: 10 }
      }) {
        Column() {
          Row() {
            Text(T('开放时间'))
              .fontSize(14)
              .fontWeight(this.weight(false))
              .fontColor($r('app.color.text_primary'))
            Blank()
            if (this.pubLoading && this.hours.length === 0) {
              LoadingProgress().width(14).height(14).color(Theme.colorOf(this.themeColor))
            }
          }
          .width('100%')

          if (this.hours.length === 0) {
            Text(this.pubLoading ? T('正在加载…') : T('暂无开放时间数据'))
              .fontSize(11)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
              .width('100%')
              .margin({ top: 8 })
          } else {
            ForEach(this.hours, (row: string[], idx: number) => {
              Row() {
                Text(row.length > 0 ? row[0] : '')
                  .fontSize(idx === 0 ? 10 : 11)
                  .fontColor(idx === 0 ? GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))
                    : $r('app.color.text_primary'))
                  .layoutWeight(2)
                  .maxLines(2)
                Text(row.length > 1 ? row[1] : '')
                  .fontSize(idx === 0 ? 10 : 11)
                  .fontColor(idx === 0 ? GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))
                    : GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
                  .layoutWeight(3)
                  .textAlign(TextAlign.End)
                  .maxLines(3)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
              .padding({ top: idx === 0 ? 8 : 5, bottom: 5 })
            }, (row: string[], idx: number) => `hr_${idx}_${row.length > 0 ? row[0] : ''}`)
            Text(T('法定节假日开放安排另行通知'))
              .fontSize(9)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
              .width('100%')
              .margin({ top: 6 })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }

      // 图书馆公告
      MaterialCard({
        cardRadius: 14,
        cardPadding: 14,
        cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
        cardBlur: GlassMaterial.cardBlur(),
        cardBorderW: GlassMaterial.cardBorderWidth(),
        cardBorderC: GlassMaterial.borderColor(),
        cardMargin: { bottom: 10 }
      }) {
        Column() {
          Row() {
            Text(T('图书馆公告'))
              .fontSize(14)
              .fontWeight(this.weight(false))
              .fontColor($r('app.color.text_primary'))
              // 标题吃权重让位：多语言下标题一变长，右侧「查看全部」就被顶出卡片右边界
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(T('查看全部'))
              .fontSize(11)
              .fontColor(Theme.colorOf(this.themeColor))
              .maxLines(1)
              .margin({ left: 8 })
              .onClick(() => {
                this.openUrl(LibPublicApi.NOTICE.listUrl, T('图书馆公告'));
              })
          }
          .width('100%')

          if (this.libNotices.length === 0) {
            Text(this.pubLoading ? T('正在加载…') : T('暂无公告'))
              .fontSize(11)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
              .width('100%')
              .margin({ top: 8 })
          } else {
            ForEach(this.libNotices, (n: LibPublicItem) => {
              Row() {
                Text(n.title)
                  .fontSize(12)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                Text(n.date.length >= 10 ? n.date.substring(5) : n.date)
                  .fontSize(10)
                  .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                  .margin({ left: 8 })
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
              .padding({ top: 8, bottom: 8 })
              .onClick(() => {
                this.openPublicNotice(n);
              })
            }, (n: LibPublicItem) => `pn_${n.url}`)
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }

      // 快捷入口
      MaterialCard({
        cardRadius: 14,
        cardPadding: 4,
        cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
        cardBlur: GlassMaterial.cardBlur(),
        cardBorderW: GlassMaterial.cardBorderWidth(),
        cardBorderC: GlassMaterial.borderColor(),
        cardMargin: { bottom: 10 }
      }) {
        Column() {
          this.linkRow(T('馆藏检索'), T('按书名/作者/ISBN 查馆藏与借阅状态'), () => {
            this.openUrl('https://meta.njmu.edu.cn/space/index', T('馆藏检索'));
          })
          Divider().color($r('app.color.divider')).margin({ left: 12, right: 12 })
          this.linkRow(T('培训课件'), T('数据库使用与检索技巧视频'), () => {
            this.openUrl(LibPublicApi.TRAIN_URL, T('培训课件'));
          })
          Divider().color($r('app.color.divider')).margin({ left: 12, right: 12 })
          this.linkRow(T('图书馆网页版'), T('续借失败或需要更多操作时使用'), () => {
            this.openWeb();
          })
        }
        .width('100%')
      }
    }
    .width('100%')
  }

  /** 借阅规则条（circrules 实测：借期 90 天 / 上限 20 册 / 可续借） */
  @Builder
  ruleCard() {
    MaterialCard({
      cardRadius: 14,
      cardPadding: 14,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardMargin: { bottom: 10 }
    }) {
      Column() {
        Text(T('借阅规则'))
          .fontSize(14)
          .fontWeight(this.weight(false))
          .fontColor($r('app.color.text_primary'))
          .width('100%')
        Row() {
          if (this.circ !== null && this.circ.lendDay > 0) {
            this.ruleChip(`${T('借期')} ${this.circ.lendDay} ${T('天')}`)
          }
          if (this.circ !== null && this.circ.limitLendCount > 0) {
            this.ruleChip(`${T('上限')} ${this.circ.limitLendCount} ${T('册')}`)
          }
          if (this.circ !== null) {
            this.ruleChip(this.circ.canRenew === 1 ? T('可续借') : T('不可续借'))
          }
        }
        .width('100%')
        .margin({ top: 8 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  ruleChip(text: string) {
    Text(text)
      .fontSize(10)
      .fontColor(Theme.colorOf(this.themeColor))
      .backgroundColor($r('app.color.bg_chip'))
      .borderRadius(6)
      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
      .margin({ right: 6 })
  }

  @Builder
  linkRow(title: string, desc: string, onTap: () => void) {
    Row() {
      Column() {
        Text(title)
          .fontSize(13)
          .fontColor($r('app.color.text_primary'))
        Text(desc)
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .margin({ top: 2 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Image($r('app.media.chevron_right'))
        .width(13)
        .height(13)
        .fillColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 10, right: 10, top: 10, bottom: 10 })
    .onClick(() => {
      onTap();
    })
  }

  /** 骨架屏（静态，不做呼吸动画：Scroll 里自循环动画会持续触发整页 build） */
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
      this.skelBar('72%', 14)
      this.skelBar('44%', 12)
      this.skelBar('88%', 10)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius(16)
    .margin({ bottom: 12 })
  }

  @Builder
  loginCard() {
    MaterialCard({
      cardRadius: 16,
      cardPadding: 20,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardMargin: { top: 12 }
    }) {
      Column() {
        Text(this.ssoDead ? T('统一认证登录已过期') : T('图书馆登录已失效'))
          .fontSize(15)
          .fontWeight(this.weight(true))
          .fontColor($r('app.color.text_primary'))
        Text(this.ssoDead
          ? T('图书馆需要统一认证登录态，请重新登录一次')
          : T('图书馆复用统一认证登录态，重新登录一次即可继续使用（不会再次要求输入密码）'))
          .fontSize(12)
          .lineHeight(18)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
          .margin({ top: 8 })
        Text(this.ssoDead ? T('图书馆（网页版）') : T('重新登录'))
          .fontSize(13)
          .fontColor($r('app.color.brand_on'))
          .backgroundColor(Theme.colorOf(this.themeColor))
          .borderRadius(14)
          .padding({ left: 16, right: 16, top: 7, bottom: 7 })
          .margin({ top: 14 })
          .onClick(() => {
            // 统一认证走原生接不通时，最稳的办法是让网页版真登录一次：
            // WebView 完成后把 meta 域会话回写给 LibApi，原生接口立刻可用（7 天内无感）。
            if (this.ssoDead) {
              this.openWebLib();
            } else {
              this.relogin();
            }
          })
          // 智慧屏：登录失效卡上唯一的出口，必须可获焦
          .focusable(true)
          .focusOnTouch(false)
          .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
        if (!this.ssoDead) {
          Text(T('图书馆（网页版）'))
            .fontSize(12)
            .fontColor(Theme.colorOf(this.themeColor))
            .margin({ top: 12 })
            .onClick(() => {
              this.openWeb();
            })
        }
        if (this.diagMsg.length > 0) {
          Text(this.diagMsg)
            .fontSize(9)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .width('100%')
            .margin({ top: 10 })
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  private isEmptyAll(): boolean {
    return this.readerName.length === 0 && this.loans.length === 0 && this.hists.length === 0;
  }

  /**
   * 超宽窗口的内容最大宽度；返回 '100%' 表示不限制。
   * 必须真读一次 this.uiSizeClass —— 静态值不在响应式依赖图里，不读就不重排。
   */
  private contentCap(): Length {
    const s: string = this.uiSizeClass;
    const cap: number = DeviceForm.contentMaxWidth();
    return cap > 0 ? cap : '100%';
  }

  build() {
    NavDestination() {
      Stack() {
        WallpaperFill()
        Column() {
          ImmersiveShift({ shiftH: this.getUIContext().px2vp(this.topInsetPx) + 60 }) {
            this.header()
          }
          if (this.loading && this.isEmptyAll()) {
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
          } else if (this.loginNeeded && this.isEmptyAll()) {
            Column() {
              this.loginCard()
            }
            .width('100%')
            .padding({ left: 16, right: 16 })
            .layoutWeight(1)
          } else if (this.errorMsg.length > 0 && this.isEmptyAll()) {
            Column() {
              EmptyTip({ text: this.errorMsg })
              Text(T('重试'))
                .fontSize(13)
                .fontColor(Theme.colorOf(this.themeColor))
                .padding({ top: 10 })
                .onClick(() => {
                  this.loading = true;
                  this.refresh();
                })
                // 智慧屏：加载失败时唯一的出口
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
                  // 离线提示：在借 / 历史 / 服务全部来自磁盘缓存，不给年龄说明用户会以为
                  // 「今天还的书没同步」或「服务列表空了」
                  if (!this.netOnline && !JwApi.USE_MOCK) {
                    OfflineBar({
                      detail: this.offlineDetail(),
                      onAction: () => {
                        this.onRefresh();
                      }
                    })
                  }
                  if (this.loginNeeded) {
                    this.staleBanner()
                  }
                  this.readerCard()
                  this.overviewCard()
                  this.segBar()

                  if (this.seg === SEG_LOAN) {
                    this.loansPane()
                  } else if (this.seg === SEG_HIST) {
                    this.histPane()
                  } else {
                    this.servicePane()
                  }

                  if (this.fetchedAt > 0) {
                    Text(`${T('数据更新于')} ${DateUtil.format(new Date(this.fetchedAt))} ${T('（下拉可刷新）')}`)
                      .fontSize(9)
                      .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                      .width('100%')
                      .textAlign(TextAlign.Center)
                      .margin({ top: 6 })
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
              // 沉浸：顶栏跟着列表滑走（key 唯一）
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
            // 超宽窗口：内容列收窄居中（分段器在 Scroll 内部，会一起跟随）。
            // 链上原来没有 width，百分比限宽需要确定基准，必须补。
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
