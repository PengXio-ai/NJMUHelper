/**
 * Demo 阶段的模拟数据。
 * 全部按"当前日期"动态生成，保证课表 / 考试倒计时始终是新鲜的。
 * 接入真实教务系统后，本文件可整体删除，只需保证 JwApi 返回同样的模型即可。
 */
import { DateUtil } from '../common/DateUtil';
import { T } from '../common/I18n';
import { TermBase } from '../common/TermBase';
import { AcademicReport, CourseItem, CreditCategory, ExamItem, LevelExamItem, LevelExamSummary, NoticeItem,
  PlanProgress, ScoreItem, TermGpa, TermInfo, TermScore, UserProfile } from '../model/Models';
import { NoticeCardItem } from '../model/NoticeModels';

function range(from: number, to: number, step: number): number[] {
  const list: number[] = [];
  for (let i = from; i <= to; i += step) {
    list.push(i);
  }
  return list;
}

/** 门数口径汇总（academic / planProgress 共用，见 `planBreakdown()`） */
interface MockPlanBreakdown {
  /** 计划总门数 = 已修 + 在读 + 未通过 + 未修 */
  total: number;
  /** 已通过门数（含补考通过，补考不重复计门） */
  earned: number;
  /** 本学期在读门数 */
  studying: number;
  /** 未通过门数（已出分且绩点为 0） */
  failed: number;
  /** 未修门数 = unearnedNames.length */
  unearnedCount: number;
  /** 计划外门数（成绩有、方案里没有） */
  outside: number;
  unearnedNames: string[];
  studyingNames: string[];
}

export class MockData {
  /** 功能浏览模式演示档案：南京医科大学 基础医学院 基础医学专业（虚构学号/姓名，不含真实个人信息） */
  static readonly PROFILE: UserProfile = {
    studentId: '24220199',
    name: '南小医',
    college: '基础医学院',
    major: '基础医学',
    className: '24级基础1班',
    grade: '2024 级',
    counselor: '郭旭',
    eduSystem: '五年制本科',
    status: T('在读')
  };

  /**
   * 当前学期课表（对齐南医大 15 节制作息与课程命名习惯：人体结构与功能 / 医学形态学实验 / PBL 等）。
   *
   * ⚠ 三条硬约束，改前必读：
   *   ① 学分合计必须 ≤ 30（教务每学期修读上限），当前按类型：
   *      专业核心课 13 / 专业基础课 6 / 通识教育课 7 / 实践课 4 = **30.0**。
   *      早先这里合计 39 学分，演示时会直接违反上限规则。
   *   ② 课程名**不能与历史学期成绩重名**（`mockOverallCourses` 按课程名去重，
   *      重名会让同一门课既算「已修」又出现在「本学期在读」，学业页两处打架）。
   *      历史学期（大一上/大一下）用的是医用生物学、组织学与胚胎学、生物化学、生理学等，
   *      本表刻意全部换成大二课程。
   *   ③ 演示档案为 2025 级五年制，当前学期即大二上，因此这里不该出现军训（军事理论/军事技能，
   *      那是大一内容）。
   */
  static courses(): CourseItem[] {
    return [
      // ── 周一 ──
      MockData.course('c01', '人体结构与功能01', '王晖', '博学楼A207', 1, 1, 2, range(1, 16, 1), '1-16周', '专业核心课', 4, 0),
      MockData.course('c02', '病原与感染性疾病', '季旻珺', '明达楼213', 1, 7, 8, range(1, 16, 1), '1-16周', '专业核心课', 2.5, 1),
      MockData.course('c03', '死亡教育（医文融合类）', '王健男', '博学楼A105（智慧教室）', 1, 13, 15, range(3, 14, 1), '3-14周', '通识教育课', 0.5, 5),
      // ── 周二 ──
      MockData.course('c04', '大学英语（三）', '陆敏', '博学楼B302', 2, 1, 2, range(1, 16, 1), '1-16周', '通识教育课', 3, 6),
      MockData.course('c05', '药理学', '龚丽英', '逸夫楼D410', 2, 7, 8, range(1, 16, 1), '1-16周', '专业基础课', 3.5, 2),
      MockData.course('c06', '基础医学整合案例（PBL）01', '陈琳', '博学楼A205-2', 2, 9, 10, range(2, 16, 2), '2-16周(双)', '专业核心课', 1, 3),
      MockData.course('c07', '文献检索与导读', '徐志鹏', '博学楼A509', 2, 11, 12, range(9, 12, 1), '9-12周', '通识教育课', 0.5, 7),
      // ── 周三 ──
      MockData.course('c08', '病理学实验', '靳建亮', '善志楼205', 3, 1, 4, range(1, 15, 1), '1-15周', '实践课', 2.5, 4),
      MockData.course('c09', '医学免疫学', '刘洋', '博学楼B203', 3, 5, 6, range(1, 14, 1), '1-14周', '专业核心课', 1.5, 5),
      MockData.course('c10', '运动促进健康研究实践', '杜军', '操场', 3, 13, 14, range(3, 12, 1), '3-12周', '实践课', 0.5, 6),
      // ── 周四 ──
      MockData.course('c11', '人体结构与功能02', '陈芳', '博学楼A306', 4, 3, 5, range(1, 16, 1), '1-16周', '专业核心课', 4, 0),
      MockData.course('c12', '大学体育（三）', '赵磊', '西区田径场', 4, 7, 8, range(1, 16, 1), '1-16周', '通识教育课', 1, 7),
      MockData.course('c13', '医学文献写作', '郭旭', '博学楼A305', 4, 9, 10, range(1, 8, 1), '1-8周', '通识教育课', 0.5, 6),
      // ── 周五 ──
      MockData.course('c14', '人体结构与功能01实验', '王晖', '善志楼205', 5, 1, 4, range(2, 16, 2), '2-16周(双)', '实践课', 1, 4),
      MockData.course('c15', '人体细胞与分子', '李正荣', '博学楼B208', 5, 7, 8, range(1, 16, 1), '1-16周', '专业基础课', 2.5, 1),
      MockData.course('c16', '大学生心理健康', '张文君', '博学楼A105', 5, 11, 12, range(4, 7, 1), '4-7周', '通识教育课', 1, 5),
      // ── 周日（验证周末列显示） ──
      MockData.course('c17', '医学人文导论', '张文君', '博学楼B208', 7, 13, 14, range(1, 8, 1), '1-8周', '通识教育课', 0.5, 3)
    ];
  }

