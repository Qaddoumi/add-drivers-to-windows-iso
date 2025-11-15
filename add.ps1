<#
.SYNOPSIS
    Script to inject VirtIO drivers into a Windows 11 ISO image.

.DESCRIPTION
    This script mounts a Windows ISO, injects selected VirtIO drivers into both
    the boot.wim and install.wim images, and creates a new bootable ISO with the drivers.

.PARAMETER ISO
    Drive letter given to the mounted ISO (eg: E)

.PARAMETER SCRATCH
    Drive letter of the desired scratch disk (eg: D)

.PARAMETER VIRTIO
    Path to the VirtIO driver ISO or extracted folder

.EXAMPLE
    .\inject-virtio.ps1 -ISO E -SCRATCH D -VIRTIO "C:\virtio-win"
    .\inject-virtio.ps1

.NOTES
    Author: Qaddoumi
    Date: 2025
#>

#---------[ Parameters ]---------#
param (
    [ValidatePattern('^[c-zC-Z]$')][string]$ISO,
    [ValidatePattern('^[c-zC-Z]$')][string]$SCRATCH,
    [string]$VIRTIO
)

if (-not $SCRATCH) {
    $ScratchDisk = $PSScriptRoot -replace '[\\]+$', ''
}
else {
    $ScratchDisk = $SCRATCH + ":"
}

#---------[ Execution ]---------#
# Check if PowerShell execution is restricted
if ((Get-ExecutionPolicy) -eq 'Restricted') {
    Write-Output "Your current PowerShell Execution Policy is set to Restricted, which prevents scripts from running. Do you want to change it to RemoteSigned? (yes/no)"
    $response = Read-Host
    if ($response -eq 'yes') {
        Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Confirm:$false
    }
    else {
        Write-Output "The script cannot be run without changing the execution policy. Exiting..."
        exit
    }
}

# Check and run the script as admin if required
$adminSID = New-Object System.Security.Principal.SecurityIdentifier("S-1-5-32-544")
$adminGroup = $adminSID.Translate([System.Security.Principal.NTAccount])
$myWindowsID = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$myWindowsPrincipal = new-object System.Security.Principal.WindowsPrincipal($myWindowsID)
$adminRole = [System.Security.Principal.WindowsBuiltInRole]::Administrator
if (! $myWindowsPrincipal.IsInRole($adminRole)) {
    Write-Output "Restarting VirtIO driver injector as admin in a new window, you can close this one."
    $newProcess = new-object System.Diagnostics.ProcessStartInfo "PowerShell";
    $newProcess.Arguments = $myInvocation.MyCommand.Definition;
    $newProcess.Verb = "runas";
    [System.Diagnostics.Process]::Start($newProcess);
    exit
}

# Start the transcript and prepare the window
Start-Transcript -Path "$PSScriptRoot\virtio_inject_$(get-date -f yyyyMMdd_HHmms).log"

$Host.UI.RawUI.WindowTitle = "VirtIO Driver Injector"
Clear-Host
Write-Output "Welcome to the VirtIO Driver Injector for Windows ISO!"
Write-Output "========================================================="

$hostArchitecture = $Env:PROCESSOR_ARCHITECTURE

# Get ISO drive letter
do {
    if (-not $ISO) {
        $DriveLetter = Read-Host "Please enter the drive letter for the Windows 11 ISO"
    }
    else {
        $DriveLetter = $ISO
    }
    if ($DriveLetter -match '^[c-zC-Z]$') {
        $DriveLetter = $DriveLetter + ":"
        Write-Output "ISO drive letter set to $DriveLetter"
    }
    else {
        Write-Output "Invalid drive letter. Please enter a letter between C and Z."
    }
} while ($DriveLetter -notmatch '^[c-zC-Z]:$')

# Verify ISO contents
if ((Test-Path "$DriveLetter\sources\boot.wim") -eq $false -or (Test-Path "$DriveLetter\sources\install.wim") -eq $false) {
    Write-Output "Can't find Windows OS Installation files in the specified Drive Letter.."
    Write-Output "Please enter the correct DVD Drive Letter.."
    exit
}

