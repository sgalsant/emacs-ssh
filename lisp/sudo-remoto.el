;;; sudo-remoto.el --- Editar archivos remotos con sudo mediante un diálogo  -*- lexical-binding: t; coding: utf-8 -*-

;; Version: 1.2
;; Package-Requires: ((emacs "29.1"))
;; Keywords: tramp, sudo, ssh, plink, convenience

;;; Commentary:

;; Abre archivos de una máquina remota por SSH (plink en Windows, ssh en
;; Linux y macOS) y, si se quiere, como root mediante sudo.  No necesita
;; instalar nada en el servidor: se apoya en TRAMP, que viene con Emacs.
;;
;; Uso:
;;   (require 'sudo-remoto)
;;   (sudo-remoto-mode 1)
;;
;; Con el modo activo aparecen:
;;   - El menú «Sudo remoto» en la barra de menús.
;;   - C-c s   Abre el diálogo de conexión.
;;   - C-c S   Reabre como root el archivo actual.
;;
;; `sudo-remoto-inicio' muestra una pantalla con los favoritos y los
;; archivos recientes, que se abren con un clic.
;;
;; Las contraseñas se piden al conectar y no se guardan en disco.  Los
;; favoritos y los recientes se guardan en el perfil del usuario, en el
;; archivo «sudo-remoto.eld» dentro de `user-emacs-directory'.

;;; Code:

(require 'tramp)
(require 'tramp-sh)
(require 'auth-source)
(require 'widget)
(require 'wid-edit)
(require 'subr-x)
(require 'seq)
(require 'easymenu)

;;;; Opciones

(defgroup sudo-remoto nil
  "Editar archivos remotos con sudo mediante un diálogo."
  :group 'tramp
  :prefix "sudo-remoto-")

(defcustom sudo-remoto-metodo
  (if (eq system-type 'windows-nt) "plink" "ssh")
  "Método de TRAMP para conectar con el servidor.
En Windows se usa \"plink\" (PuTTY); en Linux y macOS, \"ssh\"."
  :type '(choice (const "plink") (const "ssh") (string :tag "Otro")))

(defcustom sudo-remoto-usuario-root "root"
  "Usuario al que se cambia con sudo en el servidor."
  :type 'string)

(defcustom sudo-remoto-archivo-inicial "/etc/"
  "Archivo o carpeta que propone el diálogo la primera vez."
  :type 'string)

(defcustom sudo-remoto-reutilizar-clave t
  "Si no es nil, la contraseña de SSH se prueba también para sudo.
Casi siempre es la misma, y así solo se escribe una vez.  Si sudo no
la acepta, se pide la suya."
  :type 'boolean)

(defcustom sudo-remoto-minutos-sesion 60
  "Minutos sin actividad tras los que se cierra una conexión con sudo.
Después hay que volver a escribir la contraseña."
  :type 'natnum)

(defcustom sudo-remoto-max-recientes 8
  "Número de archivos recientes que se recuerdan."
  :type 'natnum)

(defcustom sudo-remoto-sin-rastro t
  "Si no es nil, no se dejan copias (archivo~) ni bloqueos (.#archivo)
junto a los archivos que se editan con sudo."
  :type 'boolean)

(defcustom sudo-remoto-fichero-datos nil
  "Archivo donde se guardan los favoritos y los archivos recientes.
Si es nil se usa «sudo-remoto.eld» dentro de `user-emacs-directory',
es decir, en el perfil de cada usuario."
  :type '(choice (const :tag "En el perfil del usuario" nil) file))

(defvar sudo-remoto-consejos
  "Conectar: C-c s        Reabrir como root: C-c S        Guardar: C-x C-s\n"
  "Texto de ayuda que aparece al pie de la pantalla de inicio.")

;;;; Conexiones
;; Una conexión es un plist con :servidor :usuario :puerto :archivo :sudo.
;; Nunca contiene contraseñas.

(defun sudo-remoto--texto (conexion clave)
  "Valor de CLAVE en CONEXION como texto sin espacios alrededor."
  (string-trim (or (plist-get conexion clave) "")))

(defun sudo-remoto--equipo (conexion)
  "Servidor de CONEXION con su puerto, si no es el 22: \"web01#2222\"."
  (let ((puerto (sudo-remoto--texto conexion :puerto)))
    (concat (sudo-remoto--texto conexion :servidor)
            (if (member puerto '("" "22")) "" (concat "#" puerto)))))

(defun sudo-remoto--donde (conexion)
  "Descripción de la máquina de CONEXION: \"ana@web01, puerto 2222\"."
  (let ((puerto (sudo-remoto--texto conexion :puerto)))
    (concat (sudo-remoto--texto conexion :usuario) "@"
            (sudo-remoto--texto conexion :servidor)
            (if (member puerto '("" "22")) "" (concat ", puerto " puerto)))))

(defun sudo-remoto--etiqueta (conexion)
  "Nombre de CONEXION para los favoritos y los recientes."
  (format "%s  (%s%s)" (sudo-remoto--texto conexion :archivo)
          (sudo-remoto--donde conexion)
          (if (plist-get conexion :sudo) "" ", sin sudo")))

(defun sudo-remoto--interpretar (conexion)
  "Completa CONEXION si en el servidor se ha escrito o pegado algo más.
Entiende \"ana@web01\", \"web01:2222\", \"ana@web01:/etc/hosts\" y
órdenes como \"ssh -p 2222 ana@web01\"."
  (let ((texto (sudo-remoto--texto conexion :servidor))
        (nueva (copy-sequence conexion)))
    (setq texto (replace-regexp-in-string "\\`ssh\\(?:://\\|[ \t]+\\)" "" texto))
    (when (string-match "\\(?:\\`\\|[ \t]\\)-p[ \t]*\\([0-9]+\\)\\(?:[ \t]+\\|\\'\\)" texto)
      (setq nueva (plist-put nueva :puerto (match-string 1 texto))
            texto (string-trim (replace-match " " t t texto))))
    (when (string-match "\\`\\(?:\\([^@ \t]+\\)@\\)?\\([^@: \t]+\\)\\(?::\\(.*\\)\\)?\\'" texto)
      (let ((usuario (match-string 1 texto))
            (servidor (match-string 2 texto))
            (resto (match-string 3 texto)))
        (setq nueva (plist-put nueva :servidor (string-remove-suffix "/" servidor)))
        (when usuario (setq nueva (plist-put nueva :usuario usuario)))
        (cond ((null resto))
              ((string-match "\\`\\([0-9]+\\)/?\\'" resto)
               (setq nueva (plist-put nueva :puerto (match-string 1 resto))))
              ((string-prefix-p "/" resto)
               (setq nueva (plist-put nueva :archivo resto))))))
    nueva))

(defun sudo-remoto-validar (conexion)
  "Comprueba CONEXION.  Devuelve nil si es válida o (CAMPO . MENSAJE) si no."
  (let ((servidor (sudo-remoto--texto conexion :servidor))
        (usuario (sudo-remoto--texto conexion :usuario))
        (puerto (sudo-remoto--texto conexion :puerto))
        (archivo (sudo-remoto--texto conexion :archivo)))
    (cond
     ((string-empty-p servidor) '(:servidor . "Indica el servidor."))
     ((string-match-p "[][ \t@:|/\\\\#]" servidor)
      '(:servidor . "Ese nombre de servidor no es válido."))
     ((string-empty-p usuario) '(:usuario . "Indica el usuario."))
     ((string-match-p "[ \t@:|/\\\\#%]" usuario)
      '(:usuario . "Ese nombre de usuario no es válido."))
     ((not (or (string-empty-p puerto)
               (and (string-match-p "\\`[0-9]+\\'" puerto)
                    (<= 1 (string-to-number puerto) 65535))))
      '(:puerto . "El puerto debe ser un número entre 1 y 65535."))
     ((string-empty-p archivo) '(:archivo . "Indica el archivo o la carpeta."))
     ((not (string-match-p "\\`[/~]" archivo))
      '(:archivo . "Escribe la ruta completa, empezando por / (por ejemplo, /etc/hosts).")))))

(defun sudo-remoto-ruta (conexion)
  "Construye la ruta TRAMP para CONEXION.
Con :sudo, por ejemplo: /plink:ana@web01#2222|sudo:root@web01#2222:/etc/hosts"
  (let* ((archivo (sudo-remoto--texto conexion :archivo))
         (equipo (sudo-remoto--equipo conexion))
         (destino (concat (sudo-remoto--texto conexion :usuario) "@" equipo)))
    ;; El puerto va también en el salto de sudo.  Sin él, TRAMP confunde
    ;; dos máquinas con igual nombre y distinto puerto (por ejemplo,
    ;; máquinas virtuales con puertos redirigidos) y abre el archivo de otra.
    (if (plist-get conexion :sudo)
        (format "/%s:%s|sudo:%s@%s:%s" sudo-remoto-metodo destino
                sudo-remoto-usuario-root equipo archivo)
      (format "/%s:%s:%s" sudo-remoto-metodo destino archivo))))

(defun sudo-remoto--ruta-sudo-p (nombre)
  "No nil si NOMBRE es una ruta TRAMP que usa sudo."
  (and nombre (string-match-p "\\(?:\\`/\\||\\)sudo\\(?:edit\\)?:" nombre)))

(defun sudo-remoto--como-root-p (nombre)
  "No nil si la ruta TRAMP NOMBRE se abre con permisos de root."
  (or (sudo-remoto--ruta-sudo-p nombre)
      (equal (file-remote-p nombre 'user) sudo-remoto-usuario-root)))

(defvar sudo-remoto--usuarios nil
  "Alist (EQUIPO . USUARIO) con el usuario de SSH de cada conexión.
TRAMP muestra las rutas con sudo sin él: /sudo:root@web01:/etc/hosts")

(defun sudo-remoto--anotar-usuario (equipo usuario)
  "Recuerda que en EQUIPO se entró como USUARIO."
  (setf (alist-get equipo sudo-remoto--usuarios nil nil #'equal) usuario))

(defun sudo-remoto--conexion-de (nombre)
  "Conexión que corresponde a la ruta TRAMP NOMBRE, o nil si no se conoce."
  (when (and nombre (file-remote-p nombre))
    (let* ((equipo (file-remote-p nombre 'host))
           (partes (split-string equipo "#"))
           (sudo (and (sudo-remoto--ruta-sudo-p nombre) t))
           (usuario (if sudo
                        (alist-get equipo sudo-remoto--usuarios nil nil #'equal)
                      (file-remote-p nombre 'user))))
      (when usuario
        (list :servidor (car partes) :usuario usuario :puerto (or (cadr partes) "22")
              :archivo (file-remote-p nombre 'localname) :sudo sudo)))))

(defun sudo-remoto--nombre-actual ()
  "Archivo o carpeta del buffer actual, o nil."
  (or buffer-file-name
      (and (derived-mode-p 'dired-mode) (expand-file-name default-directory))))

;;;; Datos guardados: (:recientes (CONEXION ...) :favoritos ((NOMBRE . CONEXION) ...))

(defun sudo-remoto--fichero ()
  "Ruta del archivo de datos."
  (or sudo-remoto-fichero-datos
      (locate-user-emacs-file "sudo-remoto.eld")))

(defun sudo-remoto--cargar ()
  "Lee los datos guardados.  Devuelve nil si no hay o están dañados."
  (let ((fichero (sudo-remoto--fichero)))
    (when (file-readable-p fichero)
      (condition-case nil
          (with-temp-buffer
            (let ((coding-system-for-read 'utf-8))
              (insert-file-contents fichero))
            (let ((datos (read (current-buffer))))
              (unless (and (listp datos) (plistp datos)) (error "Formato desconocido"))
              ;; Hasta la versión 1.1 solo se guardaba la última conexión.
              (when (and (plist-get datos :ultima) (not (plist-get datos :recientes)))
                (setq datos (list :recientes (list (plist-get datos :ultima))
                                  :favoritos (plist-get datos :favoritos))))
              datos))
        ;; Se aparta el archivo dañado: si no, el próximo guardado
        ;; machacaría los favoritos sin posibilidad de recuperarlos.
        (error
         (let ((copia (concat fichero ".dañado")))
           (ignore-errors (rename-file fichero copia t))
           (display-warning 'sudo-remoto
                            (format "No se pudieron leer los favoritos. El archivo se conserva en %s"
                                    copia)))
         nil)))))

(defun sudo-remoto--guardar (recientes favoritos)
  "Guarda las listas RECIENTES y FAVORITOS y actualiza la pantalla de inicio."
  (let ((fichero (sudo-remoto--fichero))
        (coding-system-for-write 'utf-8-unix)
        (print-length nil)
        (print-level nil))
    (make-directory (file-name-directory fichero) t)
    (with-temp-file fichero
      (insert ";; -*- mode: lisp-data; coding: utf-8 -*-\n"
              ";; Favoritos y archivos recientes de sudo-remoto.\n"
              ";; No contiene contraseñas.\n")
      (prin1 (list :recientes recientes :favoritos favoritos) (current-buffer))
      (insert "\n")))
  (sudo-remoto--redibujar-inicio))

(defun sudo-remoto--favoritos ()
  "Favoritos guardados, como ((NOMBRE . CONEXION) ...)."
  (plist-get (sudo-remoto--cargar) :favoritos))

(defun sudo-remoto--recientes ()
  "Conexiones recientes, empezando por la última."
  (plist-get (sudo-remoto--cargar) :recientes))

(defun sudo-remoto--recordar (conexion)
  "Pone CONEXION la primera de los recientes."
  (let ((recientes (sudo-remoto--recientes)))
    (unless (equal conexion (car recientes))
      (sudo-remoto--guardar
       (seq-take (cons conexion (remove conexion recientes)) sudo-remoto-max-recientes)
       (sudo-remoto--favoritos)))))

(defun sudo-remoto--guardar-favorito (conexion)
  "Añade CONEXION a los favoritos, si no estaba."
  (let ((favoritos (sudo-remoto--favoritos)))
    (unless (rassoc conexion favoritos)
      (sudo-remoto--guardar
       (sudo-remoto--recientes)
       (append favoritos (list (cons (sudo-remoto--etiqueta conexion) conexion)))))))

(defun sudo-remoto-quitar-favorito (nombre)
  "Quita el favorito NOMBRE."
  (interactive
   (list (completing-read "Quitar el favorito: "
                          (or (sudo-remoto--favoritos) (user-error "No hay favoritos"))
                          nil t)))
  (sudo-remoto--guardar (sudo-remoto--recientes)
                        (seq-remove (lambda (f) (equal (car f) nombre))
                                    (sudo-remoto--favoritos))))

(defun sudo-remoto-anadir-favorito ()
  "Añade a los favoritos el archivo o la carpeta que se está viendo."
  (interactive)
  (let ((conexion (sudo-remoto--conexion-de (sudo-remoto--nombre-actual))))
    (unless conexion (user-error "Esto no es un archivo remoto"))
    (sudo-remoto--guardar-favorito conexion)
    (message "Añadido a favoritos: %s" (sudo-remoto--etiqueta conexion))))

(defun sudo-remoto-abrir-favorito (nombre)
  "Abre el favorito NOMBRE."
  (interactive
   (list (completing-read "Favorito: "
                          (or (sudo-remoto--favoritos) (user-error "No hay favoritos"))
                          nil t)))
  (sudo-remoto-abrir (or (cdr (assoc nombre (sudo-remoto--favoritos)))
                         (user-error "No existe el favorito «%s»" nombre))))

;;;; Preguntas

(defvar sudo-remoto--salida nil
  "Lo que dijo el servidor o plink al fallar la última conexión.")
(defvar sudo-remoto--cancelado nil
  "No nil si el usuario rechazó la huella del servidor.")

(defun sudo-remoto-guardar-cambios-p (buffer)
  "Pregunta qué hacer con los cambios sin guardar de BUFFER.
Devuelve nil si se cancela.  Si no hay cambios, no pregunta."
  (or (not (and (buffer-local-value 'buffer-file-name buffer) (buffer-modified-p buffer)))
      (pcase (downcase
              (read-char-choice
               (format "¿Guardar los cambios de %s? (s: sí, n: no, c: cancelar) "
                       (file-name-nondirectory (buffer-local-value 'buffer-file-name buffer)))
               '(?s ?S ?n ?N ?c ?C ?\e)))
        (?s (with-current-buffer buffer (save-buffer)) (not (buffer-modified-p buffer)))
        (?n (with-current-buffer buffer (set-buffer-modified-p nil)) (message nil) t)
        (_ (message nil)))))

(defun sudo-remoto--si-p (pregunta)
  "Hace PREGUNTA y devuelve no nil si se responde que sí."
  (memq (read-char-choice (concat pregunta " (s/n) ") '(?s ?S ?y ?Y ?n ?N))
        '(?s ?S ?y ?Y)))

(defun sudo-remoto--si-con-texto-p (texto pregunta)
  "Muestra TEXTO en una ventana, hace PREGUNTA y devuelve si es que sí."
  (save-window-excursion
    (let ((buffer (get-buffer-create "*Aviso de conexión*")))
      (unwind-protect
          ;; Mientras se lee el aviso no corre el tiempo límite de TRAMP.
          (let ((relojes (with-timeout-suspend)))
            (with-current-buffer buffer
              (erase-buffer)
              (insert texto)
              (goto-char (point-min))
              (setq cursor-type nil))
            (pop-to-buffer buffer '((display-buffer-same-window)))
            (prog1 (sudo-remoto--si-p pregunta)
              (with-timeout-unsuspend relojes)))
        (kill-buffer buffer)))))

(defun sudo-remoto--confirmar-huella (original proc vec)
  "Pregunta en español si se confía en la huella que muestra plink.
Sustituye a ORIGINAL (`tramp-action-yn') con PROC y VEC."
  (let* ((texto (with-current-buffer (process-buffer proc)
                  (save-restriction (widen) (buffer-string))))
         (cambio (string-match-p "POTENTIAL SECURITY BREACH\\|Update cached key" texto))
         (nueva (string-match-p "host key is not cached" texto)))
    (if (not (or cambio nueva))
        (funcall original proc vec)
      (let ((huella (if (string-match "SHA256:[^ \r\n]+" texto) (match-string 0 texto) "desconocida"))
            (equipo (replace-regexp-in-string "#" ", puerto " (file-remote-p (tramp-make-tramp-file-name vec) 'host))))
        (if (if cambio
                (sudo-remoto--si-con-texto-p
                 (format "
  ATENCIÓN: LA HUELLA DE ESTE SERVIDOR HA CAMBIADO

  Servidor:      %s
  Huella nueva:  %s

  Es normal si se ha reinstalado el servidor o se ha vuelto a crear
  la máquina virtual.

  Si no es el caso, puede que otra máquina se esté haciendo pasar por
  él para obtener tu contraseña. Ante la duda, responde n.
" equipo huella)
                 "¿Aceptar la huella nueva y continuar?")
              (sudo-remoto--si-con-texto-p
               (format "
  Es la primera vez que te conectas a este servidor desde aquí.

  Servidor:  %s
  Huella:    %s

  La huella identifica al servidor. Si puedes, compruébala con quien
  lo administra. Solo se pregunta una vez.
" equipo huella)
               "¿Confiar en este servidor?"))
            (progn (tramp-send-string vec (concat "y" tramp-local-end-of-line)) t)
          (setq sudo-remoto--cancelado t)
          (kill-process proc)
          (throw 'tramp-action 'permission-denied))))))

(defun sudo-remoto--leer-clave (original proc &optional pregunta)
  "Pide la contraseña en español y prueba la de SSH también para sudo.
Envuelve a ORIGINAL (`tramp-read-passwd') con PROC y PREGUNTA."
  (let* (;; La propiedad se llama de otro modo desde Emacs 31.
         (vec (or (tramp-get-connection-property proc "pw-vector" nil)
                  (tramp-get-connection-property proc "password-vector" nil)
                  (process-get proc 'tramp-vector)))
         (sudo (equal (tramp-file-name-method vec) "sudo"))
         (quien (tramp-file-name-user vec))
         (guardada (process-get proc 'sudo-remoto-clave))
         (frase (and (not sudo)
                     (with-current-buffer (process-buffer proc)
                       (let ((case-fold-search t))
                         (string-match-p "passphrase" (buffer-string))))))
         (tipo (cond (frase 'frase) (sudo 'sudo) (t 'ssh)))
         (repetida (eq tipo (process-get proc 'sudo-remoto-pedida))))
    (process-put proc 'sudo-remoto-pedida tipo)
    (if (and sudo guardada (equal (car guardada) quien))
        ;; Primer intento de sudo: la misma contraseña que para SSH.
        (progn (process-put proc 'sudo-remoto-clave nil)
               (process-put proc 'sudo-remoto-pedida nil)
               (cdr guardada))
      (let ((clave (funcall original proc
                            (or pregunta
                                (format "%s%s de %s en %s: "
                                        (if repetida "No es correcta. " "")
                                        (pcase tipo
                                          ('frase "Frase de paso de la clave SSH")
                                          ('sudo "Contraseña de sudo")
                                          (_ "Contraseña"))
                                        quien
                                        (tramp-file-name-host vec))))))
        (when (and sudo-remoto-reutilizar-clave (eq tipo 'ssh) (stringp clave))
          (process-put proc 'sudo-remoto-clave (cons quien (copy-sequence clave)))
          ;; Si sudo no la llega a pedir, no se conserva.
          (run-at-time 60 nil (lambda () (process-put proc 'sudo-remoto-clave nil))))
        clave))))

;;;; Conectar

(defconst sudo-remoto--explicaciones
  '(("Host does not exist\\|Name or service not known\\|Could not resolve\\|No address associated"
     :servidor "No existe ningún servidor con ese nombre. Revisa cómo está escrito.")
    ("Connection refused"
     :puerto "El servidor rechaza la conexión en ese puerto. Revisa el puerto y que SSH esté en marcha.")
    ("not in the sudoers\\|no está en el .*sudoers\\|may not run sudo\\|not allowed to execute"
     :usuario "Ese usuario no puede usar sudo en el servidor. Prueba con otro o desmarca «Abrir como root».")
    ("incorrect password attempt\\|intentos? de contraseña incorrect"
     nil "La contraseña de sudo no es correcta.")
    ("sudo: .*not found\\|sudo: not found"
     nil "El servidor no tiene sudo. Desmarca «Abrir como root» o entra con el usuario root.")
    ("Access denied\\|Permission denied\\|Too many authentication failures\\|No supported authentication"
     :usuario "El servidor no acepta ese usuario o esa contraseña.")
    ("timed out\\|Timeout\\|unreachable\\|No route to host"
     :servidor "El servidor no responde. Comprueba que está encendido y que llegas a su red."))
  "Lista de (REGEXP CAMPO MENSAJE) para explicar los fallos de conexión.")

(defun sudo-remoto--explicar (salida)
  "Devuelve (CAMPO . MENSAJE) que explica en español el fallo SALIDA."
  (let* ((case-fold-search t)
         (caso (seq-find (lambda (e) (string-match-p (car e) salida))
                         sudo-remoto--explicaciones)))
    (if caso
        (cons (nth 1 caso) (nth 2 caso))
      (cons nil (concat "No se pudo conectar: "
                        (truncate-string-to-width
                         (string-trim (replace-regexp-in-string "[ \t\r\n]+" " " salida))
                         200 nil nil t))))))

(defun sudo-remoto--vigilar-conexion (original proc vec &rest args)
  "Llama a ORIGINAL (`tramp-process-actions') y explica en español sus fallos.
PROC, VEC y ARGS son sus argumentos."
  (condition-case err
      ;; Sin mensajes en inglés; además, si falla, TRAMP parte la ventana
      ;; para mostrar su registro y se detiene 30 segundos.
      (let ((tramp-verbose 0)) (apply original proc vec args))
    (error
     (setq sudo-remoto--salida
           (concat (and (buffer-live-p (process-buffer proc))
                        (with-current-buffer (process-buffer proc)
                          (save-restriction (widen) (buffer-string))))
                   "\n" (error-message-string err)))
     (signal (car err) (list (cdr (sudo-remoto--explicar sudo-remoto--salida)))))))

(defvar sudo-remoto--plink-preparado nil
  "No nil si ya se ha ajustado el método \"plink\" de TRAMP.")

(defun sudo-remoto--preparar-plink ()
  "Hace que plink pregunte a través de Emacs y no de su consola.
Desde PuTTY 0.82, plink pide la contraseña y la confirmación de la
huella en la consola, que en Emacs está oculta: la conexión se queda
colgada.  TRAMP añade la opción que lo evita, pero no cuando después
de plink hay un salto con sudo."
  (when (and (not sudo-remoto--plink-preparado) (executable-find "plink"))
    (let ((opcion "-legacy-stdio-prompts")
          (argumentos (assq 'tramp-login-args (cdr (assoc "plink" tramp-methods)))))
      (when (and argumentos
                 (not (string-match-p "unknown option\\|not available"
                                      (with-temp-buffer
                                        (let ((default-directory temporary-file-directory))
                                          (call-process "plink" nil t nil opcion))
                                        (buffer-string)))))
        (setcdr argumentos (list (cons (list opcion) (cadr argumentos))))))
    (setq sudo-remoto--plink-preparado t)))

(defun sudo-remoto--comprobar-programa ()
  "Prepara el programa de conexión, o avisa si no se encuentra."
  (sudo-remoto--preparar-plink)
  (when (and (member sudo-remoto-metodo '("plink" "ssh"))
             (not (executable-find sudo-remoto-metodo)))
    (user-error (if (equal sudo-remoto-metodo "plink")
                    "No encuentro plink.exe: vuelve a ejecutar instalar.bat o cópialo en la carpeta bin de Emacs"
                  "No encuentro el programa ssh: instala un cliente SSH"))))

(defun sudo-remoto--como-root (conexion)
  "Copia de CONEXION con sudo."
  (plist-put (copy-sequence conexion) :sudo t))

(defun sudo-remoto-abrir (conexion)
  "Abre el archivo o la carpeta de CONEXION.
Si no se puede conectar, muestra el diálogo con el motivo."
  (sudo-remoto--comprobar-programa)
  ;; Si ya se entra como root, sudo sobra (y puede no estar instalado).
  (when (equal (sudo-remoto--texto conexion :usuario) sudo-remoto-usuario-root)
    (setq conexion (plist-put (copy-sequence conexion) :sudo nil)))
  (sudo-remoto--anotar-usuario (sudo-remoto--equipo conexion)
                               (sudo-remoto--texto conexion :usuario))
  (setq sudo-remoto--salida nil sudo-remoto--cancelado nil)
  (message "Conectando con %s..." (sudo-remoto--texto conexion :servidor))
  (redisplay)
  (let ((ruta (sudo-remoto-ruta conexion)))
    (condition-case err
        (progn
          ;; Sin los mensajes de progreso de TRAMP, en inglés.
          (let ((tramp-verbose 0)) (find-file ruta))
          ;; Los archivos se anotan solos, en `sudo-remoto--al-abrir'.
          (unless buffer-file-name (sudo-remoto--recordar conexion))
          (sudo-remoto--al-terminar conexion))
      (quit
       (sudo-remoto--olvidar-conexion ruta)
       (message "Conexión cancelada"))
      (error
       (cond
        (sudo-remoto--cancelado
         (sudo-remoto--olvidar-conexion ruta)
         (message "Conexión cancelada"))
        (sudo-remoto--salida
         (sudo-remoto--olvidar-conexion ruta)
         (sudo-remoto-conectar conexion (sudo-remoto--explicar sudo-remoto--salida)))
        ((and (not (plist-get conexion :sudo))
              (string-match-p "not readable\\|cannot be read\\|Permission denied"
                              (error-message-string err)))
         (if (sudo-remoto--si-p "Tu usuario no puede leer ese archivo. ¿Abrirlo como root?")
             (sudo-remoto-abrir (sudo-remoto--como-root conexion))
           (message "No se ha abierto el archivo")))
        (t
         (sudo-remoto-conectar
          conexion (cons :archivo (concat "No se pudo abrir: " (error-message-string err))))))))))

(defun sudo-remoto--al-terminar (conexion)
  "Tras abrir CONEXION, avisa de lo que convenga."
  (let ((archivo (sudo-remoto--texto conexion :archivo))
        (sudo (plist-get conexion :sudo)))
    (cond
     ((not buffer-file-name)
      (message "Elige un archivo con un clic, o con las flechas y Enter"))
     ((not (or sudo (file-writable-p buffer-file-name)))
      (if (sudo-remoto--si-p "Tu usuario no puede modificar este archivo. ¿Abrirlo como root?")
          (sudo-remoto-reabrir-como-root)
        (message "Abierto solo para lectura")))
     ((not (file-exists-p buffer-file-name))
      (message "ATENCIÓN: %s no existe en el servidor; se creará al guardar" archivo))
     (t (message "%s abierto%s" archivo (if sudo " como root" ""))))))

(defun sudo-remoto--olvidar-conexion (ruta)
  "Cierra la conexión de RUTA y olvida su contraseña."
  (ignore-errors
    (tramp-cleanup-connection (tramp-dissect-file-name ruta))))

(defun sudo-remoto-ruta-como-root (nombre)
  "Ruta TRAMP para abrir NOMBRE (remoto o local) como root mediante sudo."
  (if (file-remote-p nombre)
      (format "%s|sudo:%s@%s:%s"
              (string-remove-suffix ":" (file-remote-p nombre))
              sudo-remoto-usuario-root
              (file-remote-p nombre 'host) ; incluye el puerto, si lo hay
              (file-remote-p nombre 'localname))
    (format "/sudo:%s@localhost:%s" sudo-remoto-usuario-root nombre)))

;;;###autoload
(defun sudo-remoto-reabrir-como-root ()
  "Vuelve a abrir el archivo o la carpeta actual con permisos de root."
  (interactive)
  (let* ((nombre (or (sudo-remoto--nombre-actual)
                     (user-error "Este buffer no corresponde a ningún archivo")))
         (viejo (current-buffer))
         (posicion (point))
         ;; Si había cambios sin guardar (por ejemplo, porque no dejaba
         ;; guardar por falta de permisos), se conservan.
         (texto (and buffer-file-name (buffer-modified-p)
                     (buffer-substring-no-properties (point-min) (point-max))))
         buffer)
    (cond ((sudo-remoto--como-root-p nombre)
           (user-error "Ya está abierto como root"))
          ((and (eq system-type 'windows-nt) (not (file-remote-p nombre)))
           (user-error "Solo se pueden abrir como root los archivos remotos")))
    (sudo-remoto--preparar-plink)
    (when (file-remote-p nombre)
      (sudo-remoto--anotar-usuario (file-remote-p nombre 'host)
                                   (file-remote-p nombre 'user)))
    (setq sudo-remoto--salida nil)
    (condition-case err
        (let ((tramp-verbose 0))
          (setq buffer (find-file-noselect (sudo-remoto-ruta-como-root nombre))))
      (error
       (when sudo-remoto--salida
         (sudo-remoto--olvidar-conexion (sudo-remoto-ruta-como-root nombre)))
       (user-error "%s" (if sudo-remoto--salida
                            (cdr (sudo-remoto--explicar sudo-remoto--salida))
                          (error-message-string err)))))
    (when texto
      (with-current-buffer buffer
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert texto))))
    (switch-to-buffer buffer)
    (goto-char (min posicion (point-max)))
    (unless (eq viejo buffer)
      (with-current-buffer viejo (set-buffer-modified-p nil))
      (kill-buffer viejo))
    (message "Reabierto como root%s" (if texto " (con tus cambios sin guardar)" ""))))

(defun sudo-remoto-abrir-carpeta ()
  "Muestra la carpeta del archivo actual, para abrir otro del mismo servidor."
  (interactive)
  (unless (file-remote-p default-directory)
    (user-error "Esto no es un archivo remoto"))
  (find-file default-directory))

(defun sudo-remoto-desconectar ()
  "Cierra todas las conexiones remotas y olvida sus contraseñas."
  (interactive)
  (tramp-cleanup-all-connections)
  (message "Conexiones cerradas"))

;;;; Diálogo

(defvar-local sudo-remoto--campos nil
  "Alist (CLAVE . WIDGET) con los campos del diálogo.")
(defvar-local sudo-remoto--marco-dialogo nil
  "Marco (ventana de Windows) propio del diálogo, si se creó uno.")
(defvar-local sudo-remoto--marco-origen nil
  "Marco desde el que se abrió el diálogo.")

(defconst sudo-remoto--nombre-buffer "*Conexión remota*")

(defun sudo-remoto--teclas-dialogo (mapa)
  "Añade a MAPA las teclas comunes del diálogo."
  (define-key mapa (kbd "C-c C-c") #'sudo-remoto-dialogo-conectar)
  (define-key mapa (kbd "C-c C-k") #'sudo-remoto-dialogo-cancelar)
  (define-key mapa (kbd "<escape>") #'sudo-remoto-dialogo-cancelar)
  (define-key mapa (kbd "TAB") #'sudo-remoto-campo-siguiente)
  ;; Mayús+Tab llega con un nombre distinto según el sistema.
  (dolist (tecla '("<backtab>" "S-TAB" "S-<tab>" "S-<iso-lefttab>"))
    (define-key mapa (kbd tecla) #'sudo-remoto-campo-anterior))
  (define-key mapa (kbd "<down>") #'sudo-remoto-campo-siguiente)
  (define-key mapa (kbd "<up>") #'sudo-remoto-campo-anterior))

(defvar sudo-remoto-dialogo-map
  (let ((mapa (make-sparse-keymap)))
    (set-keymap-parent mapa widget-keymap)
    (sudo-remoto--teclas-dialogo mapa)
    (define-key mapa (kbd "SPC") #'widget-button-press)
    mapa)
  "Teclas del diálogo de conexión.")

(defvar sudo-remoto-campo-map
  (let ((mapa (make-sparse-keymap)))
    (set-keymap-parent mapa widget-field-keymap)
    (sudo-remoto--teclas-dialogo mapa)
    (define-key mapa (kbd "RET") #'sudo-remoto-dialogo-conectar)
    (define-key mapa (kbd "<end>") #'widget-end-of-line)
    mapa)
  "Teclas dentro de los campos de texto del diálogo.
Dentro de un campo, Emacs no consulta `sudo-remoto-dialogo-map'.")

(defun sudo-remoto--seleccionar-campo ()
  "Pone el cursor al final del campo actual y selecciona su contenido.
Así, como en cualquier diálogo, lo que se escribe sustituye a lo que había."
  (let ((campo (widget-field-find (point))))
    (when campo
      (goto-char (widget-field-text-end campo))
      (when (and (or (bound-and-true-p cua-mode) (bound-and-true-p delete-selection-mode))
                 (> (point) (widget-field-start campo)))
        (push-mark (widget-field-start campo) t t)
        (setq deactivate-mark nil)))))

(defun sudo-remoto--ir-a-campo (clave)
  "Lleva el cursor al campo CLAVE y lo selecciona."
  (deactivate-mark)
  (goto-char (widget-field-start (cdr (assq clave sudo-remoto--campos))))
  (sudo-remoto--seleccionar-campo))

(defun sudo-remoto-campo-siguiente ()
  "Pasa al campo o botón siguiente."
  (interactive)
  (deactivate-mark)
  (widget-forward 1)
  (sudo-remoto--seleccionar-campo))

(defun sudo-remoto-campo-anterior ()
  "Pasa al campo o botón anterior."
  (interactive)
  (deactivate-mark)
  (widget-backward 1)
  (sudo-remoto--seleccionar-campo))

(defun sudo-remoto--ajustar-cursor ()
  "Evita que el cursor quede en el relleno que hay tras el texto de un campo.
Lo escrito ahí quedaría separado por espacios (por ejemplo, tras un clic)."
  ;; Escribir o mover el cursor quita la selección hecha al entrar al campo.
  (when (and (region-active-p)
             (not this-command-keys-shift-translated)
             (memq this-command '(self-insert-command widget-end-of-line
                                  widget-beginning-of-line move-beginning-of-line
                                  left-char right-char)))
    (deactivate-mark))
  (unless (or (eq this-command 'self-insert-command) (region-active-p))
    (let* ((campo (widget-field-find (point)))
           (fin (and campo (widget-field-text-end campo))))
      (when (and fin (> (point) fin)) (goto-char fin)))))

(defun sudo-remoto--campo (clave etiqueta valor ancho)
  "Inserta un campo de texto CLAVE con ETIQUETA, VALOR inicial y ANCHO."
  (push (cons clave (widget-create 'editable-field
                                   :size ancho
                                   :format (concat "  " etiqueta "%v\n")
                                   :keymap sudo-remoto-campo-map
                                   (or valor "")))
        sudo-remoto--campos))

(defun sudo-remoto--casilla (clave etiqueta valor)
  "Inserta una casilla CLAVE con ETIQUETA y VALOR inicial."
  (widget-insert "  ")
  (push (cons clave (widget-create 'checkbox valor)) sudo-remoto--campos)
  (widget-insert " " etiqueta "\n"))

(defun sudo-remoto--valor (clave)
  "Valor actual del campo CLAVE del diálogo."
  (widget-value (cdr (assq clave sudo-remoto--campos))))

(defun sudo-remoto--marco-centrado (ancho alto)
  "Crea un marco de ANCHO por ALTO caracteres centrado sobre el actual."
  (let* ((pos (frame-position))
         (x (+ (car pos) (/ (- (frame-pixel-width) (* ancho (frame-char-width))) 2)))
         (y (+ (cdr pos) (/ (- (frame-pixel-height) (* alto (frame-char-height))) 3))))
    (make-frame `((name . "Conexión remota")
                  (width . ,ancho) (height . ,alto)
                  (left . ,(max 0 x)) (top . ,(max 0 y))
                  (menu-bar-lines . 0) (tool-bar-lines . 0) (tab-bar-lines . 0)
                  (vertical-scroll-bars . nil)
                  (unsplittable . t)))))

;;;###autoload
(defun sudo-remoto-conectar (&optional conexion problema)
  "Abre el diálogo de conexión, rellenado con CONEXION o con la última usada.
PROBLEMA, si no es nil, es (CAMPO . MENSAJE) con el motivo por el que
falló el intento anterior."
  (interactive)
  ;; Si ya había un diálogo abierto, se cierra para no dejar ventanas huérfanas.
  (when (get-buffer sudo-remoto--nombre-buffer)
    (sudo-remoto--cerrar-dialogo))
  (let* ((inicial (or conexion
                      (car (sudo-remoto--recientes))
                      (list :puerto "22" :archivo sudo-remoto-archivo-inicial
                            :sudo t)))
         (origen (selected-frame))
         (buffer (get-buffer-create sudo-remoto--nombre-buffer))
         marco)
    (with-current-buffer buffer
      (kill-all-local-variables)
      (let ((inhibit-read-only t)) (erase-buffer))
      (remove-overlays)
      (setq sudo-remoto--marco-origen origen
            cursor-type 'bar)
      (add-hook 'post-command-hook #'sudo-remoto--ajustar-cursor nil t)
      (widget-insert "\n")
      (when problema
        (widget-insert (propertize
                        (with-temp-buffer
                          (insert (cdr problema))
                          (let ((fill-column 56) (left-margin 2)) (fill-region 1 (point-max)))
                          (concat (string-trim-right (buffer-string)) "\n\n"))
                        'face 'error)))
      (sudo-remoto--campo :servidor "Servidor:  " (plist-get inicial :servidor) 42)
      (sudo-remoto--campo :usuario  "Usuario:   " (plist-get inicial :usuario) 42)
      (sudo-remoto--campo :puerto   "Puerto:    " (or (plist-get inicial :puerto) "22") 6)
      (sudo-remoto--campo :archivo  "Archivo:   " (or (plist-get inicial :archivo)
                                                      sudo-remoto-archivo-inicial)
                          42)
      (widget-insert "             (o una carpeta, para elegirlo después)\n\n")
      (sudo-remoto--casilla :sudo "Abrir como root (sudo)"
                            (if (plist-member inicial :sudo) (plist-get inicial :sudo) t))
      (sudo-remoto--casilla :favorito "Guardar en favoritos" nil)
      (widget-insert "\n             ")
      (setq-local widget-push-button-prefix "" widget-push-button-suffix ""
                  widget-button-face 'sudo-remoto-boton)
      (widget-create 'push-button
                     :notify (lambda (&rest _) (sudo-remoto-dialogo-conectar))
                     " Conectar ")
      (widget-insert "    ")
      (widget-create 'push-button
                     :notify (lambda (&rest _) (sudo-remoto-dialogo-cancelar))
                     " Cancelar ")
      (widget-insert "\n")
      (use-local-map sudo-remoto-dialogo-map)
      (widget-setup))
    (if (display-graphic-p)
        (progn
          (setq marco (sudo-remoto--marco-centrado 60 (if problema 19 16)))
          (with-current-buffer buffer
            (setq sudo-remoto--marco-dialogo marco
                  mode-line-format nil))
          (select-frame-set-input-focus marco)
          (switch-to-buffer buffer)
          (delete-other-windows))
      (pop-to-buffer buffer))
    ;; Se empieza por lo que falla o falta; si no, por el archivo, que es
    ;; lo que más suele cambiar de una vez a otra.
    (sudo-remoto--ir-a-campo (or (car problema)
                                 (car (sudo-remoto-validar inicial))
                                 :archivo))
    (message nil)))

(defun sudo-remoto--cerrar-dialogo ()
  "Cierra el diálogo y vuelve al marco desde el que se abrió."
  (let* ((buffer (or (get-buffer sudo-remoto--nombre-buffer)
                     (user-error "El diálogo de conexión no está abierto")))
         (marco (buffer-local-value 'sudo-remoto--marco-dialogo buffer))
         (origen (buffer-local-value 'sudo-remoto--marco-origen buffer)))
    (if (frame-live-p marco)
        (progn
          (when (frame-live-p origen) (select-frame-set-input-focus origen))
          (delete-frame marco))
      (dolist (ventana (get-buffer-window-list buffer nil t))
        (quit-window nil ventana)))
    (kill-buffer buffer)
    (when (frame-live-p origen) (select-frame origen))))

(defun sudo-remoto-dialogo-cancelar ()
  "Cierra el diálogo sin conectar."
  (interactive)
  (sudo-remoto--cerrar-dialogo))

(defun sudo-remoto-dialogo-conectar ()
  "Recoge los datos del diálogo, lo cierra y abre el archivo."
  (interactive)
  (let (conexion favorito)
    (with-current-buffer (or (get-buffer sudo-remoto--nombre-buffer)
                             (user-error "El diálogo de conexión no está abierto"))
      (setq conexion
            (sudo-remoto--interpretar
             (list :servidor (string-trim (sudo-remoto--valor :servidor))
                   :usuario  (string-trim (sudo-remoto--valor :usuario))
                   :puerto   (string-trim (sudo-remoto--valor :puerto))
                   :archivo  (string-trim (sudo-remoto--valor :archivo))
                   :sudo     (and (sudo-remoto--valor :sudo) t)))
            favorito (sudo-remoto--valor :favorito))
      (when (string-empty-p (plist-get conexion :puerto))
        (setq conexion (plist-put conexion :puerto "22")))
      (let ((problema (sudo-remoto-validar conexion)))
        (when problema
          (sudo-remoto--ir-a-campo (car problema))
          (user-error "%s" (cdr problema)))))
    (when favorito (sudo-remoto--guardar-favorito conexion))
    (sudo-remoto--cerrar-dialogo)
    (sudo-remoto-abrir conexion)))

;;;; Pantalla de inicio

(defconst sudo-remoto--nombre-inicio "*Inicio*")

(defface sudo-remoto-boton
  '((((type x w32 ns pgtk haiku) (class color))
     :box (:line-width 2 :style released-button)
     :background "lightgrey" :foreground "black")
    (t :inverse-video t))
  "Aspecto de los botones de la pantalla de inicio.")

(define-derived-mode sudo-remoto-inicio-mode special-mode "Inicio"
  "Pantalla de inicio de Sudo remoto."
  (setq cursor-type nil)
  (setq-local revert-buffer-function (lambda (&rest _) (sudo-remoto--redibujar-inicio)))
  (setq-local truncate-lines t))

(let ((mapa sudo-remoto-inicio-mode-map))
  (define-key mapa (kbd "TAB") #'forward-button)
  (define-key mapa (kbd "<backtab>") #'backward-button)
  (define-key mapa (kbd "<down>") #'forward-button)
  (define-key mapa (kbd "<up>") #'backward-button))

(defvar sudo-remoto-boton-map
  (let ((mapa (make-sparse-keymap)))
    (set-keymap-parent mapa button-map)
    (define-key mapa [down-mouse-1] #'ignore)
    (define-key mapa [mouse-1] #'push-button)
    (define-key mapa [double-mouse-1] #'ignore)
    mapa)
  "Teclas de los botones de inicio: un clic izquierdo los pulsa siempre.")

(defun sudo-remoto--boton (texto accion &optional aspecto)
  "Inserta un botón TEXTO que ejecuta ACCION, una función sin argumentos.
ASPECTO es su cara; por defecto, la de un enlace."
  (insert-text-button texto 'action (lambda (_) (funcall accion))
                      'keymap sudo-remoto-boton-map
                      'help-echo "Clic o Enter"
                      'face (or aspecto 'button)))

(defun sudo-remoto--redibujar-inicio ()
  "Vuelve a escribir la pantalla de inicio, si existe."
  (let ((buffer (get-buffer sudo-remoto--nombre-inicio)))
    (when buffer
      (with-current-buffer buffer
        (let* ((inhibit-read-only t)
               (favoritos (sudo-remoto--favoritos))
               (conexiones (mapcar #'cdr favoritos))
               (recientes (seq-remove (lambda (c) (member c conexiones))
                                      (sudo-remoto--recientes))))
          (erase-buffer)
          (insert "\n  " (propertize "Editar archivos de un servidor" 'face '(:height 1.4 :weight bold))
                  "\n\n  ")
          (sudo-remoto--boton "  Conectar...  " #'sudo-remoto-conectar 'sudo-remoto-boton)
          (insert "\n")
          (when favoritos
            (insert "\n  " (propertize "Favoritos" 'face 'bold) "\n")
            (dolist (f favoritos)
              (insert "    ")
              (sudo-remoto--boton (car f) (lambda () (sudo-remoto-abrir (cdr f))))
              (insert "   ")
              (sudo-remoto--boton "[quitar]" (lambda () (sudo-remoto-quitar-favorito (car f))))
              (insert "\n")))
          (when recientes
            (insert "\n  " (propertize "Recientes" 'face 'bold) "\n")
            (dolist (c recientes)
              (insert "    ")
              (sudo-remoto--boton (sudo-remoto--etiqueta c) (lambda () (sudo-remoto-abrir c)))
              (insert "   ")
              (sudo-remoto--boton "[a favoritos]" (lambda () (sudo-remoto--guardar-favorito c)))
              (insert "\n")))
          (insert "\n" (propertize (replace-regexp-in-string "^" "  " (string-trim-right sudo-remoto-consejos))
                                   'face 'shadow)
                  "\n")
          (goto-char (point-min))
          (forward-button 1))))))

;;;###autoload
(defun sudo-remoto-inicio ()
  "Muestra la pantalla de inicio, con los favoritos y los recientes."
  (interactive)
  (let ((buffer (get-buffer-create sudo-remoto--nombre-inicio)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'sudo-remoto-inicio-mode) (sudo-remoto-inicio-mode)))
    (sudo-remoto--redibujar-inicio)
    (switch-to-buffer buffer)
    buffer))

;;;; Al abrir y al guardar

(defun sudo-remoto--al-abrir ()
  "Prepara un archivo remoto recién abierto y lo anota en los recientes."
  (when (and buffer-file-name (file-remote-p buffer-file-name))
    ;; Sin copias ni bloqueos junto a los archivos editados con sudo.
    (when (and sudo-remoto-sin-rastro (sudo-remoto--como-root-p buffer-file-name))
      (setq-local backup-inhibited t)
      (setq-local create-lockfiles nil))
    (with-demoted-errors "sudo-remoto: %S"
      (let ((conexion (sudo-remoto--conexion-de buffer-file-name)))
        (when (and conexion (file-exists-p buffer-file-name))
          (sudo-remoto--recordar conexion))))))

(defun sudo-remoto--al-guardar ()
  "Confirma en español que un archivo remoto se ha guardado."
  (let ((conexion (sudo-remoto--conexion-de buffer-file-name)))
    (when conexion
      (with-demoted-errors "sudo-remoto: %S" (sudo-remoto--recordar conexion))
      (message "Guardado en %s: %s" (plist-get conexion :servidor)
               (plist-get conexion :archivo)))))

;;;; Modo, teclas y menú

(defun sudo-remoto--menu-favoritos (_elementos)
  "Genera el submenú de favoritos."
  (append
   (or (mapcar (lambda (f)
                 (vector (car f) (lambda () (interactive) (sudo-remoto-abrir (cdr f))) t))
               (sudo-remoto--favoritos))
       (list ["(ninguno)" ignore :active nil]))
   (list "---"
         ["Añadir este archivo" sudo-remoto-anadir-favorito
          :active (file-remote-p default-directory)]
         ["Quitar uno..." sudo-remoto-quitar-favorito])))

(defvar sudo-remoto-mode-map
  (let ((mapa (make-sparse-keymap)))
    (define-key mapa (kbd "C-c s") #'sudo-remoto-conectar)
    (define-key mapa (kbd "C-c S") #'sudo-remoto-reabrir-como-root)
    mapa)
  "Teclas de `sudo-remoto-mode'.")

(easy-menu-define sudo-remoto-menu sudo-remoto-mode-map
  "Menú de Sudo remoto."
  '("Sudo remoto"
    ["Conectar..." sudo-remoto-conectar]
    ["Inicio (favoritos y recientes)" sudo-remoto-inicio]
    ("Favoritos" :filter sudo-remoto--menu-favoritos)
    "---"
    ["Reabrir este archivo como root" sudo-remoto-reabrir-como-root
     :active (let ((n (sudo-remoto--nombre-actual)))
               (and n (file-remote-p n) (not (sudo-remoto--como-root-p n))))]
    ["Ver la carpeta de este archivo" sudo-remoto-abrir-carpeta
     :active (file-remote-p default-directory)]
    "---"
    ["Desconectar" sudo-remoto-desconectar]))

(defvar sudo-remoto--yn-original nil
  "Valor de `tramp-yn-prompt-regexp' antes de activar el modo.")

;;;###autoload
(define-minor-mode sudo-remoto-mode
  "Menú «Sudo remoto» y atajos para editar archivos remotos con sudo.
\\{sudo-remoto-mode-map}"
  :global t
  :keymap sudo-remoto-mode-map
  (if (not sudo-remoto-mode)
      (progn
        (remove-hook 'find-file-hook #'sudo-remoto--al-abrir)
        (remove-hook 'after-save-hook #'sudo-remoto--al-guardar)
        (advice-remove 'tramp-read-passwd #'sudo-remoto--leer-clave)
        (advice-remove 'tramp-action-yn #'sudo-remoto--confirmar-huella)
        (advice-remove 'tramp-process-actions #'sudo-remoto--vigilar-conexion)
        (when sudo-remoto--yn-original
          (setq tramp-yn-prompt-regexp sudo-remoto--yn-original
                sudo-remoto--yn-original nil)))
    ;; Que Emacs no ofrezca guardar las contraseñas en ~/.authinfo,
    ;; un archivo de texto sin cifrar.
    (setq auth-source-save-behavior nil)
    ;; Los autoguardados de archivos de root van a la carpeta temporal
    ;; local.  TRAMP pregunta si es aceptable, porque en Unix esa
    ;; carpeta es común; en Windows es privada de cada usuario.
    (when (eq system-type 'windows-nt)
      (setq tramp-allow-unsafe-temporary-files t))
    ;; TRAMP cierra las conexiones con sudo a los 5 minutos.
    (setf (alist-get 'tramp-session-timeout (cdr (assoc "sudo" tramp-methods)))
          (list (* 60 sudo-remoto-minutos-sesion)))
    ;; TRAMP no reconoce la pregunta de plink cuando cambia la huella de
    ;; un servidor, y se queda esperando.
    (unless sudo-remoto--yn-original
      (setq sudo-remoto--yn-original tramp-yn-prompt-regexp
            tramp-yn-prompt-regexp
            (concat "\\(?:" tramp-yn-prompt-regexp "\\|"
                    (rx "Update cached key? (y/n" (* nonl) ")" (* blank)) "\\)")))
    (sudo-remoto--preparar-plink)
    (advice-add 'tramp-read-passwd :around #'sudo-remoto--leer-clave)
    (advice-add 'tramp-action-yn :around #'sudo-remoto--confirmar-huella)
    (advice-add 'tramp-process-actions :around #'sudo-remoto--vigilar-conexion)
    (add-hook 'find-file-hook #'sudo-remoto--al-abrir)
    (add-hook 'after-save-hook #'sudo-remoto--al-guardar)))

(provide 'sudo-remoto)
;;; sudo-remoto.el ends here
