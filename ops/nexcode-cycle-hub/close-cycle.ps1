param(
  [ValidateSet("status","load","close","close-all","verify-all")]
  [string]$Action = "status",
  [ValidateRange(0,20)]
  [int]$Block = 0,
  [string]$Source = "",
  [string]$Marker = "",
  [string]$Note = "",
  [switch]$Push
)
$ErrorActionPreference = "Stop"
$Repo = "$env:USERPROFILE\nexcode-mater-template"
$Hub  = Join-Path $Repo "ops\nexcode-cycle-hub"
$StatusPath = Join-Path $Hub "block-status.json"
$GlobalInbox = Join-Path $env:USERPROFILE "nexcode-inbox"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$SecretRegex = '(?i)(^\.env($|\.)|\.(key|sig|pem|pfx|p12|crt|cer|der|jks|keystore|db|sqlite|sqlite3|wal|shm|log)$|id_(rsa|ed25519|ecdsa)$)'
$TextExts = @('.py','.sql','.rsc','.rules','.local','.json','.md','.txt','.sh','.yml','.yaml','.csv','.xml','.conf','.ini','.toml','.js','.ts','.html','.css')

function Write-Lf {
  param([string]$Path, [string]$Content)
  $dir = Split-Path -Parent $Path
  if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $lf = $Content.Replace("`r`n","`n").Replace("`r","`n")
  if ($lf.Length -gt 0 -and -not $lf.EndsWith("`n")) { $lf += "`n" }
  [System.IO.File]::WriteAllText($Path, $lf, $Utf8NoBom)
}

function Assert-SafeDir {
  param([string]$DirPath)
  if (-not (Test-Path $DirPath)) { return }
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($_.Name -match $SecretRegex) {
      throw "BLOQUEADO POR CERO-SECRETOS (nombre): $($_.FullName)"
    }
    if ($_.Length -lt 2097152) {
      $sample = [System.IO.File]::ReadAllText($_.FullName, $Utf8NoBom)
      if ($sample -match '-----BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----') {
        throw "BLOQUEADO POR CERO-SECRETOS (clave privada): $($_.FullName)"
      }
    }
  }
}

function Normalize-DirLf {
  param([string]$DirPath)
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($TextExts -contains $_.Extension.ToLowerInvariant()) {
      $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
      $hasNull = $false
      foreach ($b in $bytes) { if ($b -eq 0) { $hasNull = $true; break } }
      if (-not $hasNull) {
        $txt = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
        Write-Lf $_.FullName $txt
      }
    }
  }
}

