try {
    $ErrorActionPreference = 'Stop'
    $tag = $env:RELEASE_TAG
    if (!$tag -and $env:GITHUB_REF_TYPE -eq 'tag') {
        $tag = $env:GITHUB_REF_NAME
    }

    # Start the new per-workflow counter above the legacy commit-count builds (<6000).
    if ($env:GITHUB_RUN_NUMBER) {
        $versionCode = 6000L + [long]$env:GITHUB_RUN_NUMBER
    } else {
        $versionCode = [long](git rev-list --count HEAD).Trim()
    }
    if ($versionCode -lt 1 -or $versionCode -gt 2100000000) {
        throw 'Build number is outside the Android versionCode range'
    }

    $commitHash = (git rev-parse HEAD).Trim()

    $component = '(?:0|[1-9][0-9]*)'
    $core = "$component\.$component\.$component"
    $versionName = $null
    $updatedContent = foreach ($line in (Get-Content -Path 'pubspec.yaml' -Encoding UTF8)) {
        if ($line -match "^version:\s*($core)(?:\+[0-9]+)?\s*$") {
            $nativeVersion = $matches[1]
            $versionName = $nativeVersion
            if ($tag) {
                if ($tag -cnotmatch "^v?(?<name>(?<core>$core)(?:\.$component)?)\z") {
                    throw 'Release tag must be [v]major.minor.patch[.revision]'
                }
                $versionName = $matches.name
                $nativeVersion = $matches.core
            }
            if ($env:RUNNER_OS -eq 'Windows' -and (($nativeVersion.Split('.') + $versionCode | Where-Object { [long]$_ -gt 65535 }))) {
                throw 'Windows file version components must fit in 16 bits'
            }
            # Dart pubspec and Apple marketing versions require three components.
            "version: $nativeVersion+$versionCode"
        }
        else {
            $line
        }
    }

    if ($null -eq $versionName) {
        throw 'version not found'
    }

    $updatedContent | Set-Content -Path 'pubspec.yaml' -Encoding UTF8

    $buildTime = [int]([DateTimeOffset]::Now.ToUnixTimeSeconds())

    $data = @{
        'pili.name' = $versionName
        'pili.code' = $versionCode
        'pili.hash' = $commitHash
        'pili.time' = $buildTime
    }

    $data | ConvertTo-Json -Compress | Out-File 'pili_release.json' -Encoding UTF8

    Add-Content -Path $env:GITHUB_ENV -Value "version=$versionName+$versionCode"
    Add-Content -Path $env:GITHUB_ENV -Value "build_name=$versionName"
}
catch {
    Write-Error "Prebuild Error: $($_.Exception.Message)"
    exit 1
}
