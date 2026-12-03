# 南依助手 · NJMU-Helper

**南京医科大学教务信息的鸿蒙原生客户端。** 课表、成绩、考试、学业、通知、桌面卡片，一个应用全部收齐；数据直连学校官方系统，不经过第三方服务器，完全开源、完全免费、无广告无推送。

<p>
  <a href="https://appgallery.huawei.com/app/detail?id=space.liusha.njmuhelper&channelId=SHARE&source=appshare"><img alt="version" src="https://img.shields.io/badge/version-2.10.63-005BAC"></a>
  <img alt="platform" src="https://img.shields.io/badge/HarmonyOS-NEXT%20%C2%B7%20API%2026-3C6E9F">
  <img alt="license" src="https://img.shields.io/badge/license-MIT-4C8C4A">
</p>

> ⚠️ **非官方应用**。本项目由学生独立开发，与南京医科大学无隶属或合作关系，不以任何形式代表校方。所有数据通过**你本人账号**访问学校官方系统，仅保存在你自己的设备上。

## 下载

<a href="https://appgallery.huawei.com/app/detail?id=space.liusha.njmuhelper&channelId=SHARE&source=appshare"><b>华为应用市场下载（推荐）</b></a> ｜ <a href="https://github.com/PengXio-ai/NJMUHelper/releases/latest"><b>GitHub Releases 直接下载 HAP</b></a>

需要 HarmonyOS NEXT（API 26 及以上）。华为设备建议走应用市场，自动更新且无签名问题；Releases 里另提供**开源鸿蒙（OpenHarmony）**版安装包，两者证书不同，详见 release 说明。

## 界面

![宣传图总览](assets/promo/preview-grid.png)

<table>
  <tr>
    <td width="20%"><img src="assets/promo/phone/01.png" alt="今日课表"></td>
    <td width="20%"><img src="assets/promo/phone/02.png" alt="整周课表"></td>
    <td width="20%"><img src="assets/promo/phone/03.png" alt="学业总评"></td>
    <td width="20%"><img src="assets/promo/phone/04.png" alt="校内资讯"></td>
    <td width="20%"><img src="assets/promo/phone/05.png" alt="我的"></td>
  </tr>
  <tr>
    <td align="center">今天上什么课</td>
    <td align="center">整周课表</td>
    <td align="center">学分绩点</td>
    <td align="center">校内资讯</td>
    <td align="center">一个入口</td>
  </tr>
</table>

平板 / 电脑版宣传图见 [`assets/promo/tablet`](assets/promo/tablet) 与 [`assets/promo/pc`](assets/promo/pc)。

## 功能

| 模块 | 能做什么 |
| --- | --- |
| **今日课表** | 下一节课在哪、还有多久，按当前时间自动定位 |
| **课程表** | 按周查看、切换学期、导出图片或 PDF、导出到系统日历 |
| **成绩与学业** | 学期成绩、总评成绩、绩点、学分进度；总评口径与学校一致（必修课学分加权） |
| **考试安排** | 倒计时、考场与座位号，一键写入日历提醒 |
| **消息通知** | 教务通知与校园新闻，已读状态本地留存 |
| **桌面卡片** | 6 种服务卡片：今日课表、下一节课、考试倒计时、成绩概览、课程周视图 |
| **云课堂 / 空闲教室 / 快捷选课** | 智教云课程与实录、空教室查询、选课（BETA） |
| **个性化** | 主题色、深浅色、毛玻璃、字体、壁纸；响应式适配手机 / 平板 / 2in1 / 智慧屏 |

## 自行构建

环境：DevEco Studio 6.0 及以上、HarmonyOS NEXT API 26（`compatibleSdkVersion 26.0.0`）。

```bash
# 1) 用 DevEco Studio 打开 harmonyos/ 目录，等待 ohpm 依赖同步完成
# 2) Project Structure → Signing Configs → 勾选自动生成（需登录华为账号）
#    仓库内 build-profile.json5 已清空 signingConfigs，必须自己生成
cd harmonyos
hvigorw assembleHap --mode module -p product=default
```

产物：`harmonyos/entry/build/default/outputs/default/entry-default-signed.hap`

`tools/build.sh` 是作者本机的封装脚本（含 SDK 路径），按自己的 DevEco 安装位置改过再用。

## 开源鸿蒙版

