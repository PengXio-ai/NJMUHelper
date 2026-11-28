/**
 * 卡片数据契约（FormModel）
 *
 * 为什么要独立一层：卡片页面运行在系统的卡片渲染进程，**拿不到 Context / DataStore**，
 * 也无法调用 T()（I18n 的状态只在 FormExtensionAbility 进程里初始化过）。
 * 因此卡片需要的所有文案必须由 Ability 侧预先翻译成 lbl* 字段一起下发，
 * 卡片页里不出现任何中文，也不做业务判断（只用 status / nextClassState 这类结构化字段）。
 *
 * 依赖：本文件不 import 任何 @kit，两个进程都能安全引用。
 */

// 色值工具（纯函数、无 @kit 依赖）—— 卡片侧与 Ability 侧共用同一套实现，
// 避免「Ability 认为是合法色、卡片侧渲染成透明」这种跨进程口径分叉。
import { CardKit, normHex } from '../widgets/CardKit';

/** 契约版本：卡片页可用它做旧字段兼容 */
export const FORM_SCHEMA: number = 2;


/** 周课表 JSON 版本 */
export const WEEKLY_VER: number = 2;

/** 卡片尺寸（'2*2' / '2*4' / '4*4' / '2*1' / '1*2' / '6*4' / '2*3' / 'unknown'） */
export type FormSize = string;

/**
 * 卡片的用户自定义外观。
 *
 * 只存「用户改过的项」，空串一律表示"用默认值" —— 这样默认外观永远跟随 CardKit
 * 的深浅两套色值，不会在版本升级后被钉死在某一次写死的旧色上。
 */
export interface FormAppearance {
  /** 自定义卡片底色（`#RRGGBB` / `#AARRGGBB`；'' = 默认卡底） */
  bg: string;
  /** 自定义前景（文字/图标）色（'' = 按 bg 自动推导可读反色） */
  fg: string;
}

/** 空外观（默认配色）。模块级常量：热路径上不该每次 new */
export const NO_APPEARANCE: FormAppearance = { bg: '', fg: '' };

/** 外观解析结果（可直接喂给 buildFormData） */
export interface ResolvedAppearance {
  /** 规范化后的自定义底色（'' = 没设 / 非法） */
  bg: string;
  /** 规范化后的自定义前景色 */
  fg: string;
  /** 是否不透明版卡片 */
  solid: boolean;
  /** 卡片最终使用的主文字色（空串 = 退回默认配色） */
  textColor: string;
}

/**
 * 把「卡片名 + 用户外观 + 系统反色」解析成一份可直接下发的确定值。
 *
 * 为什么必须是**唯一入口**：这份逻辑同时被 `EntryFormAbility`（系统触发刷新）
 * 和 `FormRefresh`（App 内数据变了主动推）使用。两处各写一遍的话，
 * 迟早会出现「在应用里改完颜色是深蓝、等系统刷新一次又变回白卡」这种口径分叉。
 *
 * 优先级（从高到低）：
 *   ① 用户自定义前景色
 *   ② 按用户自定义底色推导的可读反色（只设底色、没设字色的情形）
 *   ③ 系统下发的反色（**仅透明卡**）
 *
 * ⚠ `solid` 只屏蔽**系统**反色，不能连用户选择一起屏蔽：
 *   不透明卡的卖点是"外貌固定、不随壁纸变"，所以系统反色对它没意义（换张壁纸会
 *   突然变浅字/变透明，等于用户白选）；但用户自己设的底色与字色恰恰是这张卡
 *   唯一的外观来源 —— 一起屏蔽掉就会出现「选了深蓝底、字还是深色」的黑底黑字。
 *
 * @param cardName form_config.json 的 name（用于识别 `*_solid_*`）
 * @param ap 用户外观（没设过传 NO_APPEARANCE）
 * @param sysTextColor 系统下发的反色主文字色（没下发传 ''）
 */
export function resolveAppearance(cardName: string, ap: FormAppearance,
  sysTextColor: string): ResolvedAppearance {
  const solid: boolean = (cardName ?? '').indexOf('_solid_') >= 0;
  const bg: string = normHex(ap.bg ?? '');
  const fg: string = normHex(ap.fg ?? '');
  // 系统反色只对透明卡有意义（solid 卡恒为空串 ⇒ 卡片侧退回标准深浅两套色）
  const sysTc: string = solid ? '' : sysTextColor;
  let tc: string = '';
  if (fg.length > 0) {
    tc = fg;
  } else if (bg.length > 0) {
    // 只设底色没设字色：按底色亮度自动配一个能读的反色。
    // 推导失败（理论上不会，bg 已规范化）就退回系统反色，绝不留空导致文字消失。
    const auto: string = CardKit.textOnBg(bg);
    tc = auto.length > 0 ? auto : sysTc;
  } else {
    tc = sysTc;
  }
  return { bg: bg, fg: fg, solid: solid, textColor: tc };
}

