/**
 * 南依助手 · 功能导航与排查（AgentNav）
 *
 * 解决两类问题：
 *   「XX 在哪看」  —— 应用有 5 个底栏 Tab + 33 个二级页，用户记不住路径，
 *                     而小艺对话框里**没法点、只能听**，所以必须给「第几层 → 哪一项」的文字路径。
 *   「为什么不对」 —— 「周次显示错了」「周末的课不见了」「收不到课前提醒」这类问题，
 *                     答案在设置里的某个开关上，不在数据里。必须能指到具体那一项。
 *
 * ⚠ 三条不许越界：
 *  1. **页面名必须与 `MainView.pageMap()` 实际注册的名字一致**，写错等于给一条走不通的路。
 *     这里只写「底栏 Tab 序号 / Tab 名 + 页面内可见的中文标题」，不写路由常量字符串
 *     —— 路由名是内部实现，改一次就失效，而 Tab 名是用户眼睛看到的。
 *  2. **没有免打扰开关**（全工程 grep 无此功能）⇒ 不许答「去关闭免打扰」。
 *  3. 说明书里的版本号常年落后（`02_功能与服务说明书.md` 仍是 2.10.16）
 *     ⇒ 版本一律取 `Changelog` 首条，绝不引用说明书里的号。
 */
import { DataStore } from '../common/DataStore';
import { NotifySettings } from '../common/NotifySettings';
import { ScheduleConfig } from '../common/ScheduleConfig';

/** 一条功能位置 */
export interface FeatureSpot {
  /** 用户可能怎么问（用于匹配，全小写、去标点） */
  keys: string[];
  /** 一句话回答：在哪 → 点什么 */
  where: string;
}

/**
 * 功能位置表。
 *
 * ⚠ 每一条 `where` 都对照过真实 UI（2026-11-27 版）：
 *   首页主体是「下一节课 → 快捷入口（今日课表/考试查询/成绩查询/教室查询/教务系统/云课堂）
 *   → 一卡通与图书馆并排方卡 → 近期考试 → 日历」，
 *   「我的」页是「通知与提醒 / 外观设置 / 语言与地区 / 桌面卡片 / 离线与缓存 / 深色模式…
 *   → 一卡通 / 图书馆 / 教务系统 / 云课堂 / 服务大厅 → 页面保护 → 关于应用」。
 *   课程表的两项设置在「课程表」页右上角的「课程表设置」面板里。
 *   **不能凭记忆写路径** —— 写错等于把用户送到一个不存在的地方。
 */
const SPOTS: FeatureSpot[] = [
  { keys: ['课表', '课程表', '时间表'], where: '底栏第二个「课程表」就是。点顶部日期看某一天，左右滑翻周，双指捏合能缩成整学期' },
  { keys: ['今日课表', '今天课表', '今天的课'], where: '首页「快捷入口」第一个「今日课表」，或者点首页最上面那张「下一节课」卡片，直接落到今天' },
  { keys: ['成绩查询', '成绩', '分数', '期末成绩'], where: '首页「快捷入口」的「成绩查询」；底栏第三个「学业情况」里也有更全的统计和学期走势' },
  { keys: ['绩点', 'gpa'], where: '底栏第三个「学业情况」最上面那张卡就是平均绩点，往下有学期走势图' },
  { keys: ['排名'], where: '教务系统里没有排名数据，所以我这儿查不到，应用内也没有这个页面' },
  { keys: ['考试查询', '考试安排', '考场'], where: '首页「快捷入口」的「考试查询」；首页「近期考试」那一段点「全部」也能进' },
  { keys: ['空教室', '空闲教室', '教室查询', '自习室'], where: '首页「快捷入口」的「教室查询」，能按楼栋、座位数筛' },
  { keys: ['一卡通', '余额', '饭卡', '校园卡'], where: '首页「快捷入口」下面是一卡通和图书馆并排两张方卡，点一卡通那张；「我的」页里也有一行' },
  { keys: ['校历', '教学日历'], where: '首页「日历」那一段右上角点「完整校历」，能看到整学期的周次和假期' },
  { keys: ['培养方案', '毕业学分'], where: '底栏第三个「学业情况」页里有培养方案进度，能看到每类学分修了多少' },
  { keys: ['四六级', '四级', '六级', '计算机等级', '等级考试'], where: '底栏第三个「学业情况」页里的等级考试成绩，四六级和计算机都在那儿' },
  { keys: ['通知公告', '教务处通知', '公告'], where: '首页「近期考试」下面有「通知公告」那一段，能看到教务处发的最新消息' },
  { keys: ['新闻', '南医新闻'], where: '底栏第四个「南医新闻」' },
  { keys: ['图书馆', '借书', '馆藏'], where: '首页「快捷入口」下面和一卡通并排的「图书馆」方卡；「我的」页里也有一行' },
  { keys: ['提醒设置', '课前提醒', '提醒方式'], where: '「我的」→「通知与提醒」，里面有总开关、上课提醒、提醒方式和提前几分钟' },
  { keys: ['桌面卡片', '小组件', '服务卡片'], where: '「我的」→「桌面卡片」，能把课表、下一节课等放到桌面，还能在这里看每张卡长什么样' },
  { keys: ['外观', '主题色', '深色', '字体', '壁纸'], where: '「我的」→「外观设置」，主题色、深色模式、字体、壁纸都在那儿' },
  { keys: ['备份', '恢复', '换手机'], where: '「我的」页往下滑有「导出备份」和「导入备份」，导出的是加密文件，导入时要输同一个密码' },
  { keys: ['页面保护', '防窥', '遮挡'], where: '「我的」→「页面保护」，能开离开时自动遮挡、隐藏敏感数字' },
  { keys: ['关于应用', '版本', '更新日志'], where: '「我的」→「关于应用」，版本号和更新日志都在那儿' }
];

