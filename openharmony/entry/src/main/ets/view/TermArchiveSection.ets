/**
 * 学期档案（学业情况页内嵌卡片）
 *
 * 结构：**学年 → 学期** 两级。
 *   · 学年块头给出「学年总评 / 学年 GPA / 学分 / 门数」——学年总评是把该学年
 *     两个学期的课**合在一起**按同一公式算的（不是两学期总评的简单平均，
 *     学分不同简单平均会失真，见 `docs` 里逐学期逐学年那份实证）。
 *   · 学期行给出「学期总评 / GPA / 学分 / 门数」；点开可去该学期课表或成绩明细。
 *
 * 口径：全部走 `JwApi.officialScoreParts()` —— 与页面顶部「学业总评」大数字、
 * 走势图是**同一份代码**，不会出现"档案里 84.67、顶部 84.7"这种两处打架。
 * 该口径已用官方体检单反向验证：累计 86.74 vs 官方 86.72。
 *
 * 数据全部来自本地，不发额外请求：
 *  · 学期清单 —— JwApi.buildLocalTerms()（TermBase 基线表，含历史学期）
 *  · 总评 / GPA —— KEY_OVERALL_GRADES 的全量成绩按 termId 归组后现算
 *  · 课表 —— 该学期的 cache_courses_<termId> 缓存；没有才按需调一次 getCourses
 */

import { JwApi } from '../api/JwApi';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { GpaStat, TermStat } from '../common/GpaStat';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { MaterialCard } from './common/MaterialCard';
import { OverallGrades, ScoreItem, TermInfo, CourseItem } from '../model/Models';
import { T } from '../common/I18n';
import { LogStore } from '../common/LogStore';
import { Notify } from '../common/Notify';

/** 一个学期的档案行 */
interface TermRow {
  termId: string;
  label: string;
  /** 学期总评（学业总评口径），-1 = 该学期没有可加权成绩 */
  overall: number;
  /** 学分加权 GPA，0 = 无数据 */
  gpa: number;
  credit: number;
  earnedCredit: number;
  count: number;
  /** 已缓存课表门数 */
  courseCount: number;
  /** 是否当前在读学期 */
  current: boolean;
}

/** 一个学年的档案块（含其下各学期） */
interface YearBlock {
  /** 学年标识：'2024-2025' */
  year: string;
  /** 学年总评（该学年全部课程合并计算），-1 = 无 */
  overall: number;
  gpa: number;
  credit: number;
  count: number;
  terms: TermRow[];
}

@Component
export struct TermArchiveSection {
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('grayTick') grayTick: number = 0;
  /** 疏密档：矮屏（手机横屏 / 折叠内屏）收紧垂直间距，与学业页其它卡片一致 */
  @StorageProp('uiDensity') uiDensity: string = 'normal';
  /** 跳课表前是否先退出当前页（作为二级页内嵌时 true；本身就在 tab 里时 false） */
  @Prop popOnJump: boolean = true;
  /**
   * 网络状态：只用于**空态文案**。离线时"先下拉刷新一次成绩"是句无效建议
   * （刷新必然失败），必须换成"联网后再试"，否则用户会一直下拉。
   */
  @StorageProp('netOnline') netOnline: boolean = true;
  /**
   * 学年块每行几个（由父级根据自己给的列宽决定，默认 1）。
   *
   * 为什么不在这里读 `uiWinW` 自己算：本卡片在超宽窗口上会被放进**半宽列**（约 450vp），
   * 而 `uiWinW` 仍是整窗宽（≥1320）—— 组件自己按窗口宽判断会算成两列，
   * 每张学年卡只剩 200 出头，一屏全是省略号。
   */
  @Prop cols: number = 1;

  @State blocks: YearBlock[] = [];
  @State expanded: string = '';
  @State fetching: string = '';
  /** 累计学业总评（本机按校方口径计算），-1 = 无 */
  @State cumulativeOverall: number = -1;
  /** 官方体检单直出的累计总评（字符串转数值），-1 = 教务未提供 */
  @State officialOverall: number = -1;
  @State overallGpa: number = 0;
  @State overallCredit: number = 0;
  @State overallCount: number = 0;
  /** 数据版本号：学业页拉到新成绩后自增，触发本卡片重算 */
  @Prop @Watch('onRevChanged') rev: number = 0;

  aboutToAppear(): void {
    this.buildRows();
  }

  onRevChanged(): void {
    this.buildRows();
  }

