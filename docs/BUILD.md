# 构建说明

本文面向维护者，说明发布包是如何产生的。玩家只需阅读根目录的 [README](../README.md)。

这个仓库不包含游戏源码，只保存打包脚本与启动器。每次构建都从源码仓库拉取指定的 commit，编译、组装、启动验证，然后打包发布。

---

## 一、触发方式

本打包仓库**只使用手动触发**（`workflow_dispatch`），不再监听源码仓库推送或 `repository_dispatch`。

| 方式 | 结果 |
|---|---|
| Actions 手动运行，`ref` 填分支 / tag / 完整或短 sha，`release_tag` 留空 | 仅上传 Artifact，不发布版本 |
| Actions 手动运行并填写 `release_tag`（必须以 `idle-` 开头，例如 `idle-2026-12-26`） | 构建并发布到指定 tag |

手动运行且不填 `release_tag` 时不会产生版本记录，适合验证改动。

`release_tag` 只允许 `idle-*`。旧的 `server-*` 发布保留为历史归档，不参与裁剪；`package-splurt-windows.yml` 的 `splurt-*` 发布也不会被本工作流裁剪。

手动运行时另有一个 `debug_lobby` 选项，默认关闭。开启后会在构建期向大厅代码注入诊断日志，并将生成的大厅页面写入 `data/idle_lobby_debug.html`，用于排查大厅界面的显示问题。

---

## 二、上游同步与 0 差异镜像

### 2.1 构建源与镜像

- **打包构建源**：`IdleStation13/Idle13`，由 `package-windows.yml` 手动指定分支或提交构建。
- **0 差异参考镜像**：`rrrrrede1/Tianguan13`，继续保持与上游一致，仅用于对照和回移审核，不触发本仓库构建。
- **SPLURT 构建源**：`sernseek/S.P.L.U.R.T-tg`，由单独的 `package-splurt-windows.yml` 手动触发，保持独立。

### 2.2 CT124 的替代方式

CT124 同步节点已停用，旧同步脚本已删除。0 差异镜像的同步由 GitHub Actions 工作流 `sync-zero-diff.yml` 接管：

- 每 15 分钟检查一次上游 `TianguanStation/Tianguan13` 与镜像 `rrrrrede1/Tianguan13` 的 `main`
- 两者不一致时调用 GitHub 的 `merge-upstream` API
- 只同步镜像，**不触发打包**
- 需要在本仓库配置 `SYNC_TOKEN` secret（fine-grained PAT，对镜像仓库有 `Contents: write`；如上游改工作流，还需要相应工作流权限）

### 2.3 手动构建

需要发布时，在 Actions 里手动运行 `package-windows.yml`：

- 验证改动：`ref` 填分支/提交，`release_tag` 留空，只下载 Artifact
- 正式发布：`release_tag` 填 `idle-*`，生成 Release 与源码归档

0 差异镜像同步和打包发布是两条独立链路，不会自动串联。

---

## 三、构建流程

| 步骤 | 说明 |
|---|---|
| 解析源码 ref | `actions/checkout` 不接受短 sha，先经 API 补全为完整 sha |
| 检出源码 | `fetch-depth: 1`。仓库历史约 3.5 GB，全量拉取不现实 |
| 读取工具链版本 | BYOND 与 Bun 的版本取自 `dependencies.sh`，避免硬编码在版本升级后失效 |
| 获取 BYOND | 带缓存，并对 byond.com 的限流做重试 |
| 准备 x86 VC++ 运行库 | 安装器可能返回 1638（已存在更新版本），因此还需从 `SysWOW64` 与 Visual Studio 的 `VC\Redist` 目录中定位所需 DLL |
| 构建 tgui 与 tgfont | 直接执行构建脚本，跳过 `biome-install`。该步骤只服务于代码检查，却是 tgui 目标的硬依赖，且曾因压缩包损坏导致构建中断 |
| 应用大厅补丁 | 见第四章 |
| 编译 DM | 通过 `tools/build/build.ts dm` 驱动，内部完成图标切割、行为树生成与带 `-DCBT` 的编译。直接调用 `dm.exe` 会遗漏前置步骤 |
| 组装运行目录 | 执行 `tools/deploy.sh`，生成官方最小运行清单 |
| 补入运行库 | 将 VC++ 运行库与 DirectX 9 的 `d3dx9_43.dll`、`D3DCompiler_43.dll` 放入 `byond\bin`，详见第五章 |
| 补入运行时资源 | 见第五章 |
| 审计磁盘资源 | 扫描源码中全部 `file("...")` 字面路径，与产物逐一比对，缺失则中断构建 |
| 启动验证 | 实际启动服务器，直至出现 `Initializations complete`，未通过则不产出发布包 |
| 打包与校验 | 生成运行包、源码包与 `SHA256SUMS.txt` |
| 上传与发布 | Artifact 每次上传；版本发布依触发方式决定 |

---

## 四、大厅界面

上游的 `tgstation.dme` 编译了三份标题界面实现，且定义了同名的过程，后编译者覆盖先编译者：

```
modular_skyrat/modules/title_screen/...          当前使用的 13 大厅，564 行
modular_zubbers/.../title_screen_subsystem.dm
modular_zzplurt/.../new_player/title_screen_html.dm   最后编译
```