/**
 * 应用**不提供**的功能。
 * 用户问这些时必须明确说「没有」，不能含糊过去 —— 含糊会让他反复试。
 * 依据：`publishing/备案/南医助手/02_功能与服务说明书.md` §三「明确不提供的功能」。
 */
/** 一条「应用不提供」的说明 */
export interface UnsupportedItem {
  keys: string[];
  why: string;
}

const UNSUPPORTED: UnsupportedItem[] = [
  { keys: ['选课', '抢课', '退课'], why: '选课得在学校教务系统里做。应用不代刷课、不自动抢课，那样违反学校规定' },
  { keys: ['交作业', '作业', '提交作业'], why: '应用不碰教学环节，作业提交请用课程平台' },
  { keys: ['网课', '在线课堂', '视频课', '直播'], why: '应用不提供在线课堂和视频播放，只做信息查询' },
  { keys: ['论坛', '评论', '私信', '加好友', '动态'], why: '应用没有任何社交功能，看不了也发不了' },
  { keys: ['缴费', '交学费', '充饭卡', '充值', '支付'], why: '应用没有任何支付能力，一卡通只能看余额，充值请走学校渠道' },
  { keys: ['定位', '我在哪', '导航到'], why: '应用不采集定位，也没有校园导航' },
  { keys: ['录屏', '截屏', '相册'], why: '应用不读取相册，也不录屏' }
];

/** 一条排查结论 */
export interface DiagResult {
  /** 命中的排查项标题；空串 = 没命中 */
  title: string;
  /** 具体怎么改 */
  fix: string;
}

/** 空结论（没命中） */
function noDiag(): DiagResult {
  const r: DiagResult = { title: '', fix: '' };
  return r;
}

/** 取功能位置（没命中返回 null） */
export function spotOf(text: string): FeatureSpot | null {
  for (let i: number = 0; i < SPOTS.length; i++) {
    const s: FeatureSpot = SPOTS[i];
    for (let j: number = 0; j < s.keys.length; j++) {
      if (text.indexOf(s.keys[j]) >= 0) {
        return s;
      }
    }
  }
  return null;
}

/** 取不支持说明（没命中返回 null） */
export function unsupportedOf(text: string): UnsupportedItem | null {
  for (let i: number = 0; i < UNSUPPORTED.length; i++) {
    const u: UnsupportedItem = UNSUPPORTED[i];
    for (let j: number = 0; j < u.keys.length; j++) {
      if (text.indexOf(u.keys[j]) >= 0) {
        return u;
      }
    }
  }
  return null;
}

