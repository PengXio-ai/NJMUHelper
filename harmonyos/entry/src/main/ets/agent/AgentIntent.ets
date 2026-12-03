/**
 * 南依助手 · 意图识别（AgentIntent）
 *
 * 为什么不再用「一串 if」：
 *  原来 `dispatch()` 是 8 段 `if (hasAny(text, [...]))`，顺序即优先级。这套写法有两个死结：
 *   1. **加一个能力就得重新排全序**，排错一处就是「课程成绩」被「课程」抢走；
 *   2. **无法表达强弱**。「考试」是强信号，「课程」是弱信号，而 `if` 链里两者地位相同，
 *      只能靠「谁先写」区分，改一次功能就动一次全局。
 *  改成规则表后：命中条数 × 权重 打分，取最高；同分按表内顺序。
 *
 * 三条硬约束（都是真机踩出来的）：
 *   1. **考试必须压过课表** —— 「考试安排」含「课」字，旧实现靠「考试写在前面」勉强兜住；
 *   2. **成绩必须压过课表** —— 「课程成绩」含「课程」，靠权重 8 > 7 而不是靠顺序；
 *   3. **强词直接定案**（weight ≥ 9），弱词留给时间词兜底（「今天」这种只说了时间的问句）。
 *
 * ⚠ `'hi'` 绝对不能裸 `indexOf`：`this` / `which` / `history` 全都会命中，
 *   真机日志里一句 "this is a test" 被当成招呼回过「我是南依助手」。
 *   所以 ASCII 招呼词走 `hasAsciiWord()` 边界判断，且**只有它们**做边界判断
 *   （中文没有词边界，中文关键词一律子串匹配）。
 *
 * ⚠ 课名缩写只做**候选扩展**，不做硬映射：把「高数」扩展成「高数 高等数学」再交给
 *   字符重叠打分去选，选不出来就不认（`AgentQuery.matchCourse` 的 ≥2 字下限仍然生效）。
 *   硬映射会猜错课（「生理」既可能是「生理学」也可能是「病理生理学」）。
 */

// ────────────────────────── 意图 id ──────────────────────────
// 用常量而不是裸字符串：`dispatch` 里 switch 一旦写错字，编译期不会报，运行期静默走兜底。

export const INTENT_HELP: string = 'help';
/**
 * 致谢。
 *
 * 为什么单独一条：语音场景里「谢谢」出现频率极高，而旧实现里它落兜底 ——
 * 用户刚拿到答案说声谢，得到的回复是「没太听懂你问什么。今天有 3 节课…」，
 * 观感上这就是"听不懂人话"。一条短回应比一份能力清单聪明得多。
 *
 * ⚠ 权重必须低（6）：`谢谢，今天有什么课` 里「谢谢」与 timetable(7) 同时命中，
 *   必须让数据意图赢 —— 用户说谢谢只是客套，真正要的是课表。
 */
export const INTENT_THANKS: string = 'thanks';
export const INTENT_GREETING: string = 'greeting';
export const INTENT_CALENDAR: string = 'calendar';
/**
 * 报时（今天几号 / 星期几 / 现在几点）。
 *
 * 为什么值得单列一个意图：这类问句**零数据依赖**（`new Date()` 就能答），
 * 而且在学生嘴里出现频率极高（约课、赶考、写日期都要）。以前一律落兜底回
 * 「没太听懂你问什么」—— 答不上一个看表就有答案的问题，观感极差。
 * 答的时候顺带报「第几周」，这是小艺自己给不出的信息，才是本应用的价值。
 */
export const INTENT_CLOCK: string = 'clock';
export const INTENT_NEXT_CLASS: string = 'nextClass';
export const INTENT_CHANGELOG: string = 'changelog';
export const INTENT_UNSUPPORTED: string = 'unsupported';
/** 南医大相关（学校常识 / 各系统网址 / 办事入口），答案来自 `AgentKB` */
export const INTENT_SCHOOL: string = 'school';
/** 南依助手自身相关（数据来源、隐私、登录、备份、卡片），答案来自 `AgentKB` */
export const INTENT_APP_INFO: string = 'appinfo';
export const INTENT_PLAN: string = 'plan';
export const INTENT_LEVEL_EXAM: string = 'levelExam';
export const INTENT_PROFILE: string = 'profile';
export const INTENT_EXAM: string = 'exam';
export const INTENT_EMPTY_ROOM: string = 'emptyRoom';
export const INTENT_ECARD: string = 'ecard';
export const INTENT_ACADEMIC: string = 'academic';
export const INTENT_SCORE: string = 'score';
export const INTENT_TIMETABLE: string = 'timetable';
/**
 * 「哪半天没课 / 哪天有空」—— 与课表是两件事。
 *
 * 真机日志（2026-11-28）里用户问「下周哪天有半天没课」，被判成 timetable，
 * 回了整周 13 节课的清单 —— 他要的是一个**空档结论**，不是把课表再念一遍。
 * 这类问法的判据是「半天 / 没课 / 空闲」这些**空档词**，不是「课」这个主题词。
 */
