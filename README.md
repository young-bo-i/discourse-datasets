# 📊 Discourse Datasets Plugin

经典机器学习数据集库：把上游 Minicod 学术数据 API 的「经典数据集精选」（`/v1/dsc/*`）镜像为某个分类下的话题。
**一个数据集 = 一个话题**，首帖是服务端渲染的数据集档案页，并带 schema.org `Dataset` 结构化数据（Google Dataset Search 读的就是它）。

结构参照 `discourse-journals`，但上游数据形态简单得多（约 1.4 万条、`slug` 稳定唯一），所以没有标题匹配、映射分析这一层。

> 上游接口文档：[`docs/minicod-openapi.json`](docs/minicod-openapi.json)（完整的 Minicod OpenAPI 3.0 文档，本插件只用其中 `DSC - Datasets` 标签下的 7 条路由）。

---

## 核心概念

1. **数据真理源是 `discourse_datasets_datasets` 表，不是帖子 raw。**
   每个上游数据集一行：`slug`（唯一）、`topic_id`、上游精选顺序 `rank`、卡片摘要 `card_digest`、
   归一化记录 `data`（jsonb）及其摘要 `data_digest`、中文一句话简介 `summary`、过时标记 `outdated_at`。
   首帖 cooked HTML 由 `PageRenderer` 从 `data` 渲染后用 `update_columns` 直写，绕过 markdown/sanitize 管线；
   raw 只是纯文本占位。任何 rebake 都会经 `before_post_process_cooked` 钩子从 `data` 重新渲染自愈。
   - 含义：XSS 防护完全依赖渲染器自身的纪律 —— 上游文本一律过 `h()`，上游链接一律过 `safe_url()`（只放行 http/https）。改渲染器时务必保持。
   - 上游文本先经 `RecordNormalizer` 白名单化：只留已知字段、强制类型、截断长度、丢弃非 http(s) 链接与格式不对的 DOI/slug。

2. **同步 = 一个后台任务、三个阶段，状态存 `discourse_datasets_sync_runs`（保留最近 20 次作为历史）。**
   - **遍历目录（catalog）**：`meta/stats` 记下数据包版本，再按 `rank` 分页走完 `datasets/search`（每页 100）。
     每张卡片 upsert 进数据集表并打上本次的 `seen_sync_run_id`；需要拉详情的（新数据集、卡片摘要变了、还没有话题、
     已过时、上次没拉完的；全量同步则全部）打上 `pending_sync_run_id`。**待拉清单存在数据库里，不在内存里**，所以内存平稳，与目录大小无关。
     卡片摘要不含 `rank`（精选顺序是连续编号，头部插入一个数据集会让后面所有卡片的 `rank` 都变），所以名次变化不会触发重新拉取。
     走完后核对：看到的条数 = `search` 的 `total` = `meta/stats` 的 `datasets`，且数据包 `package_sha256` 没变；
     否则停止，「继续」会从头重新遍历目录（本次已拉取过的数据集不会重复拉取）。
   - **拉取详情（details）**：按 `rank` 每批 40 个，4 个并发连接共享一个限流器拉 `datasets/get`（以及许可允许时的示例图），
     归一化后在任务线程里逐个建 / 更新话题。只有网络在工作线程，所有数据库写入都在任务线程。
     单个数据集失败只计入「失败」并清空它的卡片摘要：本轮结束前会再试一次，仍失败的留给下次同步；示例图失败的数据集同样会在下次同步重拉。
     一整批（≥5 个）都没拿到记录时，先用 `meta/stats` 问上游：上游挂了 → 停止；数据包换了 → 从头遍历；
     目录里列着却全部「未找到」→ 停止且不标过时；上游正常 → 只是这些数据集自己的问题，记为失败继续。
     只有上游自己的 404 应答（JSON 信封、`error.code = 404`）才算「数据集已删除」，代理或网关的 404 页面一律按错误处理。
   - **标记过时（retire）**：先再查一次 `meta/stats`，数据包仍是遍历时那个才继续；本次目录里没出现、但本地有话题的数据集，标记过时（软删除：保留话题与网址，页首加提示），以后重新出现会自动恢复。
   - 每批都保存检查点：**暂停 / 失败 / 进程崩溃后都能「继续」**。同一时间只有一个任务在跑（Redis 租约，任务运行期间每分钟续约并刷新心跳；
     Sidekiq 重启时把任务放回队列，新任务会等旧任务的租约释放后再接手）。

