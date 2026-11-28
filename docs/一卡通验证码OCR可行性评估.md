# 一卡通验证码「本地 OCR 自动登录」可行性评估

> 结论先行：**技术上可行，但不该做「全自动登录」**。系统 OCR 只适合做「识别题干 → 预填答案 → 用户确认」，
> 不能盲提交。按现状（老系统 + 算术题 + 无置信度字段），全自动方案的期望收益为负。
>
> 本文所有 API 细节均来自本机 SDK 声明文件逐条核对，不是凭记忆：
> `/data/service/hnp/hmos-clt.org/hmos-clt_1.0.0/sdk/default/hms/ets/api/@hms.ai.ocr.textRecognition.d.ts`
> 与 `hms/ets/kits/@kit.CoreVisionKit.d.ts`。

---

## 一、系统到底提供了什么（事实层）

| 项 | 事实 | 依据 |
|---|---|---|
| 入口 | `@kit.CoreVisionKit` 导出 `textRecognition` | `@kit.CoreVisionKit.d.ts`（`@since 4.1.0(11)`） |
| 底层模块 | `@hms.ai.ocr.textRecognition` | `@since 4.0.0(10)` |
| syscap | `SystemCapability.AI.OCR.TextRecognition` | 每个接口的 `@syscap` |
| 初始化 | `init(): Promise<boolean>` / `release(): Promise<void>` | `@since 5.0.0(12)` |
| 识别 | `recognizeText(visionInfo, configuration?): Promise<TextRecognitionResult>` | 同文件 |
| 输入形态 | **只接受 `image.PixelMap` 且 `RGBA_8888`**（`VisionInfo.pixelMap`） | 接口注释 `Visual information ... only the PixelMap type in color data format RGBA_8888` |
| 输出结构 | `value: string`（全文）+ `blocks[].lines[].words[]`，每级都带 `cornerPoints` | `TextRecognitionResult` |
| 置信度 | **没有**。`TextWord` 只有 `value` + `cornerPoints` | 字段清单里不存在 probability/confidence |
| 语言 | `getSupportedLanguages()` 可查询 | 同文件 |
| 错误码 | `200` 超时、`401` 参数、`1001400001` 识别失败、`1001400002` 服务异常 | `@throws` |

三条对本项目直接生效的推论：

1. **必须先解码成 PixelMap**。`EcardApi.reqBinary` 拿到的是 `ArrayBuffer`（验证码是 GIF/JPEG/PNG 字节），
   要走 `image.createImageSource(buf).createPixelMap({ desiredPixelFormat: RGBA_8888 })`。
   SDK 里 `desiredPixelFormat` 确实存在（`@ohos.multimedia.image.d.ts:3322`）。
2. **没有置信度**，就无法对「识别得对不对」做阈值判断，也就无法自动决定「这次可以盲提交」。
3. 它是 **HMS 能力**：非华为设备 / 未支持机型上 `init()` 返回 false。
   本项目只做华为鸿蒙（`compatibleSdkVersion 26.0.0`），命中率高，但仍必须 `canIUse` 兜底。

---

## 二、和本站验证码的匹配度（这才是决定成败的部分）

本站验证码来自 `yktcx.njmu.edu.cn` 的 `/getCheckpic.action`（`Const.ECARD_CAPTCHA`），形态是：

- **算术题**：中文数字 + 阿拉伯数字，`+` / `-` 都可能（所以答案可能是负数，见本轮验证码修复）；
- 图片很小（界面上按 88×38 显示），典型老式 Kaptcha：字符扭曲、有干扰线/噪点、背景渐变；
- **一次性**：答错即作废并换图，且服务端会话会半失效（本轮已改成失败后强制重建会话）。

| 风险点 | 影响 | 严重度 |
|---|---|---|
| 中文数字「壹贰叁肆伍陆柒捌玖拾」字形复杂，小图 + 扭曲下误识率高 | 题干算错 → 答案必错 | 高 |
| 运算符号小且细：`+` 易识成 `t`/`十`/`+`、`-` 易识成破折号 | 加减号认反 → 答案符号相反 | 高 |
| 无置信度字段 | 无法在「可能识别错」时自动放弃 | 高 |
| 答错代价高（作废图片 + 会话半失效） | 自动提交失败一次，比人工看还慢 | 中 |
| 首次 `init()` 拉起模型 | 冷启动几百毫秒，不能放在登录主链路上同步等待 | 中 |

