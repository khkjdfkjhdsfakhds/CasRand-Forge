# Agent 控制（MCP / REST）

CasRand Forge 桌面版（macOS、Windows）内置一个只监听本机的控制接口。Claude Code、Codex 等 Agent 可以通过它在后台修改配置、开始或停止生成、取回结果，不需要操作界面，也不会把窗口切到前台。

## 开启

1. 打开 **设置 → Agent 控制 → 允许 Agent 控制**。默认关闭。
2. 开启后，软件会在 Application Support 目录写入连接信息文件 `agent-control.json`，内容包括地址、访问口令和接入命令。关闭开关或退出软件时会删除这个文件。
3. 如需让 Agent 触发的出图同时写入本地输出目录，可开启 **设置 → Agent 控制 → Agent 出图保存到本地输出目录**（默认关闭，修改从下一轮 Agent 生成生效）。关闭时，Agent 生成的图片仅保留在生成页和内存中供 `get_result_image` 或 REST 接口读取，不会创建临时存储目录、加入 JPEG 转码队列或写入本地输出文件夹（受生成页历史列表最多保留 200 张上限限制，超出前将自动停止排入新任务，且软件退出或清空记录后不可恢复）；手动点击“生成”不受影响，Agent 也不能擅自修改该开关。

| 平台 | 连接信息文件位置 |
|---|---|
| macOS | `~/Library/Application Support/io.github.khkjdfkjhdsfakhds.casrandforge.beta/agent-control.json` |
| Windows | `%APPDATA%\<公司名>\<应用名>\agent-control.json`（具体路径显示在设置页） |

### 接入 Claude Code

在设置页点击“复制 Claude Code 接入命令”，然后在终端运行一次。命令格式如下：

```bash
claude mcp add --transport http --scope user casrand http://127.0.0.1:47823/mcp --header "Authorization: Bearer <口令>"
```

也可以直接让 Agent 读取 `agent-control.json` 并按其中的 `claude_code_command` 完成配置。

### 其他客户端

- **MCP**：Streamable HTTP 传输，地址为 `http://127.0.0.1:<端口>/mcp`，请求头需要带 `Authorization: Bearer <口令>`。
- **REST**：同一端口下的 `/api/v1/`：
  - `GET /api/v1/tools`：列出所有工具及其参数格式
  - `POST /api/v1/tools/<工具名>`：请求体为 JSON 参数，返回 `{"result": ...}`
  - `GET /api/v1/status`：当前状态
  - `GET /api/v1/results/<id>/image`：结果原图（加 `?size=preview` 取缩略图）
- `GET /health` 不需要口令，只用于确认服务在线。

```bash
curl -s -H "Authorization: Bearer <口令>" http://127.0.0.1:47823/api/v1/status
```

## 能做什么

界面上能修改的内容，Agent 基本都能修改：

