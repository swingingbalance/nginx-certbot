Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot

function Require-File {
    param([string]$Path)

    $fullPath = Join-Path $root $Path
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        throw "Missing required file: $Path"
    }
}

function Require-Content {
    param(
        [string]$Path,
        [string]$Pattern,
        [string]$Description
    )

    $fullPath = Join-Path $root $Path
    $content = Get-Content -LiteralPath $fullPath -Raw -Encoding UTF8
    if ($content -notmatch $Pattern) {
        throw "$Path does not contain expected content: $Description"
    }
}

function Reject-Content {
    param(
        [string]$Path,
        [string]$Pattern,
        [string]$Description
    )

    $fullPath = Join-Path $root $Path
    $content = Get-Content -LiteralPath $fullPath -Raw -Encoding UTF8
    if ($content -match $Pattern) {
        throw "$Path contains forbidden content: $Description"
    }
}

function Require-ChineseText {
    param(
        [string]$Path,
        [string]$Description
    )

    $fullPath = Join-Path $root $Path
    $content = Get-Content -LiteralPath $fullPath -Raw -Encoding UTF8
    foreach ($char in $content.ToCharArray()) {
        $codepoint = [int][char]$char
        if ($codepoint -ge 0x4E00 -and $codepoint -le 0x9FFF) {
            return
        }
    }

    throw "$Path does not contain expected Chinese text: $Description"
}

Require-File "Dockerfile"
Require-File "docker-entrypoint.sh"
Require-File "templates/http-only.conf.template"
Require-File "templates/https.conf.template"
Require-File "docker-compose.yml"
Require-File "README.md"
Require-File ".editorconfig"
Require-File ".env"

Require-Content "Dockerfile" "nginx:alpine" "base image"
Require-Content "Dockerfile" "certbot" "certbot installation"
Require-Content "Dockerfile" "LANG=C\.UTF-8" "UTF-8 locale environment"
Require-Content "Dockerfile" "ENTRYPOINT" "entrypoint declaration"
Require-Content "docker-entrypoint.sh" "CERTBOT_DOMAINS" "domain environment handling"
Require-Content "docker-entrypoint.sh" "certbot renew" "automatic renewal loop"
Require-Content "templates/http-only.conf.template" "charset utf-8" "UTF-8 response charset"
Require-Content "templates/http-only.conf.template" "\.well-known/acme-challenge" "ACME challenge location"
Require-ChineseText "docker-entrypoint.sh" "Chinese comments"
Require-ChineseText "templates/http-only.conf.template" "Chinese comments"
Require-Content "templates/https.conf.template" "charset utf-8" "UTF-8 response charset"
Require-Content "templates/https.conf.template" "ssl_certificate" "TLS certificate wiring"
Require-Content "templates/https.conf.template" "proxy_pass" "upstream proxy support"
Require-ChineseText "templates/https.conf.template" "Chinese comments"
Require-Content "templates/https.conf.template" "proxy_buffering off" "streaming response buffering disabled"
Require-Content "templates/https.conf.template" "proxy_request_buffering off" "streaming request buffering disabled"
Require-Content "templates/https.conf.template" "X-Accel-Buffering" "streaming buffering header"
Require-Content "templates/http-only.conf.template" "proxy_buffering off" "streaming response buffering disabled"
Require-Content "docker-entrypoint.sh" "NGINX_PROXY_READ_TIMEOUT" "streaming timeout default"
Require-Content ".env" "CERTBOT_DOMAINS=" "centralized domain environment"
Require-Content ".env" "CERTBOT_EMAIL=" "centralized email environment"
Require-Content ".env" "CERTBOT_AGREE_TOS=" "centralized terms environment"
Require-Content ".env" "UPSTREAM=" "centralized upstream environment"
Require-Content ".env" "NGINX_PROXY_READ_TIMEOUT=" "centralized streaming timeout"
Require-ChineseText ".env" "Chinese environment comments"
Require-Content "docker-compose.yml" "env_file:" "compose uses env file"
Reject-Content "docker-compose.yml" "CERTBOT_DOMAINS:" "compose should not inline environment values"
Require-Content "README.md" "CERTBOT_DOMAINS" "required domain documentation"
Require-Content "README.md" "CERTBOT_EMAIL" "required email documentation"
$docDeploymentChecklist = -join ([char[]](0x90E8, 0x7F72, 0x68C0, 0x67E5, 0x6E05, 0x5355))
$docTroubleshooting = -join ([char[]](0x5E38, 0x89C1, 0x95EE, 0x9898))
$docOperations = -join ([char[]](0x8FD0, 0x7EF4, 0x547D, 0x4EE4))
$docProjectStructure = -join ([char[]](0x9879, 0x76EE, 0x7ED3, 0x6784))
Require-Content "README.md" $docDeploymentChecklist "deployment checklist documentation"
Require-Content "README.md" $docTroubleshooting "troubleshooting documentation"
Require-Content "README.md" $docOperations "operations documentation"
Require-Content "README.md" $docProjectStructure "project structure documentation"
Reject-Content "docker-entrypoint.sh" "set -- \`$DOMAIN_LIST" "domain parsing must not overwrite Docker command arguments"

$utf8 = [System.Text.UTF8Encoding]::new($false, $true)
$textFiles = @(
    ".editorconfig",
    ".dockerignore",
    ".env",
    "Dockerfile",
    "docker-compose.yml",
    "docker-entrypoint.sh",
    "README.md",
    "templates/http-only.conf.template",
    "templates/https.conf.template",
    "tests/verify.ps1"
)
foreach ($textFile in $textFiles) {
    $path = Join-Path $root $textFile
    $bytes = [System.IO.File]::ReadAllBytes($path)
    try {
        [void]$utf8.GetString($bytes)
    } catch {
        throw "$textFile is not valid UTF-8"
    }
}

$entrypointBytes = [System.IO.File]::ReadAllBytes((Join-Path $root "docker-entrypoint.sh"))
for ($i = 0; $i -lt $entrypointBytes.Length - 1; $i++) {
    if ($entrypointBytes[$i] -eq 13 -and $entrypointBytes[$i + 1] -eq 10) {
        throw "docker-entrypoint.sh must use LF line endings"
    }
}

$sh = Get-Command sh -ErrorAction SilentlyContinue
if ($null -ne $sh) {
    & sh -n (Join-Path $root "docker-entrypoint.sh")
    if ($LASTEXITCODE -ne 0) {
        throw "docker-entrypoint.sh failed sh -n"
    }
} else {
    Write-Host "sh not found; skipped shell syntax check"
}

Write-Host "Static verification passed"
