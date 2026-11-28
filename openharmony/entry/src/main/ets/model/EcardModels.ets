/**
 * 一卡通（校园卡查询系统 `yktcx.njmu.edu.cn`）只读数据模型。
 *
 * ── 两条硬约定 ──
 *   ① **金额一律「分」（整数）**：老系统接口给的是「元」（字符串，2 位小数，如 `-0.40`），
 *      解析后必须 ×100 取整存 `xxxFen: number`，UI 显示再除 100。
 *      跨模块尤其注意：`ydpt` 慧新e校那条链路的 `tranamt` 本来就是分（`55311` = 553.11 元），
 *      两套单位混用必然算错，所以字段名统一带 `Fen` 后缀把语义钉死。
 *   ② 解析不到就给 `ECARD_FEN_NA` 哨兵（定义在 `api/EcardApi.ets`），**不要给 0**
 *      ——「余额 0 元」和「没解析出来」在 UI 上是两件事（前者是真没钱，后者该显示「—」）。
 *      不用 -1 是因为 `amountFen` 的负数是合法值（支出），-1 分 = -0.01 元会和「未知」撞车。
 *
 * 与 `model/LibModels.ets` 保持一致：全 `export interface`，不用 class、不写 fromJson。
 */

/** 电子账户列表里的一行（`/accountTranInfo.action` 表格） */
export interface EcardAccount {
  /** 账户类型编号，实测 `000` */
  code: string;
  /** 账户类型名，实测「电子账户」 */
  name: string;
  /** 剩余金额（分）；ECARD_FEN_NA（见 EcardApi）= 未解析到 */
  balanceFen: number;
}

/** 余额快照 */
export interface EcardBalance {
  /** 当前选中的卡号（`<select name="account">` 的选中值，正式卡 / NFC 卡各一个） */
  cardNo: string;
  /** 表格全部行（本账号只有 `000 电子账户`，电费/网费子账户未开通） */
  accounts: EcardAccount[];
  /** 主余额（分），取「电子账户」那一行；卡片大数字与首页都用它；ECARD_FEN_NA = 未知 */
  mainFen: number;
  /** 抓取时间戳（ms） */
  fetchedAt: number;
}

/**
 * 一条流水。
 *
 * 历史流水与当日流水是**同一张表结构**（9 列），所以共用一个类型，`today` 区分来源。
 */
export interface EcardTxn {
  /**
   * 去重键：`${time}|${kind}|${amountFen}|${balanceFen}`。
   * 不能用「次数」列做键 —— 它是累计交易批次数（实测 748/749/750/753 缺号），不是行号。
   */
  key: string;
  /** 交易发生时间原文 `yyyy/MM/dd HH:mm:ss` */
  time: string;
  /** 前 10 位 `yyyy/MM/dd`（分组与展示用） */
  day: string;
  stuNo: string;
  name: string;
  /** 交易类型，如「持卡人消费」「存款」「补助」 */
  kind: string;
  /** 子系统名称，如「江宁集中供热水控」。**只到子系统，不到档口**（档口级商户名只有 ydpt 有） */
  subsystem: string;
  /** 交易额（分）；负数 = 支出 */
  amountFen: number;
  /** 交易后余额（分）；ECARD_FEN_NA = 未解析到 */
  balanceFen: number;
  /** 「次数」列：累计批次计数，**不是行号**，不能当序号或主键；-1 = 未知 */
  seq: number;
  /** 状态原文，实测「正常」 */
  status: string;
  /** 是否来自当日流水接口 */
  today: boolean;
}

/** 结果表末行的汇总 */
export interface EcardSummary {
  /** 本次查询共涉及 N 次交易；-1 = 未解析到 */
  count: number;
  /** 总计交易额（分）；ECARD_FEN_NA = 未解析到 */
  totalFen: number;
  /** 「共1页　当前第1页」原文，便于排错 */
  pageText: string;
  pageNo: number;
  totalPage: number;
}

/** 一次历史流水查询的产物 */
export interface EcardHistPage {
  items: EcardTxn[];
  summary: EcardSummary;
  /** 查询窗口起止 `yyyymmdd`（服务端硬限跨度 ≤30 天） */
  start: string;
  end: string;
}

/** 持久化整包（首页卡片与二级页共用同一份缓存） */
export interface EcardBundle {
  /** 结构版本；读缓存时不等于当前值就整份丢弃（避免旧字段缺省炸 UI） */
  schema: number;
  /** 抓取时间戳（ms） */
  at: number;
  balance: EcardBalance | null;
  today: EcardTxn[];
  hist: EcardTxn[];
  /** 已拉取的历史窗口 `yyyymmdd`，决定「加载更早」的起点 */
  histStart: string;
  histEnd: string;
  /**
   * 历史流水单独失败时的原因（空串 = 成功）。
   *
   * 余额 / 当日 / 历史是三条独立链路，历史那条要跳 4 次、最容易挂；
   * 以前它一失败整个 loadAll 就抛错，页面显示「网络不可用」——
   * 而余额其实已经拿到了。现在分开记账，页面照样出余额，只在历史页签里提示。
   */
  histError: string;
}
