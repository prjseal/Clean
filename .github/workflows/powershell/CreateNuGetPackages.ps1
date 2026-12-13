param(
    [Parameter(Mandatory = $true)]
    [string]$Version
)

# Enable verbose output
$VerbosePreference = "Continue"

if (-not $Version) {
    Write-Host "Error: Version parameter is required." -ForegroundColor Red
    exit 1
}

# Skip SSL certificate validation for localhost calls (needed for CI/CD with self-signed certs)
if ($PSVersionTable.PSVersion.Major -ge 6) {
    # PowerShell Core 6+ approach
    Write-Verbose "Configuring certificate validation bypass for PowerShell Core"
} else {
    # Windows PowerShell 5.x approach
    Write-Verbose "Configuring certificate validation bypass for Windows PowerShell"
    add-type @"
    using System.Net;
    using System.Security.Cryptography.X509Certificates;
    public class TrustAllCertsPolicy : ICertificatePolicy {
        public bool CheckValidationResult(
            ServicePoint svcPoint, X509Certificate certificate,
            WebRequest request, int certificateProblem) {
            return true;
        }
    }
"@
    [System.Net.ServicePointManager]::CertificatePolicy = New-Object TrustAllCertsPolicy
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
}

# Get the script's directory
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition

# Find repository root by looking for .git directory
function Get-RepositoryRoot {
    param([string]$StartPath)

    $currentPath = $StartPath
    while ($currentPath) {
        if (Test-Path (Join-Path $currentPath ".git")) {
            return $currentPath
        }
        $parent = Split-Path -Parent $currentPath
        if ($parent -eq $currentPath) {
            break
        }
        $currentPath = $parent
    }
    throw "Could not find repository root (no .git directory found)"
}

# Get the repository root directory
$CurrentDir = Get-RepositoryRoot -StartPath $ScriptDir

