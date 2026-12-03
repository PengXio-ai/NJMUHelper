/**
 * 全局常量：作息时间、色板、快捷入口等
 */
import { QuickEntry } from '../model/Models';
import { I18n, T } from './I18n';

/** 一节课的时间段 */
export interface SectionTime {
  index: number;
  start: string;
  end: string;
}

export class Const {
  /** 课表总节次（南京医科大学作息，15 节） */
  static readonly SECTION_COUNT: number = 15;

  /** 节次时间表（南京医科大学官方作息，15 节） */
  static readonly SECTIONS: SectionTime[] = [
    { index: 1, start: '08:00', end: '08:40' },
    { index: 2, start: '08:50', end: '09:30' },
    { index: 3, start: '09:40', end: '10:20' },
    { index: 4, start: '10:30', end: '11:10' },
    { index: 5, start: '11:20', end: '12:00' },
    { index: 6, start: '12:10', end: '12:20' },
    { index: 7, start: '14:00', end: '14:40' },
    { index: 8, start: '14:50', end: '15:30' },
    { index: 9, start: '15:40', end: '16:20' },
    { index: 10, start: '16:30', end: '17:10' },
    { index: 11, start: '17:20', end: '18:00' },
    { index: 12, start: '18:10', end: '18:20' },
    { index: 13, start: '19:00', end: '19:40' },
    { index: 14, start: '19:50', end: '20:30' },
    { index: 15, start: '20:40', end: '21:20' }
  ];

  /**
   * 节次所属的时段（上午 / 下午 / 晚上）。
   * ⚠ 必须是 getter：static readonly 在类加载时求值一次，切换语言后不会更新。
   */
  static get SECTION_PERIODS(): string[] {
    const am: string = T('上午');
    const pm: string = T('下午');
    const ev: string = T('晚上');
    return [am, am, am, am, am, am, pm, pm, pm, pm, pm, pm, ev, ev, ev];
  }

  /** 周一到周日的短名（周一 / Mon）：getter，随界面语言变化 */
  static get WEEK_LABELS(): string[] {
    return I18n.weekShort();
  }

  /** 周次圆点单字（中文「一」，英文「Mo」，日文「月」…，由各语言地域表提供） */
  static get WEEK_SHORT(): string[] {
    return I18n.weekInitials();
  }

  /** 课程块背景色板 */
  static readonly COURSE_BG: Resource[] = [
    $r('app.color.course_bg_1'), $r('app.color.course_bg_2'), $r('app.color.course_bg_3'), $r('app.color.course_bg_4'),
    $r('app.color.course_bg_5'), $r('app.color.course_bg_6'), $r('app.color.course_bg_7'), $r('app.color.course_bg_8')
  ];

  /** 课程块文字色板 */
  static readonly COURSE_FG: Resource[] = [
    $r('app.color.course_fg_1'), $r('app.color.course_fg_2'), $r('app.color.course_fg_3'), $r('app.color.course_fg_4'),
    $r('app.color.course_fg_5'), $r('app.color.course_fg_6'), $r('app.color.course_fg_7'), $r('app.color.course_fg_8')
  ];

  /**
   * 首页快捷入口（通知/校历已下放到右上角"消息"入口与日历组件）。
   * title 随语言翻译；icon 是图标查找键（中文常量），**不能**翻译。
   */
  /** 快捷入口缓存：同一语言下复用同一份数组，避免每次 build 都新建 6 个对象 + 6 次 $r 解析 */
  private static quickCache: QuickEntry[] = [];
  private static quickRev: number = -1;

