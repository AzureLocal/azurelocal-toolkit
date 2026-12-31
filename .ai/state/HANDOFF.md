# Handoff

<!--
  Written at the END of every session by whichever tool was used.
  This is the single most important cross-tool file — the next session
  (possibly a different tool) starts by reading it.
-->

## Last session

- **What changed and why:** Five optional keys are in the master: registry 5.0.98, infrastructure schema 5.6.50 (branch `feat/github-deploy-cluster`): `identity.active_directory.node_ou_path`, `landing_zone.defender.workspace.name`, `.resource_group`, `.subscription` and `landing_zone.arc_gateway.subscription`. No tool reads them yet and they say so; no script changed. `estate-sections.md` and its test cover the two `landing_zone` ones.
- **Open:** no script uses `node_ou_path`: the domain join, the checks and the deployment still work with `ou_path` only.
- **Branch:** feat/github-deploy-cluster - committed: no - pushed: no

## Session before
- **What changed and why:** The settings of the tools are in the master and the tenant sections are explained: registry 5.0.97, infrastructure schema still 5.6.49 (branch `feat/github-deploy-cluster`).
  1. The code of ten tool repositories was read. No key of `infrastructure.yml` was missing; 51 keys got the tool in `used_by`; 215 own settings registered (ztp 62, sonar 69, beacon 31, copilot 41, ranger 7, trailwright 4, surveyor 1).
  2. New page `config/variables/docs/estate-sections.md` and its test `tests/variables/EstateSections.Tests.ps1`.
  3. The tool comparison tests (`ToolSettings`, `ToolRegistry`) find a checkout next to the toolkit and no longer need `AZL_CHECK_EXTERNAL_TOOLS=1`.
- **Open:** no toolkit script reads `build` or `retained`, nor the keys added in 5.6.49.
- **Branch:** feat/github-deploy-cluster - committed: no - pushed: no

## Two sessions before

- **What changed and why:** The settings of an environment are in the master: registry 5.0.96, infrastructure schema 5.6.49 (branch `feat/github-deploy-cluster`).
  1. New optional keys: `tenant`, `onprem`, `hub_attachment`, more of `landing_zone`, `key_vaults`, `devops`. No tool reads them yet and they say so.
  2. New scope value `estate` (`AzlInfrastructure.psm1`): nothing is required, only references are checked by the rules, unknown keys and types are still errors.
  3. `tools.environment_files`: 659 keys of the files that are no `infrastructure.yml`, in 9 groups.
- **Open:** environment files that name an existing key differently must be moved to the toolkit key by their owner (the list is with the owner).
- **Branch:** feat/github-deploy-cluster - committed: no - pushed: no

## Three sessions before

- **What changed and why:** The variable master matches the code again: registry 5.0.95, infrastructure schema 5.6.48 (branch `feat/github-deploy-cluster`).
  1. New optional key `azure.role_sets.ztp_key_vault` (read by `Set-DeploymentRoleAssignments.ps1 -RoleSet ZtpKeyVault`, it was not registered).
  2. `used_by` names `terraform` on every key `New-IacVariableFiles.ps1` reads: a `-Cut terraform` file lost node addresses, intent overrides and logical network settings. The four Terraform targets now give the same tfvars from the whole example file and from its cut.
  3. 123 pipeline inputs, variables and environment variables registered (`terraform-cluster-deployment.yml` and older gaps); moved `read_at` lines corrected.
  4. `infrastructure-file.md`, the examples and the `schema_version` description name the current version.
- **Open:** most `(no help text for this parameter)` entries come from scripts with no blank line between `#Requires` and the help block; PowerShell does not read that help.
- **Branch:** feat/github-deploy-cluster - committed: no - pushed: no

## Four sessions before

