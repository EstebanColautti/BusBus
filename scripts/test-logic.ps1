$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
$sdkRoot = [Environment]::GetEnvironmentVariable('SDKROOT', 'User')
if (-not $sdkRoot) { $sdkRoot = [Environment]::GetEnvironmentVariable('SDKROOT', 'Machine') }
if ($sdkRoot) { $env:SDKROOT = $sdkRoot }
$compiler = Get-Command swiftc -ErrorAction SilentlyContinue
if (-not $compiler) { throw 'No se encontro Swift en PATH. Reinicia VS Code despues de instalarlo.' }
$buildPath = Join-Path $projectRoot 'build'
New-Item -ItemType Directory -Force -Path $buildPath | Out-Null
$executable = Join-Path $buildPath 'route-tests.exe'
& $compiler.Source (Join-Path $projectRoot 'BusBus\FavoriteRoutes.swift') (Join-Path $projectRoot 'BusBus\TransitRoute.swift') (Join-Path $projectRoot 'BusBus\RouteCatalog.swift') (Join-Path $projectRoot 'BusBus\CatalogPublic.swift') (Join-Path $projectRoot 'BusBus\CatalogPackage.swift') (Join-Path $projectRoot 'BusBus\JourneyScenario.swift') (Join-Path $projectRoot 'BusBus\CatalogSync.swift') (Join-Path $projectRoot 'BusBus\CatalogCache.swift') (Join-Path $projectRoot 'BusBus\WalkingNavigation.swift') (Join-Path $projectRoot 'BusBus\TransitProgress.swift') (Join-Path $projectRoot 'BusBus\TripPlanner.swift') (Join-Path $projectRoot 'BusBus\RouteAccess.swift') (Join-Path $projectRoot 'BusBus\TripSearchSession.swift') (Join-Path $projectRoot 'tests\main.swift') -o $executable
if ($LASTEXITCODE -ne 0) { throw 'No se pudieron compilar las pruebas.' }
& $executable
if ($LASTEXITCODE -ne 0) { throw 'Fallaron las pruebas de logica.' }
