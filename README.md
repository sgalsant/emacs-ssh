# emacs-ssh

Emacs portable con «Sudo remoto»: edita desde Windows archivos de configuración de otra máquina por SSH, como root (sudo) si hace falta.

- Sin permisos de administrador y sin instalar nada en el servidor.
- Un diálogo pide servidor, usuario, puerto y archivo, y recuerda la última conexión.
- Favoritos para los archivos que editas a menudo.
- Las contraseñas se piden al conectar y no se guardan en disco.

## Instalar

1. Descarga el proyecto con **Code → Download ZIP** y descomprímelo entero en cualquier carpeta (no lo ejecutes desde dentro del ZIP).
2. Haz doble clic en **`instalar.bat`**, que:
   - Descarga GNU Emacs (versión ZIP) desde ftp.gnu.org y `plink.exe` desde la web oficial de PuTTY, y comprueba sus sumas SHA-256.
   - Lo deja todo en `%LOCALAPPDATA%\EmacsSudoRemoto`.
   - Crea el acceso directo «Emacs (Sudo remoto)» en el Escritorio y en el menú Inicio.

Para actualizar a la última versión, cierra Emacs y vuelve a ejecutar `instalar.bat`.

### Opciones

Desde una consola, en la carpeta del proyecto:

```bat
rem Instalar en un USB u otra carpeta
instalar.bat -Destino E:\EmacsSudoRemoto

rem Sin accesos directos
instalar.bat -SinAccesos

rem Sin Internet, con archivos ya descargados
instalar.bat -EmacsZip C:\descargas\emacs-31.1_1.zip -Plink C:\descargas\plink.exe
```

## Usar

| Teclas | Acción |
|---|---|
| `Ctrl+C` y luego `s` | Abrir el diálogo de conexión |
| `Ctrl+C` y luego `S` (mayúscula) | Reabrir como root el archivo actual, conservando los cambios |
| `Ctrl+S` | Guardar directamente en el servidor |
| `Ctrl+F` | Buscar |
| `Ctrl+C`, `Ctrl+X`, `Ctrl+V`, `Ctrl+Z` | Copiar, cortar, pegar y deshacer |

En el diálogo, `Tab` cambia de campo, `Espacio` marca las casillas, `Enter` conecta y `Esc` cancela. Si en «Archivo» pones una carpeta, se muestra su contenido para que elijas.

Todo está también en el menú **Sudo remoto**.

La primera vez que conectas con un servidor, plink muestra su huella y pregunta si confías en ella: compruébala y responde `y`.

La última conexión y los favoritos se guardan en tu perfil, en `%APPDATA%\.emacs.d\sudo-remoto.eld`.

## Desinstalar

Haz doble clic en **`desinstalar.bat`**. Borra la carpeta y los accesos directos, y conserva tus favoritos. Si instalaste en otra carpeta, indícala: `desinstalar.bat -Destino E:\EmacsSudoRemoto`.

## Posibles problemas

- **La contraseña falla o la conexión se queda colgada:** usa el menú *Sudo remoto → Cerrar conexiones* y vuelve a intentarlo.
- **Windows no permite ejecutar scripts:** algunos equipos de empresa lo bloquean por directiva; habla con informática.
- **El antivirus avisa** la primera vez que se ejecuta `plink.exe`: puede ocurrir con programas recién descargados.
- **La descarga falla detrás de un proxy corporativo:** el instalador usa tus credenciales de Windows. Si aun así falla, baja los dos archivos a mano y usa `-EmacsZip` y `-Plink`.

## Usar solo la extensión (Linux, macOS u otro Emacs)

Con Emacs 29 o posterior, copia `lisp/sudo-remoto.el` a una carpeta y añade a tu configuración:

```elisp
(add-to-list 'load-path "/ruta/a/la/carpeta")
(require 'sudo-remoto)
(sudo-remoto-mode 1)
```

Fuera de Windows se conecta con `ssh` en lugar de `plink`. Los atajos de estilo Windows (`Ctrl+S`, `Ctrl+F`, copiar y pegar) son de `lisp/site-start.el`, no de la extensión.

## Contenido

| Archivo | Qué es |
|---|---|
| `instalar.bat`, `instalar.ps1` | Instalador portable |
| `desinstalar.bat` | Desinstalador |
| `lisp/sudo-remoto.el` | La extensión |
| `lisp/site-start.el` | Configuración del Emacs portable |
| `LEEME.txt` | Estas instrucciones en texto plano, para leerlas en Windows sin conexión |
