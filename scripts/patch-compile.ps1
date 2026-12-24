# scripts/patch-compile.ps1 —— 修上游新引入的编译错误（不改上游仓库）
#
# 背景：源码仓库没有可用的 CI，2026-12-19 的两次提交让 tgstation.dme 在
# BYOND 516.1689 下编译不过，导致打包流水线自 12-19 05:00 起连续失败。
#
# 两处（都在我们没碰过的文件里，与大厅补丁无关）：
#   1. code/modules/mob/living/living.dm
#        #ifdef DMRUN
#            if(emit_bump_signals)
#        #endif
#            for(var/thing in diseases)
#      未定义 DMRUN 时，#ifdef 整段被去掉，for 的缩进就孤立了 → 语法错误。
#      修法：补一个 #else 分支，让未定义 DMRUN 时条件恒真（语义与上游意图一致）。
#
#   2. code/modules/admin/view_variables/view_variables.dm
#        var/cached = vv_refs[dmrun_vv_lookup_ref]
#        if(isdatum(cached) && QDELETED(cached))
#      QDELETED(X) 展开成 X.gc_destroyed，而 cached 是**未标注类型**的局部变量，
#      DM 无法在编译期解析该成员 → "undefined var"。
#      修法：`isdatum(cached)` 已保证是 datum，直接把检查写成 cached:gc_destroyed
#      （`:` 是 DM 的动态成员访问，跳过编译期类型检查）。
#      如果上游/分支已经给 cached 标注了 /datum 并保留 QDELETED(cached)，
#      脚本直接 skip，不再改写成 `:`。
#
#   3. BYOND 516.1692+ 的 global.vars 空键回归（运行时，不是编译错误）
#      遍历 global.vars 时可能拿到 null 键，`global.vars[null]` 会 bad index；
#      Master.New() 因此中止，子系统/全局列表都没初始化，随后所有 /client/New
#      都报 bad index。修法：在六个已知遍历处补 `if(isnull(key)) continue`。
#
# 这些补丁都幂等；上游修复后模式匹配不到，脚本会打印 skip 而不是失败。
#
# 用法：./pack/scripts/patch-compile.ps1 -SrcDir src

[CmdletBinding()]
param([string]$SrcDir = 'src')

$ErrorActionPreference = 'Stop'

$globalVarsFiles = @(
  'code/controllers/admin.dm',
  'code/controllers/failsafe.dm',
  'code/controllers/master.dm',
  'code/controllers/subsystem/timer.dm',
  'code/modules/admin/view_variables/reference_tracking.dm',
  'code/modules/unit_tests/find_reference_sanity.dm'
)

function Add-GlobalVarsNullGuards {
  param([string]$Path)
  $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
  $nl = if ($text -match "`r`n") { "`r`n" } else { "`n" }
  $pat = '(?m)^([ \t]*)for\s*\(\s*var/(\w+)\s+in\s+global\.vars\s*\)[ \t]*\r?\n'
  $loopMatches = [regex]::Matches($text, $pat)
  if ($loopMatches.Count -eq 0) { return 0 }
  $changed = 0
  for ($i = $loopMatches.Count - 1; $i -ge 0; $i--) {
    $m = $loopMatches[$i]
    $var = $m.Groups[2].Value
    $after = $text.Substring($m.Index + $m.Length)
    $guardPat = '^[ \t]*if\s*\(\s*isnull\(\s*' + [regex]::Escape($var) + '\s*\)\s*\)'
    if ($after -match $guardPat) { continue }
    $ind = $m.Groups[1].Value
    $guard = $ind + "`tif(isnull($var))$nl" + $ind + "`t`tcontinue$nl"
    $text = $text.Insert($m.Index + $m.Length, $guard)
    $changed++
  }
  if ($changed -gt 0) {
    [IO.File]::WriteAllText($Path, $text, (New-Object Text.UTF8Encoding($false)))
  }
  return $changed
}

function Test-GlobalVarsNullGuards {
  param([string]$Path)
  $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
  $pat = '(?m)^([ \t]*)for\s*\(\s*var/(\w+)\s+in\s+global\.vars\s*\)[ \t]*\r?\n'
  foreach ($m in [regex]::Matches($text, $pat)) {
    $var = $m.Groups[2].Value
    $after = $text.Substring($m.Index + $m.Length)
    $guardPat = '^[ \t]*if\s*\(\s*isnull\(\s*' + [regex]::Escape($var) + '\s*\)\s*\)'
    if ($after -notmatch $guardPat) { return $false }
  }
  return $true
}

$living = Join-Path $SrcDir 'code/modules/mob/living/living.dm'
$vv     = Join-Path $SrcDir 'code/modules/admin/view_variables/view_variables.dm'
foreach ($f in @($living, $vv)) {
  if (-not (Test-Path $f)) { throw "patch-compile: 找不到 $f" }
}