# Stops the site started with "dotnet run", and the site process itself.
# On Windows stopping "dotnet run" is enough. On macOS and Linux the site is a
# child process that lives on, keeps its port and holds Umbraco's MainDom lock
# file, which then breaks the template pack further down.
function Stop-UmbracoSiteProcesses {
    param($RunProcess)

    if ($RunProcess -and !$RunProcess.HasExited) {
        Write-Host "Stopping Umbraco process with ID: $($RunProcess.Id)"
        Stop-Process -Id $RunProcess.Id -Force -ErrorAction SilentlyContinue
    }

    foreach ($attempt in 1..10) {
        $siteProcesses = @(Get-Process | Where-Object { $_.Path -like "*$CurrentDir*" -and $_.Id -ne $PID })
        if ($siteProcesses.Count -eq 0) { return }
        foreach ($proc in $siteProcesses) {
            Write-Host "Stopping site process: $($proc.ProcessName) (PID: $($proc.Id))"
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Seconds 1
    }
}

# Get current process ID
$currentPid = $PID

# Find processes related to the template path
$processes = Get-Process | Where-Object {
    $_.Path -like "*$CurrentDir*" -and $_.Id -ne $currentPid
}

foreach ($proc in $processes) {
    Write-Host "Stopping process: $($proc.ProcessName) (PID: $($proc.Id))"
    Stop-Process -Id $proc.Id -Force
}

# find a file within $CurrentDir or descendant directories named ImportPackageXmlMigration.cs
function Get-PackageZipRoot {
    $packageMigrationFiles = Get-ChildItem -Path $CurrentDir -Filter *ImportPackageXmlMigration.cs -Recurse -File
    if ($packageMigrationFiles.Count -eq 0) {
        throw "Could not find ImportPackageXmlMigration.cs in any parent directory."
    }
    
    # return the directory of the first found csproj file
    return $packageMigrationFiles[0].Directory.FullName
}

$OutputFolder = Get-PackageZipRoot

Write-Verbose "Output folder for downloaded package: $OutputFolder"

# write the script directory to verbose output
Write-Verbose "Script directory: $CurrentDir"

$artifactsRoot = Join-Path $CurrentDir ".artifacts"

# Define NuGet destination path
$nugetDestination = Join-Path $artifactsRoot "nuget"

#check if the nuget destination exists, if not create it
if (-not (Test-Path -Path $nugetDestination)) {
    Write-Verbose "Creating NuGet destination directory: $nugetDestination"
    New-Item -ItemType Directory -Path $nugetDestination | Out-Null
}

# iterate through the directory parts to find the solution root (where the Clean.Blog.csproj file is located) 
function Get-SolutionRoot {
    $csprojFiles = Get-ChildItem -Path $CurrentDir -Filter *Clean.Blog.csproj -Recurse -File
    if ($csprojFiles.Count -eq 0) {
        throw "Could not find Clean.Blog.csproj in any parent directory."
    }
    
    # return the directory of the first found csproj file
    return $csprojFiles[0].Directory.FullName
}

# Set the solution root directory
$solutionRoot = Get-SolutionRoot
# Change to the solution root directory
Set-Location -Path $solutionRoot

# write the solution root to verbose output
Write-Verbose "Solution root directory: $solutionRoot"

# ============================================================================
# Configure NuGet sources for package restore
# Extract all configured NuGet sources (including custom ones from PR workflow)
# ============================================================================
Write-Host "`n================================================" -ForegroundColor Cyan
Write-Host "Configuring NuGet Sources for Restore" -ForegroundColor Cyan
Write-Host "================================================" -ForegroundColor Cyan

$allSourcesOutput = dotnet nuget list source
$sourceUrls = @()

# Parse the output to extract source URLs
foreach ($line in $allSourcesOutput) {
    if ($line -match '^\s+(https?://\S+)') {
        $url = $matches[1].Trim()
        $sourceUrls += $url
        Write-Host "  Found source: $url" -ForegroundColor Cyan
    }
}

if ($sourceUrls.Count -eq 0) {
    Write-Host "  Warning: No NuGet sources found, using default behavior" -ForegroundColor Yellow
} else {
    Write-Host "`nFound $($sourceUrls.Count) NuGet source(s)" -ForegroundColor Green
}

# Explicitly restore the solution with all configured sources before starting Umbraco
Write-Host "`n================================================" -ForegroundColor Cyan
Write-Host "Restoring Solution with All Sources" -ForegroundColor Cyan
Write-Host "================================================" -ForegroundColor Cyan

if ($sourceUrls.Count -gt 0) {
    $restoreArgs = @("restore", "Clean.Blog.csproj")
    foreach ($sourceUrl in $sourceUrls) {
        $restoreArgs += "--source"
        $restoreArgs += $sourceUrl
    }

    Write-Host "Running: dotnet $($restoreArgs -join ' ')" -ForegroundColor Yellow
    & dotnet $restoreArgs

    if ($LASTEXITCODE -ne 0) {
        Write-Host "ERROR: Restore failed with exit code $LASTEXITCODE" -ForegroundColor Red
        exit 1
    } else {
        Write-Host "Restore completed successfully" -ForegroundColor Green
    }
} else {
    Write-Host "Running: dotnet restore Clean.Blog.csproj" -ForegroundColor Yellow
    dotnet restore Clean.Blog.csproj

    if ($LASTEXITCODE -ne 0) {
        Write-Host "ERROR: Restore failed with exit code $LASTEXITCODE" -ForegroundColor Red
        exit 1
    }
}

Write-Host "================================================`n" -ForegroundColor Cyan

# Note: README file updates are handled by the release-nuget.yml workflow
# This script focuses only on package creation

# run dotnet run in the current directory to start the Umbraco project
Write-Verbose "Starting Umbraco project to ensure API is running..."

# Start the process and keep a reference (--no-restore since we already restored explicitly)
$umbracoProcess = Start-Process -FilePath "dotnet" -ArgumentList "run --project Clean.Blog.csproj --no-restore" -NoNewWindow -PassThru

Write-Host "Umbraco process started with ID: $($umbracoProcess.Id)"

# wait for the website to start, checking every 10 seconds if the umbraco path is reachable
$maxRetries = 12
$retryCount = 0
$umbracoStarted = $false

while ($retryCount -lt $maxRetries) {
    try {
        $webRequestParams = @{
            Uri = "https://localhost:44340/umbraco"
            UseBasicParsing = $true
            ErrorAction = "Stop"
        }
        # Add SkipCertificateCheck for PowerShell Core
        if ($PSVersionTable.PSVersion.Major -ge 6) {
            $webRequestParams['SkipCertificateCheck'] = $true
        }
        $response = Invoke-WebRequest @webRequestParams
        if ($response.StatusCode -eq 200) {
            Write-Host "Umbraco project is running and responding." -ForegroundColor Green
            $umbracoStarted = $true
            break
        }
    }
    catch {
        Write-Verbose "Waiting for Umbraco project to start... (Attempt $($retryCount + 1) of $maxRetries): $($_.Exception.Message)"
        Start-Sleep -Seconds 10
        $retryCount++
    }
}

# Check if Umbraco started successfully
if (-not $umbracoStarted) {
    Write-Host "ERROR: Umbraco failed to start after $maxRetries attempts." -ForegroundColor Red
    Stop-UmbracoSiteProcesses -RunProcess $umbracoProcess
    exit 1
}

try {
    Write-Verbose "Checking if output folder exists..."
    if (-not (Test-Path -Path $OutputFolder)) {
        Write-Verbose "Output folder does not exist. Creating: $OutputFolder"
        New-Item -ItemType Directory -Path $OutputFolder | Out-Null
    }

    # Step 1: Get Bearer Token
    Write-Verbose "Requesting bearer token from Umbraco API..."
    $tokenUrl = "https://localhost:44340/umbraco/management/api/v1/security/back-office/token"
    $tokenBody = @{
        grant_type    = "client_credentials"
        client_id     = "umbraco-back-office-clean-api-user"
        client_secret = "c9DK0CxvRWklbjR"
    }
    $tokenHeaders = @{
        "Content-Type" = "application/x-www-form-urlencoded"
    }

    $tokenParams = @{
        Method = "Post"
        Uri = $tokenUrl
        Body = $tokenBody
        Headers = $tokenHeaders
        ErrorAction = "Stop"
    }
    # Add SkipCertificateCheck for PowerShell Core
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $tokenParams['SkipCertificateCheck'] = $true
    }
    $response = Invoke-RestMethod @tokenParams
    $accessToken = $response.access_token

    if (-not $accessToken) {
        throw "Failed to retrieve access token."
    }
    Write-Verbose "Access token retrieved successfully."

    # Step 2: Call Package Info API
    Write-Verbose "Creating package for package version: $Version"
    $packageInfoUrl = "https://localhost:44340/api/v1/package/$Version"
    $authHeaders = @{
        "Authorization" = "Bearer $accessToken"
    }

    $packageInfoParams = @{
        Method = "Get"
        Uri = $packageInfoUrl
        Headers = $authHeaders
        ErrorAction = "Stop"
    }
    # Add SkipCertificateCheck for PowerShell Core
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $packageInfoParams['SkipCertificateCheck'] = $true
    }
    $packageInfo = Invoke-RestMethod @packageInfoParams
    Write-Verbose "Package info retrieved successfully."

    # Wait for 30 seconds to ensure package is ready
    Write-Verbose "Waiting for 30 seconds to ensure package is ready..."

    # Step 3: Download Package
    Write-Verbose "Downloading package..."
    $downloadUrl = "https://localhost:44340/umbraco/management/api/v1/package/created/$packageInfo/download/"
    $outputFile = Join-Path $OutputFolder "package.zip"

    $downloadParams = @{
        Method = "Get"
        Uri = $downloadUrl
        Headers = $authHeaders
        OutFile = $outputFile
        ErrorAction = "Stop"
    }
    # Add SkipCertificateCheck for PowerShell Core
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $downloadParams['SkipCertificateCheck'] = $true
    }
    Invoke-RestMethod @downloadParams
    Write-Host "✅ Package downloaded successfully to $outputFile" -ForegroundColor Green
}
catch {
    Write-Host "An error occurred during package download: $($_.Exception.Message)" -ForegroundColor Red

    Stop-UmbracoSiteProcesses -RunProcess $umbracoProcess

    exit 1
}


