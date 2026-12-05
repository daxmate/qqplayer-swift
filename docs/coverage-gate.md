# 覆盖率闸门（CI）

CI 的 Swift job 在跑完单元测试后执行 `scripts/coverage-gate.py`，把覆盖率变成**可失败的判据**，而不只是日志里的一个数字。

## 两道闸门

1. **总行覆盖率棘轮（只降不升）**
   当前产品代码行覆盖率不得低于 `scripts/coverage-baseline.json` 的 `totalLineCoverage`。
   低于基线 → 步骤失败、job 红。
2. **新增行 diff 覆盖率**
   相对 base 提交，`TingFi/Services/` 与 `TingFi/Sync/` 里**新增且可执行**的行，
   命中率不得低于 `diffThreshold`（初始 60%）。
   口径意图：存量覆盖率不返工，但新写的同步/服务代码必须有测试。

## 口径细节

- **哪些 target 计入总覆盖**：只计产品 App target `TingFi.app`，**排除** SPM PackageProduct
  （GRDB / SFBAudioEngine 等）、三个 appex 扩展与 `*.xctest`。
  测试代码写多写少不该抬高或稀释产品覆盖率；三方框架的低覆盖也不该把产品覆盖率拖到个位数。
  2026-12-05 CI 首跑实证：把全部 target 相加会把 TingFi.app 的 38.9% 稀释成 8.1%，所以必须按 target 名过滤。
- **噪声容差**：基线文件里的 `tolerancePoints`（当前 1.0）吸收 CI/本地测量差异；
  实际值 ≥ 基线 − 容差即通过，但日志会打印真实差值。容差不是降基线，超过容差仍红。
- **可执行行**：以 xccov 的 `executableLines` 为准；缺这个字段时用 `coveredLines / lineCoverage` 反推。
  新增行里空行、注释、纯声明不在覆盖率数据里，**不计入分母**（否则改一段注释就能拉低覆盖率）。
- **逐行执行次数**：报告 JSON 自带 `lines` 时直接用；否则用
  `xcrun xccov view --archive --file <path> --json <xcresult>` 现取。
  两者都拿不到 → **失败**，不会当作通过。
- **base 从哪来**：
  - push 到 main：`github.event.before`（上一个提交）；
  - pull_request：`github.event.pull_request.base.sha`；
  - workflow_dispatch / 本地：空 → 打印 `SKIP diff`，只查总覆盖。
- **base 不可用**（全 0、首次推送、浅克隆缺对象）→ 打印 `SKIP diff` 并只查总覆盖。
  这不是「通过」，是明示该项未评估；日志里能搜到 `SKIP`。
- **fail-closed**：报告 / 基线缺失、JSON 损坏、基线缺字段、diff 无法测量 → 一律退出 1。

## 如何读失败日志

- `总行覆盖率：xx.xx%（n/m 行…）` + `❌ 总行覆盖率低于基线` → 产品覆盖掉了，
  先看这次改动是否删了测试或新增大量未覆盖代码。
- `· TingFi/Services/Foo.swift: 3/10 可执行新增行命中` + `❌ diff 覆盖率` → 新增代码缺测试。
- `SKIP diff 覆盖率：…` → 本次没有可比 base（新分支/手动触发），只查总覆盖。

## 更新基线

基线只有一个数字来源：`scripts/coverage-baseline.json`。

- **只许上调**：覆盖率提升后，把 `totalLineCoverage` 改成新的实测值（向下取整到 0.1），
  同步更新 `updatedAt` 与 `source`，提交信息写明依据（哪次 CI run / 哪台机器）。
- `tolerancePoints` 默认 1.0，只用于吸收测量噪声；调整它属于口径变更，要写明原因。
- **不许为了过闸而下调**：确需下调 = 口径变更或用户拍板，必须在提交信息里写原因。
- `diffThreshold` 默认 60；调整属于口径变更，同样要写明原因。

## CI 首次实测校准（与本地实测差 1–2 个点怎么办）

1. 先确认**测量口径**一致：CI 用 `-only-testing:TingFiTests` + `-enableCodeCoverage YES`，
   总覆盖只算产品 target；不同 iPhone 型号 / 运行时对覆盖率影响通常在 1 个点以内。
2. **±1–2 个百分点视为噪声**：容差内不因此改基线，也不因此判定回归；
   连续两次 run 都稳定低于基线 >2 个点，才算真信号。
3. 若稳定差异 >2 个点：
   - 看 CI 日志里的 `targets：…` 与分母（可执行行总数）是否与本地一致；
   - 分母明显不同 → 是口径/构建配置差异，按 CI 值校准基线并在 `source` 记录原因；
   - 分母一致而覆盖数下降 → 按回归处理，修代码/补测试，**不要降基线**。

## 本地怎么跑

本机禁起模拟器，因此本地不产出真实覆盖率数据；用 CI 产物或 `--print-current` 校准：

```
python3 scripts/coverage-gate.py --report report.json --print-current
python3 scripts/coverage-gate.py --selftest
```

`--print-current` 只测量、打印，不判定（CI 禁用，否则等于关闸）。
`--selftest` 用 /tmp 合成仓库与合成 JSON 自证判据：达标绿 / 总覆盖红 / diff 红绿 /
无 diff 绿 / base 不可用 SKIP / 坏输入 fail-closed。
