/**
 * 学期绩点统计 —— GPA 走势的唯一计算点
 *
 * 为什么从 KEY_OVERALL_GRADES 算，而不是逐学期调 getTermScores：
 *   1. `getTermScores` 只缓存当前学期（JwApi.getTermScoresInner），
 *      想凑齐 8 个学期就要发 8 次请求，而学业页本身已经慢；
 *   2. `getOverallGrades()` 内部 fetchAllTermScoreCourses 已经把最多 12 个学期的
 *      成绩一次性拉全并落了 KEY_OVERALL_GRADES，每条 ScoreItem 自带 termId。
 *      直接分组加权即可，**零新增网络请求**。
 *
 * 口径与 JwApi.getTermScoresInner 一致：Σ(绩点×学分) / Σ(学分)，只计 credit>0 的课。
 * 已知偏差：mergeScoreCourses 按课程名去重，重修课会被并入首次修读学期，
 *          所以单学期 GPA 与教务「学期绩点」可能有 0.0x 的差，UI 需在脚注说明。
 */

import { ScoreItem, TermGpa, TermScore } from '../model/Models';
import { gpaOfScore } from './GpaTable';
import { TermBase } from './TermBase';

export interface TermStat {
  termId: string;
  termLabel: string;
  /** 学分加权绩点，保留 2 位 */
  gpa: number;
  /** 该学期总学分（含未通过的，仅计 credit>0 的课） */
  credit: number;
  /** 已获得的学分（绩点 > 0） */
  earnedCredit: number;
  /** 门数 */
  count: number;
}

export class GpaStat {
  /** 从全学期成绩池分组计算（courses 来自 KEY_OVERALL_GRADES） */
  static fromOverallCourses(courses: ScoreItem[]): TermStat[] {
    const ids: string[] = [];
    const gpSum: number[] = [];
    const crSum: number[] = [];
    const earned: number[] = [];
    const cnt: number[] = [];

    for (let i = 0; i < courses.length; i++) {
      const c: ScoreItem = courses[i];
      const tid: string = c.termId === undefined ? '' : c.termId;
      if (tid.length === 0 || c.credit <= 0) {
        continue; // 无学期归属（脏数据）或零学分课不参与
      }
      // 任选课不参与：学期 GPA 走**必修口径**（与学业总评、学校体检单「必修课程平均学分绩点」
      // 同一集合）。混进任选课会把均绩点抬上去，学期之间还会因为"哪学期选了水课"忽高忽低。
      if (c.courseType.indexOf('任选') >= 0) {
        continue;
      }
      let idx: number = ids.indexOf(tid);
      if (idx < 0) {
        ids.push(tid);
        gpSum.push(0);
        crSum.push(0);
        earned.push(0);
        cnt.push(0);
        idx = ids.length - 1;
      }
      // 教务直出的绩点优先；等级制/缓考等缺失（<=0）时按百分制换算
      let gp: number = c.gradePoint;
      if (gp <= 0 && c.score >= 0) {
        gp = gpaOfScore(c.score);
      }
      gpSum[idx] += gp * c.credit;
      crSum[idx] += c.credit;
      cnt[idx] += 1;
      if (gp > 0) {
        earned[idx] += c.credit;
      }
    }

    return GpaStat.assemble(ids, gpSum, crSum, earned, cnt);
  }

  /** 从逐学期汇总构造（仅当前学期有数据，用于走势兜底补一个点） */
  static fromTermScores(list: TermScore[]): TermStat[] {
    const out: TermStat[] = [];
    for (let i = 0; i < list.length; i++) {
      const t: TermScore = list[i];
      if (t.termId.length === 0) {
        continue;
      }
      out.push({
        termId: t.termId,
        termLabel: t.termLabel.length > 0 ? t.termLabel : GpaStat.labelOf(t.termId),
        gpa: t.gpa,
        credit: t.totalCredit,
        earnedCredit: t.earnedCredit,
        count: t.items.length
      });
    }
    return out;
  }

  /** 把 extra 里 base 没有的学期补进去（按 termId 去重），结果按学期升序 */
  static merge(base: TermStat[], extra: TermStat[]): TermStat[] {
    const out: TermStat[] = [];
    for (let i = 0; i < base.length; i++) {
      out.push(base[i]);
    }
    for (let i = 0; i < extra.length; i++) {
      let exists: boolean = false;
      for (let j = 0; j < out.length; j++) {
        if (out[j].termId === extra[i].termId) {
          exists = true;
          break;
        }
      }
      if (!exists) {
        out.push(extra[i]);
      }
    }
    out.sort((a: TermStat, b: TermStat) => a.termId < b.termId ? -1 : (a.termId > b.termId ? 1 : 0));
    return out;
  }

  /**
   * 转成图表用的走势点。
   * termLabel 用短标签（'26-27-1'）而不是完整学期名 ——
   * 柱状图横轴一列只有几十 vp，完整名（'2026-2027学年 第一学期'）会被压成省略号。
   */
  static trend(stats: TermStat[]): TermGpa[] {
    const out: TermGpa[] = [];
    for (let i = 0; i < stats.length; i++) {
      out.push({ termLabel: GpaStat.shortLabel(stats[i].termId), gpa: stats[i].gpa });
    }
    return out;
  }

  /** 学期短标签：'2026-2027-1' → '26-27-1'（图表横轴用，避免挤压） */
  static shortLabel(termId: string): string {
    const parts: string[] = termId.split('-');
    if (parts.length < 3) {
      return termId;
    }
    const y1: string = parts[0].length >= 4 ? parts[0].substring(2) : parts[0];
    const y2: string = parts[1].length >= 4 ? parts[1].substring(2) : parts[1];
    return `${y1}-${y2}-${parts[2]}`;
  }

  /** 完整学期名（优先 TermBase 的展示名） */
  static labelOf(termId: string): string {
    if (termId.length === 0) {
      return '';
    }
    const full: string = TermBase.labelOf(termId);
    return full.length > 0 ? full : termId;
  }

  private static assemble(ids: string[], gpSum: number[], crSum: number[],
    earned: number[], cnt: number[]): TermStat[] {
    const out: TermStat[] = [];
    for (let i = 0; i < ids.length; i++) {
      const cr: number = crSum[i];
      const gpa: number = cr > 0 ? Math.round((gpSum[i] / cr) * 100) / 100 : 0;
      out.push({
        termId: ids[i],
        termLabel: GpaStat.labelOf(ids[i]),
        gpa: gpa,
        credit: Math.round(cr * 10) / 10,
        earnedCredit: Math.round(earned[i] * 10) / 10,
        count: cnt[i]
      });
    }
    out.sort((a: TermStat, b: TermStat) => a.termId < b.termId ? -1 : (a.termId > b.termId ? 1 : 0));
    return out;
  }
}