  static get QUICK_ENTRIES(): QuickEntry[] {
    const rev: number = I18n.revision();
    if (Const.quickRev === rev && Const.quickCache.length > 0) {
      return Const.quickCache;
    }
    Const.quickCache = [
      // icon 是图标查找键（中文常量），**绝不能**翻译，否则英文下取不到图标
      { key: 'today', title: T('今日课表'), icon: '今日课表', color: $r('app.color.accent_blue') },
      { key: 'exam', title: T('考试查询'), icon: '考试查询', color: $r('app.color.accent_orange') },
      { key: 'score', title: T('成绩查询'), icon: '成绩查询', color: $r('app.color.accent_purple') },
      { key: 'room', title: T('教室查询'), icon: '教室查询', color: $r('app.color.accent_blue') },
      { key: 'jw', title: T('教务系统'), icon: '教务系统', color: $r('app.color.brand') },
      { key: 'cloud', title: T('云课堂'), icon: '云课堂', color: $r('app.color.accent_purple') }
      // 一卡通 / 图书馆已改为首页的并排方卡（HomeView.campusCards），不再占快捷入口位：
      // 它们带实时数字，塞进 48vp 的入口小卡里只能显示名字，不如单独两张可读的方卡
    ];
    Const.quickRev = rev;
    return Const.quickCache;
  }

  // ─────────────────────── 支持与交流（关于页）───────────────────────

  /** 用户群名称（关于页与二维码弹层显示） */
  static readonly QQ_GROUP_NAME: string = '南医大鸿蒙用户互助群';
  /** 用户群群号（可一键复制，方便手动搜索加群） */
  static readonly QQ_GROUP_NO: string = '241976720';
  /**
   * 用户群加群链接（QQ 官方「扫码加群」短链）。
   *
   * 用系统 viewData 打开：装了 QQ 且声明了该域名则会直达 QQ，否则落到浏览器再由页面唤端。
   * 不需要 querySchemes 白名单 —— 只发 viewData，不做「装没装 QQ」的探测。
   */
  static readonly QQ_GROUP_URL: string = 'https://qm.qq.com/q/m2CnqD5K36';

  /**
   * 关于页「支持与交流」区块总开关。
   *
   * ⚠ 上架相关：应用商店对「应用内出现个人收款二维码」是敏感项，个别审核会判为
   * 「引导站外支付」而驳回。真遇到这种情况，把 `SHOW_DONATE` 改 false 重新打包即可 ——
   * 赞赏那一半整块不渲染，用户群不受影响，也不用回退任何代码。
   */
  static readonly SHOW_USER_GROUP: boolean = true;
  static readonly SHOW_DONATE: boolean = true;

