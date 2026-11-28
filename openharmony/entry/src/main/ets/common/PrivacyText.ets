/**
 * 隐私协议/开发者声明文本。
 * 协议正文单一事实源：resources/rawfile/privacy.html（首次引导弹窗与「我的 → 隐私协议」页共用 Web 加载，
 * 参考本地项目 xndcourse 的 privacy.html 写法）。修改协议内容只需改该 HTML。
 *
 * 本文件仅保留「开发者声明」（DEVELOPER_DECLARATION，首次引导同意后的独立弹窗）。
 */

/** 首次同意后的开发者声明（独立弹窗展示，参考 DailyNic_HMOS 免责声明）。
 *  采用分段结构（title + 正文），便于弹窗内加粗重点文字。 */
export interface DeclarationSection {
  title: string;
  content: string;
}

/**
 * 账号风控提醒的三条要点。
 *
 * ⚠ **必须单一事实源**：引导页第 3 步（PrivacyGatePage）与登录页的风控弹窗（LoginView.riskTipSheet）
 * 展示的是同一份内容。历史上这两处各自硬写了一遍，改了一处忘另一处，就出现
 * 「引导页已经拆成三条、登录页还是 200 多字居中长文」的分叉。
 * 现在两边都从这里取，要改只改这里。
 *
 * 顺序即因果：别频繁登录 → 已被风控怎么办 → 还是登不上说明什么。
 */
export const RISK_POINTS: string[] = [
  '请勿频繁登录与退出教务系统，以免导致账号风控无法使用。建议将应用锁定在后台，以免被系统清除。',
  '若账号风控导致应用无法使用，请清除应用数据，等待 24 小时及以上，风控将自动解除。',
  '若此时仍无法登录，则可能是学校服务器更新，应用不一定还能继续使用。请关注更新动态（没有更新即说明应用已不可用）。'
];

/** 开发者声明正文（title 加粗展示，content 普通文本） */
export const DEVELOPER_DECLARATION: DeclarationSection[] = [
  {
    title: '独立开发声明',
    content: '本应用由南京医科大学学生独立开发，非学校官方应用。'
  },
  {
    title: '素材版权',
    content: '应用内涉及到的南京医科大学相关网站资源、视觉素材、标识等内容，其著作权、所有权均归属南京医科大学。' +
      '本应用未在任何界面中以任何方式宣称、暗示自身为"官方应用"或与校方存在合作关系。'
  },
  {
    title: '开源说明',
    content: '本应用为非商业性开源学习项目，移植自 FengHDSL/XJAU-Helper，欢迎参与改进与反馈。'
  }
];