  // ───────────────────────── 数据组装 ─────────────────────────

  /** 学年标识：'2024-2025-1' → '2024-2025'（统一取前两段，不依赖学期序号写法） */
  private static yearOf(termId: string): string {
    const parts: string[] = termId.split('-');
    if (parts.length < 2) {
      return termId;
    }
    return `${parts[0]}-${parts[1]}`;
  }

  /** 把成绩按 termId 分组，返回「id 数组 + 组下标 Map」（ArkTS 里不遍历 Map.values） */
  private static groupByTerm(courses: ScoreItem[]): TermGroups {
    const ids: string[] = [];
    const groups: ScoreItem[][] = [];
    const index: Map<string, number> = new Map<string, number>();
    for (const c of courses) {
      const tid: string = c.termId === undefined ? '' : c.termId;
      if (tid.length === 0) {
        continue;
      }
      const at: number | undefined = index.get(tid);
      if (at === undefined) {
        index.set(tid, groups.length);
        ids.push(tid);
        groups.push([c]);
      } else {
        groups[at].push(c);
      }
    }
    return { ids: ids, groups: groups };
  }

  /** 同上，按学年分组 */
  private static groupByYear(courses: ScoreItem[]): TermGroups {
    const ids: string[] = [];
    const groups: ScoreItem[][] = [];
    const index: Map<string, number> = new Map<string, number>();
    for (const c of courses) {
      const tid: string = c.termId === undefined ? '' : c.termId;
      if (tid.length === 0) {
        continue;
      }
      const y: string = TermArchiveSection.yearOf(tid);
      const at: number | undefined = index.get(y);
      if (at === undefined) {
        index.set(y, groups.length);
        ids.push(y);
        groups.push([c]);
      } else {
        groups[at].push(c);
      }
    }
    return { ids: ids, groups: groups };
  }

  private static groupOf(g: TermGroups, id: string): ScoreItem[] {
    const at: number = g.ids.indexOf(id);
    return at >= 0 ? g.groups[at] : [];
  }

  /** 学期统计查表（GpaStat 结果按 termId 建索引，避免每行都线性扫一遍） */
  private static statOf(stats: TermStat[], termId: string): TermStat | null {
    for (const s of stats) {
      if (s.termId === termId) {
        return s;
      }
    }
    return null;
  }

  /**
   * 组装档案行 —— **异常绝不能把整块打成空**。
   *
   * 改前 `aboutToAppear` / `@Watch` 直接调真正的组装函数，内部一抛异常
   * （缓存格式变更、字段缺失、口径函数吃到 NaN）state 就停在 `[]`，
   * 卡片永远显示「还没有学期数据，先下拉刷新一次成绩」—— 但本机其实是有数据的，
   * 用户下拉刷新也没用（同样的输入，同样的异常）。
   * 现在异常降级为「只列学期清单」，至少让用户看到学期还在、只是分数没算出来。
   */
  private buildRows(): void {
    try {
      this.buildRowsInner();
    } catch (e) {
      LogStore.log('学期档案', '组装', '异常', LogStore.errorOf(e as Object));
      try {
        this.buildFallbackRows();
      } catch (e2) {
        LogStore.log('学期档案', '组装', '兜底失败', LogStore.errorOf(e2 as Object));
      }
    }
  }

  /** 极端兜底：只列学期清单，不碰任何成绩计算（总评/GPA 显示 --） */
  private buildFallbackRows(): void {
    const terms: TermInfo[] = JwApi.buildLocalTerms();
    const cur: string = AppState.term.id;
    const rows: TermRow[] = [];
    for (const t of terms) {
      if (cur.length > 0 && t.id > cur) {
        continue;
      }
      rows.push({
        termId: t.id,
        label: GpaStat.labelOf(t.id),
        overall: -1,
        gpa: 0,
        credit: 0,
        earnedCredit: 0,
        count: 0,
        courseCount: JwApi.loadCachedCourses(t.id).length,
        current: t.id === cur
      });
    }
    rows.sort((a: TermRow, b: TermRow) => a.termId < b.termId ? 1 : (a.termId > b.termId ? -1 : 0));
    const out: YearBlock[] = [];
    for (const r of rows) {
      const y: string = TermArchiveSection.yearOf(r.termId);
      let at: number = -1;
      for (let i: number = 0; i < out.length; i++) {
        if (out[i].year === y) {
          at = i;
          break;
        }
      }
      if (at < 0) {
        out.push({ year: y, overall: -1, gpa: 0, credit: 0, count: 0, terms: [r] });
      } else {
        out[at].terms.push(r);
      }
    }
    this.blocks = out;
  }