  private static course(id: string, name: string, teacher: string, location: string, weekday: number,
    start: number, end: number, weeks: number[], weeksText: string, type: string, credit: number,
    color: number): CourseItem {
    return {
      id: id,
      name: name,
      teacher: teacher,
      location: location,
      weekday: weekday,
      startSection: start,
      endSection: end,
      weeks: weeks,
      weeksText: weeksText,
      courseType: type,
      credit: credit,
      colorIndex: color,
      noSchedule: false
    };
  }

  /** 考试安排：围绕今天动态生成（南医大考场集中在明达楼/博学楼/逸夫楼） */
  static exams(): ExamItem[] {
    const today: Date = new Date();
    return [
      MockData.exam('e01', '医学形态学实验', DateUtil.addDays(today, -3), '14:00-15:40', '善志楼205', '023', '期中考试', '靳建亮'),
      MockData.exam('e02', '病原与感染性疾病', DateUtil.addDays(today, 2), '09:00-11:00', '明达楼213', '015', '期末考试', '季旻珺'),
      MockData.exam('e03', '人体结构与功能01', DateUtil.addDays(today, 5), '14:00-16:00', '明达楼222', '032', '期末考试', '王晖'),
      MockData.exam('e04', '医用物理学（B）', DateUtil.addDays(today, 9), '09:00-11:00', '逸夫楼D410', '008', '期末考试', '龚丽英'),
      MockData.exam('e05', '人体细胞与分子', DateUtil.addDays(today, 12), '14:00-16:00', '博学楼B208', '041', '期末考试', '李正荣'),
      MockData.exam('e06', '思想道德与法治', DateUtil.addDays(today, 15), '09:00-10:40', '博学楼A207', '019', '期末考试', '刘洋'),
      MockData.exam('e07', '基础医学整合案例（PBL）01', DateUtil.addDays(today, 18), '14:00-16:00', '博学楼A205-2', '056', '结课考核', '陈琳'),
      MockData.exam('e08', '医学形态学实验（操作考核）', DateUtil.addDays(today, 21), '08:30-11:30', '善志楼205', '012', '操作考核', '靳建亮'),
      MockData.exam('e09', '大学英语（三）', DateUtil.addDays(today, 24), '09:00-11:00', '博学楼B302', '088', '期末考试', '陆敏')
    ];
  }

  private static exam(id: string, name: string, date: Date, timeRange: string, location: string, seat: string,
    type: string, teacher: string): ExamItem {
    return {
      id: id,
      courseName: name,
      date: DateUtil.format(date),
      timeRange: timeRange,
      location: location,
      seat: seat,
      examType: type,
      teacher: teacher
    };
  }

  /** 历史学期列表（含当前学期） */
  static terms(current: TermInfo): TermInfo[] {
    const parts: string[] = current.id.split('-');
    const beginYear: number = Number.parseInt(parts[0], 10);
    const index: number = Number.parseInt(parts[2], 10);
    const list: TermInfo[] = [current];
    let y: number = beginYear;
    let i: number = index;
    for (let k = 0; k < 3; k++) {
      if (i === 1) {
        y = y - 1;
        i = 2;
      } else {
        i = 1;
      }
      const startDate: string = DateUtil.defaultTermStart(`${y}-${y + 1}-${i}`);
      list.push({
        id: `${y}-${y + 1}-${i}`,
        label: `${y}-${y + 1}学年 ${i === 1 ? '第一学期' : '第二学期'}`,
        startDate: startDate,
        totalWeeks: 19
      });
    }
    return list;
  }

