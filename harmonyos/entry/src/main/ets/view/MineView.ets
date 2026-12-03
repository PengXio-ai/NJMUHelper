/**
 * 我的：学业概览 + 常用功能 + 设置
 *
 * 卡片外观接入（照首页 HomeView 的写法推广）：
 *  - 卡片统一用 `MaterialCard` 承载，材质层在卡片内部、位于内容之下；材质生效时卡片自身的
 *    底色/磨砂/亮边/阴影一并让出，因此每张卡片只有一层视觉（就是沉浸光感材质本身），
 *    关闭光感则回落为原来的纯色/毛玻璃卡片；
 *  - 卡片之间的间距走 `cardMargin`（迁移前挂在卡片自身的 margin），卡片内边距走 `cardPadding`
 *    或内部内容容器的 padding（承载层才能铺满整张卡片）；
 *  - 设置行整卡（外观设置 / 常用功能 / 校园服务 / 设置）各作为一张材质卡，行与行之间的
 *    Divider 与 SettingRow 点击行为原样保留；
 *  - 半模态弹窗（恢复备份）内容套 `MaterialSheetPanel`，`bindSheet` 显式 `backgroundColor: Color.Transparent`。
 */
import { promptAction, mediaquery } from '@kit.ArkUI';
import { ResponsiveUtil } from '../common/ResponsiveUtil';
import { DeviceForm } from '../common/DeviceForm';
import { NavImmersive } from '../common/NavImmersive';
import { common, contextConstant, ConfigurationConstant, Want } from '@kit.AbilityKit';
import { storageStatistics, fileIo, picker, fileUri } from '@kit.CoreFileKit';
import { isEncryptedBackup, encryptBackup, decryptBackup, sha256Hex } from '../common/BackupCrypto';
import { webview } from '@kit.ArkWeb';
import { JwApi } from '../api/JwApi';
import { LibApi } from '../api/LibApi';
import { LibPublicApi } from '../api/LibPublicApi';
import { EcardApi } from '../api/EcardApi';
import { NewsApi } from '../api/NewsApi';
import { NoticeApi } from '../api/NoticeApi';
import { NoticeFeed } from '../api/NoticeFeed';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { DataStore, ImportResult } from '../common/DataStore';
import { NetState } from '../common/NetState';
import { NotifySettings } from '../common/NotifySettings';
import { AntiPeepManager } from '../common/AntiPeepManager';
import { PrivacyShield, SensitiveText } from '../common/PrivacyShield';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { ChevronRight } from './common/ChevronRight';
import { BackButton } from './common/BackButton';
import { Interact } from './common/Interact';
import { WallpaperTone } from '../common/WallpaperTone';
import { Immersive } from './common/Immersive';
import { AcademicReport, OverallGradeStats, OverallGrades, UserProfile } from '../model/Models';
import { EMPTY_REPORT } from '../model/Empty';
import { BarTitle, SettingRow, SettingSwitchRow } from './common/UiKit';
import { FormRefresh } from '../form/FormRefresh';
import { MineTitleBar } from './common/TabTitleBar';
// 沉浸光感：卡片统一走 MaterialCard（材质承载层在卡片内容之下，材质生效时卡片底色/磨砂/亮边/阴影一并让出，
// 所以每张卡只有一层视觉），胶囊按钮走 MaterialButton，半模态弹窗内容走 MaterialSheetPanel
import { MaterialCard, MaterialSheetPanel } from './common/MaterialCard';
import { MaterialButton } from './common/MaterialButton';
import { LoginStatusModule } from './common/LoginStatusModule';
import { sheetBlurStyle } from '../common/SystemMaterial';
import { I18n, T } from '../common/I18n';
import { LogStore } from '../common/LogStore';

@Component
export struct MineView {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  /** 会话过期标记（驱动登录状态文案实时刷新） */
  @StorageProp('sessionExpired') sessionExpiredFlag: boolean = false;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  /** 响应式依赖：玻璃/灰字设置变化时触发本页重渲染（取值经 GlassMaterial 静态方法读取） */
  @StorageProp('glassStrength') glassStrength: number = 70;
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  /** 灰字广播依赖登记：根容器 opacity 恒真表达式登记依赖，广播时本页重算灰字色 */
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 壁纸亮度（文字自适应用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅（custom 调值触发重渲染） */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /** 日志调试开关（AppStorage 响应式）：开启后显示「日志详情」入口 */
  @StorageProp('logEnabled') logEnabled: boolean = false;
  /** 日志收集状态（AppStorage 响应式）：收集中=亮绿灯，暂停=灰灯 */
  @StorageProp('logCollecting') logCollecting: boolean = true;
  @StorageLink('showAvatar') showAvatar: boolean = false;
  /** 全局壁纸 id（我的页入口显示当前状态） */
  @StorageProp('wallpaperId') wallpaperId: string = 'none';
  @State report: AcademicReport = EMPTY_REPORT;
  /** 防窥探测结论：0 未知 / 1 已开启 / 2 未开启 / 3 需系统授权 / 4 本机不支持 / 5 异常 */
  @StorageProp('peepCap') peepCap: number = 0;
  /** 通知与提醒状态摘要（设置行右侧） */
  @State notifySummary: string = '';
  /** 设置页改动广播：本页是常驻 Tab，不重新挂载，靠它刷新摘要 */
  @Watch('onNotifyRev') @StorageProp('notifyRev') notifyRev: number = 0;
  /** 总体成绩统计（学业总评成绩/累计绩点回退来源；xsxyqk 学业情况接口本校未部署，report 常缺数据） */
  @State ovrStats: OverallGradeStats | null = null;
  @State loaded: boolean = false;
  /**
   * 登录状态模块的刷新触发器（自增即让子组件重取数据）。
   *
   * 每次 `load()` 里自增：该函数本就是「进入本页 / 下拉刷新」的统一入口，
   * 复用它可以零成本地把令牌剩余天数、上次续期时刻、自动续期开关的最新值带进来。
   * 不做定时轮询 —— 显示的是天级粒度信息，多刷也没有新信息。
   */
  @State loginStatusTick: number = 0;
  @State syncing: boolean = false;
  @State photo: string = '';
  @State cacheSizeText: string = T('计算中…');
  @State isLandscape: boolean = false;
  /** 窗口档位（超宽窗口上限宽用） */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  /** 窗口列数（平板竖屏 / 折叠展开也给两列）：变化时重算布局 */
  @StorageProp('uiColumns') @Watch('applyLayout') uiColumns: number = 1;
  /** 恢复备份：半模态面板 */
  @State showBackupSheet: boolean = false;
  /** 备份面板阶段：menu（说明+入口） / exportPwd（设置导出密码） / importPwd（输入导入密码） */
  @State backupStage: string = 'menu';
  /** 备份密码输入（导出/导入共用，确认后清空） */
  @State backupPassword: string = '';
  /** 导出时的二次确认密码（只用于 exportPwd 阶段）：看不见的输入框输一次就等于赌 */
  @State backupPwdConfirm: string = '';
  /** 密码是否明文回显（导出/导入共用同一个开关） */
  @State backupPwdVisible: boolean = false;
  /**
   * 密码面板的内联错误文案。
   *
   * 为什么不用 toast：toast 两秒就没了，而这里要告诉用户「是哪个框、错在哪」——
   * 「两次不一致」「至少 6 位」「密码错误还剩几次」都得停在那儿给他看。
   */
  @State backupPwdError: string = '';
  /** 导入密码连续失败次数（用于给「还剩几次」与「建议重选文件」的分级提示） */
  @State importPwdTries: number = 0;
  /** 待解密的导入备份容器字节（picker 选中后暂存，密码确认后消费） */
  private pendingZipBytes: Uint8Array = new Uint8Array(0);
  /** 备份导出/导入进行中：防重入（加密与写盘都是同步重活，连点两次会做两遍） */
  @State private backupBusy: boolean = false;
  /** 上次成功导出的时间文案（空串 = 从未导出） */
  @State private backupAtText: string = '';
  /** 导入预检摘要（导出时间 / 条目数 / 体积），confirmImport 阶段显示 */
  @State private pendingBackupInfo: string = '';
  /** 预检通过、待落盘的备份 JSON 文本（confirmImport 阶段暂存，取消时丢弃） */
  private pendingBackupText: string = '';
  /**
   * 备份文件体积上限。
   *
   * 解密链路会同时持有「文件字节 + 明文 + 解密结果」三份，50MB 的备份在低端机上就是一次
   * 150MB 的瞬时分配。用户真实备份（全部 JSON 缓存）通常只有几百 KB~几 MB，
   * 给到 32MB 已经远超正常值；再大基本都是选错了文件（比如挑了个视频）。
   */
  private static readonly MAX_BACKUP_BYTES: number = 32 * 1024 * 1024;
  /**
   * 导出密码长度下限 6 位。
   *
   * 这个密码是备份文件的**唯一钥匙**：密钥由 `SHA-256(盐 + '|' + 密码)` 现算，App 里
   * 不存任何校验值也不存密码本身 —— 忘了就是永久打不开。所以下限要挡的是「一位数字」
   * 这种等于没加密的输入，而不是给别人制造门槛。上限 64 位纯粹防手滑粘贴整段文本。
   */
  private static readonly PWD_MIN: number = 6;
  private static readonly PWD_MAX: number = 64;
  /**
   * 导入密码连续失败上限。
   *
   * 本地 tag 校验没有限流，可以无限试；但用户无限试的收益极低（大概率是记错了），
   * 成本却是反复阻塞 UI 线程做 SHA-256。到顶只提示「重选文件/确认密码」。
   */
  private static readonly IMPORT_TRIES_MAX: number = 5;
  /** SHA-256 算法自检是否已通过（每次导出都重算一遍纯属浪费） */
  private static shaProbed: boolean = false;
  private landscapeListener: mediaquery.MediaQueryListener | null = null;
  /** 窗口宽度断点监听（PC 窗口缩放时切换布局） */
  private wideListener: mediaquery.MediaQueryListener | null = null;
  /** 当前窗口是否横向 / 是否宽 ≥ 600vp（两者组合出布局判定） */
  private landscapeMq: boolean = false;
  private wideMq: boolean = false;
  /** 缓存大小延迟重算的定时器句柄（-1 表示无）；离开页面时必须清掉，否则回调持有已销毁组件 */
  private cacheTimer: number = -1;
  /** 正文是否已可渲染（false = 只画骨架，见 mineSkeleton 的说明） */
  @State bodyReady: boolean = false;
  /** 本页是否已经完整渲染过一次（进程内）：第二次进来直接到位，不再走骨架 */
  private static warmed: boolean = false;
  /** 「离开时自动遮挡」/「隐藏敏感数字」两个开关已随「页面保护」页迁走，本页只留摘要（见 protectSummary） */
  /** 打码开关版本号（订阅它，本页所有走 SensitiveText 的数值才跟着刷新） */
  @StorageProp('privacyRev') privacyRev: number = 0;
  onLogout: () => void = () => {
  };
  /** 前往登录页（不退出登录，从"我的"页退出弹窗第二项触发） */
  onGotoLogin: () => void = () => {
  };

