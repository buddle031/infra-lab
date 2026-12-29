param(
    [ValidateSet('primary', 'rebuild')]
    [string]$Profile = 'primary',
    [string]$VBoxManage = (Join-Path $env:ProgramFiles 'Oracle\VirtualBox\VBoxManage.exe'),
    [switch]$RequireBlank
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$prefix = if ($Profile -eq 'rebuild') { 'rebuild-lab' } else { 'auto-lab' }
$network = if ($Profile -eq 'rebuild') { 'infra-lab-rebuild' } else { 'infra-lab-auto' }
$sshPort = if ($Profile -eq 'rebuild') { 22812 } else { 22712 }
$relativeState = if ($Profile -eq 'rebuild') { 'vagrant/.vagrant/rebuild' } else { 'vagrant/.vagrant' }
$state = Join-Path $project $relativeState
$vmId = (Get-Content -LiteralPath (Join-Path $state 'machines/db/virtualbox/id') -Raw).Trim()
if ($vmId -notmatch '^[0-9a-f-]{36}$') { throw 'Invalid Vagrant DB machine UUID' }

$info = @(& $VBoxManage showvminfo $vmId --machinereadable)
if ($LASTEXITCODE -ne 0 -or $info -notcontains ('name="' + $prefix + '-db"') -or
    $info -notcontains ('intnet2="' + $network + '"') -or $info -notcontains 'VMState="running"') {
    throw 'The selected UUID is not the running DB VM for this profile'
}

$uuidPrefixes = foreach ($suffix in 'a', 'b') {
    $disk = [regex]::Escape("${prefix}-db-raid-$suffix.vdi")
    $attachment = [regex]::new('^"(.+)-(\d+)-(\d+)"=".*[\\/]' + $disk + '"$')
    $slots = @($info | ForEach-Object { $attachment.Match($_) } | Where-Object Success)
    if ($slots.Count -ne 1) { throw "Could not identify virtual RAID disk $suffix" }
    $slot = $slots[0]
    $uuidKey = '"{0}-ImageUUID-{1}-{2}"' -f $slot.Groups[1].Value, $slot.Groups[2].Value, $slot.Groups[3].Value
    $uuidKey = [regex]::Escape($uuidKey)
    $uuidLine = @($info | Select-String -Pattern ('^' + $uuidKey + '="([0-9a-f]{8})-[0-9a-f-]+"$'))
    if ($uuidLine.Count -ne 1) { throw "No VirtualBox image UUID for RAID disk $suffix" }
    $uuidLine[0].Matches[0].Groups[1].Value
}
if ($uuidPrefixes[0] -eq $uuidPrefixes[1]) { throw 'Virtual RAID disk identifiers are ambiguous' }

$sshConfig = (Resolve-Path -LiteralPath (Join-Path $state 'infra-lab-ssh.conf')).Path
$target = @(& ssh -G -F $sshConfig db 2>$null)
if ($LASTEXITCODE -ne 0 -or $target -notcontains 'hostname 127.0.0.1' -or $target -notcontains "port $sshPort") {
    throw 'Guest SSH configuration does not match this profile'
}

$guest = @'
set -euo pipefail
shopt -s nullglob
[[ $(hostname -f) == lab-db.lab.test ]]
root=$(findmnt -n -o SOURCE --mountpoint /)
root_ancestors=$(lsblk -snrpo NAME "$root")
for prefix in "${@:2}"; do
    matches=(/dev/disk/by-id/ata-VBOX_HARDDISK_VB"$prefix"-????????)
    [[ ${#matches[@]} == 1 ]]
    device=$(readlink -e "${matches[0]}")
    [[ $(lsblk -bdnro TYPE,SIZE "$device") == 'disk 8589934592' ]]
    if grep -Fxq "$device" <<< "$root_ancestors"; then exit 1; fi
    if [[ $1 == yes ]]; then
        signatures=$(sudo -n wipefs --no-act --noheadings "$device")
        [[ -z $signatures && $(lsblk -nro TYPE "$device") == disk ]]
    fi
    printf '%s\n' "${matches[0]}"
done
'@
$blank = if ($RequireBlank) { 'yes' } else { 'no' }
$members = @($guest | & ssh -F $sshConfig -o BatchMode=yes -o LogLevel=ERROR db `
    ("tr -d '\r' | bash -s -- $blank " + ($uuidPrefixes -join ' ')))
if ($LASTEXITCODE -ne 0 -or $members.Count -ne 2 -or $members[0] -eq $members[1] -or
    @($members -cnotmatch '^/dev/disk/by-id/ata-VBOX_HARDDISK_VB[0-9a-f]{8}-[0-9a-f]{8}$').Count -ne 0) {
    throw 'Could not safely match both virtual RAID devices in the guest'
}

@{ lab_raid_members = $members } | ConvertTo-Json -Compress
