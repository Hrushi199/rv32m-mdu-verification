# Compile and run a testbench in Vivado xsim.
#
#   -Tb       class    : class-based testbench (tb_top)              [default]
#             directed : Milestone 1 directed sanity test (mdu_directed_tb)
#             dist     : stimulus distribution check, no DUT (stim_dist_check)
#   -Test     0..7 (class and dist only): 0 directed, 1 uniform, 2 corner,
#             3 div_special, 4 mul_sign, 5 back_to_back, 6 start_while_busy,
#             7 reset_mid_op
#                                                                      [default 2]
#   -Seed     random seed for constrained-random stimulus              [default 1]
#   -Define   extra compile defines, e.g. -Define NUM_TXN=5000
#
# Examples (from the project root):
#   powershell -ExecutionPolicy Bypass -File scripts\run_xsim.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\run_xsim.ps1 -Test 3 -Seed 7
#   powershell -ExecutionPolicy Bypass -File scripts\run_xsim.ps1 -Tb dist -Test 4
#   powershell -ExecutionPolicy Bypass -File scripts\run_xsim.ps1 -Tb directed
#
# xvlog/xelab/xsim must be on PATH (e.g. add C:\Xilinx\Vivado\2022.2\bin).
param(
    [ValidateSet('class', 'directed', 'dist')] [string] $Tb = 'class',
    [ValidateRange(0, 7)] [int] $Test = 2,
    [int] $Seed = 1,
    [string[]] $Define = @()
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$work = Join-Path $root 'sim'
New-Item -ItemType Directory -Force $work | Out-Null

if ($Tb -eq 'directed')  { $top = 'mdu_directed_tb'; $tbFile = "$root\tb\mdu_directed_tb.sv" }
elseif ($Tb -eq 'dist')  { $top = 'stim_dist_check'; $tbFile = "$root\tb\stim_dist_check.sv" }
else                     { $top = 'tb_top';          $tbFile = "$root\tb\tb_top.sv" }

# Defines go into a generated header compiled first: Windows' xvlog.bat splits
# command-line arguments at '=', so "-d TEST=3" cannot be passed directly.
$defLines = @()
if ($Tb -ne 'directed') { $defLines += "``define TEST $Test" }
foreach ($d in $Define) {
    $name, $value = $d -split '=', 2
    $defLines += "``define $name $value"
}
$defFile = Join-Path $work 'run_defines.svh'
[IO.File]::WriteAllText($defFile, (($defLines -join "`n") + "`n"))

$tag = if ($Tb -eq 'directed') { $top } else { "${top}_t${Test}" }

Push-Location $work
try {
    xvlog -sv -i "$root\tb" $defFile "$root\rtl\rv32m_mdu.sv" $tbFile
    if ($LASTEXITCODE -ne 0) { throw 'xvlog failed' }
    xelab $top -s "${tag}_sim"
    if ($LASTEXITCODE -ne 0) { throw 'xelab failed' }
    xsim "${tag}_sim" -R -sv_seed $Seed -log "${tag}_seed$Seed.log"
}
finally { Pop-Location }