  private buildRowsInner(): void {
    const terms: TermInfo[] = JwApi.buildLocalTerms();
    // 走本地可用版本：总成绩缓存缺失时用学期成绩明细兜底，
    // 否则离线 / 口径升级后第一次打开，整块档案会只剩「暂无成绩」
    const og: OverallGrades | null = JwApi.loadOverallGradesLocal();
    const courses: ScoreItem[] = og !== null ? og.courses : [];
    let stats: TermStat[] = GpaStat.fromOverallCourses(courses);
    // 只有当前学期数据时补一个点（与学业页走势一致）
    if (stats.length < 2) {
      stats = GpaStat.merge(stats, GpaStat.fromTermScores(JwApi.loadCachedTermScores()));
    }
    const termGroups: TermGroups = TermArchiveSection.groupByTerm(courses);
    const yearGroups: TermGroups = TermArchiveSection.groupByYear(courses);

    // 学期全集：本地学期表 ∪ 有成绩的学期；倒序（最新在最上）
    const ids: string[] = [];
    for (const t of terms) {
      if (ids.indexOf(t.id) < 0) {
        ids.push(t.id);
      }
    }
    for (const s of stats) {
      if (ids.indexOf(s.termId) < 0) {
        ids.push(s.termId);
      }
    }
    for (const id of termGroups.ids) {
      if (ids.indexOf(id) < 0) {
        ids.push(id);
      }
    }
    ids.sort((a: string, b: string) => a < b ? 1 : (a > b ? -1 : 0));

    const cur: string = AppState.term.id;
    const rows: TermRow[] = [];
    for (const id of ids) {
      const stat: TermStat | null = TermArchiveSection.statOf(stats, id);
      const list: ScoreItem[] = TermArchiveSection.groupOf(termGroups, id);
      const parts = JwApi.officialScoreParts(list);
      // 未来的空学期不列：本地学期表会把入学年之后的学年一路排到"当前学年"，
      // 那些学期既没成绩也不可能在读（大三下、大四整年），列出来就是一串「-- / 暂无成绩」，
      // 把真正有内容的 4 个学期挤到下面。当前在读学期即使还没出分也保留（那是"正在上的课"）。
      // `cur` 为空（学期尚未确定）时一律不筛 —— 否则空字符串比较会把所有空学期都当成"未来"。
      if (cur.length > 0 && id > cur && list.length === 0) {
        continue;
      }
      const label: string = stat !== null && stat.termLabel.length > 0 ? stat.termLabel : GpaStat.labelOf(id);
      rows.push({
        termId: id,
        label: label.length > 0 ? label : id,
        overall: parts.score,
        gpa: stat !== null ? stat.gpa : 0,
        credit: stat !== null ? stat.credit : 0,
        earnedCredit: stat !== null ? stat.earnedCredit : 0,
        count: stat !== null ? stat.count : 0,
        courseCount: JwApi.loadCachedCourses(id).length,
        current: id === cur
      });
    }

    // 学年块：沿用学期倒序，同一学年自然相邻
    const out: YearBlock[] = [];
    let gpSum: number = 0;
    let crSum: number = 0;
    let cntSum: number = 0;
    for (const r of rows) {
      const y: string = TermArchiveSection.yearOf(r.termId);
      let at: number = -1;
      for (let i: number = 0; i < out.length; i++) {
        if (out[i].year === y) {
          at = i;
          break;
        }
      }
      if (at < 0) {
        // ⚠ 学年 GPA 必须**按学年内全部课程重新加权**，不能取 `yStat[0]`：
        //   GpaStat 是按 termId 分组的，一个学年会切出 2~3 个 TermStat，
        //   取第一个等于「学年 GPA = 第一学期的 GPA」，第 2 学期的成绩全被丢掉。
        const yCourses: ScoreItem[] = TermArchiveSection.groupOf(yearGroups, y);
        const yStat: TermStat[] = GpaStat.fromOverallCourses(yCourses);
        let yGp: number = 0;
        let yCr: number = 0;
        let yCnt: number = 0;
        for (const t of yStat) {
          if (t.credit > 0) {
            yGp += t.gpa * t.credit;
            yCr += t.credit;
          }
          yCnt += t.count;
        }
        out.push({
          year: y,
          overall: JwApi.officialScoreParts(yCourses).score,
          gpa: yCr > 0 ? Math.round((yGp / yCr) * 100) / 100 : 0,
          credit: Math.round(yCr * 10) / 10,
          count: yCnt,
          terms: [r]
        });
      } else {
        out[at].terms.push(r);
      }
      if (r.credit > 0) {
        gpSum += r.gpa * r.credit;
        crSum += r.credit;
        cntSum += r.count;
      }
    }

    this.blocks = out;
    this.overallGpa = crSum > 0 ? Math.round((gpSum / crSum) * 100) / 100 : 0;
    this.overallCredit = Math.round(crSum * 10) / 10;
    this.overallCount = cntSum;
    this.cumulativeOverall = JwApi.officialScoreParts(courses).score;

    let official: number = -1;
    if (og !== null && og.stats.officialOverall.length > 0) {
      const v: number = Number(og.stats.officialOverall);
      if (!Number.isNaN(v)) {
        official = v;
      }
    }
    this.officialOverall = official;
  }