export const INTENT_FREE_HALF: string = 'freeHalf';
export const INTENT_SETTINGS: string = 'settings';
export const INTENT_NAV: string = 'nav';
export const INTENT_UNKNOWN: string = 'unknown';

/** 一次意图识别的结果 */
export interface IntentMatch {
  /** 意图 id（本文件的 INTENT_* 常量之一） */
  id: string;
  /** 得分 = 命中条数 × 权重；0 表示没命中任何规则 */
  score: number;
  /** 是否命中过强词（weight ≥ 9）——调用方据此决定「直接定案」还是「再看时间词」 */
  strong: boolean;
}

/** 一条意图规则 */
interface IntentRule {
  id: string;
  /** 关键词；**必须是单行数组字面量**（`tools/oneoff/verify_agent_query.py` 按行抽取做漂移比对） */
  keywords: string[];
  /** 权重 1..10；≥9 视为强词，命中即定案 */
  weight: number;
}

/**
 * 规则表。**表内顺序 = 同分时的优先级**。
 *
 * 排序思路：先说「我是谁 / 现在第几周 / 下节课」这类**绝对唯一**的意图，
 * 再说各类数据，最后才是设置排查与导航 —— 因为导航词（「在哪看」）几乎可以挂到任何
 * 数据意图后面，放在前面会把「成绩在哪看」抢成导航而不是成绩。
 */