  /** 页面路由名 */
  static readonly ROUTE_EXAM: string = 'ExamPage';
  static readonly ROUTE_NOTICE: string = 'NoticePage';
  static readonly ROUTE_NOTICE_DETAIL: string = 'NoticeDetailPage';
  static readonly ROUTE_ACADEMIC: string = 'AcademicPage';
  /** 成绩查询页（学业情况页内的二级入口；首页快捷入口"成绩查询"直达） */
  static readonly ROUTE_SCORE: string = 'ScorePage';
  static readonly ROUTE_PRIVACY: string = 'PrivacyPage';
  /** 用户协议页（关于页底部卡片入口） */
  static readonly ROUTE_TERMS: string = 'TermsPage';
  static readonly ROUTE_ABOUT: string = 'AboutPage';
  /** 更新日志（完整历史）页：关于应用页「查看全部更新日志」入口 */
  static readonly ROUTE_CHANGELOG: string = 'ChangelogPage';
  /** 通知与提醒设置页 */
  static readonly ROUTE_NOTIFY_SETTINGS: string = 'NotifySettingsPage';
  /**
   * 页面保护（隐私保护）设置页。
   *
   * 「我的」页原先平铺三条（系统防窥 / 离开自动遮挡 / 隐藏敏感数字），
   * 既看不出它们属于同一件事，也没地方放"遮挡几秒后生效""要不要禁止截屏"这类从属参数。
   */
  static readonly ROUTE_PAGE_PROTECT: string = 'PageProtectPage';
  /** 语言与地区（界面语言切换）页：入口在「我的」设置区 */
  static readonly ROUTE_LANGUAGE: string = 'LanguagePage';
  /** 桌面卡片管理（6 张卡片预览 + 立即刷新） */
  static readonly ROUTE_CARD_MANAGE: string = 'CardManagePage';
  /**
   * 单张卡片的外观编辑页（自定义底色/前景色 + 实时预览）。
   *
   * 入口有两处：卡片管理页每张已添加卡片的「外观」按钮，以及卡片本身右上角的
   * 小齿轮热区（postCardAction → router）。目标卡片由 `AppState.formEditId` 承载 ——
   * 本项目全部二级页都是「无参构造 + 读 AppState」的模式（没有任何页面用
   * `getParamByName`），沿用同一套，别为这一页单独引入路由参数。
   */
  static readonly ROUTE_CARD_APPEARANCE: string = 'CardAppearancePage';
  /** 课表原文件（原始导入识别文件）查看页：课表页底部「课表原文件」入口 */
  static readonly ROUTE_COURSE_RAW: string = 'CourseRawPage';
  /** 快捷选课：移植自参考项目的正方选课/抢课模块，入口在「我的」学业情况下方 */
  static readonly ROUTE_QUICK_SELECT: string = 'QuickSelectPage';
  static readonly ROUTE_EMPTY_ROOM: string = 'KxjsPage';
  static readonly ROUTE_NEWS_DETAIL: string = 'NewsDetailPage';
  static readonly ROUTE_LOG: string = 'LogPage';
  static readonly ROUTE_SEARCH: string = 'SearchResultPage';
  static readonly ROUTE_WEB_PAGE: string = 'WebViewPage';
  static readonly ROUTE_WALLPAPER: string = 'WallpaperPage';
  /** 背景裁剪页（外观设置 → 背景 → 更换背景，选图后裁剪缩放平移） */
  static readonly ROUTE_BG_CROP: string = 'BackgroundCropPage';
  /** 字体管理页（外观设置 → 字体 → 字体管理） */
  static readonly ROUTE_FONT_MANAGE: string = 'FontManagePage';
  /** 校公众号页（我的 → 校园服务 → 校公众号，展示学校各微信公众号并引导关注） */
  static readonly ROUTE_WECHAT_OA: string = 'WechatOAPage';
  /** 学院公告订阅页（南医新闻 → 官网直达 → 学院公告） */
  static readonly ROUTE_COLLEGE_NOTICE: string = 'CollegeNoticePage';
  /** 云课堂页（智教云：我的课程 / 课堂实录 / 通知） */
  static readonly ROUTE_CLOUD_CLASS: string = 'CloudClassPage';
  /** 今日课表页（首页快捷入口「今日课表」直达：只展示当天课程与倒计时） */
  static readonly ROUTE_TODAY_SCHEDULE: string = 'TodaySchedulePage';
  /** 教学周历页（首页「日历」卡右上入口：教学周 × 周一~周日的完整周网格） */
  static readonly ROUTE_TEACHING_CALENDAR: string = 'TeachingCalendarPage';
  /** 图书馆页（我的 → 校园服务：在借 / 借阅历史 / 逾期 / 欠款，走 meta.njmu.edu.cn 明文 JSON 接口） */
  static readonly ROUTE_LIBRARY: string = 'LibraryPage';
  /** 通知公告中心（首页「通知公告」卡的「查看更多」；四源合并：教务 / 学校 / 学工 / 科研） */
  static readonly ROUTE_NOTICE_CENTER: string = 'NoticeCenterPage';
  /** 教务通知详情（原生渲染 + 附件下载；与「消息」的 NoticeDetailPage 不是同一类数据） */
  static readonly ROUTE_JW_NOTICE_DETAIL: string = 'JwNoticeDetailPage';
  /**
   * 一卡通页（首页余额卡 / 我的 → 校园服务：余额 + 当日 + 历史流水，**只读**）。
   * 注意别叫 CardPage —— 项目已有 CardManagePage（桌面服务卡片管理），会撞名混淆。
   */
  static readonly ROUTE_ECARD: string = 'EcardPage';

