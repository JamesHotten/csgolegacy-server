param(
    [Parameter(Mandatory)][string]$Log,
    [switch]$RequireA1
)

$ErrorActionPreference = 'Stop'
$cases = @{}
$current = $null
foreach ($line in Get-Content -LiteralPath $Log) {
    if ($line -match '^M4_PROBE_ARM\|mr=(15|12)\|expected_def=(16|60)\|') {
        $current = @{ Key = "$($Matches[1])/$($Matches[2])"; Result = $null; Samples = @() }
        $cases[$current.Key] = $current
    } elseif ($null -ne $current -and $line -match '^M4_PROBE_RESULT\|mr=(15|12)\|expected_def=(16|60)\|.*\|actual_def=(\d+)\|before=(\d+)\|after=(\d+)\|paid=(\d+)$') {
        if ($current.Key -eq "$($Matches[1])/$($Matches[2])") {
            $current.Result = @{ Definition = [int]$Matches[3]; Before = [int]$Matches[4]; After = [int]$Matches[5]; Paid = [int]$Matches[6] }
        }
    } elseif ($null -ne $current -and $line -match '^M4_PROBE_HELD\|mr=(15|12)\|expected_def=(16|60)\|t=([0-9.]+)\|.*\|primary_def=(-?\d+)\|.*\|cash=(\d+)$') {
        if ($current.Key -eq "$($Matches[1])/$($Matches[2])") {
            $current.Samples += @{ Time = $Matches[3]; Definition = [int]$Matches[4]; Cash = [int]$Matches[5] }
        }
    }
}

$expected = [ordered]@{ '15/16' = 3100; '12/16' = 2900; '15/60' = 2900; '12/60' = 2900 }
foreach ($key in $expected.Keys) {
    if ($key.EndsWith('/60') -and !$RequireA1 -and !$cases.ContainsKey($key)) { continue }
    $case = $cases[$key]
    $definition = [int]($key.Split('/')[1])
    if ($null -eq $case -or $null -eq $case.Result) { throw "Missing real purchase result: $key" }
    if ($case.Result.Definition -ne $definition -or $case.Result.Paid -ne $expected[$key] -or
        $case.Result.Before - $case.Result.After -ne $expected[$key]) {
        throw "Wrong weapon or purchase debit: $key"
    }
    foreach ($sample in $case.Samples) {
        if ($sample.Definition -ne $definition -or $sample.Cash -ne $case.Result.After) {
            throw "Weapon or balance changed after purchase: $key at $($sample.Time)s (definition $($sample.Definition))"
        }
    }
    if ($case.Samples.Count -lt 8 -or $case.Samples[-1].Time -ne '6.00') { throw "Missing six-second observation window: $key" }
    Write-Host "Human M4 purchase passed: $key, paid $($expected[$key]), stable for six seconds."
}
