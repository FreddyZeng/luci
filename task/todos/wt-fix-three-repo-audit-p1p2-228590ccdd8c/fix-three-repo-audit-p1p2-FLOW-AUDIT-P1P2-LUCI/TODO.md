# Worktree TODO 闭环台账 — LuCI P1/P2 audit fixes (304 http.close, bootstrap-mod version, ssr-rules connmark, shadowsocksr FWI guard, tailscale persistent sentinel)

- **worktreeKey**: wt-fix-three-repo-audit-p1p2-228590ccdd8c
- **worktreeRoot**: /Users/freddyzeng/worktree/luci/fix-three-repo-audit-p1p2
- **repoKey**: luci-f67099286a6e
- **routeId**: fix-three-repo-audit-p1p2-FLOW-AUDIT-P1P2-LUCI
- **flowId**: FLOW-AUDIT-P1P2-LUCI
- **title**: LuCI P1/P2 audit fixes (304 http.close, bootstrap-mod version, ssr-rules connmark, shadowsocksr FWI guard, tailscale persistent sentinel)
- **branchOrHead**: fix/three-repo-audit-p1p2
- **planSource**: Three-repo audit + cross-repo red-team review (848f2964)
- **baselineCommit**: 88201b59eb62ecaa5334f3e0d3b35d4bb5cbae8b
- **handoffRef**: 无（运行期活跃台账）
- **createdAt**: 2026-12-11T17:27:45+08:00
- **updatedAt**: 2026-12-11T17:28:00+08:00

## 规划路径与目标

- **本次目标**：在独立隔离 worktree 中完成三仓审计确认的全部 LuCI 侧 P1/P2 缺陷修复，并闭环跨仓红队审查指出的 Tailscale exit-node 状态文件跨重启持久化问题。
- **执行路径拆解**：① 核验主干同步与 worktree-commit-guard；② 实施 P1-8（304 显式 `http.close()`）、P2-2（`bootstrap-mod` 补齐 `ver.luciversion`）、P2-4（`ssr-rules -x` 清理 `CONNMARK 0x4000`）、P2-6（`shadowsocksr` `gen_serv_include` 防重复追加）、P1-12/红队 P1-2（`tailscale_helper` 持久化 `/etc/tailscale/exit_node_fw_state`）；③ 执行真实验证（Lua 线级 CGI/uhttpd、原生 C `template_parser`、`sh -n`、19 项 Mock 壳层及模拟重启测试）；④ 四重门禁 `check-pre-merge --fetch` 校验并 fast-forward 合入 `openwrt-21.02` 与推送。
- **范围边界与完成定义**：仅修改 5 个目标文件与本 worktree 隔离 `TODO.md`；全部语法、线级模拟、模板解析与壳层行为验证通过且 `git diff --check`、`/tmp` 清理与 `check-pre-merge --fetch` 全绿。

## 任务闭环追踪表