- **What changed and why:** Two fixes from the first real lab pass (branch `fix/sbe-chunk-and-dns-srv`, from toolkit main e9f61ba).
  1. SBE chunked copy failed on the first chunk (8 MiB raw = 10.5 MB encoded, over WinRM's 10 MiB object limit). The chunk is now 4194304 bytes (`Get-AzlSbeChunkSize`, about 5.6 MB encoded); a test fails if raw size times 1.37 exceeds 8 MiB; resume alignment follows the chunk size; a failed copy names the chunk size and the node's MaxEnvelopeSizekb (new `Envelope` file op, read only, best effort).
  2. DomainJoin false "Blocked" on SRV. The node probe now records why the SRV lookup failed (server, UDP/TCP, ms, exception text and error id), asks each DNS server of the default-route adapter explicitly (`-Server -DnsOnly`), flushes the client cache, tries UDP then TCP, two rounds. Probable real cause: the node scripts run under `Set-StrictMode -Version Latest`, and `Where-Object { $_.NameTarget }` throws on the A records in the additional section of an SRV answer, which the old catch turned into "srv missing". When SRV fails but every `domain_controllers` address answers on TCP 389 and has a PTR name that resolves back, the plan is a Change with a Warning (Info) item and the join passes `Add-Computer -Server <dc fqdn>`; otherwise it stays Blocked with the real reason. The other join protections are untouched.
- **Unverified on a real node:** the PTR requirement for the fall-back (a lab without reverse zones stays Blocked with "name lookup ... failed"); the management adapter is taken as the one holding the default route.
- **Branch:** fix/sbe-chunk-and-dns-srv (worktree D:\git\worktrees\tk-sbedns) - committed: yes - pushed: no

## Previous session
- **What changed and why:** Fixed the OS configuration host/node stalls found on the first real lab runs (branch `fix/guard-status-stall`, from toolkit main 4992b41). The node-side guarded change worked every time, but the host never received the guard STATUS result, so every status call hung to its hard cap, the guard ended Unknown and halted the run (SBE delivery and the unused-port step never ran).
  1. Status payload answers at once (partial result right after the acknowledgement), shared-stream log tail, no `-Recurse`; ack-only payload; an abandoned call hands back the partial output it had (`0eba2bc`).
  2. Caps (status/ack 30, stage 60, Read 90, restart 60, Apply 300 or 900 with a storage wipe; hard cap = timeout + 15 s), session options (open 30 s, cancel 5 s), Stopwatch wait, background clean-up of an abandoned call, `NodeCallAttempt` events, `ObservedCommitted` (an Unknown guard whose items a Read shows in place no longer halts), circuit breaker (`ffb09fb`).
  3. Chunked, resumable SBE delivery over WinRM (8 MiB, 60 s per chunk, `SbeDeliveryProgress`), small files first, and a report that says why the package is missing (`4151935`).
- **Files touched:** scripts/common/node-configuration/{AzlNodeTransport,AzlNodeGuard,AzlGuardedChange,AzlNodeConfiguration,AzlOsConfigurationEvents,AzlOsConfigurationRun}.psm1, Set-AzureLocalNodeConfiguration.ps1, config/variables/schema/master-registry.yaml, docs/os-configuration-and-arm-deployment.md, tests/node-configuration (new: GuardStatusStall, TransportCaps, GuardStallFlow, SbeChunkedDelivery).
- **Commands / tests run and results:** tests/node-configuration, pipelines, ansible, remoting, variables with fakes only (4 processes, BelowNormal); PSScriptAnalyzer with scripts/tools/qa/PSScriptAnalyzerSettings.psd1 clean. The node payloads were also run under Windows PowerShell 5.1 against a local sandbox folder. Nothing was run against a node or Azure.
- **Branch:** fix/guard-status-stall (worktree D:\git\worktrees\tk-stallfix) — committed: yes — pushed: no
- **Blockers:** None. Unverified on a real node: the status call may still stall inside the node's slow part (live adapter query) after the early answer; each such call then costs the 45 s cap instead of 210 s.
- **Exact next steps:** Run the OS configuration on a lab node and read the `NodeCallAttempt` events for the real cost of each call; if status still hangs, bound the live-adapter section on the node. Consider `node_pull` for the SBE zip when the node has a route to the URL.