function Invoke-CloseBlock {
  param([int]$Num, [string]$Mk, [string]$Nt)
  $id = ("bloque-{0:D2}" -f $Num)
  $tier = if ($Num -ge 15) { "SPECIAL" } else { "STANDARD" }
  $bRoot = Join-Path $Repo "control\bloques\$id"
  $inbox = Join-Path $bRoot "inbox"
  $verif = Join-Path $bRoot "verified"
  $rcpts = Join-Path $bRoot "receipts"
  $arch  = Join-Path $bRoot "archive"

  Assert-SafeDir $inbox
  Assert-SafeDir $verif

  $inBase = $inbox.TrimEnd('\') + '\'
  Get-ChildItem $inbox -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    $rel = $_.FullName.Substring($inBase.Length)
    $dst = Join-Path $verif $rel
    $dstDir = Split-Path -Parent $dst
    if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    Move-Item -Path $_.FullName -Destination $dst -Force
  }

  Normalize-DirLf $verif
  $vFiles = @(Get-ChildItem $verif -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | Sort-Object FullName)
  $vBase = $verif.TrimEnd('\') + '\'
  $shaLines = [System.Collections.Generic.List[string]]::new()
  foreach ($vf in $vFiles) {
    $relUnix = $vf.FullName.Substring($vBase.Length).Replace('\','/')
    $h = (Get-FileHash -Path $vf.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    [void]$shaLines.Add("$h  ../verified/$relUnix")
  }

  $manifestSha = $null
  $latestShaPath = Join-Path $rcpts "latest-files.sha256"
  if ($shaLines.Count -gt 0) {
    Write-Lf $latestShaPath ($shaLines -join "`n")
    $manifestSha = (Get-FileHash -Path $latestShaPath -Algorithm SHA256).Hash.ToLowerInvariant()
  }

  $tsFile = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
  $tsIso  = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
  $board  = Get-Content $StatusPath -Raw | ConvertFrom-Json
  $entry  = $board.blocks.$id
  $finalMarker = if ($Mk) { $Mk } else { $entry.marker }

  $rcptName = "close-$tsFile.json"
  $rcptObj = [ordered]@{
    org = "NEXCODE Interactive S.A.S."
    block = $id
    tier = $tier
    status = "CYCLE_CLOSED"
    marker = $finalMarker
    note = if ($Nt) { $Nt } else { "Cierre automatizado desde Windows PowerShell" }
    file_count = $vFiles.Count
    manifest_sha256 = $manifestSha
    node = "WINDOWS"
    secrets_included = $false
    closed_utc = $tsIso
  }
  $rcptPath = Join-Path $rcpts $rcptName
  Write-Lf $rcptPath ($rcptObj | ConvertTo-Json -Depth 6)
  $rcptHash = (Get-FileHash -Path $rcptPath -Algorithm SHA256).Hash.ToLowerInvariant()
  Write-Lf "$rcptPath.sha256" "$rcptHash  $rcptName"
  Copy-Item -Path $rcptPath -Destination (Join-Path $arch $rcptName) -Force

  $entry.status = "CYCLE_CLOSED"
  $entry.marker = $finalMarker
  $entry.files_verified = $vFiles.Count
  $entry.last_manifest_sha256 = $manifestSha
  $entry.last_receipt = $rcptName
  $entry.last_closed_utc = $tsIso
  $board.updated_utc = $tsIso
  Write-Lf $StatusPath ($board | ConvertTo-Json -Depth 8)
  Write-Host "CLOSED $id ($tier) files=$($vFiles.Count) receipt=$rcptName"
}

function Invoke-VerifyAll {
  $bad = 0
  $checked = 0
  $shaFiles = @()
  if (Test-Path (Join-Path $Repo "ops\nexcode-os-v7")) {
    $shaFiles += Get-ChildItem (Join-Path $Repo "ops\nexcode-os-v7") -Recurse -File -Filter "*.sha256"
  }
  $shaFiles += Get-ChildItem (Join-Path $Repo "control\bloques") -Recurse -File -Filter "*.sha256" | Where-Object { $_.Directory.Name -eq "receipts" }
  foreach ($sf in ($shaFiles | Sort-Object FullName)) {
    foreach ($line in (Get-Content $sf.FullName)) {
      if ([string]::IsNullOrWhiteSpace($line)) { continue }
      if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
        $checked++
        $exp = $Matches[1].ToLowerInvariant()
        $rel = $Matches[2].Trim() -replace '/', '\'
        $tgt = Join-Path $sf.DirectoryName $rel
        if (-not (Test-Path $tgt -PathType Leaf)) { Write-Host "MISSING $tgt"; $bad++; continue }
        $act = (Get-FileHash -Path $tgt -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($act -ne $exp) { Write-Host "DIFF $tgt"; $bad++ }
      }
    }
  }
  $tracked = git -C $Repo ls-files
  $secHits = @($tracked | Where-Object { param(
  [ValidateSet("status","load","close","close-all","verify-all")]
  [string]$Action = "status",
  [ValidateRange(0,20)]
  [int]$Block = 0,
  [string]$Source = "",
  [string]$Marker = "",
  [string]$Note = "",
  [switch]$Push
)
$ErrorActionPreference = "Stop"
$Repo = "$env:USERPROFILE\nexcode-mater-template"
$Hub  = Join-Path $Repo "ops\nexcode-cycle-hub"
$StatusPath = Join-Path $Hub "block-status.json"
$GlobalInbox = Join-Path $env:USERPROFILE "nexcode-inbox"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$SecretRegex = '(?i)(^\.env($|\.)|\.(key|sig|pem|pfx|p12|crt|cer|der|jks|keystore|db|sqlite|sqlite3|wal|shm|log)$|id_(rsa|ed25519|ecdsa)$)'
$TextExts = @('.py','.sql','.rsc','.rules','.local','.json','.md','.txt','.sh','.yml','.yaml','.csv','.xml','.conf','.ini','.toml','.js','.ts','.html','.css')

function Write-Lf {
  param([string]$Path, [string]$Content)
  $dir = Split-Path -Parent $Path
  if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $lf = $Content.Replace("`r`n","`n").Replace("`r","`n")
  if ($lf.Length -gt 0 -and -not $lf.EndsWith("`n")) { $lf += "`n" }
  [System.IO.File]::WriteAllText($Path, $lf, $Utf8NoBom)
}

function Assert-SafeDir {
  param([string]$DirPath)
  if (-not (Test-Path $DirPath)) { return }
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($_.Name -match $SecretRegex) {
      throw "BLOQUEADO POR CERO-SECRETOS (nombre): $($_.FullName)"
    }
    if ($_.Length -lt 2097152) {
      $sample = [System.IO.File]::ReadAllText($_.FullName, $Utf8NoBom)
      if ($sample -match '-----BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----') {
        throw "BLOQUEADO POR CERO-SECRETOS (clave privada): $($_.FullName)"
      }
    }
  }
}

function Normalize-DirLf {
  param([string]$DirPath)
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($TextExts -contains $_.Extension.ToLowerInvariant()) {
      $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
      $hasNull = $false
      foreach ($b in $bytes) { if ($b -eq 0) { $hasNull = $true; break } }
      if (-not $hasNull) {
        $txt = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
        Write-Lf $_.FullName $txt
      }
    }
  }
}

function Invoke-CloseBlock {
  param([int]$Num, [string]$Mk, [string]$Nt)
  $id = ("bloque-{0:D2}" -f $Num)
  $tier = if ($Num -ge 15) { "SPECIAL" } else { "STANDARD" }
  $bRoot = Join-Path $Repo "control\bloques\$id"
  $inbox = Join-Path $bRoot "inbox"
  $verif = Join-Path $bRoot "verified"
  $rcpts = Join-Path $bRoot "receipts"
  $arch  = Join-Path $bRoot "archive"

  Assert-SafeDir $inbox
  Assert-SafeDir $verif

  $inBase = $inbox.TrimEnd('\') + '\'
  Get-ChildItem $inbox -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    $rel = $_.FullName.Substring($inBase.Length)
    $dst = Join-Path $verif $rel
    $dstDir = Split-Path -Parent $dst
    if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    Move-Item -Path $_.FullName -Destination $dst -Force
  }

  Normalize-DirLf $verif
  $vFiles = @(Get-ChildItem $verif -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | Sort-Object FullName)
  $vBase = $verif.TrimEnd('\') + '\'
  $shaLines = [System.Collections.Generic.List[string]]::new()
  foreach ($vf in $vFiles) {
    $relUnix = $vf.FullName.Substring($vBase.Length).Replace('\','/')
    $h = (Get-FileHash -Path $vf.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    [void]$shaLines.Add("$h  ../verified/$relUnix")
  }

  $manifestSha = $null
  $latestShaPath = Join-Path $rcpts "latest-files.sha256"
  if ($shaLines.Count -gt 0) {
    Write-Lf $latestShaPath ($shaLines -join "`n")
    $manifestSha = (Get-FileHash -Path $latestShaPath -Algorithm SHA256).Hash.ToLowerInvariant()
  }

  $tsFile = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
  $tsIso  = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
  $board  = Get-Content $StatusPath -Raw | ConvertFrom-Json
  $entry  = $board.blocks.$id
  $finalMarker = if ($Mk) { $Mk } else { $entry.marker }

  $rcptName = "close-$tsFile.json"
  $rcptObj = [ordered]@{
    org = "NEXCODE Interactive S.A.S."
    block = $id
    tier = $tier
    status = "CYCLE_CLOSED"
    marker = $finalMarker
    note = if ($Nt) { $Nt } else { "Cierre automatizado desde Windows PowerShell" }
    file_count = $vFiles.Count
    manifest_sha256 = $manifestSha
    node = "WINDOWS"
    secrets_included = $false
    closed_utc = $tsIso
  }
  $rcptPath = Join-Path $rcpts $rcptName
  Write-Lf $rcptPath ($rcptObj | ConvertTo-Json -Depth 6)
  $rcptHash = (Get-FileHash -Path $rcptPath -Algorithm SHA256).Hash.ToLowerInvariant()
  Write-Lf "$rcptPath.sha256" "$rcptHash  $rcptName"
  Copy-Item -Path $rcptPath -Destination (Join-Path $arch $rcptName) -Force

  $entry.status = "CYCLE_CLOSED"
  $entry.marker = $finalMarker
  $entry.files_verified = $vFiles.Count
  $entry.last_manifest_sha256 = $manifestSha
  $entry.last_receipt = $rcptName
  $entry.last_closed_utc = $tsIso
  $board.updated_utc = $tsIso
  Write-Lf $StatusPath ($board | ConvertTo-Json -Depth 8)
  Write-Host "CLOSED $id ($tier) files=$($vFiles.Count) receipt=$rcptName"
}

function Invoke-VerifyAll {
  $bad = 0
  $checked = 0
  $shaFiles = @()
  if (Test-Path (Join-Path $Repo "ops\nexcode-os-v7")) {
    $shaFiles += Get-ChildItem (Join-Path $Repo "ops\nexcode-os-v7") -Recurse -File -Filter "*.sha256"
  }
  $shaFiles += Get-ChildItem (Join-Path $Repo "control\bloques") -Recurse -File -Filter "*.sha256" | Where-Object { $_.Directory.Name -eq "receipts" }
  foreach ($sf in ($shaFiles | Sort-Object FullName)) {
    foreach ($line in (Get-Content $sf.FullName)) {
      if ([string]::IsNullOrWhiteSpace($line)) { continue }
      if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
        $checked++
        $exp = $Matches[1].ToLowerInvariant()
        $rel = $Matches[2].Trim() -replace '/', '\'
        $tgt = Join-Path $sf.DirectoryName $rel
        if (-not (Test-Path $tgt -PathType Leaf)) { Write-Host "MISSING $tgt"; $bad++; continue }
        $act = (Get-FileHash -Path $tgt -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($act -ne $exp) { Write-Host "DIFF $tgt"; $bad++ }
      }
    }
  }
  $tracked = git -C $Repo ls-files
  $secHits = @($tracked | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
  Write-Host "VERIFY_CHECKED=$checked BAD_HASHES=$bad SECRETS_TRACKED=$($secHits.Count)"
  if ($secHits.Count -gt 0) { $secHits | ForEach-Object { Write-Host "SECRET_HIT $_" } }
  if ($bad -gt 0 -or $secHits.Count -gt 0) { exit 2 }
}

switch ($Action) {
  "status" {
    $board = Get-Content $StatusPath -Raw | ConvertFrom-Json
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $e = $board.blocks.$id
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" }).Count
      [pscustomobject]@{
        Bloque = $id
        Tipo = $e.tier
        Estado = $e.status
        Marca = if ($e.marker) { $e.marker } else { "-" }
        Verificados = $e.files_verified
        PendInbox = $pend
        UltCierreUTC = if ($e.last_closed_utc) { $e.last_closed_utc } else { "-" }
      }
    } | Format-Table -AutoSize
  }
  "load" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    $id = ("bloque-{0:D2}" -f $Block)
    $srcDir = if ($Source) { $Source } else { Join-Path $GlobalInbox $id }
    if (-not (Test-Path $srcDir)) { throw "No existe origen: $srcDir" }
    Assert-SafeDir $srcDir
    $dstInbox = Join-Path $Repo "control\bloques\$id\inbox"
    $sBase = (Resolve-Path $srcDir).Path.TrimEnd('\') + '\'
    $count = 0
    Get-ChildItem $srcDir -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
      $rel = $_.FullName.Substring($sBase.Length)
      $dst = Join-Path $dstInbox $rel
      $dDir = Split-Path -Parent $dst
      if (-not (Test-Path $dDir)) { New-Item -ItemType Directory -Path $dDir -Force | Out-Null }
      Copy-Item -Path $_.FullName -Destination $dst -Force
      $count++
    }
    Write-Host "LOADED $count file(s) -> $id/inbox"
  }
  "close" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    Invoke-CloseBlock -Num $Block -Mk $Marker -Nt $Note
    Invoke-VerifyAll
    if ($Push) {
      $id = ("bloque-{0:D2}" -f $Block)
      git -C $Repo add "control/bloques/$id/verified" "control/bloques/$id/receipts" "control/bloques/$id/archive" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close $id cycle"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "close-all" {
    $closedAny = $false
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" })
      if ($pend.Count -gt 0) {
        Invoke-CloseBlock -Num $_ -Mk "" -Nt "Cierre masivo automatico"
        $closedAny = $true
      }
    }
    Invoke-VerifyAll
    if ($Push -and $closedAny) {
      git -C $Repo add "control/bloques" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close ready block cycles"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "verify-all" {
    Invoke-VerifyAll
  }
}
 -notmatch '(^|/)(\.next/dev/logs/|nexcode-logs/)' -and ([System.IO.Path]::GetFileName(param(
  [ValidateSet("status","load","close","close-all","verify-all")]
  [string]$Action = "status",
  [ValidateRange(0,20)]
  [int]$Block = 0,
  [string]$Source = "",
  [string]$Marker = "",
  [string]$Note = "",
  [switch]$Push
)
$ErrorActionPreference = "Stop"
$Repo = "$env:USERPROFILE\nexcode-mater-template"
$Hub  = Join-Path $Repo "ops\nexcode-cycle-hub"
$StatusPath = Join-Path $Hub "block-status.json"
$GlobalInbox = Join-Path $env:USERPROFILE "nexcode-inbox"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$SecretRegex = '(?i)(^\.env($|\.)|\.(key|sig|pem|pfx|p12|crt|cer|der|jks|keystore|db|sqlite|sqlite3|wal|shm|log)$|id_(rsa|ed25519|ecdsa)$)'
$TextExts = @('.py','.sql','.rsc','.rules','.local','.json','.md','.txt','.sh','.yml','.yaml','.csv','.xml','.conf','.ini','.toml','.js','.ts','.html','.css')

function Write-Lf {
  param([string]$Path, [string]$Content)
  $dir = Split-Path -Parent $Path
  if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $lf = $Content.Replace("`r`n","`n").Replace("`r","`n")
  if ($lf.Length -gt 0 -and -not $lf.EndsWith("`n")) { $lf += "`n" }
  [System.IO.File]::WriteAllText($Path, $lf, $Utf8NoBom)
}

function Assert-SafeDir {
  param([string]$DirPath)
  if (-not (Test-Path $DirPath)) { return }
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($_.Name -match $SecretRegex) {
      throw "BLOQUEADO POR CERO-SECRETOS (nombre): $($_.FullName)"
    }
    if ($_.Length -lt 2097152) {
      $sample = [System.IO.File]::ReadAllText($_.FullName, $Utf8NoBom)
      if ($sample -match '-----BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----') {
        throw "BLOQUEADO POR CERO-SECRETOS (clave privada): $($_.FullName)"
      }
    }
  }
}

function Normalize-DirLf {
  param([string]$DirPath)
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($TextExts -contains $_.Extension.ToLowerInvariant()) {
      $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
      $hasNull = $false
      foreach ($b in $bytes) { if ($b -eq 0) { $hasNull = $true; break } }
      if (-not $hasNull) {
        $txt = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
        Write-Lf $_.FullName $txt
      }
    }
  }
}

function Invoke-CloseBlock {
  param([int]$Num, [string]$Mk, [string]$Nt)
  $id = ("bloque-{0:D2}" -f $Num)
  $tier = if ($Num -ge 15) { "SPECIAL" } else { "STANDARD" }
  $bRoot = Join-Path $Repo "control\bloques\$id"
  $inbox = Join-Path $bRoot "inbox"
  $verif = Join-Path $bRoot "verified"
  $rcpts = Join-Path $bRoot "receipts"
  $arch  = Join-Path $bRoot "archive"

  Assert-SafeDir $inbox
  Assert-SafeDir $verif

  $inBase = $inbox.TrimEnd('\') + '\'
  Get-ChildItem $inbox -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    $rel = $_.FullName.Substring($inBase.Length)
    $dst = Join-Path $verif $rel
    $dstDir = Split-Path -Parent $dst
    if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    Move-Item -Path $_.FullName -Destination $dst -Force
  }

  Normalize-DirLf $verif
  $vFiles = @(Get-ChildItem $verif -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | Sort-Object FullName)
  $vBase = $verif.TrimEnd('\') + '\'
  $shaLines = [System.Collections.Generic.List[string]]::new()
  foreach ($vf in $vFiles) {
    $relUnix = $vf.FullName.Substring($vBase.Length).Replace('\','/')
    $h = (Get-FileHash -Path $vf.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    [void]$shaLines.Add("$h  ../verified/$relUnix")
  }

  $manifestSha = $null
  $latestShaPath = Join-Path $rcpts "latest-files.sha256"
  if ($shaLines.Count -gt 0) {
    Write-Lf $latestShaPath ($shaLines -join "`n")
    $manifestSha = (Get-FileHash -Path $latestShaPath -Algorithm SHA256).Hash.ToLowerInvariant()
  }

  $tsFile = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
  $tsIso  = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
  $board  = Get-Content $StatusPath -Raw | ConvertFrom-Json
  $entry  = $board.blocks.$id
  $finalMarker = if ($Mk) { $Mk } else { $entry.marker }

  $rcptName = "close-$tsFile.json"
  $rcptObj = [ordered]@{
    org = "NEXCODE Interactive S.A.S."
    block = $id
    tier = $tier
    status = "CYCLE_CLOSED"
    marker = $finalMarker
    note = if ($Nt) { $Nt } else { "Cierre automatizado desde Windows PowerShell" }
    file_count = $vFiles.Count
    manifest_sha256 = $manifestSha
    node = "WINDOWS"
    secrets_included = $false
    closed_utc = $tsIso
  }
  $rcptPath = Join-Path $rcpts $rcptName
  Write-Lf $rcptPath ($rcptObj | ConvertTo-Json -Depth 6)
  $rcptHash = (Get-FileHash -Path $rcptPath -Algorithm SHA256).Hash.ToLowerInvariant()
  Write-Lf "$rcptPath.sha256" "$rcptHash  $rcptName"
  Copy-Item -Path $rcptPath -Destination (Join-Path $arch $rcptName) -Force

  $entry.status = "CYCLE_CLOSED"
  $entry.marker = $finalMarker
  $entry.files_verified = $vFiles.Count
  $entry.last_manifest_sha256 = $manifestSha
  $entry.last_receipt = $rcptName
  $entry.last_closed_utc = $tsIso
  $board.updated_utc = $tsIso
  Write-Lf $StatusPath ($board | ConvertTo-Json -Depth 8)
  Write-Host "CLOSED $id ($tier) files=$($vFiles.Count) receipt=$rcptName"
}

function Invoke-VerifyAll {
  $bad = 0
  $checked = 0
  $shaFiles = @()
  if (Test-Path (Join-Path $Repo "ops\nexcode-os-v7")) {
    $shaFiles += Get-ChildItem (Join-Path $Repo "ops\nexcode-os-v7") -Recurse -File -Filter "*.sha256"
  }
  $shaFiles += Get-ChildItem (Join-Path $Repo "control\bloques") -Recurse -File -Filter "*.sha256" | Where-Object { $_.Directory.Name -eq "receipts" }
  foreach ($sf in ($shaFiles | Sort-Object FullName)) {
    foreach ($line in (Get-Content $sf.FullName)) {
      if ([string]::IsNullOrWhiteSpace($line)) { continue }
      if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
        $checked++
        $exp = $Matches[1].ToLowerInvariant()
        $rel = $Matches[2].Trim() -replace '/', '\'
        $tgt = Join-Path $sf.DirectoryName $rel
        if (-not (Test-Path $tgt -PathType Leaf)) { Write-Host "MISSING $tgt"; $bad++; continue }
        $act = (Get-FileHash -Path $tgt -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($act -ne $exp) { Write-Host "DIFF $tgt"; $bad++ }
      }
    }
  }
  $tracked = git -C $Repo ls-files
  $secHits = @($tracked | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
  Write-Host "VERIFY_CHECKED=$checked BAD_HASHES=$bad SECRETS_TRACKED=$($secHits.Count)"
  if ($secHits.Count -gt 0) { $secHits | ForEach-Object { Write-Host "SECRET_HIT $_" } }
  if ($bad -gt 0 -or $secHits.Count -gt 0) { exit 2 }
}

switch ($Action) {
  "status" {
    $board = Get-Content $StatusPath -Raw | ConvertFrom-Json
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $e = $board.blocks.$id
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" }).Count
      [pscustomobject]@{
        Bloque = $id
        Tipo = $e.tier
        Estado = $e.status
        Marca = if ($e.marker) { $e.marker } else { "-" }
        Verificados = $e.files_verified
        PendInbox = $pend
        UltCierreUTC = if ($e.last_closed_utc) { $e.last_closed_utc } else { "-" }
      }
    } | Format-Table -AutoSize
  }
  "load" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    $id = ("bloque-{0:D2}" -f $Block)
    $srcDir = if ($Source) { $Source } else { Join-Path $GlobalInbox $id }
    if (-not (Test-Path $srcDir)) { throw "No existe origen: $srcDir" }
    Assert-SafeDir $srcDir
    $dstInbox = Join-Path $Repo "control\bloques\$id\inbox"
    $sBase = (Resolve-Path $srcDir).Path.TrimEnd('\') + '\'
    $count = 0
    Get-ChildItem $srcDir -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
      $rel = $_.FullName.Substring($sBase.Length)
      $dst = Join-Path $dstInbox $rel
      $dDir = Split-Path -Parent $dst
      if (-not (Test-Path $dDir)) { New-Item -ItemType Directory -Path $dDir -Force | Out-Null }
      Copy-Item -Path $_.FullName -Destination $dst -Force
      $count++
    }
    Write-Host "LOADED $count file(s) -> $id/inbox"
  }
  "close" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    Invoke-CloseBlock -Num $Block -Mk $Marker -Nt $Note
    Invoke-VerifyAll
    if ($Push) {
      $id = ("bloque-{0:D2}" -f $Block)
      git -C $Repo add "control/bloques/$id/verified" "control/bloques/$id/receipts" "control/bloques/$id/archive" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close $id cycle"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "close-all" {
    $closedAny = $false
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" })
      if ($pend.Count -gt 0) {
        Invoke-CloseBlock -Num $_ -Mk "" -Nt "Cierre masivo automatico"
        $closedAny = $true
      }
    }
    Invoke-VerifyAll
    if ($Push -and $closedAny) {
      git -C $Repo add "control/bloques" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close ready block cycles"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "verify-all" {
    Invoke-VerifyAll
  }
}
)) -match $SecretRegex })
  Write-Host "VERIFY_CHECKED=$checked BAD_HASHES=$bad SECRETS_TRACKED=$($secHits.Count)"
  if ($secHits.Count -gt 0) { $secHits | ForEach-Object { Write-Host "SECRET_HIT $_" } }
  if ($bad -gt 0 -or $secHits.Count -gt 0) { exit 2 }
}

switch ($Action) {
  "status" {
    $board = Get-Content $StatusPath -Raw | ConvertFrom-Json
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $e = $board.blocks.$id
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" }).Count
      [pscustomobject]@{
        Bloque = $id
        Tipo = $e.tier
        Estado = $e.status
        Marca = if ($e.marker) { $e.marker } else { "-" }
        Verificados = $e.files_verified
        PendInbox = $pend
        UltCierreUTC = if ($e.last_closed_utc) { $e.last_closed_utc } else { "-" }
      }
    } | Format-Table -AutoSize
  }
  "load" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    $id = ("bloque-{0:D2}" -f $Block)
    $srcDir = if ($Source) { $Source } else { Join-Path $GlobalInbox $id }
    if (-not (Test-Path $srcDir)) { throw "No existe origen: $srcDir" }
    Assert-SafeDir $srcDir
    $dstInbox = Join-Path $Repo "control\bloques\$id\inbox"
    $sBase = (Resolve-Path $srcDir).Path.TrimEnd('\') + '\'
    $count = 0
    Get-ChildItem $srcDir -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
      $rel = $_.FullName.Substring($sBase.Length)
      $dst = Join-Path $dstInbox $rel
      $dDir = Split-Path -Parent $dst
      if (-not (Test-Path $dDir)) { New-Item -ItemType Directory -Path $dDir -Force | Out-Null }
      Copy-Item -Path $_.FullName -Destination $dst -Force
      $count++
    }
    Write-Host "LOADED $count file(s) -> $id/inbox"
  }
  "close" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    Invoke-CloseBlock -Num $Block -Mk $Marker -Nt $Note
    Invoke-VerifyAll
    if ($Push) {
      $id = ("bloque-{0:D2}" -f $Block)
      git -C $Repo add "control/bloques/$id/verified" "control/bloques/$id/receipts" "control/bloques/$id/archive" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { param(
  [ValidateSet("status","load","close","close-all","verify-all")]
  [string]$Action = "status",
  [ValidateRange(0,20)]
  [int]$Block = 0,
  [string]$Source = "",
  [string]$Marker = "",
  [string]$Note = "",
  [switch]$Push
)
$ErrorActionPreference = "Stop"
$Repo = "$env:USERPROFILE\nexcode-mater-template"
$Hub  = Join-Path $Repo "ops\nexcode-cycle-hub"
$StatusPath = Join-Path $Hub "block-status.json"
$GlobalInbox = Join-Path $env:USERPROFILE "nexcode-inbox"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$SecretRegex = '(?i)(^\.env($|\.)|\.(key|sig|pem|pfx|p12|crt|cer|der|jks|keystore|db|sqlite|sqlite3|wal|shm|log)$|id_(rsa|ed25519|ecdsa)$)'
$TextExts = @('.py','.sql','.rsc','.rules','.local','.json','.md','.txt','.sh','.yml','.yaml','.csv','.xml','.conf','.ini','.toml','.js','.ts','.html','.css')

function Write-Lf {
  param([string]$Path, [string]$Content)
  $dir = Split-Path -Parent $Path
  if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $lf = $Content.Replace("`r`n","`n").Replace("`r","`n")
  if ($lf.Length -gt 0 -and -not $lf.EndsWith("`n")) { $lf += "`n" }
  [System.IO.File]::WriteAllText($Path, $lf, $Utf8NoBom)
}

function Assert-SafeDir {
  param([string]$DirPath)
  if (-not (Test-Path $DirPath)) { return }
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($_.Name -match $SecretRegex) {
      throw "BLOQUEADO POR CERO-SECRETOS (nombre): $($_.FullName)"
    }
    if ($_.Length -lt 2097152) {
      $sample = [System.IO.File]::ReadAllText($_.FullName, $Utf8NoBom)
      if ($sample -match '-----BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----') {
        throw "BLOQUEADO POR CERO-SECRETOS (clave privada): $($_.FullName)"
      }
    }
  }
}

function Normalize-DirLf {
  param([string]$DirPath)
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($TextExts -contains $_.Extension.ToLowerInvariant()) {
      $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
      $hasNull = $false
      foreach ($b in $bytes) { if ($b -eq 0) { $hasNull = $true; break } }
      if (-not $hasNull) {
        $txt = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
        Write-Lf $_.FullName $txt
      }
    }
  }
}

function Invoke-CloseBlock {
  param([int]$Num, [string]$Mk, [string]$Nt)
  $id = ("bloque-{0:D2}" -f $Num)
  $tier = if ($Num -ge 15) { "SPECIAL" } else { "STANDARD" }
  $bRoot = Join-Path $Repo "control\bloques\$id"
  $inbox = Join-Path $bRoot "inbox"
  $verif = Join-Path $bRoot "verified"
  $rcpts = Join-Path $bRoot "receipts"
  $arch  = Join-Path $bRoot "archive"

  Assert-SafeDir $inbox
  Assert-SafeDir $verif

  $inBase = $inbox.TrimEnd('\') + '\'
  Get-ChildItem $inbox -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    $rel = $_.FullName.Substring($inBase.Length)
    $dst = Join-Path $verif $rel
    $dstDir = Split-Path -Parent $dst
    if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    Move-Item -Path $_.FullName -Destination $dst -Force
  }

  Normalize-DirLf $verif
  $vFiles = @(Get-ChildItem $verif -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | Sort-Object FullName)
  $vBase = $verif.TrimEnd('\') + '\'
  $shaLines = [System.Collections.Generic.List[string]]::new()
  foreach ($vf in $vFiles) {
    $relUnix = $vf.FullName.Substring($vBase.Length).Replace('\','/')
    $h = (Get-FileHash -Path $vf.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    [void]$shaLines.Add("$h  ../verified/$relUnix")
  }

  $manifestSha = $null
  $latestShaPath = Join-Path $rcpts "latest-files.sha256"
  if ($shaLines.Count -gt 0) {
    Write-Lf $latestShaPath ($shaLines -join "`n")
    $manifestSha = (Get-FileHash -Path $latestShaPath -Algorithm SHA256).Hash.ToLowerInvariant()
  }

  $tsFile = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
  $tsIso  = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
  $board  = Get-Content $StatusPath -Raw | ConvertFrom-Json
  $entry  = $board.blocks.$id
  $finalMarker = if ($Mk) { $Mk } else { $entry.marker }

  $rcptName = "close-$tsFile.json"
  $rcptObj = [ordered]@{
    org = "NEXCODE Interactive S.A.S."
    block = $id
    tier = $tier
    status = "CYCLE_CLOSED"
    marker = $finalMarker
    note = if ($Nt) { $Nt } else { "Cierre automatizado desde Windows PowerShell" }
    file_count = $vFiles.Count
    manifest_sha256 = $manifestSha
    node = "WINDOWS"
    secrets_included = $false
    closed_utc = $tsIso
  }
  $rcptPath = Join-Path $rcpts $rcptName
  Write-Lf $rcptPath ($rcptObj | ConvertTo-Json -Depth 6)
  $rcptHash = (Get-FileHash -Path $rcptPath -Algorithm SHA256).Hash.ToLowerInvariant()
  Write-Lf "$rcptPath.sha256" "$rcptHash  $rcptName"
  Copy-Item -Path $rcptPath -Destination (Join-Path $arch $rcptName) -Force

  $entry.status = "CYCLE_CLOSED"
  $entry.marker = $finalMarker
  $entry.files_verified = $vFiles.Count
  $entry.last_manifest_sha256 = $manifestSha
  $entry.last_receipt = $rcptName
  $entry.last_closed_utc = $tsIso
  $board.updated_utc = $tsIso
  Write-Lf $StatusPath ($board | ConvertTo-Json -Depth 8)
  Write-Host "CLOSED $id ($tier) files=$($vFiles.Count) receipt=$rcptName"
}

function Invoke-VerifyAll {
  $bad = 0
  $checked = 0
  $shaFiles = @()
  if (Test-Path (Join-Path $Repo "ops\nexcode-os-v7")) {
    $shaFiles += Get-ChildItem (Join-Path $Repo "ops\nexcode-os-v7") -Recurse -File -Filter "*.sha256"
  }
  $shaFiles += Get-ChildItem (Join-Path $Repo "control\bloques") -Recurse -File -Filter "*.sha256" | Where-Object { $_.Directory.Name -eq "receipts" }
  foreach ($sf in ($shaFiles | Sort-Object FullName)) {
    foreach ($line in (Get-Content $sf.FullName)) {
      if ([string]::IsNullOrWhiteSpace($line)) { continue }
      if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
        $checked++
        $exp = $Matches[1].ToLowerInvariant()
        $rel = $Matches[2].Trim() -replace '/', '\'
        $tgt = Join-Path $sf.DirectoryName $rel
        if (-not (Test-Path $tgt -PathType Leaf)) { Write-Host "MISSING $tgt"; $bad++; continue }
        $act = (Get-FileHash -Path $tgt -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($act -ne $exp) { Write-Host "DIFF $tgt"; $bad++ }
      }
    }
  }
  $tracked = git -C $Repo ls-files
  $secHits = @($tracked | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
  Write-Host "VERIFY_CHECKED=$checked BAD_HASHES=$bad SECRETS_TRACKED=$($secHits.Count)"
  if ($secHits.Count -gt 0) { $secHits | ForEach-Object { Write-Host "SECRET_HIT $_" } }
  if ($bad -gt 0 -or $secHits.Count -gt 0) { exit 2 }
}

switch ($Action) {
  "status" {
    $board = Get-Content $StatusPath -Raw | ConvertFrom-Json
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $e = $board.blocks.$id
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" }).Count
      [pscustomobject]@{
        Bloque = $id
        Tipo = $e.tier
        Estado = $e.status
        Marca = if ($e.marker) { $e.marker } else { "-" }
        Verificados = $e.files_verified
        PendInbox = $pend
        UltCierreUTC = if ($e.last_closed_utc) { $e.last_closed_utc } else { "-" }
      }
    } | Format-Table -AutoSize
  }
  "load" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    $id = ("bloque-{0:D2}" -f $Block)
    $srcDir = if ($Source) { $Source } else { Join-Path $GlobalInbox $id }
    if (-not (Test-Path $srcDir)) { throw "No existe origen: $srcDir" }
    Assert-SafeDir $srcDir
    $dstInbox = Join-Path $Repo "control\bloques\$id\inbox"
    $sBase = (Resolve-Path $srcDir).Path.TrimEnd('\') + '\'
    $count = 0
    Get-ChildItem $srcDir -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
      $rel = $_.FullName.Substring($sBase.Length)
      $dst = Join-Path $dstInbox $rel
      $dDir = Split-Path -Parent $dst
      if (-not (Test-Path $dDir)) { New-Item -ItemType Directory -Path $dDir -Force | Out-Null }
      Copy-Item -Path $_.FullName -Destination $dst -Force
      $count++
    }
    Write-Host "LOADED $count file(s) -> $id/inbox"
  }
  "close" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    Invoke-CloseBlock -Num $Block -Mk $Marker -Nt $Note
    Invoke-VerifyAll
    if ($Push) {
      $id = ("bloque-{0:D2}" -f $Block)
      git -C $Repo add "control/bloques/$id/verified" "control/bloques/$id/receipts" "control/bloques/$id/archive" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close $id cycle"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "close-all" {
    $closedAny = $false
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" })
      if ($pend.Count -gt 0) {
        Invoke-CloseBlock -Num $_ -Mk "" -Nt "Cierre masivo automatico"
        $closedAny = $true
      }
    }
    Invoke-VerifyAll
    if ($Push -and $closedAny) {
      git -C $Repo add "control/bloques" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close ready block cycles"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "verify-all" {
    Invoke-VerifyAll
  }
}
 -notmatch '(^|/)(\.next/dev/logs/|nexcode-logs/)' -and ([System.IO.Path]::GetFileName(param(
  [ValidateSet("status","load","close","close-all","verify-all")]
  [string]$Action = "status",
  [ValidateRange(0,20)]
  [int]$Block = 0,
  [string]$Source = "",
  [string]$Marker = "",
  [string]$Note = "",
  [switch]$Push
)
$ErrorActionPreference = "Stop"
$Repo = "$env:USERPROFILE\nexcode-mater-template"
$Hub  = Join-Path $Repo "ops\nexcode-cycle-hub"
$StatusPath = Join-Path $Hub "block-status.json"
$GlobalInbox = Join-Path $env:USERPROFILE "nexcode-inbox"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$SecretRegex = '(?i)(^\.env($|\.)|\.(key|sig|pem|pfx|p12|crt|cer|der|jks|keystore|db|sqlite|sqlite3|wal|shm|log)$|id_(rsa|ed25519|ecdsa)$)'
$TextExts = @('.py','.sql','.rsc','.rules','.local','.json','.md','.txt','.sh','.yml','.yaml','.csv','.xml','.conf','.ini','.toml','.js','.ts','.html','.css')

function Write-Lf {
  param([string]$Path, [string]$Content)
  $dir = Split-Path -Parent $Path
  if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $lf = $Content.Replace("`r`n","`n").Replace("`r","`n")
  if ($lf.Length -gt 0 -and -not $lf.EndsWith("`n")) { $lf += "`n" }
  [System.IO.File]::WriteAllText($Path, $lf, $Utf8NoBom)
}

function Assert-SafeDir {
  param([string]$DirPath)
  if (-not (Test-Path $DirPath)) { return }
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($_.Name -match $SecretRegex) {
      throw "BLOQUEADO POR CERO-SECRETOS (nombre): $($_.FullName)"
    }
    if ($_.Length -lt 2097152) {
      $sample = [System.IO.File]::ReadAllText($_.FullName, $Utf8NoBom)
      if ($sample -match '-----BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----') {
        throw "BLOQUEADO POR CERO-SECRETOS (clave privada): $($_.FullName)"
      }
    }
  }
}

function Normalize-DirLf {
  param([string]$DirPath)
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($TextExts -contains $_.Extension.ToLowerInvariant()) {
      $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
      $hasNull = $false
      foreach ($b in $bytes) { if ($b -eq 0) { $hasNull = $true; break } }
      if (-not $hasNull) {
        $txt = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
        Write-Lf $_.FullName $txt
      }
    }
  }
}

function Invoke-CloseBlock {
  param([int]$Num, [string]$Mk, [string]$Nt)
  $id = ("bloque-{0:D2}" -f $Num)
  $tier = if ($Num -ge 15) { "SPECIAL" } else { "STANDARD" }
  $bRoot = Join-Path $Repo "control\bloques\$id"
  $inbox = Join-Path $bRoot "inbox"
  $verif = Join-Path $bRoot "verified"
  $rcpts = Join-Path $bRoot "receipts"
  $arch  = Join-Path $bRoot "archive"

  Assert-SafeDir $inbox
  Assert-SafeDir $verif

  $inBase = $inbox.TrimEnd('\') + '\'
  Get-ChildItem $inbox -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    $rel = $_.FullName.Substring($inBase.Length)
    $dst = Join-Path $verif $rel
    $dstDir = Split-Path -Parent $dst
    if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    Move-Item -Path $_.FullName -Destination $dst -Force
  }

  Normalize-DirLf $verif
  $vFiles = @(Get-ChildItem $verif -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | Sort-Object FullName)
  $vBase = $verif.TrimEnd('\') + '\'
  $shaLines = [System.Collections.Generic.List[string]]::new()
  foreach ($vf in $vFiles) {
    $relUnix = $vf.FullName.Substring($vBase.Length).Replace('\','/')
    $h = (Get-FileHash -Path $vf.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    [void]$shaLines.Add("$h  ../verified/$relUnix")
  }

  $manifestSha = $null
  $latestShaPath = Join-Path $rcpts "latest-files.sha256"
  if ($shaLines.Count -gt 0) {
    Write-Lf $latestShaPath ($shaLines -join "`n")
    $manifestSha = (Get-FileHash -Path $latestShaPath -Algorithm SHA256).Hash.ToLowerInvariant()
  }

  $tsFile = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
  $tsIso  = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
  $board  = Get-Content $StatusPath -Raw | ConvertFrom-Json
  $entry  = $board.blocks.$id
  $finalMarker = if ($Mk) { $Mk } else { $entry.marker }

  $rcptName = "close-$tsFile.json"
  $rcptObj = [ordered]@{
    org = "NEXCODE Interactive S.A.S."
    block = $id
    tier = $tier
    status = "CYCLE_CLOSED"
    marker = $finalMarker
    note = if ($Nt) { $Nt } else { "Cierre automatizado desde Windows PowerShell" }
    file_count = $vFiles.Count
    manifest_sha256 = $manifestSha
    node = "WINDOWS"
    secrets_included = $false
    closed_utc = $tsIso
  }
  $rcptPath = Join-Path $rcpts $rcptName
  Write-Lf $rcptPath ($rcptObj | ConvertTo-Json -Depth 6)
  $rcptHash = (Get-FileHash -Path $rcptPath -Algorithm SHA256).Hash.ToLowerInvariant()
  Write-Lf "$rcptPath.sha256" "$rcptHash  $rcptName"
  Copy-Item -Path $rcptPath -Destination (Join-Path $arch $rcptName) -Force

  $entry.status = "CYCLE_CLOSED"
  $entry.marker = $finalMarker
  $entry.files_verified = $vFiles.Count
  $entry.last_manifest_sha256 = $manifestSha
  $entry.last_receipt = $rcptName
  $entry.last_closed_utc = $tsIso
  $board.updated_utc = $tsIso
  Write-Lf $StatusPath ($board | ConvertTo-Json -Depth 8)
  Write-Host "CLOSED $id ($tier) files=$($vFiles.Count) receipt=$rcptName"
}

function Invoke-VerifyAll {
  $bad = 0
  $checked = 0
  $shaFiles = @()
  if (Test-Path (Join-Path $Repo "ops\nexcode-os-v7")) {
    $shaFiles += Get-ChildItem (Join-Path $Repo "ops\nexcode-os-v7") -Recurse -File -Filter "*.sha256"
  }
  $shaFiles += Get-ChildItem (Join-Path $Repo "control\bloques") -Recurse -File -Filter "*.sha256" | Where-Object { $_.Directory.Name -eq "receipts" }
  foreach ($sf in ($shaFiles | Sort-Object FullName)) {
    foreach ($line in (Get-Content $sf.FullName)) {
      if ([string]::IsNullOrWhiteSpace($line)) { continue }
      if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
        $checked++
        $exp = $Matches[1].ToLowerInvariant()
        $rel = $Matches[2].Trim() -replace '/', '\'
        $tgt = Join-Path $sf.DirectoryName $rel
        if (-not (Test-Path $tgt -PathType Leaf)) { Write-Host "MISSING $tgt"; $bad++; continue }
        $act = (Get-FileHash -Path $tgt -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($act -ne $exp) { Write-Host "DIFF $tgt"; $bad++ }
      }
    }
  }
  $tracked = git -C $Repo ls-files
  $secHits = @($tracked | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
  Write-Host "VERIFY_CHECKED=$checked BAD_HASHES=$bad SECRETS_TRACKED=$($secHits.Count)"
  if ($secHits.Count -gt 0) { $secHits | ForEach-Object { Write-Host "SECRET_HIT $_" } }
  if ($bad -gt 0 -or $secHits.Count -gt 0) { exit 2 }
}

switch ($Action) {
  "status" {
    $board = Get-Content $StatusPath -Raw | ConvertFrom-Json
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $e = $board.blocks.$id
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" }).Count
      [pscustomobject]@{
        Bloque = $id
        Tipo = $e.tier
        Estado = $e.status
        Marca = if ($e.marker) { $e.marker } else { "-" }
        Verificados = $e.files_verified
        PendInbox = $pend
        UltCierreUTC = if ($e.last_closed_utc) { $e.last_closed_utc } else { "-" }
      }
    } | Format-Table -AutoSize
  }
  "load" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    $id = ("bloque-{0:D2}" -f $Block)
    $srcDir = if ($Source) { $Source } else { Join-Path $GlobalInbox $id }
    if (-not (Test-Path $srcDir)) { throw "No existe origen: $srcDir" }
    Assert-SafeDir $srcDir
    $dstInbox = Join-Path $Repo "control\bloques\$id\inbox"
    $sBase = (Resolve-Path $srcDir).Path.TrimEnd('\') + '\'
    $count = 0
    Get-ChildItem $srcDir -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
      $rel = $_.FullName.Substring($sBase.Length)
      $dst = Join-Path $dstInbox $rel
      $dDir = Split-Path -Parent $dst
      if (-not (Test-Path $dDir)) { New-Item -ItemType Directory -Path $dDir -Force | Out-Null }
      Copy-Item -Path $_.FullName -Destination $dst -Force
      $count++
    }
    Write-Host "LOADED $count file(s) -> $id/inbox"
  }
  "close" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    Invoke-CloseBlock -Num $Block -Mk $Marker -Nt $Note
    Invoke-VerifyAll
    if ($Push) {
      $id = ("bloque-{0:D2}" -f $Block)
      git -C $Repo add "control/bloques/$id/verified" "control/bloques/$id/receipts" "control/bloques/$id/archive" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close $id cycle"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "close-all" {
    $closedAny = $false
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" })
      if ($pend.Count -gt 0) {
        Invoke-CloseBlock -Num $_ -Mk "" -Nt "Cierre masivo automatico"
        $closedAny = $true
      }
    }
    Invoke-VerifyAll
    if ($Push -and $closedAny) {
      git -C $Repo add "control/bloques" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close ready block cycles"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "verify-all" {
    Invoke-VerifyAll
  }
}
)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close $id cycle"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "close-all" {
    $closedAny = $false
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" })
      if ($pend.Count -gt 0) {
        Invoke-CloseBlock -Num $_ -Mk "" -Nt "Cierre masivo automatico"
        $closedAny = $true
      }
    }
    Invoke-VerifyAll
    if ($Push -and $closedAny) {
      git -C $Repo add "control/bloques" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { param(
  [ValidateSet("status","load","close","close-all","verify-all")]
  [string]$Action = "status",
  [ValidateRange(0,20)]
  [int]$Block = 0,
  [string]$Source = "",
  [string]$Marker = "",
  [string]$Note = "",
  [switch]$Push
)
$ErrorActionPreference = "Stop"
$Repo = "$env:USERPROFILE\nexcode-mater-template"
$Hub  = Join-Path $Repo "ops\nexcode-cycle-hub"
$StatusPath = Join-Path $Hub "block-status.json"
$GlobalInbox = Join-Path $env:USERPROFILE "nexcode-inbox"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$SecretRegex = '(?i)(^\.env($|\.)|\.(key|sig|pem|pfx|p12|crt|cer|der|jks|keystore|db|sqlite|sqlite3|wal|shm|log)$|id_(rsa|ed25519|ecdsa)$)'
$TextExts = @('.py','.sql','.rsc','.rules','.local','.json','.md','.txt','.sh','.yml','.yaml','.csv','.xml','.conf','.ini','.toml','.js','.ts','.html','.css')

function Write-Lf {
  param([string]$Path, [string]$Content)
  $dir = Split-Path -Parent $Path
  if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $lf = $Content.Replace("`r`n","`n").Replace("`r","`n")
  if ($lf.Length -gt 0 -and -not $lf.EndsWith("`n")) { $lf += "`n" }
  [System.IO.File]::WriteAllText($Path, $lf, $Utf8NoBom)
}

function Assert-SafeDir {
  param([string]$DirPath)
  if (-not (Test-Path $DirPath)) { return }
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($_.Name -match $SecretRegex) {
      throw "BLOQUEADO POR CERO-SECRETOS (nombre): $($_.FullName)"
    }
    if ($_.Length -lt 2097152) {
      $sample = [System.IO.File]::ReadAllText($_.FullName, $Utf8NoBom)
      if ($sample -match '-----BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----') {
        throw "BLOQUEADO POR CERO-SECRETOS (clave privada): $($_.FullName)"
      }
    }
  }
}

function Normalize-DirLf {
  param([string]$DirPath)
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($TextExts -contains $_.Extension.ToLowerInvariant()) {
      $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
      $hasNull = $false
      foreach ($b in $bytes) { if ($b -eq 0) { $hasNull = $true; break } }
      if (-not $hasNull) {
        $txt = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
        Write-Lf $_.FullName $txt
      }
    }
  }
}

function Invoke-CloseBlock {
  param([int]$Num, [string]$Mk, [string]$Nt)
  $id = ("bloque-{0:D2}" -f $Num)
  $tier = if ($Num -ge 15) { "SPECIAL" } else { "STANDARD" }
  $bRoot = Join-Path $Repo "control\bloques\$id"
  $inbox = Join-Path $bRoot "inbox"
  $verif = Join-Path $bRoot "verified"
  $rcpts = Join-Path $bRoot "receipts"
  $arch  = Join-Path $bRoot "archive"

  Assert-SafeDir $inbox
  Assert-SafeDir $verif

  $inBase = $inbox.TrimEnd('\') + '\'
  Get-ChildItem $inbox -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    $rel = $_.FullName.Substring($inBase.Length)
    $dst = Join-Path $verif $rel
    $dstDir = Split-Path -Parent $dst
    if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    Move-Item -Path $_.FullName -Destination $dst -Force
  }

  Normalize-DirLf $verif
  $vFiles = @(Get-ChildItem $verif -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | Sort-Object FullName)
  $vBase = $verif.TrimEnd('\') + '\'
  $shaLines = [System.Collections.Generic.List[string]]::new()
  foreach ($vf in $vFiles) {
    $relUnix = $vf.FullName.Substring($vBase.Length).Replace('\','/')
    $h = (Get-FileHash -Path $vf.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    [void]$shaLines.Add("$h  ../verified/$relUnix")
  }

  $manifestSha = $null
  $latestShaPath = Join-Path $rcpts "latest-files.sha256"
  if ($shaLines.Count -gt 0) {
    Write-Lf $latestShaPath ($shaLines -join "`n")
    $manifestSha = (Get-FileHash -Path $latestShaPath -Algorithm SHA256).Hash.ToLowerInvariant()
  }

  $tsFile = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
  $tsIso  = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
  $board  = Get-Content $StatusPath -Raw | ConvertFrom-Json
  $entry  = $board.blocks.$id
  $finalMarker = if ($Mk) { $Mk } else { $entry.marker }

  $rcptName = "close-$tsFile.json"
  $rcptObj = [ordered]@{
    org = "NEXCODE Interactive S.A.S."
    block = $id
    tier = $tier
    status = "CYCLE_CLOSED"
    marker = $finalMarker
    note = if ($Nt) { $Nt } else { "Cierre automatizado desde Windows PowerShell" }
    file_count = $vFiles.Count
    manifest_sha256 = $manifestSha
    node = "WINDOWS"
    secrets_included = $false
    closed_utc = $tsIso
  }
  $rcptPath = Join-Path $rcpts $rcptName
  Write-Lf $rcptPath ($rcptObj | ConvertTo-Json -Depth 6)
  $rcptHash = (Get-FileHash -Path $rcptPath -Algorithm SHA256).Hash.ToLowerInvariant()
  Write-Lf "$rcptPath.sha256" "$rcptHash  $rcptName"
  Copy-Item -Path $rcptPath -Destination (Join-Path $arch $rcptName) -Force

  $entry.status = "CYCLE_CLOSED"
  $entry.marker = $finalMarker
  $entry.files_verified = $vFiles.Count
  $entry.last_manifest_sha256 = $manifestSha
  $entry.last_receipt = $rcptName
  $entry.last_closed_utc = $tsIso
  $board.updated_utc = $tsIso
  Write-Lf $StatusPath ($board | ConvertTo-Json -Depth 8)
  Write-Host "CLOSED $id ($tier) files=$($vFiles.Count) receipt=$rcptName"
}

function Invoke-VerifyAll {
  $bad = 0
  $checked = 0
  $shaFiles = @()
  if (Test-Path (Join-Path $Repo "ops\nexcode-os-v7")) {
    $shaFiles += Get-ChildItem (Join-Path $Repo "ops\nexcode-os-v7") -Recurse -File -Filter "*.sha256"
  }
  $shaFiles += Get-ChildItem (Join-Path $Repo "control\bloques") -Recurse -File -Filter "*.sha256" | Where-Object { $_.Directory.Name -eq "receipts" }
  foreach ($sf in ($shaFiles | Sort-Object FullName)) {
    foreach ($line in (Get-Content $sf.FullName)) {
      if ([string]::IsNullOrWhiteSpace($line)) { continue }
      if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
        $checked++
        $exp = $Matches[1].ToLowerInvariant()
        $rel = $Matches[2].Trim() -replace '/', '\'
        $tgt = Join-Path $sf.DirectoryName $rel
        if (-not (Test-Path $tgt -PathType Leaf)) { Write-Host "MISSING $tgt"; $bad++; continue }
        $act = (Get-FileHash -Path $tgt -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($act -ne $exp) { Write-Host "DIFF $tgt"; $bad++ }
      }
    }
  }
  $tracked = git -C $Repo ls-files
  $secHits = @($tracked | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
  Write-Host "VERIFY_CHECKED=$checked BAD_HASHES=$bad SECRETS_TRACKED=$($secHits.Count)"
  if ($secHits.Count -gt 0) { $secHits | ForEach-Object { Write-Host "SECRET_HIT $_" } }
  if ($bad -gt 0 -or $secHits.Count -gt 0) { exit 2 }
}

switch ($Action) {
  "status" {
    $board = Get-Content $StatusPath -Raw | ConvertFrom-Json
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $e = $board.blocks.$id
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" }).Count
      [pscustomobject]@{
        Bloque = $id
        Tipo = $e.tier
        Estado = $e.status
        Marca = if ($e.marker) { $e.marker } else { "-" }
        Verificados = $e.files_verified
        PendInbox = $pend
        UltCierreUTC = if ($e.last_closed_utc) { $e.last_closed_utc } else { "-" }
      }
    } | Format-Table -AutoSize
  }
  "load" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    $id = ("bloque-{0:D2}" -f $Block)
    $srcDir = if ($Source) { $Source } else { Join-Path $GlobalInbox $id }
    if (-not (Test-Path $srcDir)) { throw "No existe origen: $srcDir" }
    Assert-SafeDir $srcDir
    $dstInbox = Join-Path $Repo "control\bloques\$id\inbox"
    $sBase = (Resolve-Path $srcDir).Path.TrimEnd('\') + '\'
    $count = 0
    Get-ChildItem $srcDir -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
      $rel = $_.FullName.Substring($sBase.Length)
      $dst = Join-Path $dstInbox $rel
      $dDir = Split-Path -Parent $dst
      if (-not (Test-Path $dDir)) { New-Item -ItemType Directory -Path $dDir -Force | Out-Null }
      Copy-Item -Path $_.FullName -Destination $dst -Force
      $count++
    }
    Write-Host "LOADED $count file(s) -> $id/inbox"
  }
  "close" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    Invoke-CloseBlock -Num $Block -Mk $Marker -Nt $Note
    Invoke-VerifyAll
    if ($Push) {
      $id = ("bloque-{0:D2}" -f $Block)
      git -C $Repo add "control/bloques/$id/verified" "control/bloques/$id/receipts" "control/bloques/$id/archive" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close $id cycle"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "close-all" {
    $closedAny = $false
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" })
      if ($pend.Count -gt 0) {
        Invoke-CloseBlock -Num $_ -Mk "" -Nt "Cierre masivo automatico"
        $closedAny = $true
      }
    }
    Invoke-VerifyAll
    if ($Push -and $closedAny) {
      git -C $Repo add "control/bloques" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close ready block cycles"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "verify-all" {
    Invoke-VerifyAll
  }
}
 -notmatch '(^|/)(\.next/dev/logs/|nexcode-logs/)' -and ([System.IO.Path]::GetFileName(param(
  [ValidateSet("status","load","close","close-all","verify-all")]
  [string]$Action = "status",
  [ValidateRange(0,20)]
  [int]$Block = 0,
  [string]$Source = "",
  [string]$Marker = "",
  [string]$Note = "",
  [switch]$Push
)
$ErrorActionPreference = "Stop"
$Repo = "$env:USERPROFILE\nexcode-mater-template"
$Hub  = Join-Path $Repo "ops\nexcode-cycle-hub"
$StatusPath = Join-Path $Hub "block-status.json"
$GlobalInbox = Join-Path $env:USERPROFILE "nexcode-inbox"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$SecretRegex = '(?i)(^\.env($|\.)|\.(key|sig|pem|pfx|p12|crt|cer|der|jks|keystore|db|sqlite|sqlite3|wal|shm|log)$|id_(rsa|ed25519|ecdsa)$)'
$TextExts = @('.py','.sql','.rsc','.rules','.local','.json','.md','.txt','.sh','.yml','.yaml','.csv','.xml','.conf','.ini','.toml','.js','.ts','.html','.css')

function Write-Lf {
  param([string]$Path, [string]$Content)
  $dir = Split-Path -Parent $Path
  if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $lf = $Content.Replace("`r`n","`n").Replace("`r","`n")
  if ($lf.Length -gt 0 -and -not $lf.EndsWith("`n")) { $lf += "`n" }
  [System.IO.File]::WriteAllText($Path, $lf, $Utf8NoBom)
}

function Assert-SafeDir {
  param([string]$DirPath)
  if (-not (Test-Path $DirPath)) { return }
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($_.Name -match $SecretRegex) {
      throw "BLOQUEADO POR CERO-SECRETOS (nombre): $($_.FullName)"
    }
    if ($_.Length -lt 2097152) {
      $sample = [System.IO.File]::ReadAllText($_.FullName, $Utf8NoBom)
      if ($sample -match '-----BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----') {
        throw "BLOQUEADO POR CERO-SECRETOS (clave privada): $($_.FullName)"
      }
    }
  }
}

function Normalize-DirLf {
  param([string]$DirPath)
  Get-ChildItem $DirPath -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    if ($TextExts -contains $_.Extension.ToLowerInvariant()) {
      $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
      $hasNull = $false
      foreach ($b in $bytes) { if ($b -eq 0) { $hasNull = $true; break } }
      if (-not $hasNull) {
        $txt = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
        Write-Lf $_.FullName $txt
      }
    }
  }
}

function Invoke-CloseBlock {
  param([int]$Num, [string]$Mk, [string]$Nt)
  $id = ("bloque-{0:D2}" -f $Num)
  $tier = if ($Num -ge 15) { "SPECIAL" } else { "STANDARD" }
  $bRoot = Join-Path $Repo "control\bloques\$id"
  $inbox = Join-Path $bRoot "inbox"
  $verif = Join-Path $bRoot "verified"
  $rcpts = Join-Path $bRoot "receipts"
  $arch  = Join-Path $bRoot "archive"

  Assert-SafeDir $inbox
  Assert-SafeDir $verif

  $inBase = $inbox.TrimEnd('\') + '\'
  Get-ChildItem $inbox -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
    $rel = $_.FullName.Substring($inBase.Length)
    $dst = Join-Path $verif $rel
    $dstDir = Split-Path -Parent $dst
    if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    Move-Item -Path $_.FullName -Destination $dst -Force
  }

  Normalize-DirLf $verif
  $vFiles = @(Get-ChildItem $verif -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | Sort-Object FullName)
  $vBase = $verif.TrimEnd('\') + '\'
  $shaLines = [System.Collections.Generic.List[string]]::new()
  foreach ($vf in $vFiles) {
    $relUnix = $vf.FullName.Substring($vBase.Length).Replace('\','/')
    $h = (Get-FileHash -Path $vf.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    [void]$shaLines.Add("$h  ../verified/$relUnix")
  }

  $manifestSha = $null
  $latestShaPath = Join-Path $rcpts "latest-files.sha256"
  if ($shaLines.Count -gt 0) {
    Write-Lf $latestShaPath ($shaLines -join "`n")
    $manifestSha = (Get-FileHash -Path $latestShaPath -Algorithm SHA256).Hash.ToLowerInvariant()
  }

  $tsFile = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
  $tsIso  = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
  $board  = Get-Content $StatusPath -Raw | ConvertFrom-Json
  $entry  = $board.blocks.$id
  $finalMarker = if ($Mk) { $Mk } else { $entry.marker }

  $rcptName = "close-$tsFile.json"
  $rcptObj = [ordered]@{
    org = "NEXCODE Interactive S.A.S."
    block = $id
    tier = $tier
    status = "CYCLE_CLOSED"
    marker = $finalMarker
    note = if ($Nt) { $Nt } else { "Cierre automatizado desde Windows PowerShell" }
    file_count = $vFiles.Count
    manifest_sha256 = $manifestSha
    node = "WINDOWS"
    secrets_included = $false
    closed_utc = $tsIso
  }
  $rcptPath = Join-Path $rcpts $rcptName
  Write-Lf $rcptPath ($rcptObj | ConvertTo-Json -Depth 6)
  $rcptHash = (Get-FileHash -Path $rcptPath -Algorithm SHA256).Hash.ToLowerInvariant()
  Write-Lf "$rcptPath.sha256" "$rcptHash  $rcptName"
  Copy-Item -Path $rcptPath -Destination (Join-Path $arch $rcptName) -Force

  $entry.status = "CYCLE_CLOSED"
  $entry.marker = $finalMarker
  $entry.files_verified = $vFiles.Count
  $entry.last_manifest_sha256 = $manifestSha
  $entry.last_receipt = $rcptName
  $entry.last_closed_utc = $tsIso
  $board.updated_utc = $tsIso
  Write-Lf $StatusPath ($board | ConvertTo-Json -Depth 8)
  Write-Host "CLOSED $id ($tier) files=$($vFiles.Count) receipt=$rcptName"
}

function Invoke-VerifyAll {
  $bad = 0
  $checked = 0
  $shaFiles = @()
  if (Test-Path (Join-Path $Repo "ops\nexcode-os-v7")) {
    $shaFiles += Get-ChildItem (Join-Path $Repo "ops\nexcode-os-v7") -Recurse -File -Filter "*.sha256"
  }
  $shaFiles += Get-ChildItem (Join-Path $Repo "control\bloques") -Recurse -File -Filter "*.sha256" | Where-Object { $_.Directory.Name -eq "receipts" }
  foreach ($sf in ($shaFiles | Sort-Object FullName)) {
    foreach ($line in (Get-Content $sf.FullName)) {
      if ([string]::IsNullOrWhiteSpace($line)) { continue }
      if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
        $checked++
        $exp = $Matches[1].ToLowerInvariant()
        $rel = $Matches[2].Trim() -replace '/', '\'
        $tgt = Join-Path $sf.DirectoryName $rel
        if (-not (Test-Path $tgt -PathType Leaf)) { Write-Host "MISSING $tgt"; $bad++; continue }
        $act = (Get-FileHash -Path $tgt -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($act -ne $exp) { Write-Host "DIFF $tgt"; $bad++ }
      }
    }
  }
  $tracked = git -C $Repo ls-files
  $secHits = @($tracked | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
  Write-Host "VERIFY_CHECKED=$checked BAD_HASHES=$bad SECRETS_TRACKED=$($secHits.Count)"
  if ($secHits.Count -gt 0) { $secHits | ForEach-Object { Write-Host "SECRET_HIT $_" } }
  if ($bad -gt 0 -or $secHits.Count -gt 0) { exit 2 }
}

switch ($Action) {
  "status" {
    $board = Get-Content $StatusPath -Raw | ConvertFrom-Json
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $e = $board.blocks.$id
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" }).Count
      [pscustomobject]@{
        Bloque = $id
        Tipo = $e.tier
        Estado = $e.status
        Marca = if ($e.marker) { $e.marker } else { "-" }
        Verificados = $e.files_verified
        PendInbox = $pend
        UltCierreUTC = if ($e.last_closed_utc) { $e.last_closed_utc } else { "-" }
      }
    } | Format-Table -AutoSize
  }
  "load" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    $id = ("bloque-{0:D2}" -f $Block)
    $srcDir = if ($Source) { $Source } else { Join-Path $GlobalInbox $id }
    if (-not (Test-Path $srcDir)) { throw "No existe origen: $srcDir" }
    Assert-SafeDir $srcDir
    $dstInbox = Join-Path $Repo "control\bloques\$id\inbox"
    $sBase = (Resolve-Path $srcDir).Path.TrimEnd('\') + '\'
    $count = 0
    Get-ChildItem $srcDir -Recurse -File | Where-Object { $_.Name -ne ".gitkeep" } | ForEach-Object {
      $rel = $_.FullName.Substring($sBase.Length)
      $dst = Join-Path $dstInbox $rel
      $dDir = Split-Path -Parent $dst
      if (-not (Test-Path $dDir)) { New-Item -ItemType Directory -Path $dDir -Force | Out-Null }
      Copy-Item -Path $_.FullName -Destination $dst -Force
      $count++
    }
    Write-Host "LOADED $count file(s) -> $id/inbox"
  }
  "close" {
    if ($Block -lt 1) { throw "Indica -Block 1..20" }
    Invoke-CloseBlock -Num $Block -Mk $Marker -Nt $Note
    Invoke-VerifyAll
    if ($Push) {
      $id = ("bloque-{0:D2}" -f $Block)
      git -C $Repo add "control/bloques/$id/verified" "control/bloques/$id/receipts" "control/bloques/$id/archive" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close $id cycle"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "close-all" {
    $closedAny = $false
    1..20 | ForEach-Object {
      $id = ("bloque-{0:D2}" -f $_)
      $pend = @(Get-ChildItem (Join-Path $Repo "control\bloques\$id\inbox") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne ".gitkeep" })
      if ($pend.Count -gt 0) {
        Invoke-CloseBlock -Num $_ -Mk "" -Nt "Cierre masivo automatico"
        $closedAny = $true
      }
    }
    Invoke-VerifyAll
    if ($Push -and $closedAny) {
      git -C $Repo add "control/bloques" "ops/nexcode-cycle-hub/block-status.json"
      $staged = git -C $Repo diff --cached --name-only
      $badStaged = @($staged | Where-Object { ([System.IO.Path]::GetFileName($_)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close ready block cycles"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "verify-all" {
    Invoke-VerifyAll
  }
}
)) -match $SecretRegex })
      if ($badStaged.Count -gt 0) { git -C $Repo reset; throw "ABORTADO: secreto detectado en stage" }
      if ($staged) {
        git -C $Repo commit -m "chore(nexcode-os): close ready block cycles"
        git -C $Repo push origin main
        if ($LASTEXITCODE -ne 0) { throw "Falló git push" }
      }
    }
  }
  "verify-all" {
    Invoke-VerifyAll
  }
}
