# Makes the upload key for Google Play: the signature that shows an update
# comes from the owner. Run it once, in a terminal:
#
#   powershell -ExecutionPolicy Bypass -File tools\deployment\android_upload_key.ps1
#
# It asks for a password and writes three files to %USERPROFILE%\NightOwlKeys,
# outside the project, so the key can never be committed:
#   night-owl-upload.jks     the key
#   key.properties           where the key is and its password, for the build
#   upload_certificate.pem   the public half, to replace a lost key with
# Only this Windows user can read them. The password is never shown or logged.
# Google keeps the key that phones check (Play App Signing), so a lost upload
# key can be replaced in Play Console; an updated app is never locked out.
param(
    [string]$Folder = (Join-Path $env:USERPROFILE 'NightOwlKeys'),
    [System.Security.SecureString]$Password
)
$ErrorActionPreference = 'Stop'

function Get-Plain([System.Security.SecureString]$Secret) {
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secret)
    try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
}

$key = Join-Path $Folder 'night-owl-upload.jks'
$properties = Join-Path $Folder 'key.properties'
$certificate = Join-Path $Folder 'upload_certificate.pem'
if (Test-Path $key) {
    Write-Host "Түлхүүр аль хэдийн байна: $key" -ForegroundColor Yellow
    Write-Host 'Юу ч өөрчлөөгүй.'
    exit 0
}

$keytool = @(
    (Get-Command keytool -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source),
    $(if ($env:JAVA_HOME) { Join-Path $env:JAVA_HOME 'bin\keytool.exe' }),
    (Join-Path $env:ProgramFiles 'Android\Android Studio\jbr\bin\keytool.exe')
) + @(Get-ChildItem "$env:ProgramFiles\Microsoft\jdk-*\bin\keytool.exe" -ErrorAction SilentlyContinue | ForEach-Object FullName) |
    Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $keytool) { throw 'keytool олдсонгүй (Java эсвэл Android Studio суулгасан байх ёстой).' }

# Plain characters only: the build reads the password from a text file, where
# a backslash, a space or a Cyrillic letter would mean something else.
$allowed = '^[A-Za-z0-9!@#$%^&*()_+=.,?-]{8,64}$'
if ($Password) {
    $secret = Get-Plain $Password
    if ($secret -cnotmatch $allowed) { throw 'Нууц үг тохирохгүй байна.' }
} else {
    Write-Host ''
    Write-Host 'Night Owl аппын гарын үсгийн түлхүүр үүсгэнэ.' -ForegroundColor Cyan
    Write-Host 'Нууц үгээ өөрөө сонгоно: 8-аас дээш тэмдэгт, латин үсэг, тоо.'
    Write-Host 'Бичих үед дэлгэцэд юу ч харагдахгүй, энэ зүгээр.'
    Write-Host ''
    while ($true) {
        $secret = Get-Plain (Read-Host 'Нууц үг' -AsSecureString)
        if ($secret -cnotmatch $allowed) {
            Write-Host '8-аас дээш тэмдэгт, латин үсэг, тоо байх ёстой. Дахин оролдоно уу.' -ForegroundColor Yellow
            continue
        }
        if ((Get-Plain (Read-Host 'Дахин бичнэ үү' -AsSecureString)) -cne $secret) {
            Write-Host 'Хоёр нууц үг таарсангүй. Дахин оролдоно уу.' -ForegroundColor Yellow
            continue
        }
        break
    }
}

$made = -not (Test-Path $Folder)
New-Item -ItemType Directory -Force $Folder | Out-Null
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
if ($made) { & icacls $Folder /inheritance:r /grant:r "${me}:(OI)(CI)F" | Out-Null }

# The password goes through an environment variable, so it is in no command line.
$env:NIGHT_OWL_KEY_PASSWORD = $secret
$ErrorActionPreference = 'Continue'   # keytool writes its notes to stderr
try {
    & $keytool -genkeypair -alias night-owl-upload -keyalg RSA -keysize 4096 -validity 10000 `
        -storetype PKCS12 -keystore $key -storepass:env NIGHT_OWL_KEY_PASSWORD `
        -dname 'CN=Night Owl UB, L=Ulaanbaatar, C=MN' 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $key)) { throw 'Түлхүүр үүсгэж чадсангүй.' }
    & $keytool -exportcert -rfc -alias night-owl-upload -keystore $key `
        -storepass:env NIGHT_OWL_KEY_PASSWORD -file $certificate 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Гэрчилгээг гаргаж чадсангүй.' }
    [IO.File]::WriteAllLines($properties, @(
        "storeFile=$($key -replace '\\', '/')",
        "storePassword=$secret",
        'keyAlias=night-owl-upload',
        "keyPassword=$secret"))
} finally {
    Remove-Item Env:NIGHT_OWL_KEY_PASSWORD
    $secret = $null
}

Write-Host ''
Write-Host 'Боллоо. Түлхүүр бэлэн.' -ForegroundColor Green
Write-Host "1. Нууц үгээ нууц үгийн менежер эсвэл цаасан дээр тэмдэглэж авна уу."
Write-Host "2. Энэ хавтсыг USB зэрэг өөр газар хуулж хадгална уу: $Folder"
Write-Host '3. Нууц үг, хавтсаа хэнд ч бүү өгөөрэй, чатад бүү бичээрэй.'
