/**
 * 考试编辑面板（新增 / 修改）
 *
 * ── 定位 ──
 * 教务的「考试查询」只反映教务系统里登记过的场次。老师口头通知的随堂测、
 * 教务录错了教室或时间、已经考完却还赖在列表里的老数据 —— 这些都得靠用户自己补。
 * 本面板就是唯一的编辑入口，写入走 `ExamOverlay`（**绝不改教务缓存**）。
 *
 * ── 硬约束 ──
 * 1. 只负责「编辑表单 + 保存」，删除入口在考试详情弹窗（避免两个地方两个逻辑）。
 * 2. 时间统一存成 `HH:mm-HH:mm`：CalendarExport / CalendarUtil / 桌面卡片都按这个格式 split('-')，
 *    换格式会让「导入日历」和导出图悄悄失效。
 * 3. 输入框一律 `$$this.xxx` 双向绑定（同 CourseEditSheet）：单向 `text:` 在大字号下
 *    容易出现「输入框里的值和 state 不一致」的经典坑。
 */
import { ExamItem } from '../model/Models';
import { ExamOverlay } from '../common/ExamOverlay';
import { DateUtil } from '../common/DateUtil';
import { GlassMaterial } from '../common/GlassMaterial';
import { Theme } from '../common/ThemeUtil';
import { T } from '../common/I18n';
import { Const } from '../common/Constants';

/** 考试性质预设（下标 4 = 其他，走自定义输入） */
const TYPE_PRESETS: string[] = ['正考', '补考', '缓考', '重修'];
const TYPE_OTHER: number = 4;

@Component
export struct ExamEditSheet {
  /** 深浅色订阅：Theme.colorOf 内部读 AppStorage 不登记响应式依赖，必须声明本字段才能重绘 */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;

  /** 学期（覆盖层按学期隔离） */
  termId: string = '';
  /** 编辑目标；null = 新建 */
  origin: ExamItem | null = null;
  /** 新建时的预填日期（yyyy-MM-dd，空则用今天） */
  initDate: string = '';

  onClose: () => void = () => {
  };
  onSaved: (item: ExamItem) => void = () => {
  };

  @State courseName: string = '';
  @State dateText: string = '';
  @State startText: string = '09:00';
  @State endText: string = '11:00';
  @State location: string = '';
  @State seat: string = '';
  @State typeIdx: number = 0;
  @State customType: string = '';
  @State teacher: string = '';
  @State saving: boolean = false;

  aboutToAppear(): void {
    const o: ExamItem | null = this.origin;
    if (o !== null) {
      this.courseName = o.courseName;
      this.dateText = o.date;
      this.location = o.location;
      this.seat = o.seat;
      this.teacher = o.teacher;
      // 拆时间区间：非法数据回落 09:00-11:00（不让一次坏数据把表单卡死）
      const parts: string[] = o.timeRange.split('-');
      if (parts.length >= 2 && parts[0].trim().length > 0 && parts[1].trim().length > 0) {
        this.startText = parts[0].trim();
        this.endText = parts[1].trim();
      }
      const preset: number = TYPE_PRESETS.indexOf(o.examType);
      if (preset >= 0) {
        this.typeIdx = preset;
      } else {
        this.typeIdx = TYPE_OTHER;
        this.customType = o.examType;
      }
      return;
    }
    this.typeIdx = 0;
    this.dateText = this.initDate.length > 0 ? this.initDate : DateUtil.format(new Date());
  }

  /** 当前生效的性质文案 */
  private typeText(): string {
    if (this.typeIdx >= 0 && this.typeIdx < TYPE_PRESETS.length) {
      return TYPE_PRESETS[this.typeIdx];
    }
    const c: string = this.customType.trim();
    return c.length > 0 ? c : T('考试');
  }

  private pad2(n: number): string {
    return n < 10 ? `0${n}` : `${n}`;
  }

  /** 日期：点行选日期（不另开输入框，避免用户手打 2026-1-5 这种半合法值） */
  private pickDate(): void {
    const parsed: Date = DateUtil.parse(this.dateText);
    const cur: Date = isNaN(parsed.getTime()) ? new Date() : parsed;
    DatePickerDialog.show({
      start: new Date(2000, 0, 1),
      end: new Date(2100, 11, 31),
      selected: cur,
      onAccept: (v: DatePickerResult) => {
        const y: number = v.year === undefined ? cur.getFullYear() : v.year;
        const m: number = v.month === undefined ? cur.getMonth() : v.month;
        const d: number = v.day === undefined ? cur.getDate() : v.day;
        this.dateText = DateUtil.format(new Date(y, m, d));
      }
    });
  }