| 工具 | 作用 |
|---|---|
| `get_status` | 生成状态（含 `starting` 与 `split_inpaint_pending`）、进度、当前配置、生效模型、提示词模式（`prompt_mode` / `using_imported_fixed` / `prompt_scheme_mode` / `active_profile_pointer`）、`n_samples` / `effective_n_samples` / `expected_image_count`（当 `split_inpaint_pending` 为 `true`——无论 `n_samples` 是否为 `1`——或无限/超限时均为 `null`）、`save_output_to_local`（当前设备开关）、`active_run_save_output_to_local`（正在运行或等待存储收敛轮次的捕获策略，空闲或手动运行时为 `null`）和参考图状态 |
| `get_config` / `update_config` | 读取或修改整份配置，包括随机/固定提示词、角色、模型、尺寸、步数、CFG、采样器、种子、数量、方案模式、独立导入固定区、输出文件夹和保存格式等。修改方式为 JSON Merge Patch 或按 JSON Pointer 修改 |
| `get_prompt_tree` / `set_prompt_node` | 列出顶层随机区、当前方案固定区（`/prompt_schemes/<cur>/fixed_profile`）和独立导入固定区（`/imported_fixed_profile`）的节点，并按注释路径（例如 `测试用/画师`）或 JSON Pointer 修改单个节点；跨区重名时会返回候选指针 |
| `list_prompt_schemes` / `switch_prompt_scheme` / `create_prompt_scheme` / `rename_prompt_scheme` / `move_prompt_scheme` / `delete_prompt_scheme` | 管理当前配置的双模式提示词方案及独立导入固定区。每个方案各自持有随机区和固定区并记住自身 `mode`（`random` / `fixed`）。`switch_prompt_scheme` 可传 `index` 或 `name`（二选一，同时传入会被拒绝，另可配 `mode`）切换方案，或单独传 `imported_fixed: true` 切换到独立导入区（不可与 `index`/`name`/`mode` 混用）。`create_prompt_scheme` 默认 `activate: true`，在方案下创建会复制当前方案的双侧内容与模式，在独立导入区下创建会复制 `/imported_fixed_profile` 生成 `fixed` 模式方案 |
| `list_configs` / `switch_config` / `save_config_as` / `rename_config` / `delete_config` | 管理已保存的配置 |
| `export_config` / `import_config` | 整体导出或导入配置 |
| `add_reference_image` / `clear_reference_images` / `set_reference_feature` / `list_reference_images` | 按文件路径加载图生图原图、Vibe Transfer 和 Precise Reference 参考图，或开关这些功能 |
| `start_generation` / `stop_generation` / `wait_for_generation` | 开始生成（`count` 表示生成**任务组数**：普通生成每组抽取一次提示词与种子模板，并拆成 `n_samples` 次独立 `n_samples=1` 请求按连续种子出图，预计产生 `count × n_samples` 张图片，拆分重绘/Enhance/Director Tools 遵循各自出图规则；当启用“跑完全部组合”时以组合周期为准，若传入不匹配的 `count` 会在发起前被拒绝，需改传周期值、省略 `count` 或先关闭 `lock_to_all_combinations`；在读取设备保存偏好后仍会复查并重算待解析的拆块重绘计划，若在启动前持续变动导致无法收敛则直接以 `409 start_failed` 拒绝且不发起生成；可等待结束，启动等待阶段被 `stop_generation` 取消时返回 `cancelled_pending_start: true` 且不混入历史或后续轮次结果；内存模式下会在接近生成页 200 张保留上限时自动停止，并返回 `retained_count`、`evicted_count`、`memory_capacity_reached`）、停止生成 |
| `list_results` / `get_result_image` | 结果列表（含保存路径、提示词和参数），以及结果缩略图或原图 |

### 双模式方案与独立导入固定区指针