const RULES: IntentRule[] = [
  { id: INTENT_HELP, keywords: ['你是谁', '能做什么', '能干什么', '你能干嘛', '会什么', '有什么功能', '帮助', '怎么用', '能帮我做什么', '会做什么'], weight: 9 },
  // 报时：`new Date()` 就能答，不该落兜底。
  // ⚠ 关键词全部带「今天 / 现在」这类限定，**绝不放裸的「几号」「星期几」**：
  //   「考试几号」「星期几有课」都会被抢走 —— 前者是 exam，后者是 timetable，
  //   而这两句的真实意图都跟「今天是几号」无关。
  { id: INTENT_CLOCK, keywords: ['今天几号', '今天几月几号', '今天星期几', '今天周几', '今天礼拜几',
    '现在几号', '现在几点', '现在时间', '几点了', '今天日期', '今天的日期', '今天几号了',
    '现在几月几号', '今天什么日子',
    '明天几号', '明天星期几', '明天周几'], weight: 9 },
  // 校历必须早于课表：「第几周」与「第几节」长得很像，但「放假 / 国庆」都是校历独有。
  // 「几周」必须单独列：用户更常说「这学期一共几周」，而不是「第几周」。
  { id: INTENT_CALENDAR, keywords: ['第几周', '几周', '周次', '周数', '校历', '开学', '放假', '假期', '中秋', '国庆', '元旦', '春节', '寒假', '暑假', '期中', '什么时候考完'], weight: 9 },
  // 下节课必须早于课表：都含「课」字，但「下节课」「现在上什么」只有一个答案
  { id: INTENT_NEXT_CLASS, keywords: ['下节课', '下一节课', '下一节', '下节是', '现在上什么', '现在在哪上', '马上有什么课', '接下来上什么', '接下来什么课', '快上课', '还有多久上课'], weight: 9 },
  { id: INTENT_CHANGELOG, keywords: ['最近更新', '更新了什么', '新版本', '版本号', '更新日志', '改了什么'], weight: 9 },
  // 空档查询：权重 10 压过课表(7)。判据是「半天 / 没课 / 空闲」这类**空档词**。
  // ⚠ 不放裸「空」：「空教室」那组已经占了，裸「空」会把自习室查询抢过来。
  { id: INTENT_FREE_HALF, keywords: ['半天没课', '半天没有课', '半天有空', '哪天没课', '哪天有空', '什么时候没课',
    '空闲时间', '没课的时候', '哪天休息', '半天有课吗', '有空的时间', '没课吗', '有空吗',
    '哪天空', '哪天课少', '哪天没安排'], weight: 10 },
  // ⚠ 这组关键词**必须与 `AgentNav` 的 `UNSUPPORTED` 表对齐**（选课/作业/网课/论坛/缴费/定位/录屏）。
//   历史 bug：这里写的是「图书馆 / 通知公告 / 校园新闻」，而那表里一条都没有，
//   于是 `unsupportedOf()` 恒返回 null，用户问什么都是同一句「这个功能应用里没有」——
//   而图书馆、通知公告、校历在应用里**明明有页面**，知识库也有它们的网址。
//   现在图书馆/通知公告归 SCHOOL（由 AgentKB 答），这里只留真正做不了的事。
{ id: INTENT_UNSUPPORTED, keywords: ['选课', '抢课', '退课', '交作业', '提交作业', '网课', '直播', '论坛', '私信', '加好友', '缴费', '交学费', '定位', '录屏'], weight: 9 },
  { id: INTENT_PLAN, keywords: ['培养方案', '培养计划', '毕业学分', '还差多少学分', '必修学分', '选修学分',
    // ⚠ 只收**带「修/差」的动作说法**。裸「还有几门」「几门」曾把「还有几门考试」
    //   抢成培养方案（plan 与 exam 同分 9，靠规则顺序它在前）—— 泛词一律不进。
    '还差几门', '还差多少门', '差几门', '没修完', '几门没修'], weight: 9 },
  { id: INTENT_LEVEL_EXAM, keywords: ['四级', '六级', '四六级', 'cet', '计算机等级', '等级考试成绩',
    // ⚠ 学生口语里「计算机二级 / 国二 / 二级」比「计算机等级」常用得多。
    //   原表只收「计算机等级」，于是「计算机二级过了没」整句落兜底 ——
    //   而 `answerLevelExam` 里明明有 `input.indexOf('计算机')` 的分支。
    '计算机二级', '计算机一级', '国二', '国一', '二级过了', '二级过没'], weight: 9 },
  { id: INTENT_PROFILE, keywords: ['哪个班', '学号', '辅导员', '我叫什么', '我的信息', '什么专业', '哪个学院', '个人信息'], weight: 9 },
  { id: INTENT_EXAM, keywords: ['考试', '期末', '补考', '重修考试', '监考', '考场', '考完', '几号考',
    '哪天考', '什么时候考', '考几门', '还剩几场'], weight: 9 },
  { id: INTENT_EMPTY_ROOM, keywords: ['空教室', '空闲教室', '自习室', '哪有空', '哪儿空', '空着', '有空教室', '自习'], weight: 9 },
  { id: INTENT_ECARD, keywords: ['余额', '一卡通', '饭卡', '卡里', '校园卡', '消费记录', '充值', '消费', '花了多少', '刷了多少', '吃了多少'], weight: 9 },
  { id: INTENT_ACADEMIC, keywords: ['绩点', '学分', '排名', '总评', '加权', '学业', '平均分', '通过率', '及格率', '挂科率'], weight: 8 },
  { id: INTENT_SCORE, keywords: ['成绩', '分数', '多少分', '挂了', '挂科', '及格', '考了多少', '最差', '最低分', '最高分',
    '出分'], weight: 8 },
  // ⚠ 「两节/三节…」这类**数量反驳句**必须单列：用户说「今天不就两节吗」时既没有
  //   「几节」也没有「课表」，整句落到兜底 —— 而他其实是在问今天的节数。
  //   只收「一~八节」这种具体数量，**不收裸「节」**：裸「节」会把「国庆节」「章节」
  //   「教师节」全拖进课表。
  { id: INTENT_TIMETABLE, keywords: ['课表', '啥课', '什么课', '哪些课', '几节', '第几节', '上课', '有课', '课程', '调课', '停课', '早八', '一节', '两节', '三节', '四节', '五节', '六节', '七节', '八节', '节节课'], weight: 7 },
  // 设置排查：用户描述的**症状**，不是功能名。「为什么收不到提醒」不能答成「提醒在哪设」。
  // ⚠ 权重 10 比校历的 9 高：用户说「周次为什么不对」时，命中的是「周次」（校历 9），
  //   但他真正要的是「怎么改」，所以这里必须压过校历。同理「同一门课显示了两遍」含「课」，
  //   但 timetable 只认「什么课/有课/课程…」，不会被抢。
  { id: INTENT_SETTINGS, keywords: ['周次不对', '周次为什', '周末没课', '周末不显示', '收不到', '课前提醒', '没有提醒', '提醒不响', '不提醒', '课程合并', '节次不对', '作息设置', '显示周次', '两遍', '重复', '两条'], weight: 10 },
  // 南医大 / 南依助手常识：答案来自 AgentKB（不需要数据，也不可能"读不到缓存"）。
  // ⚠ 权重刻意低于课表(7)，且**关键词只放具体实体、绝不放「南医大」三个字**：
  //   「南医大今天有什么课」若因「南医大」得 8 分就会压过 timetable 的 7 分，
  //   把一句查课表的话答成"校区在哪"。学校名本身不构成意图，只有「校训 / 校区 / 教务系统」
  //   这些**实体**才是。同理禁放「学校」「应用」「软件」这类泛词。
  { id: INTENT_SCHOOL, keywords: ['校训', '校风', '校史', '建校', '校区', '双一流', '一流学科', '附属医院', '附院', '省人民医院', '省人医', '统一身份认证', '统一认证', '融合门户', '信息门户', '教务系统', '教务处', '云课堂', '智教云', '自助打印', '学院设置', '院系设置', '图书馆', '图书', '借阅记录', '借书', '还书', '馆藏', '逾期', '续借', '网费', '水电费', '哪些学院', '几个学院', '哪些院系', '是211', '是985', '211吗', '985吗'], weight: 6 },
  // ⚠ 这里的口语说法必须与 AgentKB 的 keys 成对维护：用户说「要收费」时，
  //   若本行只有「收费吗」，句子根本判不到 appinfo，知识库那条再全也轮不到。
  //   落点用例（verify_agent_query.py）会兜住只改了一边的情况。
  //   （「版本」「谁做的」不在本行也没关系：知识库兜底路径 minKeyLen=3 会接住，
  //    这也正是那条兜底存在的意义 —— 不必为每个近义说法都在这里加一条。）
  { id: INTENT_APP_INFO, keywords: ['南依助手是', '数据从哪', '数据传哪', '数据传', '上传吗', '上传到哪', '会传', '隐私政策', '收费吗', '要收费', '收钱', '要钱吗', '免费吗', '有广告吗', '怎么登录', '登录不上', '掉登录', '掉线', '桌面卡片', '小组件', '服务卡片', '备份', '换手机', '主题色', '深色模式', '多语言', '备案号'], weight: 7 },
  // 导航放最后：同分时让数据意图先答（「空教室在哪查」给结果比给路径有用）
  { id: INTENT_NAV, keywords: ['在哪看', '在哪查', '在哪个页面', '怎么打开', '哪里设置', '在哪设置', '功能在哪', '怎么查看'], weight: 9 },
  // 致谢：权重刻意低于一切数据意图（见文件头 INTENT_THANKS 注释）
  { id: INTENT_THANKS, keywords: ['谢谢', '多谢', '感谢', '谢了', '辛苦了', 'thank'], weight: 6 }
];