  // ───────────────────────── 跳转 ─────────────────────────

  /** 提示统一走 Notify：时长/去重/语义与全站一致（见 common/Notify.ets） */
  private toast(msg: string): void {
    Notify.warn(this.getUIContext(), msg);
  }

  /**
   * 看某学期课表：先跳转再让课表页自己读缓存。
   * 没有缓存才在这里按需拉一次（历史学期接口仍可用），拉不到就明说，不伪造空课表。
   */
  private async openSchedule(row: TermRow): Promise<void> {
    if (this.fetching.length > 0) {
      return;
    }
    let n: number = row.courseCount;
    if (n === 0) {
      this.fetching = row.termId;
      try {
        const list: CourseItem[] = await JwApi.getCourses(row.termId);
        n = list.length;
      } catch (e) {
        n = 0;
        LogStore.log('学期档案', '取课表', '失败', LogStore.errorOf(e as Object));
      } finally {
        this.fetching = '';
      }
      if (n === 0) {
        this.toast(T('教务未提供该学期课表，可能已归档'));
        return;
      }
      this.buildRows();
    }
    // 交给课表页定位（pendingTermId + tick 是既有约定），再切到课表 tab
    AppState.pendingTermId = row.termId;
    AppStorage.setOrCreate<number>('pendingTermTick',
      (AppStorage.get<number>('pendingTermTick') ?? 0) + 1);
    if (this.popOnJump) {
      AppState.stack.pop();
    }
    AppStorage.setOrCreate<number>('switchTabRequest', 1);
  }

  /** 看该学期成绩明细：指定学期后进成绩页（不指定就会停在当前学期） */
  private openScore(row: TermRow): void {
    AppState.pendingScoreTermId = row.termId;
    AppState.stack.pushPath({ name: Const.ROUTE_SCORE });
  }

  // ───────────────────────── 排版辅助 ─────────────────────────

  /** 学年块每行几个：听父级传入的 cols（只有 ≥1200 全宽才会给 2），脏值回落 1 */
  private perRow(): number {
    return this.cols >= 2 ? 2 : 1;
  }

  /**
   * 把学年块切成「行的行」，供 ForEach 渲染（尾行不满时靠左排，不拉伸）。
   *
   * **同排等高的实现点**：同排两张卡的学期行数不同（2 个 vs 3 个）时短的一方矮一整行，
   * 底边相差 40~60vp，看起来「各学年没对齐」。这里把短的一方补 `count < 0` 的占位行，
   * 两边学期行数一致 ⇒ 内容高度一致 ⇒ 底边齐平。
   *
   * ⚠ 不靠布局等高（`cardFillParent` / `LayoutPolicy.matchParent`）：那条父链是
   *   「Flex 行 → Column(flexBasis 0) → 卡片」，Column 的高度由卡片撑开，
   *   而卡片又要 matchParent 父高 —— 循环约束，真机上解析成 0 高，整块卡片空白。
   */
  private blockRows(): YearBlock[][] {
    const out: YearBlock[][] = [];
    const n: number = this.perRow();
    for (let i: number = 0; i < this.blocks.length; i += n) {
      const row: YearBlock[] = [];
      let maxTerms: number = 0;
      for (let j: number = i; j < i + n && j < this.blocks.length; j++) {
        row.push(this.blocks[j]);
        if (this.blocks[j].terms.length > maxTerms) {
          maxTerms = this.blocks[j].terms.length;
        }
      }
      // 单列布局没有并排对象，不需要补齐（补了反而多出空行）
      if (row.length > 1 && maxTerms > 0) {
        const padded: YearBlock[] = [];
        for (const b of row) {
          if (b.terms.length >= maxTerms) {
            padded.push(b);
            continue;
          }
          const terms: TermRow[] = [];
          for (const t of b.terms) {
            terms.push(t);
          }
          for (let k: number = b.terms.length; k < maxTerms; k++) {
            terms.push(TermArchiveSection.padRow());
          }
          padded.push({
            year: b.year, overall: b.overall, gpa: b.gpa,
            credit: b.credit, count: b.count, terms: terms
          });
        }
        out.push(padded);
      } else {
        out.push(row);
      }
    }
    return out;
  }