/** 学期状态 */
export const TERM_IN: string = 'inTerm';
export const TERM_BEFORE: string = 'beforeTerm';
export const TERM_AFTER: string = 'afterTerm';
export const TERM_UNKNOWN: string = 'unknown';

/** 下一节课状态 */
export const NC_ONGOING: string = 'ongoing';
export const NC_UPCOMING: string = 'upcoming';
export const NC_NONE: string = 'none';

/** 构建参数 */
export interface FormBuildOptions {
  /** 课程预告卡的轮播视图：0=今天 1=明天 2=下次有课日 */
  view: number;
  /**
   * 课程预告卡的「第几屏」（可选）：某天课程多于一屏时用它看下面的课。
   * 不传按 0 处理；FormDataBuilder 会按当前尺寸与条数把它夹回合法范围。
   */
  page?: number;
  /** 卡片尺寸（决定条数与版式） */
  size: FormSize;
  /** 卡片是否用深色配色（应用内深色开关优先，其次跟随系统） */
  isDark: boolean;
  /**
   * 卡片名（form_config.json 里的 name，如 `exam_countdown_2x2`）。
   *
   * 只用来**裁掉这张卡用不到的数据块**：一张考试卡点一下箭头，
   * 没必要把 116 条课表反序列化、算 7 天格子、遍历 14 天找下次有课日。
   * 不传 = 全量装配（自测与向后兼容的默认路径）。
   * 裁剪只影响「这张卡根本不读的字段」，卡片用到的字段一定照常填。
   */
  cardName?: string;
  /** 注入当前时间（便于自测；不传取 new Date()） */
  now?: Date;
  /**
   * 系统下发的反色主文字色（原样来自 `HOST_BG_INVERSE_COLOR_KEY`，不传/空串＝没下发）。
   * 只做透传，不做任何加工 —— 卡片页需要区分"没下发"和"下发了个深色"。
   */
  textColor?: string;
  /**
   * 用户自定义的卡片底色（`#RRGGBB` / `#AARRGGBB`；不传/空串 = 默认卡底）。
   * 与 {@link textColor} 分开：前者是用户选择，后者是系统下发。
   */
  cardBg?: string;
  /**
   * 这张卡是否是不透明版（`*_solid_*`）。
   *
   * solid 卡的语义是「外貌固定、不随壁纸变」，所以它必须**忽略系统反色**：
   * 否则用户明明选了不透明卡，换张壁纸又变透明了，等于白选。
   */
  solid?: boolean;
}

/** FormDimension 枚举值 → 尺寸字符串（不同版本透传的形态不一致，两种都要吃） */
const DIM_BY_NUM: Record<string, string> = {
  '1': '1*2',
  '2': '2*2',
  '3': '2*4',
  '4': '4*4',
  '5': '2*1',
  '6': '1*1',
  '7': '6*4',
  '8': '2*3'
};

/**
 * 把 onAddForm 拿到的维度参数归一化。
 * HarmonyOS 部分版本传 '2*2' 字符串，部分传 FormDimension 数值（1=1*2, 2=2*2, 3=2*4, 4=4*4…）。
 */
export function sizeOf(raw: Object | undefined | null): FormSize {
  if (raw === undefined || raw === null) {
    return 'unknown';
  }
  if (typeof raw === 'string') {
    const s: string = raw;
    if (s.indexOf('*') > 0) {
      return s;
    }
    const byNum: string | undefined = DIM_BY_NUM[s];
    return byNum === undefined ? 'unknown' : byNum;
  }
  if (typeof raw === 'number') {
    const byNum: string | undefined = DIM_BY_NUM[`${raw as number}`];
    return byNum === undefined ? 'unknown' : byNum;
  }
  return 'unknown';
}

/** 卡片可下发的值类型（formBindingData 只接受这三种） */
export type FormValue = string | number | boolean;

/**
 * FormPayload → 纯对象（下发前的最后一步）。
 *
 * 必须转：createFormBindingData 走 napi 参数转换，直接传类实例在部分系统版本上会丢字段
 * （症状是卡片只剩底色、标题空白），转成普通对象后与官方示例的下发形态完全一致。
 * 失败时返回最小可用集合，保证卡片至少能画出「标题 + 空态」，而不是白屏。
 */