/**
 * 语音识别错字 / 口语写法纠正（`normalize` 末尾应用）。
 *
 * 为什么必须有：
 *   小艺走的是**语音转写**，`ke biao` 出来可能是「克表」，「cheng ji」可能是「成级」。
 *   这些词在关键词表里永远对不上，用户只会看到「没太听懂」——
 *   而他明明说得很清楚，是转写错了。
 *
 * ⚠ 只做**等长、低风险**的替换：不跨词、不改变句长、目标词必须是本文件已有的关键词。
 *   宁可漏（不纠），不能错纠 —— 「克表」纠成「课表」安全，「计点」纠「绩点」安全，
 *   但「几号」不能纠成「几周」（那是两个不同的问题）。
 */
interface WordFix {
  from: string;
  to: string;
}

const FIXES: WordFix[] = [
  // 课表
  // ⚠ 全部**等长**替换。「功课表 → 课表」「排课表 → 课表」这种缩短的看似更彻底，
  //   但它们本来就含「课表」子串、`indexOf('课表')` 直接命中，根本不需要纠；
  //   而一旦允许不等长，句长会变，"只说了时间词"这类按长度兜底的分支就会误判。
  { from: '克表', to: '课表' }, { from: '客表', to: '课表' }, { from: '课标', to: '课表' },
  // 成绩
  { from: '成级', to: '成绩' }, { from: '成积', to: '成绩' }, { from: '成纪', to: '成绩' },
  { from: '成继', to: '成绩' },
  // 绩点
  { from: '积点', to: '绩点' }, { from: '计点', to: '绩点' }, { from: '基点', to: '绩点' },
  // 考试 / 考场
  { from: '考式', to: '考试' }, { from: '考世', to: '考试' }, { from: '考室', to: '考试' },
  // 四六级
  { from: '46级', to: '四六级' }, { from: '四六集', to: '四六级' }, { from: '四六纪', to: '四六级' },
  // 空教室
  { from: '空课室', to: '空教室' }, { from: '空教堂', to: '空教室' },
  // 一卡通
  { from: '易卡通', to: '一卡通' }, { from: '一通卡', to: '一卡通' }, { from: '一卡同', to: '一卡通' },
  // 其他高频
  { from: '辅导园', to: '辅导员' }, { from: '校厉', to: '校历' }, { from: '效历', to: '校历' },
  { from: '孝历', to: '校历' }, { from: '作习', to: '作息' }, { from: '坐息', to: '作息' },
  { from: '培样方案', to: '培养方案' }, { from: '培洋方案', to: '培养方案' },
  // 日期：语音转写把「今天」听成「几天」是高频错，真机日志实证（「几天几号」答成能力清单）。
  // ⚠ 必须等长（天→天），否则会改句长。
  { from: '几天几号', to: '今天几号' }, { from: '几天是几号', to: '今天是几号' },
  // ── 2.10.60 微训练：同一类「同音不同字」补全 ──
  // 上面那批是第一轮收的（来自用户实际投诉），这批是把 `克/客/课`、`绩/积/记` 这类
  // **同音族**一次补齐 —— 语音转写错字是长尾，只补用户投诉过的那几个，
  // 换个说法照样听不懂。全部等长、且目标词必须是规则表里已有的词，宁漏不错。
  { from: '棵表', to: '课表' }, { from: '科表', to: '课表' },
  { from: '今夭', to: '今天' }, { from: '明夭', to: '明天' }, { from: '后夭', to: '后天' },
  { from: '周未', to: '周末' }, { from: '板天', to: '半天' },
  { from: '绩典', to: '绩点' }, { from: '记点', to: '绩点' }, { from: '基典', to: '绩点' },
  { from: '成际', to: '成绩' }, { from: '学份', to: '学分' }, { from: '余客', to: '余额' },
  { from: '考使', to: '考试' }, { from: '衣卡通', to: '一卡通' }
];