Stop-UmbracoSiteProcesses -RunProcess $umbracoProcess

# update the Version and PackageVersion in all .csproj files except Clean.Blog.csproj and Clean.Models.csproj

$excludedFiles = @("Clean.Blog.csproj", "Clean.Models.csproj")
$csprojFiles = Get-ChildItem -Path $CurrentDir -Recurse -Filter *.csproj | Where-Object {
    $_.FullName -notmatch "[\\/]bin[\\/]" -and ($excludedFiles -notcontains $_.Name)
}

$updatedFiles = @()
$templatePackPath = $null
$cleanCsprojPath = $null
$umbracoVersion = $null

# Extract base version without suffix (e.g., "7.0.0-rc1" -> "7.0.0")
$baseVersion = $Version -replace '-.*$', ''

# FileVersion uses the four-part form (e.g., "8.0.2" -> "8.0.2.0")
$fileVersionParts = @($baseVersion.Split('.'))
while ($fileVersionParts.Count -lt 4) { $fileVersionParts += '0' }
$fileVersion = ($fileVersionParts | Select-Object -First 4) -join '.'

foreach ($file in $csprojFiles) {
    [xml]$xml = Get-Content $file.FullName

    $ns = $xml.DocumentElement.NamespaceURI
    $nsmgr = New-Object System.Xml.XmlNamespaceManager($xml.NameTable)
    $nsmgr.AddNamespace("ns", $ns)

    $packageVersionNode = $xml.SelectSingleNode("//ns:PackageVersion", $nsmgr)
    $versionNode = $xml.SelectSingleNode("//ns:Version", $nsmgr)
    $informationalVersionNode = $xml.SelectSingleNode("//ns:InformationalVersion", $nsmgr)
    $assemblyVersionNode = $xml.SelectSingleNode("//ns:AssemblyVersion", $nsmgr)
    $fileVersionNode = $xml.SelectSingleNode("//ns:FileVersion", $nsmgr)
    $fileModified = $false

    if ($packageVersionNode) {
        if ($packageVersionNode.InnerText -ne $Version) {
            $packageVersionNode.InnerText = $Version
            $fileModified = $true
            $updatedFiles += "$($file.FullName) (PackageVersion)"
        }
    } elseif ($versionNode) {
        if ($versionNode.InnerText -ne $Version) {
            $versionNode.InnerText = $Version
            $fileModified = $true
            $updatedFiles += "$($file.FullName) (Version)"
        }
    } else {
        $propertyGroup = $xml.SelectSingleNode("//ns:PropertyGroup", $nsmgr)
        if ($propertyGroup) {
            $newNode = $xml.CreateElement("Version", $ns)
            $newNode.InnerText = $Version
            $propertyGroup.AppendChild($newNode) | Out-Null
            $fileModified = $true
            $updatedFiles += "$($file.FullName) (Version added)"
        }
    }

    # Update InformationalVersion to base version (without suffix)
    if ($informationalVersionNode) {
        if ($informationalVersionNode.InnerText -ne $baseVersion) {
            $informationalVersionNode.InnerText = $baseVersion
            $fileModified = $true
            $updatedFiles += "$($file.FullName) (InformationalVersion)"
        }
    } else {
        $propertyGroup = $xml.SelectSingleNode("//ns:PropertyGroup", $nsmgr)
        if ($propertyGroup) {
            $newNode = $xml.CreateElement("InformationalVersion", $ns)
            $newNode.InnerText = $baseVersion
            $propertyGroup.AppendChild($newNode) | Out-Null
            $fileModified = $true
            $updatedFiles += "$($file.FullName) (InformationalVersion added)"
        }
    }

    # Update AssemblyVersion to base version (without suffix)
    if ($assemblyVersionNode) {
        if ($assemblyVersionNode.InnerText -ne $baseVersion) {
            $assemblyVersionNode.InnerText = $baseVersion
            $fileModified = $true
            $updatedFiles += "$($file.FullName) (AssemblyVersion)"
        }
    } else {
        $propertyGroup = $xml.SelectSingleNode("//ns:PropertyGroup", $nsmgr)
        if ($propertyGroup) {
            $newNode = $xml.CreateElement("AssemblyVersion", $ns)
            $newNode.InnerText = $baseVersion
            $propertyGroup.AppendChild($newNode) | Out-Null
            $fileModified = $true
            $updatedFiles += "$($file.FullName) (AssemblyVersion added)"
        }
    }

    # Update FileVersion to the four-part base version, only where the project already sets one
    if ($fileVersionNode) {
        if ($fileVersionNode.InnerText -ne $fileVersion) {
            $fileVersionNode.InnerText = $fileVersion
            $fileModified = $true
            $updatedFiles += "$($file.FullName) (FileVersion)"
        }
    }

    # Clean.csproj references Clean.Core and Clean.Headless as projects, so there are no
    # Clean.* package versions to update here: dotnet pack turns those project references
    # into package dependencies at the versions set above.

    # Save the file if any modifications were made
    if ($fileModified) {
        $xml.Save($file.FullName)
    }

    if ($file.Name -eq "template-pack.csproj") {
        $templatePackPath = $file.FullName
    }

    if ($file.Name -eq "Clean.csproj") {
        $cleanCsprojPath = $file.FullName
        $umbracoNode = $xml.SelectSingleNode("//ns:PackageReference[@Include='Umbraco.Cms.Web.Website']", $nsmgr)
        if ($umbracoNode -and $umbracoNode.HasAttribute("Version")) {
            $umbracoVersion = $umbracoNode.Version
        }
    }
}