  /** 占位学期行：`count < 0` 为标记，只用于同排等高，不承载任何数据 */
  private static padRow(): TermRow {
    return {
      termId: '', label: '', overall: -1, gpa: 0, credit: 0, earnedCredit: 0,
      count: -1, courseCount: -1, current: false
    };
  }

  /** 总评文案：无成绩给占位符，绝不显示 0（0 分与"没数据"是两回事） */
  private scoreText(v: number): string {
    return v > 0 ? v.toFixed(2) : '--';
  }

  private gpaText(v: number): string {
    return v > 0 ? v.toFixed(2) : '--';
  }

  /**
   * 学期总评相对学年总评的差值文案（`较学年 +1.03` / `较学年 -0.85`）。
   *
   * 三条边界：
   *   · 任一值无效（-1 或 0）→ 返回 ''，调用方回落到「学期总评」标签，**不编数**；
   *   · 差值为 0 或 |diff| < 0.01 → 显示 `与学年持平`（写 +0.00 会让这行看起来是故障）；
   *   · 只保留两位小数，与总评的展示精度一致，避免出现「+1.0299999」。
   */
  private deltaText(v: number, base: number): string {
    if (v <= 0 || base <= 0) {
      return '';
    }
    const diff: number = Math.round((v - base) * 100) / 100;
    if (Math.abs(diff) < 0.01) {
      return T('与学年持平');
    }
    return `${T('较学年')} ${diff > 0 ? '+' : '-'}${Math.abs(diff).toFixed(2)}`;
  }

  /** 差值色调：高于学年用成功色、低于用中性灰 —— 低几分不代表"差"，不该标红 */
  private deltaTone(v: number, base: number): ResourceColor {
    if (v <= 0 || base <= 0) {
      return GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'));
    }
    return v - base >= 0.01
      ? $r('app.color.state_success')
      : GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'));
  }

  /**
   * 累计总评与官方体检单的对账文案。
   *
   * 本校实测自算 86.74 / 官方 86.72，差 0.02 属舍入与学校内部精度的差异，属正常；
   * 所以 ≤0.1 时写「相差 x.xx」而不是「口径一致」—— 写"一致"会让人以为两个数应该完全相等，
   * 一旦换账号差到 0.05 就会来问"为什么不一致"。>0.1 时列出两个值并用橙色，才是真异常。
   */
  private officialHint(): string {
    if (this.officialOverall <= 0) {
      return '';
    }
    if (this.cumulativeOverall <= 0) {
      return `${T('官方体检单')} ${this.officialOverall.toFixed(2)}`;
    }
    const diff: number = Math.abs(this.cumulativeOverall - this.officialOverall);
    if (diff <= 0.1) {
      return `${T('官方体检单')} ${this.officialOverall.toFixed(2)} · ${T('相差')} ${diff.toFixed(2)}（${T('属正常舍入')}）`;
    }
    return `${T('官方体检单')} ${this.officialOverall.toFixed(2)} · ${T('本机值')} ${this.cumulativeOverall.toFixed(2)}`;
  }

  // ───────────────────────── 视图 ─────────────────────────

  @Builder
  sectionHead() {
    Row() {
      Text(T('学期档案'))
        .fontSize(16)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
        .fontColor($r('app.color.text_primary'))
      Blank()
      Text(`${this.blocks.length} ${T('个学年')} · ${this.totalTerms()} ${T('个学期')}`)
        .fontSize(11)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .maxLines(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ bottom: 10 })
  }

  private totalTerms(): number {
    let n: number = 0;
    for (const b of this.blocks) {
      n += b.terms.length;
    }
    return n;
  }

