/**
 * 课表分享面板（口令导出 / 导入）
 *
 * 两个 Tab：
 *  · 导出：把当前课表编码成口令文本，可复制或走系统分享面板发给别人；
 *  · 导入：粘贴别人的口令 → 校验 → 预览门数 → 覆盖显示 / 恢复本校课表。
 *
 * 数据落点全部在 common/CourseOverlay（导入课表存 KEY_SHARED_SCHEDULE + 开关位），
 * 本组件自己不碰课表存储，只做「编解码 + 提示」。
 *
 * 注意：bindSheet 场景 @Link 不可靠，改动通过 onChanged 回调通知父页面重新 load()。
 */

import { CourseItem, TermInfo } from '../model/Models';
import { ScheduleCodec, DecodeResult, CODE_OK } from '../common/ScheduleCodec';
import { CourseOverlay, ShareScheduleStore } from '../common/CourseOverlay';
import { GlassMaterial } from '../common/GlassMaterial';
import { T } from '../common/I18n';
import { pasteboard } from '@kit.BasicServicesKit';
import { systemShare } from '@kit.ShareKit';
import { common } from '@kit.AbilityKit';

/** Tab：导出 / 导入（ForEach 数据源必须是变量） */
const TABS: string[] = ['export', 'import'];

@Component
export struct ScheduleShareSheet {
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';

  /** 当前学期 */
  term: TermInfo | null = null;
  /** 当前显示的课表（已是覆盖后的结果，编码前会由 ScheduleCodec 还原成原课表） */
  courses: CourseItem[] = [];
  onClose: () => void = () => {
  };
  /** 导入 / 恢复后通知父页面刷新 */
  onChanged: () => void = () => {
  };

  @State tab: string = 'export';
  /** 生成的分享口令 */
  @State code: string = '';
  /** 导入输入区 */
  @State input: string = '';
  /** 解析结果（null = 还没识别） */
  @State parsed: DecodeResult | null = null;
  /** 当前是否有生效的导入课表 */
  @State shareOn: boolean = false;
  /** 已导入课表的学期名（用于横幅） */
  @State shareLabel: string = '';

  aboutToAppear(): void {
    if (this.term !== null) {
      this.code = ScheduleCodec.encode(this.term, this.courses);
    }
    this.refreshShareState();
  }

