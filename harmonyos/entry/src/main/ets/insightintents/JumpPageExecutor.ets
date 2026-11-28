/**
 * 小艺意图执行器 —— 「跳转 App 功能页」(`JumpFunctionPage`, ToolsDomain)
 *
 * 用途：用户在小艺搜索里搜「南依助手 课表 / 成绩 / 空教室」，点击后直达应用内对应页面。
 * 平台侧对应「端插件」，工具名与版本必须与 insight_intent.json 完全一致，否则云侧拦截。
 *
 * ⚠ 刻意**不**调 `windowStage.loadContent()`：
 *   本应用启动链路是 Splash（隐私闸门 + 会话预热 + 引导页）→ pages/Index。
 *   直接 loadContent('pages/Index') 会整段跳过隐私弹窗与引导页，
 *   等于绕过隐私合规（上架材料里明确写了「未同意前不采集」）。
 *   这里只把跳转意图写进 AppState，交给已有的启动链路消费：
 *     · 冷启动：Splash → Index → MainView.aboutToAppear 读 AppState.openPageRequest
 *     · 热启动：MainView 已挂载，requestOpenPage 会实时通知订阅者
 *   两条路径都已在桌面卡片跳转上跑通，复用即可。
 *
 * ⚠ 参数一律当不可信输入：pageId 只认白名单，认不到就回首页，绝不拼路径。
 */
import { insightIntent, InsightIntentExecutor } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { AppState } from '../common/AppState';

/** 意图名称。必须与 insight_intent.json 的 intentName 逐字一致 */
const INTENT_JUMP_FUNCTION_PAGE: string = 'JumpFunctionPage';

/**
 * pageId → 应用内跳转请求码。
 * 右侧取值必须是 MainView.handleOpen 认识的值，两处要一起改。
 */
const PAGE_MAP: Record<string, string> = {
  '1': 'today',        // 今日课表（二级页 TodaySchedulePage）
  '2': 'schedule',     // 整周课表（Tab 1）
  '3': 'score',        // 成绩查询
  '4': 'academic',     // 学业情况
  '5': 'exam',         // 考试安排
  '6': 'empty-room',   // 空闲教室
  '7': 'calendar',     // 校历
  '8': 'library',      // 图书馆
  '9': 'ecard',        // 一卡通
  '10': 'news'         // 校园新闻（Tab 3）
};

export default class JumpPageExecutor extends InsightIntentExecutor {
  /**
   * 前台意图：此时 UIAbility 已被系统拉起，windowStage 可用。
   * 本实现不接管窗口加载，只登记跳转请求（理由见文件头）。
   */
  async onExecuteInUIAbilityForegroundMode(intentName: string, params: Record<string, Object>,
    windowStage: window.WindowStage): Promise<insightIntent.ExecuteResult> {
    if (intentName !== INTENT_JUMP_FUNCTION_PAGE) {
      const unknown: Record<string, Object> = { 'message': 'unknown intent' };
      const ret: insightIntent.ExecuteResult = { code: -1, result: unknown };
      return Promise.resolve(ret);
    }

    const raw: Object | undefined = params.pageId;
    if (typeof raw !== 'string') {
      const bad: Record<string, Object> = { 'message': 'pageId type error' };
      const ret: insightIntent.ExecuteResult = { code: -1, result: bad };
      return Promise.resolve(ret);
    }

    const pageId: string = raw as string;
    // 白名单命中才跳；未命中给 'home'（等价于只打开应用首页），不报错
    const req: string = PAGE_MAP[pageId] !== undefined ? PAGE_MAP[pageId] : 'home';
    AppState.requestOpenPage(req);

    const payload: Record<string, Object> = { 'pageId': pageId, 'target': req };
    const ret: insightIntent.ExecuteResult = { code: 0, result: payload };
    return Promise.resolve(ret);
  }
}