# Get VirtIO driver path
do {
    if (-not $VIRTIO) {
        $VirtIOPath = Read-Host "Please enter the path to VirtIO drivers (folder or ISO mount point)"
    }
    else {
        $VirtIOPath = $VIRTIO
    }
    if (Test-Path $VirtIOPath) {
        Write-Output "VirtIO path set to $VirtIOPath"
        break
    }
    else {
        Write-Output "Path not found. Please enter a valid path."
        $VIRTIO = $null
    }
} while ($true)

# Create working directory
New-Item -ItemType Directory -Force -Path "$ScratchDisk\virtio-inject\sources" | Out-Null
New-Item -ItemType Directory -Force -Path "$ScratchDisk\scratchdir" | Out-Null

Write-Output "`nCopying Windows ISO contents..."
Copy-Item -Path "$DriveLetter\*" -Destination "$ScratchDisk\virtio-inject" -Recurse -Force | Out-Null
Write-Output "Copy complete!"

# Get image information
Write-Output "`nGetting image information:"
$ImagesIndex = (Get-WindowsImage -ImagePath $ScratchDisk\virtio-inject\sources\install.wim).ImageIndex
Get-WindowsImage -ImagePath $ScratchDisk\virtio-inject\sources\install.wim

while ($ImagesIndex -notcontains $index) {
    $index = Read-Host "Please enter the image index to inject drivers into"
}

# Detect architecture
$imageInfo = & 'dism' '/English' '/Get-WimInfo' "/wimFile:$($ScratchDisk)\virtio-inject\sources\install.wim" "/index:$index"
$lines = $imageInfo -split '\r?\n'

foreach ($line in $lines) {
    if ($line -like '*Architecture : *') {
        $architecture = $line -replace 'Architecture : ', ''
        if ($architecture -eq 'x64') {
            $architecture = 'amd64'
        }
        Write-Output "Detected Architecture: $architecture"
        break
    }
}

# Display available VirtIO drivers
Write-Output "`nScanning for available VirtIO drivers..."
$availableDrivers = @()
$driverCategories = @('amd64', 'NetKVM', 'viostor', 'vioscsi', 'Balloon', 'qemupciserial', 'qxl', 'qxldod', 'viofs', 'viogpudo', 'vioinput', 'viorng', 'vioserial')

foreach ($category in $driverCategories) {
    $driverPath = Join-Path $VirtIOPath "$category\w11\$architecture"
    Write-Host "Checking for drivers in: $driverPath"
    if (Test-Path $driverPath) {
        $availableDrivers += @{
            Category = $category
            Path     = $driverPath
        }
    }
}

if ($availableDrivers.Count -eq 0) {
    Write-Output "No compatible VirtIO drivers found for $architecture architecture!"
    Write-Output "Please verify the VirtIO driver path structure."
    exit
}

Write-Output "`nAvailable VirtIO driver categories:"
for ($i = 0; $i -lt $availableDrivers.Count; $i++) {
    Write-Output "$($i + 1). $($availableDrivers[$i].Category)"
}

Write-Output "`nEnter the numbers of drivers to inject (comma-separated, or 'all' for all drivers):"
$selection = Read-Host

$selectedDrivers = @()
if ($selection -eq 'all') {
    $selectedDrivers = $availableDrivers
}
else {
    $selections = $selection -split ',' | ForEach-Object { $_.Trim() }
    foreach ($sel in $selections) {
        if ($sel -match '^\d+$') {
            $idx = [int]$sel - 1
            if ($idx -ge 0 -and $idx -lt $availableDrivers.Count) {
                $selectedDrivers += $availableDrivers[$idx]
            }
        }
    }
}

if ($selectedDrivers.Count -eq 0) {
    Write-Output "No valid drivers selected. Exiting..."
    exit
}

Write-Output "`nSelected drivers for injection:"
$selectedDrivers | ForEach-Object { Write-Output "  - $($_.Category)" }