export function toPayloadMap(p: FormPayload): Record<string, FormValue> {
  try {
    const plain: Record<string, FormValue> = JSON.parse(JSON.stringify(p)) as Record<string, FormValue>;
    plain['schema'] = FORM_SCHEMA;
    return plain;
  } catch (e) {
    const min: Record<string, FormValue> = {};
    min['schema'] = FORM_SCHEMA;
    min['formSize'] = p.formSize;
    min['isDark'] = p.isDark;
    min['view'] = p.view;
    min['page'] = p.page;
    min['textColor'] = p.textColor;
    // 外观也必须兜底：漏了自定义底色，异常路径下卡片会从「用户设的深蓝」跳回默认白卡，
    // 看着像"设置丢了"；漏了 solid，不透明卡会退回跟随壁纸
    min['cardBg'] = p.cardBg;
    min['solid'] = p.solid;
    min['lblClassPreview'] = p.lblClassPreview;
    min['lblTodayCourses'] = p.lblTodayCourses;
    min['lblExamCountdown'] = p.lblExamCountdown;
    min['lblScoreTitle'] = p.lblScoreTitle;
    min['lblWeeklyTitle'] = p.lblWeeklyTitle;
    min['lblNextClassTitle'] = p.lblNextClassTitle;
    min['lblMinuteUnit'] = p.lblMinuteUnit;
    return min;
  }
}

/**
 * 尺寸 → 列表最多显示条数（2*2 两条、2*4 六条、4*4 六条）。
 *
 * ⚠ 必须与 `ClassPreviewCard2x2.maxRows()` 同值：卡片用自己的 maxRows 算「共几屏」并随
 * postCardAction 上报 pc，Ability 用它给 page 取模。两处不等时会出现
 * 「翻到第 2 屏实际是第 1 屏」或「最后一屏点了不动」。
 * 2*4 从 4 提到 6：卡高 320vp，去掉标题/底栏/内边距还剩 250，4 行只占 112，下半截全空。
 */
export function rowsOf(size: FormSize): number {
  if (size === '2*4' || size === '4*4') {
    return 6;
  }
  if (size === '2*2') {
    return 2;
  }
  return 1;
}

/** 是否为大尺寸（4*4 及以上） */
export function isLarge(size: FormSize): boolean {
  return size === '4*4' || size === '6*4';
}

/**
 * 下发给卡片的扁平数据。
 * 全字段带默认值：任何字段缺失都不会让卡片白屏。
 */
export class FormPayload {
  schema: number = FORM_SCHEMA;
  formSize: FormSize = '2*2';
  isDark: boolean = false;
  view: number = 0;
  /** 课程预告卡的「第几屏」：0 起，配合 formSize 决定 slice 起点（其它卡恒 0） */
  page: number = 0;
  /** 当前日期档+当前尺寸下一共有几屏（1 表示一屏放得下，卡片不画翻页条） */
  pageCount: number = 1;
  /**
   * 用户自定义的卡片底色（`#RRGGBB` / `#AARRGGBB`；空串 = 用默认卡底）。
   *
   * 为什么要与 {@link textColor} 分开存：
   *   `textColor` 的语义是「系统下发的反色」，它**同时**决定"这张卡是否走背板透明"；
   *   而自定义底色是用户的显式选择，不该被系统反色的有无左右。
   *   合成一个字段会让「设了实色底 + 系统也下发了反色」变成"透明底 + 自定义字色"。
   *   卡片侧由 `CardKit.cardBg(dark, textColor, cardBg)` 按「自定义底色 > 系统透明 > 默认卡底」取。
   */
  cardBg: string = '';
  /**
   * 这张卡是否是「不透明版」（form_config 里 `*_solid_*` 且 `transparencyEnabled:false`）。
   *
   * 判据由 Ability 侧按 form name 后缀判定后下发，卡片页不自己猜名字：
   *   solid 卡即使系统误下发反色，也必须保持实色底 —— 否则用户选的"不透明版"
   *   在换了张壁纸之后突然变透明，等于选择失效。
   */
  solid: boolean = false;
  /**
   * 系统下发的反色主文字色（`HOST_BG_INVERSE_COLOR_KEY` 的 mTextColor，#RRGGBB / #AARRGGBB）。
   *
   * 空串 = 系统没有下发（旧机型 / 未开通背板透明卡片权益 / 非透明场景）。
   * 卡片页用它做**三态判据**：非空才透明、才反色；空则退回标准不透明卡底。
   * 千万别把它当"默认白字"用 —— 没有反色却涂白字，浅色壁纸下整张卡就看不见了。
   */
  textColor: string = '';

