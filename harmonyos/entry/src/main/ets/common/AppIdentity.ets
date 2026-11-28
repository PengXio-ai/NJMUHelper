/**
 * 应用身份常量（唯一来源）。
 *
 * 为什么单独一个文件：通知、提醒、实况窗的 `wantAgent` 都要写死**包名**，
 * 散落在 PushNotifier / ReminderGateway / LiveViewGateway / NotifyScheduler 四处。
 * 以前改包名只改 `AppScope/app.json5`，这四处漏改就会静默失效
 * （通知点不开、提醒跳错应用，且不报错，最难查）。
 *
 * ⚠ 改这里必须同时改 `AppScope/app.json5` 的 `bundleName`（两个工程各一份）——
 * 那是编译期配置，无法 import 本常量。二者不一致时，通知/提醒的 wantAgent 会指向
 * 一个不存在的包。
 *
 * 包名沿革：
 *   com.njmu.helper           → 初版
 *   space.liusha.njmuhelper   → 2026-10-31 对齐 AGC 已创建的应用（当前）
 *
 * ⚠ 2026-11 曾尝试改为 `space.liusha.nanyihelper`（去校名），工程侧已改完并验证通过，
 * 但为了不推翻已有 AGC 应用、不阻塞备案，**已回滚**。若将来要再改，参考
 * `publishing/上架/06_包名切换实录.md`：只需在 AGC 重生成 Profile，
 * 证书/密钥库/备案指纹全可复用。
 */
export const BUNDLE_NAME: string = 'space.liusha.njmuhelper';

/**
 * App 备案编号（工信部信管〔2023〕105 号 第八条）。
 *
 * 2026-11-12 江苏省通信管理局下发。华为云备案系统里这条记录的「服务类型」是 **APP**，
 * 域名 `应用市场`，编号带 `A` 后缀 —— `A` 就是 App 的意思；
 * 同页的「ICP主体备案号」是不带后缀的 `苏ICP备2026088973号`，**主体号不能当备案号展示**。
 *
 * ⚠ 这是全项目**唯一的备案号真源**。曾经 `Constants.APP_ICP` 也存了一份（恒为空串），
 * 于是关于页「页头显示、页尾那行永不渲染」—— 两处号码各自计算的下场。
 * 要改号只改这一行；`icpText()` / `hasIcp()` 是唯一读口。
 */
export const ICP_NUMBER: string = '苏ICP备2026088973号-1A';

/** 工信部备案查询系统（备案号下方必须给出可查询入口） */
export const ICP_QUERY_URL: string = 'https://beian.miit.gov.cn/';

/** 是否已取得备案号 —— 未取得时关于页不展示、不响应点击 */
export function hasIcp(): boolean {
  return ICP_NUMBER.length > 0;
}

/**
 * 关于页展示的备案文案。
 * 有号时直接给号码；空号时给「备案办理中」—— 这是备案未下来时的历史兜底，
 * 现在号已下发，正常构建不会走到该分支，保留只为回滚/临时置空时不出现空行。
 */
export function icpText(): string {
  return ICP_NUMBER.length > 0 ? ICP_NUMBER : 'App 备案办理中';
}