/**
 * ASCII 招呼词 —— **唯一走边界判断**的一组。
 * 单独列出而不是塞进 RULES：`indexOf('hi')` 在 `this`/`which`/`history` 里都成立。
 */
const ASCII_GREETINGS: string[] = ['hi', 'hello', 'hey', 'hallo'];

/**
 * 中文招呼词 —— **只做整句判定**，绝不参与 `scoreRules` 的包含匹配。
 *
 * ⚠⚠ 历史 bug：这些词曾经作为 `INTENT_GREETING` 规则的关键词走子串匹配，
 *   于是「备份还在吗」「成绩还在吗」「换手机数据还在吗」全被判成打招呼。
 *   「还在吗」是中文最高频的确认句式，一命中就回自我介绍，等于这一整类追问全废。
 *   现在它们只在这里出现，由 `isGreetingSentence()` 做整句比对。
 */
const GREETING_WORDS: string[] = ['你好', '您好', '在吗', '哈喽', '嗨', '早上好', '中午好', '下午好', '晚上好'];

// ────────────────────────── 归一化 ──────────────────────────

const FW_START: number = 0xFF01;
const FW_END: number = 0xFF5E;
const FW_OFFSET: number = 0xFEE0;
const IDEO_SPACE: number = 0x3000;

/**
 * 归一化时要丢掉的标点/空白。
 * ⚠ 全角标点会在归一化成半角**之后**才比对，所以这里只需列半角形态 + 中文标点残留。
 */
const DROP: string[] = [
  ',', '.', '?', '!', ';', ':', '"', '\'', '(', ')', '/', '\\', '~', '-', '_', ' ', '\t', '\n', '\r',
  '。', '，', '？', '！', '、', '；', '：', '“', '”', '‘', '’', '（', '）', '【', '】', '《', '》',
  '…', '—', '·', '～', '　'
];

/**
 * 纠正语音转写的错字。
 *
 * 只在 `normalize` 末尾跑一次：改的是「归一化后的句子」，下游全部受益
 * （意图打分、课名匹配、知识库查找都会看到纠正后的词）。
 *
 * ⚠ 纯 `indexOf` 替换，不做正则：ArkTS 里 `String.replace` 只换第一处，
 *   而这些错字在同一句里重复出现没有意义，一次就够。
 */