# Inject drivers into install.wim
Write-Output "`nMounting install.wim (Index: $index)..."
$wimFilePath = "$ScratchDisk\virtio-inject\sources\install.wim"
& takeown "/F" $wimFilePath | Out-Null
& icacls $wimFilePath "/grant" "$($adminGroup.Value):(F)" | Out-Null
Set-ItemProperty -Path $wimFilePath -Name IsReadOnly -Value $false -ErrorAction SilentlyContinue

Mount-WindowsImage -ImagePath $wimFilePath -Index $index -Path $ScratchDisk\scratchdir

Write-Output "Injecting drivers into install.wim..."
foreach ($driver in $selectedDrivers) {
    Write-Output "  Injecting $($driver.Category)..."
    Add-WindowsDriver -Path "$ScratchDisk\scratchdir" -Driver $driver.Path -Recurse -ForceUnsigned
}

Write-Output "Unmounting install.wim..."
Dismount-WindowsImage -Path $ScratchDisk\scratchdir -Save

# Inject drivers into boot.wim
Write-Output "`nMounting boot.wim (Index: 2)..."
$bootWimPath = "$ScratchDisk\virtio-inject\sources\boot.wim"
& takeown "/F" $bootWimPath | Out-Null
& icacls $bootWimPath "/grant" "$($adminGroup.Value):(F)" | Out-Null
Set-ItemProperty -Path $bootWimPath -Name IsReadOnly -Value $false -ErrorAction SilentlyContinue

Mount-WindowsImage -ImagePath $bootWimPath -Index 2 -Path $ScratchDisk\scratchdir

Write-Output "Injecting drivers into boot.wim..."
foreach ($driver in $selectedDrivers) {
    Write-Output "  Injecting $($driver.Category)..."
    Add-WindowsDriver -Path "$ScratchDisk\scratchdir" -Driver $driver.Path -Recurse -ForceUnsigned
}

Write-Output "Unmounting boot.wim..."
Dismount-WindowsImage -Path $ScratchDisk\scratchdir -Save

# Create new ISO
Write-Output "`nCreating new ISO with VirtIO drivers..."
$ADKDepTools = "C:\Program Files (x86)\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\$hostarchitecture\Oscdimg"
$localOSCDIMGPath = "$PSScriptRoot\oscdimg.exe"

if ([System.IO.Directory]::Exists($ADKDepTools)) {
    Write-Output "Using oscdimg.exe from system ADK."
    $OSCDIMG = "$ADKDepTools\oscdimg.exe"
}
else {
    Write-Output "ADK not found. Downloading oscdimg.exe..."
    $url = "https://msdl.microsoft.com/download/symbols/oscdimg.exe/3D44737265000/oscdimg.exe"

    if (-not (Test-Path -Path $localOSCDIMGPath)) {
        Invoke-WebRequest -Uri $url -OutFile $localOSCDIMGPath
        if (Test-Path $localOSCDIMGPath) {
            Write-Output "oscdimg.exe downloaded successfully."
        }
        else {
            Write-Error "Failed to download oscdimg.exe."
            exit 1
        }
    }
    $OSCDIMG = $localOSCDIMGPath
}

$outputISO = "$PSScriptRoot\windows11_virtio.iso"
& "$OSCDIMG" '-m' '-o' '-u2' '-udfver102' "-bootdata:2#p0,e,b$ScratchDisk\virtio-inject\boot\etfsboot.com#pEF,e,b$ScratchDisk\virtio-inject\efi\microsoft\boot\efisys.bin" "$ScratchDisk\virtio-inject" "$outputISO"

# Cleanup
Write-Output "`nCleaning up temporary files..."
Remove-Item -Path "$ScratchDisk\virtio-inject" -Recurse -Force -ErrorAction SilentlyContinue | Out-Null
Remove-Item -Path "$ScratchDisk\scratchdir" -Recurse -Force -ErrorAction SilentlyContinue | Out-Null
Remove-Item -Path "$localOSCDIMGPath" -Force -ErrorAction SilentlyContinue | Out-Null

Write-Output "`n========================================================="
Write-Output "VirtIO driver injection completed successfully!"
Write-Output "Output ISO: $outputISO"
Write-Output "========================================================="
Write-Output "`nPress Enter to exit..."
Read-Host

Stop-Transcript