  /**
   * 各学期成绩。
   *
   * ⚠ 三个学期的 `gpa` / `totalCredit` / `earnedCredit` / `avgScore` **全部由 items 实时算出**。
   * 早先这些字段是手填常量，和 items 对不上（例如写着 25.5 学分，明细只有 22.5；
   * 写着 gpa 3.62，明细加权只有 3.60），学业页的学期档案卡会直接显示矛盾值。
   *
   * 学期顺序（`terms()` 返回的是**倒序**数组：terms[0] 为当前学期，往前推）：
   *   terms[0] 当前学期（大三上）→ 成绩未发布，items 为空
   *   terms[1] 大二下           → 已出成绩
   *   terms[2] 大二上           → 已出成绩
   *   terms[3] 大一下           → 已出成绩（含首修不及格 + 补考记录）
   *
   * ⚠ 课程名**不得与 `courses()`（本学期课表）重名**：`mockOverallCourses` 按课程名去重，
   *   重名会让同一门课既算「已修学分」又出现在「本学期在读」，学业页两处打架。
   */
  static termScores(terms: TermInfo[]): TermScore[] {
    const list: TermScore[] = [];
    // 当前学期：成绩未发布
    list.push({
      termId: terms[0].id,
      termLabel: terms[0].label,
      gpa: 0,
      avgScore: 0,
      totalCredit: 0,
      earnedCredit: 0,
      rank: 0,
      classSize: 42,
      items: []
    });

    // ── 大二下（terms[1]）──
    const t1Items: ScoreItem[] = [
      MockData.score('s101', '人体解剖学', 4, 89, 3.9, '专业核心课', terms[1].id),
      MockData.score('s102', '医学细胞生物学', 3.5, 86, 3.6, '专业核心课', terms[1].id),
      MockData.score('s103', '医用化学', 4, 78, 2.8, '专业基础课', terms[1].id),
      MockData.score('s104', '医用物理学', 3.5, 83, 3.3, '专业基础课', terms[1].id),
      MockData.score('s105', '医学统计学', 2.5, 87, 3.7, '专业基础课', terms[1].id),
      MockData.score('s106', '中国近现代史纲要', 2, 92, 4.2, '通识教育课', terms[1].id),
      MockData.score('s107', '卫生学', 2, 85, 3.5, '通识教育课', terms[1].id),
      // 首修不及格且尚未补考：让「未通过 1 门」在演示里有真实落点（学业提醒/预警也要用）
      MockData.score('s108', '医学物理学', 4, 52, 0, '专业基础课', terms[1].id)
    ];
    list.push(MockData.termPack(terms[1], t1Items, 9));

    // ── 大二上（terms[2]）──
    const t2Items: ScoreItem[] = [
      MockData.score('s201', '组织学与胚胎学', 4, 91, 4.1, '专业核心课', terms[2].id),
      MockData.score('s202', '生物学实验', 2.5, 88, 3.8, '实践课', terms[2].id),
      MockData.score('s203', '生理学', 4, 82, 3.2, '专业基础课', terms[2].id),
      MockData.score('s204', '生物化学', 3.5, 79, 2.9, '专业基础课', terms[2].id),
      MockData.score('s205', '大学英语（二）', 3, 85, 3.5, '通识教育课', terms[2].id),
      MockData.score('s206', '思想道德与法治', 3, 90, 4.0, '通识教育课', terms[2].id),
      MockData.score('s207', '大学体育（二）', 1, -1, 4.0, '通识教育课', terms[2].id),
      MockData.score('s208', '医学导论', 1, 93, 4.3, '通识教育课', terms[2].id)
    ];
    list.push(MockData.termPack(terms[2], t2Items, 6));

    // ── 大一下（terms[3]，含提前修读与补考）──
    const t3Items: ScoreItem[] = [
      MockData.score('s301', '医用高等数学', 4, 58, 0, '专业基础课', terms[3].id),
      MockData.score('s302', '医用高等数学（补考）', 4, 62, 1.2, '专业基础课', terms[3].id, T('补考')),
      MockData.score('s303', '大学计算机基础', 3, 86, 3.6, '通识教育课', terms[3].id),
      MockData.score('s304', '医学伦理学', 2, 88, 3.8, '通识教育课', terms[3].id),
      MockData.score('s305', '军事理论', 2, 88, 3.8, '通识教育课', terms[3].id),
      MockData.score('s306', '大学英语（一）', 3, 84, 3.4, '通识教育课', terms[3].id),
      MockData.score('s307', '大学体育（一）', 1, -1, 3.7, '通识教育课', terms[3].id),
      MockData.score('s308', '形势与政策（一）', 0.5, -1, 4.0, '通识教育课', terms[3].id)
    ];
    list.push(MockData.termPack(terms[3], t3Items, 14));
    return list;
  }

  /**
   * 把一个学期的成绩明细打包成 TermScore，汇总值全部由明细算出。
   *
   * 规则：
   *   · totalCredit  = 全部 credit 之和（学分>0 的都算，重修不重复计）
   *   · earnedCredit = 绩点>0 的 credit 之和
   *   · gpa          = 学分加权绩点
   *   · avgScore     = 百分制成绩的学分加权均分（等级制「优秀」不计入）
   *
   * 重修：同一门课的「（补考）」记录只用于覆盖绩点，不再重复计入学分与均分，
   * 否则「医用高等数学」4 学分会被算两遍。
   */
  private static termPack(term: TermInfo, items: ScoreItem[], rank: number): TermScore {
    // 同一门课（含「（补考）」）只计一次学分，绩点/成绩取最高的一条 —— 即最高成绩覆盖。
    const creditOf: Record<string, number> = {};
    const gpOf: Record<string, number> = {};
    const scoreOf: Record<string, number> = {};
    const order: string[] = [];
    for (const s of items) {
      if (s.credit <= 0) {
        continue;
      }
      const base: string = s.courseName.replace('（补考）', '');
      if (gpOf[base] === undefined) {
        order.push(base);
        creditOf[base] = s.credit;
        gpOf[base] = s.gradePoint;
        scoreOf[base] = s.score;
        continue;
      }
      // 补考成绩更高 → 覆盖；首修分低则保持原值
      if (s.gradePoint > gpOf[base]) {
        gpOf[base] = s.gradePoint;
      }
      if (s.score > scoreOf[base]) {
        scoreOf[base] = s.score;
      }
    }

    let totalCredit: number = 0;
    let earnedCredit: number = 0;
    let gpaSum: number = 0;
    let scoreSum: number = 0;
    let scoreCredit: number = 0;
    for (const name of order) {
      const credit: number = creditOf[name];
      totalCredit += credit;
      if (gpOf[name] > 0) {
        earnedCredit += credit;
      }
      gpaSum += credit * gpOf[name];
      const sc: number = scoreOf[name];
      if (sc >= 0) {
        scoreSum += sc * credit;
        scoreCredit += credit;
      }
    }
    return {
      termId: term.id,
      termLabel: term.label,
      gpa: totalCredit > 0 ? Math.round(gpaSum / totalCredit * 100) / 100 : 0,
      avgScore: scoreCredit > 0 ? Math.round(scoreSum / scoreCredit * 10) / 10 : 0,
      totalCredit: totalCredit,
      earnedCredit: Math.round(earnedCredit * 10) / 10,
      rank: rank,
      classSize: 42,
      items: items
    };
  }

  private static score(id: string, name: string, credit: number, score: number, gp: number, type: string,
    termId: string, examType: string = T('正常考试')): ScoreItem {
    let text: string = score < 0 ? '优秀' : `${score}`;
    // 任课教师：按课程名取个 hash 映射，避免手填
    let hash: number = 0;
    for (let i = 0; i < name.length; i++) {
      hash = (hash * 31 + name.charCodeAt(i)) >>> 0;
    }
    const teachers: string[] = ['王晖', '季旻珺', '陈芳', '靳建亮', '李正荣', '龚丽英', '张文君', '刘洋'];
    const teacher: string = teachers[hash % teachers.length];
    return {
      id: id,
      courseName: name,
      credit: credit,
      score: score,
      scoreText: text,
      gradePoint: gp,
      // ── 课程性质 / 类别两个字段不能混（改前两个都塞了类别名）──
      // 真实教务：`kcxzmc`（性质）= **核心课程 / 非核心课程 / 任选课**（注意不是"必修/选修"）；
      // `kclbmc`（类别）= 专业核心课 / 专业基础课 / 通识教育课 / 实践课 …
      // 学业总评 = Σ(分数×学分)/Σ学分，只算**非任选**，所以这三个字段是算不算得对的前提。
      // 演示数据按同一值域造：核心课 → 核心课程；实践课 → 任选课；其余 → 非核心课程。
      courseType: type.indexOf('核心') >= 0
        ? T('核心课程')
        : (type.indexOf('实践') >= 0 ? T('任选课') : T('非核心课程')),
      examType: examType,
      teacher: teacher,
      termId: termId,
      kclbmc: type,
      isCore: type.indexOf('核心') >= 0
    };
  }

