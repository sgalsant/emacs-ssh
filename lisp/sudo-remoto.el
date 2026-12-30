;;; sudo-remoto.el --- Editar archivos remotos con sudo mediante un diálogo  -*- lexical-binding: t; coding: utf-8 -*-

;; Version: 1.1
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
;; En el diálogo se indican servidor, usuario, puerto y archivo.  Las
;; contraseñas NO se piden en el diálogo ni se guardan nunca: las piden
;; plink/ssh y sudo en el momento de conectar.
;;
;; La última conexión y los favoritos se guardan en el perfil del usuario,
;; en el archivo «sudo-remoto.eld» dentro de `user-emacs-directory'.

;;; Code:

(require 'tramp)
(require 'tramp-sh)
(require 'auth-source)
(require 'widget)
(require 'wid-edit)
(require 'subr-x)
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

(defcustom sudo-remoto-sin-rastro t
  "Si no es nil, no se dejan copias (archivo~) ni bloqueos (.#archivo)
junto a los archivos que se editan con sudo."
  :type 'boolean)

(defcustom sudo-remoto-fichero-datos nil
  "Archivo donde se guardan la última conexión y los favoritos.
Si es nil se usa «sudo-remoto.eld» dentro de `user-emacs-directory',
es decir, en el perfil de cada usuario."
  :type '(choice (const :tag "En el perfil del usuario" nil) file))

;;;; Datos guardados: (:ultima CONEXION :favoritos ((NOMBRE . CONEXION) ...))
;; Una CONEXION es un plist con :servidor :usuario :puerto :archivo :sudo.
;; Nunca contiene contraseñas.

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
              (unless (listp datos) (error "Formato desconocido"))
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

