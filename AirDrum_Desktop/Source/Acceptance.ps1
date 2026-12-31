$b5MinimumRate = 4

function Get-LogMilliseconds([double]$time) {
    return [long][Math]::Floor($time)
}

function Get-HitLines($rows) {
    foreach ($row in ($rows | Sort-Object Time)) {
        'HIT,{0},{1},{2},{3}' -f $row.Hand, (Get-LogMilliseconds $row.Time), $row.Velocity, $row.Sound
    }
}

function Measure-B2Hits($rows, [int]$expected) {
    $intervalMisses = 0
    $duplicates = 0
    for ($index = 1; $index -lt $rows.Count; $index++) {
        $delta = (Get-LogMilliseconds $rows[$index].Time) - (Get-LogMilliseconds $rows[$index - 1].Time)
        if ($delta -lt 300) {
            $duplicates++
        } else {
            $beats = [Math]::Round($delta / 1000.0, [MidpointRounding]::AwayFromZero)
            $intervalMisses += [Math]::Max(0, $beats - 1)
        }
    }

    # Adjacent hits cannot reveal missing hits before the first or after the last.
    $missing = [Math]::Max($intervalMisses, $expected - ($rows.Count - $duplicates))
    $detected = [Math]::Max(0, $expected - $missing)
    return [pscustomobject]@{ Detected = $detected; Missed = $expected - $detected; Duplicates = $duplicates }
}

function Get-TestResult($run, [Nullable[int]]$priorDuplicates = $null) {
    $rows = @($run.Rows | Sort-Object Time)
    if ($run.Id -eq 'B2') { $rows = @($rows | Where-Object { $_.Hand -eq $run.Hand }) }
    $lines = @(Get-HitLines $rows)
    $passed = $false
    $duplicates = 0
    switch ($run.Id) {
        'B2' {
            $first20End = (Get-LogMilliseconds $run.Windows[0].Begin) + 20000
            $first20 = Measure-B2Hits @($rows | Where-Object { (Get-LogMilliseconds $_.Time) -lt $first20End }) 20
            $full = Measure-B2Hits $rows 50
            $duplicates = $full.Duplicates
            $passed = $first20.Detected -ge 18 -and $full.Detected -ge 45
            $summary = '前 20 拍 {0}/20（{1:P0}），漏击 {2} 次。全程 {3}/50（{4:P0}），漏击 {5} 次，重复触发 {6} 次。' -f
                $first20.Detected, ($first20.Detected / 20), $first20.Missed, $full.Detected, ($full.Detected / 50), $full.Missed, $duplicates
        }
        'B3' {
            if ($null -eq $priorDuplicates) {
                $passed = $null
                $summary = '60 秒误触发 {0} 次。完成同一槌的 B2 后，将计入 B2 重复触发并判定。' -f $rows.Count
            } else {
                $total = $rows.Count + $priorDuplicates
                $passed = $total -le 3
                $summary = '60 秒误触发 {0} 次，计入同一槌最近 B2 的重复触发 {1} 次，合计 {2} 次。' -f $rows.Count, $priorDuplicates, $total
            }
        }
        'B4' {
            $means = @()
            $counts = @()
            foreach ($stage in 0..2) {
                $group = @($rows | Where-Object { $_.Stage -eq $stage })
                $counts += $group.Count
                if ($group.Count -gt 0) {
                    $means += ($group | Measure-Object -Property Velocity -Average).Average
                } else {
                    $means += [double]::NaN
                }
            }
            $passed = ($counts[0] -eq 10 -and $counts[1] -eq 10 -and $counts[2] -eq 10 -and
                $means[0] -lt $means[1] -and $means[1] -lt $means[2])
            $summary = '平均力度 轻 {0:F1} / 中 {1:F1} / 重 {2:F1}。实际记录 {3}/{4}/{5} 击，每档要求 10 击。' -f $means[0], $means[1], $means[2], $counts[0], $counts[1], $counts[2]
        }
        'B5' {
            $rate = 0.0
            if ($rows.Count -ge 2) {
                $elapsed = (Get-LogMilliseconds $rows[-1].Time) - (Get-LogMilliseconds $rows[0].Time)
                if ($elapsed -gt 0) { $rate = ($rows.Count - 1) * 1000 / $elapsed }
            }
            $passed = $rate -ge $b5MinimumRate
            $summary = '记录 {0} 击，连敲速度 {1:0.00##} 次/秒。达标线 ≥{2} 次/秒。' -f $rows.Count, $rate, $b5MinimumRate
        }
        'B6' {
            $right = @($rows | Where-Object { $_.Hand -eq 'R' })
            $left = @($rows | Where-Object { $_.Hand -eq 'L' })
            $pairs = 0
            $ri = $li = 0
            while ($ri -lt $right.Count -and $li -lt $left.Count) {
                $r = Get-LogMilliseconds $right[$ri].Time
                $l = Get-LogMilliseconds $left[$li].Time
                if ([Math]::Abs($r - $l) -le 50) {
                    $pairs++
                    $ri++; $li++
                } elseif ($r -lt $l) {
                    $ri++
                } else {
                    $li++
                }
            }
            $passed = $pairs -ge 8
            $summary = '有效同击 {0} 对（10 次同击，至少 8 对达标）。配对窗口 ≤50 ms，右槌收到 {1} 击，左槌收到 {2} 击。' -f $pairs, $right.Count, $left.Count
        }
    }
    $verdict = if ($null -eq $passed) { '待判定' } elseif ($passed) { '达标' } else { '未达标' }
    return [pscustomobject]@{ Id = $run.Id; Hand = $run.Hand; Summary = "$verdict · $summary";
        Passed = $passed; Duplicates = $duplicates; Rows = $rows; Lines = $lines; Windows = $run.Windows }
}