  // ─────────────────────── 南依助手（小艺智能体入口）───────────────────────
  //
  // 应用内**不自己画对话界面**：官方做法是 Agent Framework Kit 的 FunctionComponent，
  // 点一下由系统把小艺对话窗口拉起来，问答、多轮、语音全在小艺里完成，
  // 本应用只负责提供数据（端 A2A：NjmuAgentExtAbility + AgentQuery）。
  //
  // agentId 是智能体的唯一标识，在小艺开放平台**创建智能体后**从「智能体配置页的网址链接」里取，
  // 形如 `agentproxy...` 或 `agent...`（长度 1~64）。它不是 bundleName，也不能自己编。
  // 取法：配置页网址里 `?agentId=` 后面那一段，到下一个 `&` 为止。
  // ⚠ 平台侧改了智能体（重建 / 换模式）agentId 会变，届时只改这一个常量。
  /** 小艺开放平台上的「南依助手」智能体 ID（空串＝尚未从平台取得，入口按钮不会渲染） */
  static readonly AGENT_ID: string = 'agentb5320b36248f4081b793bdd775cfa819';
  /**
   * 拉起智能体时预填给用户的第一句话。
   * 用 getter：切换界面语言要跟着变，static readonly 只会求值一次。
   */
  static get AGENT_QUERY(): string {
    return T('今天有什么课');
  }

  /** 教务系统网址（应用内 WebView 打开）。南医大教务系统域名 jwpt.njmu.edu.cn（2026-10 抓包实测，非旧 IP 202.195.176.76）。 */
  static readonly WEB_PORTAL_URL: string = 'https://jwpt.njmu.edu.cn/jwglxt/xtgl/index_initMenu.html';
  /** 教务系统登录页（应用内 WebView 打开，"网页版登录"切换到「教务系统」时使用） */
  static readonly WEB_LOGIN_URL: string = 'https://jwpt.njmu.edu.cn/jwglxt/xtgl/login_slogin.html';

  /** ── 图书馆（meta.njmu.edu.cn，自建 OPAC） ── */
  /** 图书馆主机名（Cookie / 绝对 URL 都按它拼） */
  static readonly LIB_HOST: string = 'meta.njmu.edu.cn';
  /** 图书馆根地址 */
  static readonly LIB_BASE_URL: string = 'https://meta.njmu.edu.cn';
  /**
   * 图书馆 CAS 引导入口：直接 GET 这个页面会 302 到 authserver，
   * 带 CASTGC 时自动回跳并建立 meta 域会话（无需单独密码）。
   */
  static readonly LIB_ENTRY_URL: string = 'https://meta.njmu.edu.cn/space/reader/lendList';
  /**
   * 图书馆的 CAS service 地址（抓包实测：authserver 302 的 service 参数就是这个，
   * 注意它带 :443）。主动换票兜底时用它换 ST，再带 ticket 直连落地。
   */
  static readonly LIB_CAS_SERVICE: string = 'https://meta.njmu.edu.cn:443/meta-local/opac/cas/rosetta';