  /** 通知公告 */
  static notices(): NoticeItem[] {
    const today: Date = new Date();
    return [
      {
        id: 'n01',
        title: '关于做好本学期期末考试安排工作的通知',
        source: '教务处',
        date: DateUtil.format(DateUtil.addDays(today, -1)),
        tag: T('考试'),
        isTop: true,
        read: false,
        summary: '各学院请于本周五前完成考场编排，学生可在教务系统查询个人考试安排。',
        content: '各学院、各位同学：\n\n本学期期末考试定于第 17-19 周进行，现将有关事项通知如下：\n\n一、考试安排\n1. 各学院须于本周五 18:00 前完成考场编排并提交教务处审核。\n2. 学生可通过教务系统或本客户端"考试安排"栏目查询个人考试时间、地点及座位号。\n\n二、考试纪律\n1. 考生须携带学生证、身份证参加考试，两证缺一不得入场。\n2. 开考 15 分钟后不得入场，开考 30 分钟后方可交卷离场。\n3. 严禁携带具有存储、通讯功能的电子设备进入考场。\n\n三、缓考与补考\n因病因事无法参加考试的同学，须提前 3 个工作日提交缓考申请并附证明材料。\n\n教务处\n',
        url: '',
      },
      {
        id: 'n02',
        title: '下学期选课系统开放时间及注意事项',
        source: '教务处',
        date: DateUtil.format(DateUtil.addDays(today, -2)),
        tag: '选课',
        isTop: true,
        read: false,
        summary: '选课分三轮进行，第一轮预选于下周一 12:00 开放，请提前查看培养方案。',
        content: '各位同学：\n\n下学期选课工作即将开始，具体安排如下：\n\n第一轮（预选）：下周一 12:00 - 下周五 18:00\n第二轮（正选）：第 16 周周一 12:00 - 周三 18:00\n第三轮（补退选）：开学第 1-2 周\n\n注意事项：\n1. 选课前请仔细阅读本专业培养方案，确认已修与待修课程。\n2. 每学期修读学分原则上不超过 30 学分。\n3. 体育、公共选修课名额有限，先到先得。\n4. 选课期间系统访问量大，建议错峰操作。\n\n教务处\n',
        url: '',
      },
      {
        id: 'n03',
        title: '基础医学院关于开展学业预警工作的通知',
        source: '基础医学院',
        date: DateUtil.format(DateUtil.addDays(today, -4)),
        tag: '教学',
        isTop: false,
        read: true,
        summary: '对累计不及格学分达到 10 学分的同学进行学业预警，请及时联系辅导员。',
        content: '各位同学：\n\n为帮助同学们顺利完成学业，学院将对以下情况开展学业预警：\n\n1. 一学期不及格课程累计达 8 学分；\n2. 累计不及格课程达 15 学分；\n3. 累计获得学分低于同年级培养方案要求的 60%。\n\n被预警同学请于本周内联系辅导员，制定个人学业改进计划。家长将同步收到告知函。\n\n基础医学院\n',
        url: '',
      },
      {
        id: 'n04',
        title: '关于 2026 届毕业设计（论文）中期检查的通知',
        source: '教务处',
        date: DateUtil.format(DateUtil.addDays(today, -6)),
        tag: '教学',
        isTop: false,
        read: true,
        summary: '中期检查材料提交截止时间为本月底，请指导教师与学生共同完成。',
        content: '各学院：\n\n为保证毕业设计（论文）质量，现开展中期检查工作。\n\n检查内容包括：开题报告完成情况、外文翻译、阶段性成果、指导记录等。\n请各位同学于本月底前在系统提交中期检查表，并由指导教师签署意见。\n\n教务处\n',
        url: '',
      },
      {
        id: 'n05',
        title: '人体结构与功能01 调课通知',
        source: '基础医学院',
        date: DateUtil.format(DateUtil.addDays(today, -7)),
        tag: T('通知'),
        isTop: false,
        read: true,
        summary: '王晖老师因参加学术会议，本周一第 1-2 节课调至本周六第 1-2 节，教室不变。',
        content: '各位同学：\n\n因王晖老师外出参加学术会议，原定本周一第 1-2 节《人体结构与功能01》（博学楼A207）调整至本周六第 1-2 节，上课地点不变。\n\n请相互转告，按时上课。\n\n基础医学院教务办\n',
        url: '',
      },
      {
        id: 'n06',
        title: '关于开展本学期教学质量评价的通知',
        source: '教务处',
        date: DateUtil.format(DateUtil.addDays(today, -9)),
        tag: '教学',
        isTop: false,
        read: true,
        summary: '未完成评教的同学将无法查询本学期成绩，请在规定时间内完成。',
        content: '各位同学：\n\n本学期教学质量评价工作现已开始，请在第 15-17 周内完成全部课程的评价。\n\n温馨提示：未完成评教的同学将无法查询本学期期末成绩。评教结果匿名处理，请客观公正评价。\n\n教务处\n',
        url: '',
      },
      {
        id: 'n07',
        title: '关于国家奖学金、励志奖学金评审工作的通知',
        source: '学生工作处',
        date: DateUtil.format(DateUtil.addDays(today, -12)),
        tag: T('通知'),
        isTop: false,
        read: true,
        summary: '申请材料请于下周三前提交至学院办公室，逾期不予受理。',
        content: '各位同学：\n\n本年度国家奖学金、国家励志奖学金评审工作现已启动。\n\n申请条件：\n1. 上一学年无不及格课程；\n2. 学业成绩排名与综合测评排名均位于专业前 30%；\n3. 家庭经济困难认定（励志奖学金）。\n\n请符合条件的同学下载申请表，填写后于下周三 18:00 前提交至学院办公室。\n\n学生工作处\n',
        url: '',
      }
    ];
  }