/**
 * 「能做什么」的能力清单（给小艺的 `PerceptionSuggest` 与「你是谁」用）。
 * 只列**真能答**的，不列「即将支持」—— 那是最容易挨骂的一句话。
 *
 * ⚠ 这里是**示例句**不是菜单：每条都要能在 AgentQuery 里真正跑到，
 *   加一条就等于承诺一条。改完请手动在真机上照着念一遍。
 */
export const CAPABILITY: string[] = [
  '课表 —— 今天有什么课 / 明天有课吗 / 下周一课表 / 这周还剩几节',
  '某门课 —— 高数什么时候上 / 在哪上 / 谁教',
  '校历 —— 现在第几周 / 国庆放几天 / 什么时候开学',
  '日期 —— 今天几号 / 今天星期几 / 现在几点',
  '下节课 —— 在哪上 / 还有多久',
  '成绩 —— 我成绩怎么样 / 高数多少分 / 哪门最差 / 出了几门',
  '学业 —— 绩点多少 / 已获学分 / 通过率',
  '四六级与计算机等级 —— 过了吗 / 多少分',
  '培养方案 —— 还差多少学分 / 还差几门',
  '考试 —— 什么时候考 / 下一场在哪 / 还有几天',
  '空教室 —— 现在哪有空教室',
  '校园卡 —— 卡里还剩多少钱 / 最近消费',
  '个人信息 —— 我是哪个班 / 辅导员是谁',
  '南医大 —— 校区在哪 / 校训是什么 / 教务系统网址',
  '南依助手 —— 数据传哪去 / 收费吗 / 怎么备份',
  '应用怎么用 —— XX 功能在哪看 / 为什么收不到提醒 / 周次为什么不对'
];

/**
 * 数据类清单的结束下标：前 13 条读缓存的（课表…个人信息），其后是常识类（不读缓存）。
 *
 * ⚠ 这是**手工维护的下标**，加/删数据类能力时必须同步改。
 *   闸门 `check_capability` 会断言「前 CAP_DATA_END 条不含南医大/南依助手，
 *   第 CAP_DATA_END 条必须是南医大」—— 忘了改这里会立刻红。
 */
const CAP_DATA_END: number = 13;

/**
 * 从能力行里取「类名」：`课表 —— 今天有什么课…` 取到 `课表`。
 *
 * ⚠ 不能把类名硬写进文案：写成「还有 7 类（考试 / 空教室 / 校园卡 / 个人信息）」，
 *   一旦 CAPABILITY 增删一条，括号里的名字和「7」就都对不上了。
 *   这里从行首取到分隔符为止，永远不会漂。
 */
function capName(line: string): string {
  const sep: number = line.indexOf(' —— ');
  return sep > 0 ? line.substring(0, sep) : line;
}

/**
 * 开场白（`GetOpening` 与 `PerceptionSuggest` 共用）。
 *
 * ⚠⚠ 与 `capabilityText()` 必须分开，两者服务的时机不一样：
 *   · `capabilityText` = 用户**问「你能做什么」**才出的长清单（15 类全列）；
 *   · `openingText`    = 用户**还没说话**时小艺先显示的那一小段。
 *   混用会让「打开对话框」这个动作先被灌一篇长清单，第一屏就劝退。
 *
 * 固定三行，各有分工：我是谁 → 三条可照抄的问句 → 数据在哪 + 没登录怎么办。
 * 第三行里的「先在应用里用学号登录一次」是给新用户和审核人员看的：
 * 本应用的数据全部来自校内统一身份认证之后的同步，没有账号就是空，
 * 不写清楚会被当成「问了不出答复」。
 */
export function openingText(): string {
  return '我是南依助手，专门查你自己的教务数据。\n'
    + '试试问：今天有什么课 / 我绩点多少 / 下节课在哪。\n'
    + '数据在手机本地、不上传；没登录过就先在应用里用学号登录一次。';
}

/**
 * 能力清单成文。
 *
 * ⚠ 必须**分两段**，不能直接 `slice(0, 8)`：
 *   小艺是语音/单气泡场景，全列 15 条读不完也记不住，所以每类只能挑几条；
 *   但简单取前 8 条会把「南医大」「南依助手」这两类（排在 13、14 位）**永久隐藏** ——
 *   用户问「你能做什么」永远听不到它们，等于本轮新增的知识库能力白做。
 *   现在数据类挑 5 条、常识类挑 3 条，两类都有代表，剩下的用一句「还有 N 类」带过。
 */