  private refreshShareState(): void {
    this.shareOn = CourseOverlay.shareOn();
    const st: ShareScheduleStore | null = CourseOverlay.loadShare();
    this.shareLabel = st !== null ? st.termLabel : '';
  }

  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({ message: msg });
  }

  /** 复制口令到剪贴板 */
  private copyCode(): void {
    if (this.code.length === 0) {
      this.toast(T('当前学期还没有课表，先刷新课表'));
      return;
    }
    try {
      pasteboard.getSystemPasteboard().setDataSync(pasteboard.createPlainTextData(this.code));
      this.toast(T('课表口令已复制，粘贴发给同学即可'));
    } catch (e) {
      this.toast(T('复制失败，请长按文本框手动选择'));
    }
  }

  /** 走系统分享面板（不可用时退回复制） */
  private shareCode(): void {
    if (this.code.length === 0) {
      this.toast(T('当前学期还没有课表，先刷新课表'));
      return;
    }
    const title: string = this.term !== null ? `${this.term.label} ${T('课程表')}` : T('课程表');
    try {
      const record: systemShare.SharedRecord = {
        utd: 'general.plain-text',
        title: title,
        content: this.code
      };
      const data: systemShare.SharedData = new systemShare.SharedData(record);
      const controller: systemShare.ShareController = new systemShare.ShareController(data);
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      controller.show(ctx, {
        previewMode: systemShare.SharePreviewMode.DETAIL,
        selectionMode: systemShare.SelectionMode.SINGLE
      });
    } catch (e) {
      this.copyCode();
    }
  }

  /** 识别输入的口令 */
  private parseCode(): void {
    const r: DecodeResult = ScheduleCodec.decode(this.input);
    this.parsed = r;
    if (r.code !== CODE_OK) {
      this.toast(r.message);
    }
  }

  /** 从剪贴板粘贴 */
  private pasteFromBoard(): void {
    try {
      const board: pasteboard.PasteData = pasteboard.getSystemPasteboard().getDataSync() as pasteboard.PasteData;
      const text: string = board.getPrimaryText();
      if (text.length > 0) {
        this.input = text;
      }
    } catch (e) {
      this.toast(T('读取剪贴板失败，请手动粘贴'));
    }
  }

  /** 确认导入：整份替换课表显示（原课表仍保留在本地，可随时恢复） */
  private doImport(): void {
    if (this.parsed === null || this.parsed.code !== CODE_OK) {
      return;
    }
    // 学期 id 一律落到「当前学期」：CourseOverlay.apply 只在 termId 与正在查看的学期一致时才替换课表，
    // 若沿用对方的学期 id（比如学长发的上一学年），导入后用户会看不到任何变化，等于白导一次。
    // 对方的学期名只作为展示文案保留。
    const termId: string = this.term !== null && this.term.id.length > 0
      ? this.term.id
      : this.parsed.termId;
    CourseOverlay.saveShare({
      termId: termId,
      termLabel: this.parsed.termLabel,
      courses: this.parsed.courses,
      importedAt: Date.now()
    });
    CourseOverlay.setShareOn(true);
    this.refreshShareState();
    this.parsed = null;
    this.input = '';
    this.toast(T('已切换到导入的课表'));
    this.onChanged();
  }

  /** 恢复本校课表 */
  private doRestore(): void {
    CourseOverlay.clearShare();
    this.refreshShareState();
    this.toast(T('已恢复本校课表'));
    this.onChanged();
  }

  @Builder
  tabBtn(key: string) {
    Text(key === 'export' ? T('导出') : T('导入'))
      .fontSize(13)
      .fontWeight(this.tab === key ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.tab === key ? $r('app.color.brand_on') : $r('app.color.text_secondary'))
      .backgroundColor(this.tab === key ? $r('app.color.brand') : Color.Transparent)
      .borderRadius(8)
      .padding({ top: 7, bottom: 7 })
      .layoutWeight(1)
      .textAlign(TextAlign.Center)
      .onClick(() => {
        this.tab = key;
      })
  }

  /** 导出 Tab */
  @Builder
  exportPane() {
    Column() {
      Text(T('把这段口令发给同学，对方在「导入」里粘贴即可看到你的课表（含周次、教室、教师）。'))
        .fontSize(11)
        .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
        .width('100%')

      TextArea({ text: this.code })
        .fontSize(11)
        .fontColor($r('app.color.text_primary'))
        .backgroundColor($r('app.color.bg_chip'))
        .borderRadius(10)
        .height(150)
        .margin({ top: 10 })
        .copyOption(CopyOptions.LocalDevice)

      Row() {
        Button(T('复制口令'))
          .fontSize(14)
          .fontColor($r('app.color.brand_on'))
          .backgroundColor($r('app.color.brand'))
          .height(44)
          .layoutWeight(1)
          .onClick(() => {
            this.copyCode();
          })
        Button(T('系统分享'))
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.bg_chip'))
          .height(44)
          .layoutWeight(1)
          .margin({ left: 10 })
          .onClick(() => {
            this.shareCode();
          })
      }
      .width('100%')
      .margin({ top: 12 })

      Text(`${T('共')} ${this.courses.length} ${T('条课程安排')} · ${T('口令仅在本地生成，不经服务器')}`)
        .fontSize(10)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .width('100%')
        .margin({ top: 10 })
    }
    .width('100%')
  }

  /** 导入 Tab */
  @Builder
  importPane() {
    Column() {
      if (this.shareOn) {
        Row() {
          Column() {
            Text(T('当前正在显示他分享的课表'))
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            Text(this.shareLabel.length > 0 ? this.shareLabel : T('导入课表'))
              .fontSize(10)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text(T('恢复本校课表'))
            .fontSize(12)
            .fontColor($r('app.color.brand'))
            .onClick(() => {
              this.doRestore();
            })
        }
        .width('100%')
        .padding(12)
        .backgroundColor($r('app.color.bg_chip'))
        .borderRadius(10)
        .alignItems(VerticalAlign.Center)
        .margin({ bottom: 10 })

        Text(T('恢复后仍会保留这份口令，随时可以再导入'))
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          .width('100%')
          .margin({ bottom: 10 })
      }

      Row() {
        Text(T('粘贴同学给你的课表口令'))
          .fontSize(11)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
          .layoutWeight(1)
        Text(T('读剪贴板'))
          .fontSize(11)
          .fontColor($r('app.color.brand'))
          .onClick(() => {
            this.pasteFromBoard();
          })
      }
      .width('100%')

      TextArea({ text: this.input, placeholder: T('以 NJMU-SCHED-1 开头的整段文本') })
        .fontSize(11)
        .fontColor($r('app.color.text_primary'))
        .backgroundColor($r('app.color.bg_chip'))
        .borderRadius(10)
        .height(130)
        .margin({ top: 8 })
        .onChange((v: string) => {
          this.input = v;
          this.parsed = null;
        })

      Button(T('识别口令'))
        .fontSize(14)
        .fontColor($r('app.color.brand_on'))
        .backgroundColor($r('app.color.brand'))
        .height(44)
        .width('100%')
        .margin({ top: 12 })
        .onClick(() => {
          this.parseCode();
        })

      if (this.parsed !== null) {
        if (this.parsed.code === CODE_OK) {
          Column() {
            Text(`${T('识别成功')}：${this.parsed.courses.length} ${T('门课程')}`)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            Text(this.parsed.termLabel.length > 0 ? this.parsed.termLabel : T('未标注学期'))
              .fontSize(10)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
              .margin({ top: 2 })
            Button(T('导入并显示这份课表'))
              .fontSize(14)
              .fontColor($r('app.color.brand_on'))
              .backgroundColor($r('app.color.brand'))
              .height(44)
              .width('100%')
              .margin({ top: 10 })
              .onClick(() => {
                this.doImport();
              })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(12)
          .backgroundColor($r('app.color.bg_chip'))
          .borderRadius(10)
          .margin({ top: 12 })
        } else {
          Text(this.parsed.message)
            .fontSize(11)
            .fontColor($r('app.color.state_warn'))
            .width('100%')
            .margin({ top: 10 })
        }
      }

      Text(T('导入只影响显示，不会修改你在教务系统的选课，也不会动本地原课表'))
        .fontSize(10)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .width('100%')
        .margin({ top: 12 })
    }
    .width('100%')
  }

  build() {
    Column() {
      Row() {
        Text(T('课表分享'))
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text(T('关闭'))
          .fontSize(13)
          .fontColor($r('app.color.brand'))
          .onClick(() => {
            this.onClose();
          })
      }
      .width('100%')

      Row() {
        ForEach(TABS, (k: string) => {
          this.tabBtn(k)
        }, (k: string) => k)
      }
      .width('100%')
      .padding(3)
      .backgroundColor($r('app.color.bg_chip'))
      .borderRadius(10)
      .margin({ top: 10, bottom: 12 })

      Scroll() {
        Column() {
          if (this.tab === 'export') {
            this.exportPane()
          } else {
            this.importPane()
          }
        }
        .width('100%')
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 16 })
  }
}
