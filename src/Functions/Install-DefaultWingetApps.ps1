function Install-DefaultWingetApps {
    Show-FunctionBanner "Install Default Winget Apps"
    $Apps = @("Google.Chrome", "Adobe.Acrobat.Reader.64-bit", "Intel.IntelDriverAndSupportAssistant", "Microsoft.Teams", "Microsoft.OneDrive")

    $IsIntelCpu = (Get-CimInstance -ClassName Win32_Processor).Manufacturer -contains "GenuineIntel"

    foreach ($App in $Apps) {
        if ($App -eq "Intel.IntelDriverAndSupportAssistant" -and -not $IsIntelCpu) {
            Write-Host "Skipping $App (non-Intel CPU detected)" -ForegroundColor Yellow
            continue
        }

        Stop-BlockingInstallerProcesses

        $result = Invoke-WingetProcess -ArgumentList "install --id $App --silent --accept-source-agreements --accept-package-agreements --scope machine"
        
        switch ($result.ExitCode) {
            0            { Write-Host "Successfully installed $App" -ForegroundColor Green }
            -1978335189  { Write-Host "$App is already up to date" -ForegroundColor Cyan }
            -1978335216  {
                            # APPINSTALLER_CLI_ERROR_NO_APPLICABLE_INSTALLER - retries without --scope machine
                            Write-Warning "$App failed with --scope machine (no applicable installer), retrying without --scope..."
                            Stop-BlockingInstallerProcesses
                            $retryResult = Invoke-WingetProcess -ArgumentList "install --id $App --silent --accept-source-agreements --accept-package-agreements"

                            switch ($retryResult.ExitCode) {
                                0            { Write-Host "Successfully installed $App (without --scope machine)" -ForegroundColor Green }
                                -1978335189  { Write-Host "$App is already up to date" -ForegroundColor Cyan }
                                default      { Write-Warning "Failed to install $App on retry (Exit code: $($retryResult.ExitCode))" }
                            }
                         }
            default      { Write-Warning "Failed to install $App (Exit code: $($result.ExitCode))" }
        }
    }

    return "Completed"
}