`modular_zzplurt` 中的这份实现仅五行，重新定义了 `get_title_html()`，会整段覆盖当前大厅的界面代码；其中的 `..()` 只能解析到父类型 `/mob`，该类型并无此过程，于是返回空值，大厅页面因此渲染为空白。编译器对此不产生任何警告，构建仍报告 `0 errors`。

`scripts/patch-lobby.ps1` 在编译前修改工作区内的 `src/`，不涉及源码仓库：

1. 将 `modular_zzplurt` 中的定义更名为 `idle_lobby_suppressed()`，保留其"启动阶段或载入画面显示期间不展示大厅"的原意，并在 Idle Station 版 `get_title_html()` 开头调用该判断
2. 移除侧栏展示图。上游仓库中没有横幅尺寸的素材，仅有一枚 32×32 的标志，原逻辑会回落到 SPLURT 的加载图
3. 主菜单背景改为纯色黑，替代原先使用的 SPLURT 背景图

脚本可重复执行，第二次运行会跳过已完成的部分，并在结束时自检改动结果。

---

## 五、运行时资源

`tools/deploy.sh` 生成的是最小运行清单，覆盖编译产物、地图、图标、音效与 tgui 界面。另有一批文件由代码在运行期通过 `file()` 与 `fexists()` 从磁盘读取，需要单独补入：

| 目录 | 缺失后的表现 |
|---|---|
| `html/` | 右上状态面板空白，缺少「状态 / 管理 / IC / OOC」等标签（面板脚本 `statbrowser` 的三份文件位于其中） |
| `modular_tianguan/modules/tg_lobby/{icons,sound}` | 大厅侧栏图标与按钮音效缺失 |
| `modular_skyrat/modules/title_screen/icons` | 大厅载入图缺失 |
| `interface/fonts/`、`modular_zh/modules/i18n/fonts/`、`tgui/packages/tgui-escape-menu/styles/` | 字体与样式缺失 |

构建中的 `Audit runtime disk files` 步骤会扫描源码中所有 `file("...")` 字面路径，凡是源码仓库存在而产物中缺失的，直接判定构建失败。上游新增同类资源时，构建会在该步骤报出，而不是发布一个功能不完整的包。

---

## 六、已知问题与处理

**守护进程在无图形界面的构建机上无法运行**

`dreamdaemon.exe` 为图形界面程序，在无显示环境的构建机上启动后无输出、不写日志，进程长期驻留。同一份产物中的 `dd.exe` 为控制台版本，启动后 23 秒即完成世界加载。启动验证因此使用 `dd.exe`；面向玩家的启动脚本仍使用图形界面版本，以便在桌面环境下查看窗口日志。

**BYOND 安装包不含运行时库**

`dreamdaemon.exe` 依赖 `mfc140u.dll`（x86 VC++ 运行库），`byondwin.dll` 又依赖 `d3d9.dll` 与 `d3dx9_43.dll`（DirectX 9）。任一缺失都会使进程以 `0xC0000135` 立即退出。开发机通常已安装这些运行库，因此该问题只在干净环境中出现。构建时将它们放入 `byond\bin`，运行环境无需另行安装。

**管道提前关闭导致下载失败**

在 `set -o pipefail` 下使用 `curl | grep -m1`，`grep` 命中后立即退出，`curl` 因写入失败返回错误码 23，整步中断。改用 shell 内的正则匹配，不经过管道。

**源码归档路径错误**

`git -C src archive -o <相对路径>` 会先切换到 `src/` 再执行，归档文件被写入该目录，而命令返回成功。现已改用绝对路径，并对产物是否存在做校验。

**运行时文件被占用导致打包失败**

启动验证结束后，服务器仍持有 `tgstation.dyn.rsc` 与日志文件，压缩时报告文件被占用。现在验证脚本会终止进程、等待退出并清理运行时产物，压缩步骤另设三次重试。

**PowerShell 语法兼容性**

`for (...) { } | Tee-Object` 不是合法的管道写法；`? :` 属于 PowerShell 7 语法，在 Windows PowerShell 5.1 下无法解析。

---

## 七、本地复现

```powershell
# 假定源码已检出到 .\src
$env:DM_EXE = "C:\path\to\byond\bin\dm.exe"
bun tools/build/build.ts dm
bash tools/deploy.sh ../out/Idle13_Server
./scripts/smoke-test.ps1 -PackageDir out/Idle13_Server
```

编译必须带 `-DCBT`，且该参数需位于 `tgstation.dme` 之前，否则编译器会静默忽略，产物中电脑与控制台图标显示为错误占位图。`launcher/build_server.bat` 已按正确顺序编写。

---

## 八、目录结构

```
.github/workflows/package-windows.yml         Idle Station 构建流水线（手动）
.github/workflows/package-splurt-windows.yml  SPLURT 独立构建流水线（手动）
.github/workflows/sync-zero-diff.yml          0 差异参考镜像同步（不触发构建）
docs/BUILD.md                                 本文
scripts/patch-lobby.ps1                       编译前的大厅补丁
scripts/smoke-test.ps1                        启动验证脚本
launcher/                                      Idle Station 启动器
launcher_splurt/                               SPLURT 启动器
```