export function fixWords(text: string): string {
  if (text.length === 0) {
    return text;
  }
  let out: string = text;
  for (let i: number = 0; i < FIXES.length; i++) {
    const f: WordFix = FIXES[i];
    if (out.indexOf(f.from) >= 0) {
      out = out.split(f.from).join(f.to);
    }
  }
  return out;
}

/**
 * 句子归一：全角→半角、去标点与空白、ASCII 转小写。
 *
 * 为什么值得单独做：真机日志里「今天，有什么课？」整句没命中任何规则 ——
 * 因为它连 `课表`/`什么课` 都含得上，却被句末问号和逗号挡在 `indexOf` 之外的是
 * 「今天」兜底那一段的 `length <= 12` 判断（标点也算长度）。归一后长度与命中率都稳。
 */
export function normalize(input: string): string {
  if (input === undefined || input === null) {
    return '';
  }
  let out: string = '';
  for (let i: number = 0; i < input.length; i++) {
    let code: number = input.charCodeAt(i);
    if (code === IDEO_SPACE) {
      continue;
    }
    if (code >= FW_START && code <= FW_END) {
      code = code - FW_OFFSET;
    }
    if (code >= 65 && code <= 90) {
      out += String.fromCharCode(code + 32); // A-Z → a-z
      continue;
    }
    const ch: string = String.fromCharCode(code);
    if (DROP.indexOf(ch) >= 0) {
      continue;
    }
    out += ch;
  }
  // 语音转写错字在归一之后纠正：此时已无标点干扰，「克表」不会被「克，表」漏掉
  return fixWords(out);
}

// ────────────────────────── 边界判断 ──────────────────────────

function isAsciiAlnum(code: number): boolean {
  return (code >= 48 && code <= 57) || (code >= 97 && code <= 122);
}

/**
 * 英文单词的「整词」判断：前后都不是 ASCII 字母数字。
 * 只用于 `ASCII_GREETINGS`，中文关键词一律子串匹配（中文没有词边界可言）。
 */
export function hasAsciiWord(text: string, word: string): boolean {
  if (word.length === 0) {
    return false;
  }
  let from: number = 0;
  while (from <= text.length - word.length) {
    const idx: number = text.indexOf(word, from);
    if (idx < 0) {
      return false;
    }
    const before: number = idx === 0 ? 32 : text.charCodeAt(idx - 1);
    const afterPos: number = idx + word.length;
    const after: number = afterPos >= text.length ? 32 : text.charCodeAt(afterPos);
    if (!isAsciiAlnum(before) && !isAsciiAlnum(after)) {
      return true;
    }
    from = idx + 1;
  }
  return false;
}

// ────────────────────────── 意图判定 ──────────────────────────

function unknown(): IntentMatch {
  const r: IntentMatch = { id: INTENT_UNKNOWN, score: 0, strong: false };
  return r;
}

/**
 * 报时意图的**抑制词**：句子里出现这些实体，说明「几号 / 星期几」是在修饰某件事，
 * 不是在问今天日期。
 *
 * 为什么需要单独一道闸：`INTENT_CLOCK` 的词是「今天几号 / 明天星期几」这种**整句形态**，
 * 但用户会说「今天几号考」「今天几号上课」——「今天几号」被命中，
 * 于是一句查安排的话被答成「今天是 11 月 27 日」。这是**错答案**，不是体验问题。
 *
 * ⚠ 这张表**只留真的会被触发的词**。抑制层只在 `clock` 得分最高时才跑，
 *   所以「含该词时必然有更强的意图压过 clock」的词放进来是死代码。
 *   闸门 `check_clock` 会逐词验证「不抑制时这句真的会被判成 clock」，
 *   对不上就报「死词」—— 自检已据此删掉「考试 / 放假 / 假期 / 开学」四个：
 *     · 含「考试」⇒ exam 至少 18 分，恒定压过 clock 9 分
 *     · 含「放假」⇒ 校历除「放假」外还命中「几周」之类，18 分压过 9 分
 *   留着它们看着更"周全"，实际一行都不会执行，反而让人误以为已覆盖。
 */
const CLOCK_BLOCKERS: string[] = [
  // 「考」：单字，覆盖 考完/考场/补考/几号考。含「考试」时 exam 已经赢，用不到抑制；
  //   但「今天几号考」里 exam 只靠「几号考」得 9 分，与 clock 同分 ⇒ 必须靠这里拦。
  '考',
  // 「课」：「今天几号上课」里 timetable 只得 7 分（"上课"），压不过 clock 的 9 分
  '课',
  // 无对应意图的实体：抑制后落兜底（「我这儿没确切说法」），也比答一个日期强
  '回家', '报名'
];

