/**
 * 成绩指标计算 —— 通过率 / 必修 GPA / 任选学分 / 核心课门数 / 加权均分
 *
 * 为什么不直接用 AcademicReport.passRate：
 *   它来自教务 `xsxyqk`（学业情况）页面的文本正则，而南医大**该模块未部署**
 *   （见 JwApi.getAcademic 里的注释），分子分母恒为 0，直方永远是 0%。
 *   而且 getAcademic() 只要本地有缓存就直接 return，永不刷新 ——
 *   任何基于 report 的展示都会是"永久冻结的假象"。
 *   所以通过率必须由成绩明细现算。
 *
 * 判定口径与 AcademicPage.gradeStats 完全一致（等级制、缓考、免修都要能吃）：
 *   - scoreText 为空 → 未出分，不计入分母
 *   - 百分制 < 60 或文本含"不及格/不合格" → 不通过
 *   - 其余（含 优秀/良好/中等/及格/合格/通过/免修/缓考）→ 通过
 */

import { OverallGradeStats, ScoreItem } from '../model/Models';

export interface ScoreMetrics {
  /** 通过率百分比（0-100），-1 = 无数据 */
  passRate: number;
  passed: number;
  failed: number;
  /** 必修 GPA（官方体检单直出），-1 = 无 */
  requiredGpa: number;
  /** 已获任选课学分（官方体检单直出），-1 = 无 */
  electiveCredit: number;
  /** 核心课程（CC）门数 */
  ccCount: number;
  /** 百分制加权平均分，-1 = 无 */
  avgScore: number;
}

/** 从展示文本里抓数字串（'92' → '92'，'优秀' → ''） */
function digitsOf(text: string): string {
  const m: RegExpMatchArray | null = text.match(/\d+(\.\d+)?/);
  return m === null ? '' : m[0];
}

export class ScoreMetricsCalc {
  /**
   * @param courses 全学期成绩明细（AcademicPage.overallCourses）
   * @param stats   官方体检单汇总（可为 null，此时 requiredGpa / electiveCredit 为 -1）
   */
  static of(courses: ScoreItem[], stats: OverallGradeStats | null): ScoreMetrics {
    let passed: number = 0;
    let failed: number = 0;
    let ccCount: number = 0;
    let sumWeighted: number = 0;
    let sumCredit: number = 0;

    for (let i = 0; i < courses.length; i++) {
      const s: ScoreItem = courses[i];
      const gradeText: string = s.scoreText.replace(/\s/g, '');
      if (gradeText.length === 0) {
        continue; // 在读 / 未出分，不参与
      }
      const digits: string = digitsOf(s.scoreText);
      const num: number = digits.length > 0 ? Number(digits) : -1;
      const isFailed: boolean = gradeText.indexOf('不及格') >= 0 || gradeText.indexOf('不合格') >= 0;

      if (digits.length > 0 && num >= 0 && num < 60) {
        failed++;
      } else if (isFailed) {
        failed++;
      } else {
        passed++;
      }

      if (s.isCore) {
        ccCount++;
      }
      if (num >= 0 && s.credit > 0) {
        sumWeighted += num * s.credit;
        sumCredit += s.credit;
      }
    }

    const total: number = passed + failed;
    return {
      passRate: total > 0 ? Math.round((passed * 1000) / total) / 10 : -1,
      passed: passed,
      failed: failed,
      requiredGpa: stats !== null ? stats.requiredGpa : -1,
      electiveCredit: stats !== null ? stats.electiveCredit : -1,
      ccCount: ccCount,
      avgScore: sumCredit > 0 ? Math.round((sumWeighted / sumCredit) * 100) / 100 : -1
    };
  }

  /** 通过率展示文本：'92.3%' / '--' */
  static passRateText(m: ScoreMetrics): string {
    return m.passRate < 0 ? '--' : `${m.passRate.toFixed(1)}%`;
  }

  /** 通用指标展示文本：负数一律 '--'（项目既有约定，绝不回退估算） */
  static numText(v: number, digits: number): string {
    // NaN 必须一起挡：`NaN < 0` 是 false，只判负数会让界面上直接出现「NaN」
    // （数据来自 JSON 反序列化，字符串/缺字段转出来的 NaN 并不罕见）
    // ⚠ 必须先 Number()：入参声明是 number，但磁盘 JSON 反序列化后运行期可能是
    //   `'3.5'` 这种字符串 —— `isNaN('3.5')` 为 false，接下来 `.toFixed()` 直接抛。
    const n: number = Number(v);
    return (n < 0 || Number.isNaN(n)) ? '--' : n.toFixed(digits);
  }
}
