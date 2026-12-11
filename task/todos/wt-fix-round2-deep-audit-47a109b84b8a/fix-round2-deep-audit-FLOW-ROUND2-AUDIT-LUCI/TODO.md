# Worktree TODO 闭环台账 — LuCI Round-2 Deep Audit P0/P1/P2 Fixes & Configurable lan_ac_ips

- **worktreeKey**: wt-fix-round2-deep-audit-47a109b84b8a
- **worktreeRoot**: /Users/freddyzeng/worktree/luci/fix-round2-deep-audit
- **repoKey**: luci-f67099286a6e
- **routeId**: fix-round2-deep-audit-FLOW-ROUND2-AUDIT-LUCI
- **flowId**: FLOW-ROUND2-AUDIT-LUCI
- **title**: LuCI Round-2 Deep Audit P0/P1/P2 Fixes & Configurable lan_ac_ips
- **branchOrHead**: fix/round2-deep-audit
- **planSource**: Round-2 cross-repo deep audit findings + user explicit request for configurable lan_ac_ips + red-team P1-1 /0 CIDR review
- **baselineCommit**: 00bf35f6eb41c0966d2bb2b48196312e103243c0
- **handoffRef**: 无（已闭环待合入）
- **createdAt**: 2026-12-11T18:52:48+08:00
- **updatedAt**: 2026-12-11T18:53:30+08:00

## 规划路径与目标

- **本次目标**：在隔离 worktree 中完成 Round-2 深度审计确认的全部 LuCI 侧 P0/P1/P2 缺陷修复，并将 `shadowsocksr` 原硬编码 `lan_ac_ips`（`192.168.111.40..254` 排除 `.113`）全面迁移为 LuCI 可配置（支持 IPv4/CIDR/IPv4 范围/`!IP` 排除），同步修复独立红队复审发现的 P1-1 `/0` CIDR 边界。
- **执行路径拆解**：阶段 1（`lan_ac_ips` LuCI 可配置化 + 预置 UCI + `po2lmo` 校验）→ 阶段 2（`luci-app-ssr-plus` 核心 Lua 与 init/gfw2ipset 修复）→ 阶段 3（`ssr-switch`/`99-shadowsocksr`/`uci-defaults`/`tailscale_helper`/`wechatpush`/3 份 RPCD ACL 修复）→ 阶段 4（全量语法与 13 组 Lua/Shell 运行时验证 + 红队 P1-1 `/0` CIDR 修复复验）。
- **范围边界与完成定义**：仅修改隔离 worktree 内 17 个确认目标文件与本 worktree 隔离 `TODO.md`；全部文件通过 `luac -p` / `sh -n` / `python3 -m json.tool` / 真实 `po2lmo` / 13 组运行时实测 + 红队复验 + `git diff --check` + `todo_guard.py audit --strict-closed` + 四重 `check-pre-merge`。

## 任务闭环追踪表