  /**
   * 通知公告四源演示数据（教务 / 学校官网 / 学工处 / 科研院）。
   *
   * 为什么单独一份而不是复用 notices()：
   *   `notices()` 服务的是**教务通知详情页**（有正文 content、无来源角标概念）；
   *   通知中心与首页通知卡消费的是 `NoticeCardItem`（四源归并 + 日期分桶 + 来源筛选）。
   *   两者字段不同、排序规则不同，硬塞进一个数组会让两边都别扭。
   *
   * 三条硬约束（照着做，别改坏演示效果）：
   *   ① 日期必须**跨桶**：通知中心按「今天 / 昨天 / 本周 / 更早」分组，
   *      全堆在同一天会让界面只剩一个分组，看不出分组功能。
   *   ② 四个 sourceKey 必须齐全（jw / njmu / pgy / kjc），否则顶部来源筛选
   *      点某个 chip 会是空列表，像功能坏了。
   *   ③ 至少 1 条 isTop=true + 1 条 isUnread=true，让置顶与未读角标都有落点。
   */
  static noticeCards(): NoticeCardItem[] {
    const today: Date = new Date();
    const d = (back: number): string => DateUtil.format(DateUtil.addDays(today, -back));
    const mk = (id: string, sourceKey: string, sourceName: string, badge: string,
      title: string, back: number, summary: string, priority: number,
      isTop: boolean = false, isUnread: boolean = false, hasFile: boolean = false,
      xwbh: string = ''): NoticeCardItem => {
      const it: NoticeCardItem = new NoticeCardItem();
      it.id = id;
      it.sourceKey = sourceKey;
      it.sourceName = sourceName;
      it.badge = badge;
      it.title = title;
      it.date = d(back);
      // url 必须是 mock:// 而不是空串：通知中心/首页的点击处理里
      // `if (url.length === 0) return;` 会让空 url 的条目**点了完全没反应**，
      // 演示时看起来像「卡片坏了」。给个可识别的假地址，详情页据此给演示正文。
      it.url = `mock://njmu-notice/${id.replace(/^demo:/, '')}`;
      it.xwbh = xwbh;
      it.summary = summary;
      it.isTop = isTop;
      it.isUnread = isUnread;
      it.extra = sourceName;
      it.priority = priority;
      it.hasFile = hasFile;
      return it;
    };
    return [
      // ── 今天（bucket 0）──
      mk('demo:jw:1001', 'jw', '教务处', T('教务'),
        '关于 2026-2027 学年第一学期期末考试安排的通知', 0,
        '考试定于第 17-19 周进行，请于本周五前在教务系统查询个人考场与座位号。', 0,
        true, true, true, 'demo1001'),
      mk('demo:njmu:2001', 'njmu', '学校官网', T('学校'),
        '南京医科大学 2026 年秋季运动会报名通知', 0,
        '各学院组队报名，报名截止 11 月 10 日，开幕式方阵每院 40 人。', 1),
      // ── 昨天（bucket 1）──
      mk('demo:jw:1002', 'jw', '教务处', T('教务'),
        '2026-2027 学年第二学期选课工作的通知', 1,
        '选课分三轮：预选下周一 12:00 开放，正选第 16 周，补退选开学第 1-2 周。', 0,
        true, true, false, 'demo1002'),
      mk('demo:pgy:3001', 'pgy', '学工处', T('学工'),
        '关于开展 2026 年国家奖学金、励志奖学金评审的通知', 1,
        '申请材料请于下周三 18:00 前提交学院办公室，逾期不予受理。', 2),
      // ── 本周（bucket 2）──
      mk('demo:kjc:4001', 'kjc', '科研院', T('科研'),
        '2027 年度国家自然科学基金项目预申报摸底的通知', 3,
        '请有意申报的老师于本月底前提交预申报意向表，学院统一汇总。', 3),
      mk('demo:jw:1003', 'jw', '教务处', T('教务'),
        '关于本学期教学质量评价工作的通知', 4,
        '未完成评教的同学将无法查询本学期成绩，请在规定时间内完成。', 0,
        false, false, false, 'demo1003'),
      mk('demo:njmu:2002', 'njmu', '学校官网', T('学校'),
        '江宁校区部分区域计划停电的通知', 5,
        '11 月 12 日 08:00-17:00 图书馆与实验楼停电检修，请提前做好准备。', 1),
      // ── 更早（bucket 3）──
      mk('demo:pgy:3002', 'pgy', '学工处', T('学工'),
        '关于开展 2026 年秋季学期心理健康普查的通知', 9,
        '全体在校本科生须于 11 月 20 日前完成线上测评，约需 15 分钟。', 2),
      mk('demo:kjc:4002', 'kjc', '科研院', T('科研'),
        '第十六届长三角医学科技创新论坛征文通知', 11,
        '征文截止 12 月 15 日，录用论文将推荐至核心期刊发表。', 3),
      mk('demo:jw:1004', 'jw', '教务处', T('教务'),
        '关于做好 2027 届毕业生图像信息采集工作的通知', 14,
        '采集时间 11 月 25-27 日，地点大学生活动中心，请携带学生证。', 0,
        false, true, true, 'demo1004'),
      mk('demo:njmu:2003', 'njmu', '学校官网', T('学校'),
        '南医大附属医院 2026 年公开招聘公告（第二批）', 20,
        '本次招聘临床医师、护理、医技等岗位共 128 人，报名截至 12 月 5 日。', 1)
    ];
  }