  /** 时间：起点 / 终点各弹一次 */
  private pickTime(isStart: boolean): void {
    const src: string = isStart ? this.startText : this.endText;
    const seg: string[] = src.split(':');
    let hh: number = 9;
    let mm: number = 0;
    if (seg.length >= 1) {
      const h: number = Number.parseInt(seg[0], 10);
      if (!isNaN(h)) {
        hh = h;
      }
    }
    if (seg.length >= 2) {
      const m: number = Number.parseInt(seg[1], 10);
      if (!isNaN(m)) {
        mm = m;
      }
    }
    const base: Date = new Date();
    base.setHours(hh, mm, 0, 0);
    TimePickerDialog.show({
      selected: base,
      format: TimePickerFormat.HOUR_MINUTE,
      onAccept: (v: TimePickerResult) => {
        const h: number = v.hour === undefined ? hh : v.hour;
        const m: number = v.minute === undefined ? mm : v.minute;
        const txt: string = `${this.pad2(h)}:${this.pad2(m)}`;
        if (isStart) {
          this.startText = txt;
        } else {
          this.endText = txt;
        }
      }
    });
  }

  /** 保存：校验 → 落覆盖层 → 回调父页面重建列表 */
  private save(): void {
    if (this.saving) {
      return;
    }
    const name: string = this.courseName.trim();
    if (name.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: T('请填写课程名称') });
      return;
    }
    if (this.dateText.length === 0 || isNaN(DateUtil.parse(this.dateText).getTime())) {
      this.getUIContext().getPromptAction().showToast({ message: T('请选择考试日期') });
      return;
    }
    const startMin: number = DateUtil.minutesOf(this.startText);
    const endMin: number = DateUtil.minutesOf(this.endText);
    if (startMin < 0 || endMin < 0) {
      this.getUIContext().getPromptAction().showToast({ message: T('考试时间格式应为 08:30') });
      return;
    }
    if (endMin <= startMin) {
      this.getUIContext().getPromptAction().showToast({ message: T('结束时间需晚于开始时间') });
      return;
    }
    this.saving = true;
    const id: string = this.origin !== null ? this.origin.id : '';
    const item: ExamItem = {
      id: id,
      courseName: name,
      date: this.dateText,
      timeRange: `${this.startText}-${this.endText}`,
      location: this.location.trim(),
      seat: this.seat.trim(),
      examType: this.typeText(),
      teacher: this.teacher.trim()
    };
    try {
      const saved: ExamItem = ExamOverlay.save(this.termId, this.origin, item);
      this.onSaved(saved);
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: T('保存失败，请重试') });
    } finally {
      this.saving = false;
    }
  }

  /** 表单小标题 */
  @Builder
  fieldLabel(text: string, required: boolean) {
    Row() {
      Text(text)
        .fontSize(12)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .fontStyle(GlassMaterial.styleItalic(this.grayTick))
        .fontWeight(GlassMaterial.styleWeight(this.grayTick))
        .linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
      if (required) {
        Text('*')
          .fontSize(12)
          .fontColor($r('app.color.state_danger'))
          .margin({ left: 2 })
      }
    }
    .width('100%')
    .margin({ top: 14, bottom: 6 })
  }

  /**
   * 日期取值行。
   * 注意：**不带值参数**，内部直接读 this.dateText —— `@Builder` 的值参数不参与状态订阅，
   * 传进来的字符串在选完日期后不会刷新（本项目已踩过四次）。
   */
  @Builder
  dateRow() {
    Row() {
      Text(this.dateText.length > 0
        ? `${this.dateText}（${Const.WEEK_LABELS[DateUtil.weekdayOf(DateUtil.parse(this.dateText)) - 1]}）`
        : T('请选择日期'))
        .fontSize(14)
        .fontColor(this.dateText.length > 0 ? $r('app.color.text_primary')
          : GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .layoutWeight(1)
      Image($r('app.media.chevron_right'))
        .width(12)
        .height(12)
        .fillColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .borderRadius(10)
    .backgroundColor($r('app.color.bg_chip'))
    .onClick(() => {
      this.pickDate();
    })
  }

  build() {
    Column() {
      Scroll() {
        Column() {
          // ── 课程名 ──
          this.fieldLabel(T('课程名称'), true)
          TextInput({ text: $$this.courseName, placeholder: T('如：内科学') })
            .fontSize(14)
            .height(44)
            .borderRadius(10)
            .backgroundColor($r('app.color.bg_chip'))

          // ── 日期 ──
          this.fieldLabel(T('考试日期'), true)
          this.dateRow()

          // ── 时间 ──
          this.fieldLabel(T('考试时间'), true)
          Row({ space: 8 }) {
            Text(this.startText)
              .fontSize(14)
              .fontColor($r('app.color.text_primary'))
              .height(44)
              .layoutWeight(1)
              .textAlign(TextAlign.Center)
              .borderRadius(10)
              .backgroundColor($r('app.color.bg_chip'))
              .onClick(() => {
                this.pickTime(true);
              })
            Text('—')
              .fontSize(13)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            Text(this.endText)
              .fontSize(14)
              .fontColor($r('app.color.text_primary'))
              .height(44)
              .layoutWeight(1)
              .textAlign(TextAlign.Center)
              .borderRadius(10)
              .backgroundColor($r('app.color.bg_chip'))
              .onClick(() => {
                this.pickTime(false);
              })
          }
          .width('100%')

          // ── 考场 / 座位 ──
          this.fieldLabel(T('考场'), false)
          TextInput({ text: $$this.location, placeholder: T('如：明二 302（可留空）') })
            .fontSize(14)
            .height(44)
            .borderRadius(10)
            .backgroundColor($r('app.color.bg_chip'))

          this.fieldLabel(T('座位号'), false)
          TextInput({ text: $$this.seat, placeholder: T('如：15（可留空）') })
            .fontSize(14)
            .height(44)
            .borderRadius(10)
            .backgroundColor($r('app.color.bg_chip'))

          // ── 性质 ──
          this.fieldLabel(T('考试性质'), false)
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(TYPE_PRESETS, (v: string, idx: number) => {
              Text(T(v))
                .fontSize(13)
                .fontColor(this.typeIdx === idx ? Theme.onColor(Theme.colorOf(this.themeColor)) : $r('app.color.text_secondary'))
                .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                .backgroundColor(this.typeIdx === idx ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'))
                .borderRadius(16)
                .margin({ right: 8, bottom: 8 })
                .onClick(() => {
                  this.typeIdx = idx;
                })
            }, (v: string) => v)
            Text(T('其他'))
              .fontSize(13)
              .fontColor(this.typeIdx === TYPE_OTHER ? Theme.onColor(Theme.colorOf(this.themeColor)) : $r('app.color.text_secondary'))
              .padding({ left: 14, right: 14, top: 7, bottom: 7 })
              .backgroundColor(this.typeIdx === TYPE_OTHER ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'))
              .borderRadius(16)
              .margin({ right: 8, bottom: 8 })
              .onClick(() => {
                this.typeIdx = TYPE_OTHER;
              })
          }
          .width('100%')

          if (this.typeIdx === TYPE_OTHER) {
            TextInput({ text: $$this.customType, placeholder: T('自定义性质，如：结课考核（留空则为「考试」）') })
              .fontSize(13)
              .height(44)
              .borderRadius(10)
              .backgroundColor($r('app.color.bg_chip'))
          }

          // ── 教师 ──
          this.fieldLabel(T('任课教师'), false)
          TextInput({ text: $$this.teacher, placeholder: T('可留空') })
            .fontSize(14)
            .height(44)
            .borderRadius(10)
            .backgroundColor($r('app.color.bg_chip'))

          // 说明：教务同步不会覆盖这里的内容
          Text(this.origin !== null && !ExamOverlay.isCustom(this.origin)
            ? T('修改只保存在本机，教务数据刷新后依然生效')
            : T('新考试只保存在本机，不会写入教务系统'))
            .fontSize(11)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .fontStyle(GlassMaterial.styleItalic(this.grayTick))
            .fontWeight(GlassMaterial.styleWeight(this.grayTick))
            .linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .width('100%')
            .margin({ top: 16 })
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 2, bottom: 6 })
      }
      .scrollBar(BarState.Off)
      .constraintSize({ maxHeight: 430 })
      .edgeEffect(EdgeEffect.Spring)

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
        Button(this.saving ? T('保存中…') : T('保存'))
          .fontSize(14)
          .fontColor(Theme.onColor(Theme.colorOf(this.themeColor)))
          .backgroundColor(Theme.colorOf(this.themeColor))
          .height(44)
          .layoutWeight(1)
          .margin({ left: 10 })
          .onClick(() => {
            this.save();
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 10, bottom: 6 })
    }
    .width('100%')
  }
}