  // ── 学期 ──
  status: string = TERM_UNKNOWN;
  week: number = 0;
  totalWeeks: number = 19;
  daysToStart: number = 0;
  /** 第 8 周 / 距开学 5 天 / 已放假（已翻译） */
  weekLabel: string = '';
  /** 10月29日 周四（已翻译） */
  dateLabel: string = '';
  /** 更新于 12:30（已翻译） */
  refreshLabel: string = '';

  // ── 今天 / 明天 / 下次有课日（[{n,t,r,c,s}]） ──
  todayJson: string = '[]';
  tomorrowJson: string = '[]';
  nextDayJson: string = '[]';
  todayCount: number = 0;
  tomorrowCount: number = 0;
  nextDayCount: number = 0;
  /** 三组里是否有任何一组非空 */
  hasCourses: boolean = false;
  /** 明天/下次有课日的日期标签（已翻译） */
  nextDayLabel: string = '';

  // ── 本周课表（v2：{"w":8,"days":[[{n,t,r,c}]×7]}） ──
  weeklyVer: number = WEEKLY_VER;
  weeklyJson: string = '{}';
  weeklyEmpty: boolean = true;
  /** 七个星期简称（["一","二"…]，已按当前语言生成） */
  weekShortJson: string = '[]';
  /** 今天星期几（1=周一 … 7=周日），4*4 周视图用来高亮今天 */
  todayWeekday: number = 1;

  // ── 下一节课 ──
  nextClassState: string = NC_NONE;
  /** {"n","r","s","e","m","d"}：名称/教室/开始/结束/分钟/日偏移 */
  nextClassJson: string = '{}';
  /** 还有 25 分钟 / 上课中 / 今日已无课（已翻译） */
  nextClassLabel: string = '';

  // ── 考试 ──
  hasExam: boolean = false;
  /** 无真实考试时的示例态（卡片淡化显示并提示去选择） */
  isDemoExam: boolean = false;
  examName: string = '';
  examDays: number = 0;
  /** 25天后 / 今天 / 3天前（已翻译） */
  examDaysLabel: string = '';
  examTime: string = '';
  examLocation: string = '';
  /**
   * 待考列表 `[{n,d,dl,dt,tt,l}]`（最多 6 场，按日期升序；用户选中的那场排最前）。
   * 考试卡 2*4 直接列出，2*2 只取 examIndex 那一场；左右滑动/箭头在 Ability 侧改 view 翻页。
   */
  examJson: string = '[]';
  /** 待考场数（= examJson 的条数） */
  examCount: number = 0;
  /** 当前显示第几场（已按 examCount 归一化，0 起） */
  examIndex: number = 0;

  // ── 学业成绩 ──
  hasScore: boolean = false;
  scoreGpa: string = '--';
  scoreRank: string = '--';
  scoreCredit: string = '--';
  scoreTerm: string = '';
  /** 已修学分占计划学分的百分比（0~100，无数据为 0） */
  scorePercent: number = 0;

  // ── 预翻译文案（卡片渲染进程不能用 T()，只能读这里） ──
  lblClassPreview: string = '';
  lblTodayCourses: string = '';
  lblExamCountdown: string = '';
  lblScoreTitle: string = '';
  lblWeeklyTitle: string = '';
  lblNextClassTitle: string = '';
  lblNoCourseData: string = '';
  lblOpenSchedule: string = '';
  lblNoClassToday: string = '';
  lblRestToday: string = '';
  lblTermNotStarted: string = '';
  lblNoExam: string = '';
  lblPickExam: string = '';
  /** 状态文案模板：上课中 / 还有 {0} 分钟（卡片侧按当前时间重算分钟数） */
  lblOngoing: string = '';
  lblMinutesLeft: string = '';
  /** 单位词「分钟」：锁屏 1*1 圆形卡放不下整句，只显示「25 / 分钟」 */
  lblMinuteUnit: string = '';
  lblDemoExam: string = '';
  lblDemoHint: string = '';
  lblDemoAction: string = '';
  /** 待考 3 场 */
  lblExamsLeft: string = '';
  /** 第 2 / 3 场（翻页位置提示） */
  lblExamPos: string = '{0}/{1}';
  lblNoScore: string = '';
  lblSignInHint: string = '';
  lblOpenAcademic: string = '';
  lblRank: string = '';
  lblCredit: string = '';
  lblToday: string = '';
  lblTomorrow: string = '';
  lblNoClassWeek: string = '';
  lblNoMoreToday: string = '';
  lblGpa: string = 'GPA';
}
