# Step 1: find all VirtualBox VMs
# Step 2: check that each one is shut down, and offer to force them off
# Step 3: for each VM, clone it (this collapses the snapshots),
#         export the clone to an .ova file, then delete the clone
# Step 4: delete that VM's older .ova backups
# Your original VMs are never deleted.

$vbox         = "C:\Program Files\Oracle\VirtualBox\VBoxManage.exe"
$backupFolder = "$HOME\OneDrive\tech\vms"     # the OVA files stay here
$tempFolder   = "$HOME\VM-Temp"                       # clones go here, then get deleted
$keep         = 1                                      # how many .ova backups to keep per VM

if (-not (Test-Path $vbox)) {
    "VirtualBox was not found at $vbox"
    exit
}

# Gets one VM's state, such as poweroff, running or saved
function Get-VMState($id) {
    $info = @(& $vbox showvminfo $id --machinereadable)
    "$(($info -like 'VMState=*') -replace 'VMState=|"', '')"
}

# ----- Step 1: list the VMs -----
$lines = & $vbox list vms

$vms = foreach ($line in $lines) {
    $parts = $line -split '" \{'
    $name  = $parts[0].Trim('"')
    $id    = $parts[1].Trim('}')

    # Don't make backups of backups
    if ($name -match '-backup-\d{8}-\d{6}$') { continue }

    [pscustomobject]@{
        Name  = $name
        State = Get-VMState $id
        Id    = $id
    }
}

if (-not $vms) {
    "No VMs found."
    exit
}

$vms | Format-Table Name, State

# ----- Step 2: turn off anything that is on -----
$on = @($vms | Where-Object { $_.State -in "running", "paused" })

if ($on.Count -gt 0) {
    "$($on.Count) VM(s) are on. Save your work in them first."
    $answer = Read-Host "Force them off? Type yes to continue"
    if ($answer -ne "yes") {
        "Stopped. Nothing was changed."
        exit
    }

    # Force them off, like pulling the plug
    foreach ($vm in $on) {
        "Powering off $($vm.Name) ..."
        & $vbox controlvm $vm.Id poweroff
    }

    # Give VirtualBox a moment to finish
    Start-Sleep -Seconds 5
}

# Everything must be off before cloning
$notOff = @($vms | Where-Object { (Get-VMState $_.Id) -ne "poweroff" })
if ($notOff.Count -gt 0) {
    "Stopped. These are not fully shut down:"
    $notOff | ForEach-Object { "  $($_.Name): $(Get-VMState $_.Id)" }
    "Start each one, shut it down from inside, then run this again."
    exit
}

# ----- Step 3: clone, export, delete the clone -----
New-Item $backupFolder, $tempFolder -ItemType Directory -Force | Out-Null

$freeGB = [math]::Round((Get-Item $tempFolder).PSDrive.Free / 1GB)
"All VMs are off."
"Backup folder: $backupFolder"
"Free space:    $freeGB GB"

$answer = Read-Host "Back up $(@($vms).Count) VM(s) to OVA? Type yes to continue"
if ($answer -ne "yes") {
    "Stopped. Nothing was backed up."
    exit
}

foreach ($vm in $vms) {
    $newName = "$($vm.Name)-backup-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    $ova     = "$backupFolder\$newName.ova"
    ""
    "=== $($vm.Name) ==="

    # Clone only the current state, which leaves the snapshots behind
    "Cloning ..."
    & $vbox clonevm $vm.Id --name $newName --basefolder $tempFolder --mode machine --options keepallmacs --register
    if ($LASTEXITCODE -ne 0) {
        "FAILED to clone. Moving on to the next VM."
        continue
    }

    # Turn the clone into a single .ova file
    "Exporting ..."
    & $vbox export $newName --output $ova --options manifest

    # Keep the clone unless the export worked and the file is really there
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $ova)) {
        "FAILED to export. The clone was kept: $newName"
        continue
    }
    $sizeGB = [math]::Round((Get-Item -LiteralPath $ova).Length / 1GB, 1)
    "Created $ova ($sizeGB GB)"

    # Delete the clone this loop just made, and its disks
    & $vbox unregistervm $newName --delete
    if ($LASTEXITCODE -eq 0) {
        "Deleted the temporary clone"
    } else {
        "Could not delete the clone: $newName"
    }

    # ----- Step 4: delete this VM's older backups -----
    # We only get here if the new .ova worked. Newest first, skip the ones to keep.
    $pattern = '^' + [regex]::Escape($vm.Name) + '-backup-\d{8}-\d{6}\.ova$'
    $old = Get-ChildItem -LiteralPath $backupFolder -File |
        Where-Object Name -match $pattern |
        Sort-Object Name -Descending |
        Select-Object -Skip $keep

    foreach ($file in $old) {
        Remove-Item -LiteralPath $file.FullName
        if (Test-Path -LiteralPath $file.FullName) {
            "Could not delete $($file.Name)"
        } else {
            "Deleted old backup $($file.Name)"
        }
    }
}

""
"Done."