# CS:GO Legacy BetterBots Server

这是一个 Windows 下的 **CS:GO Legacy（不是 CS2）** 一键部署仓库。

仓库通过 SteamCMD 安装 Dedicated Server App `740`，再从 GitHub Release 下载 BetterBots、SourceMod、MetaMod、BOT 聊天、RankMe、皮肤、贴纸、手套和探员插件覆盖包。

## 一键安装

以 PowerShell 打开仓库目录并运行：

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\install_server.ps1
```

默认安装到仓库内的 `server` 目录。首次安装需要下载约 35 GB 的 Valve 游戏文件和约 2 GB 的 MOD 资源，请预留至少 60 GB 空间。

安装完成后运行：

```text
start_server.bat
```

## 已经安装了全新的 App 740 服务器

如果已经通过 SteamCMD 下载好了 CS:GO Legacy Dedicated Server，只需把 MOD 和配置应用到现有服务器：

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\apply_mods.ps1 -ServerDir "D:\GameServers\CSGOLegacy"
```

`ServerDir` 必须是同时包含 `srcds.exe` 和 `csgo` 目录的服务器根目录。执行前先关闭该服务器；此流程不会重新下载 Valve 基础游戏文件。完成后直接运行目标目录中新生成的 `start_server.bat`。

客户端使用 CS:GO Legacy，并在控制台连接：

```text
connect 服务器IP:27016
```

同一台机器测试通常使用：

```text
connect 192.168.x.x:27016
```

## 更新

```powershell
.\update_server.ps1
```

停服后，更新脚本会验证 App 740、重新套用 MOD 并编译仓库内的定制插件。更新不会导入 SQLite 快照，并会保留已有的 SourceMod 数据库配置、`server_local.cfg` 和比赛模式配置。

## 配置

- 主配置：[config/server.cfg](config/server.cfg)
- 启动参数：[start_server.bat](start_server.bat)
- 默认游戏端口：`27016`
- 独立 client port：`27006`
- 默认地图：`de_mirage`
- 默认模式：经典竞技
- `sv_lan 1`
- `-insecure`
- 默认允许玩家丢弃刀具（`mp_drop_knife_enable 1`）
- 默认执行 `mr15.cfg`：MR15、MR3 加时、加时 `$10,000`、完整 CS:GO Legacy 经济
- `exec mr12`：MR12、MR3 加时、加时 `$10,000`、完整 CS2 经济；`exec mr15` 可完整恢复
- CS2 模式可用 `!refund` 选择退款，或用 `!refund last` 退还最近一件仍符合条件的本回合未使用物品
- 队标使用 CS:GO Legacy 原始 SVG 与标准 ID；每张地图仅向客户端下载当前两个队标。启动脚本自动开启局域网 HTTP 资源下载（TCP `27080`），修复缺失 SVG 时卡在 0% 的问题；设置见 [docs/LAN_RESOURCES.md](docs/LAN_RESOURCES.md)
- BOT 启用可回滚战术调度：CT 标准防守、守包、回防、前压和堵点；T 默认进攻、Rush、分推、护包、掉包回收和下包后站位；双方按逐人装备分类协调起枪、发枪和捡枪；输入层仅抑制已入位原地跳，移动寻路、NAV 必需跳跃及道具回放不受限制

首次启动前，在服务端的 `csgo/cfg/server_local.cfg` 设置服名、密码或开服模式。此文件在默认配置之后加载，更新时保留。不要提交真实密码。

## 数据范围

Release 覆盖包附带制作发行包时的 SQLite 快照，仅在新装且 SQLite 目录为空时默认导入。使用 `-SkipSqliteSnapshot` 可从空库开始。迁移正式服的最新手套、探员、喷漆等设置时，请使用该服务器停服后的 SQLite 备份。

部署时只校验下载的固定发行压缩包。日志、缓存、崩溃转储以及服务器启动后持续变化的玩家数据等运行期文件，不做逐文件校验。

LAN 真人以“IP＋昵称”生成稳定的合成 Steam2 身份。RankMe、计分板段位、武器皮肤、贴纸、手套、探员、喷漆、音乐盒和相关偏好均按此身份独立保存；正常 Steam 玩家不受影响。在同一张地图中断线重连还会恢复击杀、死亡、助攻、MVP、贡献分和官方竞技规则下的离线经济，计分板身份会在连接期间低频自检并修复。同 IP、同昵称的同时在线玩家会自动分配独立会话。现金账户在离线期间继续按实际回合结果、胜负原因、队伍连败档位和当前 `cash_team_*` 设置累计团队奖励；存活时断线的当前回合不发回合奖励，个人行为奖励不补发。重连原阵营后恢复一次并继续由游戏原生经济系统结算；换边或换图使用游戏正常的重置经济。换图后局内缓存清空，但数据库中的 MOD 配置保留。模式 `0/1` 会作为统一事务切换下包被拆补助、差异击杀奖励、差异购买价格、退款能力及 CS2 CT 淘汰补助；失败时回滚全部经济参数。成功切换只清理尚未恢复的局内经济和退款账本，不会改动战绩、身份或 MOD 数据。CS:GO 客户端购买菜单仍可能显示本地旧价格，但服务器实际扣款、提示和退款均使用当前模式价格。

旧共享数据明确保留给 `James_Hotten`，该昵称固定使用 `STEAM_1:0:959533336`，换 IP 或换机器也不改变；部署后旧数据迁移到此身份。部署脚本会备份被绑定替换的第三方 SMX；详细行为和回退方式见 [docs/MODS.md](docs/MODS.md) 与 [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md)。

BOT 队伍的完整指令名称、Logo 代码和选手阵容见 [docs/TEAMS.md](docs/TEAMS.md)。

CT/T BOT 战术概率、调试命令、即时关闭与完整回滚见 [docs/CT_TACTICS.md](docs/CT_TACTICS.md)。

不会上传：

- Valve 的基础游戏文件（由 SteamCMD 安装）
- 服务器日志和崩溃转储
- 管理员名单
- 私有数据库密码

MOD 资源归各自作者所有，本仓库不改变第三方插件的原始授权。