/** 句子里是否有「让报时意图失效」的实体 */
function clockBlocked(text: string): boolean {
  for (let i: number = 0; i < CLOCK_BLOCKERS.length; i++) {
    if (text.indexOf(CLOCK_BLOCKERS[i]) >= 0) {
      return true;
    }
  }
  return false;
}

/**
 * 打分循环（`skipClock` = true 时跳过报时规则）。
 *
 * ⚠ 抽出成函数是为了能**重算一遍**而不是把结果粗暴改成 unknown：
 *   「今天几号考试」里「今天几号」命中报时、「考试」命中 exam。
 *   若只把报时降成 unknown，那 exam 的那 9 分也一起丢了，句子会掉进兜底 ——
 *   正确做法是「假装没有报时这条规则，重新打分」，让 exam 正常胜出。
 */
function scoreRules(text: string, skipClock: boolean): IntentMatch {
  let bestId: string = INTENT_UNKNOWN;
  let bestScore: number = 0;
  let bestStrong: boolean = false;
  // 强词单独走一条通道：**一个强信号不能被一串弱词淹掉**。
  // 踩过：「下一节什么课」里 nextClass 只命中「下一节」(9)，而 timetable 命中
  // 「什么课」+「一节」(7+7=14) —— 按总分算课表赢，答成了整张课表，
  // 而用户问的就是"下一节"。强词（weight≥9）本来就是"命中即定案"的语义，
  // 现在才真正落实：有强词就只在强词之间比。
  let strongId: string = INTENT_UNKNOWN;
  let strongScore: number = -1;
  for (let i: number = 0; i < RULES.length; i++) {
    const rule: IntentRule = RULES[i];
    if (skipClock && rule.id === INTENT_CLOCK) {
      continue;
    }
    let hits: number = 0;
    for (let j: number = 0; j < rule.keywords.length; j++) {
      if (text.indexOf(rule.keywords[j]) >= 0) {
        hits++;
      }
    }
    if (hits === 0) {
      continue;
    }
    const score: number = hits * rule.weight;
    if (rule.weight >= 9 && score > strongScore) {
      strongScore = score;
      strongId = rule.id;
    }
    // 严格大于才替换 ⇒ 同分保留表内靠前的那条
    if (score > bestScore) {
      bestScore = score;
      bestId = rule.id;
      bestStrong = rule.weight >= 9;
    }
  }
  if (strongId !== INTENT_UNKNOWN) {
    const sr: IntentMatch = { id: strongId, score: strongScore, strong: true };
    return sr;
  }
  const r: IntentMatch = { id: bestId, score: bestScore, strong: bestStrong };
  return r;
}

/**
 * 「打招呼」的判定：**整句就是招呼词**，而不是「句子里含招呼词」。
 *
 * ⚠⚠ 这里曾经是纯包含匹配，把一整类追问吃掉了：
 *   「备份还在吗」「我的课表还在吗」「成绩还在吗」「换手机数据还在吗」
 *   全部因为含「在吗」被判成 greeting，回一句自我介绍 —— 用户问的是数据还在不在。
 *   「还在吗」是中文里最常见的确认句式之一，学生问缓存/成绩/备份时极度常见。
 *
 * 判据改成两条**同时成立**：
 *   ① 整句归一后长度不超过招呼词 + 3 个字（给「你好呀」「在吗在」这类口语留余量）
 *   ② 整句以招呼词开头，且去掉招呼词后剩下的都是语气词/标点
 * 这样「在吗」命中，「备份还在吗」不命中（去掉后剩「备份还」，不是语气词）。
 */
const GREETING_TAILS: string[] = ['呀', '啊', '哦', '呢', '哈', '了', '嘛', '诶', '欸', '鸭'];

function isGreetingSentence(text: string): boolean {
  for (let i: number = 0; i < GREETING_WORDS.length; i++) {
    const w: string = GREETING_WORDS[i];
    if (text === w) {
      return true;
    }
    // 以招呼词开头，且剩余部分全是语气词
    if (text.indexOf(w) === 0) {
      let rest: string = text.substring(w.length);
      let onlyTails: boolean = rest.length <= 2;
      for (let j: number = 0; j < GREETING_TAILS.length; j++) {
        rest = rest.split(GREETING_TAILS[j]).join('');
      }
      if (onlyTails && rest.length === 0) {
        return true;
      }
    }
  }
  return false;
}