3. **SEO 是一等公民。**
   - 话题内容只在 `data` 摘要真变化时才动 `updated_at` 与搜索索引；同步从不 bump 话题，不会冲刷「最新」列表。
   - 页面 `<head>` 输出 schema.org `Dataset` JSON-LD（名称、别名、描述、许可、作者、引用论文、发布年份、字段名、关键词、所属数据目录），
     以及与页面「常见问题」一节相同的 `FAQPage` JSON-LD（只问记录答得出的问题：是什么、多少样本、能否商用、怎么下载、出自哪篇论文、有哪些字段）。
   - 话题标题是「名称 + 数据集」（如「MNIST 数据集」；名称本身以 dataset / corpus / 数据集 结尾时不加）。
     HTML title 由 `discourse_datasets_title_template` 生成，默认「MNIST 数据集：图像分类数据集介绍与下载」，`{{focus}}` 是第一个主要任务的中文名，没有就用主题。
   - meta description 默认 `{{summary}}`：按记录生成的中文简介（≤160 字，只拼完整分句；被 ≥100 篇论文使用的才称「经典」）。
   - meta keywords 默认 `{{long_tail}}`：名称的常见搜法（「X 数据集」「X 数据集下载」「X 数据集介绍」「X dataset」）+ 主要任务的「任务数据集」+ 主题数据集。
   - 上游把归不进任何主题的数据集放在「其他」主题下。「其他数据集」照常作为标签和徽章，但标题、简介、常见问题和关键词都不写「其他领域」「其他数据集」：
     `{{focus}}` 改用「机器学习」，简介写成「X 是一个（经典的）机器学习数据集」。
   - 主要任务 = 上游任务列表去掉「任务页主题与数据集主题不同」的那些（Papers with Code 的任务标签里有不少跨领域噪声），
     中文名来自 `config/locales/server.zh_CN.yml` 的 `discourse_datasets.tasks`，没有译名的任务不进标题、简介和标签。
   - 相关数据集链接写成 `/datasets/<slug>`：服务端 302 到对应话题，站内点击由前端路由解析后直接跳转。这样页面 HTML 不依赖渲染时哪些话题已经存在。

---

## 快速开始

1. 新建一个分类（例如「数据集」），在 `Admin → Plugins → discourse-datasets → 设置` 中：
   - `discourse_datasets_enabled = true`
   - `discourse_datasets_category_id` 选这个分类
   - `discourse_datasets_api_key` 填上游 API 密钥（`sk-…`，请求头 `Authorization: Bearer sk-…`）
   - 按套餐的每秒 / 每分钟限额调 `discourse_datasets_api_rate_limit`（默认 5 次/秒）
2. 打开 `Admin → Plugins → discourse-datasets → 同步`：
   - 先点「**试同步**」（例如前 20 个），检查密钥、页面效果与调用消耗。试同步不会标记任何数据集过时。
   - 确认无误后点「**增量同步**」。第一次增量同步会为每个数据集建话题。
3. 建议在分类设置里关掉这个分类在「最新」中的展示，或让用户默认静音这个分类，否则首次同步会在「最新」里出现上万个新话题。
4. 若站点装了 DiscoTOC 主题组件，把数据集分类加进它的 `auto_TOC_categories`，档案页就有目录。

### 调用消耗（每次请求计 1 次调用，4xx 计费、5xx 退回）

| 操作                        | 大约调用次数                                                                                 |
| --------------------------- | -------------------------------------------------------------------------------------------- |
| 试同步前 N 个               | N + 2（再加示例图张数）                                                                      |
| 增量同步                    | `ceil(总数 / 100)` + 2 + 需要更新的数据集数                                                  |
| 全量 / 首次同步             | 数据集总数 + `ceil(总数 / 100)` + 2 + 示例图张数（2026-10 数据包：约 13,683 + 137 + 2 + 87） |
| 检查上游版本 / 自动同步检查 | 1                                                                                            |

`403`（配额用尽 / 套餐不可用）与 `401`（密钥无效）立即停止、不重试；`429` 按 `Retry-After` 退避重试；`503` 短暂重试两次后停止
（在 `/v1/dsc/*` 上它通常表示上游没有导入数据集精选，重试也没用）。

---

## 站点设置（`config/settings.yml`）

| 设置                                  | 默认                                   | 说明                                                                                                    |
| ------------------------------------- | -------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| `discourse_datasets_enabled`          | false                                  | 插件总开关                                                                                              |
| `discourse_datasets_category_id`      | ""                                     | 数据集分类（同步只在这个分类里建 / 改话题）                                                             |
| `discourse_datasets_api_base_url`     | `https://www.minicod.com`              | 上游 API 基础地址（协议 + 域名）                                                                        |
| `discourse_datasets_api_key`          | ""                                     | 上游 API 密钥（`secret`，后台不回显）                                                                   |
| `discourse_datasets_api_rate_limit`   | 5                                      | 每秒请求数上限，4 个并发连接共享                                                                        |
| `discourse_datasets_import_images`    | true                                   | 把示例图下载为本站上传文件（上游不提供图片网址，只能经 API 取字节）                                     |
| `discourse_datasets_auto_sync`        | false                                  | 每 6 小时查一次上游数据包（1 次调用），变化时自动增量同步；有失败待重试的数据集时，最多每天一次增量同步 |
| `discourse_datasets_title_template`   | `{{title}}：{{focus}}数据集介绍与下载` | HTML title 与 og:title（`<title>` 末尾自动加「 - 站点名」）                                             |
| `discourse_datasets_meta_description` | `{{summary}}`                          | 占位符见下                                                                                              |
| `discourse_datasets_meta_keywords`    | `{{long_tail}}`                        | 逗号分隔，自动去重                                                                                      |