| 任务ID | 任务项 | 所属阶段/路径 | 状态 | 依赖/前置 | 验收标准 | 真实证据 / 原因与解除条件 | 更新时间 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| T-01 | `shadowsocksr` `lan_ac_ips` LuCI 可配置化与预置默认 UCI | 阶段1-配置化 | 已完成 | 无 | 移除硬编码 `seq 40 254`，支持 IPv4/CIDR/范围/`!排除`，默认 `192.168.111.40-192.168.111.254`+`!192.168.111.113` 展开精确 214 IP，`po2lmo` 编译通过 | `control.lua` 自定义 `validate()` + `root/etc/config/shadowsocksr` + `reset()` + `expand_lan_ac_ips()` + `po/zh_Hans/ssr-plus.po`：`luac -p`/`sh -n`/真实 `po2lmo`（12556B 含双语译文）与 TEST 1/TEST 4 全绿（精确 214 IP） | 2026-12-11T18:53:00+08:00 |
| T-02 | [P0-3] 修复 `subscribe.lua`、`gen_config.lua`、`init.d/shadowsocksr` 与 `gfw2ipset.sh` | 阶段2-核心修复 | 已完成 | T-01 | VLESS 原样解析/WS+TLS `ws_host`/TCP-HTTP `http_host`/`http_path`/SSD `encryption`/QUIC `security`/`pcall` 容错/`wget` 超时+flock；`gen_config` 证书真值与表回退+惰性构造；`init.d` 安全 JSON/shunt/naive/socks5/`switch_server`/nil-DNS 回滚/`local_enable`/IP 缓存去重/cron 锁/异步 `boot()` | `luac -p`（3/3 PASS）、`sh -n`（PASS），Lua TEST 2/3 与 Shell TEST 5/6/11/12/13 全绿（含 `gen_service_file` 引号反斜杠逃逸、无 `boot()` 阻塞 0.053s、`dnsmasq --test` 回滚） | 2026-12-11T18:53:05+08:00 |
| T-03 | [P1-12+P2] 修复 `ssr-switch`、`99-shadowsocksr` 与 `uci-defaults/luci-ssr-plus` | 阶段3-辅助加固 | 已完成 | T-02 | `ssr-switch` 保护既有 `whitelist` IP；`99-shadowsocksr` 补全 `</dev/null >/dev/null 2>&1 1000>&-`；`luci-ssr-plus` 引号保护 `$limit` | `sh -n`（3/3 PASS）、`dash -n`（`ssr-switch`/`luci-ssr-plus` PASS）、Shell TEST 7 实证既有 `1.1.1.1` 不被删除且新增 `2.2.2.2` 3 条路径均清理 | 2026-12-11T18:53:10+08:00 |
| T-04 | [P1-11] 修复 `tailscale_helper` `--timeout=30s` | 阶段3-辅助加固 | 已完成 | 无 | `tailscale up --reset` 传入 `--timeout=30s` 避免无 WAN 冷启动永久持锁 | `sh -n` & `dash -n` PASS；Shell TEST 9 Mock socket 实测传入精确参数 `up --reset --timeout=30s --accept-routes` | 2026-12-11T18:53:12+08:00 |
| T-05 | [P1-14] 修复 `luci-app-wechatpush` 3 处脚本缺陷 | 阶段3-辅助加固 | 已完成 | 无 | `wechatpush-call` 补齐 `&&` 与 L20 语法；`uci-defaults` 去 `nohup`；`wechatpush` `cron()` 改用 `/var/lock/crontab.lock`+`/tmp/wechatpush_cron.tmp.$$`+`cmp -s` | `sh -n`（3/3 PASS）；Shell TEST 8 实测 `update_list` 移动文件并写日志；TEST 10 实测无相对 `conf` 残留且二次调用幂等跳过 `crontab` | 2026-12-11T18:53:15+08:00 |
| T-06 | [P2] 补齐 3 份独立 RPCD ACL 的 `ubus.file` 权限 | 阶段3-辅助加固 | 已完成 | 无 | `tailscale`/`zerotier`/`cloudflared` ACL 补齐对应 `ubus.file` 权限且 JSON 合法 | `python3 -m json.tool` 校验 3 份 `.json` 全部 PASS | 2026-12-11T18:53:18+08:00 |
| T-07 | [红队 P1-1] 修复 `lan_ac_ips` 拒绝非法 `/0` CIDR 防止 Linux 5.4 `ipset hash:net` 报错 | 阶段4-红队收口 | 已完成 | T-01 | `control.lua:88` `mask >= 1`、`init.d:1152` `mask < 1`、`init.d:1208` `while (bits < 31)` 永不输出 `/0` | `luac -p` & `sh -n` PASS；实测 `control.lua` 拒绝 `0.0.0.0/0` 与 `!0.0.0.0/0` 并接受 `0.0.0.0/1`；`expand_lan_ac_ips` 拒绝 `0.0.0.0/0` 且 `emit_interval_as_cidrs(0,4294967295)` 输出 `0.0.0.0/1 128.0.0.0/1`；`git diff --check` 与 `/tmp` 均洁净 | 2026-12-11T18:53:25+08:00 |

## 路径变更与追加记录

| 时间 | 变更类型 | 涉及任务ID | 变更原因 |
| --- | --- | --- | --- |
| 2026-12-11T18:52:48+08:00 | 初始化 | ALL | 规划路径落盘建立本 worktree 隔离 TODO 台账 |
| 2026-12-11T18:53:25+08:00 | 红队增补与闭环 | T-07 | 吸纳独立红队复审 `83ec0705` P1-1 发现（`ipset hash:net` 拒绝 `/0` CIDR），完成 3 行修复与全量复验并闭环 |

## 闭环审计摘要

- **状态统计**：待执行 `0` | 进行中 `0` | 待验证 `0` | 验证失败 `0` | 待审核 `0` | 受阻 `0` | 已冻结 `0` | 已完成 `7` | 已取消 `0`
- **最近一次 `todo_guard.py audit` 结果**：`python3 ~/.gemini/skills/project-todo/scripts/todo_guard.py audit --route fix-round2-deep-audit-FLOW-ROUND2-AUDIT-LUCI --strict-closed` -> `[PASS] total=7 open=0`（2026-12-11T18:54:00+08:00）
