<#
.SYNOPSIS
  Prepara un Emacs portable con plink y la extensión «Sudo remoto».

.DESCRIPTION
  No instala nada en el sistema ni necesita permisos de administrador:
  descarga la versión ZIP de GNU Emacs para Windows y plink.exe (PuTTY),
  los deja en una carpeta de tu usuario, añade la extensión y crea accesos
  directos en tu Escritorio y en tu menú Inicio.

  Para quitarlo todo basta con «desinstalar.bat» (o borrar la carpeta y
  los accesos directos).

.PARAMETER Destino
  Carpeta donde dejar Emacs. Por defecto: %LOCALAPPDATA%\EmacsSudoRemoto.
  Puede ser también un USB, por ejemplo E:\EmacsSudoRemoto.

.PARAMETER EmacsZip
  Ruta o URL de un ZIP de Emacs concreto. Si no se indica, se usa el que haya
  junto a este instalador (por ejemplo, emacs-31.1_1.zip) y, si no hay
  ninguno, se descarga el más reciente de ftp.gnu.org.

.PARAMETER Plink
  Ruta o URL de plink.exe. Si no se indica, se usa el que haya junto a este
  instalador y, si no hay ninguno, se descarga la última versión oficial de
  64 bits.

.PARAMETER SinAccesos
  No crear accesos directos.

.PARAMETER Forzar
  No preguntar nada, volver a descargar Emacs aunque ya esté al día y no
  abrirlo al terminar.

.PARAMETER Desinstalar
  Borrar la carpeta de Emacs y los accesos directos. Tus favoritos, en
  %APPDATA%\.emacs.d\sudo-remoto.eld, no se borran.
#>
[CmdletBinding()]
param(
    [string]$Destino,
    [string]$EmacsZip,
    [string]$Plink = 'https://the.earth.li/~sgtatham/putty/latest/w64/plink.exe',
    [string]$EspejoGnu = 'https://ftp.gnu.org/gnu/emacs/windows/',
    [switch]$SinAccesos,
    [switch]$Forzar,
    [switch]$Desinstalar
)

