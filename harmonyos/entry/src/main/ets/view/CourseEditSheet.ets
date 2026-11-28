/**
 * 课程编辑面板 —— 仿 WakeUp 的两段式：**课程基础信息** + **时间段**
 *
 * 为什么这么分：
 *   一门课天然有「共有信息」（名称、颜色、备注）和「每个时间段自己的信息」
 *   （星期 / 节次 / 教师 / 地点 / 周次）。以前只能整门课一起改或只能改当前这一周，
 *   中间的「本次 / 本次及以后」无从表达，改周次更是完全做不到。
 *
 * 作用范围三档（保存时决定写哪种记录）：
 *   全部        → week=0 覆盖，作用于所有周；基础信息同时广播给同课的其他时间段
 *   本次        → week=当前周，只影响这一格
 *   本次及以后  → week=当前周 + weekEnd=学期末，从这一周起一直生效
 *
 * 写入策略：**绝不写 KEY_COURSES**（教务刷新会整份覆盖），只写覆盖层；
 *   新建的课写 LocalCourse，与教务数据完全隔离。
 */
import { CourseItem } from '../model/Models';
import { EMPTY_COURSE } from '../model/Empty';
import { CourseEditPatch, CourseOverlay, CourseOverride, OVR_EDIT } from '../common/CourseOverlay';
import { LocalCourse } from '../common/LocalCourse';
import { GlassMaterial } from '../common/GlassMaterial';
import { T } from '../common/I18n';
import { AppState } from '../common/AppState';

/** 星期 1-7（ForEach 的数据源必须是变量，不能写数组字面量） */
const WEEKDAYS: number[] = [1, 2, 3, 4, 5, 6, 7];
/** 作用范围：0 全部 / 1 本次 / 2 本次及以后 */
const SCOPE_ALL: number = 0;
const SCOPE_ONE: number = 1;
const SCOPE_FROM: number = 2;
/** 单双周：0 每周 / 1 单周 / 2 双周 */
const PARITY_ALL: number = 0;
const PARITY_ODD: number = 1;
const PARITY_EVEN: number = 2;
/** 编辑面板的取色板（与详情面板的三套 20 色错开，避免两个入口的观感打架） */
const EDIT_COLORS: string[] = ['#5B8FF9', '#61DDAA', '#65789B', '#F6BD16', '#7262FD', '#78D3F8',
  '#9661BC', '#F6903D', '#008685', '#F08BB4', '#E8684A', '#6DC8EC'];

@Component
export struct CourseEditSheet {
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;

  /** 编辑目标（原始条目，已剥掉 #ov 后缀；create 模式下为空） */
  course: CourseItem = EMPTY_COURSE;
  /** 同一门课的全部时间段（含当前这一条） */
  siblings: CourseItem[] = [];
  termId: string = '';
  /** 当前显示周：作为「本次」「本次及以后」的锚点 */
  @Prop week: number = 1;
  @Prop totalWeeks: number = 16;
  /** 'edit' | 'create' */
  @Prop mode: string = 'edit';
  /** 进入时的默认范围：0 全部 / 1 本次 */
  @Prop initScope: number = 0;
  /** create 模式预填（点空白格时带上星期与节次） */
  @Prop initWeekday: number = 1;
  @Prop initSection: number = 1;
  /** 课程名 → 自定义色（只读一次做镜像） */
  customColors: Record<string, string> = {};

  onClose: () => void = () => {
  };
  onSaved: () => void = () => {
  };
  /** 颜色变更：oldName 与 newName 不同表示改名，父组件负责把旧色的键迁过去 */
  onColorChange: (oldName: string, newName: string, hex: string) => void = () => {
  };

  @State creating: boolean = false;
  @State scope: number = SCOPE_ALL;
  /** 当前正在编辑的那一段（切换时间段时跟着变，保存/删除都必须以它为目标） */
  @State activeItem: CourseItem = EMPTY_COURSE;
  @State activeId: string = '';
  @State rows: CourseItem[] = [];