`openharmony/` 是独立的 OpenHarmony 工程（版本 `2.10.63-oh`，与华为版同源）。
无 HMS 依赖、用纯 OpenHarmony SDK 26 构建。构建前确认 `runtimeOS: "OpenHarmony"`、
`minAPIVersion: 26`（纯整数，不能写 9 位编码）；签名材料需自行配置，仓库不含私钥。
华为专有能力（实况窗 / 隐私托管 / Push / 小艺 / HDS 材质）全部按「同名同接口 + 空实现」降级，
详见 `openharmony/README.md` 的差异表。

## 适配到你自己的学校

本项目与南京医科大学绑定的只有三样东西：**教务接口路径**、**字段映射**、**统一认证（CAS）参数**。
其余（会话、缓存、卡片、多端布局、无障碍、主题）都是通用的。

`skills/school-adapter-skill/` 是一份可直接交给 AI 助手使用的适配指南：

| 文件 | 内容 |
| --- | --- |
| `SKILL.md` | 四步工作流：侦察 → 接口层 → 字段映射 → 缓存并发 |
| `references/zf-jwglxt-api.md` | 正方教务接口清单与字段对照（`gnmkdm` / `xnm` / `xqm`） |
| `references/sso-cas.md` | CAS 接入与 MFA 降级策略 |
| `references/pitfalls.md` | 实战踩坑（ArkTS、分享 IPC、多端接续等） |
| `references/checklist.md` | 上线前可勾选清单 |
| `assets/adapter-skeleton.ts` | 适配层骨架代码（接口 + 映射 + 缓存） |

用法：把 `SKILL.md` 与 `references/` 放进 AI 助手的 skills 目录，附上目标学校的课表 / 成绩 / 考试响应体，
按流程走一遍即可。UI 层不需要改。

## 目录结构

```
NJMU-Helper/
├── harmonyos/              # HarmonyOS 工程（ArkTS / ArkUI，Stage 模型）
│   ├── AppScope/           # 应用级配置：包名、版本号、应用名、图标
│   ├── entry/src/main/
│   │   ├── ets/            # 接口 / 会话 / 页面 / 桌面卡片 / 多语言
│   │   └── resources/      # 资源：颜色、图标、协议正文
│   └── build-profile.json5 # 构建配置（signingConfigs 已清空）
├── openharmony/            # OpenHarmony 工程（2.10.63-oh，无 HMS 依赖）
├── assets/promo/           # 应用市场宣传图（手机 / 平板 / 电脑各 5 张）
├── skills/                 # 学校适配 skill（迁到其他高校的方法与脚手架）
├── docs/                   # 技术方案记录
├── tools/                  # 构建脚本
├── CHANGELOG.md            # 完整更新日志
├── CONTRIBUTING.md         # 贡献指南
├── NOTICE.md               # 开源溯源
└── LICENSE                 # MIT
```

## 数据与隐私

数据流向只有一条：**你的设备 ↔ 学校官方系统**。

| 项 | 说明 |
| --- | --- |
| 服务器 | 开发者**没有**服务器，不存在"上传到云端"这一步 |
| 账号密码 | 仅在本机用于模拟登录，明文不落盘、不上传、不做任何统计 |
| 本地存储 | 课表、成绩等缓存写入应用沙箱；退出登录或卸载即删除 |
| 权限 | 仅必要的网络、日历、提醒等权限，按需申请 |
| 第三方 SDK | 无广告、无统计、无推送 SDK，不做用户画像与跨应用追踪 |

隐私政策与应用权限说明见华为应用市场详情页。

## 与上游项目的关系

项目骨架来自 [FengHDSL/XJAU-Helper](https://github.com/FengHDSL/XJAU-Helper)（MIT），针对南京医科大学教务环境重写了数据层与登录链路，并扩展了导出、日历同步、桌面卡片等能力。逐条改动见 [NOTICE.md](NOTICE.md)。

## 免责声明

- 本项目**仅供学习与技术交流**，严禁用于任何商业用途。
- 与南京医科大学及任何院系**无隶属、合作或授权关系**，不代表校方立场。
- 应用内数据均来自学校官方系统，**以学校官方公布为准**；因使用本应用产生的任何后果由使用者自行承担。
- 「南京医科大学」「NJMU」等名称与标识归南京医科大学所有，本项目仅在描述用途时提及。

## 许可

[MIT](LICENSE) © 2026 FengHDSL（上游）、NJMU-Helper contributors
