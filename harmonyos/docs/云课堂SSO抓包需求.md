# 云课堂抓包提示词（v2 · 针对 WebView 接管方案）

> 当前状态：App 内**原生 HTTP 直连换 CAS ticket 已被南医大 MFA 拦截**（换票请求被判新设备 → 退回登录页 → 无 ticket）。
> App 已改为 **WebView 完成 SSO → 自动接管会话**（`网页登录云课堂` 按钮）。
> 这次抓包是为了**核对 WebView 里 SSO 完成后的真实形态**，确保接管逻辑取的票据/Cookie 与浏览器一致。

---

## 一、开抓前的准备（桌面 Chrome / Edge）

1. F12 → **Network** 面板
2. 勾选 ✅ `Preserve log`（跨页面不丢记录）
3. 勾选 ✅ `Disable cache`
4. 过滤框**留空**

---

## 二、抓两次（都必要）

### 第 1 次：全新登录（全链路）

1. 先访问 `https://authserver.njmu.edu.cn/authserver/logout` 退出统一认证
2. 打开 `https://zjy.njmu.edu.cn/ICloudPortal/`
3. 跳转到统一认证页后，输入学号密码登录（有验证码/MFA 就按提示完成）
4. 等云课堂首页完全加载（看到课程列表）
5. Network 面板右键 → **Save all as HAR with content** → 存为 `njmu-cc-login.har`

### 第 2 次：免密进入（App 要复刻的就是这次）

1. 关闭标签页，重新打开 `https://zjy.njmu.edu.cn/ICloudPortal/`
2. 应免密直进云课堂首页
3. 同样保存为 `njmu-cc-relogin.har`

---

## 三、本次特别关注的 4 个点（务必能在 HAR 里找到）

| # | 关注点 | 看什么 |
|---|--------|--------|
| 1 | **SSO 落地 URL 形态** | 最后一次页面跳转的完整 URL，形如 `.../TeachingCenterStudentWeb/index.html#/loadingPage.htm?ticket=<32位hex>&loginSource=login`。**需要确认 ticket 是否在 `#` 后的 hash 里、是否有其它参数** |
| 2 | **zjy 域最终 Cookie 清单** | Application → Cookies → `https://zjy.njmu.edu.cn`，列出**所有 Cookie 名**（`JSESSIONID` / `ClientToken` / `route` / 其它），尤其 `ClientToken` 是否存在、有效期多久 |
| 3 | **tickets 换取请求** | `GET .../authoritycontrolplatformapi/api/v1/tickets/<32hex>?ticket=<32hex>&validCode=...`，需要**完整 URL**（含 validCode 的算法结果）与**响应 JSON 全文** |
| 4 | **换票时 authserver 那跳** | `GET https://authserver.njmu.edu.cn/authserver/login?service=...`：状态码是 **302**（成功放行）还是 **200**（要求 MFA）；请求头 `Cookie` 里**有哪些名字**（`CASTGC` / `MULTIFACTOR_BROWSER_FINGERPRINT` / `JSESSIONID`） |

---

## 四、交付模板（不方便发 HAR 时按此文本粘贴）

```
【A. SSO 落地 URL】
<完整粘贴，含 # 后全部内容>

【B. zjy 域 Cookie 名】
JSESSIONID=****
ClientToken=****（有效期：）
route=****
其它：

【C. tickets 请求】
URL: <完整粘贴>
状态: 200
响应体: <完整 JSON>

【D. authserver 换票跳】
URL: <完整粘贴>
状态: 302 / 200
请求 Cookie 名: CASTGC / MULTIFACTOR_BROWSER_FINGERPRINT / JSESSIONID（列出实际有的）
响应 Location: <完整粘贴>
```

---

## 五、隐私

- Cookie / CASTGC / ClientToken / sessionId 的**值可打码**（`****`），**名字必须保留**。
- ticket 保留前 6 位 + `****` 即可。
- 不需要任何成绩、个人信息页面。

---

## 六、App 端已实现（对照用）

```
点击「网页登录云课堂」
  → bindSheet 内 Web 组件加载 https://zjy.njmu.edu.cn/ssoserver/login?platformNumber=002&platformType=4&parentPlatformNum=010
  → 用户在 WebView 内完成统一认证（真实浏览器环境，SSO 正常放行）
  → onPageEnd：runJavaScript('location.href') 取 URL → 正则 ticket=([0-9a-f]{32})
  → webview.WebCookieManager.getCookie('https://zjy.njmu.edu.cn') 取 Cookie
  → CloudClassApi.adoptWebSession(cookie, ticket)
       → GET /authoritycontrolplatformapi/api/v1/tickets/{ticket}?ticket=...&validCode=<默认签名>
       → 得 userId + sessionId → DES-CBC(key/iv=njlz@123) 解出 x-Token
       → 落库 CloudSession（2h 内复用）
  → 后续业务接口全走原生直连（x-Token/x-Nonce/x-Sign/x-Time + Referer）
```
