# Unity / Hub が出す確認ダイアログを、規則 (dialog-rules.psd1) に従って自動で閉じる常駐スクリプト。
# UI Automation は同じデスクトップセッションのウィンドウしか触れないため、SSH ではなくタスクスケジューラから対話セッションで動かす
param(
  # 1 回だけ走査して終わる (動作確認用)
  [switch]$Once,
  # 規則ファイル。動作確認では別の規則を渡せるようにする
  [string]$RulesPath = (Join-Path $PSScriptRoot '..\dialog-rules.psd1'),
  # 監視するプロセス名を規則ファイルの値から差し替える (動作確認用)
  [string[]]$ProcessNames
)

. (Join-Path $PSScriptRoot '..\lib.ps1')
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$AE = [System.Windows.Automation.AutomationElement]
$Scope = [System.Windows.Automation.TreeScope]
$CT = [System.Windows.Automation.ControlType]
$log = 'dialog-watcher'
$rules = Import-PowerShellDataFile $RulesPath
if (-not $ProcessNames) { $ProcessNames = $rules.ProcessNames }

# タイトルバーの最小化・最大化・閉じるもボタンとして見えるので、規則の対象から外す
$titleBarButtons = @('Minimize', 'Maximize', 'Restore', 'Close', '最小化', '最大化', '元に戻す (縮小)', '閉じる')
# 規則に当たらなかったダイアログを毎周記録しないよう、一度記録したものを覚えておく
$seen = @{}

$condWindow = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::Window)
$condAll = [System.Windows.Automation.Condition]::TrueCondition

# Win32 のダイアログ (Unity の確認ダイアログもこれ) は、UIA で見ると Button / Static が Pane として見え InvokePattern も無いことがある。
# そのためウィンドウクラス名でも判別し、押すときは Win32 のボタンへ BM_CLICK を送る
Add-Type -Namespace Winhost -Name User32 -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool PostMessage(System.IntPtr hWnd, uint Msg, System.IntPtr wParam, System.IntPtr lParam);
'@
$BM_CLICK = 0x00F5

function Test-IsButton($el) { $el.Current.ControlType -eq $CT::Button -or $el.Current.ClassName -eq 'Button' }
function Test-IsText($el) { $el.Current.ControlType -eq $CT::Text -or $el.Current.ClassName -eq 'Static' }

function Invoke-Button($el) {
  $pattern = $null
  if ($el.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pattern)) {
    $pattern.Invoke()
  } elseif ($el.Current.NativeWindowHandle -ne 0) {
    # PostMessage にするのは、モーダルの後始末を待って番人が止まらないようにするため
    [void][Winhost.User32]::PostMessage([IntPtr]$el.Current.NativeWindowHandle, $BM_CLICK, [IntPtr]::Zero, [IntPtr]::Zero)
  } else {
    throw "button '$($el.Current.Name)' has neither InvokePattern nor a window handle"
  }
}

function Get-DialogCandidates($proc) {
  # プロセスのトップレベルウィンドウと、その中に入れ子で見えるウィンドウ (所有されたモーダル) を集める。
  # PowerShell 7 (.NET) の UIA では ProcessId の PropertyCondition が何も返さないため、全件を取ってからこちらで絞る
  $tops = $AE::RootElement.FindAll($Scope::Children, [System.Windows.Automation.Condition]::TrueCondition) |
    Where-Object { $_.Current.ProcessId -eq $proc.Id }
  foreach ($top in $tops) {
    $isMain = ($top.Current.NativeWindowHandle -eq [int]$proc.MainWindowHandle)
    # 本体ウィンドウ自体はダイアログではない。ただし起動前の Safe Mode などは本体より先に単独で出るので Win32 ダイアログなら見る
    if (-not $isMain -or $top.Current.ClassName -eq '#32770') { $top }
    foreach ($w in $top.FindAll($Scope::Descendants, $condWindow)) { $w }
  }
}

function Invoke-Scan {
  foreach ($proc in (Get-Process -Name $ProcessNames -ErrorAction SilentlyContinue)) {
    foreach ($dlg in (Get-DialogCandidates $proc)) {
      try {
        $title = $dlg.Current.Name
        $elements = @($dlg.FindAll($Scope::Descendants, $condAll))
        $texts = @($elements | Where-Object { Test-IsText $_ } | ForEach-Object { $_.Current.Name } | Where-Object { $_ })
        $buttons = @($elements | Where-Object { (Test-IsButton $_) -and $_.Current.Name -and $titleBarButtons -notcontains $_.Current.Name })
        if ($buttons.Count -eq 0) { continue }
        $body = (@($title) + $texts) -join "`n"
        $handled = $false
        foreach ($r in $rules.Rules) {
          if ($body -notmatch $r.Match) { continue }
          $btn = $buttons | Where-Object { $_.Current.Name -match $r.Button } | Select-Object -First 1
          if (-not $btn) { continue }
          Write-WinhostLog $log "rule=$($r.Name) process=$($proc.ProcessName) title='$title' click='$($btn.Current.Name)'"
          Invoke-Button $btn
          $handled = $true
          break
        }
        if (-not $handled) {
          $key = "$($proc.ProcessName)|$title|$($texts -join '|')"
          if (-not $seen.ContainsKey($key)) {
            $seen[$key] = $true
            Write-WinhostLog $log ("unmatched process={0} title='{1}' text='{2}' buttons='{3}'" -f $proc.ProcessName, $title, ($texts -join ' / '), (($buttons | ForEach-Object { $_.Current.Name }) -join ' / '))
          }
        }
      } catch {
        # 走査中にダイアログが閉じると要素が消えて例外になる。次の周回で見直せばよいので記録だけして続ける
        Write-WinhostLog $log "scan error: $($_.Exception.Message)"
      }
    }
  }
}

Write-WinhostLog $log "watching $($ProcessNames -join ', ') with $($rules.Rules.Count) rules"
do {
  Invoke-Scan
  if (-not $Once) { Start-Sleep -Seconds 5 }
} while (-not $Once)