  /**
   * 累计卡：主指标（累计学业总评）+ 三个次指标（GPA / 学分 / 门数）。
   *
   * 为什么分两行而不是四格横排：`累计GPA`、`Cumulative GPA` 这类标签宽度差异极大，
   * 横排时英文/德文会把主指标的大数字挤出卡片（Row 子组件 flexShrink 默认 0，不会自动让位）。
   * 拆成「主指标占满一行 + 次指标三等分」后，任何语种都只在自己的格子里换行。
   */
  @Builder
  summaryCard() {
    MaterialCard({
      cardRadius: 16,
      cardPadding: 16,
      // 实底卡片：与学业页其余卡片同一口径（见 GlassMaterial.homeCardBgKeep）
      cardBg: GlassMaterial.homeCardBgKeep($r('app.color.bg_card')),
      cardBgKeep: true,
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardMargin: { bottom: 10 }
    }) {
      Column() {
        // 主指标：累计学业总评（本机口径）
        Row() {
          Row() {
            Text(this.scoreText(this.cumulativeOverall))
              .fontSize(30)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
              .fontColor(Theme.colorOf(this.themeColor))
              .maxLines(1)
            Text(T('分'))
              .fontSize(12)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
              .margin({ left: 3, bottom: 3 })
              .maxLines(1)
          }
          .alignItems(VerticalAlign.Bottom)

          Text(T('累计学业总评'))
            .fontSize(11)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ left: 8, bottom: 4 })
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)

        // 次指标：三等分
        Row() {
          this.summaryCell(this.gpaText(this.overallGpa), T('累计GPA'))
          Column()
            .width(1)
            .height(24)
            .backgroundColor($r('app.color.divider'))
          this.summaryCell(this.overallCredit > 0 ? `${this.overallCredit}` : '--', T('累计学分'))
          Column()
            .width(1)
            .height(24)
            .backgroundColor($r('app.color.divider'))
          this.summaryCell(this.overallCount > 0 ? `${this.overallCount}` : '--', T('门课'))
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 12 })

        if (this.officialHint().length > 0) {
          Text(this.officialHint())
            .fontSize(10)
            .lineHeight(15)
            .fontColor(this.officialDiffers()
              ? $r('app.color.accent_orange')
              : $r('app.color.state_success'))
            .width('100%')
            .maxLines(2)
            .margin({ top: 10 })
        }

