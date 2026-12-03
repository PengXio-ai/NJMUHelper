/**
 * 卡片文案（FormText）—— 唯一一处为卡片产出可见文字的地方
 *
 * 背景：卡片页面跑在系统的卡片渲染进程，那里没有 Context、没有 DataStore，
 * I18n 的状态也只在 FormExtensionAbility 进程里初始化过，所以卡片里调 T() 只会拿到中文原 key。
 * 结论：卡片的所有文案必须在这里（Ability 进程）预翻译好，再随 payload 下发。
 *
 * 约定：
 *  - 这里只拼文案，不做业务判断；业务状态由 FormDataBuilder 算出 status/state 传进来。
 *  - 禁止在卡片页里再出现任何中文字面量（改文案只改这里 + 词典）。
 */
import { T, I18n } from '../common/I18n';
import { FormPayload, TERM_BEFORE, TERM_AFTER, NC_ONGOING, NC_UPCOMING } from './FormModel';

/** 第 8 周 / 距开学 5 天 / 即将开学 / 已放假 */
export function weekLabelOf(status: string, week: number, daysToStart: number): string {
  if (status === TERM_BEFORE) {
    return daysToStart > 0 ? T('距开学 {0} 天', daysToStart) : T('即将开学');
  }
  if (status === TERM_AFTER) {
    return T('已放假');
  }
  return week > 0 ? T('第{0}周', week) : '';
}

/** 更新于 12:30 */
export function refreshLabelOf(now: Date): string {
  return T('更新于 {0}', I18n.hm(now));
}

/** 10月29日 周四 / Oct 29 Thu */
export function dateLabelOf(now: Date): string {
  return I18n.monthDayWeek(now);
}

/** 25天后 / 今天 / 3天前 */
export function examDaysLabelOf(days: number): string {
  if (days === 0) {
    return T('今天');
  }
  return days > 0 ? T('{0}天后', days) : T('{0}天前', -days);
}

/**
 * 成绩卡的第二行：已修 68 / 计划 160 学分。
 *
 * 必须在这里拼（而不是在 FormDataBuilder 里写死中文）：卡片进程调不了 T()，
 * 以前这句是写死的中文，切到其它 10 种语言时只有这一行仍是中文。
 * 无计划学分时返回空串，卡片侧靠 `scoreTerm.length > 0` 决定画不画。
 */
export function scoreTermLabelOf(earned: number, required: number): string {
  return required > 0 ? T('已修 {0} / 计划 {1} 学分', earned, required) : '';
}

/**
 * 下一节课的副标题：
 *  - 上课中
 *  - 还有 N 分钟（今天）
 *  - 明天 08:00（今天已无课但在后面几天有课）
 *  - 今日已无课
 */
export function nextClassLabelOf(state: string, minutes: number, dayOffset: number, startText: string): string {
  if (state === NC_ONGOING) {
    return T('上课中');
  }
  if (state === NC_UPCOMING) {
    if (dayOffset <= 0) {
      return T('还有 {0} 分钟', minutes);
    }
    if (dayOffset === 1) {
      return `${T('明天')} ${startText}`;
    }
    return startText;
  }
  return T('今日已无课');
}

/** 一次性把 payload 里的 lbl* 全部填好（卡片页只读这些字段） */
export function applyLabels(p: FormPayload): void {
  p.lblClassPreview = T('课程预告');
  p.lblTodayCourses = T('今日课程');
  p.lblExamCountdown = T('考试倒计时');
  p.lblScoreTitle = T('学业成绩');
  p.lblWeeklyTitle = T('本周课表');
  p.lblNextClassTitle = T('下一节课');
  p.lblNoCourseData = T('暂无课程数据');
  p.lblOpenSchedule = T('点击进入应用课程表');
  p.lblNoClassToday = T('今日无课');
  p.lblRestToday = T('享受悠闲的一天');
  p.lblTermNotStarted = T('学期未开始');
  p.lblNoExam = T('暂无考试安排');
  p.lblPickExam = T('点击选择要倒计时的考试');
  p.lblDemoExam = T('示例考试');
  p.lblDemoHint = T('请在应用内选择真实考试');
  p.lblDemoAction = T('点击卡片进入选择');
  p.lblNoScore = T('暂无成绩数据');
  p.lblSignInHint = T('登录并刷新后可查看');
  p.lblOpenAcademic = T('点击打开学业情况');
  p.lblRank = T('排名');
  p.lblCredit = T('已修学分');
  p.lblToday = T('今天');
  p.lblTomorrow = T('明天');
  p.lblNoClassWeek = T('本周无课');
  p.lblNoMoreToday = T('今日已无课');
  p.lblOngoing = T('上课中');
  // 模板交给卡片：卡片侧按当前时间重算 N，避免「还有 45 分钟」在两次刷新之间失真
  p.lblMinutesLeft = T('还有 {0} 分钟');
  // 锁屏 1*1 圆形卡专用：数字下方的单位词。
  // 不能拿上面那句去掉 {0} 来凑 —— 中文会得到「还有  分钟」、日语「あと 分」，
  // 圆形卡上放不下整句，只能用单字单位。
  p.lblMinuteUnit = T('分钟');
  p.lblGpa = 'GPA';
  p.lblExamsLeft = T('待考 {0} 场');
}