  /**
   * 课程改动落地后的统一出口。
   *
   * 只调 onSaved() 时，宿主（课程表）会自己重画，但首页、今日课表页、桌面卡片全是 Tabs 保活的，
   * 不重跑 aboutToAppear → 用户改完课回到首页，今日课程还是改前的样子。
   * 所以先广播一次 DATA_COURSE，再通知宿主。
   */
  private saved(): void {
    AppState.notifyDataChanged(AppState.DATA_COURSE);
    this.onSaved();
  }

  @State name: string = '';
  @State teacher: string = '';
  @State location: string = '';
  @State weekday: number = 1;
  @State sectionText: string = '';
  @State weekStartText: string = '1';
  @State weekEndText: string = '16';
  @State parity: number = PARITY_ALL;
  @State note: string = '';
  @State color: string = '';
  /** 这一节停课（仅范围 != 全部时可见） */
  @State cancelThis: boolean = false;
  @State saving: boolean = false;
  /** 已有整门课级改动（显示「恢复原样」） */
  @State dirty: boolean = false;

  aboutToAppear(): void {
    this.creating = this.mode === 'create';
    if (this.creating) {
      this.scope = SCOPE_ALL;
      this.weekday = this.initWeekday >= 1 && this.initWeekday <= 7 ? this.initWeekday : 1;
      const s0: number = this.initSection >= 1 ? this.initSection : 1;
      this.sectionText = `${s0}-${s0 + 1}`;
      this.weekStartText = `${this.week}`;
      this.weekEndText = `${this.week}`;
      this.parity = PARITY_ALL;
      this.rows = [];
      return;
    }
    this.scope = this.initScope === SCOPE_ONE ? SCOPE_ONE : SCOPE_ALL;
    this.rows = this.siblings.length > 0 ? this.siblings.slice() : [this.course];
    this.fillFrom(this.course);
    // 回填已有的整门课级改动（再次进入看到的是当前生效值，而不是教务原值）
    const co: CourseOverride | null = CourseOverlay.findCourseLevel(this.termId, this.course);
    this.dirty = co !== null;
    if (co !== null && co.type === OVR_EDIT) {
      this.note = co.note;
    }
    const c: string | undefined = this.customColors[this.course.name];
    this.color = c === undefined ? '' : c;
  }

  // ══════════ 数据 ══════════

  private weekdayLabel(d: number): string {
    const names: string[] = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    const idx: number = d - 1;
    return idx >= 0 && idx < names.length ? T(names[idx]) : `${d}`;
  }

  private placeable(): boolean {
    return this.creating || !this.course.noSchedule;
  }