**综合识别率预估**：扭曲验证码在通用 OCR 上的单字符准确率常见区间 70%~90%；
本题是「2 个数字 + 1 个运算符」的短串，串级正确率会再打折，且中文数字拖后腿。
按**保守估计 50%~70%** 计：自动提交的期望是「一半机会白作废一张图并触发会话重建」，
而人工看一眼答题的耗时本来就只有两三秒 —— **自动化的收益不足以覆盖它的失败成本**。

---

## 三、三个方案对比

| 方案 | 做法 | 期望收益 | 风险 | 建议 |
|---|---|---|---|---|
| A 全自动登录 | OCR → 算 → 直接 POST | 命中时省 3 秒 | 失败即作废图片 + 会话半失效；错误率高；等于在对抗服务方的防自动化设计 | **不做** |
| B 识别预填（推荐） | OCR → 算 → 填进输入框 + 中性提示「已识别：3 − 8 = −5」，用户点「登录并查询」确认 | 命中时省打字；不命中时用户改一个字符即可 | 极低（不提交就不作废图片） | **可做，默认关闭** |
| C 不做 | 维持人工 | 0 | 0 | 现状 |

选 B 的关键理由：**提交权始终在用户手里**。OCR 只把「读题 + 心算」这步替掉，
哪怕识别错了，用户看到 `−5` 与自己算的 `5` 不同，改一位再提交即可，不消耗验证码。

---

## 四、方案 B 的实现思路

### 4.1 新增模块 `api/EcardCaptchaOcr.ets`

职责单一：base64 → PixelMap → OCR → 归一化 → 算数。不碰网络、不碰会话、不碰 UI。

```ts
import { textRecognition } from '@kit.CoreVisionKit';
import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';

const ZH_DIGIT: Record<string, number> = {
  '零': 0, '一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9, '十': 10,
  '壹': 1, '贰': 2, '叁': 3, '肆': 4, '伍': 5, '陆': 6, '柒': 7, '捌': 8, '玖': 9, '拾': 10
};

export class EcardCaptchaOcr {
  private static ready: boolean = false;

  /** syscap 存在 + 模型可用，两道门都要过 */
  static available(): boolean {
    return canIUse('SystemCapability.AI.OCR.TextRecognition');
  }

  static async ensureInit(): Promise<boolean> {
    if (EcardCaptchaOcr.ready) {
      return true;
    }
    if (!EcardCaptchaOcr.available()) {
      return false;
    }
    try {
      EcardCaptchaOcr.ready = await textRecognition.init();
    } catch (e) {
      EcardCaptchaOcr.ready = false;
    }
    return EcardCaptchaOcr.ready;
  }

  /** 返回算好的整数；识别不出/算不出返回 null（调用方一律回落人工） */
  static async read(b64: string, mime: string): Promise<number | null> {
    if (!(await EcardCaptchaOcr.ensureInit())) {
      return null;
    }
    let pm: image.PixelMap | null = null;
    try {
      const u8: Uint8Array = new util.Base64Helper().decodeSync(b64);
      const src: image.ImageSource = image.createImageSource(u8.buffer as ArrayBuffer);
      // RGBA_8888 是 OCR 的硬要求，缺省解码格式在部分图种上不是它
      pm = await src.createPixelMap({ desiredPixelFormat: image.PixelMapFormat.RGBA_8888 });
      const r: textRecognition.TextRecognitionResult =
        await textRecognition.recognizeText({ pixelMap: pm }, { isDirectionDetectionSupported: false });
      return EcardCaptchaOcr.calc(r.value);
    } catch (e) {
      return null;
    } finally {
      // PixelMap 持有 native 内存，不解引用就是泄漏（截图/换图循环下会累积）
      if (pm !== null) {
        await pm.release();
      }
    }
  }

  /** 文本 → 表达式 → 结果；识别串里允许混噪声（OCR 常把噪点读成随机字符） */
  private static calc(raw: string): number | null {
    const t: string = raw.replace(/\s+/g, '')
      .replace(/[＋]/g, '+').replace(/[－—–−_]/g, '-')
      .replace(/[=＝]?[?？].*$/, '');
    const m: RegExpExecArray | null = /(\d{1,2}|[零一二三四五六七八九十壹贰叁肆伍陆柒捌玖拾]{1,2})([+\-加減减])(\d{1,2}|[零一二三四五六七八九十壹贰叁肆伍陆柒捌玖拾]{1,2})/.exec(t);
    if (m === null) {
      return null;
    }
    const a: number | null = EcardCaptchaOcr.num(m[1]);
    const b: number | null = EcardCaptchaOcr.num(m[3]);
    if (a === null || b === null) {
      return null;
    }
    return m[2] === '-' || m[2] === '减' || m[2] === '減' ? a - b : a + b;
  }

  private static num(s: string): number | null {
    if (/^\d+$/.test(s)) {
      return Number(s);
    }
    // 「十三」这类两字组合：十在首位按 10 + 尾
    if (s.length === 2 && (s[0] === '十' || s[0] === '拾')) {
      const v: number | undefined = ZH_DIGIT[s[1]];
      return v !== undefined ? 10 + v : null;
    }
    const v: number | undefined = ZH_DIGIT[s];
    return v !== undefined ? v : null;
  }
}
```