  /**
   * ── 一卡通（yktcx.njmu.edu.cn，2011 老查询系统）──
   *
   * 三套一卡通系统里只有这套是原生客户端能完整复现的：
   *   · `ecard.njmu.edu.cn`（新服务平台）校外不可达，且圈存/网费/水电费都在那边 → 本期不做
   *   · `ydpt.njmu.edu.cn`（慧新e校 H5）**2026-11-25 实测判死**：CAS SSO 入口 302 到内网
   *     `http://20.20.21.68:60021/cas/redirect/null`（校外 TCP 超时），且 CAS 对
   *     `berserker-auth/cas/login/njmu` 回「应用未注册」；学号登录要 ydpt 自有密码（用户从未设置，
   *     一直靠微信免密），openId 登录又只能由微信 OAuth 下发 → 三条路全断，本期不做
   *   · `yktcx.njmu.edu.cn` 免 CAS、纯表单 POST、无签名、无 JS 加密，只认 JSESSIONID → 走这条
   *
   * 三个必须知道的坑：
   *   ① 明文 HTTP。本项目 network_config 默认 cleartextTrafficPermitted=false，
   *      必须在 module.json5 挂 ohos.network.security.config 并把本域加白（见 network_config.json）。
   *   ② 全站 GBK/gb2312，`charset` 不在响应头里可靠出现 → 固定按 GBK 解码
   *      （唯一例外 /accountInfo.action 是 utf-8，但本功能不用它：它的「余额」恒 0.00，是死字段）。
   *   ③ 历史流水是 4 跳表单链，每跳 action 上挂一次性令牌 `__continue=<32 位 hex>`，每响应一次就换新，
   *      **必须从上一跳 HTML 里取，不能自己拼**。
   */
  static readonly ECARD_HOST: string = 'yktcx.njmu.edu.cn';
  /** 根地址（**明文 http**，见上方 ①） */
  static readonly ECARD_BASE_URL: string = 'http://yktcx.njmu.edu.cn';
  /** 登录页：GET 这一步下发 JSESSIONID（登录 POST 本身不下发新 Cookie） */
  static readonly ECARD_LOGIN_PAGE: string = '/homeLogin.action';
  /** 算术验证码图片（响应头无 Content-Type，靠魔数判 png/jpeg） */
  static readonly ECARD_CAPTCHA: string = '/getCheckpic.action';
  /** 登录提交（表单 POST，固定 6 位查询密码；成功返回 frameset，无 302） */
  static readonly ECARD_LOGIN_POST: string = '/loginstudent.action';
  /** 电子账户入口页（含 `<select name="account">` 卡号列表） */
  static readonly ECARD_ACCOUNT_PAGE: string = '/accounttranUser.action';
  /** 电子账户明细：**余额唯一可信来源**（表格里 `000 | 电子账户 | 5.53`，单位元） */
  static readonly ECARD_BALANCE_POST: string = '/accountTranInfo.action';
  /** 历史流水 4 跳链的同一个 action（令牌挂在 query 上） */
  static readonly ECARD_HIST_PAGE: string = '/accounthisTrjn.action';
  /** 当日流水入口页 */
  static readonly ECARD_TODAY_PAGE: string = '/accounttodayTrjn.action';
  /** 当日流水结果页 —— 服务端拼写就是 `todat`，照抄别改 */
  static readonly ECARD_TODAY_POST: string = '/accounttodatTrjnObject.action';

  /** ── 南医大统一身份认证（authserver.njmu.edu.cn，金智 IDS） ── */
  /** 统一认证平台根域名（用于 Cookie 的 host 匹配） */
  static readonly AUTH_HOST: string = 'authserver.njmu.edu.cn';
  /** 统一认证登录页（金智 IDS，AES 加密密码） */
  static readonly CAS_LOGIN_URL: string =
    'https://authserver.njmu.edu.cn/authserver/login';
  /** 统一认证平台主页（根域） */
  static readonly AUTH_HOME_URL: string = 'https://authserver.njmu.edu.cn/';
  /** 找回密码页（南医大统一身份认证平台，应用内 WebView 打开） */
  static readonly FORGOT_PASSWORD_URL: string =
    'https://authserver.njmu.edu.cn/authserver/getBackPasswordMainPage.do';