占位符：`{{title}}`（话题标题）、`{{name}}`、`{{summary}}`、`{{theme}}`、`{{focus}}`、`{{tasks}}`、`{{long_tail}}`、`{{tags}}`、`{{category}}`、`{{site_name}}`。

---

## 页面内容

`PageRenderer` 按「有才出现」的原则渲染（上游的契约就是缺失即缺席，所以稀疏的数据集也能得到干净的页面），版式是常见的「数据集卡片」：

- 头部：示例图或首字母图；徽章（主题 · 许可分组 · 发布年份 · 来源 · 可转载示例）；名称与全称；模态与主要任务（中文名，链到对应标签列表）；官网 / 论文 / Hugging Face / OpenML / AWS 按钮
- 中文导语：主题、主要任务、年份、样本与类别、大小、许可、论文使用与被引
- 关键数据卡片：样本数（含各划分）、数据大小 / 下载大小、类别数、特征 / 字段数、使用论文数、引入论文被引、HF 下载与点赞
- 主栏：简介（来源英文原文，自动识别 http(s) 链接）→ 示例数据（示例图 + 表头带字段类型的预览表）→ 数据规模（划分比例条与明细）
  → 字段结构（类型徽章）→ 下载与使用（HF / OpenML 代码、AWS CLI 命令、加载器与代码库、AWS 资源）→ 引入论文（逐年被引柱状图、BibTeX）
  → 适用任务（主要任务高亮，附英文原名）→ 常见问题
- 侧栏（正文宽 ≥760px 时在右侧，否则排在主栏下方）：使用许可与说明、语言、AWS 信息、变体与子集、HF 配置、收录说明
- 相似数据集卡片、数据来源与采集日期

宽屏上数据集页面的正文列放宽到最多 880px（`body.ds-dataset-page` 上的 `--topic-body-width`），给预览表和侧栏留位置。

标签（在默认语言下命名，标签组自动创建）：数据集主题、数据集许可（如「开放许可」）、数据模态（如「图像」，每个数据集至多 3 个）、
数据集任务（如「图像分类数据集」，取前 2 个有中文名的主要任务）。每个标签的分类列表页都是一个长尾词落地页。
主题标签带「数据集」后缀（如「医学数据集」「计算机视觉数据集」），页面上仍显示「医学」「计算机视觉」：
不带后缀的学科名会和期刊插件的学科标签（如「医学」）共用同一个标签，「视频」等也会和模态标签撞名。
页面上的徽章链接到「本分类 + 该标签」的列表。改了标签命名后提升 `PageRenderer::LAYOUT_VERSION`，
`RerenderLayout` 会按已存数据重写页面并重打标签（不请求上游）。

---

## 路由

- `GET /admin/datasets/sync` · `POST /admin/datasets/sync`（`mode=incremental|full`，可选 `limit` 为试同步）
- `POST /admin/datasets/sync/pause|resume` · `POST /admin/datasets/catalog/check`（查上游数据包，1 次调用）
- `GET /datasets/:slug(.json)`：公开，302 到数据集话题（JSON 版返回 `{url}` 供站内跳转）

任务：`Jobs::DiscourseDatasets::SyncCatalog`（`retry: 0`）、`CheckCatalogVersion`（每 6 小时，需开启自动同步）、
`RerenderLayout`（每 10 分钟检查 `PageRenderer::LAYOUT_VERSION`，版本提升后从已存数据重写所有档案页，不请求上游、不动 `updated_at`）。
MessageBus 频道：`/datasets/sync`（只推给发起同步的管理员）。

---

## 注意

- 不要手工编辑数据集话题的首帖：页面由同步和重渲染生成，编辑会在下一次同步或 rebake 时被覆盖。
- 管理员删除（回收站）的数据集话题视为有意为之：同步不会重建它，只更新数据表里的记录；话题被恢复时会按最新记录自动重新渲染。
  只有话题被彻底删除（数据库里已没有这行）时，下一次同步才会重建。
- 插件停用期间若有 rebake，档案页会暂时变回纯文本；重新启用插件后，`RerenderLayout` 会在 10 分钟内从已存数据重写全部页面。
- 修改渲染器或样式后提升 `PageRenderer::LAYOUT_VERSION`，`RerenderLayout` 会在部署后自动重写全部页面。
- 修改 `RecordNormalizer` 的存储形态后提升 `SCHEMA_VERSION` 并跑一次全量同步（重渲染不会重新请求上游）。

## 测试

```bash
LOAD_PLUGINS=1 bin/rspec plugins/discourse-datasets/spec
```

外部 HTTP 全部用 WebMock 打桩，夹具（`spec/fixtures/*.json`）直接取自上游文档里的真实响应示例（MNIST 等）。