  /** 当前主题显示名（三色枚举 / 自定义 hex 原样大写） */
  private themeNameText(): string {
    const t: string = this.themeColor;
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

  /** 壁纸摘要（跟随全局 wallpaperId 实时刷新） */
  private wallpaperValueText(): string {
    const id: string = this.wallpaperId;
    if (id === 'none' || id.length === 0) {
      return T('未设置');
    }
    if (id.startsWith('c:')) {
      return T('自定义');
    }
    return `内置 ${id.substring(1)}`;
  }

  /** 外观设置行右侧摘要：主题色 · 壁纸状态（未设置壁纸时只显示主题色） */
  private personaValueText(): string {
    const wp: string = this.wallpaperValueText();
    if (wp === '未设置') {
      return this.themeNameText();
    }
    return `${this.themeNameText()} · ${wp}`;
  }

  /**
   * 「离线与缓存」行右侧摘要：数据有多旧 + 当前是不是没网。
   *
   * 这是首页离线条之外**唯一**能看到"数据新鲜度"的入口 —— 用户在设置里排障时
   * 往往不在首页，看不到那条提示。没有缓存（从没成功拉过）时显示"暂无缓存"。
   */
  private syncAgeText(): string {
    const age: string = NetState.cacheAgeText();
    if (!NetState.online()) {
      return age.length > 0 ? `${T('离线')} · ${age}` : T('离线');
    }
    return age.length > 0 ? age : T('暂无缓存');
  }

  /** 切换应用颜色模式：使 $r() 资源（文字/背景）与深色状态一致，保证可读性 */
  private applyColorMode(dark: boolean): void {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      ctx.getApplicationContext()
        .setColorMode(dark ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
          : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
    } catch (e) {
      // ignore
    }
    // 深色模式变化 → 卡片沾色/页面背景派生色重算并广播（订阅端即时刷新）
    AppearanceStore.broadcastDerived();
  }

  /**
   * 防窥状态文案与「拉起系统防窥设置」的交互都已随「页面保护」页迁走
   * （见 view/PageProtectPage.ets 的 peepText / onPeepTap）。
   * 本页只保留一句摘要，不再各自实现一套，避免两处状态口径漂移。
   */

  /** 刷新"通知与提醒"状态摘要 */
  private refreshNotifySummary(): void {
    this.notifySummary = NotifySettings.summary();
  }

  /** 设置页改了开关 / 参数 → 摘要立即重算 */
  private onNotifyRev(): void {
    this.refreshNotifySummary();
  }

  aboutToAppear(): void {
    // 预热防窥探测：结论写 AppStorage 的 peepCap，设置行据此显示真实状态
    AntiPeepManager.warmUp();
    // 上次成功导出的时间（「恢复备份」行右侧摘要；0 = 从未导出）
    const lastAt: number = Number(DataStore.get('last_backup_at'));
    this.backupAtText = lastAt > 0 ? MineView.stampText(lastAt) : '';
    this.load();
    this.listenLandscape();
    // 首帧降载（见 mineSkeleton）：首次进入时先让切页动画跑起来，再把 2000 行正文一次建好；
    // 之后每次进入都直接到位。缓存大小是磁盘 IO 回调，一起挪到延后阶段，避免和动画抢帧。
    if (MineView.warmed) {
      this.bodyReady = true;
      this.refreshCacheSize();
    } else {
      this.cacheTimer = setTimeout(() => {
        this.cacheTimer = -1;
        this.bodyReady = true;
        MineView.warmed = true;
        this.refreshCacheSize();
      }, 150);
    }
  }

  aboutToDisappear(): void {
    // 注销 MediaQuery 监听（只置 null 不会取消注册，回调会持续持有已销毁的组件）
    if (this.landscapeListener !== null) {
      this.landscapeListener.off('change');
      this.landscapeListener = null;
    }
    if (this.wideListener !== null) {
      this.wideListener.off('change');
      this.wideListener = null;
    }

    // 清掉缓存大小重算的延迟任务
    if (this.cacheTimer !== -1) {
      clearTimeout(this.cacheTimer);
      this.cacheTimer = -1;
    }

    this.landscapeListener = null;
    this.wideListener = null;
  }

  /** 监听窗口尺寸/方向变化：窗口缩放或旋转时实时切换布局（判定规则见 ResponsiveUtil） */
  private listenLandscape(): void {
    const mq = this.getUIContext().getMediaQuery();
    this.landscapeMq = mq.matchMediaSync(ResponsiveUtil.QUERY_LANDSCAPE).matches;
    this.wideMq = mq.matchMediaSync(ResponsiveUtil.QUERY_WIDE).matches;
    this.applyLayout();
    this.landscapeListener = mq.matchMediaSync(ResponsiveUtil.QUERY_LANDSCAPE);
    this.landscapeListener.on('change', (res: mediaquery.MediaQueryResult) => {
      this.landscapeMq = res.matches;
      this.applyLayout();
    });
    this.wideListener = mq.matchMediaSync(ResponsiveUtil.QUERY_WIDE);
    this.wideListener.on('change', (res: mediaquery.MediaQueryResult) => {
      this.wideMq = res.matches;
      this.applyLayout();
    });
  }

  /** 两列判定：宽 ≥ 600vp 即两列（平板竖屏、折叠展开也算），未测量时退回 mediaquery */
  private applyLayout(): void {
    if (this.uiColumns >= 2) {
      this.isLandscape = true;
      return;
    }
    this.isLandscape = this.wideMq;
  }

  /** 异步刷新缓存大小（MB）
   * OS 不会立即回收磁盘空间，所以清完缓存后延迟 500ms 再读两次，
   * 让 DataStore 写回 / 系统回收都发生之后再显示新值。
   */
  /** 异步读取应用缓存大小并格式化显示（MB/KB） */
  private refreshCacheSize(delayMs: number = 0): void {
    if (delayMs > 0) {
      this.cacheSizeText = T('计算中…');
      if (this.cacheTimer !== -1) {
        clearTimeout(this.cacheTimer);
      }
      this.cacheTimer = setTimeout(() => {
        this.cacheTimer = -1;
        this.refreshCacheSize(0);
      }, delayMs);
      return;
    }
    storageStatistics.getCurrentBundleStats().then((stats) => {
      const mb: number = stats.cacheSize / 1024 / 1024;
      this.cacheSizeText = mb < 0.1 ? `${(stats.cacheSize / 1024).toFixed(1)} KB` : `${mb.toFixed(2)} MB`;
    }).catch(() => {
      this.cacheSizeText = '0 MB';
    });
  }

  /** 递归清空目录下全部内容（文件/子目录），用于清理 WebView 磁盘缓存等 */
  private clearDirRecursive(dir: string): void {
    let names: string[] = [];
    try {
      names = fileIo.listFileSync(dir);
    } catch (e) {
      // 目录不存在等情况直接忽略
      return;
    }
    for (const name of names) {
      const child: string = `${dir}/${name}`;
      // 跳过 WebView Cookie 目录（教务登录会话依赖，与 DailyNic 不同：本应用必须保留 Cookie）
      if (name === 'Cookies' && child.indexOf('/web/') >= 0) {
        continue;
      }
      try {
        const stat: fileIo.Stat = fileIo.statSync(child);
        if (stat.isDirectory()) {
          this.clearDirRecursive(child);
          fileIo.rmdirSync(child);
        } else {
          fileIo.unlinkSync(child);
        }
      } catch (e) {
        // 单个文件失败不影响整体（如 WebView 正在占用）
      }
    }
  }

  /**
   * 清除各业务模块的**内存/落盘数据缓存**（保留登录态）。
   *
   * 与 clearAllCache 的分工：那个只删磁盘文件（WebView HTTP 缓存、导出临时文件），
   * DataStore 里的接口缓存是明文键值，删不掉，必须逐个模块点名清。
   * 注意一律走 xxx.clearDataCache() 这类「不碰会话」的口子 ——
   * 图书馆的 clearCache() 会连 meta-opac.session 一起丢，用户得重新登录，
   * 而本入口明确承诺「保留登录信息」。
   */
  private clearModuleCaches(): void {
    // 新闻：内存正文 + 磁盘正文（filesDir/news_html）一起清，缩略图地址表与收藏保留
    NewsApi.clearDataCache();
    NoticeApi.clearCache();
    NoticeFeed.clearCache();
    LibPublicApi.clearCache();
    LibApi.clearDataCache();
    // 一卡通：只清余额/流水缓存，会话与「记住查询密码」保留（同上面「不碰会话」的口径）
    EcardApi.clearDataCache();
  }

  /** 清除应用全部缓存（模块级 + 应用级，EL1 + EL2 四个缓存目录，官方文档思路） */
  private clearAllCache(): void {
    const cacheDirs: string[] = [];
    try {
      const curContext: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const originArea: contextConstant.AreaMode = curContext.area;

      // 1. 模块级当前加密级别的缓存目录（默认 EL2）
      cacheDirs.push(curContext.cacheDir);

      // 2. 切换 area 获取另一个加密级别的模块级缓存目录
      if (originArea === contextConstant.AreaMode.EL2) {
        curContext.area = contextConstant.AreaMode.EL1;
      } else {
        curContext.area = contextConstant.AreaMode.EL2;
      }
      cacheDirs.push(curContext.cacheDir);
      // 恢复原始加密级别
      curContext.area = originArea;

      // 3. 获取应用级 Context 的缓存目录
      const applicationContext: common.ApplicationContext = curContext.getApplicationContext();
      const originAppArea: contextConstant.AreaMode = applicationContext.area;
      cacheDirs.push(applicationContext.cacheDir);

      // 4. 切换应用级 area 获取另一个加密级别的缓存目录
      if (originAppArea === contextConstant.AreaMode.EL2) {
        applicationContext.area = contextConstant.AreaMode.EL1;
      } else {
        applicationContext.area = contextConstant.AreaMode.EL2;
      }
      cacheDirs.push(applicationContext.cacheDir);
      // 恢复原始加密级别
      applicationContext.area = originAppArea;
    } catch (e) {
      // 获取目录失败时退化为仅当前 cacheDir
      try {
        const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
        cacheDirs.push(ctx.cacheDir);
      } catch (e2) {
        // ignore
      }
    }

    // 5. 逐个清除所有缓存目录
    for (let i = 0; i < cacheDirs.length; i++) {
      this.clearDirRecursive(cacheDirs[i]);
    }
  }

  /** 释放 WebView 内存（参考 DailyNic_HMOS：trimMemoryByPressureLevel） */
  private trimWebMemory(): void {
    try {
      webview.WebviewController.trimMemoryByPressureLevel(webview.PressureLevel.MEMORY_PRESSURE_LEVEL_MODERATE);
    } catch (e) {
      // ignore
    }
  }

  /** 让出一帧：同步打包/加密会把提示文案与按钮状态一起冻在上一帧 */
  private async yieldFrame(): Promise<void> {
    await new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, 16);
    });
  }

  /** 体积文案：B / KB / MB */
  private static sizeText(bytes: number): string {
    if (bytes < 1024) {
      return `${bytes} B`;
    }
    if (bytes < 1024 * 1024) {
      return `${Math.round(bytes / 1024)} KB`;
    }
    return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
  }

  /**
   * 导出备份：全部应用信息 → .xnd 加密容器（纯 ArkTS 实现，密码保护）。
   *
   * 全流程异步化：`exportAll` + `encryptBackup` 是同步重活（加密按 32 字节一次 SHA-256，
   * 几百 KB 的备份就要几万次摘要），过去整段跑在点击回调里 —— 选文件对话框弹出前
   * 界面是彻底冻住的，用户以为没点上，于是再点一次，等于做两遍。
   */
  private async exportBackup(password: string): Promise<void> {
    if (this.backupBusy) {
      this.getUIContext().getPromptAction().showToast({ message: T('正在处理，请稍候') });
      return;
    }
    this.backupBusy = true;
    try {
      // 真机算法自检：纯 JS SHA-256 标准向量（'abc'）——异常时直接暴露真实摘要便于定位。
      // 通过一次后不再重算：它验的是算法实现，与本次备份内容无关。
      if (!MineView.shaProbed) {
        const probe: string = sha256Hex('abc');
        if (probe !== 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad') {
          this.getUIContext().getPromptAction().showToast({ message: `算法自检失败：${probe.slice(0, 16)}` });
          return;
        }
        MineView.shaProbed = true;
      }
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const d: Date = new Date();
      const stamp: string = `${d.getFullYear()}${(d.getMonth() + 1).toString().padStart(2, '0')}${d.getDate().toString().padStart(2, '0')}_${d.getHours().toString().padStart(2, '0')}${d.getMinutes().toString().padStart(2, '0')}`;
      this.getUIContext().getPromptAction().showToast({ message: T('正在打包备份…') });
      // 先把提示画出来，再做同步打包（否则提示与卡顿一起到达，等于没有提示）
      await this.yieldFrame();
      // 打包备份数据：应用全部信息（设置项 + 数据缓存 + 个人化内容；不含账号、密码与登录 Cookie）
      const payloadObj: Record<string, string> = DataStore.exportAll();
      const entries: number = Object.keys(payloadObj).length;
      if (entries === 0) {
        this.getUIContext().getPromptAction().showToast({ message: T('没有可导出的数据') });
        return;
      }
      const payload: string = JSON.stringify(payloadObj);
      const d2: Date = new Date();
      const exportTs: string = `${d2.getFullYear()}-${(d2.getMonth() + 1).toString().padStart(2, '0')}-${d2.getDate().toString().padStart(2, '0')} ${d2.getHours().toString().padStart(2, '0')}:${d2.getMinutes().toString().padStart(2, '0')}`;
      const data: Record<string, string> = {
        'app': 'njmu-helper',
        'type': 'full-backup',
        'version': '2',
        'exportedAt': exportTs,
        'entries': `${entries}`,
        'appVersion': AppState.appVersion,
        'themeColor': Theme.current(),
        'payload': payload
      };
      const content: string = JSON.stringify(data);
      // 生成加密容器字节（其他软件无法打开，导入须输密码）
      const enc: Uint8Array = encryptBackup(content, password);
      // roundtrip 自检：立即解密比对，锁定「生成即坏」还是「文件写读环节坏」
      try {
        const rt: string = decryptBackup(enc, password);
        if (rt !== content) {
          this.getUIContext().getPromptAction().showToast({ message: T('导出自检失败（加解密不一致），请重试') });
          return;
        }
      } catch (e) {
        this.getUIContext().getPromptAction().showToast({ message: T('导出自检失败（解密异常），请重试') });
        return;
      }
      // 用户选位置保存 .xnd
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = [`njmu-helper_backup_${stamp}.xnd`];
      options.fileSuffixChoices = ['.xnd'];
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
      const uris: string[] = await docPicker.save(options);
      if (uris.length === 0) {
        this.getUIContext().getPromptAction().showToast({ message: T('已取消导出') });
        return;
      }
      let file: fileIo.File | null = null;
      try {
        file = fileIo.openSync(uris[0], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
        fileIo.writeSync(file.fd, enc.buffer);
      } finally {
        // fd 必须在这里关：写中途抛异常时老代码会漏一个句柄，反复重试迟早耗尽
        if (file !== null) {
          try {
            fileIo.closeSync(file);
          } catch (e) {
            // 已关闭 / 文件被回收：忽略
          }
        }
      }
      // 回读自检：确认落盘文件完整（排除写读环节问题）
      const back: Uint8Array = this.readFileBytes(uris[0]);
      if (back.length !== enc.length) {
        this.getUIContext().getPromptAction().showToast({ message: T('备份文件写入异常（回读长度不一致），请重试') });
        return;
      }
      this.getUIContext().getPromptAction().showToast({
        message: T('备份已导出：{0} 项数据，{1}', entries, MineView.sizeText(enc.length))
      });
      // 记一笔，供「恢复备份」行显示上次导出时间
      const now: number = Date.now();
      DataStore.put('last_backup_at', `${now}`);
      this.backupAtText = MineView.stampText(now);
    } catch (e) {
      const em: string = (e as Error).message ?? '';
      this.getUIContext().getPromptAction().showToast({
        message: em.length > 0 ? T('导出失败：{0}', em) : T('导出失败')
      });
    } finally {
      this.backupBusy = false;
    }
  }

  /** 导入备份：选择文件（加密容器 / 旧版明文 txt）→ 预检摘要 → 密码 → 确认恢复 */
  private async importBackup(): Promise<void> {
    if (this.backupBusy) {
      this.getUIContext().getPromptAction().showToast({ message: T('正在处理，请稍候') });
      return;
    }
    this.backupBusy = true;
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.fileSuffixFilters = ['xnd', 'txt'];
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
      const uris: string[] = await docPicker.select(options);
      if (uris.length === 0) {
        this.getUIContext().getPromptAction().showToast({ message: T('已取消导入') });
        return;
      }
      // 与旧 txt 导入一致：经 FileUri.path 打开（picker uri 直开存在兼容风险）
      const path: string = new fileUri.FileUri(uris[0]).path;
      const bytes: Uint8Array = this.readFileBytes(path);
      if (bytes.length === 0) {
        this.getUIContext().getPromptAction().showToast({ message: T('备份文件为空') });
        return;
      }
      if (isEncryptedBackup(bytes)) {
        // 加密容器：暂存字节，弹密码输入面板（重新打开备份面板切到 importPwd 阶段）
        this.pendingZipBytes = bytes;
        this.backupPassword = '';
        this.backupPwdError = '';
        this.backupPwdVisible = false;
        // 每次重新选文件都从 0 开始数：上一次的失败次数属于上一份文件
        this.importPwdTries = 0;
        this.backupStage = 'importPwd';
        this.showBackupSheet = true;
        return;
      }
      // 旧版明文 txt 备份（v1/v2）：同样走预检 —— 过去是选完就直接覆盖，
      // 误选一个同名 txt 就把当前数据整块冲掉，且无法撤回。
      this.stageImportPreview(fileIo.readTextSync(path));
    } catch (e) {
      const em: string = (e as Error).message ?? '';
      this.getUIContext().getPromptAction().showToast({
        message: em.length > 0 ? T('导入失败：{0}', em) : T('导入失败，文件格式不正确')
      });
    } finally {
      this.backupBusy = false;
    }
  }

  /** 备份内容预检：格式校验 + 摘要（导出时间 / 条目数 / 体积），通过后进入确认阶段 */
  private stageImportPreview(content: string): void {
    const info: string = this.previewBackup(content);
    if (info.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: T('不是有效的备份文件') });
      return;
    }
    this.pendingBackupText = content;
    this.pendingBackupInfo = info;
    this.backupStage = 'confirmImport';
    this.showBackupSheet = true;
  }

  /** 解析备份头部生成摘要；格式不合法返回空串（调用方据此提示） */
  private previewBackup(content: string): string {
    try {
      const obj: Record<string, string> = JSON.parse(content) as Record<string, string>;
      const btype: string = obj['type'] ?? '';
      if (obj['app'] !== 'njmu-helper' || (btype !== 'full-backup' && btype !== 'schedule-backup')) {
        return '';
      }
      if (btype === 'schedule-backup') {
        return T('旧版课表备份：仅包含课程表内容与课表设置，恢复后会覆盖当前课程表。');
      }
      const payloadText: string = obj['payload'] ?? '{}';
      const payload: Record<string, string> = JSON.parse(payloadText) as Record<string, string>;
      const n: number = Object.keys(payload).length;
      if (n === 0) {
        return '';
      }
      const at: string = obj['exportedAt'] ?? '';
      const kb: number = Math.max(1, Math.round(payloadText.length / 1024));
      // 分句拼装而不是写成一条含 \n 的长文案：长文案进词表后是个带转义的大 key，
      // 翻译时极易把换行写坏（多一行空白/少一行），单句 key 各自可译、可复用。
      const l1: string = T('导出时间：{0}', at.length > 0 ? at : T('未知'));
      const l2: string = T('数据条目：{0} 项（约 {1} KB）', n, kb);
      return `${l1}\n${l2}\n${T('恢复将覆盖当前课程表、成绩、考试、学业与全部设置，操作不可撤销。')}`;
    } catch (e) {
      return '';
    }
  }

  /** 确认恢复：把预检暂存的备份文本真正落盘 */
  private async applyPendingBackup(): Promise<void> {
    if (this.backupBusy) {
      return;
    }
    const text: string = this.pendingBackupText;
    this.pendingBackupText = '';
    this.pendingBackupInfo = '';
    this.backupStage = 'menu';
    this.showBackupSheet = false;
    if (text.length === 0) {
      return;
    }
    this.backupBusy = true;
    this.getUIContext().getPromptAction().showToast({ message: T('正在处理，请稍候') });
    // 落盘是同步的（可能几十个键，其中若干个要走 fsync），先让提示画出来
    await this.yieldFrame();
    try {
      this.applyBackupContent(text);
    } finally {
      this.backupBusy = false;
    }
  }

  /**
   * 导出密码规则校验：通过返回空串，否则返回**给用户看的具体原因**。
   *
   * 三条规则各有来由：
   *   · 下限 6 位 —— 密钥从密码现算、App 不存校验值，一位数字等于没加密；
   *   · 不许空格 —— 首尾空白肉眼不可见，用户会在别的设备上「照抄」却差一个空格，
   *     表现成「密码明明没记错」（\s 用 trim 比不出来，必须整体判）；
   *   · 必须两次一致 —— 密码框是掩码的，输错一位当场看不出来，
   *     而输错的代价是产出一个自己都打不开的备份。
   */
  private static exportPwdProblem(pwd: string, confirm: string): string {
    if (pwd.length === 0) {
      return T('请输入密码');
    }
    if (/\s/.test(pwd)) {
      return T('密码不能包含空格');
    }
    if (pwd.length < MineView.PWD_MIN) {
      return T('密码至少 {0} 位', MineView.PWD_MIN);
    }
    if (pwd.length > MineView.PWD_MAX) {
      return T('密码最多 {0} 位', MineView.PWD_MAX);
    }
    if (pwd !== confirm) {
      return T('两次输入的密码不一致');
    }
    return '';
  }

  /** 备份密码面板确认：导出阶段带密码走导出；导入阶段解密后转预检 */
  private confirmBackupPassword(): void {
    const pwd: string = this.backupPassword;
    if (this.backupStage === 'exportPwd') {
      const problem: string = MineView.exportPwdProblem(pwd, this.backupPwdConfirm);
      if (problem.length > 0) {
        this.backupPwdError = problem;
        return;
      }
      this.backupPwdError = '';
      this.backupPassword = ''; // 密码用后即清，不在内存里多留一份
      this.backupPwdConfirm = '';
      this.backupStage = 'menu';
      this.showBackupSheet = false;
      this.exportBackup(pwd).catch(() => {
        // exportBackup 内部已弹提示，这里只吞掉未处理的 rejection
      });
      return;
    }
    // ── 导入阶段 ──
    if (pwd.length === 0) {
      this.backupPwdError = T('请输入密码');
      return;
    }
    if (this.pendingZipBytes.length === 0) {
      // 面板被关掉再打开、或从「恢复备份」入口重复进入时会走到这里：
      // 没有密文可解，继续下去只会给一句莫名其妙的「密码错误」
      this.backupPwdError = T('备份文件已失效，请重新选择文件');
      return;
    }
    this.backupPwdError = '';
    // 注意**不在这里清空密码**：解密失败时保留原文，用户能改一个字符再试；
    // 成功路径由 decryptAndImport 清空。
    this.decryptAndImport(pwd).catch(() => {
    });
  }

  /**
   * 由 .xnd 容器头算「完整文件应有的字节数」；头都不全返回 -1。
   *
   * 布局：[8B magic][4B 明文长度 小端][16B tag][密文]，密文与明文等长 ⇒ 28 + ptLen。
   * `>>> 0` 不能省：JavaScript 位运算结果是**有符号** 32 位，长度高位置 1 会算成负数。
   */
  private static backupTotalLen(b: Uint8Array): number {
    if (b.length < 12) {
      return -1;
    }
    const pt: number = (b[8] | (b[9] << 8) | (b[10] << 16) | ((b[11] << 24) >>> 0)) >>> 0;
    return 28 + pt;
  }

  /**
   * 解密导入：加密容器 → 解密（tag 校验密码）→ 预检摘要 → 确认阶段。
   *
   * 三条硬约束（改前先看）：
   *   ① **失败绝不能丢 `pendingZipBytes`**。老实现在 finally 里无条件清空 —— 手输密码
   *      错一次就得重新走一遍选文件，而这是最常见的失败。现在只有「成功」与「关闭面板」
   *      两条路径会销毁密文。
   *   ② 解密是同步重活（每 32 字节一次 SHA-256），必须先让出一帧再算，否则提示语
   *      和卡顿一起到达，等于没有提示。
   *   ③ 失败原因要分层：容器头不对＝选错文件；长度不够＝文件被截断；
   *      tag 不匹配＝密码错**或**文件被改。老实现三种都只有一句「密码错误或文件损坏」。
   */
  private async decryptAndImport(password: string): Promise<void> {
    const bytes: Uint8Array = this.pendingZipBytes;
    if (bytes.length === 0) {
      this.backupPwdError = T('备份文件已失效，请重新选择文件');
      return;
    }
    this.backupBusy = true;
    this.getUIContext().getPromptAction().showToast({ message: T('正在解密…') });
    // 先让提示上屏，再做同步解密
    await this.yieldFrame();
    // 让帧期间用户可能直接关掉面板：此时阶段已回 menu、密文也已被销毁，
    // 再解下去会把面板重新弹出来（用户会觉得「关了又自己开了」）
    if (this.backupStage !== 'importPwd' || this.pendingZipBytes.length === 0) {
      this.backupBusy = false;
      return;
    }
    let content: string = '';
    let fail: string = '';
    try {
      const need: number = MineView.backupTotalLen(bytes);
      if (!isEncryptedBackup(bytes)) {
        fail = T('这不是加密备份文件，请重新选择 .xnd 文件');
      } else if (need < 0 || bytes.length < need) {
        // 头里写着明文长度，密文与之等长 ⇒ 文件应有多少字节是可以算出来的。
        // 比它短就一定是被截断（没下载完 / 转存中断），这种情况**不该报「密码错误」**：
        // 用户会一直怀疑自己记错密码，而真正的问题是文件坏了。
        fail = T('备份文件不完整（可能没下载完），请重新选择');
      } else {
        content = decryptBackup(bytes, password);
      }
    } catch (e) {
      const msg: string = (e as Error).message ?? '';
      if (msg.indexOf('corrupted') >= 0) {
        this.importPwdTries++;
        fail = this.importPwdTries >= MineView.IMPORT_TRIES_MAX
          ? T('已连续失败 {0} 次，请确认密码是否记错，或重新选择备份文件', this.importPwdTries)
          : T('密码错误，请重新输入（还可尝试 {0} 次）', MineView.IMPORT_TRIES_MAX - this.importPwdTries);
      } else {
        fail = T('解密失败：{0}', msg.length > 0 ? msg : T('未知错误'));
      }
    } finally {
      this.backupBusy = false;
    }
    if (fail.length > 0) {
      // 3 次之后补一句现实解释：tag 校验失败确实既可能是密码错，也可能是文件被截断/改动
      this.backupPwdError = this.importPwdTries >= 3 && this.importPwdTries < MineView.IMPORT_TRIES_MAX
        ? `${fail}\n${T('若密码确定没记错，也可能是文件在传输出错或被改动过。')}`
        : fail;
      return;
    }
    this.importPwdTries = 0;
    this.backupPassword = '';
    // 成功即销毁暂存密文：几 MB~几十 MB 的容器没有继续留在内存里的理由
    this.pendingZipBytes = new Uint8Array(0);
    this.stageImportPreview(content);
  }

  /**
   * 读取文件字节（picker uri 或沙箱路径均可，openSync 直接支持）。
   *
   * - fd 走 `finally`：解码失败的异常路径上老代码会漏句柄；
   * - 分段读到 EOF：`readSync` 不保证一次读满（大文件在真机上会被截断），
   *   截断的密文解出来是乱码，用户只会看到「密码错误」；
   * - 超过上限直接抛：解密链路要同时持有三份字节，选错文件就是一次 OOM。
   */
  private readFileBytes(pathOrUri: string): Uint8Array {
    let f: fileIo.File | null = null;
    try {
      f = fileIo.openSync(pathOrUri, fileIo.OpenMode.READ_ONLY);
      const size: number = fileIo.statSync(f.fd).size;
      if (size <= 0) {
        return new Uint8Array(0);
      }
      if (size > MineView.MAX_BACKUP_BYTES) {
        throw new Error(`${T('文件过大')}（${MineView.sizeText(size)}）`);
      }
      const buf: Uint8Array = new Uint8Array(size);
      // 分块读：`readSync` 不保证一次读满（大文件在真机上会被截断），而截断的密文
      // 解出来是乱码 —— 用户只会看到「密码错误」。
      // 不传 offset/length：该字段在不同版本里语义不一致（文件偏移 vs 缓冲区偏移），
      // 只依赖「读多少返回多少 + 文件位置自动前移」这一确定行为。
      const CHUNK: number = 1024 * 1024;
      const tmp: ArrayBuffer = new ArrayBuffer(Math.min(size, CHUNK));
      let off: number = 0;
      while (off < size) {
        const n: number = fileIo.readSync(f.fd, tmp);
        if (n <= 0) {
          break;
        }
        buf.set(new Uint8Array(tmp).subarray(0, n), off);
        off += n;
      }
      return off === size ? buf : buf.subarray(0, off);
    } finally {
      if (f !== null) {
        try {
          fileIo.closeSync(f);
        } catch (e) {
          // 已关闭：忽略
        }
      }
    }
  }

  /** 解析并应用备份内容（v2 全量 / v1 旧版课表；加密导入与旧 txt 导入共用） */
  private applyBackupContent(content: string): void {
    try {
      const obj: Record<string, string> = JSON.parse(content) as Record<string, string>;
      const btype: string = obj['type'] ?? '';
      // 校验备份格式（v2 全量备份 / v1 旧版课表备份）
      if (obj['app'] !== 'njmu-helper' || (btype !== 'full-backup' && btype !== 'schedule-backup')) {
        this.getUIContext().getPromptAction().showToast({ message: T('不是有效的备份文件') });
        return;
      }
      if (btype === 'full-backup') {
        // 全量恢复：设置项 + 数据缓存 + 个人化内容（自动跳过账号、密码、Cookie）
        const payloadText: string = obj['payload'] ?? '{}';
        const payload: Record<string, string> = JSON.parse(payloadText) as Record<string, string>;
        const res: ImportResult = DataStore.importAll(payload);
        if (res.applied === 0) {
          this.getUIContext().getPromptAction().showToast({ message: T('备份中没有可恢复的数据') });
          return;
        }
        // 主题色（旧字段，兼容）
        const theme0: string = obj['themeColor'] ?? '';
        if (Theme.isBuiltin(theme0)) {
          Theme.apply(theme0);
        } else {
          Theme.restore();
        }
        // 关键项即时同步到 AppStorage（避免需重启才生效）
        AppStorage.setOrCreate('barStyle', DataStore.barStyle());
        AppStorage.setOrCreate('subtitleColor', DataStore.subtitleColor());
        AppStorage.setOrCreate('wallpaperMask', DataStore.wallpaperMaskOn());
        const wp: string = DataStore.loadWallpaper();
        AppStorage.setOrCreate('wallpaperId', wp.length > 0 ? wp : 'none');
        if (DataStore.hasDarkSetting()) {
          AppStorage.setOrCreate('isDarkMode', DataStore.isDarkOn());
        }
        // 备份里的深色设置可能变化 → 派生色（沾色/页面背景）重算并广播
        AppearanceStore.broadcastDerived();
        // 本页与"其它页面"各自持有一份内存副本，不重算就得退出重进才看得到恢复的数据
        this.reloadAfterRestore();
        this.getUIContext().getPromptAction().showToast({ message: T('已恢复 {0} 项数据（不含账号与登录 Cookie）', res.applied) });
      } else {
        // 旧版 v1：仅课表内容 + 课程表设置项 + 主题颜色
        DataStore.put(DataStore.KEY_COURSES, obj['courses'] ?? '');
        DataStore.setScheduleCfg(obj['scheduleCfg'] ?? '');
        DataStore.setScheduleBg(obj['scheduleBg'] ?? '');
        DataStore.put(DataStore.KEY_SCHEDULE_DASHED, obj['scheduleDashed'] ?? '');
        DataStore.put(DataStore.KEY_COURSE_COLOR_MAP, obj['courseColorMap'] ?? '');
        DataStore.setCourseCustomColors(obj['courseCustomColor'] ?? '');
        const theme: string = obj['themeColor'] ?? '';
        if (Theme.isBuiltin(theme)) {
          Theme.apply(theme);
        }
        this.reloadAfterRestore();
        this.getUIContext().getPromptAction().showToast({ message: T('恢复成功（旧版备份），重新进入课程表查看') });
      }
      // 备份里可能带回了另一份颜色索引表，丢掉内存副本，避免继续按旧表上色
      JwApi.invalidateColorMap();
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: T('导入失败，文件格式不正确') });
    }
  }

  /**
   * 恢复备份后重算内存态。
   *
   * `DataStore` 只是磁盘；本页与其它 View 各自在内存里留了一份副本（`report` / `ovrStats` /
   * `photo`），桌面卡片更是跑在系统渲染进程里。不重算的表现是——提示「已恢复 37 项数据」，
   * 但屏幕上还是恢复前的样子，用户会以为恢复失败、再恢复一次。
   */
  private reloadAfterRestore(): void {
    try {
      const cached: AcademicReport = JwApi.loadCachedAcademic();
      if (cached.gpa > 0 || cached.totalRequired > 0) {
        this.report = cached;
        this.loaded = true;
      }
      // ⚠ 必须走 loadOverallGradesLocal()：备份里可能只有学期成绩、没有总成绩缓存，
      //   直接读缓存会拿到 null ⇒ 总评 / 分布 / 学期档案同时空掉。
      const ovr: OverallGrades | null = JwApi.loadOverallGradesLocal();
      this.ovrStats = ovr !== null ? ovr.stats : null;
      const p: string = JwApi.loadCachedPhoto();
      this.photo = p.length > 0 ? p : '';
    } catch (e) {
      // 恢复的数据可能残缺：读不出来就保持原样，不打断恢复流程
    }
    this.refreshCacheSize();
    // 桌面卡片只能靠主动推（渲染进程读不到本进程内存）
    FormRefresh.refreshAll('backup-restore', true).catch(() => {
      // 卡片刷新失败不影响恢复结果
    });
  }

  /** 最近同步时间文案 */
  private lastSyncText(): string {
    if (this.syncing) {
      return T('同步中…');
    }
    const ts: number = JwApi.lastRefreshTime();
    if (ts <= 0) {
      return T('尚未同步');
    }
    const d: Date = new Date(ts);
    return `${d.getMonth() + 1}/${d.getDate()} ${d.getHours()}:${d.getMinutes() < 10 ? '0' + d.getMinutes() : d.getMinutes()}`;
  }

  /** 立即重新拉取全部数据并写入本地缓存 */
  private async syncNow(): Promise<void> {
    // 功能浏览模式（未登录）：无法联网同步（用户要求给出明确提示）
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      this.getUIContext().getPromptAction().showToast({ message: T('功能浏览模式，未登录，无法同步') });
      return;
    }
    if (this.syncing) {
      return;
    }
    this.syncing = true;
    this.getUIContext().getPromptAction().showToast({ message: T('正在同步教务数据…') });
    try {
      JwApi.USE_MOCK = false;
      await JwApi.refreshAll(true);
      this.report = JwApi.loadCachedAcademic();
      this.getUIContext().getPromptAction().showToast({ message: T('数据已更新') });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: T('同步失败，请检查网络') });
    } finally {
      this.syncing = false;
    }
  }

  /** 加载我的页数据（成绩报告/头像等，先用缓存秒开再刷新） */
  private async load(): Promise<void> {
    // 登录状态模块：本函数是「进入本页 / 主动刷新」的统一入口，
    // 自增触发器让它重取票据剩余天数 / 上次续期时刻 / 自动续期开关（不做轮询）
    this.loginStatusTick++;
    // 先用缓存秒开
    const cached: AcademicReport = JwApi.loadCachedAcademic();
    if (cached.gpa > 0 || cached.totalRequired > 0) {
      this.report = cached;
      this.loaded = true;
    }
    // 总体成绩统计：先缓存秒开（学业总评成绩 / 累计绩点来源）
    const cachedOvr: OverallGrades | null = JwApi.loadOverallGradesLocal();
    if (cachedOvr !== null) {
      this.ovrStats = cachedOvr.stats;
    }
    // 头像：先读缓存（与首页一致；功能浏览模式不读真实缓存，避免泄露）
    const cachedPhoto: string = JwApi.loadCachedPhoto();
    if (cachedPhoto.length > 0) {
      this.photo = cachedPhoto;
    }
    try {
      this.report = await JwApi.getAcademic();
      // 总体成绩统计（学业总评成绩用），失败不影响其它数据
      try {
        const ovr: OverallGrades = await JwApi.getOverallGrades();
        this.ovrStats = ovr.stats;
      } catch (err) {
      }
      // 拉取头像（与首页一致）
      const p: string = await JwApi.getPhoto();
      if (p.length > 0) {
        this.photo = p;
      }
      // 尝试从"查询个人信息"页面补充学院等字段（若之前为空）
      if (AppState.profile !== null && AppState.profile.college.length === 0) {
        const enriched: UserProfile | null = await JwApi.fetchFullProfile();
        if (enriched !== null && enriched.college.length > 0) {
          AppState.profile = enriched;
        }
      }
      this.loaded = true;
    } catch (e) {
      // 网络异常时保持缓存
      this.loaded = true;
    }
  }

  /** 当前登录方式文案（退出登录弹窗提示用）：教务登录 / 服务大厅登录 / 功能浏览模式 / 登录超时（异常）
   *  判定以「实际登录方式」loginMethod 为准（pwd=教务直登 / cas=服务大厅 CAS / web=网页版），
   *  缺失时回退登录系统标记（KEY_LOGIN_SYSTEM），均无则视为会话异常。 */
  private loginMethodText(): string {
    // 功能浏览模式（mock 数据、无真实会话）：统一显示"功能浏览模式"
    if (JwApi.USE_MOCK) {
      return T('功能浏览模式');
    }
    // 会话已过期（接口被重定向到统一认证登录页）：明确告知，避免误以为数据已同步
    if (AppState.sessionExpired) {
      return T('登录已过期');
    }
    const method: string = DataStore.getLoginMethod();
    if (method === 'cas') {
      return T('服务大厅登录');
    }
    if (method === 'pwd') {
      return T('教务登录');
    }
    if (method === 'web') {
      // 网页版登录：按登录目标归类（教务系统 / 服务大厅）
      return DataStore.get(DataStore.KEY_LOGIN_SYSTEM) === 'original' ? T('教务登录') : T('服务大厅登录');
    }
    // 回退：登录方式未记录时按登录系统标记归类（冷启动自动重登等场景）
    const sys: string = DataStore.get(DataStore.KEY_LOGIN_SYSTEM);
    if (sys === 'original') {
      return T('教务登录');
    }
    if (sys === 'service') {
      return T('服务大厅登录');
    }
    // 无有效登录方式记录：会话异常或登录态已过期
    return T('登录超时（异常）');
  }

  /** 弹出退出登录确认框：取消 / 前往登录页（不退出）/ 退出；并提示当前登录方式 */
  private confirmLogout(): void {
    this.getUIContext().getPromptAction().showDialog({
      title: T('退出登录'),
      message: `当前登录方式：${this.loginMethodText()}\n\n退出后需要重新使用学号密码登录，确定退出吗？`,
      buttons: [
        { text: T('取消'), color: $r('app.color.text_secondary') },
        { text: T('前往登录页'), color: '#0A66C2' },
        { text: T('退出'), color: '#F0524D' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      if (result.index === 1) {
        // 前往登录页：不退出登录，仅跳转登录界面（可返回）
        this.onGotoLogin();
      } else if (result.index === 2) {
        JwApi.logout();
        // 一卡通的 Cookie 罐在内存里，必须让 EcardApi 自己清（JwApi.logout 只清得住持久层）
        EcardApi.clearOnLogout();
        // 同步清除 WebView 登录痕迹（Cookie + 站点存储）：
        // 否则退出登录后网页版/服务大厅仍显示已登录，与应用"已退出"状态冲突
        try {
          webview.WebCookieManager.clearAllCookiesSync(false);
          webview.WebStorage.deleteAllData();
        } catch (e) {
          // ignore：清理失败不影响退出流程
        }
        AppState.clear();
        this.onLogout();
      }
    });
  }

  /** 长按退出按钮：功能浏览模式提示模式名称（调试模式提示调试模式），真实登录提示登录方式 / 日志调试 */
  private showLoginMethod(): void {
    if (JwApi.USE_MOCK) {
      this.getUIContext().getPromptAction().showToast({ message: AppState.debugNetwork ? T('调试模式') : T('功能浏览模式'), duration: 2000 });
      return;
    }
    if (AppState.logEnabled) {
      this.getUIContext().getPromptAction().showToast({ message: 'log 调试', duration: 2000 });
      return;
    }
    const method: string = DataStore.getLoginMethod();
    const text: string = method === 'web' ? T('当前为网页登录') : (method === 'pwd' ? T('当前为密码登录') : T('当前登录方式未知'));
    this.getUIContext().getPromptAction().showToast({ message: text, duration: 2000 });
  }

  /** 打开网页端教务系统（在"外部链接"页面中访问，自动注入会话 Cookie 保持登录态） */
  private openWebPortal(): void {
    if (JwApi.USE_MOCK && !AppState.debugNetwork) {
      this.getUIContext().getPromptAction().showToast({ message: T('当前模式禁止使用') });
      return;
    }
    AppState.webUrl = Const.WEB_PORTAL_URL;
    AppState.webTitle = T('网页端教务系统');
    AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
  }

  @Builder
  avatarCard() {
    // 头像卡片（MaterialCard 承载：材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时卡片底色让出，
    // 关闭光感则回落为原来的纯色/毛玻璃卡片）：
    // showAvatar 仅控制圆形头像的显示/隐藏，其余信息 + 右侧退出按钮始终显示
    MaterialCard({
      cardRadius: 16,
      cardPadding: 16,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlurSolid(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle()
    }) {
    // 卡片内容：上半是原有 Row（头像 / 昵称学号 / 退出按钮），**结构一字未动**；
    // 下半追加登录状态模块。MaterialCard 的内容容器本身是 Flex(Column)，
    // 所以新增一个子节点只会在下方多出两行，不会改变上方 Row 的任何排布。
    Column() {
      Row() {
      if (this.showAvatar) {
        // 头像出现/消失过渡：淡入+从 0.8 缩放放大（配合 Toggle onChange 的 animateTo 生效）
        if (this.photo.length > 0) {
          Image(AppState.photoDataUrl(this.photo))
            .width(52)
            .height(52)
            .borderRadius(26)
            .objectFit(ImageFit.Cover)
            // 圆形头像底：原 .systemMaterial(GlassMaterial.sysMaterial()) 是恒 undefined 的无效旧写法、
            // GlassMaterial.withMaterial() 恒返回传入色——两者均为死代码，已移除，观感不变
            // （头像在 MaterialCard 内部、非点击元素，不需要再叠 Toggle 承载层）。
            .backgroundColor($r('app.color.bg_chip')).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
            .transition(TransitionEffect.OPACITY
              .combine(TransitionEffect.scale({ x: 0.8, y: 0.8 }))
              .animation({ duration: 260, curve: Curve.Friction }))
        } else if (JwApi.USE_MOCK) {
          // 功能浏览模式：使用内置演示头像（南小医）
          Image($r('app.media.mock_avatar'))
            .width(52)
            .height(52)
            .borderRadius(26)
            .objectFit(ImageFit.Cover)
            .backgroundColor($r('app.color.bg_chip')).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
            .transition(TransitionEffect.OPACITY
              .combine(TransitionEffect.scale({ x: 0.8, y: 0.8 }))
              .animation({ duration: 260, curve: Curve.Friction }))
        } else {
          Text(AppState.avatarText())
            .fontSize(17)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor(Theme.colorOf(this.themeColor))
            .width(52)
            .height(52)
            .borderRadius(26)
            .backgroundColor($r('app.color.bg_chip')).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
            .textAlign(TextAlign.Center)
            .transition(TransitionEffect.OPACITY
              .combine(TransitionEffect.scale({ x: 0.8, y: 0.8 }))
              .animation({ duration: 260, curve: Curve.Friction }))
        }
      }

      Column() {
        Text(AppState.displayName())
          .fontSize(17)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.text_primary'))
          // 右侧是 44vp 的退出按钮，长昵称折行会把下方学号整行推下去
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.identityLine())
          .fontSize(12)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ top: 4 })
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.enrollLine().length > 0) {
          Text(this.enrollLine())
            .fontSize(11)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .margin({ top: 3 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .margin({ left: this.showAvatar ? 12 : 0 })
      .layoutWeight(1)

      Blank()

      // 右侧：红色圆形退出登录按钮（用 退出.png 图标）
      // → MaterialButton（Toggle 承载层）：材质生效时 btnTint（半透明警示红）叠在材质之上保住红色语义，
      //   材质关闭回落 state_danger 实底；长按提示手势挂外壳 Row
      //   （MaterialButton 尾随闭包后不能链式属性，gesture 只能挂外层容器）。
      Row() {
        MaterialButton({
          btnRadius: 22,
          btnBg: $r('app.color.state_danger'),
          btnBlur: (this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE,
          btnBorderW: 1,
          btnBorderC: 'rgba(255,255,255,0.28)',
          btnTint: this.isDarkMode ? '#EE7B7B' : '#F0524D',
          btnTintRatio: 0.55,
          // 智慧屏：头像卡里的退出登录必须能按到 —— 它不在 SettingRow 里，是本页唯一漏网的可点控件。
          btnFocusable: true,
          btnOnClick: (): void => {
            this.confirmLogout();
          }
        }) {
          Row() {
            Image($r('app.media.power'))
              .width(20)
              .height(20)
              .fillColor('#FFFFFF')
          }
          .width(44)
          .height(44)
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
        }
      }
      // 长按提示当前登录方式（密码登录 / 网页登录）
      .gesture(
        LongPressGesture()
          .onAction(() => {
            this.showLoginMethod();
          })
      )
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
      // ↓ 新增：登录状态展示模块（状态 / 凭证有效期 / 续期方式）
      LoginStatusModule({ refreshTick: this.loginStatusTick })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    }
  }

  /** 学业总评成绩文案：官方体检单直出优先（officialOverall），其次计算值 overallScore，无则 '--' */
  private overallScoreText(): string {
    if (this.ovrStats === null) {
      return '--';
    }
    if (this.ovrStats.officialOverall.length > 0) {
      return this.ovrStats.officialOverall;
    }
    // ⚠ 必须 Number() 兜底：overallScore 由本地计算得来，但 stats 可能来自旧缓存
    const sc: number = Number(this.ovrStats.overallScore);
    return (!Number.isNaN(sc) && sc >= 0) ? sc.toFixed(2) : '--';
  }

  /** 平均绩点文案：report.gpa（xsxyqk）为 0 时回退总体成绩统计的累计绩点（成绩明细加权计算） */
  private avgGpaText(): string {
    // ⚠ 同 overallScoreText：report 来自磁盘 JSON，字段可能是字符串
    const rg: number = Number(this.report.gpa);
    if (!Number.isNaN(rg) && rg > 0) {
      return rg.toFixed(2);
    }
    if (this.ovrStats !== null) {
      const g: number = Number(this.ovrStats.gpa);
      if (!Number.isNaN(g) && g > 0) {
        return g.toFixed(2);
      }
    }
    return '--';
  }

  /** 学制 · 学籍状态（教务「查询个人信息」直出；两者都缺失时返回空串，UI 不占位） */
  private enrollLine(): string {
    const p: UserProfile | null = AppState.profile;
    if (p === null) {
      return '';
    }
    const parts: string[] = [];
    if (p.eduSystem.length > 0) {
      parts.push(`${T('学制')} ${p.eduSystem}`);
    }
    if (p.status.length > 0) {
      parts.push(p.status);
    }
    return parts.join(' · ');
  }

  /** 学号 · 学院 · 班级（学号跟随「敏感数值打码」开关） */
  private identityLine(): string {
    const p: UserProfile | null = AppState.profile;
    const parts: string[] = [];
    if (AppState.studentId().length > 0) {
      parts.push(SensitiveText.masked(AppState.studentId(), this.privacyRev));
    }
    if (p !== null && p.college.length > 0) {
      parts.push(p.college);
    }
    if (p !== null && p.className.length > 0) {
      parts.push(p.className);
    }
    return parts.length > 0 ? parts.join(' · ') : '未登录';
  }

  @Builder
  academicCard() {
    // 学业概览卡（MaterialCard 承载；原卡片自身的 .onClick 改走 cardOnClick——尾随闭包之后不能再链式加属性）
    MaterialCard({
      cardRadius: 18,
      cardPadding: 16,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlurSolid(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardOnClick: () => {
        AppState.stack.pushPath({ name: Const.ROUTE_ACADEMIC });
      }
    }) {
    Row() {
      Column() {
        Text(this.loaded ? SensitiveText.masked(this.overallScoreText(), this.privacyRev) : '--')
          .fontSize(18)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor(Theme.colorOf(this.themeColor))
          .blur(SensitiveText.blurOf(this.privacyRev))
          .maxLines(1)
        Text(T('学业总评成绩'))
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ top: 3 })
      }
      .layoutWeight(1)

      Column() {
        Text(this.loaded ? SensitiveText.masked(this.avgGpaText(), this.privacyRev) : '--')
          .fontSize(18)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor($r('app.color.accent_blue'))
          .blur(SensitiveText.blurOf(this.privacyRev))
          .maxLines(1)
        Text(T('平均绩点'))
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ top: 3 })
      }
      .layoutWeight(1)

      ChevronRight({ iconSize: 13 })
    }
    .width('100%')
    }
  }

  /** 备份面板入口：每次打开都回到 menu 阶段，并清掉上一次的预检残留 */
  private openBackupSheet(): void {
    this.backupStage = 'menu';
    this.backupPassword = '';
    this.backupPwdConfirm = '';
    this.backupPwdError = '';
    this.backupPwdVisible = false;
    this.importPwdTries = 0;
    this.pendingBackupInfo = '';
    this.pendingBackupText = '';
    // 上一次导入选中的加密容器可能还攥在内存里（几 MB ~ 几十 MB），不清就是纯泄漏
    this.pendingZipBytes = new Uint8Array(0);
    this.showBackupSheet = true;
  }

  /** 上次成功导出的时间（「恢复备份」行右侧摘要） */
  private lastBackupText(): string {
    return this.backupAtText.length > 0 ? this.backupAtText : T('未备份');
  }

  /** 时间戳 → M/D h:mm（与「最近同步」同口径） */
  private static stampText(ts: number): string {
    const d: Date = new Date(ts);
    const mm: string = d.getMinutes() < 10 ? `0${d.getMinutes()}` : `${d.getMinutes()}`;
    return `${d.getMonth() + 1}/${d.getDate()} ${d.getHours()}:${mm}`;
  }

  /** 备份面板标题（随阶段变化；提成方法是为了让 @Builder 里只留一个短表达式） */
  private backupPanelTitle(): string {
    if (this.backupStage === 'exportPwd') {
      return T('设置备份密码');
    }
    if (this.backupStage === 'importPwd') {
      return T('输入备份密码');
    }
    if (this.backupStage === 'confirmImport') {
      return T('确认恢复备份');
    }
    return T('恢复备份');
  }

  /** 恢复备份：半模态面板（四阶段：menu → exportPwd / importPwd → confirmImport） */
  @Builder
  backupSheet() {
    // 弹窗内容套 MaterialSheetPanel：bindSheet 自身的 systemMaterial 挂在面板上、内容区不生效，
    // 由 MaterialSheetPanel 的 Toggle 承载层渲染材质；配套要求是 bindSheet 显式 backgroundColor: Color.Transparent。
    // 本弹窗高度随内容（SheetSize.FIT_CONTENT），故 panelFillHeight: false（不写 height('100%')，避免被撑成整屏）。
    // 同一组件只能挂一个 bindSheet（多次仅最后生效），导出/导入的密码输入集成在面板内以阶段切换。
    MaterialSheetPanel({ panelRadius: 24, panelPadding: 0, panelFillHeight: false, panelTitle: this.backupPanelTitle(), panelShowClose: true, panelOnClose: (): void => {
      // 关闭面板＝放弃本次备份流程：暂存的容器字节与预检文本一并丢掉
      this.showBackupSheet = false;
      this.pendingZipBytes = new Uint8Array(0);
      this.pendingBackupText = '';
      this.pendingBackupInfo = '';
      this.backupPassword = '';
      this.backupPwdConfirm = '';
      this.backupPwdError = '';
      this.backupPwdVisible = false;
      this.importPwdTries = 0;
      this.backupStage = 'menu';
    } }) {
    Column() {
      if (this.backupStage === 'menu') {
      Text(T('备份包含：课程表（含历史学期）、成绩（含历史学期与总体成绩）、考试、学业情况、培养方案、空闲教室条件、消息与新闻缓存、图书馆与一卡通数据，以及课表设置、全部外观设置、主题颜色、深色模式、壁纸、日历、收藏与各类开关等全部应用信息。\n导出为加密备份文件（.xnd，需设置密码，其他软件无法打开，导入时须输入相同密码）；不包含账号、密码与登录 Cookie。导入会覆盖当前对应数据，请确认后再恢复。'))
        .fontSize(12)
        .lineHeight(19)
        .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .width('100%')
        .margin({ top: 10 })

      Row({ space: 12 }) {
        // 胶囊按钮：材质走 MaterialButton 的 Toggle 承载层（普通 Button 直接挂材质真机不渲染）。
        // 原 Button 的 layoutWeight 移到外层 Column（MaterialButton 的 Stack 内部不支持 layoutWeight），
        // 内容自己写 width('100%') 把点击区撑满。
        // 胶囊按钮：导出备份固定天蓝色（不随主题色变化；文字黑白自动对比度）
        Column() {
          MaterialButton({
            btnRadius: 21,
            btnBg: '#4FC3F7',
            btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
            btnBorderW: GlassMaterial.borderWidth(),
            btnBorderC: GlassMaterial.borderColor(),
            btnTint: '',
            btnOnClick: () => {
              // 每一步都从干净状态开始：残留的确认框/红字会让用户以为「上次的错误还在」
              this.backupPassword = '';
              this.backupPwdConfirm = '';
              this.backupPwdError = '';
              this.backupPwdVisible = false;
              this.backupStage = 'exportPwd';
            }
          }) {
            Text(T('导出备份'))
              .fontSize(14)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              // 固定天蓝实底上的文字随系统深浅色自动黑白（Theme.onColor 恒定深色，深色模式不合理）
              .fontColor($r('sys.color.font_primary'))
              .width('100%')
              .height(42)
              .textAlign(TextAlign.Center)
          }
        }
        .layoutWeight(1)
        // 胶囊按钮：导入备份改**绿色实底**（与导出并排；文字随系统深浅色自动黑白）
        Column() {
          MaterialButton({
            btnRadius: 21,
            btnBg: Theme.colorOf(this.themeColor),
            btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
            btnBorderW: GlassMaterial.borderWidth(),
            btnBorderC: GlassMaterial.borderColor(),
            btnTint: '',
            btnOnClick: () => {
              this.showBackupSheet = false;
              this.importBackup();
            }
          }) {
            Text(T('导入备份'))
              .fontSize(14)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor(Theme.onBrand())
              .width('100%')
              .height(42)
              .textAlign(TextAlign.Center)
          }
        }
        .layoutWeight(1)
      }
      .width('100%')
      .margin({ top: 18 })
      }
      if (this.backupStage === 'exportPwd' || this.backupStage === 'importPwd') {
      // 返回行：回到 menu 阶段（系统返回键会关闭整个面板，面板内提供显式返回）
      Row() {
        BackButton({ onBack: (): void => {
          this.backupStage = 'menu';
          this.backupPassword = '';
          this.backupPwdConfirm = '';
          this.backupPwdError = '';
        } })
        Blank()
        // 明文/密文切换：密码框是掩码的，导出时输错一位当场看不出来，
        // 而代价是产出一个自己都打不开的备份 —— 必须给用户「看一眼」的入口。
        Text(this.backupPwdVisible ? T('隐藏') : T('显示'))
          .fontSize(12)
          .fontColor(Theme.colorOf(this.themeColor))
          .padding({ left: 10, right: 4, top: 6, bottom: 6 })
          .onClick(() => {
            this.backupPwdVisible = !this.backupPwdVisible;
          })
          .focusable(true)
          .focusOnTouch(false)
          .focusBox(Interact.ring(Theme.colorOf(this.themeColor)))
      }
      .width('100%')
      Text(this.backupStage === 'exportPwd'
        ? T('设置一个密码用于加密备份文件，导入时需输入相同密码。请牢记密码，遗失后备份无法恢复。')
        : T('该备份文件已加密，输入导出时设置的密码进行解密恢复。'))
        .fontSize(12)
        .lineHeight(19)
        .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .width('100%')
        .margin({ top: 10 })
      Stack() {
        TextInput({
          placeholder: this.backupStage === 'exportPwd' ? T('设置备份密码') : T('输入备份密码'),
          text: this.backupPassword
        })
          .type(this.backupPwdVisible ? InputType.Normal : InputType.Password)
          .showPasswordIcon(false)
          // 上限与 exportPwdProblem 的 PWD_MAX 一致：超长在这里就被拦，不至于输完才报错
          .maxLength(64)
          .height(40)
          .borderRadius(10)
          .fontSize(14)
          .backgroundColor(this.isDarkMode ? 'rgba(255,255,255,0.16)' : 'rgba(255,255,255,0.24)')
          .backgroundBlurStyle(BlurStyle.Thin)
          // 有错时边框立刻转红：错误文案在下面，但视线先落在框上
          .border({
            width: this.backupPwdError.length > 0 ? 1.5 : 1,
            color: this.backupPwdError.length > 0
              ? $r('app.color.state_danger') : GlassMaterial.borderColor()
          })
          .caretStyle({ color: $r('sys.color.font_emphasize') })
          .onChange((v: string) => {
            this.backupPassword = v;
            // 一开始输入就把旧错误撤掉：否则「两次不一致」会一直挂着，看着像还没改对
            if (this.backupPwdError.length > 0) {
              this.backupPwdError = '';
            }
          })
          .onSubmit(() => {
            // 导入阶段单框回车即提交；导出阶段回车把焦点让给确认框更合理，
            // 这里统一走确认逻辑（未填确认框会得到「两次输入的密码不一致」，语义正确）
            this.confirmBackupPassword();
          })
      }
      .width('100%')
      .margin({ top: 14 })
      if (this.backupStage === 'exportPwd') {
      // 二次确认：只出现一次，但少了它，输错一位就是一个打不开的备份
      TextInput({ placeholder: T('再次输入密码'), text: this.backupPwdConfirm })
        .type(this.backupPwdVisible ? InputType.Normal : InputType.Password)
        .showPasswordIcon(false)
        .maxLength(64)
        .height(40)
        .borderRadius(10)
        .fontSize(14)
        .backgroundColor(this.isDarkMode ? 'rgba(255,255,255,0.16)' : 'rgba(255,255,255,0.24)')
        .backgroundBlurStyle(BlurStyle.Thin)
        .border({
          width: this.backupPwdError.length > 0 ? 1.5 : 1,
          color: this.backupPwdError.length > 0
            ? $r('app.color.state_danger') : GlassMaterial.borderColor()
        })
        .caretStyle({ color: $r('sys.color.font_emphasize') })
        .width('100%')
        .margin({ top: 10 })
        .onChange((v: string) => {
          this.backupPwdConfirm = v;
          if (this.backupPwdError.length > 0) {
            this.backupPwdError = '';
          }
        })
        .onSubmit(() => {
          this.confirmBackupPassword();
        })
      }
      if (this.backupPwdError.length > 0) {
        // 多行：导入失败的提示可能带一句「若密码没记错也可能是文件坏了」，单行会被裁
        Text(this.backupPwdError)
          .fontSize(12)
          .lineHeight(18)
          .fontColor($r('app.color.state_danger'))
          .width('100%')
          .margin({ top: 8 })
      }
      Column() {
        MaterialButton({
          btnRadius: 21,
          btnBg: Theme.colorOf(this.themeColor),
          btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
          btnBorderW: GlassMaterial.borderWidth(),
          btnBorderC: GlassMaterial.borderColor(),
          btnTint: '',
          btnOnClick: () => { this.confirmBackupPassword(); }
        }) {
          Text(this.backupStage === 'exportPwd' ? T('导出') : T('开始恢复'))
            .fontSize(14)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor(Theme.onBrand())
            .width('100%')
            .height(42)
            .textAlign(TextAlign.Center)
        }
      }
      .width('100%')
      .margin({ top: 16 })
      }
      if (this.backupStage === 'confirmImport') {
      Text(this.pendingBackupInfo)
        .fontSize(13)
        .lineHeight(21)
        .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .width('100%')
        .margin({ top: 10 })
      Row({ space: 12 }) {
        Column() {
          MaterialButton({
            btnRadius: 21,
            btnBg: '#4FC3F7',
            btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
            btnBorderW: GlassMaterial.borderWidth(),
            btnBorderC: GlassMaterial.borderColor(),
            btnTint: '',
            btnOnClick: () => {
              // 取消＝丢弃预检结果，不留残留（否则下次打开面板会带着上一次的摘要）
              this.pendingBackupText = '';
              this.pendingBackupInfo = '';
              this.backupStage = 'menu';
            }
          }) {
            Text(T('取消'))
              .fontSize(14)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor($r('sys.color.font_primary'))
              .width('100%')
              .height(42)
              .textAlign(TextAlign.Center)
          }
        }
        .layoutWeight(1)
        Column() {
          MaterialButton({
            btnRadius: 21,
            btnBg: Theme.colorOf(this.themeColor),
            btnBlur: GlassMaterial.bgBlur(this.immersiveEffect),
            btnBorderW: GlassMaterial.borderWidth(),
            btnBorderC: GlassMaterial.borderColor(),
            btnTint: '',
            btnOnClick: () => { this.applyPendingBackup().catch(() => { }); }
          }) {
            Text(T('确认恢复'))
              .fontSize(14)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor(Theme.onBrand())
              .width('100%')
              .height(42)
              .textAlign(TextAlign.Center)
          }
        }
        .layoutWeight(1)
      }
      .width('100%')
      .margin({ top: 18 })
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 6, bottom: 26 })
    }
  }

  /**
   * 首帧骨架：只在「第一次从别的 Tab 切过来」时出现约 150ms。
   *
   * 为什么需要：本页正文约 2000 行、四十多个 SettingRow，首次构建是同步的；
   * 而底栏切页动画只有 240ms —— 构建正好落在动画关键帧上，就是用户说的「点我的会卡一下」。
   * 这里把正文整体延后到动画末段再建，动画期间只画三块灰底（成本可忽略），
   * 观感从「卡住」变成「滑过去、内容随即到位」。
   */
  @Builder
  mineSkeleton() {
    Column() {
      Row() {
        Column()
          .width(64)
          .height(64)
          .borderRadius(32)
          .backgroundColor($r('app.color.bg_chip'))
        Column({ space: 8 }) {
          Column()
            .width('46%')
            .height(14)
            .borderRadius(7)
            .backgroundColor($r('app.color.bg_chip'))
          Column()
            .width('30%')
            .height(11)
            .borderRadius(6)
            .backgroundColor($r('app.color.bg_chip'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 14 })
      }
      .width('100%')
      .padding(16)
      .borderRadius(18)
      .backgroundColor($r('app.color.bg_card'))

      Column()
        .width('100%')
        .height(96)
        .borderRadius(18)
        .backgroundColor($r('app.color.bg_card'))
        .margin({ top: 14 })
      Column()
        .width('100%')
        .height(180)
        .borderRadius(18)
        .backgroundColor($r('app.color.bg_card'))
        .margin({ top: 14 })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: this.getUIContext().px2vp(this.topInsetPx) + 74 })
  }

  build() {
    Column() {
      MineTitleBar()
      if (!this.bodyReady) {
        this.mineSkeleton()
      } else if (this.isLandscape) {
        this.mineLandscape()
      } else {
      // 中间内容：可滚动；横屏/平板下内容限宽 720vp 并居中（一多适配）
      Row() {
        Scroll() {
          Column() {
          // 顶栏占位（随内容滚走）：内容初始位于悬浮渐变标题栏下方，上滑后进入其下层
          Column()
            .width('100%')
            .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
          // 头像卡片（始终显示；圆形头像由 showAvatar 开关控制）
          Row() {
            this.avatarCard()
          }
          .margin({ bottom: 14 })

          this.academicCard()

          // 外观设置（主题色/全局壁纸）→ 深色模式 → 头像显示
          // MaterialCard 承载：材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时卡片底色/磨砂/亮边/阴影一并让出；
          // 卡片内边距（左右 16）改挂在内部内容容器上（承载层才能铺满整张卡片），原 14vp 上间距走 cardMargin。
          MaterialCard({
            cardRadius: 18,
            cardMargin: { top: 14 },
            cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
            cardBlur: GlassMaterial.cardBlurSolid(),
            cardBorderW: GlassMaterial.cardBorderWidth(),
            cardBorderC: GlassMaterial.borderColor(),
            cardShadow: GlassMaterial.cardShadowStyle()
          }) {
          Column() {
            // 通知与提醒（设置区第一行，最易发现）
            SettingRow({
              icon: '', title: T('通知与提醒'), value: this.notifySummary, onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_NOTIFY_SETTINGS });
                this.refreshNotifySummary();
              }
            })
            Divider().color($r('app.color.divider'))
            SettingRow({
              icon: '', title: T('外观设置'), value: this.personaValueText(), onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_WALLPAPER });
              }
            })
            // 语言与地区（跟随系统 / 简体 / 繁體 / English）
            SettingRow({
              icon: '', title: T('语言与地区'), value: I18n.displayName(), onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_LANGUAGE });
              }
            })
            Divider().color($r('app.color.divider'))
            // 桌面卡片：看 6 张卡片长什么样 + 一键把最新数据推给桌面
            SettingRow({
              icon: '', title: T('桌面卡片'), value: '', onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_CARD_MANAGE });
              }
            })
            Divider().color($r('app.color.divider'))
            // 离线与缓存：把"数据有多旧"和"手动补拉"放到用户找得到的地方。
            // 断网/会话过期时首页那条离线条只在首页，用户在这一页排障时往往看不到它。
            SettingRow({
              icon: '',
              title: T('离线与缓存'),
              value: this.syncAgeText(),
              onTap: () => {
                this.syncNow();
              }
            })
            Divider().color($r('app.color.divider'))
            // 深色模式：整行可点，即时生效（默认浅色）
            SettingSwitchRow({
              title: T('深色模式'),
              isOn: this.isDarkMode,
              onChange: (isOn: boolean) => {
                AppStorage.setOrCreate('isDarkMode', isOn);
                DataStore.setDark(isOn);
                this.applyColorMode(isOn);
              }
            })
            Divider().color($r('app.color.divider'))

            // 页面保护：入口占的就是原来「头像显示」那一行的位置。
            // 头像显示本身已收进该页面（和防窥/截屏/打码同属"别人看到什么"，放一起才讲得通）。
            this.protectEntry()

            // 「滚动隐藏顶栏与底栏」已迁到「外观设置 → 交互」：
            // 它本质是外观/动效开关，和材质、按压手感放在一起才找得到；
            // 这里的设置列表继续只放功能性开关（通知、提醒、深色模式等）。
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
          }

          // 常用功能：空闲教室查询 / 考试查询 / 学业情况
          // MaterialCard 承载（设置行整卡作为一张材质卡；间距/内边距承载方式同上）
          MaterialCard({
            cardRadius: 18,
            cardMargin: { top: 14 },
            cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
            cardBlur: GlassMaterial.cardBlurSolid(),
            cardBorderW: GlassMaterial.cardBorderWidth(),
            cardBorderC: GlassMaterial.borderColor(),
            cardShadow: GlassMaterial.cardShadowStyle()
          }) {
          Column() {
            SettingRow({
              icon: '', title: T('教室查询'), onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_EMPTY_ROOM });
              }
            })
            Divider().color($r('app.color.divider'))
            SettingRow({
              icon: '', title: T('考试查询'), onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_EXAM });
              }
            })
            Divider().color($r('app.color.divider'))
            SettingRow({
              icon: '', title: T('学业情况'), onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_ACADEMIC });
              }
            })
            Divider().color($r('app.color.divider'))
            // 快捷选课：移植自参考项目 zhengfang-apk 的正方选课/抢课模块
            SettingRow({
              icon: '', title: T('快捷选课'), onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_QUICK_SELECT });
              }
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
          }

          // 校园服务（网页端教务系统 / 服务大厅 / 智慧学工 / 学校官网，独立卡片避免设置区臃肿）
          // MaterialCard 承载（设置行整卡作为一张材质卡；间距/内边距承载方式同上）
          MaterialCard({
            cardRadius: 18,
            cardMargin: { top: 14 },
            cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
            cardBlur: GlassMaterial.cardBlurSolid(),
            cardBorderW: GlassMaterial.cardBorderWidth(),
            cardBorderC: GlassMaterial.borderColor(),
            cardShadow: GlassMaterial.cardShadowStyle()
          }) {
          Column() {
            // 0. 一卡通（原生接口：余额 / 当日 / 历史流水，只读，不挂失不改密）
            SettingRow({
              icon: '', title: T('一卡通'), value: '', onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_ECARD });
              }
            })
            Divider().color($r('app.color.divider'))
            // 0.1 图书馆（原生接口：在借/历史/欠款，与下面几个网页入口并列）
            SettingRow({
              icon: '', title: T('图书馆'), value: '', onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_LIBRARY });
              }
            })
            Divider().color($r('app.color.divider'))
            // 1. 网页端教务系统
            SettingRow({
              icon: '', title: T('教务系统'), value: '', onTap: () => {
                this.openWebPortal();
              }
            })
            Divider().color($r('app.color.divider'))
            // 页面保护（防窥 / 自动遮挡 / 隐藏数字）已收敛为「设置」卡里的单行入口（见 protectEntry）：
            // 它们都是应用设置，混在「校园服务」里既难找，也要在两个布局里各维护一遍
            // 1.1 云课堂（网页版：内嵌智教云页面，统一认证免密进入）
            SettingRow({
              icon: '', title: T('云课堂'), value: '网页版', onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_CLOUD_CLASS });
              }
            })
            Divider().color($r('app.color.divider'))
            // 2. 服务大厅（外部链接页打开，注入 SSO 会话保持登录态）
            SettingRow({
              icon: '', title: T('服务大厅'), value: '', onTap: () => {
                if (JwApi.USE_MOCK && !AppState.debugNetwork) {
                  this.getUIContext().getPromptAction().showToast({ message: T('当前模式禁止使用') });
                  return;
                }
                AppState.webUrl = Const.CAS_LOGIN_URL;
                AppState.webTitle = T('服务大厅');
                AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
              }
            })
            Divider().color($r('app.color.divider'))
            // 3. 智慧学工（外部链接页打开，注入 SSO 会话保持登录态）
            SettingRow({
              icon: '', title: T('智慧学工'), value: '', onTap: () => {
                if (JwApi.USE_MOCK && !AppState.debugNetwork) {
                  this.getUIContext().getPromptAction().showToast({ message: T('当前模式禁止使用') });
                  return;
                }
                AppState.webUrl = Const.ZHIHUI_XUEGONG_URL;
                AppState.webTitle = T('智慧学工');
                AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
              }
            })
            Divider().color($r('app.color.divider'))
            // 4. 学校官网（外部链接页打开）
            SettingRow({
              icon: '', title: T('学校官网'), value: '', onTap: () => {
                if (JwApi.USE_MOCK && !AppState.debugNetwork) {
                  this.getUIContext().getPromptAction().showToast({ message: T('当前模式禁止使用') });
                  return;
                }
                AppState.webUrl = 'https://www.njmu.edu.cn/';
                AppState.webTitle = T('学校官网');
                AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
              }
            })
            Divider().color($r('app.color.divider'))
            // 5. 校公众号（独立页面：学校各官方微信公众号，点击去关注）
            SettingRow({
              icon: '', title: '校公众号', value: '', onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_WECHAT_OA });
              }
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
          }

          // 设置（数据同步 → 清除缓存 → 恢复备份 → 清空数据 → 隐私协议 → 关于）
          // MaterialCard 承载（设置行整卡作为一张材质卡；间距/内边距承载方式同上）
          MaterialCard({
            cardRadius: 18,
            cardMargin: { top: 14 },
            cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
            cardBlur: GlassMaterial.cardBlurSolid(),
            cardBorderW: GlassMaterial.cardBorderWidth(),
            cardBorderC: GlassMaterial.borderColor(),
            cardShadow: GlassMaterial.cardShadowStyle()
          }) {
          Column() {
            // 1. 数据同步
            SettingRow({
              icon: '', title: T('数据同步'), value: this.lastSyncText(), onTap: () => {
                this.syncNow();
              }
            })
            Divider().color($r('app.color.divider'))
            // 5. 清除缓存（低配版清除数据：保留登录信息/登录 Cookie/用户设置，只删数据缓存）
            SettingRow({
              icon: '', title: T('清除缓存'), value: this.cacheSizeText, onTap: () => {
                this.getUIContext().getPromptAction().showDialog({
                  title: T('清除缓存'),
                  message: T('将删除课表、成绩、考试、通知、校历、头像等数据缓存，\n并释放网页内存与磁盘缓存，\n保留登录信息、登录 Cookie 与您的个性化设置。确认继续？'),
                  buttons: [
                    { text: T('取消'), color: $r('app.color.text_secondary') },
                    { text: T('确认清除'), color: '#DB5252', primary: true }
                  ]
                }).then((res) => {
                  if (res.index === 1) {
                    // 数据缓存（登录信息/历史账号/登录凭据/用户设置等一律保留）
                    // 统一走 clearServerCache()：它同时清服务端键、按学期生成的键前缀、
                    // 内存层（coursesMem 等）与**分键时间戳**（clearCacheStamps）。
                    // 改前这里是手写 key 清单，漏了「总评成绩 / 培养方案 / 等级考试」三个键，
                    // 也漏了 clearCacheStamps —— 清了缓存但内存层仍认为数据新鲜，学业页照旧显示旧值。
                    JwApi.clearServerCache();
                    // 图书馆：缓存 + meta 域会话（连同内存会话与「原生不可用」标记一起清，
                    // 否则清完缓存后内存里仍拿着旧会话，下次进图书馆还是旧数据）
                    LibApi.resetAll();
                    // 一卡通（余额/流水/常去地点，键 ecard_cache_v1，走 put 不参与全局时间戳）
                    EcardApi.clearDataCache();
                    // 清 WebView DOM 存储（新闻等网页缓存），保留 Cookie（教务登录会话）
                    try {
                      webview.WebStorage.deleteAllData();
                    } catch (e) {
                      // ignore
                    }
                    // 释放 WebView 内存（参考 DailyNic_HMOS trimMemoryByPressureLevel）
                    this.trimWebMemory();
                    // 清空应用磁盘缓存（模块级+应用级，EL1+EL2 四个目录：WebView HTTP 缓存、导出临时文件等）
                    this.clearModuleCaches();
                    this.clearAllCache();
                    this.getUIContext().getPromptAction().showToast({ message: T('已清除缓存（保留登录信息与设置）') });
                    this.refreshCacheSize(500);
                  }
                });
              }
            })
            Divider().color($r('app.color.divider'))
            // 6. 恢复备份（导出/导入：课表内容 + 课程表设置项 + 主题颜色，打包为 txt）
            SettingRow({
              icon: '', title: T('恢复备份'), value: this.lastBackupText(), onTap: () => {
                this.openBackupSheet();
              }
            })
            Divider().color($r('app.color.divider'))
            // 7. 清空数据（确认后自动重启应用）
            SettingRow({
              icon: '', title: T('清空数据'), value: '', onTap: () => {
                this.getUIContext().getPromptAction().showDialog({
                  title: T('清空数据'),
                  message: T('将清除全部使用记录（历史账号、缓存、个人信息等），此操作不可恢复，确认继续？'),
                  buttons: [
                    { text: T('取消'), color: $r('app.color.text_secondary') },
                    { text: T('确认清空'), color: '#DB5252', primary: true }
                  ]
                }).then((res) => {
                  if (res.index === 1) {
                    DataStore.clearAll();
                    AppState.profile = null;
                    this.getUIContext().getPromptAction().showToast({ message: T('数据已清空，正在重启…') });
                    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
                    const want: Want = {
                      bundleName: 'com.xndhelper.lzb',
                      abilityName: 'EntryAbility'
                    };
                    ctx.restartApp(want);
                  }
                });
              }
            })
            Divider().color($r('app.color.divider'))
            // 8. 关于（打开独立页面；版本号从 AppState.appVersion 动态读取，杜绝硬编码漏改）
            SettingRow({
              icon: '', title: '关于应用', value: `v${AppState.appVersion}`, onTap: () => {
                AppState.stack.pushPath({ name: Const.ROUTE_ABOUT });
              }
            })
            Divider().color($r('app.color.divider'))
            // 9/10. 日志收集 + 日志详情：**只在调试模式开启后才出现**。
            // 上架审核（《审核指南》3.4「应用显示含有测试数据」）会把常驻的日志入口与其中记录
            // 判成测试数据 —— 因此默认不显示。开启方式：关于页/登录页连点图标 5 次 + 密码。
            if (this.logEnabled) {
              Divider().color($r('app.color.divider'))
              // ⚠ 开关必须绑 `logCollecting`（只暂停采集），**不能绑 `logEnabled`**：
              //   绑 logEnabled 时用户点一下就把开关本身关掉 ⇒ 整段 if 变 false ⇒
              //   「日志收集」与「日志详情」两行同时消失，再也找不到入口（只能重新连点图标 5 次）。
              SettingSwitchRow({
                title: T('日志收集'),
                subtitle: T('自动记录使用与联网日志，便于排查问题'),
                isOn: this.logCollecting,
                onChange: (isOn: boolean) => {
                  LogStore.collecting = isOn;
                }
              })
              Divider().color($r('app.color.divider'))
              SettingRow({
                icon: '',
                title: T('日志详情'),
                value: this.logCollecting ? '● 收集中' : '○ 已暂停',
                valueColor: this.logCollecting ? Theme.colorOf(this.themeColor) : $r('app.color.text_tertiary'),
                onTap: () => {
                  AppState.stack.pushPath({ name: Const.ROUTE_LOG });
                }
              })
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
          }

        // 数据来源（Scroll 大 Column 内部）
        Column() {
          Text(T('数据来源: 南京医科大学教务系统')).fontSize(11)
            .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
          Text(T('南京医科大学新闻网')).fontSize(11)
            .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
            .margin({ top: 3 })
          Text(T('南京医科大学教务处')).fontSize(11)
            .fontColor(WallpaperTone.onWallpaperSecondary(this.wallpaperTone, this.isDarkMode))
            .margin({ top: 3 })
        }
        .width('100%')
        .margin({ top: 8, bottom: 12 })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 100 }) // 底部预留悬浮底栏高度，避免内容被遮挡
    }
    .width(DeviceForm.contentWOf(this.uiSizeClass))
    .constraintSize({ maxWidth: '100%' })
    .height('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring)
      // 沉浸导航：下滑推走底栏、上滑拉回（跟手）
      .onScroll((_x: number, offY: number) => { NavImmersive.onScrollStep(offY); })
      .onScrollStop(() => { NavImmersive.onScrollStop(); })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center) // 横屏/平板下 Scroll 水平居中
    }
    }
    .width('100%')
    .height('100%')
    // 壁纸功能：页面根背景透明，让主框架底层的全局壁纸透出（无壁纸时由 MainView 底层 bg_page 兜底）
    .backgroundColor(Color.Transparent)
        .bindSheet($$this.showBackupSheet, this.backupSheet(), {
      height: SheetSize.FIT_CONTENT,
      dragBar: true,
      // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
      showClose: false,
      // 标题改由面板内自绘（panelTitle），系统 title 画在面板材质之外，这里不再传
      // 必须显式透明：BindOptions.backgroundColor 默认 Color.White，而沉浸光感材质的视觉层级位于
      // backgroundColor **之下**，白底会把面板材质整块盖住（表现为「弹窗一点光感都没有」）。
      backgroundColor: Color.Transparent,
      blurStyle: sheetBlurStyle()
    })
    // 灰字广播依赖登记：grayTick 变化触发整页重算 graySecondary/grayTertiary 文本色（恒真不改变视觉）
    .opacity(this.grayTick >= 0 ? 1 : 1)
  }

  @Builder
  mineLandscape() {
    Row() {
      // 左列：个人信息 + 常用功能
      Scroll() {
        Column() {
          // 顶栏占位（随内容滚走）：内容从悬浮渐变标题栏下方开始
          Column()
            .width('100%')
            .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
          this.minePersonalSection()
        }
        .width('100%')
        .padding({ left: 16, right: 8, top: 12, bottom: 100 })
      }
      .layoutWeight(1)
      .height('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring)
      // 沉浸导航：下滑推走底栏、上滑拉回（跟手）
      .onScroll((_x: number, offY: number) => { NavImmersive.onScrollStep(offY); })
      .onScrollStop(() => { NavImmersive.onScrollStop(); })

      // 右列：设置
      Scroll() {
        Column() {
          // 顶栏占位（随内容滚走）：内容从悬浮渐变标题栏下方开始
          Column()
            .width('100%')
            .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
          this.mineSettingsSection()
        }
        .width('100%')
        .padding({ left: 8, right: 16, top: 12, bottom: 100 })
      }
      .layoutWeight(1)
      .height('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring)
      // 沉浸导航：下滑推走底栏、上滑拉回（跟手）
      .onScroll((_x: number, offY: number) => { NavImmersive.onScrollStep(offY); })
      .onScrollStop(() => { NavImmersive.onScrollStop(); })
    }
    .width('100%')
    .layoutWeight(1)
    .align(Alignment.Top)
    // 超宽窗口限宽：两列各占一半时，PC 全屏会让每列一千多像素，卡片被拉成横条
    .constraintSize({ maxWidth: this.landscapeCap() > 0 ? this.landscapeCap() : '100%' })
  }

  /** 横屏两列区的最大宽度（vp）；0 = 不限制。父级 Column 默认水平居中，限宽后自动居中 */
  private landscapeCap(): number {
    const s: string = this.uiSizeClass;
    if (s === DeviceForm.HUGE) {
      return 1600;
    }
    if (s === DeviceForm.EXPANDED) {
      return 1280;
    }
    return 0;
  }

  @Builder
  minePersonalSection() {
    // 头像卡片（始终显示；圆形头像由 showAvatar 开关控制）
    Row() {
      this.avatarCard()
    }
    .margin({ bottom: 14 })

    this.academicCard()

    // 外观设置（主题色/全局壁纸）→ 深色模式 → 头像显示
    // MaterialCard 承载（横屏列同样走材质卡；内边距挂内部内容容器、上间距走 cardMargin）
    MaterialCard({
      cardRadius: 18,
      cardMargin: { top: 14 },
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlurSolid(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle()
    }) {
    Column() {
      SettingRow({
        icon: '', title: T('外观设置'), value: this.personaValueText(), onTap: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_WALLPAPER });
        }
      })
      SettingRow({
        icon: '', title: T('语言与地区'), value: I18n.displayName(), onTap: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_LANGUAGE });
        }
      })
      Divider().color($r('app.color.divider'))
      // 桌面卡片：看 6 张卡片长什么样 + 一键把最新数据推给桌面
      SettingRow({
        icon: '', title: T('桌面卡片'), value: '', onTap: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_CARD_MANAGE });
        }
      })
      Divider().color($r('app.color.divider'))
      // 深色模式：整行可点，即时生效（默认浅色）
      SettingSwitchRow({
        title: T('深色模式'),
        isOn: this.isDarkMode,
        onChange: (isOn: boolean) => {
          AppStorage.setOrCreate('isDarkMode', isOn);
          DataStore.setDark(isOn);
          this.applyColorMode(isOn);
        }
      })
      Divider().color($r('app.color.divider'))
      // 页面保护（入口落在原「头像显示」的位置；头像显示已收进该页面）
      this.protectEntry()
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
    }

    // 常用功能：空闲教室查询 / 考试查询 / 学业情况
    // MaterialCard 承载（横屏列同样走材质卡；内边距挂内部内容容器、上间距走 cardMargin）
    MaterialCard({
      cardRadius: 18,
      cardMargin: { top: 14 },
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlurSolid(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle()
    }) {
    Column() {
      SettingRow({
        icon: '', title: T('教室查询'), onTap: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_EMPTY_ROOM });
        }
      })
      Divider().color($r('app.color.divider'))
      SettingRow({
        icon: '', title: T('考试查询'), onTap: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_EXAM });
        }
      })
      Divider().color($r('app.color.divider'))
      SettingRow({
        icon: '', title: T('学业情况'), onTap: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_ACADEMIC });
        }
      })
      Divider().color($r('app.color.divider'))
      // 快捷选课：移植自参考项目 zhengfang-apk 的正方选课/抢课模块
      SettingRow({
        icon: '', title: T('快捷选课'), onTap: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_QUICK_SELECT });
        }
      })
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
    }
  }

  /**
   * 页面保护入口（竖屏设置卡与横屏合并卡共用，避免两处各写一遍再改漏）。
   *
   * 2.10.21 起不再在这里平铺三行：防窥 / 自动遮挡 / 隐藏敏感数字属于同一件事，
   * 平铺在「通知、深色模式、日志收集」之间既看不出归属，也放不下"遮挡几秒后生效""禁止截屏"
   * 这类从属参数。现在统一进 `PageProtectPage`，这一行只显示"开了几项"。
   */
  @Builder
  protectEntry() {
    SettingRow({
      icon: '', title: T('页面保护'), value: this.protectSummary(), onTap: () => {
        AppState.stack.pushPath({ name: Const.ROUTE_PAGE_PROTECT });
      }
    })
  }

  /**
   * 页面保护摘要（右侧灰字）：`2/3` 表示三个开关里开了两个，`未启用` 表示全关。
   *
   * 为什么不写成"已开启"：三件事互相独立，"已开启"在只开了打码时是误导。
   */
  private protectSummary(): string {
    const shield: boolean = PrivacyShield.shieldOn();
    const shot: boolean = PrivacyShield.shotOn();
    const mask: boolean = PrivacyShield.maskNumbers();
    const on: number = (shield ? 1 : 0) + (shot ? 1 : 0) + (mask ? 1 : 0);
    return on === 0 ? T('未启用') : `${on}/3`;
  }

  @Builder
  mineSettingsSection() {
    // MaterialCard 承载：横屏右侧列（校园服务 + 设置）整卡作为一张材质卡；
    // 内边距（左右 16）挂内部内容容器，原 14vp 上间距走 cardMargin。
    MaterialCard({
      cardRadius: 18,
      cardMargin: { top: 14 },
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlurSolid(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle()
    }) {
    Column() {
      // 0. 通知与提醒（横屏右列最顶上）
      SettingRow({
        icon: '', title: T('通知与提醒'), value: this.notifySummary, onTap: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_NOTIFY_SETTINGS });
          this.refreshNotifySummary();
        }
      })
      Divider().color($r('app.color.divider'))
      // 0.1 一卡通（原生接口：余额 / 当日 / 历史流水，只读）
      SettingRow({
        icon: '', title: T('一卡通'), value: '', onTap: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_ECARD });
        }
      })
      Divider().color($r('app.color.divider'))
      // 0.2 图书馆（原生接口：在借/历史/欠款）
      SettingRow({
        icon: '', title: T('图书馆'), value: '', onTap: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_LIBRARY });
        }
      })
      Divider().color($r('app.color.divider'))
      // 1. 网页端教务系统（最顶上）
      SettingRow({
        icon: '', title: T('教务系统'), value: '', onTap: () => {
          this.openWebPortal();
        }
      })
      Divider().color($r('app.color.divider'))
      // 1.1 服务大厅（外部链接页打开，注入 SSO 会话保持登录态）
      SettingRow({
        icon: '', title: T('服务大厅'), value: '', onTap: () => {
          if (JwApi.USE_MOCK && !AppState.debugNetwork) {
            this.getUIContext().getPromptAction().showToast({ message: T('当前模式禁止使用') });
            return;
          }
          AppState.webUrl = Const.CAS_LOGIN_URL;
          AppState.webTitle = T('服务大厅');
          AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
        }
      })
      Divider().color($r('app.color.divider'))
      // 1.2 智慧学工（外部链接页打开，注入 SSO 会话保持登录态）
      SettingRow({
        icon: '', title: T('智慧学工'), value: '', onTap: () => {
          if (JwApi.USE_MOCK && !AppState.debugNetwork) {
            this.getUIContext().getPromptAction().showToast({ message: T('当前模式禁止使用') });
            return;
          }
          AppState.webUrl = Const.ZHIHUI_XUEGONG_URL;
          AppState.webTitle = T('智慧学工');
          AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
        }
      })
      Divider().color($r('app.color.divider'))
      // 1.3 学校官网（外部链接页打开）
      SettingRow({
        icon: '', title: T('学校官网'), value: '', onTap: () => {
          if (JwApi.USE_MOCK && !AppState.debugNetwork) {
            this.getUIContext().getPromptAction().showToast({ message: T('当前模式禁止使用') });
            return;
          }
          AppState.webUrl = 'https://www.njmu.edu.cn/';
          AppState.webTitle = T('学校官网');
          AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
        }
      })
      Divider().color($r('app.color.divider'))
      // 1.4 校公众号（独立页面：学校各官方微信公众号，点击去关注）
      SettingRow({
        icon: '', title: '校公众号', value: '', onTap: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_WECHAT_OA });
        }
      })
      Divider().color($r('app.color.divider'))
      // 2. 数据同步
      SettingRow({
        icon: '', title: T('数据同步'), value: this.lastSyncText(), onTap: () => {
          this.syncNow();
        }
      })
      Divider().color($r('app.color.divider'))
      // 5. 清除缓存（低配版清除数据：保留登录信息/登录 Cookie/用户设置，只删数据缓存）
      SettingRow({
        icon: '', title: T('清除缓存'), value: this.cacheSizeText, onTap: () => {
          this.getUIContext().getPromptAction().showDialog({
            title: T('清除缓存'),
            message: T('将删除课表、成绩、考试、通知、校历、头像等数据缓存，\n并释放网页内存与磁盘缓存，\n保留登录信息、登录 Cookie 与您的个性化设置。确认继续？'),
            buttons: [
              { text: T('取消'), color: $r('app.color.text_secondary') },
              { text: T('确认清除'), color: '#DB5252', primary: true }
            ]
          }).then((res) => {
            if (res.index === 1) {
              // 统一入口，理由见上一处「清除缓存」（服务端键 + 前缀键 + 内存层 + 分键时间戳）
              JwApi.clearServerCache();
              LibApi.resetAll();
              EcardApi.clearDataCache();
              try {
                webview.WebStorage.deleteAllData();
              } catch (e) {
                // ignore
              }
              this.trimWebMemory();
              this.clearModuleCaches();
              this.clearAllCache();
              this.getUIContext().getPromptAction().showToast({ message: T('已清除缓存（保留登录信息与设置）') });
              this.refreshCacheSize(500);
            }
          });
        }
      })
      Divider().color($r('app.color.divider'))
      // 6. 恢复备份（导出/导入：课表内容 + 课程表设置项 + 主题颜色，打包为 txt）
      SettingRow({
        icon: '', title: T('恢复备份'), value: this.lastBackupText(), onTap: () => {
          this.openBackupSheet();
        }
      })
      Divider().color($r('app.color.divider'))
      // 7. 清空数据（确认后自动重启应用）
      SettingRow({
        icon: '', title: T('清空数据'), value: '', onTap: () => {
          this.getUIContext().getPromptAction().showDialog({
            title: T('清空数据'),
            message: T('将清除全部使用记录（历史账号、缓存、个人信息等），此操作不可恢复，确认继续？'),
            buttons: [
              { text: T('取消'), color: $r('app.color.text_secondary') },
              { text: T('确认清空'), color: '#DB5252', primary: true }
            ]
          }).then((res) => {
            if (res.index === 1) {
              DataStore.clearAll();
              AppState.profile = null;
              this.getUIContext().getPromptAction().showToast({ message: T('数据已清空，正在重启…') });
              const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
              const want: Want = {
                bundleName: 'com.xndhelper.lzb',
                abilityName: 'EntryAbility'
              };
              ctx.restartApp(want);
            }
          });
        }
      })
      Divider().color($r('app.color.divider'))
      // 8. 关于（打开独立页面；版本号从 AppState.appVersion 动态读取）
      SettingRow({
        icon: '', title: '关于应用', value: `v${AppState.appVersion}`, onTap: () => {
          AppState.stack.pushPath({ name: Const.ROUTE_ABOUT });
        }
      })
      Divider().color($r('app.color.divider'))
      // 9/10. 日志收集 + 日志详情：**与竖屏一致，只在调试模式开启后才出现**。
      // ⚠ 此前「日志收集」开关是无条件渲染的（只有「日志详情」有条件）⇒ 平板横屏下
      //   正式版用户也能看到「测试数据」入口，与《审核指南》3.4 的策略冲突。
      if (this.logEnabled) {
        SettingSwitchRow({
          title: T('日志收集'),
          subtitle: T('自动记录使用与联网日志，便于排查问题'),
          isOn: this.logCollecting,
          onChange: (isOn: boolean) => {
            LogStore.collecting = isOn;
          }
        })
        Divider().color($r('app.color.divider'))
        SettingRow({
          icon: '',
          title: T('日志详情'),
          value: this.logCollecting ? '● 收集中' : '○ 已暂停',
          valueColor: this.logCollecting ? Theme.colorOf(this.themeColor) : $r('app.color.text_tertiary'),
          onTap: () => {
            AppState.stack.pushPath({ name: Const.ROUTE_LOG });
          }
        })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
    }
  }
}