(defun sudo-remoto--guardar (datos)
  "Escribe DATOS en el archivo de datos."
  (let ((fichero (sudo-remoto--fichero))
        (coding-system-for-write 'utf-8-unix)
        (print-length nil)
        (print-level nil))
    (make-directory (file-name-directory fichero) t)
    (with-temp-file fichero
      (insert ";; -*- mode: lisp-data; coding: utf-8 -*-\n"
              ";; Datos de sudo-remoto: última conexión y favoritos.\n"
              ";; No contiene contraseñas.\n")
      (prin1 datos (current-buffer))
      (insert "\n"))))

(defun sudo-remoto--favoritos ()
  "Lista de favoritos guardados, como ((NOMBRE . CONEXION) ...)."
  (plist-get (sudo-remoto--cargar) :favoritos))

(defun sudo-remoto--recordar (conexion &optional nombre-favorito sustituye-a)
  "Guarda CONEXION como la última usada.
Si NOMBRE-FAVORITO no es nil, la guarda también como favorito con ese
nombre, en lugar del favorito SUSTITUYE-A si se indica."
  (let* ((datos (sudo-remoto--cargar))
         (favoritos (plist-get datos :favoritos)))
    (when nombre-favorito
      (setq favoritos (cons (cons nombre-favorito conexion)
                            (seq-remove (lambda (f)
                                          (member (car f) (list nombre-favorito sustituye-a)))
                                        favoritos))))
    (sudo-remoto--guardar (list :ultima conexion :favoritos favoritos))))

;;;; Rutas TRAMP

(defun sudo-remoto--texto (conexion clave)
  "Valor de CLAVE en CONEXION como texto sin espacios alrededor."
  (string-trim (or (plist-get conexion clave) "")))

(defun sudo-remoto-validar (conexion)
  "Devuelve un mensaje de error si CONEXION no es válida, o nil si lo es."
  (let ((servidor (sudo-remoto--texto conexion :servidor))
        (usuario (sudo-remoto--texto conexion :usuario))
        (puerto (sudo-remoto--texto conexion :puerto))
        (archivo (sudo-remoto--texto conexion :archivo)))
    (cond
     ((string-empty-p servidor) "Indica el servidor")
     ((string-match-p "[][ \t@:|/\\\\#]" servidor)
      "El servidor no puede contener espacios ni los caracteres @ : | / \\ #")
     ((string-empty-p usuario) "Indica el usuario")
     ((string-match-p "[ \t@:|/\\\\#]" usuario)
      "El usuario no puede contener espacios ni los caracteres @ : | / \\ #")
     ((and (not (string-empty-p puerto))
           (not (and (string-match-p "\\`[0-9]+\\'" puerto)
                     (<= 1 (string-to-number puerto) 65535))))
      "El puerto debe ser un número entre 1 y 65535")
     ((string-empty-p archivo) "Indica el archivo o la carpeta")
     ((not (string-match-p "\\`[/~]" archivo))
      "El archivo debe ser una ruta absoluta (empezar por / o ~)"))))

(defun sudo-remoto-ruta (conexion)
  "Construye la ruta TRAMP para CONEXION.
Con :sudo, por ejemplo: /plink:ana@web01#2222|sudo:root@web01#2222:/etc/hosts"
  (let* ((servidor (sudo-remoto--texto conexion :servidor))
         (usuario (sudo-remoto--texto conexion :usuario))
         (puerto (sudo-remoto--texto conexion :puerto))
         (archivo (sudo-remoto--texto conexion :archivo))
         (equipo (concat servidor
                         (if (member puerto '("" "22")) "" (concat "#" puerto))))
         (destino (concat usuario "@" equipo)))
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

;;;; Abrir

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
  (let ((programa (cdr (assoc sudo-remoto-metodo
                              '(("plink" . "plink") ("ssh" . "ssh"))))))
    (when (and programa (not (executable-find programa)))
      (user-error
       (if (equal programa "plink")
           "No encuentro plink.exe: cópialo en la carpeta bin de Emacs o en el PATH"
         (format "No encuentro el programa «%s»: instala un cliente SSH" programa))))))

(defun sudo-remoto-abrir (conexion)
  "Abre el archivo o la carpeta indicados en CONEXION."
  (sudo-remoto--comprobar-programa)
  (let ((ruta (sudo-remoto-ruta conexion)))
    (message "Conectando con %s..." (sudo-remoto--texto conexion :servidor))
    (condition-case err
        (progn
          (find-file ruta)
          (message "%s abierto%s%s" (sudo-remoto--texto conexion :archivo)
                   (if (plist-get conexion :sudo) " como root" "")
                   (cond ((and buffer-file-name (not (file-exists-p buffer-file-name)))
                          ".  ATENCIÓN: no existe en el servidor; se creará al guardar")
                         ((and buffer-file-name buffer-read-only)
                          ".  Solo lectura: usa «Reabrir este archivo como root» para modificarlo")
                         (t ""))))
      (error
       (user-error "No se pudo abrir %s: %s  (si la contraseña falló, usa «Cerrar conexiones» y reintenta)"
                   ruta (error-message-string err))))))

;;;; Diálogo

(defvar-local sudo-remoto--campos nil
  "Alist (CLAVE . WIDGET) con los campos del diálogo.")
(defvar-local sudo-remoto--marco-dialogo nil
  "Marco (ventana de Windows) propio del diálogo, si se creó uno.")
(defvar-local sudo-remoto--marco-origen nil
  "Marco desde el que se abrió el diálogo.")

(defvar-local sudo-remoto--favorito-original nil
  "Nombre del favorito que se está editando, si es el caso.")

(defconst sudo-remoto--nombre-buffer "*Conexión remota*")

(defun sudo-remoto--teclas-dialogo (mapa)
  "Añade a MAPA las teclas comunes del diálogo."
  (define-key mapa (kbd "C-c C-c") #'sudo-remoto-dialogo-conectar)
  (define-key mapa (kbd "C-c C-k") #'sudo-remoto-dialogo-cancelar)
  (define-key mapa (kbd "<escape>") #'sudo-remoto-dialogo-cancelar)
  (define-key mapa (kbd "TAB") #'sudo-remoto-campo-siguiente)
  (define-key mapa (kbd "<backtab>") #'sudo-remoto-campo-anterior))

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
  (let ((w (widget-create 'editable-field
                          :size ancho
                          :format (concat "  " etiqueta "%v\n")
                          :keymap sudo-remoto-campo-map
                          (or valor ""))))
    (push (cons clave w) sudo-remoto--campos)
    w))

(defun sudo-remoto--casilla (clave etiqueta valor)
  "Inserta una casilla CLAVE con ETIQUETA y VALOR inicial."
  (widget-insert "  ")
  (push (cons clave (widget-create 'checkbox valor)) sudo-remoto--campos)
  (widget-insert " " etiqueta))

(defun sudo-remoto--valor (clave)
  "Valor actual del campo CLAVE del diálogo."
  (let ((w (cdr (assq clave sudo-remoto--campos))))
    (and w (widget-value w))))

;;;###autoload
(defun sudo-remoto-conectar (&optional conexion favorito)
  "Abre el diálogo de conexión, rellenado con CONEXION o con la última usada.
Si FAVORITO no es nil, es el nombre del favorito que se está editando."
  (interactive)
  ;; Si ya había un diálogo abierto, se cierra para no dejar ventanas huérfanas.
  (when (get-buffer sudo-remoto--nombre-buffer)
    (sudo-remoto--cerrar-dialogo))
  (let* ((inicial (or conexion
                      (plist-get (sudo-remoto--cargar) :ultima)
                      (list :puerto "22" :archivo sudo-remoto-archivo-inicial
                            :sudo t)))
         (origen (selected-frame))
         (buffer (get-buffer-create sudo-remoto--nombre-buffer)))
    (with-current-buffer buffer
      (kill-all-local-variables)
      (let ((inhibit-read-only t)) (erase-buffer))
      (remove-overlays)
      (setq sudo-remoto--marco-origen origen
            sudo-remoto--favorito-original favorito
            cursor-type 'bar)
      (add-hook 'post-command-hook #'sudo-remoto--ajustar-cursor nil t)
      (widget-insert "\n  Conexión remota\n"
                     "  ───────────────\n\n")
      (let ((primero (sudo-remoto--campo :servidor "Servidor:  "
                                         (plist-get inicial :servidor) 32)))
        (sudo-remoto--campo :usuario "Usuario:   " (plist-get inicial :usuario) 32)
        (sudo-remoto--campo :puerto  "Puerto:    " (or (plist-get inicial :puerto) "22") 6)
        (sudo-remoto--campo :archivo "Archivo:   "
                            (or (plist-get inicial :archivo) sudo-remoto-archivo-inicial) 32)
        (widget-insert "\n")
        (sudo-remoto--casilla :sudo "Abrir como root (sudo)\n"
                              (if (plist-member inicial :sudo)
                                  (plist-get inicial :sudo)
                                t))
        (sudo-remoto--casilla :favorito "Guardar como favorito, con el nombre:\n"
                              (and favorito t))
        (sudo-remoto--campo :nombre "    " (or favorito "") 30)
        (widget-insert "\n        ")
        (widget-create 'push-button
                       :notify (lambda (&rest _) (sudo-remoto-dialogo-conectar))
                       " Conectar ")
        (widget-insert "    ")
        (widget-create 'push-button
                       :notify (lambda (&rest _) (sudo-remoto-dialogo-cancelar))
                       " Cancelar ")
        (widget-insert "\n\n"
                       "  TAB: siguiente campo   Enter: conectar\n"
                       "  Esc: cancelar\n"
                       "  Si «Archivo» es una carpeta, se abre para elegir.\n"
                       "  Las contraseñas se piden al conectar; no se guardan.\n")
        (use-local-map sudo-remoto-dialogo-map)
        (widget-setup)
        (goto-char (widget-field-start primero))
        (sudo-remoto--seleccionar-campo)))
    (if (display-graphic-p)
        (let ((marco (make-frame '((name . "Conexión remota")
                                   (width . 62) (height . 22)
                                   (menu-bar-lines . 0) (tool-bar-lines . 0)
                                   (tab-bar-lines . 0)
                                   (vertical-scroll-bars . nil)
                                   (unsplittable . t)))))
          (with-current-buffer buffer
            (setq sudo-remoto--marco-dialogo marco
                  mode-line-format nil))
          (select-frame-set-input-focus marco)
          (switch-to-buffer buffer)
          (delete-other-windows))
      (pop-to-buffer buffer))))

(defun sudo-remoto--dialogo-buffer ()
  "Buffer del diálogo, o error si no existe."
  (or (get-buffer sudo-remoto--nombre-buffer)
      (user-error "El diálogo de conexión no está abierto")))

(defun sudo-remoto--cerrar-dialogo ()
  "Cierra el diálogo y vuelve al marco desde el que se abrió."
  (let* ((buffer (sudo-remoto--dialogo-buffer))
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
  (sudo-remoto--cerrar-dialogo)
  (message "Conexión cancelada"))

(defun sudo-remoto-dialogo-conectar ()
  "Recoge los datos del diálogo, lo cierra y abre el archivo."
  (interactive)
  (let (conexion favorito nombre original)
    (with-current-buffer (sudo-remoto--dialogo-buffer)
      (setq conexion
            (list :servidor (string-trim (sudo-remoto--valor :servidor))
                  :usuario  (string-trim (sudo-remoto--valor :usuario))
                  :puerto   (string-trim (sudo-remoto--valor :puerto))
                  :archivo  (string-trim (sudo-remoto--valor :archivo))
                  :sudo     (and (sudo-remoto--valor :sudo) t))
            original sudo-remoto--favorito-original
            favorito (sudo-remoto--valor :favorito)
            nombre (string-trim (sudo-remoto--valor :nombre))))
    (let ((error-validacion (sudo-remoto-validar conexion)))
      (when error-validacion (user-error "%s" error-validacion)))
    (when (and favorito (string-empty-p nombre))
      (setq nombre (format "%s (%s)"
                           (let ((base (file-name-nondirectory
                                        (directory-file-name (plist-get conexion :archivo)))))
                             (if (string-empty-p base) "/" base))
                           (plist-get conexion :servidor))))
    (sudo-remoto--recordar conexion (and favorito nombre) original)
    (sudo-remoto--cerrar-dialogo)
    (when favorito (message "Favorito guardado: %s" nombre))
    (sudo-remoto-abrir conexion)))

;;;; Favoritos

;;;###autoload
(defun sudo-remoto-abrir-favorito (nombre)
  "Abre directamente el favorito NOMBRE, sin diálogo."
  (interactive
   (let ((favoritos (sudo-remoto--favoritos)))
     (unless favoritos
       (user-error "No hay favoritos: márcalo en el diálogo al conectar"))
     (list (completing-read "Favorito: " favoritos nil t))))
  (let ((conexion (cdr (assoc nombre (sudo-remoto--favoritos)))))
    (unless conexion (user-error "No existe el favorito «%s»" nombre))
    (sudo-remoto--recordar conexion)
    (sudo-remoto-abrir conexion)))

;;;###autoload
(defun sudo-remoto-editar-favorito (nombre)
  "Abre el diálogo rellenado con el favorito NOMBRE."
  (interactive
   (let ((favoritos (sudo-remoto--favoritos)))
     (unless favoritos (user-error "No hay favoritos"))
     (list (completing-read "Favorito a editar: " favoritos nil t))))
  (sudo-remoto-conectar (cdr (assoc nombre (sudo-remoto--favoritos))) nombre))

;;;###autoload
(defun sudo-remoto-borrar-favorito (nombre)
  "Borra el favorito NOMBRE."
  (interactive
   (let ((favoritos (sudo-remoto--favoritos)))
     (unless favoritos (user-error "No hay favoritos"))
     (list (completing-read "Favorito a borrar: " favoritos nil t))))
  (let ((datos (sudo-remoto--cargar)))
    (sudo-remoto--guardar
     (list :ultima (plist-get datos :ultima)
           :favoritos (assoc-delete-all nombre
                                        (copy-sequence (plist-get datos :favoritos)))))
    (message "Favorito borrado: %s" nombre)))

(defun sudo-remoto--menu-favoritos (_elementos)
  "Genera el submenú de favoritos."
  (or (mapcar (lambda (favorito)
                (let ((nombre (car favorito)))
                  (vector nombre
                          (lambda () (interactive) (sudo-remoto-abrir-favorito nombre))
                          t)))
              (sudo-remoto--favoritos))
      (list ["(sin favoritos)" ignore :active nil])))

;;;; Otras órdenes

;;;###autoload
(defun sudo-remoto-reabrir-como-root ()
  "Vuelve a abrir el archivo o la carpeta actual con permisos de root."
  (interactive)
  (unless (or buffer-file-name (derived-mode-p 'dired-mode))
    (user-error "Este buffer no corresponde a ningún archivo"))
  (sudo-remoto--preparar-plink)
  (let* ((nombre (or buffer-file-name (expand-file-name default-directory)))
         (nuevo (if (sudo-remoto--ruta-sudo-p nombre)
                    (user-error "Ya está abierto como root")
                  (sudo-remoto-ruta-como-root nombre)))
         (viejo (current-buffer))
         (posicion (point))
         ;; Si había cambios sin guardar (por ejemplo, porque no dejaba
         ;; guardar por falta de permisos), se conservan.
         (texto (and buffer-file-name (buffer-modified-p)
                     (buffer-substring-no-properties (point-min) (point-max))))
         (buffer (find-file-noselect nuevo)))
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

(defun sudo-remoto-ruta-como-root (nombre)
  "Ruta TRAMP para abrir NOMBRE (remoto o local) como root mediante sudo."
  (if (file-remote-p nombre)
      (format "%s|sudo:%s@%s:%s"
              (string-remove-suffix ":" (file-remote-p nombre))
              sudo-remoto-usuario-root
              (file-remote-p nombre 'host) ; incluye el puerto, si lo hay
              (file-remote-p nombre 'localname))
    (format "/sudo:%s@localhost:%s" sudo-remoto-usuario-root nombre)))

(defun sudo-remoto-cerrar-conexiones ()
  "Cierra todas las conexiones remotas (útil tras una contraseña errónea)."
  (interactive)
  (tramp-cleanup-all-connections)
  (message "Conexiones remotas cerradas"))

(defun sudo-remoto-ayuda ()
  "Muestra una ayuda breve."
  (interactive)
  (with-help-window "*Ayuda de Sudo remoto*"
    (princ "SUDO REMOTO: editar archivos de otra máquina por SSH

  C-c s    Abrir el diálogo de conexión
  C-c S    Reabrir como root el archivo actual

En el diálogo:
  TAB      Pasar al campo siguiente
  Enter    Conectar
  Esc      Cancelar

Al conectar se piden la contraseña SSH (si no usas clave) y la
de sudo.  No se guardan en ningún sitio.

Guardar el archivo:  C-x C-s, o Ctrl+S en el Emacs portable
                     (se guarda directamente en el servidor)
Cerrar el archivo:   C-x k

Si «Archivo» es una carpeta, se muestra su contenido: muévete con
las flechas y pulsa Enter para abrir.

Si te equivocas de contraseña o la conexión se queda colgada,
usa el menú Sudo remoto > Cerrar conexiones y vuelve a intentarlo.

La primera vez que conectas con un servidor, plink pregunta si
confías en su huella: comprueba que es la correcta y responde y.
")))

;;;; Sin rastro en el servidor

(defun sudo-remoto--sin-rastro ()
  "Evita copias y bloqueos junto a los archivos editados con sudo."
  (when (and sudo-remoto-sin-rastro
             (sudo-remoto--ruta-sudo-p buffer-file-name))
    (setq-local backup-inhibited t)
    (setq-local create-lockfiles nil)))

;;;; Modo, teclas y menú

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
    ["Reabrir este archivo como root" sudo-remoto-reabrir-como-root
     :active (or buffer-file-name (derived-mode-p 'dired-mode))]
    "---"
    ("Favoritos" :filter sudo-remoto--menu-favoritos)
    ["Editar un favorito..." sudo-remoto-editar-favorito]
    ["Borrar un favorito..." sudo-remoto-borrar-favorito]
    "---"
    ["Cerrar conexiones" sudo-remoto-cerrar-conexiones]
    ["Ayuda" sudo-remoto-ayuda]))

;;;###autoload
(define-minor-mode sudo-remoto-mode
  "Menú «Sudo remoto» y atajos para editar archivos remotos con sudo.
\\{sudo-remoto-mode-map}"
  :global t
  :keymap sudo-remoto-mode-map
  (if sudo-remoto-mode
      (progn
        ;; Que Emacs no ofrezca guardar las contraseñas en ~/.authinfo,
        ;; un archivo de texto sin cifrar.
        (setq auth-source-save-behavior nil)
        ;; Los autoguardados de archivos de root van a la carpeta temporal
        ;; local.  TRAMP pregunta si es aceptable, porque en Unix esa
        ;; carpeta es común; en Windows es privada de cada usuario.
        (when (eq system-type 'windows-nt)
          (setq tramp-allow-unsafe-temporary-files t))
        (sudo-remoto--preparar-plink)
        (add-hook 'find-file-hook #'sudo-remoto--sin-rastro))
    (remove-hook 'find-file-hook #'sudo-remoto--sin-rastro)))

(provide 'sudo-remoto)
;;; sudo-remoto.el ends here