  /** ── 教务系统 SSO 桥接 ── */
  /** 教务系统主机名（2026-10 抓包实测：jwpt.njmu.edu.cn，非旧 IP 202.195.176.76） */
  static readonly JW_HOST: string = 'jwpt.njmu.edu.cn';
  /** 教务系统根地址（HTTPS） */
  static readonly JW_BASE_URL: string = 'https://jwpt.njmu.edu.cn';
  /**
   * 教务系统 SSO 回调端点。2026-10 抓包实测：南医大教务系统真实域名是
   * jwpt.njmu.edu.cn，统一认证桥接端点是 /sso/jzlogin（非旧的 /jwglxt/sso/jziotlogin）。
   * 流程：authserver 登录拿 CASTGC → 带 service=https://jwpt.njmu.edu.cn/sso/jzlogin 换 ST(ticket)
   * → 带 ticket 访问 /sso/jzlogin → 302 到 /jwglxt/ticketlogin?uid&timestamp&verify
   * → 拿到 jwglxt 的 JSESSIONID + MOD_AUTH_CAS。
   */
  static readonly JW_SSO_BRIDGE_URL: string =
    'https://jwpt.njmu.edu.cn/sso/jzlogin';
  /**
   * 教务系统「统一身份认证登录」跳转地址（服务大厅/门户里教务应用入口的 pcAccessUrl）。
   * 与 JW_SSO_BRIDGE_URL 同端点（门户「教务系统」应用的 pcAccessUrl 即 https://jwpt.njmu.edu.cn/sso/jzlogin）。
   */
  static readonly JW_BRIDGE_FROM_HALL_URL: string =
    'https://jwpt.njmu.edu.cn/sso/jzlogin';
  /** 服务大厅首页 —— 南医大融合门户为 i.njmu.edu.cn，教务系统主页为 jwpt.njmu.edu.cn */
  static readonly SERVICE_HALL_URL: string = 'https://i.njmu.edu.cn/';
  /**
   * 智慧学工（我的页入口）：南医大暂无独立智慧学工 SSO，指向教务系统主页占位。
   */
  static readonly ZHIHUI_XUEGONG_URL: string =
    'https://jwpt.njmu.edu.cn/jwglxt/xtgl/index_initMenu.html';
  /**
   * 首页「官网通知」数据源：南医大官网「通知公告」栏目（2026-10 实测 URL）。
   */
  static readonly JWC_LIST_URL: string = 'https://www.njmu.edu.cn/607/list.htm';
  /** 教务处官网「课程及学分」：绩点计算方法（南医大暂无公开栏目，留空占位） */
  static readonly JWC_KJXF_URL: string = '';
  /**
   * 校历（日历）数据源：南医大教学管理处官网「下载专区」栏目（2026-10 实测 URL）。
   * 校历文章在此栏目发布（如「2026-2027学年校历」，含 .xlsx / .jpg 附件）。
   * 注意：不是教务处 jwc.njmu.edu.cn，也不是 www.njmu.edu.cn/607（那是通知公告）。
   */
  static readonly JXRL_LIST_URL: string = 'https://jxglc.njmu.edu.cn/20004/list.htm';

  /** ── 南医大官网直达入口（新闻页「官网直达」快捷栏） ── */
  /** 医药实验动物中心（iacuc.njmu.edu.cn，2026-10 实测） */
  static readonly ANIMAL_CENTER_URL: string = 'https://iacuc.njmu.edu.cn/';
  /** 大型仪器创新部（创新器械管理，dycx.njmu.edu.cn，2026-10 实测） */
  static readonly INSTRUMENT_URL: string = 'https://dycx.njmu.edu.cn/';

  /** ── 云课堂（智教云 TeachingCenterStudentWeb） ── */
  /** 云课堂根地址 */
  static readonly CC_BASE_URL: string = 'https://zjy.njmu.edu.cn';
  /** 云课堂教学中心学生端入口（SSO 登录起始） */
  static readonly CC_LOGIN_URL: string =
    'https://zjy.njmu.edu.cn/ssoserver/login?platformNumber=002&platformType=4&parentPlatformNum=010';
  /** 云课堂 SSO 回调（CAS service，带 platform 参数） */
  static readonly CC_SSO_SERVICE: string =
    'https://zjy.njmu.edu.cn/ssoserver/login/singleSignOnSchool?platform=002,4,010';
  /** 云课堂业务请求 Referer（网关强校验，缺即 401） */
  static readonly CC_REFERER: string =
    'https://zjy.njmu.edu.cn/TeachingCenterStudentWeb/index.html';
  /** 云课堂鉴权 API 前缀 */
  static readonly CC_API_AUTH: string = 'https://zjy.njmu.edu.cn/authoritycontrolplatformapi';
  /** 云课堂课程 API 前缀 */
  static readonly CC_API_COURSE: string = 'https://zjy.njmu.edu.cn/courseApi';
  /** 云课堂教学业务 API 前缀 */
  static readonly CC_API_TEACH: string = 'https://zjy.njmu.edu.cn/teachingApi';
}
