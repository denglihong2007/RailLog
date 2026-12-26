# RailLog 官网

RailLog 的官方网站与下载页面，生产域名为 `https://www.raillog.top`。

## 开发

```sh
npm install
npm run dev
```

`npm run dev` 会同时启动官网（`http://localhost:55634`）与 API 文档（`http://localhost:5173/api-docs/`）；官网开发服务器把 `/api-docs` 代理到文档服务器，因此从官网导航进入文档也能正常工作。只调试官网时可以运行 `npm run dev:web`。

开发服务器会将 `/api` 代理到 `http://localhost:5149`。

## API 文档

API 文档使用 [VitePress](https://vitepress.dev/) 编写，源码位于 `docs`，构建产物输出到 `dist/api-docs`，对外访问路径为 `/api-docs/`。

```sh
npm run docs:dev      # 只启动文档开发服务器（端口 5173）
npm run docs:build    # 只构建文档
npm run docs:preview  # 预览文档构建产物（端口 5174）
```

页面内容在 `docs/*.md`，导航与侧边栏在 `docs/.vitepress/config.ts`，品牌样式与站尾在 `docs/.vitepress/theme/`。

## 生产构建

```sh
npm run build
```

构建按 `type-check` → `vite build` → `vitepress build` 的顺序执行：先由 Vite 生成官网的 `dist`，再向 `dist/api-docs` 写入文档，避免文档产物被 Vite 的清空行为覆盖。生产构建通过 `.env.production` 请求 `https://api.raillog.top`。

构建结果位于 `dist`，部署时应确保：

- `/download` 能访问 `dist/download/index.html`
- `/oauth/` 能访问 `dist/oauth/index.html`（第三方应用 OAuth 授权页）
- `/year`、`/year/` 与 `/year/<年份>` 能访问 `dist/year/index.html`（年度出行报告；开发服务器已自动重写，生产静态部署需要配置同样的回退）
- `/api-docs/` 能访问 `dist/api-docs/index.html`
- `/api-docs/xxx.html` 这类文档深链能直接返回对应静态文件（文档启用了 `cleanUrls: false`，不依赖服务端重写；裸 `/api-docs` 由官网前端重定向到 `/api-docs/`）

## 管理后台

管理后台与官网在同一个 Vite 工程内，页面入口是 `admin/index.html`，源码位于 `src/admin`。开发时访问 `http://localhost:55634/admin`；生产构建会生成 `dist/admin/index.html`，静态部署时需让 `/admin` 指向它。它和管理 API 共用 `VITE_API_URL`，生产构建会直接请求 `https://api.raillog.top`，因此该来源必须出现在 API 的 `Cors:AllowedOrigins` 中（默认已包含 `https://www.raillog.top`）。

登录使用拥有管理员权限的 RailLog 账户（邮箱 + 密码）。服务端在 `appsettings.json` 的 `Admin:UserIds` 中维护白名单（GUID 有无连字符均可），令牌沿用账户的普通登录令牌并保存在浏览器 localStorage 中，默认有效期 30 天。后台目前支持：

- 公告管理（写入数据库，并同步到 App 的公告接口）
- 用户搜索、查看用户全部行程（含已删除）；修改用户资料与删除用户
- 新增、编辑、软删除、恢复用户行程
- 全站排行榜与站点统计；点选用户、行程或要素可直接进入对应行程或评价，便于纠正影响排名的数据
- 评价管理：按内容、用户、实体或车次检索评价，查看详情并删除（删除会清除回应并触发作者成就重算）
- 疑似重复行程：按「同一用户 + 同一车次 + 同一乘车日期 + 相同上下车站」分组（车次号、站名归一化后比对，票价、里程不参与），逐条删除或保留数据最全的一条（其次最早录入）
- 车型批量替换：浏览全站行程里出现过的车型/编组原始串，按字面查找替换（可选择区分大小写），用于统一用户的命名写法；先预览受影响的原始串与行程数，执行后改动会同步到客户端，并重算受影响用户的成就
- 等级与成就（同一个页面）：按用户已解锁成就的经验总和统计各等级人数，并调整 LV1–LV6 的经验门槛；点选等级会跳到按该等级过滤的用户列表，用户也可按等级筛选或按邮箱、昵称、ID 搜索。保存后服务端单飞地在后台重算全站成就（重算期间的重复保存会合并成一次），页面展示进度并在完成后自动刷新人数；App 与官网会从 `/api/user-levels` 拉取新配置。成就列表只读，可查看达成人数与具体达成记录
- PDF 下载管理：设置下载密码，并查看网页端生成的 24 小时下载请求 Key（可按乘车人或脱敏证件号搜索，含关联行程、撤销与清理过期）
- 数据备份：立即生成快照下载，下载已保留的历史备份文件，或输入文件名后删除某个备份
- 审计日志：追加记录删除、资料修改、等级门槛、下载密码与请求 Key、备份下载/删除、手动时刻表同步等操作，并保存操作时的管理员名称
- 历史时刻表同步：查看本地版本、上次/下次同步时间，手动触发同步并检查 GitHub Release 上缺失的版本

## 年度出行报告

年度报告与官网在同一个 Vite 工程内，入口是 `year/index.html`，源码位于 `src/year`，生产构建生成 `dist/year/index.html`。开发时访问 `http://localhost:55634/year`（或 `/year/2026`）。

报告页按章节滚动：未登录时先进入登录页，用 RailLog 账号登录后请求 `GET /api/annual-report/{year}`；分享页使用 `/year/{year}?u=<userId>`，从 `GET /api/annual-report/shared/{year}/{userId}` 读取公开版本（不包含花费与追问）。页面还会调用追问接口、上报章节完成/分享/长图/停留埋点，并支持下载按当前章节汇总的长图（浏览器 canvas 本地生成）；「行迹解读」屏展示地理结构、出行目的、节奏特征、行程形态四类试探性推测（标注仅供参照）与细节洞察。

报告页会循环播放背景音乐 `public/audio/year-bgm.mp3`（已裁掉开头约 24 秒环境音），右上角按钮可暂停或恢复；浏览器拦截自动播放时，会在用户首次交互后开始播放。页面切出（`visibilitychange`）或离开（`pagehide`）时记录当前进度并暂停，返回或重新载入（`pageshow` / 恢复）后从原进度继续，同时尊重用户手动暂停的状态。

## 下载地址

官网的「官方下载」按钮指向对象存储 `https://raillog.cn-nb2.rains3.com`，路径为
`v<version>/raillog-v<version>-<平台>.<扩展名>`，与 Release 工作流上传的产物一一对应；
Windows 例外：官方下载走微软商店，构建产物只上传到 GitHub Release，不进对象存储。
GitHub Releases 作为备用入口保留。版本号来自 API 的 `/api/updates/latest`，
URL 在 `src/App.vue` 的 `storageUrl()` / `githubUrl()` 里拼接。