# ---------- 1. living.dm：给 #ifdef DMRUN 补 #else ----------
$t = [IO.File]::ReadAllText($living, [Text.Encoding]::UTF8)
if ($t -match 'if\(1\)\s*\r?\n#endif') {
  Write-Host '  [skip] living.dm 已带 DMRUN 的 #else 分支'
} else {
  $pat = '(?m)^#ifdef DMRUN\r?\n(\s*)if\(emit_bump_signals\)\r?\n#endif'
  $m = [regex]::Match($t, $pat)
  if (-not $m.Success) {
    Write-Host '  [skip] living.dm 没找到 #ifdef DMRUN / if(emit_bump_signals) / #endif 模式（上游可能已修）'
  } else {
    $indent = $m.Groups[1].Value
    $repl = "#ifdef DMRUN`n${indent}if(emit_bump_signals)`n#else`n${indent}if(1)`n#endif"
    $t = $t.Remove($m.Index, $m.Length).Insert($m.Index, $repl)
    [IO.File]::WriteAllText($living, $t, (New-Object Text.UTF8Encoding($false)))
    Write-Host '  [ok] living.dm: 已为 DMRUN 分支补上 #else（未定义时条件恒真）'
  }
}

# ---------- 2. view_variables.dm：未标注类型的 cached.gc_destroyed ----------
$t2 = [IO.File]::ReadAllText($vv, [Text.Encoding]::UTF8)
if ($t2 -match 'var/datum/cached\s*=\s*vv_refs\[dmrun_vv_lookup_ref\]') {
  Write-Host '  [skip] view_variables.dm 已把 cached 标注为 /datum'
} elseif ($t2 -match 'cached:gc_destroyed') {
  Write-Host '  [skip] view_variables.dm 已改用 cached:gc_destroyed'
} else {
  $pat2 = '(?m)^(\s*)if\(isdatum\(cached\) && QDELETED\(cached\)\)'
  $m2 = [regex]::Match($t2, $pat2)
  if (-not $m2.Success) {
    Write-Host '  [skip] view_variables.dm 没找到 isdatum(cached) && QDELETED(cached)（上游可能已修）'
  } else {
    $ind2 = $m2.Groups[1].Value
    $repl2 = $ind2 + 'if(isdatum(cached) && cached:gc_destroyed)'
    $t2 = $t2.Remove($m2.Index, $m2.Length).Insert($m2.Index, $repl2)
    [IO.File]::WriteAllText($vv, $t2, (New-Object Text.UTF8Encoding($false)))
    Write-Host '  [ok] view_variables.dm: QDELETED(cached) 改为 cached:gc_destroyed'
  }
}

# ---------- 3. BYOND 516.1692+：global.vars 空键回归 ----------
foreach ($rel in $globalVarsFiles) {
  $f = Join-Path $SrcDir $rel
  if (-not (Test-Path $f)) {
    Write-Host "  [skip] $rel 不存在"
    continue
  }
  $n = Add-GlobalVarsNullGuards $f
  if ($n -gt 0) {
    Write-Host "  [ok] ${rel}: 已给 $n 处 global.vars 遍历补 isnull 跳过"
  } else {
    Write-Host "  [skip] $rel 无需补 global.vars null 守卫"
  }
}

# ---------- 4. 自检 ----------
# 判据是"已知的坏模式不再存在"，无论它是被本脚本改掉的，还是上游自己修好的。
$lAfter = [IO.File]::ReadAllText($living, [Text.Encoding]::UTF8)
$vAfter = [IO.File]::ReadAllText($vv, [Text.Encoding]::UTF8)
if ($lAfter -match '(?m)^#ifdef DMRUN\r?\n\s*if\(emit_bump_signals\)\r?\n#endif') {
  throw '自检失败：living.dm 的 #ifdef DMRUN 仍没有 #else 分支'
}
if (($vAfter -match '(?m)^\s*if\(isdatum\(cached\) && QDELETED\(cached\)\)') -and ($vAfter -notmatch 'var/datum/cached\s*=\s*vv_refs\[dmrun_vv_lookup_ref\]')) {
  throw '自检失败：view_variables.dm 里仍有未标注类型的 QDELETED(cached)'
}
foreach ($rel in $globalVarsFiles) {
  $f = Join-Path $SrcDir $rel
  if ((Test-Path $f) -and -not (Test-GlobalVarsNullGuards $f)) {
    throw "自检失败：$rel 仍有未跳过 null 键的 global.vars 遍历"
  }
}
Write-Host '  [verify] 编译补丁自检通过'