export function capabilityText(): string {
  const dataN: number = 5;
  const miscN: number = 3;
  const data: string[] = [];
  for (let i: number = 0; i < dataN && i < CAP_DATA_END; i++) {
    data.push(`· ${CAPABILITY[i]}`);
  }
  const misc: string[] = [];
  for (let i: number = CAP_DATA_END; i < CAP_DATA_END + miscN && i < CAPABILITY.length; i++) {
    misc.push(`· ${CAPABILITY[i]}`);
  }
  const out: string[] = [];
  out.push('我能查这些（数据都在你手机里，不上传）：');
  for (let i: number = 0; i < data.length; i++) {
    out.push(data[i]);
  }
  out.push('—— 另外还能问学校和应用本身的事：');
  for (let i: number = 0; i < misc.length; i++) {
    out.push(misc[i]);
  }
  // 被省略的条目：既报数量，也把类名念出来（否则用户不知道还有什么）
  const rest: string[] = [];
  for (let i: number = dataN; i < CAP_DATA_END && i < CAPABILITY.length; i++) {
    rest.push(capName(CAPABILITY[i]));
  }
  for (let i: number = CAP_DATA_END + miscN; i < CAPABILITY.length; i++) {
    rest.push(capName(CAPABILITY[i]));
  }
  if (rest.length > 0) {
    out.push(`还能问：${rest.join(' / ')}（共 ${CAPABILITY.length} 类，直接问就行）`);
  }
  // ⚠ 这句是给「没登录」的人看的：不说明白，对方会以为功能坏了
  out.push('数据来自你在应用里用学号登录学校账号后的同步；没登录过的话，课表和成绩只会答「还没有」。');
  // 内容来源标识：答复是把本机缓存按模板拼出来的，不经过任何生成式模型。
  // 写出来既是《人工智能生成合成内容标识办法》意义上的「显式说明」，
  // 也是这个助手唯一能打的差异点 —— 不会编分数。
  out.push('答案是用你手机里的数据拼出来的，不是大模型现编，所以不会编分数。');
  return out.join('\n');
}

// ────────────────────────── 设置排查 ──────────────────────────

/**
 * 「为什么周次不对 / 周末没课 / 收不到提醒」这类问题的答案在**设置项**里，不在数据里。
 *
 * 每一条都必须：
 *  1. 先读当前真实开关值，只说「你现在是开着/关着」，不猜；
 *  2. 给一句「点哪儿能改」——用户在对话框里只能听，所以路径要具体到菜单名。
 *
 * ⚠ 全工程**没有**「免打扰」开关。用户问「是不是开了免打扰」，只能答没有，
 *   然后指向真正的原因（总开关 / 系统通知权限 / 提醒方式）。
 */
export function diagnose(text: string, termId: string): DiagResult {
  // ① 收不到课前提醒
  if (text.indexOf('收不到') >= 0 || text.indexOf('没有提醒') >= 0 || text.indexOf('提醒不响') >= 0
    || text.indexOf('不提醒') >= 0 || text.indexOf('提醒没') >= 0) {
    return diagNotify();
  }
  // ② 周次不对
  if (text.indexOf('周次不对') >= 0 || text.indexOf('第几周不对') >= 0 || text.indexOf('周数不对') >= 0
    || text.indexOf('学期开始') >= 0 || text.indexOf('开学日期') >= 0) {
    return diagTermStart(termId);
  }
  // ③ 周末没课 / 周末不显示
  if (text.indexOf('周末') >= 0 && (text.indexOf('没课') >= 0 || text.indexOf('不显示') >= 0
    || text.indexOf('看不到') >= 0 || text.indexOf('没有') >= 0)) {
    return diagWeekend();
  }
  // ④ 同一门课出现两遍 / 课程合并
  if (text.indexOf('两遍') >= 0 || text.indexOf('重复') >= 0 || text.indexOf('两条') >= 0
    || text.indexOf('合并') >= 0) {
    return diagMerge();
  }
  // ⑤ 节次 / 作息时间不对
  if (text.indexOf('节次') >= 0 || text.indexOf('作息') >= 0 || text.indexOf('上课时间不对') >= 0
    || text.indexOf('时间不对') >= 0) {
    return diagSection();
  }
  return noDiag();
}