  /** 用某个时间段回填表单（名称/颜色/备注属于基础信息，不随时间段切换而变） */
  private fillFrom(c: CourseItem): void {
    this.activeId = c.id;
    this.activeItem = c;
    this.teacher = c.teacher;
    this.location = c.location;
    this.weekday = c.weekday >= 1 && c.weekday <= 7 ? c.weekday : 1;
    this.sectionText = `${c.startSection}-${c.endSection}`;
    const ws: number[] = c.weeks.slice();
    ws.sort((a: number, b: number) => a - b);
    this.weekStartText = ws.length > 0 ? `${ws[0]}` : '1';
    this.weekEndText = ws.length > 0 ? `${ws[ws.length - 1]}` : `${this.totalWeeks}`;
    let odd: boolean = ws.length > 1;
    let even: boolean = ws.length > 1;
    for (let i = 0; i < ws.length; i++) {
      if (ws[i] % 2 === 0) {
        odd = false;
      } else {
        even = false;
      }
    }
    this.parity = odd ? PARITY_ODD : (even ? PARITY_EVEN : PARITY_ALL);
  }

  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({ message: msg, duration: 1800 });
  }

  /** 节次文本 → [start, end]；非法返回空数组 */
  private parseSection(): number[] {
    const m: RegExpMatchArray | null = this.sectionText.match(/(\d+)\s*-\s*(\d+)/);
    if (m !== null) {
      const a: number = Number(m[1]);
      const b: number = Number(m[2]);
      return a >= 1 && b >= a ? [a, b] : [];
    }
    const single: RegExpMatchArray | null = this.sectionText.match(/(\d+)/);
    if (single !== null) {
      const a: number = Number(single[1]);
      if (a >= 1) {
        return [a, a];
      }
    }
    return [];
  }

  /** 起止周 + 单双周 → 周次数组；非法返回空数组 */
  private buildWeeks(): number[] {
    const a: number = Math.floor(Number(this.weekStartText.trim()));
    const b: number = Math.floor(Number(this.weekEndText.trim()));
    if (!(a >= 1) || !(b >= a)) {
      return [];
    }
    const max: number = this.totalWeeks > 0 ? this.totalWeeks : b;
    const top: number = b > max ? max : b;
    const out: number[] = [];
    for (let w = a; w <= top; w++) {
      if (this.parity === PARITY_ODD && w % 2 === 0) {
        continue;
      }
      if (this.parity === PARITY_EVEN && w % 2 === 1) {
        continue;
      }
      out.push(w);
    }
    return out;
  }

  /** 两组周次是否完全相同（用于「没动过周次就不要写」） */
  private sameWeeks(a: number[], b: number[]): boolean {
    if (a.length !== b.length || a.length === 0) {
      return a.length === b.length;
    }
    for (let i = 0; i < a.length; i++) {
      if (b.indexOf(a[i]) < 0) {
        return false;
      }
    }
    return true;
  }

  /** 基础信息补丁：只带名称与备注，其余字段一律「不改」 */
  private basicPatch(nm: string, src: CourseItem): CourseEditPatch {
    return {
      name: nm,
      teacher: src.teacher,
      location: src.location,
      weekday: 0,
      startSection: 0,
      endSection: 0,
      weeks: [],
      replaceAll: false,
      note: this.note
    };
  }

  // ══════════ 保存 ══════════

  private save(): void {
    if (this.saving) {
      return;
    }
    const nm: string = this.name.trim();
    if (nm.length === 0) {
      this.toast(T('请输入课程名'));
      return;
    }
    const sec: number[] = this.parseSection();
    if (sec.length !== 2) {
      this.toast(T('节次格式如 3-4'));
      return;
    }
    if (this.creating) {
      this.saveCreate(nm, sec);
      return;
    }

    // 周次只在范围=全部时可改；没动过就不写，免得把「1-8,10-16」这种断档抹平成连续的
    const base: CourseItem = this.activeItem.id.length > 0 ? this.activeItem : this.course;
    const built: number[] = this.buildWeeks();
    let weeks: number[] = [];
    if (this.scope === SCOPE_ALL) {
      if (built.length === 0) {
        this.toast(T('周次格式如 1-16'));
        return;
      }
      weeks = this.sameWeeks(built, base.weeks) ? [] : built;
    }

    const patch: CourseEditPatch = {
      name: nm,
      teacher: this.teacher.trim(),
      location: this.location.trim(),
      weekday: this.placeable() ? this.weekday : 0,
      startSection: this.placeable() ? sec[0] : 0,
      endSection: this.placeable() ? sec[1] : 0,
      weeks: weeks,
      replaceAll: true,
      note: this.note
    };

    this.saving = true;
    const oldName: string = base.name;
    const endWeek: number = this.scope === SCOPE_FROM ? this.totalWeeks : 0;

    if (this.scope === SCOPE_ALL) {
      // 基础信息广播到同课的其他时间段（只改名称与备注，位置/教师保持各自的值）
      for (let i = 0; i < this.rows.length; i++) {
        const s: CourseItem = this.rows[i];
        if (s.id !== base.id && s.name !== nm) {
          CourseOverlay.editCourse(this.termId, s, this.basicPatch(nm, s));
        }
      }
      CourseOverlay.editCourse(this.termId, base, patch);
    } else if (this.cancelThis) {
      CourseOverlay.cancelOccurrence(this.termId, base, this.week, endWeek);
    } else {
      CourseOverlay.editOccurrence(this.termId, base, this.week, endWeek, patch);
    }
    this.saving = false;
    this.applyColor(oldName, nm);
    this.saved();
  }

  private saveCreate(nm: string, sec: number[]): void {
    const weeks: number[] = this.buildWeeks();
    if (weeks.length === 0) {
      this.toast(T('周次格式如 1-16'));
      return;
    }
    this.saving = true;
    const c: CourseItem = {
      id: LocalCourse.newId(),
      name: nm,
      teacher: this.teacher.trim(),
      location: this.location.trim(),
      weekday: this.weekday,
      startSection: sec[0],
      endSection: sec[1],
      weeks: weeks,
      weeksText: LocalCourse.weeksText(weeks),
      courseType: T('自定义'),
      credit: 0,
      colorIndex: 0,
      noSchedule: false
    };
    LocalCourse.add(this.termId, c);
    this.saving = false;
    this.applyColor('', nm);
    this.saved();
  }

  /** 改名后把旧名字的颜色键迁到新名字（颜色表以课程名为键，不迁就丢色） */
  private applyColor(oldName: string, newName: string): void {
    if (oldName === newName) {
      return;
    }
    this.onColorChange(oldName, newName, this.color);
  }

  /** 恢复教务原样 */
  private restore(): void {
    const base: CourseItem = this.activeItem.id.length > 0 ? this.activeItem : this.course;
    if (this.scope === SCOPE_ALL) {
      CourseOverlay.removeCourseLevel(this.termId, base);
    } else {
      CourseOverlay.removeFor(this.termId, base, this.week);
    }
    this.dirty = false;
    this.fillFrom(base);
    this.note = '';
    this.cancelThis = false;
    this.toast(T('已恢复原样'));
    this.saved();
  }

  /** 删除（整门课 / 这一段） */
  private confirmDelete(): void {
    const whole: boolean = this.scope === SCOPE_ALL;
    const msg: string = whole
      ? `${T('将从课表、课前提醒与桌面卡片中移除《')}${this.course.name}${T('》，教务数据不会被改动，可随时在「课程表设置 → 本地改动」里恢复。')}`
      : `${T('只取消第')}${this.week}${T('周的这一节，其余周不受影响，可在「课程表设置 → 本地改动」里恢复。')}`;
    this.getUIContext().getPromptAction().showDialog({
      title: whole ? T('删除这门课') : T('取消这一节'),
      message: msg,
      buttons: [
        { text: T('删除'), color: '#F0524D' },
        { text: T('取消'), color: $r('app.color.text_secondary') }
      ]
    }).then((res) => {
      if (res.index === 0) {
        if (this.creating) {
          this.onClose();
          return;
        }
        const base: CourseItem = this.activeItem.id.length > 0 ? this.activeItem : this.course;
        if (whole) {
          CourseOverlay.hideCourse(this.termId, base);
        } else {
          CourseOverlay.cancelOccurrence(this.termId, base, this.week, 0);
        }
        this.saved();
      }
    });
  }

  /** 「＋ 添加时间段」：把已填的基础信息带到新建模式，改完时间单独存成本地课程 */
  private toCreate(): void {
    this.creating = true;
    this.scope = SCOPE_ALL;
    this.cancelThis = false;
    this.sectionText = '';
    this.weekStartText = `${this.week}`;
    this.weekEndText = `${this.totalWeeks}`;
    this.parity = PARITY_ALL;
  }

  // ══════════ 视图 ══════════

  @Builder
  fieldLabel(text: string) {
    Text(text)
      .fontSize(12)
      .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
      .width('100%')
      .margin({ top: 14, bottom: 6 })
  }

  @Builder
  hint(text: string) {
    Text(text)
      .fontSize(11)
      .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
      .width('100%')
      .margin({ top: 4 })
  }

  // 选中态相关的区块一律**不带参数**写死在这里：
  // @Builder 按值传参时 ArkUI 不会因参数变化重新执行，选中高亮会「点了不动」。

  @Builder
  scopeRow() {
    Row() {
      Text(T('全部'))
        .fontSize(12)
        .fontColor(this.scope === SCOPE_ALL ? $r('app.color.brand_on') : $r('app.color.text_secondary'))
        .backgroundColor(this.scope === SCOPE_ALL ? $r('app.color.brand') : $r('app.color.bg_chip'))
        .borderRadius(8)
        .padding({ top: 7, bottom: 7 })
        .margin({ right: 6 })
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.scope = SCOPE_ALL;
        })
      Text(`${T('本次')}·${this.week}${T('周')}`)
        .fontSize(12)
        .fontColor(this.scope === SCOPE_ONE ? $r('app.color.brand_on') : $r('app.color.text_secondary'))
        .backgroundColor(this.scope === SCOPE_ONE ? $r('app.color.brand') : $r('app.color.bg_chip'))
        .borderRadius(8)
        .padding({ top: 7, bottom: 7 })
        .margin({ right: 6 })
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.scope = SCOPE_ONE;
        })
      Text(T('本次及以后'))
        .fontSize(12)
        .fontColor(this.scope === SCOPE_FROM ? $r('app.color.brand_on') : $r('app.color.text_secondary'))
        .backgroundColor(this.scope === SCOPE_FROM ? $r('app.color.brand') : $r('app.color.bg_chip'))
        .borderRadius(8)
        .padding({ top: 7, bottom: 7 })
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.scope = SCOPE_FROM;
        })
    }
    .width('100%')
  }

  @Builder
  colorRow() {
    Column() {
      Flex({ wrap: FlexWrap.Wrap }) {
        // 「默认」：清掉自定义色，回到按课程名自动取色
        Column() {
          Text(T('默认'))
            .fontSize(10)
            .fontColor($r('app.color.text_secondary'))
        }
        .width(34)
        .height(34)
        .borderRadius(17)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.bg_chip'))
        .border({
          width: this.color.length === 0 ? 3 : 1,
          color: this.color.length === 0 ? $r('app.color.brand') : '#CCCCCC'
        })
        .margin({ right: 12, top: 8 })
        .onClick(() => {
          this.color = '';
          // 新建时还没有课程名，颜色留到保存时随名字一起写
          if (!this.creating) {
            this.onColorChange(this.course.name, this.course.name, '');
          }
        })

        ForEach(EDIT_COLORS, (p: string) => {
          Column()
            .width(34)
            .height(34)
            .borderRadius(17)
            .backgroundColor(p)
            .border({
              width: p === this.color ? 3 : 1,
              color: p === this.color ? $r('app.color.brand') : '#CCCCCC'
            })
            .margin({ right: 12, top: 8 })
            .onClick(() => {
              this.color = p;
              if (!this.creating) {
                this.onColorChange(this.course.name, this.course.name, p);
              }
            })
        }, (p: string) => p)
      }
      .width('100%')
    }
    .width('100%')
  }

  @Builder
  weekRow() {
    Row() {
      TextInput({ text: $$this.weekStartText, placeholder: T('起始周') })
        .fontSize(14)
        .height(44)
        .layoutWeight(1)
        .borderRadius(10)
        .backgroundColor($r('app.color.bg_chip'))
        .type(InputType.Number)
      Text('—')
        .fontSize(13)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ left: 8, right: 8 })
      TextInput({ text: $$this.weekEndText, placeholder: T('结束周') })
        .fontSize(14)
        .height(44)
        .layoutWeight(1)
        .borderRadius(10)
        .backgroundColor($r('app.color.bg_chip'))
        .type(InputType.Number)
    }
    .width('100%')

    Row() {
      Text(T('每周'))
        .fontSize(12)
        .fontColor(this.parity === PARITY_ALL ? $r('app.color.brand_on') : $r('app.color.text_secondary'))
        .backgroundColor(this.parity === PARITY_ALL ? $r('app.color.brand') : $r('app.color.bg_chip'))
        .borderRadius(8)
        .padding({ top: 7, bottom: 7 })
        .margin({ right: 6 })
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.parity = PARITY_ALL;
        })
      Text(T('单周'))
        .fontSize(12)
        .fontColor(this.parity === PARITY_ODD ? $r('app.color.brand_on') : $r('app.color.text_secondary'))
        .backgroundColor(this.parity === PARITY_ODD ? $r('app.color.brand') : $r('app.color.bg_chip'))
        .borderRadius(8)
        .padding({ top: 7, bottom: 7 })
        .margin({ right: 6 })
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.parity = PARITY_ODD;
        })
      Text(T('双周'))
        .fontSize(12)
        .fontColor(this.parity === PARITY_EVEN ? $r('app.color.brand_on') : $r('app.color.text_secondary'))
        .backgroundColor(this.parity === PARITY_EVEN ? $r('app.color.brand') : $r('app.color.bg_chip'))
        .borderRadius(8)
        .padding({ top: 7, bottom: 7 })
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.parity = PARITY_EVEN;
        })
    }
    .width('100%')
    .margin({ top: 8 })
  }

  build() {
    Column() {
      Text(this.creating
        ? T('新建的课只存在本机，不影响教务课表')
        : T('基础信息对这门课的所有时间段生效；时间与地点只改当前这一段'))
        .fontSize(11)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .width('100%')
        .margin({ top: 2, bottom: 2 })

      Scroll() {
        Column() {
          // ── 作用范围 ──
          if (!this.creating) {
            this.fieldLabel(T('作用范围'))
            this.scopeRow()
            this.hint(this.scope === SCOPE_ALL
              ? T('改动作用于所有周，教务刷新不会覆盖')
              : (this.scope === SCOPE_ONE
                ? T('只改这一周的这一节，其余周保持原样')
                : `${T('从第')}${this.week}${T('周起一直生效')}`))
          }

          // ── 课程基础信息 ──
          this.fieldLabel(T('课程名'))
          TextInput({ text: $$this.name, placeholder: T('课程名') })
            .fontSize(14)
            .height(44)
            .borderRadius(10)
            .backgroundColor($r('app.color.bg_chip'))

          this.fieldLabel(T('课程颜色'))
          this.colorRow()

          this.fieldLabel(T('备注'))
          TextArea({ text: $$this.note, placeholder: T('要带的东西、作业提醒…（可留空）') })
            .fontSize(13)
            .height(72)
            .borderRadius(10)
            .backgroundColor($r('app.color.bg_chip'))

          // ── 时间段 ──
          if (!this.creating && this.scope === SCOPE_ALL && this.rows.length > 1) {
            this.fieldLabel(T('时间段'))
            ForEach(this.rows, (c: CourseItem) => {
              Row() {
                Column() {
                  Text(`${this.weekdayLabel(c.weekday)} · ${c.startSection}-${c.endSection}${T('节')}`)
                    .fontSize(13)
                    .fontColor(this.activeId === c.id ? $r('app.color.brand') : $r('app.color.text_primary'))
                    .width('100%')
                  Text(c.weeksText.length > 0 ? c.weeksText : T('无固定时间'))
                    .fontSize(11)
                    .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                    .margin({ top: 2 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                if (this.activeId === c.id) {
                  Text(T('正在编辑'))
                    .fontSize(11)
                    .fontColor($r('app.color.brand'))
                }
              }
              .width('100%')
              .padding({ top: 10, bottom: 10, left: 10, right: 10 })
              .borderRadius(10)
              .backgroundColor(this.activeId === c.id ? $r('app.color.bg_chip') : Color.Transparent)
              .onClick(() => {
                if (this.activeId !== c.id) {
                  this.fillFrom(c);
                }
              })
            }, (c: CourseItem) => c.id)
            Text(T('＋ 添加时间段'))
              .fontSize(12)
              .fontColor($r('app.color.brand'))
              .width('100%')
              .height(38)
              .textAlign(TextAlign.Center)
              .borderRadius(10)
              .backgroundColor($r('app.color.bg_chip'))
              .margin({ top: 8 })
              .onClick(() => {
                this.toCreate();
              })
          }

          this.fieldLabel(T('任课教师'))
          TextInput({ text: $$this.teacher, placeholder: T('教师（可留空）') })
            .fontSize(14)
            .height(44)
            .borderRadius(10)
            .backgroundColor($r('app.color.bg_chip'))

          this.fieldLabel(T('上课地点'))
          TextInput({ text: $$this.location, placeholder: T('教室（可留空）') })
            .fontSize(14)
            .height(44)
            .borderRadius(10)
            .backgroundColor($r('app.color.bg_chip'))

          if (this.placeable()) {
            this.fieldLabel(T('星期'))
            Row() {
              ForEach(WEEKDAYS, (d: number) => {
                Text(this.weekdayLabel(d))
                  .fontSize(12)
                  .fontColor(this.weekday === d ? $r('app.color.brand_on') : $r('app.color.text_secondary'))
                  .backgroundColor(this.weekday === d ? $r('app.color.brand') : $r('app.color.bg_chip'))
                  .borderRadius(8)
                  .padding({ top: 7, bottom: 7 })
                  .margin({ right: 4 })
                  .layoutWeight(1)
                  .textAlign(TextAlign.Center)
                  .onClick(() => {
                    this.weekday = d;
                  })
              }, (d: number) => `${d}`)
            }
            .width('100%')

            this.fieldLabel(T('节次'))
            TextInput({ text: $$this.sectionText, placeholder: T('节次，如 3-4') })
              .fontSize(14)
              .height(44)
              .borderRadius(10)
              .backgroundColor($r('app.color.bg_chip'))
          }

          if (this.creating || this.scope === SCOPE_ALL) {
            this.fieldLabel(T('上课周次'))
            this.weekRow()
          } else {
            // 只改一次时不提供周次编辑（改周次属于整门课的语义），但可以整节停掉
            this.fieldLabel(T('这一节'))
            Row() {
              Column() {
                Text(T('停课（这一节不上）'))
                  .fontSize(13)
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
                Text(this.scope === SCOPE_FROM
                  ? `${T('从第')}${this.week}${T('周起都不上')}`
                  : `${T('只取消第')}${this.week}${T('周这一节')}`)
                  .fontSize(11)
                  .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                  .width('100%')
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.cancelThis })
                .selectedColor($r('app.color.brand'))
                .hitTestBehavior(HitTestMode.None)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            // 整行即开关：原来只有开关本身能点
            .onClick(() => {
              this.cancelThis = !this.cancelThis;
            })
          }

          // ── 恢复 / 删除 ──
          if (!this.creating && this.dirty && this.scope === SCOPE_ALL) {
            Text(T('恢复教务原样'))
              .fontSize(12)
              .fontColor($r('app.color.brand'))
              .width('100%')
              .height(40)
              .textAlign(TextAlign.Center)
              .borderRadius(10)
              .backgroundColor($r('app.color.bg_chip'))
              .margin({ top: 18 })
              .onClick(() => {
                this.restore();
              })
          }

          Text(this.creating ? T('取消新建') : T('删除这门课'))
            .fontSize(13)
            .fontColor('#F0524D')
            .width('100%')
            .height(44)
            .textAlign(TextAlign.Center)
            .borderRadius(12)
            .backgroundColor('rgba(240,82,77,0.10)')
            .margin({ top: 14, bottom: 8 })
            .onClick(() => {
              if (this.creating) {
                this.onClose();
                return;
              }
              this.confirmDelete();
            })
        }
        .width('100%')
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)

      Row() {
        Button(T('取消'))
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.bg_chip'))
          .height(44)
          .layoutWeight(1)
          .onClick(() => {
            this.onClose();
          })
        Button(T('保存'))
          .fontSize(14)
          .fontColor($r('app.color.brand_on'))
          .backgroundColor($r('app.color.brand'))
          .height(44)
          .layoutWeight(1)
          .margin({ left: 10 })
          .onClick(() => {
            this.save();
          })
      }
      .width('100%')
      .margin({ top: 10, bottom: 6 })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 18, right: 18, top: 10, bottom: 10 })
  }
}