$ErrorActionPreference = 'Stop'
# Errores con un mensaje claro, sin volcado técnico.
trap { Write-Host ''; Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
$ProgressPreference = 'SilentlyContinue'   # Sin barra de progreso: descarga mucho más rápido.

$EsWindows = [Environment]::OSVersion.Platform -eq 'Win32NT'
if (-not $Destino) {
    if (-not $env:LOCALAPPDATA) { throw 'Indica la carpeta de destino con -Destino.' }
    $Destino = Join-Path $env:LOCALAPPDATA 'EmacsSudoRemoto'
}
$Destino = [IO.Path]::GetFullPath($Destino)
$Marca = '.emacs-sudo-remoto'
$NombreAcceso = 'Emacs (Sudo remoto).lnk'
$Origen = $PSScriptRoot
$PlinkIndicado = $PSBoundParameters.ContainsKey('Plink')

# Conexiones seguras y proxy corporativo (si lo hay) con tu usuario de Windows.
try {
    [Net.ServicePointManager]::SecurityProtocol =
        [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch { }
try {
    [Net.WebRequest]::DefaultWebProxy.Credentials = [Net.CredentialCache]::DefaultNetworkCredentials
} catch { }

function Paso([string]$Texto) { Write-Host ''; Write-Host "==> $Texto" -ForegroundColor Cyan }
function Info([string]$Texto) { Write-Host "    $Texto" }

function Es-Url([string]$Texto) { return $Texto -match '^https?://' }

function Leer-Web([string]$Url) {
    for ($i = 1; $i -le 3; $i++) {
        try {
            $texto = (Invoke-WebRequest -Uri $Url -UseBasicParsing).Content
            if ($texto -is [byte[]]) { $texto = [Text.Encoding]::UTF8.GetString($texto) }
            return $texto
        }
        catch { if ($i -eq 3) { throw "No se pudo leer $Url : $($_.Exception.Message)" }; Start-Sleep -Seconds (2 * $i) }
    }
}

# Descarga mostrando el avance: son muchos megas y, sin él, parece colgado.
function Bajar-Archivo([string]$Url, [string]$Archivo) {
    $peticion = [Net.WebRequest]::Create($Url)
    $peticion.UserAgent = 'Mozilla/5.0 PowerShell'   # ftp.gnu.org rechaza las peticiones sin él.
    $peticion.ReadWriteTimeout = 60000
    $respuesta = $peticion.GetResponse()
    try {
        $total = $respuesta.ContentLength
        $entrada = $respuesta.GetResponseStream()
        $salida = [IO.File]::Create($Archivo)
        try {
            $bloque = New-Object byte[] 1MB
            $leido = [long]0; $mostrado = -1
            while (($n = $entrada.Read($bloque, 0, $bloque.Length)) -gt 0) {
                $salida.Write($bloque, 0, $n)
                $leido += $n
                if ($total -gt 10MB) {
                    $parte = [int][Math]::Floor(100 * $leido / $total)
                    if ($parte -ne $mostrado) {
                        $mostrado = $parte
                        Write-Host ("`r    {0,3} %  de {1:N0} MB" -f $parte, ($total / 1MB)) -NoNewline
                    }
                }
            }
        } finally { $salida.Dispose() }
        if ($mostrado -ge 0) { Write-Host '' }
        if ($total -gt 0 -and $leido -ne $total) { throw 'la descarga se ha cortado' }
    } finally { $respuesta.Close() }
}

function Descargar([string]$Url, [string]$Archivo) {
    for ($i = 1; $i -le 3; $i++) {
        try { Bajar-Archivo $Url $Archivo; return }
        catch {
            if ($i -eq 3) { throw "No se pudo descargar $Url : $($_.Exception.Message)" }
            Write-Host ''
            Info "Reintentando ($i)..."
            Start-Sleep -Seconds (2 * $i)
        }
    }
}

# Devuelve la URL del ZIP más reciente de Emacs (el completo, con dependencias).
function Buscar-ZipEmacs([string]$Base) {
    if (-not $Base.EndsWith('/')) { $Base += '/' }
    $indice = Leer-Web $Base
    $ramas = [regex]::Matches($indice, 'href="(?:[^"]*/)?emacs-(\d+)/"') |
        ForEach-Object { [int]$_.Groups[1].Value } | Sort-Object -Unique -Descending
    if (-not $ramas) { throw "No encuentro versiones de Emacs en $Base" }
    foreach ($rama in $ramas) {
        $url = "${Base}emacs-$rama/"
        $zip = Elegir-ZipEmacs (Leer-Web $url)
        if ($zip) { return "$url$zip" }
    }
    throw "No encuentro ningún ZIP de Emacs en $Base"
}

# De un listado HTML, elige emacs-X.Y.zip o emacs-X.Y_N.zip con la versión más alta.
# Descarta los -no-deps.zip, -deps.zip, instaladores y versiones de prueba.
function Elegir-ZipEmacs([string]$Html) {
    $candidatos = [regex]::Matches($Html, 'href="(?:[^"]*/)?(emacs-(\d+)\.(\d+)(?:_(\d+))?\.zip)"') | ForEach-Object {
        $rev = 0
        if ($_.Groups[4].Success) { $rev = [int]$_.Groups[4].Value }
        [pscustomobject]@{
            Nombre  = $_.Groups[1].Value
            Version = [version]::new([int]$_.Groups[2].Value, [int]$_.Groups[3].Value, $rev)
        }
    }
    $mejor = $candidatos | Sort-Object Version -Descending | Select-Object -First 1
    if ($mejor) { return $mejor.Nombre }
    return $null
}

# Nombre de un ZIP sin su carpeta ni el " (1)" que añaden los navegadores.
function Nombre-Zip([string]$Ruta) {
    return ($Ruta -replace '^.*[\\/]', '') -replace '\s*\(\d+\)(?=\.zip$)', ''
}

# ZIP de Emacs que haya junto al instalador; si hay varios, el de versión más alta.
# No valen los -nodeps.zip (les faltan archivos) ni el instalador .exe (no es portable).
function Buscar-ZipLocal([string]$Carpeta) {
    $mejor = Get-ChildItem -LiteralPath $Carpeta -File -Filter 'emacs-*.zip' | ForEach-Object {
        if ((Nombre-Zip $_.Name) -match '^emacs-(\d+)\.(\d+)(?:_(\d+))?(?:-UCRT64)?\.zip$') {
            [pscustomobject]@{
                Ruta    = $_.FullName
                Version = [version]::new([int]$Matches[1], [int]$Matches[2], [int]('0' + $Matches[3]))
            }
        }
    } | Sort-Object Version -Descending | Select-Object -First 1
    if ($mejor) { return $mejor.Ruta }
    $otro = Get-ChildItem -LiteralPath $Carpeta -File -Filter 'emacs-*' |
        Where-Object { $_.Name -match '^emacs-\d.*(installer.*\.exe|no-?deps.*\.zip)$' } | Select-Object -First 1
    if ($otro) {
        Write-Host "    AVISO: $($otro.Name) no sirve aquí; hace falta el ZIP completo (emacs-VERSIÓN.zip). Se descargará." -ForegroundColor Yellow
    }
    return $null
}

# plink.exe que haya junto al instalador (o "plink (1).exe"); si hay varios, el más nuevo.
function Buscar-PlinkLocal([string]$Carpeta) {
    $mejor = Get-ChildItem -LiteralPath $Carpeta -File -Filter 'plink*.exe' |
        Where-Object { $_.Name -match '^plink\s*(\(\d+\))?\.exe$' } |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($mejor) { return $mejor.FullName }
    return $null
}

# Busca en un listado de sumas la que corresponde a $Nombre ("<sha256>  [*]nombre").
function Leer-Suma([string]$Texto, [string]$Nombre) {
    foreach ($linea in ($Texto -split "`r?`n")) {
        if ($linea -match '^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$' -and $Matches[2] -eq $Nombre) {
            return $Matches[1].ToLower()
        }
    }
    return $null
}

# Suma SHA-256 publicada por GNU para el ZIP, en su misma carpeta de ftp.gnu.org
# (archivos emacs-*-sha256sum.txt o emacs-*-sha256sums.txt).
function Buscar-SumaEmacs([string]$UrlZip) {
    $corte = $UrlZip.LastIndexOf('/') + 1
    $carpeta = $UrlZip.Substring(0, $corte)
    $sumas = [regex]::Matches((Leer-Web $carpeta), 'href="(?:[^"]*/)?(emacs-[^"/]*-sha256sums?\.txt)"') |
        ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
    foreach ($s in $sumas) {
        $suma = Leer-Suma (Leer-Web "$carpeta$s") $UrlZip.Substring($corte)
        if ($suma) { return $suma }
    }
    return $null
}

# Suma SHA-256 publicada por PuTTY: .../latest/sha256sums, con nombres como w64/plink.exe.
function Buscar-SumaPlink([string]$Url) {
    if ($Url -notmatch '^(https?://.+/)([^/]+/plink\.exe)$') { return $null }
    $base = $Matches[1]; $nombre = $Matches[2]
    return Leer-Suma (Leer-Web "${base}sha256sums") $nombre
}

function Comprobar-Suma([string]$Archivo, $Esperada, [string]$Que) {
    $obtenida = (Get-FileHash -LiteralPath $Archivo -Algorithm SHA256).Hash.ToLower()
    if (-not $Esperada) {
        Write-Host "    AVISO: no encuentro la suma SHA-256 oficial de $Que; no se ha podido comprobar." -ForegroundColor Yellow
        Info "SHA-256 del archivo: $obtenida"
    } elseif ($obtenida -ne $Esperada) {
        throw "La descarga de $Que está dañada o no es la oficial (su SHA-256 no coincide). Vuelve a intentarlo."
    } else { Info "Suma SHA-256 de ${Que}: correcta." }
}

# Solo se reemplaza o borra lo que creó este instalador (tiene su marca) o una
# carpeta vacía. Un Emacs instalado por otros medios no se toca.
function Es-NuestraCarpeta([string]$Carpeta) {
    if (Test-Path -LiteralPath (Join-Path $Carpeta $Marca)) { return $true }
    return -not (Get-ChildItem -LiteralPath $Carpeta -Force | Select-Object -First 1)
}

function Exigir-Nuestra([string]$Carpeta) {
    if (-not (Es-NuestraCarpeta $Carpeta)) {
        throw "La carpeta $Carpeta contiene cosas que no creó este instalador: no la toco. Elige otra con -Destino."
    }
}

function Exigir-EmacsCerrado([string]$Carpeta) {
    if (-not $EsWindows) { return }
    $prefijo = $Carpeta.TrimEnd('\') + '\'
    $abiertos = Get-Process -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith($prefijo, [StringComparison]::OrdinalIgnoreCase) }
    if ($abiertos) { throw 'Emacs está abierto. Guarda tu trabajo, ciérralo y vuelve a intentarlo.' }
}

function Rutas-Accesos {
    if (-not $EsWindows) { return @() }
    return @(
        (Join-Path ([Environment]::GetFolderPath('Desktop')) $NombreAcceso),
        (Join-Path ([Environment]::GetFolderPath('Programs')) $NombreAcceso)
    )
}

function Borrar-Carpeta([string]$Carpeta) {
    if (-not (Test-Path -LiteralPath $Carpeta)) { return }
    Exigir-Nuestra $Carpeta
    Remove-Item -LiteralPath $Carpeta -Recurse -Force
}

# ---------------------------------------------------------------- Desinstalar
if ($Desinstalar) {
    Paso "Desinstalando Emacs de $Destino"
    if (-not (Test-Path $Destino)) { Info 'No hay nada instalado en esa carpeta.' }
    else {
        Exigir-Nuestra $Destino
        Exigir-EmacsCerrado $Destino
        if (-not $Forzar) {
            $r = Read-Host "Se borrará la carpeta $Destino. ¿Continuar? (S/N)"
            if ($r -notmatch '^[sSyY]') { Info 'Cancelado.'; exit 1 }
        }
        Borrar-Carpeta $Destino
        Info 'Carpeta borrada.'
    }
    foreach ($a in Rutas-Accesos) { if (Test-Path $a) { Remove-Item -LiteralPath $a -Force; Info "Acceso directo borrado: $a" } }
    Info 'Tus favoritos (%APPDATA%\.emacs.d\sudo-remoto.eld) se conservan.'
    exit 0
}

# ------------------------------------------------------------------ Instalar
Write-Host 'Emacs portable con plink y «Sudo remoto»' -ForegroundColor Green
Info "Carpeta de destino: $Destino"
Info 'No se necesitan permisos de administrador ni se instala nada en el sistema.'

foreach ($f in 'lisp\sudo-remoto.el', 'lisp\site-start.el') {
    if (-not (Test-Path (Join-Path $Origen $f))) { throw "Falta $f junto a este instalador." }
}

if (Test-Path -LiteralPath $Destino) {
    Exigir-Nuestra $Destino
    Exigir-EmacsCerrado $Destino
}

# Se trabaja en una carpeta temporal junto al destino (mismo disco, por si es un USB).
$padre = Split-Path $Destino -Parent
New-Item -ItemType Directory -Force -Path $padre | Out-Null
$trabajo = Join-Path $padre ('.emacs-instalando-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $trabajo | Out-Null

try {
    # 1. Emacs
    Paso '1/4  Emacs para Windows (versión ZIP portable)'
    $zip = Join-Path $trabajo 'emacs.zip'
    $junto = $false
    if (-not $EmacsZip) {
        $EmacsZip = Buscar-ZipLocal $Origen
        $junto = [bool]$EmacsZip
    }
    if (-not $EmacsZip) {
        Info "Buscando la versión más reciente en $EspejoGnu ..."
        $EmacsZip = Buscar-ZipEmacs $EspejoGnu
    }
    # Si ese Emacs ya está puesto, basta con renovar plink y la extensión.
    $archivoMarca = Join-Path $Destino $Marca
    $alDia = -not $Forzar -and ($junto -or (Es-Url $EmacsZip)) -and
        (Test-Path -LiteralPath (Join-Path (Join-Path $Destino 'bin') 'runemacs.exe')) -and
        (Test-Path -LiteralPath $archivoMarca) -and
        ((Nombre-Zip (Get-Content -LiteralPath $archivoMarca -Raw).Trim()) -eq (Nombre-Zip $EmacsZip))
    if ($alDia) {
        Info "Ya tienes puesto $(Nombre-Zip $EmacsZip): solo se actualiza lo demás."
    } elseif (Es-Url $EmacsZip) {
        Info "Descargando $EmacsZip"
        Descargar $EmacsZip $zip
        $suma = $null
        try { $suma = Buscar-SumaEmacs $EmacsZip } catch { }
        Comprobar-Suma $zip $suma 'Emacs'
    } else {
        Info "Usando $EmacsZip"
        Copy-Item -LiteralPath $EmacsZip -Destination $zip
        if ($junto) {
            # Si hay Internet se compara con la suma oficial: detecta descargas a medias.
            $nombre = Nombre-Zip $EmacsZip
            $rama = [regex]::Match($nombre, '\d+').Value
            $suma = $null
            try { $suma = Buscar-SumaEmacs "$($EspejoGnu.TrimEnd('/'))/emacs-$rama/$nombre" } catch { }
            if ($suma -and (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $suma) {
                throw "$EmacsZip está dañado o no es el oficial (su SHA-256 no coincide). Bórralo para que se descargue de nuevo."
            }
            Comprobar-Suma $zip $suma 'Emacs'
        }
    }

    if ($alDia) { $raiz = $Destino }
    else {
        Paso '2/4  Descomprimiendo'
        $extraido = Join-Path $trabajo 'extraido'
        New-Item -ItemType Directory -Path $extraido | Out-Null
        $tar = Get-Command tar.exe -ErrorAction SilentlyContinue
        if (-not $tar -and -not $EsWindows) { $tar = Get-Command tar -ErrorAction SilentlyContinue }
        $hecho = $false
        if ($tar) {
            # En PowerShell 5.1, un mensaje de tar por stderr no debe abortar el script.
            $anterior = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try { & $tar.Source -xf $zip -C $extraido 2>&1 | Out-Null; $hecho = ($LASTEXITCODE -eq 0) }
            catch { $hecho = $false }
            finally { $ErrorActionPreference = $anterior }
        }
        if (-not $hecho) {
            Info 'Usando el descompresor de PowerShell (más lento)...'
            Expand-Archive -LiteralPath $zip -DestinationPath $extraido -Force
        }
        $runemacs = Get-ChildItem -Path $extraido -Recurse -Filter 'runemacs.exe' | Select-Object -First 1
        if (-not $runemacs) { throw 'El ZIP no contiene bin\runemacs.exe: ¿es un ZIP de Emacs para Windows?' }
        $raiz = Split-Path (Split-Path $runemacs.FullName -Parent) -Parent
    }

    # 2. plink
    Paso '3/4  plink.exe (PuTTY)'
    $plinkDestino = Join-Path $trabajo 'plink.exe'   # Se coloca cuando esté comprobado.
    $urlPlink = $Plink
    $plinkJunto = $null
    if (-not $PlinkIndicado) { $plinkJunto = Buscar-PlinkLocal $Origen }
    if ($plinkJunto) { $Plink = $plinkJunto }
    if (Es-Url $Plink) {
        Info "Descargando $Plink"
        Descargar $Plink $plinkDestino
        $suma = $null
        try { $suma = Buscar-SumaPlink $Plink } catch { }
        Comprobar-Suma $plinkDestino $suma 'plink'
    }
    else {
        Info "Usando $Plink"
        Copy-Item -LiteralPath $Plink -Destination $plinkDestino
    }
    $cabecera = [IO.File]::ReadAllBytes($plinkDestino) | Select-Object -First 2
    if ((Get-Item $plinkDestino).Length -lt 100KB -or $cabecera[0] -ne 0x4D -or $cabecera[1] -ne 0x5A) {
        if ($plinkJunto) { throw "$plinkJunto no es un programa válido. Bórralo para que se descargue de nuevo." }
        throw 'Lo descargado como plink.exe no es un programa válido (¿un proxy ha devuelto una página web?).'
    }
    if ($plinkJunto) {
        # Puede ser una versión anterior, así que no coincidir no es un error.
        $suma = $null
        try { $suma = Buscar-SumaPlink $urlPlink } catch { }
        if (-not $suma) { Comprobar-Suma $plinkDestino $null 'plink' }
        elseif ((Get-FileHash -LiteralPath $plinkDestino -Algorithm SHA256).Hash -eq $suma) {
            Info 'Suma SHA-256 de plink: correcta.'
        } else {
            Write-Host '    AVISO: este plink.exe no es la última versión oficial de 64 bits. Se usa igualmente;' -ForegroundColor Yellow
            Write-Host '    si no sabes de dónde salió, bórralo y repite para descargar el oficial.' -ForegroundColor Yellow
        }
    }
    Copy-Item -LiteralPath $plinkDestino -Destination (Join-Path $raiz 'bin') -Force

    # 3. Extensión y configuración
    Paso '4/4  Extensión «Sudo remoto» y configuración'
    $siteLisp = Join-Path $raiz 'share\emacs\site-lisp'
    if (-not $EsWindows) { $siteLisp = Join-Path $raiz 'share/emacs/site-lisp' }
    New-Item -ItemType Directory -Force -Path $siteLisp | Out-Null
    $siteStart = Join-Path $siteLisp 'site-start.el'
    if (-not $alDia -and (Test-Path $siteStart)) {
        Move-Item -LiteralPath $siteStart -Destination (Join-Path $siteLisp 'site-start-original.el') -Force
        Info 'El site-start.el que traía Emacs se conserva como site-start-original.el.'
    }
    Copy-Item -LiteralPath (Join-Path $Origen 'lisp\sudo-remoto.el') -Destination $siteLisp -Force
    Copy-Item -LiteralPath (Join-Path $Origen 'lisp\site-start.el') -Destination $siteLisp -Force
    Set-Content -LiteralPath (Join-Path $raiz $Marca) -Value "Instalado por instalar.ps1 el $(Get-Date -Format s) desde $EmacsZip"

    if (-not $alDia) {
        # 4. Colocar en su sitio. La instalación anterior se aparta y solo se borra
        #    cuando la nueva ya está en su lugar: si algo falla, se restaura.
        $anterior = $null
        if (Test-Path -LiteralPath $Destino) {
            $anterior = "$trabajo-anterior"
            try { Move-Item -LiteralPath $Destino -Destination $anterior }
            catch { $anterior = $null; throw "No se puede reemplazar $Destino (¿está abierto Emacs o alguno de sus archivos?). La instalación anterior sigue intacta." }
        }
        try { Move-Item -LiteralPath $raiz -Destination $Destino }
        catch {
            if ($anterior) { Move-Item -LiteralPath $anterior -Destination $Destino }
            throw
        }
        if ($anterior) { Remove-Item -LiteralPath $anterior -Recurse -Force -ErrorAction SilentlyContinue }
    }
} finally {
    if (Test-Path $trabajo) { Remove-Item -LiteralPath $trabajo -Recurse -Force -ErrorAction SilentlyContinue }
}

$exe = Join-Path $Destino 'bin\runemacs.exe'

if (-not $SinAccesos -and $EsWindows) {
    Paso 'Accesos directos'
    $shell = New-Object -ComObject WScript.Shell
    foreach ($ruta in Rutas-Accesos) {
        New-Item -ItemType Directory -Force -Path (Split-Path $ruta -Parent) | Out-Null
        $acceso = $shell.CreateShortcut($ruta)
        $acceso.TargetPath = $exe
        $acceso.WorkingDirectory = $env:USERPROFILE
        $acceso.Description = 'Emacs portable para editar archivos remotos con sudo'
        $acceso.IconLocation = "$exe,0"
        $acceso.Save()
        Info $ruta
    }
}

Write-Host ''
Write-Host 'Listo.' -ForegroundColor Green
Info "Emacs está en: $Destino"
Info 'Ábrelo cuando quieras con el acceso directo «Emacs (Sudo remoto)».'
Info 'Para quitarlo: desinstalar.bat'

if ($EsWindows -and -not $Forzar) {
    Info 'Abriendo Emacs...'
    Start-Process -FilePath $exe -WorkingDirectory $env:USERPROFILE
    Start-Sleep -Seconds 3
}