function diagNotify(): DiagResult {
  const r: DiagResult = { title: '', fix: '' };
  try {
    if (!NotifySettings.master()) {
      r.title = '课前提醒的总开关是关着的';
      r.fix = '「我的」→「通知与提醒」→ 打开最上面的「总开关」。开启时会向你要通知权限，允许即可';
      return r;
    }
    if (!NotifySettings.classReminder()) {
      r.title = '「上课提醒」这一项单独被关掉了';
      r.fix = '「我的」→「通知与提醒」→ 打开「上课提醒」。总开关开着但这一项关着时，也不会有课前提醒';
      return r;
    }
    r.title = '总开关和上课提醒都是开的，问题多半在「提醒方式」上';
    r.fix = '「我的」→「通知与提醒」→「提醒方式」选「自动」。若手机对系统代理提醒有管控，'
      + '改选「系统日历」，会在日历里写一条独立日程，到点由系统日历提醒你（需允许日历权限）';
    return r;
  } catch (e) {
    r.title = '';
    r.fix = '';
    return r;
  }
}

function diagTermStart(termId: string): DiagResult {
  const r: DiagResult = { title: '', fix: '' };
  try {
    const mode: string = DataStore.termStartMode();
    if (mode === 'custom') {
      const custom: string = DataStore.getCustomTermStart(termId);
      r.title = `开学第一天用的是你手动设的日期${custom.length > 0 ? `（${custom}）` : ''}`;
      r.fix = '周次是从开学第一周的周一往前推的。那天设错，整学期的周次都会偏。'
        + '改法：「课程表」页右上角 →「课程表设置」→ 最下面「自定义开学时间」，改日期或点「恢复默认」';
      return r;
    }
    r.title = '开学时间现在跟随教务系统';
    r.fix = '如果周次还是不对，多半是教务系统里这一学期的开学日和我算的不一样。'
      + '「课程表」页右上角 →「课程表设置」→ 选「使用自定义时间」，填上正确的第一周周一';
    return r;
  } catch (e) {
    r.title = '';
    r.fix = '';
    return r;
  }
}

function diagWeekend(): DiagResult {
  const r: DiagResult = { title: '', fix: '' };
  try {
    const cfg: ScheduleConfig = ScheduleConfig.load();
    if (!cfg.showWeekend) {
      r.title = '课程表里的「显示周末」被关掉了';
      r.fix = '「课程表」页右上角 →「课程表设置」→ 打开「显示周六周日」。关掉时哪怕周末真有课也不显示';
      return r;
    }
    r.title = '「显示周末」是开着的，所以更可能是周末本来就没有排课';
    r.fix = '课表数据来自教务系统，教务没排课我这儿也就没有。'
      + '如果周末确实有课却没显示，看看「课程表设置」里的「课程节数」是不是被调小了';
    return r;
  } catch (e) {
    r.title = '';
    r.fix = '';
    return r;
  }
}

function diagMerge(): DiagResult {
  const r: DiagResult = { title: '', fix: '' };
  try {
    if (DataStore.courseMergeSame()) {
      r.title = '「同时段同名课程合并」现在是开着的';
      r.fix = '开着时，同一时间同一门课（分批次实验、不同教学班）会合成一条，'
        + '地点和教师用「/」连起来。如果还是看到两条，那两门的课名不一样，属于教务的正常数据';
      return r;
    }
    r.title = '「同时段同名课程合并」被你关掉了';
    r.fix = '「课程表」页右上角 →「课程表设置」→ 打开「合并同时段同名课程」，'
      + '同一时间同一门课就不会再显示成两张卡';
    return r;
  } catch (e) {
    r.title = '';
    r.fix = '';
    return r;
  }
}

function diagSection(): DiagResult {
  const r: DiagResult = { title: '', fix: '' };
  try {
    const cfg: ScheduleConfig = ScheduleConfig.load();
    const n: number = cfg.sectionCount;
    r.title = `课程表现在按每天 ${n} 节显示`;
    r.fix = '南医大一天是 15 节。如果表里最后一节不见了，是这里被调小了：'
      + '「课程表」页右上角 →「课程表设置」→「课程节数」改成 15。'
      + '每节课的起止时间也在同一页的「每节课上课时间」，可以按学校实际作息改';
    return r;
  } catch (e) {
    r.title = '';
    r.fix = '';
    return r;
  }
}