if ($updatedFiles.Count -gt 0) {
    Write-Host "`nUpdated the following .csproj files:"
    $updatedFiles | ForEach-Object { Write-Host $_ }
} else {
    Write-Host "`nNo .csproj files were updated. All already had the correct version or were excluded."
}

Write-Host "`nCleaning all bin folders..."
$binFolders = Get-ChildItem -Path $CurrentDir -Recurse -Directory | Where-Object {
    $_.Name -eq "bin" -and $_.FullName -notmatch "[\\/]\.vs[\\/]"
}
foreach ($bin in $binFolders) {
    Write-Host "Emptying: $($bin.FullName)"
    Remove-Item "$($bin.FullName)\*" -Recurse -Force -ErrorAction SilentlyContinue
}

# Add local NuGet source for intermediate packages
Write-Host "`nAdding local NuGet source: $nugetDestination"
$sourceName = "CleanLocalPackages"
$existingSource = dotnet nuget list source | Select-String -Pattern $sourceName
if ($existingSource) {
    dotnet nuget remove source $sourceName
}
dotnet nuget add source $nugetDestination --name $sourceName

# Get all configured NuGet sources for restore operations
Write-Host "`nGetting all configured NuGet sources..."
$allSourcesOutput = dotnet nuget list source
$sourceUrls = @()