  /**
   * 学业情况。
   *
   * ⚠ 字段口径**必须分清**，混用会让页面自相矛盾（这个坑踩过两次）：
   *   · `totalRequired` / `totalEarned` / `studyingCount` / `unearnedCount` / `outsideCount`
   *     / `failedCount` —— 全部是 **门数**（见 Models.ets 注释，UI 文案也是「N 门」）；
   *   · `categories` 的 `required` / `earned` —— 全部是 **学分**。
   *   早先把学分塞进 totalEarned，学业页显示「已修 68 门」，直接闹笑话。
   *
   * 计算口径：
   *   · 同一门课只计一次；「（补考）」记录按**最高成绩**覆盖首修，不重复计学分/门数。
   *   · totalEarned = 通过门数（绩点>0）；failedCount = 未通过门数（绩点=0 且已出分）。
   *   · categories 的 earned 由成绩明细按 courseType 汇总，required 是培养方案应修学分。
   *   · 绩点走势只取「已出成绩」的学期，当前学期未发布不参与。
   */
  static academic(term?: TermInfo): AcademicReport {
    // ── 唯一事实源：termScores()。改成绩只改那里，这里自动跟随 ──
    // ⚠ `term` 必须由调用方（JwApi）传入当前 **JwApi.term**，不能用 TermBase.currentTerm()：
    //   用户在课表/成绩页切过学期后，成绩页按 JwApi.term 取数，学业页却按"今天"推学期，
    //   两个页面的学期档案标签会互相对不上（演示数据下必然出现，真实数据下同样会）。
    const cur: TermInfo = term !== undefined ? term : TermBase.currentTerm();
    const allTerms: TermScore[] = MockData.termScores(MockData.terms(cur));
    // 门数口径（已修/在读/未修/未通过/计划总门数）的唯一来源，与 planProgress 共用一份
    const b: MockPlanBreakdown = MockData.planBreakdown(cur);

    // 按课程名归并（同课取最高绩点 = 补考覆盖首修），一次遍历供全部汇总共用
    const creditOf: Record<string, number> = {};
    const gpOf: Record<string, number> = {};
    const typeOf: Record<string, string> = {};
    const order: string[] = [];
    for (const t of allTerms) {
      for (const s of t.items) {
        if (s.credit <= 0) {
          continue;
        }
        const base: string = s.courseName.replace('（补考）', '');
        if (gpOf[base] === undefined) {
          order.push(base);
          creditOf[base] = s.credit;
          gpOf[base] = s.gradePoint;
          typeOf[base] = s.courseType;
        } else if (s.gradePoint > gpOf[base]) {
          // 补考通过：覆盖绩点，学分仍按一次计
          gpOf[base] = s.gradePoint;
        }
      }
    }

    const catEarned = (type: string): number => {
      let sum: number = 0;
      for (const name of order) {
        if (typeOf[name] === type && gpOf[name] > 0) {
          sum += creditOf[name];
        }
      }
      return Math.round(sum * 10) / 10;
    };

    // 类别名必须与 courses() / termScores() 的 courseType 完全一致，
    // 否则 AcademicPage.categories() 按名称匹配不到，分类条会缺「应修学分」。
    const categories: CreditCategory[] = [
      { name: '专业核心课', required: 46, earned: catEarned('专业核心课') },
      { name: '专业基础课', required: 42, earned: catEarned('专业基础课') },
      { name: '通识教育课', required: 40, earned: catEarned('通识教育课') },
      { name: '实践课', required: 32, earned: catEarned('实践课') },
      { name: '专业选修课', required: 16, earned: 0 },
      { name: '公共选修课', required: 8, earned: 0 }
    ];

    // ── 绩点走势：由各学期成绩实时算出，绝不手写（手写必与明细打架） ──
    // 只放「已出成绩」的学期，当前学期成绩未发布不参与；至少 2 个点图表才会显示。
    const trend: TermGpa[] = [];
    for (let i: number = allTerms.length - 1; i >= 1; i--) {
      const ts: TermScore = allTerms[i];
      if (ts.items.length === 0 || ts.gpa <= 0) {
        continue;
      }
      trend.push({ termLabel: MockData.termShortLabel(ts.termId), gpa: ts.gpa });
    }

    return {
      // 门数：全部来自 planBreakdown()，四处口径「已修 + 在读 + 未通过 + 未修 = 计划总门数」
      // 恒成立。改前这里是 totalRequired 68 / studyingCount 12（手写）/ unearnedCount
      // 68-passed-12-2（手写）—— 与培养方案算出的 17 / 28 对不上，学业页四格数字
      // 相加等于 70，比计划总门数还多。
      totalRequired: b.total,
      totalEarned: b.earned,
      gpa: MockData.cumulativeGpa(allTerms),
      rank: 8,
      classSize: 42,
      failedCount: b.failed,
      unearnedCount: b.unearnedCount,
      studyingCount: b.studying,
      outsideCount: b.outside,
      // 已废弃字段（Models.ets 标注 @deprecated）：UI 用的是 ScoreMetricsCalc 现算，
      // 这里给真实值只为导出/日志不留 0
      passRate: Math.round(b.earned / Math.max(1, b.earned + b.failed) * 1000) / 10,
      categories: categories,
      warnings: [
        '《医学物理学》首修 52 分未通过，需参加补考或重修，否则影响毕业学分。',
        '专业选修课尚未开始修读，距毕业要求还差 16 学分，建议下学期至少选修 2 门医学人文类课程。'
      ],
      gpaTrend: trend
    };
  }

  /**
   * 学期简称（由 termId 直接推导，不写死数组）。
   *
   * 演示档案是 **2024 级五年制**，2026-2027 学年第一学期即大三上；
   * 因此 `terms[1]`=大二下、`terms[2]`=大二上、`terms[3]`=大一下。
   *
   * ⚠ 早先写死 `['大二上','大二下','大三上','大三下']` 再按 `3-index` 取，
   * 结果把大二下显示成「大三上」——走势图与学期档案卡的标签互相打架。
   * 改为按 termId 的起始年份 − 入学年份推导，改档案年级时只需改 `ENROLL_YEAR`。
   */
  private static termShortLabel(termId: string): string {
    // termId 形如 2025-2026-2
    const parts: string[] = termId.split('-');
    if (parts.length < 3) {
      return termId;
    }
    const beginYear: number = Number.parseInt(parts[0], 10);
    const half: number = Number.parseInt(parts[2], 10);
    if (isNaN(beginYear)) {
      return termId;
    }
    const grade: number = beginYear - MockData.ENROLL_YEAR + 1;
    const gradeText: string = ['大一', '大二', '大三', '大四', '大五'][Math.min(Math.max(grade - 1, 0), 4)];
    return `${gradeText}${half === 1 ? '上' : '下'}`;
  }