/**
 * 判定意图。
 *
 * @param text **已归一化**的句子（`normalize` 的输出）
 */
export function detect(text: string): IntentMatch {
  if (text.length === 0) {
    return unknown();
  }
  // 招呼先判：一句话通常不会既是招呼又是别的（「你好，查成绩」会被这里抢走，
  // 但那句话的真实意图更接近招呼 + 后续追问，回一句自我介绍并提示能问什么可以接受）
  for (let i: number = 0; i < ASCII_GREETINGS.length; i++) {
    if (hasAsciiWord(text, ASCII_GREETINGS[i])) {
      const greet: IntentMatch = { id: INTENT_GREETING, score: 99, strong: true };
      return greet;
    }
  }
  // ⚠ 中文招呼必须**整句**判定，不能用包含（见 isGreetingSentence 注释）
  if (isGreetingSentence(text)) {
    const greet: IntentMatch = { id: INTENT_GREETING, score: 99, strong: true };
    return greet;
  }

  const hit: IntentMatch = scoreRules(text, false);
  // 报时抑制：命中了报时词，但句子里还挂着考试/课程这类实体 ⇒ 这不是在问日期。
  // 排除报时规则**重算一遍**，让 exam / timetable 正常胜出。
  if (hit.id === INTENT_CLOCK && clockBlocked(text)) {
    return scoreRules(text, true);
  }
  return hit;
}

// ────────────────────────── 课名缩写扩展 ──────────────────────────

/** 缩写 → 全称（**只用于扩展候选，不用于硬映射**） */
interface CourseAbbr {
  short: string;
  full: string;
}

/**
 * 常见课名缩写（南医大课表里高频出现的那批）。
 *
 * ⚠ 这张表只影响「能不能猜到是哪门课」，猜不到就走「列全部成绩」，
 *   绝不会因为表里没有就答「查不到」。
 */
const ABBRS: CourseAbbr[] = [
  { short: '高数', full: '高等数学' },
  { short: '大物', full: '大学物理' },
  { short: '线代', full: '线性代数' },
  { short: '概统', full: '概率论与数理统计' },
  { short: '马原', full: '马克思主义基本原理' },
  { short: '毛概', full: '毛泽东思想和中国特色社会主义理论体系概论' },
  { short: '习概', full: '习近平新时代中国特色社会主义思想概论' },
  { short: '思修', full: '思想道德与法治' },
  { short: '系解', full: '系统解剖学' },
  { short: '组胚', full: '组织学与胚胎学' },
  { short: '生理', full: '生理学' },
  { short: '生化', full: '生物化学' },
  { short: '病生', full: '病理生理学' },
  { short: '病理', full: '病理学' },
  { short: '药理', full: '药理学' },
  { short: '诊断', full: '诊断学' },
  { short: '内科', full: '内科学' },
  { short: '外科', full: '外科学' },
  { short: '儿科', full: '儿科学' },
  { short: '妇产', full: '妇产科学' },
  { short: '影像', full: '医学影像学' },
  { short: '预防', full: '预防医学' },
  { short: '统计', full: '医学统计学' },
  { short: '英语', full: '大学英语' }
];

/**
 * 把缩写拼到句子后面，交给 `matchCourse` 的字符重叠去选。
 *
 * 例：「高数多少分」→「高数多少分 高等数学」，重叠字从 2 个（高、数）涨到 5 个，
 * 在「高等数学」「数学分析」并存时能稳定选中前者。
 * **不改原句、不替换、不做一对一映射** —— 只加候选。
 */
export function expandAbbr(text: string): string {
  if (text.length === 0) {
    return text;
  }
  let extra: string = '';
  for (let i: number = 0; i < ABBRS.length; i++) {
    const a: CourseAbbr = ABBRS[i];
    // 全称已经在句子里就不用再补（用户自己说了「高等数学」）
    if (text.indexOf(a.short) >= 0 && text.indexOf(a.full) < 0) {
      extra += ` ${a.full}`;
    }
  }
  return extra.length > 0 ? text + extra : text;
}

/**
 * 句子里是否只有时间词、没有实质内容。
 * 供 `dispatch` 判「弱意图 + 纯时间词 ⇒ 按课表理解」这一条兜底（原来靠 `length <= 12`，
 * 归一后长度不可靠了，改成看规则得分）。
 */
export function isWeak(m: IntentMatch): boolean {
  return m.score > 0 && !m.strong;
}