| 任务ID | 任务项 | 所属阶段/路径 | 状态 | 依赖/前置 | 验收标准 | 真实证据 / 原因与解除条件 | 更新时间 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| T-01 | [P1-8] `index.lua` 304 响应改用显式 `http.close()` | 阶段1-实现与线级验证 | 已完成 | 无 | `luac -p` 通过；真实 `http.lua` + `sgi/cgi.lua` + `sgi/uhttpd.lua` 线级验证 304 零正文、无 `Content-Type` 注入、无 `dispatcher.lua` 重复 flush | `luac -p modules/luci-base/luasrc/controller/admin/index.lua` exit 0；Lua 线级测试 14 项全绿（standalone 5 yields 含 EOH/CLOSE、dispatcher 合并后仍 5 yields 无 double-flush、CGI+uhttpd 304 零正文无 Content-Type） | 2026-12-11T17:28:00+08:00 |
| T-02 | [P2-2] `luci-theme-bootstrap-mod/header.htm` 补齐 `luci.version` 与 `?v=<%=ver.luciversion%>` | 阶段1-实现与模板验证 | 已完成 | 无 | 6/6 主题均带 `?v=<%=ver.luciversion%>`；原生 C `template_parser` 编译解析与渲染通过 | 编译原生 `template_parser.c` + `template_utils.c` 解析全部 6 套主题（含 dark/light 软链）+ `luac -p` 全通过；执行渲染输出 `<script src="/cgi-bin/luci/admin/translations/zh-cn?v=git-26.345.12345-abcdef0"></script>`；全库 grep 6/6 覆盖零遗漏 | 2026-12-11T17:28:00+08:00 |
| T-03 | [P2-4] `ssr-rules -x` 在 `$TCP_RULES` 不存在/为空时清理 `CONNMARK 0x4000` 并保留 `$rc` | 阶段1-实现与壳层验证 | 已完成 | 无 | `sh -n` 通过；无/空 `$TCP_RULES` 清理 v4/v6 connmark，非空保留，失败不掩盖 `udp_remove` 返回码 | `sh -n applications/luci-app-ssr-plus/root/usr/bin/ssr-rules` exit 0；Mock 执行 5/5 PASS（缺/空 `$TCP_RULES` 清理 v4/v6、非空保留、`udp_remove` 返回 1 仍清理并保留 rc=1、无规则时幂等返回 0） | 2026-12-11T17:28:00+08:00 |
| T-04 | [P2-6] `shadowsocksr` `gen_serv_include()` 防重复追加 `server.iptables` 并确认 failover 动作契约 | 阶段1-实现与壳层验证 | 已完成 | 无 | `sh -n` 通过；重复调用仅保留 1 份 `server.iptables` 块且刷新规则；核验 `EXTRA_COMMANDS` 与 `recover`/`restart` | `sh -n applications/luci-app-ssr-plus/root/etc/init.d/shadowsocksr` exit 0；Mock 执行 4/4 PASS（server-only 连续调用两次仅 1 块、端口变更刷新规则、保留 `/usr/bin/ssr-rules -R`、生成 `$FWI` 通过 `sh -n`）；确认 `EXTRA_COMMANDS='reset recover'` 与 `recover wan`/`recover watchdog`/`restart` 语义 | 2026-12-11T17:28:00+08:00 |
| T-05 | [P1-12 + 红队 P1-2] `tailscale_helper` 持久化 `/etc/tailscale/exit_node_fw_state` 原子记录与防覆盖回滚 | 阶段2-跨仓修复与重启验证 | 已完成 | 无 | `sh -n` 通过；哨兵路径落盘持久闪存 `/etc/tailscale/exit_node_fw_state`；`mkdir -p` 建目录；4 键契约与 `packages/net/tailscale/files/tailscale.init` 严格一致；跨模拟重启恢复无误 | `sh -n applications/luci-app-tailscale/root/usr/sbin/tailscale_helper` exit 0；Mock 执行 10/10 PASS（含 4A 自动建目录、4B 重复运行不覆写、4C/4J 清空 `/var/run` 模拟重启后从持久 `/etc/tailscale/exit_node_fw_state` 完整恢复 LAN->WAN、4D-4G 部分修改/无修改/未启用边界、4H-4I `revert_exit` 精准清理） | 2026-12-11T17:28:00+08:00 |
| T-06 | 主干同步核验、`/tmp` 清理、9 字段提交、四重门禁与合并推送 | 阶段3-门禁与交付 | 已完成 | T-01, T-02, T-03, T-04, T-05 | `check-sync --fetch` 零落后零冲突；`/tmp` 无残留；`git diff --check` 退出 0；完成严格闭环审计并就绪提交与 `check-pre-merge --fetch` | `check-sync --fetch` 返回 `UP_TO_DATE`（local/origin `openwrt-21.02` 均为 `88201b59eb`，0 冲突）；`git diff --check` exit 0；`/tmp/luci_p1p2_*` 零残留；`todo_guard.py audit --strict-closed` PASS（total=6, open=0） | 2026-12-11T17:28:30+08:00 |

## 路径变更与追加记录

| 时间 | 变更类型 | 涉及任务ID | 变更原因 |
| --- | --- | --- | --- |
| 2026-12-11T17:27:45+08:00 | 初始化 | ALL | 规划路径落盘建立本 worktree 隔离 TODO 台账 |
| 2026-12-11T17:28:00+08:00 | 补充闭环 | T-05 | 吸纳跨仓红队审查（848f2964）P1-2 发现：将 Tailscale exit-node 哨兵由易失 `/var/run/tailscale` 迁至持久闪存 `/etc/tailscale/exit_node_fw_state` 并补跑 10 项含模拟重启恢复测试全部通过 |

## 闭环审计摘要

- **状态统计**：待执行 `0` | 进行中 `0` | 待验证 `0` | 验证失败 `0` | 待审核 `0` | 受阻 `0` | 已冻结 `0` | 已完成 `6` | 已取消 `0`
- **最近一次 `todo_guard.py audit` 结果**：`python3 ~/.gemini/skills/project-todo/scripts/todo_guard.py audit --route fix-three-repo-audit-p1p2-FLOW-AUDIT-P1P2-LUCI --cwd /Users/freddyzeng/worktree/luci/fix-three-repo-audit-p1p2 --strict-closed` -> PASS（exit 0，total=6，open=0）