  /**
   * 培养方案里**尚未修读**的课程名（演示用固定清单）。
   *
   * ⚠ 三条硬约束（这三条以前全违反过，学业页「未修 28 门」点开能看到已修/在读的课）：
   *   ① 不得与 `termScores()` 里**已通过**的课程重名 —— 曾经含「组织学与胚胎学」「卫生学」；
   *   ② 不得与 `courses()`（本学期课表）重名 —— 曾经含「医学免疫学」「药理学」；
   *   ③ 不得与未通过课程重名（未通过单独统计，不算"未修"）。
   * `planBreakdown()` 会再过滤一遍，即使以后有人改错也不会直接显示矛盾数据。
   */
  private static readonly PLAN_UNEARNED: string[] = [
    // 基础医学（形态/机能/病原）
    '系统解剖学', '局部解剖学', '病理学', '病理生理学', '医学微生物学', '人体寄生虫学',
    '医学遗传学', '神经生物学', '临床药理学',
    // 预防 / 科研方法
    '流行病学', '循证医学', '预防医学', '卫生统计学',
    // 临床医学
    '诊断学', '内科学', '外科学总论', '妇产科学', '儿科学', '医学影像学', '实验诊断学',
    '临床技能学', '中医学基础',
    // 人文 / 法规 / 全科
    '医学心理学', '卫生法规', '医患沟通学', '全科医学概论', '康复医学', '老年医学', '急诊医学'
  ];

  /**
   * 门数口径汇总。
   *
   * 为什么抽出来：`academic()` 与 `planProgress()` 各算一套时，两处会各自跑到不同的数字
   * （学业页四格卡取 planProgress、学业提醒取 academic，同屏出现 17/28 与 12/32 两种说法）。
   * 现在两边都调这一个函数，且 `total` 由四个桶**累加得出**，保证
   * `已修 + 在读 + 未通过 + 未修 = 计划总门数` 恒成立。
   */
  private static planBreakdown(cur: TermInfo): MockPlanBreakdown {
    // ① 成绩口径：同一门课（含「（补考）」）只算一次，补考通过即视为通过
    const passed: Set<string> = new Set<string>();
    const failedNames: string[] = [];
    const seenFailed: Set<string> = new Set<string>();
    const terms: TermScore[] = MockData.termScores(MockData.terms(cur));
    for (const t of terms) {
      for (const s of t.items) {
        if (s.credit <= 0) {
          continue;
        }
        const base: string = s.courseName.replace('（补考）', '');
        if (s.gradePoint > 0) {
          passed.add(base);
        } else if (!seenFailed.has(base)) {
          seenFailed.add(base);
          failedNames.push(base);
        }
      }
    }
    // 首修不及格 + 补考通过 → 以通过为准，从"未通过"里剔掉
    const failedList: string[] = failedNames.filter((n: string): boolean => !passed.has(n));

    // ② 在读口径：本学期课表课程名（去重；已通过的课不再算"在读"）
    const studyingNames: string[] = [];
    const seenStudying: Set<string> = new Set<string>();
    for (const c of MockData.courses()) {
      const nm: string = c.name.trim();
      if (nm.length === 0 || passed.has(nm) || seenStudying.has(nm)) {
        continue;
      }
      seenStudying.add(nm);
      studyingNames.push(nm);
    }

    // ③ 未修口径：计划内既没通过、也没在读、也不是未通过的那些
    const unearnedNames: string[] = [];
    for (const nm of MockData.PLAN_UNEARNED) {
      if (passed.has(nm) || seenStudying.has(nm) || failedList.indexOf(nm) >= 0) {
        continue;
      }
      unearnedNames.push(nm);
    }

    const earned: number = passed.size;
    const studying: number = studyingNames.length;
    const failed: number = failedList.length;
    const unearned: number = unearnedNames.length;
    return {
      total: earned + studying + failed + unearned,
      earned: earned,
      studying: studying,
      failed: failed,
      unearnedCount: unearned,
      // 计划外课程（成绩里有、培养方案里没有）当前演示数据里没有，
      // 且 UI 未展示该字段；恒为 0 可保证上面的恒等式不被破坏。
      outside: 0,
      unearnedNames: unearnedNames,
      studyingNames: studyingNames
    };
  }

  /** 演示档案入学年份（PROFILE.grade = '2024 级'，必须同步改） */
  private static readonly ENROLL_YEAR: number = 2024;

  /**
   * 累计加权绩点（全部学期按学分加权，同一门课的重修取**最高绩点**）。
   * 注意不能「倒序取第一条就 break」—— 补考记录排在首修之后，
   * 若按顺序取到首修的 0 分会把累计 GPA 拉低。
   */
  private static cumulativeGpa(allTermScores: TermScore[]): number {
    const creditOf: Record<string, number> = {};
    const gpOf: Record<string, number> = {};
    const order: string[] = [];
    for (const ts of allTermScores) {
      for (const s of ts.items) {
        if (s.credit <= 0) {
          continue;
        }
        const base: string = s.courseName.replace('（补考）', '');
        if (gpOf[base] === undefined) {
          order.push(base);
          creditOf[base] = s.credit;
          gpOf[base] = s.gradePoint;
        } else if (s.gradePoint > gpOf[base]) {
          gpOf[base] = s.gradePoint;
        }
      }
    }
    let sum: number = 0;
    let credit: number = 0;
    for (const name of order) {
      sum += creditOf[name] * gpOf[name];
      credit += creditOf[name];
    }
    return credit > 0 ? Math.round(sum / credit * 100) / 100 : 0;
  }

  /** 等级考试（功能浏览模式补齐：此前返回空结构，学业页该卡片不显示） */
  static levelExams(): LevelExamSummary {
    const items: LevelExamItem[] = [
      {
        id: 'le01', categoryCode: '05', categoryName: 'CET', name: 'CET4', score: '528.00',
        examTime: '2026-06-13 09:00', schoolYear: '2025-2026', certNo: ''
      },
      {
        id: 'le02', categoryCode: '08', categoryName: '全国计算机', name: '全国计算机等级考试二级（MS Office）',
        score: T('合格'), examTime: '2026-03-28 09:00', schoolYear: '2025-2026', certNo: '2026JSJ001234'
      }
    ];
    return {
      hasData: true,
      cet4: 528,
      cet4Passed: true,
      cet6: -1,
      cet6Passed: false,
      computerName: '全国计算机等级考试二级（MS Office）',
      computerPassed: true,
      items: items
    };
  }