# Parse the output to extract source URLs
# The format is typically:
# Registered Sources:
#   1.  nuget.org [Enabled]
#       https://api.nuget.org/v3/index.json
#   2.  CleanLocalPackages [Enabled]
#       D:\a\Clean\Clean\.artifacts\nuget
# Note: Paths may contain spaces (e.g., C:\Program Files\...)
foreach ($line in $allSourcesOutput) {
    # Match URLs (http/https) - match everything after http(s):// to end of line
    if ($line -match '^\s+(https?://.+)$') {
        $url = $matches[1].Trim()
        $sourceUrls += $url
        Write-Host "  Found source: $url" -ForegroundColor Cyan
    }
    elseif ($line -match '^\s+([A-Za-z]:\\.+|/.+)$') {
        # An absolute path: Windows (D:\path\to\folder) or macOS and Linux (/path/to/folder)
        $path = $matches[1].Trim()
        $sourceUrls += $path
        Write-Host "  Found source: $path" -ForegroundColor Cyan
    }
    elseif ($line -match '^\s+(/.+)$') {
        # Unix absolute path (e.g., /path/to/folder)
        $path = $matches[1].Trim()
        $sourceUrls += $path
        Write-Host "  Found source: $path" -ForegroundColor Cyan
    }
}

# Ensure local source is always included (in case parsing missed it)
if ($sourceUrls -notcontains $nugetDestination) {
    $sourceUrls += $nugetDestination
    Write-Host "  Added local source: $nugetDestination" -ForegroundColor Green
}

