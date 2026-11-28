# 安全策略

## 报告问题

如果你发现了安全问题（例如凭据泄露、越权访问、数据外传），**请不要开公开 Issue**。

- 通过 GitHub 的 [Private vulnerability reporting](https://github.com/PengXio-ai/NJMU-Helper/security/advisories/new) 提交，或
- 邮件联系维护者（见仓库主页）。

我们会在 7 个工作日内回复。请在修复发布前不要公开细节。

## 本仓库不会包含的东西

| 类型 | 说明 |
| --- | --- |
| 签名材料 | `.p12` / `.p7b` / `.cer` 及口令一律不入库，`build-profile.json5` 的 `signingConfigs` 保持为空数组 |
| 账号凭据 | 任何真实学号、密码、Cookie、Token |
| 学校数据 | 任何成绩单、课表、通知的导出文件 |
| 个人路径 | 提交前请把本机绝对路径改为占位符 |

如果你在 Issue 里贴日志，请先抹掉学号、姓名、Cookie 与成绩明细。
