param(
    [string]$Vagrant = 'vagrant',
    [ValidateSet('primary', 'rebuild')]
    [string]$Profile = 'primary',
    [switch]$Start
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$ansible = Join-Path $project 'ansible'
$offset = if ($Profile -eq 'rebuild') { 100 } else { 0 }
$stateDirectory = if ($Profile -eq 'rebuild') { '.vagrant/rebuild' } else { '.vagrant' }
$ports = [ordered]@{ mgmt = (22713 + $offset); web = (22711 + $offset); db = (22712 + $offset) }
$addresses = @{ web = '192.168.77.11'; db = '192.168.77.12' }
$originalProfile = $env:INFRA_LAB_PROFILE
$originalState = $env:VAGRANT_DOTFILE_PATH
Push-Location (Join-Path $project 'vagrant')
try {
    $env:INFRA_LAB_PROFILE = $Profile
    $env:VAGRANT_DOTFILE_PATH = $stateDirectory
    if ($Start) {
        & $Vagrant up --provider virtualbox --no-provision
        if ($LASTEXITCODE -ne 0) { throw "Vagrant boot failed for the $Profile environment" }
    }
    $state = (Resolve-Path -LiteralPath $stateDirectory).Path
    $sshConfig = Join-Path $state 'infra-lab-ssh.conf'
    $sshLines = foreach ($role in $ports.Keys) {
        $lines = @(& $Vagrant ssh-config $role)
        if ($LASTEXITCODE -ne 0 -or
            -not ($lines -match '^\s+HostName 127\.0\.0\.1$') -or
            -not ($lines -match ("^\s+Port " + $ports[$role] + '$'))) {
            throw "Unexpected Vagrant SSH configuration for $role"
        }
        $lines
    }
    [IO.File]::WriteAllLines($sshConfig, [string[]]$sshLines, [Text.UTF8Encoding]::new($false))

    function Invoke-Guest([string]$Role, [string]$Command) {
        & ssh -F $sshConfig -o BatchMode=yes -o LogLevel=ERROR -o ConnectTimeout=10 $Role $Command
        if ($LASTEXITCODE -ne 0) { throw "SSH command failed on $Role ($LASTEXITCODE)" }
    }

    function Send-GuestFile([string]$Source, [string]$Role, [string]$Destination) {
        Push-Location (Split-Path -Parent $Source)
        try {
            $file = './' + (Split-Path -Leaf $Source)
            & scp -F $sshConfig -o BatchMode=yes -o LogLevel=ERROR $file ("${Role}:$Destination")
            if ($LASTEXITCODE -ne 0) { throw "File upload failed for $Role" }
        } finally {
            Pop-Location
        }
    }

    foreach ($role in $ports.Keys) {
        $hostname = @(Invoke-Guest $role 'hostname -f')
        if ($hostname.Count -ne 1 -or $hostname[0] -ne "lab-$role.lab.test") {
            throw "Unexpected guest hostname for $role"
        }
    }

    & $Vagrant provision --provision-with internal-network
    if ($LASTEXITCODE -ne 0) { throw 'Internal network provisioning failed' }

    $archive = Join-Path $state 'ansible-bootstrap.tgz'
    $payload = @(& git -C $project -c core.quotePath=false ls-files --cached --others --exclude-standard -- `
        ansible configs/web-was-db scripts/verify-web-was-db.sh scripts/reproduce-tomcat-502.sh `
        scripts/reproduce-raid-member-failure.sh scripts/verify-monitoring.py)
    if ($LASTEXITCODE -ne 0 -or $payload.Count -eq 0) { throw 'Could not enumerate the lab configuration files' }
    & tar -czf $archive -C $project @payload
    if ($LASTEXITCODE -ne 0) { throw 'Ansible archive creation failed' }
    Send-GuestFile $archive mgmt 'infra-lab-ansible.tgz'
    Invoke-Guest mgmt 'install -d -m 0700 ~/infra-lab && tar -xzf ~/infra-lab-ansible.tgz -C ~/infra-lab && bash ~/infra-lab/ansible/bootstrap/controller.sh ~/infra-lab/ansible/bootstrap/requirements.txt'

    $public = @(Invoke-Guest mgmt 'cat ~/.ssh/infra-lab-ed25519.pub' |
        Where-Object { $_ -cmatch '^ssh-ed25519 [a-zA-Z0-9+/=]+ infra-lab-ansible$' })
    if ($public.Count -ne 1) { throw 'Expected one management public key' }
    $publicFile = Join-Path $state 'management-ed25519.pub'
    [IO.File]::WriteAllText($publicFile, ($public[0] + [char]10), [Text.UTF8Encoding]::new($false))

    $knownHosts = foreach ($role in @('web', 'db')) {
        $hostKey = @(Invoke-Guest $role 'cat /etc/ssh/ssh_host_ed25519_key.pub' |
            Where-Object { $_ -cmatch '^ssh-ed25519 [a-zA-Z0-9+/=]+(?:\s|$)' })
        if ($hostKey.Count -ne 1) { throw "Expected one ED25519 host key for $role" }
        $type, $blob = ($hostKey[0] -split '\s+')[0..1]
        $addresses[$role] + " $type $blob"

        Send-GuestFile $publicFile $role 'infra-lab-management.pub'
        Send-GuestFile (Join-Path $ansible 'bootstrap\enroll.sh') $role 'infra-lab-enroll.sh'
        $hash = @(Invoke-Guest mgmt "cat ~/.local/share/infra-lab/$role-sudo-hash.secret")
        if ($hash.Count -ne 1 -or $hash[0] -cnotmatch '^\$6\$[a-zA-Z0-9./]+\$[a-zA-Z0-9./]+$') {
            throw "Could not derive the sudo password hash for $role"
        }
        try {
            $hash[0] | & ssh -F $sshConfig -o BatchMode=yes -o LogLevel=ERROR $role 'sudo -n bash ~/infra-lab-enroll.sh ~/infra-lab-management.pub'
            if ($LASTEXITCODE -ne 0) { throw "Account enrollment failed for $role" }
        } finally {
            Remove-Variable hash
        }
    }
    $knownFile = Join-Path $state 'infra-lab-known-hosts'
    [IO.File]::WriteAllText($knownFile, (($knownHosts -join [char]10) + [char]10), [Text.UTF8Encoding]::new($false))
    Send-GuestFile $knownFile mgmt '.local/share/infra-lab/known_hosts'
    Invoke-Guest mgmt 'chmod 0600 ~/.local/share/infra-lab/known_hosts'
} finally {
    $env:INFRA_LAB_PROFILE = $originalProfile
    $env:VAGRANT_DOTFILE_PATH = $originalState
    Pop-Location
}
