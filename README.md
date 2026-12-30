# emacs-ssh

Emacs portable con «Sudo remoto»: edita desde Windows archivos de configuración de otra máquina por SSH, como root (sudo) si hace falta.

- Sin permisos de administrador y sin instalar nada en el servidor.
- Al abrirlo aparecen tus favoritos y los últimos archivos: un clic y a editar.
- La contraseña se pide una vez al conectar (la misma se prueba con sudo) y no se guarda en disco.
- Si algo falla, te dice el motivo y qué dato corregir.

## Instalar

1. Descarga el proyecto con **Code → Download ZIP** y descomprímelo entero en cualquier carpeta (no lo ejecutes desde dentro del ZIP).
2. Haz doble clic en **`instalar.bat`**. Al terminar se abre Emacs.

El instalador descarga GNU Emacs (versión ZIP) de ftp.gnu.org y `plink.exe` de la web oficial de PuTTY, comprueba sus sumas SHA-256, lo deja todo en `%LOCALAPPDATA%\EmacsSudoRemoto` y crea el acceso directo «Emacs (Sudo remoto)» en el Escritorio y en el menú Inicio.

Para actualizar, cierra Emacs, descarga de nuevo el proyecto y ejecuta `instalar.bat`. Si ya tienes el último Emacs, no lo vuelve a descargar.

### Sin conexión o con los archivos ya descargados

Deja en la misma carpeta que `instalar.bat` cualquiera de estos archivos y se usará en vez de descargarlo. Con los dos, no hace falta Internet:

- **El ZIP de Emacs**, de [ftp.gnu.org](https://ftp.gnu.org/gnu/emacs/windows/) (por ejemplo, `emacs-31.1_1.zip`). Tiene que ser el completo: no valen los `-nodeps` ni el `-installer.exe`. Si hay varios, se usa el de versión más alta.
- **`plink.exe`**, de la [web de PuTTY](https://www.chiark.greenend.org.uk/~sgtatham/putty/latest.html).

Si hay Internet, se comprueban sus sumas oficiales.

### Opciones

Desde una consola, en la carpeta del proyecto:

```bat
rem Instalar en un USB u otra carpeta
instalar.bat -Destino E:\EmacsSudoRemoto

rem Sin accesos directos
instalar.bat -SinAccesos

rem Con archivos que están en otra carpeta
instalar.bat -EmacsZip C:\descargas\emacs-31.1_1.zip -Plink C:\descargas\plink.exe
```

## Usar

1. Pulsa **Conectar…** (o `Ctrl+O`).
2. Rellena servidor, usuario y archivo, y pulsa `Enter`. En «Servidor» también puedes pegar `ana@web01`, `web01:2222`, `ana@web01:/etc/hosts` o `ssh -p 2222 ana@web01`.
3. Escribe tu contraseña. Edita y guarda con `Ctrl+S`: se guarda directamente en el servidor.

Si en «Archivo» pones una carpeta, verás su contenido: un clic abre y `Retroceso` sube a la carpeta anterior.

La primera vez que conectas con un servidor se muestra su huella y se pregunta si confías en él. Si más adelante la huella cambia, también te avisa.

| Teclas | Acción |
|---|---|
| `Ctrl+O` | Conectar |
| `Ctrl+S` | Guardar en el servidor |
| `Ctrl+W` | Cerrar el archivo |
| `Ctrl+F` | Buscar; otra vez `Ctrl+F` o `F3`, siguiente |
| `Ctrl+C`, `Ctrl+X`, `Ctrl+V`, `Ctrl+A` | Copiar, cortar, pegar y seleccionar todo |
| `Ctrl+Z`, `Ctrl+Y` | Deshacer y rehacer |
| `Ctrl+G` | Cancelar lo que esté preguntando |

El menú **Sudo remoto** tiene lo demás: volver al inicio, favoritos, ver la carpeta del archivo, reabrirlo como root sin perder los cambios y desconectar.

Los favoritos y los recientes se guardan en tu perfil, en `%APPDATA%\.emacs.d\sudo-remoto.eld`. Tras una hora sin usarla, la conexión con sudo se cierra y se vuelve a pedir la contraseña.

## Desinstalar

Haz doble clic en **`desinstalar.bat`**. Borra la carpeta y los accesos directos, y conserva tus favoritos. Si instalaste en otra carpeta, indícala: `desinstalar.bat -Destino E:\EmacsSudoRemoto`.

## Posibles problemas

- **La conexión se queda colgada:** pulsa `Ctrl+G`, usa el menú *Sudo remoto → Desconectar* y vuelve a intentarlo.
- **Windows no permite ejecutar scripts:** algunos equipos de empresa lo bloquean por directiva; habla con informática.
- **El antivirus avisa** la primera vez que se ejecuta `plink.exe`: puede ocurrir con programas recién descargados.
- **La descarga falla detrás de un proxy corporativo:** el instalador usa tus credenciales de Windows. Si aun así falla, baja los dos archivos a mano y déjalos junto a `instalar.bat`.

## Usar solo la extensión (Linux, macOS u otro Emacs)

Con Emacs 29 o posterior, copia `lisp/sudo-remoto.el` a una carpeta y añade a tu configuración:

```elisp
(add-to-list 'load-path "/ruta/a/la/carpeta")
(require 'sudo-remoto)
(sudo-remoto-mode 1)
```

Fuera de Windows se conecta con `ssh` en lugar de `plink`. La extensión añade el menú **Sudo remoto**, `C-c s` (conectar) y `C-c S` (reabrir como root); `M-x sudo-remoto-inicio` muestra la pantalla de inicio. Los atajos y menús de estilo Windows son de `lisp/site-start.el`.

## Contenido

| Archivo | Qué es |
|---|---|
| `instalar.bat`, `instalar.ps1` | Instalador portable |
| `desinstalar.bat` | Desinstalador |
| `lisp/sudo-remoto.el` | La extensión |
| `lisp/site-start.el` | Configuración del Emacs portable |
| `pruebas/` | Pruebas automáticas; cada archivo explica cómo ejecutarlo |
| `LEEME.txt` | Resumen para leer en Windows sin conexión |