  /**
   * 培养方案进度。
   *
   * ⚠ 字段口径（与 academic() 一致，别混）：
   *   · `totalRequired` / `totalEarned` / `studyingCount` / `unearnedCount` / `outsideCount`
   *     / `failedCount` —— **门数**；
   *   · `categories` —— **学分**，required 之和 = 培养方案总学分。
   *
   * ⚠ 类别名必须与 `courses()` / `termScores()` 的 `courseType` 逐字一致：
   *   AcademicPage.categories() 用名称（精确 / 去空格 / 互相包含）去匹配这里的 required，
   *   名字对不上就匹配不到，分类条会缺「应修学分」、只显示已修。
   *
   * 一致性：`totalEarned + studyingCount + unearnedCount + failedCount === totalRequired`
   *   —— 四个数都由 `planBreakdown()` 给出，`totalRequired` 也由这四个桶累加，结构性成立，
   *   不再依赖「手工挑一个 68 然后四则运算凑差」。
   */
  static planProgress(term?: TermInfo): PlanProgress {
    const categories: CreditCategory[] = [
      { name: '专业核心课', required: 46, earned: 0 },
      { name: '专业基础课', required: 42, earned: 0 },
      { name: '通识教育课', required: 40, earned: 0 },
      { name: '实践课', required: 32, earned: 0 },
      { name: '专业选修课', required: 16, earned: 0 },
      { name: '公共选修课', required: 8, earned: 0 }
    ];
    // 学期口径必须跟调用方（JwApi.term）走，与 academic() 用同一份，否则两处学期标签会打架
    const cur: TermInfo = term !== undefined ? term : TermBase.currentTerm();
    // 已修**学分**直接复用 academic() 的分类结果，两处永远不会打架
    const rep: AcademicReport = MockData.academic(cur);
    for (const c of categories) {
      for (const rc of rep.categories) {
        if (rc.name === c.name) {
          c.earned = rc.earned;
          break;
        }
      }
    }
    // 门数口径：与 academic() 共用 planBreakdown()，四个桶相加恒等于 totalRequired
    const b: MockPlanBreakdown = MockData.planBreakdown(cur);
    return {
      available: true,
      totalRequired: b.total,
      totalEarned: b.earned,
      studyingCount: b.studying,
      unearnedCount: b.unearnedCount,
      outsideCount: b.outside,
      failedCount: b.failed,
      categories: categories,
      unearnedNames: b.unearnedNames,
      studyingNames: b.studyingNames
    };
  }


  /** 校历转换结果（从最新校历 PDF 转换而来，作为 mock 默认缓存；真实模式下载 PDF 转换后覆盖） */
  static jwcCalendarJson(): string {
    return '{"semesterLabel":"2026-2027学年第一学期（2026年9月7日至2027年1月15日）","startDate":"2026-09-07","endDate":"2027-01-15","monthGroups":[{"label":"9月","span":4},{"label":"10月","span":4},{"label":"11月","span":5},{"label":"12月","span":4},{"label":"1月","span":2}],"weekNumbers":[1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19],"rows":[{"weekday":"周一","dates":["2026-09-07","2026-09-14","2026-09-21","2026-09-28","2026-10-05","2026-10-12","2026-10-19","2026-10-26","2026-11-02","2026-11-09","2026-11-16","2026-11-23","2026-11-30","2026-12-07","2026-12-14","2026-12-21","2026-12-28","2027-01-04","2027-01-11"]},{"weekday":"周二","dates":["2026-09-08","2026-09-15","2026-09-22","2026-09-29","2026-10-06","2026-10-13","2026-10-20","2026-10-27","2026-11-03","2026-11-10","2026-11-17","2026-11-24","2026-12-01","2026-12-08","2026-12-15","2026-12-22","2026-12-29","2027-01-05","2027-01-12"]},{"weekday":"周三","dates":["2026-09-09","2026-09-16","2026-09-23","2026-09-30","2026-10-07","2026-10-14","2026-10-21","2026-10-28","2026-11-04","2026-11-11","2026-11-18","2026-11-25","2026-12-02","2026-12-09","2026-12-16","2026-12-23","2026-12-30","2027-01-06","2027-01-13"]},{"weekday":"周四","dates":["2026-09-10","2026-09-17","2026-09-24","2026-10-01","2026-10-08","2026-10-15","2026-10-22","2026-10-29","2026-11-05","2026-11-12","2026-11-19","2026-11-26","2026-12-03","2026-12-10","2026-12-17","2026-12-24","2026-12-31","2027-01-07","2027-01-14"]},{"weekday":"周五","dates":["2026-09-11","2026-09-18","2026-09-25","2026-10-02","2026-10-09","2026-10-16","2026-10-23","2026-10-30","2026-11-06","2026-11-13","2026-11-20","2026-11-27","2026-12-04","2026-12-11","2026-12-18","2026-12-25","2027-01-01","2027-01-08","2027-01-15"]},{"weekday":"周六","dates":["2026-09-12","2026-09-19","2026-09-26","2026-10-03","2026-10-10","2026-10-17","2026-10-24","2026-10-31","2026-11-07","2026-11-14","2026-11-21","2026-11-28","2026-12-05","2026-12-12","2026-12-19","2026-12-26","2027-01-02","2027-01-09","2027-01-16"]},{"weekday":"周日","dates":["2026-09-13","2026-09-20","2026-09-27","2026-10-04","2026-10-11","2026-10-18","2026-10-25","2026-11-01","2026-11-08","2026-11-15","2026-11-22","2026-11-29","2026-12-06","2026-12-13","2026-12-20","2026-12-27","2027-01-03","2027-01-10","2027-01-17"]}],"todayDate":"2026-10-18"}';
  }

}
