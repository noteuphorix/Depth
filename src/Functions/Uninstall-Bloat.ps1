function Uninstall-Bloat {
    Show-FunctionBanner "Uninstall Bloat"
    # Suppress the "Deployment operation progress" bar
    $OldProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'


    $Bloatware = @(
        "Microsoft.Xbox.TCUI", "Microsoft.XboxGameOverlay", "Microsoft.XboxGamingOverlay",
        "Microsoft.XboxIdentityProvider", "Microsoft.XboxSpeechToTextOverlay", "Microsoft.GamingApp",
        "Microsoft.549981C3F5F10", "Microsoft.MicrosoftSolitaireCollection", "Microsoft.BingNews",
        "Microsoft.Bingweather", "Microsoft.BingSearch", "Microsoft.Office.OneNote",
        "Microsoft.Microsoft3DViewer", "Microsoft.MicrosoftPeople", "Microsoft.MicrosoftOfficeHub",
        "Microsoft.WindowsAlarms", "Microsoft.WindowsCamera", "Microsoft.WindowsMaps",
        "Microsoft.WindowsFeedbackHub", "Microsoft.WindowsSoundRecorder", "Microsoft.YourPhone",
        "Microsoft.ZuneMusic", "Microsoft.ZuneVideo", "Microsoft.MicrosoftStickyNotes",
        "Microsoft.GetHelp", "Microsoft.Getstarted", "Microsoft.Messaging",
        "Microsoft.OneConnect", "Microsoft.Todos", "Microsoft.People",
        "Microsoft.Edge.GameAssist", "Microsoft.SkypeApp", "SpotifyAB.SpotifyMusic",
        "Microsoft.Copilot", "Microsoft.Teams.Classic", "MicrosoftCorporationII.MicrosoftFamily",
        "Clipchamp.Clipchamp", "Microsoft.XboxGameCallableUI", "Microsoft.MicrosoftJournal", "Microsoft.OutlookForWindows",
        "microsoft.windowscommunicationsapps", "Microsoft.Windows.DevHome", "Microsoft.M365Companions", "MicrosoftWindows.CrossDevice",
        "DellInc.DellSupportAssistforPCs"

    )

    $ProcessedList = @()
    $ProvisionedList = @()
    $DesktopList = @()
    Write-Host "Forcing removal of bloatware for ALL users..." -ForegroundColor Cyan

    # Dell SupportAssist and Optimizer are desktop installs. SupportAssist's keeps its Store app in place, so remove the desktop parts
    # first and let the loop below clean up the Store app and provisioned copy afterwards
    $CheckExit = {
        param($Name, $Code)
        switch ($Code) {
            0       { return $true }
            3010    { Write-Host "  $Name removed, reboot required" -ForegroundColor Gray; return $true }
            1605    { Write-Host "  $Name already removed" -ForegroundColor Gray; return $false }
            1618    { Write-Host "Failed to remove: $Name (another install is running, reboot and run again)" -ForegroundColor Red; return $false }
            default { Write-Host "Failed to remove: $Name (exit code $Code)" -ForegroundColor Red; return $false }
        }
    }

    # Dell's uninstallers fail intermittently, so try each one up to 3 times before giving up
    $InvokeWithRetry = {
        param($Exe, $Arguments)
        for ($Attempt = 1; $Attempt -le 3; $Attempt++) {
            Stop-BlockingInstallerProcesses

            & $Exe @Arguments | Out-Null
            $Code = $LASTEXITCODE
            if ($Code -in 0, 3010, 1605 -or $Attempt -eq 3) { break }

            Write-Host "  Attempt $Attempt failed (exit code $Code), retrying..." -ForegroundColor DarkYellow
        }
        return $Code
    }

    # Dell's own setup uninstallers (Remediation, OS Recovery Plugin, Optimizer) also remove their MSI parts
    $UninstallKeys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                     'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $Bundles = Get-ItemProperty $UninstallKeys -ErrorAction SilentlyContinue |
        Where-Object {
            ($_.DisplayName -like "*SupportAssist*" -and $_.QuietUninstallString) -or
            ($_.DisplayName -like "Dell Optimizer*" -and $_.UninstallString -like '"*DellOptimizer.exe"*')
        }

    foreach ($Item in $Bundles) {
        # Optimizer's InstallShield uninstaller has no quiet string, so add -silent or it opens a wizard and waits
        $Command = $Item.QuietUninstallString
        if (-not $Command) { $Command = "$($Item.UninstallString) -silent" }

        if ($Command -match '^"([^"]+)"\s*(.*)$') {
            $Exe = $Matches[1]
            $Arguments = $Matches[2].Trim() -split '\s+'

            Write-Host "Removing: $($Item.DisplayName) (Desktop)" -ForegroundColor Yellow
            $Code = & $InvokeWithRetry $Exe $Arguments
            if (& $CheckExit $Item.DisplayName $Code) { $DesktopList += $Item.DisplayName }
        }
    }

    # Anything left (including the main SupportAssist app) is removed by MSI product code
    $Msis = Get-Package -Name "*SupportAssist*", "Dell Optimizer*" -ProviderName msi -ErrorAction SilentlyContinue

    foreach ($Item in $Msis) {
        Write-Host "Removing: $($Item.Name) (Desktop)" -ForegroundColor Yellow
        $Code = & $InvokeWithRetry "msiexec.exe" @("/x", $Item.FastPackageReference, "/qn", "/norestart")
        if (& $CheckExit $Item.Name $Code) { $DesktopList += $Item.Name }
    }

    # Provisioned packages get installed into every new profile, so they must be removed too
    $ProvisionedPackages = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue

    foreach ($App in $Bloatware) {
        # 1. Added -AllUsers here to find the app in every profile (including the standard user)
        $Package = Get-AppxPackage -Name "*$App*" -AllUsers -ErrorAction SilentlyContinue

        if ($Package) {
            foreach ($Item in $Package) {
                $FullName = $Item.PackageFullName

                # System components can't be removed, so don't report them as failures
                if ($Item.NonRemovable) {
                    Write-Host "Skipping: $App (system app, can't be removed)" -ForegroundColor Gray
                    continue
                }

                Write-Host "Removing: $App (System-wide)" -ForegroundColor Yellow
                
                try {
                    # 2. Added -AllUsers here to execute the removal across all profiles
                    $Item | Remove-AppxPackage -AllUsers -ErrorAction Stop
                    $ProcessedList += $App
                } catch {
                    Write-Host "Failed to remove: $App (System-wide)" -ForegroundColor Red
                }
            }
        }

        # 3. Deprovision so new user profiles and feature updates don't reinstall it
        $Provisioned = $ProvisionedPackages | Where-Object DisplayName -like "*$App*"

        foreach ($Item in $Provisioned) {
            Write-Host "Removing: $App (Provisioned)" -ForegroundColor Yellow

            try {
                Remove-AppxProvisionedPackage -Online -PackageName $Item.PackageName -ErrorAction Stop | Out-Null
                $ProvisionedList += $App
            } catch {
                # Remove-AppxPackage -AllUsers usually deprovisions too, so check it's actually still there before calling it a failure
                $StillThere = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
                    Where-Object PackageName -eq $Item.PackageName

                if (-not $StillThere) {
                    Write-Host "  $App already deprovisioned" -ForegroundColor Gray
                    $ProvisionedList += $App
                } else {
                    Write-Host "Failed to remove: $App (Provisioned) - $($_.Exception.Message)" -ForegroundColor Red
                }
            }
        }
    }

    # Restore the progress bar setting
    $ProgressPreference = $OldProgress

    Write-Host "`nFinished processing bloatware." -ForegroundColor Cyan
    Write-Host "Items successfully removed: $($ProcessedList.Count)" -ForegroundColor Gray
    Write-Host "Provisioned packages removed: $($ProvisionedList.Count)" -ForegroundColor Gray
    Write-Host "Desktop apps removed: $($DesktopList.Count)" -ForegroundColor Gray
}