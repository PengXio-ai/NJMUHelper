/**
 * 图书馆数据模型 v2（meta.njmu.edu.cn 自建 OPAC「元宇宙」平台 4.2.23.1）
 *
 * 与 v1 的区别：字段名**全部来自实测抓包 + OPAC 前端源码还原**，不再有「猜字段名」的别名表。
 *  · 在借：loanId（续借主键，不是 barCode）/ dueDate / renewTimes / loanStatus / loanType / bibAttrs
 *  · canRenewTimes 接口不返回，由 loan_max_renew_times 按 barCode join 后算出
 *  · 历史：**没有 dueDate、没有 loanId**，独立成 LibHistItem，不硬塞进 LibLoanV2
 *  · 时间统一保留服务端原文 "yyyy-MM-dd HH:mm"，另存一份 yyyy-MM-dd 供展示与天数计算
 */

/** 书目元数据（bibAttrs） */
export interface LibBibAttrs {
  isbn: string;
  publisher: string;
  /** 出版年（接口里是字符串） */
  pubYear: string;
  /** **保留原文** "CNY59.80"：带币种，展示层再格式化，不在这里 parseFloat */
  price: string;
}

/** 读者信息（GET /users/info） */
export interface LibReader {
  uid: string;
  /** 读者证号（= 学号） */
  userId: string;
  /** 身份证号（服务端已脱敏） */
  idCard: string;
  /** 证件编号 */
  idCode: string;
  /** 生效日 yyyy-MM-dd */
  idActivationDate: string;
  /** 有效期 yyyy-MM-dd */
  idExpireDate: string;
  /** 0 = 有效（接口原值） */
  idStatus: number;
  /** 「有效」「冻结」等文案 */
  idStatusDesc: string;
  /** 姓名（服务端已脱敏，如「肖*」） */
  displayName: string;
}

/** 在借图书（/users/loans 与 /users/overdue_soon_page 同构） */
export interface LibLoanV2 {
  /** ★ 续借主键；0 = 接口没给，禁止续借 */
  loanId: number;
  barCode: string;
  title: string;
  /** 封面/附件地址（可能是相对路径） */
  attachment: string;
  /** 索书号，如 TP312/10574 */
  callNo: string;
  /** 馆藏地，如「总馆-专业库（315A）」 */
  location: string;
  /** 借阅类型码：'loan.rele.arri' 这类网页上也不显示续借按钮 */
  loanType: string;
  /** 借阅类型中文，如「普通借阅」 */
  loanTypeDesc: string;
  /** '' 正常 | 'soon' 即将到期 | 'overdue' 已超期（服务端给的，不自己按天数重算） */
  loanStatus: string;
  /** 应还时间原文 "2026-11-20 23:59" */
  dueDate: string;
  /** dueDate 前 10 位 "2026-11-20"（展示与天数计算都用它） */
  dueDay: string;
  /** 已续借次数 */
  renewTimes: number;
  /** 最大可续次数；-1 = 未知（loan_max_renew_times 里没有这个 barCode） */
  maxRenewTimes: number;
  /** 剩余可续次数 = max - renew；-1 = 未知 */
  canRenewTimes: number;
  description: string;
  bib: LibBibAttrs;
}

/** 借阅历史（/users/loan_hists） */
export interface LibHistItem {
  barCode: string;
  bibId: string;
  title: string;
  author: string;
  callNo: string;
  location: string;
  attachment: string;
  /** 借出时间 yyyy-MM-dd HH:mm */
  loanDate: string;
  /** 归还时间 yyyy-MM-dd HH:mm */
  returnDate: string;
  /** returnDate 前 10 位 */
  returnDay: string;
  bib: LibBibAttrs;
}

/** 罚款 / 违章（/users/fines） */
export interface LibFine {
  id: string;
  title: string;
  /** 金额（元）；-1 = 未解析到 */
  amount: number;
  detail: string;
}

/** 统计（/users/stats，**裸对象，无 code 信封**） */
export interface LibStats {
  /** 在借册数 */
  loanCount: number;
  /** 逾期册数（字段名就是 expireCount） */
  expireCount: number;
  /** 罚款合计（整数，单位元） */
  fineSum: number;
  booklistCount: number;
  requestCount: number;
  /** 未处理请求数 */
  unprocessedCount: number;
}

/** 借阅规则（/users/circrules，接口返回数组，取第一条） */
export interface LibCircRule {
  /** 可借上限（册） */
  limitLendCount: number;
  /** 借期（天） */
  lendDay: number;
  /** 1 = 允许续借 */
  canRenew: number;
  canPreg: number;
  canRele: number;
  /** 「规则3」这类描述 */
  circRuleCodeDesc: string;
  /** 适用馆藏地列表 */
  locations: string[];
}

/** 借阅额度（/users/loan_info 的 "3 / 20" 解析结果） */
export interface LibQuota {
  used: number;
  limit: number;
  /** 原文；解析失败时页面直接显示它 */
  text: string;
}

/** 一次完整拉取的产物（缓存 + 界面共用） */
export interface LibBundleV2 {
  /** 缓存结构版本；读缓存时必须 === 2，否则整份丢弃（v1 老缓存字段全缺，会算出 NaN） */
  schema: number;
  reader: LibReader | null;
  loans: LibLoanV2[];
  /** 在借总数（分页信封的 total，可能 > loans.length） */
  loansTotal: number;
  hist: LibHistItem[];
  histTotal: number;
  fines: LibFine[];
  stats: LibStats | null;
  circ: LibCircRule | null;
  quota: LibQuota;
  /** 拉取完成时间（毫秒） */
  at: number;
}