if ($sourceUrls.Count -eq 0) {
    Write-Host "  Warning: No NuGet sources found, using default behavior" -ForegroundColor Yellow
}

try {
    # Build and pack in dependency order to avoid NU1102 errors
    # Order: Clean.Core -> Clean.Headless -> Clean

    $cleanCorePath = Get-ChildItem -Path $CurrentDir -Recurse -Filter "Clean.Core.csproj" -File | Where-Object {
        $_.FullName -notmatch "[\\/]bin[\\/]" -and $_.FullName -notmatch "[\\/]obj[\\/]"
    } | Select-Object -First 1

    $cleanHeadlessPath = Get-ChildItem -Path $CurrentDir -Recurse -Filter "Clean.Headless.csproj" -File | Where-Object {
        $_.FullName -notmatch "[\\/]bin[\\/]" -and $_.FullName -notmatch "[\\/]obj[\\/]"
    } | Select-Object -First 1

    $cleanPath = Get-ChildItem -Path $CurrentDir -Recurse -Filter "Clean.csproj" -File | Where-Object {
        $_.FullName -notmatch "[\\/]bin[\\/]" -and $_.FullName -notmatch "[\\/]obj[\\/]" -and $_.Name -eq "Clean.csproj"
    } | Select-Object -First 1

    # Step 1: Build and pack Clean.Core
    if ($cleanCorePath) {
        Write-Host "`n=== Building Clean.Core ==="

        # Explicit restore with all configured sources
        if ($sourceUrls.Count -gt 0) {
            Write-Host "Restoring Clean.Core with all configured sources..."
            $restoreArgs = @("restore", $cleanCorePath.FullName)
            foreach ($sourceUrl in $sourceUrls) {
                $restoreArgs += "--source"
                $restoreArgs += $sourceUrl
            }
            & dotnet $restoreArgs

            if ($LASTEXITCODE -ne 0) {
                Write-Host "Warning: Restore failed with exit code $LASTEXITCODE" -ForegroundColor Yellow
            }
        }

        dotnet build $cleanCorePath.FullName --configuration Release --no-restore
        if ($LASTEXITCODE -eq 0) {
            Write-Host "Packing Clean.Core..."
            dotnet pack $cleanCorePath.FullName --configuration Release --no-build

            # Copy to nuget destination immediately
            $corePackage = Get-ChildItem -Path (Split-Path $cleanCorePath.FullName) -Recurse -Filter "Clean.Core.$Version.nupkg" | Where-Object {
                $_.FullName -match "[\\/]Release[\\/]"
            } | Select-Object -First 1

            if ($corePackage) {
                Copy-Item $corePackage.FullName -Destination $nugetDestination -Force
                Write-Host "Copied Clean.Core package to local source" -ForegroundColor Green
            }
        }
    }

    # Step 2: Build and pack Clean.Headless
    if ($cleanHeadlessPath) {
        Write-Host "`n=== Building Clean.Headless ==="

        # Explicit restore with all configured sources
        if ($sourceUrls.Count -gt 0) {
            Write-Host "Restoring Clean.Headless with all configured sources..."
            $restoreArgs = @("restore", $cleanHeadlessPath.FullName)
            foreach ($sourceUrl in $sourceUrls) {
                $restoreArgs += "--source"
                $restoreArgs += $sourceUrl
            }
            & dotnet $restoreArgs

            if ($LASTEXITCODE -ne 0) {
                Write-Host "Warning: Restore failed with exit code $LASTEXITCODE" -ForegroundColor Yellow
            }
        }

        dotnet build $cleanHeadlessPath.FullName --configuration Release --no-restore
        if ($LASTEXITCODE -eq 0) {
            Write-Host "Packing Clean.Headless..."
            dotnet pack $cleanHeadlessPath.FullName --configuration Release --no-build

            # Copy to nuget destination immediately
            $headlessPackage = Get-ChildItem -Path (Split-Path $cleanHeadlessPath.FullName) -Recurse -Filter "Clean.Headless.$Version.nupkg" | Where-Object {
                $_.FullName -match "[\\/]Release[\\/]"
            } | Select-Object -First 1

            if ($headlessPackage) {
                Copy-Item $headlessPackage.FullName -Destination $nugetDestination -Force
                Write-Host "Copied Clean.Headless package to local source" -ForegroundColor Green
            }
        }
    }

    # Step 3: Build and pack Clean (its project references to Clean.Core and Clean.Headless
    # become package dependencies on the versions packed above)
    if ($cleanPath) {
        Write-Host "`n=== Building Clean ==="

        # Explicit restore with all configured sources
        if ($sourceUrls.Count -gt 0) {
            Write-Host "Restoring Clean with all configured sources..."
            $restoreArgs = @("restore", $cleanPath.FullName)
            foreach ($sourceUrl in $sourceUrls) {
                $restoreArgs += "--source"
                $restoreArgs += $sourceUrl
            }
            & dotnet $restoreArgs

            if ($LASTEXITCODE -ne 0) {
                Write-Host "Warning: Restore failed with exit code $LASTEXITCODE" -ForegroundColor Yellow
            }
        }

        dotnet build $cleanPath.FullName --configuration Release --no-restore
        if ($LASTEXITCODE -eq 0) {
            Write-Host "Packing Clean..."
            dotnet pack $cleanPath.FullName --configuration Release --no-build
        }
    }

    # Step 4: Pack template-pack if it exists
    if ($templatePackPath) {
        Write-Host "`n=== Packing template-pack ==="

        # Explicit restore with all configured sources
        if ($sourceUrls.Count -gt 0) {
            Write-Host "Restoring template-pack with all configured sources..."
            $restoreArgs = @("restore", $templatePackPath)
            foreach ($sourceUrl in $sourceUrls) {
                $restoreArgs += "--source"
                $restoreArgs += $sourceUrl
            }
            & dotnet $restoreArgs

            if ($LASTEXITCODE -ne 0) {
                Write-Host "Warning: Restore failed with exit code $LASTEXITCODE" -ForegroundColor Yellow
            }
        }

        dotnet pack $templatePackPath --configuration Release --no-restore
    }
}
finally {
    # Remove the temporary local source
    Write-Host "`nRemoving local NuGet source: $sourceName"
    dotnet nuget remove source $sourceName
}

$releasePackages = Get-ChildItem -Path $CurrentDir -Recurse -Filter *.nupkg | Where-Object {
    $_.FullName -match "[\\/]Release[\\/]" -and $_.Name -like "*$Version*.nupkg"
}

if ($releasePackages.Count -gt 0) {
    Write-Host "`nGenerated the following NuGet packages:"
    foreach ($pkg in $releasePackages) {
        Write-Host $pkg.FullName -ForegroundColor Green
        Copy-Item $pkg.FullName -Destination $nugetDestination -Force
    }
    Write-Host "`nCopied all matching packages to: $nugetDestination"
} else {
    Write-Host "`nNo matching NuGet packages found in Release folders."
}