- **当前记住方案的随机区**：在配置 JSON 顶层（`""`，如 `/prompt_config`、`/param_config/steps`）；其他方案的随机区位于 `/prompt_schemes/<序号>`。
- **各方案自己的固定区与模式**：无论是否当前生效，每个方案的固定区都在 `/prompt_schemes/<序号>/fixed_profile`，方案自身模式在 `/prompt_schemes/<序号>/mode`（`random` 或 `fixed`）。`get_status` 的 `active_profile_pointer` 会明确给出当前实际生效的指针（`""`、`/prompt_schemes/<序号>/fixed_profile` 或 `/imported_fixed_profile`）。
- **独立导入固定区**：始终位于 `/imported_fixed_profile`，通过 `use_imported_fixed: true`（或 `switch_prompt_scheme` 传 `imported_fixed: true`）启用，专门承接图片元数据导入与批量工具。
- **旧版字段兼容与防冲突**：顶层 `/fixed_profile` 仅作 `v1.06` 兼容映射（其中 `saved_config` 会从兼容映射中剔除，防止旧版在固定模式下展开模板；权威数据保留在 `/imported_fixed_profile`）。单次 `update_config` 若同时传入相互矛盾的模式字段（如 `prompt_mode: "random"` 搭配 `use_imported_fixed: true` 或当前方案 `mode: "fixed"`，或同时以不同内容修改 `/fixed_profile` 与 `/imported_fixed_profile`）会被直接拒绝；仅修改 `prompt_mode` 时会按旧版语义翻译（`random` 切回当前方案随机区，`fixed` 切到独立导入区）；仅修改 `/fixed_profile` 在非方案固定模式下会重定向到 `/imported_fixed_profile`，而在方案固定模式下因指向不明确会被拒绝并提示改用 `/imported_fixed_profile` 或 `/prompt_schemes/<序号>/fixed_profile`。
- **v1.06 向下兼容与重存降级警告**：`v1.06` 仅能按单固定配置读取当前导出时生效的目标（顶部随机配置或兼容 `/fixed_profile`），**不能无损往返保存**。一旦用 `v1.06` 打开新版配置并重新保存，将永久丢失各方案独立的 `fixed_profile`、各方案记忆的 `mode`，以及方案固定侧与独立导入区（`/imported_fixed_profile`）之间的区分；若需用 `v1.06` 打开调试，请先导出并保留新版配置文件备份。
- **方案数组增量保护与选择器互斥**：**禁止将 `get_config` 返回的完整配置文档直接回传给 `update_config` 的 `patch`**——`update_config` 会**无条件拒绝**任何包含 `patch.prompt_schemes` 的请求（返回 `use_scheme_tools`），调用方必须始终只发送不包含 `prompt_schemes` 的最小增量 `patch` 或 JSON Pointer `operations`。JSON Patch 同样禁止直接覆盖 `/prompt_schemes` 整组数组或整条方案条目；修改单个方案内部字段必须使用 JSON Pointer `operations`（如 `/prompt_schemes/<序号>/...`）或调用对应的方案控制工具。所有方案控制工具（`switch_prompt_scheme`、`rename_prompt_scheme`、`move_prompt_scheme`、`delete_prompt_scheme`）只能二选一传入 `index` 或 `name`，同时传入两者会被直接拒绝。

用 `add_reference_image` 添加 `kind: "precise_reference"` 时，`reference_type` 可填 `character`、`style`、`characterAndStyle` 或 `outfit`。`costume` 是 `outfit` 的别名。V5 Full 和 Curated 的角色参考可传布尔值 `prefer_same_outfit`，默认仅 `characterAndStyle` 为 `true`。`strength` 可传任意有限数值，V5 保留原值，V4.5 发请求时限制在 0–1。`fidelity` 在 V4.5 生效。`list_reference_images` 会返回 `prefer_same_outfit` 和按当前模型解析的 `effective_caption`。V4.5 会跳过服装参考，V5 局部重绘会跳过全部参考，V5 Full Medium 不支持 Precise Reference。每个请求最多可用 6 张（Takoma）或 16 张（NovelAI 官方）。直接运行 Enhance 时按源图模型使用参考图。发送到批量出图的 Enhance 快照沿用原有行为，只携带提示词和 Enhance 设置。

对比 Takoma 出图时，请使用相同的模型、种子与参数。Takoma 的 V5 前端固定使用 `k_euler_ancestral` 和 `karras`，并关闭 Variety+ 与 Dynamic Thresholding。

修改会和手动操作走同一套保存流程，界面会立即刷新。每次修改或生成，界面底部都会提示“Agent 操作：……”。

## 安全边界

- 只监听 `127.0.0.1`，局域网中的其他设备无法连接。
- 除 `/health` 外，所有请求都需要访问口令。口令可以在设置页重新生成，旧口令会立即失效。
- 拒绝来自非本机网页的请求（检查 Origin 和 Host），防止网页通过浏览器调用接口。
- 任何接口都不会返回 NovelAI Token。API Token、API 地址和代理只能在软件中修改，防止凭据被发送到其他地址。
- 生成进行中，Agent 不能修改配置，需要先停止生成。
- 生成会照常消耗 NovelAI 账号的 Anlas，与手动点击“生成”相同。