        Text(T('学年 / 学期总评均按「必修课学分加权（不含任选课）」计算，等级制按 优秀95 / 合格75 折算；与顶部总览同一口径。'))
          .fontSize(10)
          .lineHeight(15)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .width('100%')
          .maxLines(3)
          .margin({ top: 4 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  /** 本机累计总评与官方体检单差超过 0.1 分 → 用橙色提示，避免用户以为算错 */
  private officialDiffers(): boolean {
    if (this.officialOverall <= 0 || this.cumulativeOverall <= 0) {
      return false;
    }
    return Math.abs(this.cumulativeOverall - this.officialOverall) > 0.1;
  }

  /** 累计卡的次指标格（值 + 标签，等分一列） */
  @Builder
  summaryCell(value: string, label: string) {
    Column() {
      Text(value)
        .fontSize(17)
        .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
        .fontColor($r('app.color.text_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(label)
        .fontSize(10)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 2 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  /** 学年块：块头（学年总评）+ 其下各学期 */
  @Builder
  yearCard(b: YearBlock) {
    MaterialCard({
      cardRadius: 16,
      cardPadding: 14,
      // 实底卡片：与学业页其余卡片同一口径（见 GlassMaterial.homeCardBgKeep）
      cardBg: GlassMaterial.homeCardBgKeep($r('app.color.bg_card')),
      cardBgKeep: true,
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      // ⚠ 不再用 `cardFillParent`（= 高度 matchParent）做等高。
      //   它的父链是「Flex 行 → Column(flexBasis 0) → 本卡」，而 Column 的高度又由本卡撑开：
      //   子要匹配父、父由子决定 —— 这是循环约束，真机上会解析成 0 高，
      //   整块「学期档案」变成一条空白（用户看到的就是"不显示数据"）。
      //   等高改由数据层保证：`blockRows()` 把同一行两张卡的学期行数补齐到等长，
      //   两边内容行数一致，高度自然相等，底边齐平 —— 不依赖任何布局策略。
      cardMargin: { bottom: 10 }
    }) {
      Column() {
        // ── 块头：学年 + 学年总评 ──
        Row() {
          Column() {
            Row() {
              Text(b.year)
                .fontSize(14)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
              Text(T('学年'))
                .fontSize(10)
                .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                .margin({ left: 4 })
                .maxLines(1)
            }
            .alignItems(VerticalAlign.Center)

            Text(b.count > 0
              ? `GPA ${this.gpaText(b.gpa)} · ${b.credit} ${T('学分')} · ${b.count} ${T('门课')}`
              : T('该学年暂无成绩'))
              .fontSize(10)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 3 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Column() {
            Text(this.scoreText(b.overall))
              .fontSize(19)
              .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
              .fontColor(b.overall > 0 ? Theme.colorOf(this.themeColor) : $r('app.color.text_tertiary'))
              .maxLines(1)
            Text(T('学年总评'))
              .fontSize(9)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
              .margin({ top: 1 })
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.End)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ left: 10, right: 10, top: 9, bottom: 9 })
        .borderRadius(10)
        .backgroundColor($r('app.color.bg_chip'))

        // ── 学期行 ──
        // 左侧一道 1.5vp 导轨 + 内缩：让「学期」在视觉上明显是「学年」的下级，
        // 否则块头（深底）与学期行（透明）看起来是同一层的并列条目，
        // 用户会误以为「2024-2025 学年总评」和「第1学期」是两个平行学期。
        Column() {
          ForEach(b.terms, (r: TermRow, idx: number) => {
            this.termRow(r, b.overall)
          // 键里带上数值：`@Builder` 的值参数不参与响应式依赖，若键只写 termId，
          // 刷新后学期总评变了但键没变 → 整行不重建，用户看到的是旧数字。
          // ⚠ 必须加 idx：占位行的 termId 是空串，同一张卡里可能补好几行，
          //   只用 termId 会撞 key（ArkUI 同一父下重复 key 会丢节点/错位）。
          }, (r: TermRow, idx: number) => `t_${idx}_${r.termId}_${r.overall}_${r.count}_${r.credit}`)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .border({ width: { left: 1.5 }, color: { left: $r('app.color.divider') } })
        .padding({ left: 10 })
        .margin({ left: 6, top: 2 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  /**
   * 学期行：学期总评 + 与学年总评的差值 + GPA/学分/门数；点开可去课表 / 成绩。
   *
   * @param yearOverall 所属学年的总评，用于算「较学年 ±x.xx」——
   *   用户真正想知道的是"这个学期比整体好还是差"，只给两个孤立数字还得自己减。
   *   学年总评为 -1 时不显示（不拿 0 或均值顶替，那等于编数）。
   */
  @Builder
  termRow(r: TermRow, yearOverall: number) {
    if (r.count < 0) {
      // 占位行：只为把同排两张卡的学期行数补齐（见 blockRows），无内容、不可点、不读屏。
      // 结构与真行逐层对齐（13fp 标题行 + 10fp 副行 + 上下 10vp 内边距），
      // 少一层或字号不同都会让"补齐"变成"补了仍不等高"。
      Column() {
        Text('\u00A0')
          .fontSize(13)
          .maxLines(1)
        Text('\u00A0')
          .fontSize(10)
          .maxLines(1)
          .margin({ top: 3 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ top: 10, bottom: 10 })
      .opacity(0)
      .accessibilityLevel('no')
    } else {
      Column() {
      Row() {
        // 学期名 + 状态
        Column() {
          Row() {
            Text(r.label)
              .fontSize(13)
              .fontColor($r('app.color.text_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (r.current) {
              Text(T('在读'))
                .fontSize(9)
                .fontColor($r('app.color.brand_on'))
                .backgroundColor(Theme.colorOf(this.themeColor))
                .borderRadius(4)
                .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                .margin({ left: 6 })
                .maxLines(1)
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Text(r.count > 0
            ? `GPA ${this.gpaText(r.gpa)} · ${r.credit} ${T('学分')} · ${r.count} ${T('门课')}`
            : T('暂无成绩'))
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .width('100%')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 3 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        // 学期总评：本行主角，字号高于其他数字
        Column() {
          Text(this.scoreText(r.overall))
            .fontSize(16)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
            .fontColor(r.overall > 0 ? $r('app.color.text_primary') : $r('app.color.text_tertiary'))
            .maxLines(1)
          // 与学年总评的差值：一眼看出这一学期是高于还是低于学年整体。
          // 不显示绝对差值时，两个并列数字（学年 86.74 / 学期 84.67）还得用户自己减。
          if (this.deltaText(r.overall, yearOverall).length > 0) {
            Text(this.deltaText(r.overall, yearOverall))
              .fontSize(9)
              .fontColor(this.deltaTone(r.overall, yearOverall))
              .margin({ top: 1 })
              .maxLines(1)
          } else {
            Text(T('学期总评'))
              .fontSize(9)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
              .margin({ top: 1 })
              .maxLines(1)
          }
        }
        .alignItems(HorizontalAlign.End)
        .margin({ left: 10 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 展开：课表 / 成绩两个去处
      if (this.expanded === r.termId) {
        Divider()
          .color($r('app.color.divider'))
          .opacity(0.5)
          .margin({ top: 10, bottom: 8 })

        Row() {
          Text(this.fetching === r.termId
            ? T('正在获取课表…')
            : (r.courseCount > 0 ? T('查看该学期课表') : T('获取该学期课表')))
            .fontSize(12)
            .fontColor(Theme.colorOf(this.themeColor))
            .layoutWeight(1)
            .maxLines(1)
            .onClick(() => {
              this.openSchedule(r);
            })
          Text(T('查看该学期成绩'))
            .fontSize(12)
            .fontColor(Theme.colorOf(this.themeColor))
            .maxLines(1)
            .onClick(() => {
              this.openScore(r);
            })
        }
        .width('100%')

        Text(r.earnedCredit > 0
          ? `${T('已获得学分')} ${r.earnedCredit} · ${T('未通过')} ${Math.max(0, Math.round((r.credit - r.earnedCredit) * 10) / 10)}`
          : '')
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .width('100%')
          .maxLines(1)
          .margin({ top: 8 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 10, bottom: 10 })
    .onClick(() => {
      this.expanded = this.expanded === r.termId ? '' : r.termId;
    })
    }
  }

  build() {
    Column() {
      this.sectionHead()
      if (this.blocks.length === 0) {
        // 空态文案跟着"能不能刷新"走：离线时说"下拉刷新"等于教用户做无用功
        Text(this.netOnline
          ? T('还没有学期数据，先下拉刷新一次成绩')
          : T('离线 · 本机还没有同步过成绩数据，联网后再试'))
          .fontSize(12)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
          .width('100%')
          .padding({ top: 12, bottom: 12 })
      } else {
        this.summaryCard()
        ForEach(this.blockRows(), (row: YearBlock[], rowIdx: number) => {
          // 等高靠**数据层**：`blockRows()` 已经把同排两张卡的学期行补齐到等长
          // （短的补占位行），两边内容行数一致，底边自然齐平。
          // ⚠ 不用 Flex + ItemAlign.Stretch + cardFillParent：那条链是
          //   「Flex → Column(flexBasis 0) → 卡片(matchParent)」，Column 高度由卡片撑开，
          //   卡片又要匹配父高 —— 循环约束，真机会解析成 0 高，整块卡片变空白。
          // ⚠ 也不用 Flex + flexBasis(0)：Row + layoutWeight 已经严格等分主轴宽度，
          //   少一层容器就少一个"父高由子撑开"的环节。
          Row() {
            ForEach(row, (b: YearBlock, colIdx: number) => {
              Column() {
                this.yearCard(b)
              }
              .layoutWeight(1)
              .constraintSize({ minWidth: 0 })
              .margin({ left: colIdx > 0 ? 10 : 0 })
            }, (b: YearBlock) => `yb_${b.year}`)
            // 尾行不满（学年数为奇数）时补一个等宽占位：
            // 不补的话最后一张卡会被拉成整行宽，与上面几张半宽卡对不齐。
            if (row.length < this.perRow()) {
              Column()
                .layoutWeight(1)
                .margin({ left: 10 })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .margin({ bottom: 10 })
        }, (row: YearBlock[], rowIdx: number) => `ybrow_${rowIdx}_${row.length}`)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: this.headGap() })
  }

  /** 与所属页面一致的间距档：矮屏 10 / 常规 14 / 大屏 16 */
  private headGap(): number {
    if (this.uiDensity === 'compact') {
      return 10;
    }
    return this.uiDensity === 'roomy' ? 16 : 14;
  }
}

/** 分组结果：id 数组 + 与之一一对应的成绩组（避免遍历 Map.values） */
interface TermGroups {
  ids: string[];
  groups: ScoreItem[][];
}