### 4.2 UI 接入（`view/EcardPage.ets`）

只在**用户主动点击**时识别，绝不在取图后自动跑：

- `captchaRow` 里加一枚「识别」小胶囊（`±` 旁边）。点击 → `captchaOcrBusy = true` → `EcardCaptchaOcr.read(...)`。
- 成功且 `captchaInput` 为空 → 填进去，并给中性提示（**不要用红色**，红字＝失败语义）：
  `T('已识别为 {0}，请核对后登录', expr)`。
- 返回 `null` → `T('没认出来，请手动输入')`，不填任何东西。
- 按钮可见性：`EcardCaptchaOcr.available()` 为 false 时**整枚按钮不渲染**（不是灰掉）——
  灰按钮会让人反复点。
- 用户只要动一下输入框，提示立刻清掉（`onChange` 里 `captchaOcrHint = ''`）。

### 4.3 必须守住的约束

1. **不得自动提交**。识别结果只是预填，`doLogin` 仍由用户点（或回车）触发。
2. **不得覆盖用户已输入的内容**。`captchaInput.length > 0` 时只在提示里给结果，不写回。
3. **识别超时要能放弃**。`recognizeText` 自身有 `200 timeout`，但冷启动 `init()` 可能更慢，
   UI 上要给 `captchaOcrBusy` 的转圈态，且允许用户直接手输（按钮不禁用输入框）。
4. **一次登录流程只 init 一次**，`release()` 不在切图时调（反复 init/release 比常驻更贵）。
5. **不上传任何图片**。`recognizeText` 是端侧推理，图片不出设备；这点要写进隐私说明。

---

## 五、验收与度量（建议）

| 项 | 怎么量 | 通过线 |
|---|---|---|
| `canIUse` 兜底 | 在无 OCR 能力的环境（模拟器/旧机型）点击 | 按钮不渲染，无异常弹窗 |
| 识别率 | 手工取 30 张验证码样本离线跑 `read()`，与人工答案比对 | ≥60% 才值得开；<50% 直接放弃 |
| 负数题干 | 构造 `3 - 8` 样本 | 返回 `-5`，且 UI 能正确落到输入框（依赖本轮 `PhoneNumber` + `±`） |
| 失败降级 | 传一张纯噪点图 | 返回 `null`，提示「没认出来」，不做任何提交 |
| 内存 | 连续点击「识别」20 次 | 无 PixelMap 泄漏（`pm.release()` 必走 finally） |

---

## 六、结论与建议

1. **能力存在、路径通顺**：`CoreVisionKit.textRecognition` 在华为鸿蒙 6.0+ 可用，
   输入是 PixelMap（需 RGBA_8888），输出带全文与词框，但不带置信度。
2. **不建议做全自动登录**：验证码是服务方的反自动化设计；在 50%~70% 的串级识别率下，
   自动提交的失败成本（作废图片 + 会话半失效）高于它省下的两三秒。
3. **建议做「识别预填」并默认关闭**：命中省打字、不命中零代价，提交权始终在用户。
   开关放在「设置 → 一卡通」下，命名类似「尝试自动识别验证码」。
4. **先做离线识别率实测再决定要不要落地**：没有 30 张真实样本的识别率数据，
   任何「能做」的结论都只是猜。这一步建议在真机上做，代码可用本文 4.1 的 `read()` 原样调用。
5. **与本次验证码修复的关系**：本轮已修掉三个「看起来像 OCR 问题、其实是输入问题」的确定性缺陷 ——
   `InputType.Number` 不支持负号（SDK 原文：*Negative numbers and decimals are not supported*）、
   `maxLength(2)` 截断负答案、换图请求竞态导致「图与答案错位」。
   这三条不修，OCR 填进去的负数答案同样提交不上去；**先修输入，再谈识别**。
