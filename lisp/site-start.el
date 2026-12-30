;;; site-start.el --- Emacs portable para editar archivos remotos con sudo  -*- lexical-binding: t; coding: utf-8 -*-

;;; Commentary:

;; Emacs carga este archivo automáticamente al arrancar, ANTES de la
;; configuración personal de cada usuario (%APPDATA%\.emacs.d\init.el),
;; que puede cambiar cualquier cosa de lo que se ajusta aquí.
;;
;; Lo instala «instalar.bat» en share\emacs\site-lisp\ junto a sudo-remoto.el.

;;; Code:

;; Si la distribución de Emacs ya traía su propio site-start.el, el
;; instalador lo renombró a site-start-original.el: se carga primero.
(load "site-start-original" t t)

;;;; 1. plink.exe va en la carpeta bin, junto a runemacs.exe

(let* ((bin (directory-file-name invocation-directory))
       (bin-sistema (if (eq system-type 'windows-nt)
                        (subst-char-in-string ?/ ?\\ bin)
                      bin)))
  (add-to-list 'exec-path bin)
  ;; TRAMP lanza plink a través de la consola de Windows, que usa PATH.
  (unless (member bin-sistema (split-string (or (getenv "PATH") "") path-separator))
    (setenv "PATH" (concat bin-sistema path-separator (getenv "PATH")))))

;;;; 2. Conexiones remotas (TRAMP)

(with-eval-after-load 'tramp
  (when (eq system-type 'windows-nt)
    (setq tramp-default-method "plink"))
  ;; No esperar indefinidamente si el servidor no responde.
  (setq tramp-connection-timeout 30)
  ;; Sin mensajes técnicos: la extensión explica los fallos en español.
  (setq tramp-verbose 1))

;;;; 3. Archivos nuevos en UTF-8 con saltos de línea de Unix (LF)
;; Los archivos que ya existen conservan su formato.

(setq-default buffer-file-coding-system 'utf-8-unix)

;;;; 4. Comodidad para quien viene de otros editores de Windows

(defun portable-buscar ()
  "Busca texto; si ya se está buscando, pasa al siguiente resultado."
  (interactive)
  (call-interactively #'isearch-forward))

(defun portable-cerrar-archivo ()
  "Cierra el archivo actual y ofrece guardarlo si tiene cambios."
  (interactive)
  (when (sudo-remoto-guardar-cambios-p (current-buffer))
    (kill-buffer (current-buffer))
    ;; Al cerrar el último archivo se vuelve a la pantalla de inicio.
    (unless (sudo-remoto--nombre-actual)
      (delete-other-windows)
      (sudo-remoto-inicio))))

(defun portable-salir ()
  "Sale de Emacs y ofrece guardar los archivos con cambios."
  (interactive)
  (when (let ((seguir t))
          (dolist (b (buffer-list) seguir)
            (when (and seguir (buffer-file-name b) (buffer-modified-p b))
              (switch-to-buffer b)
              (setq seguir (sudo-remoto-guardar-cambios-p b)))))
    (let ((confirm-kill-processes nil))
      (save-buffers-kill-emacs))))

(defun portable-cerrar-ventana (evento)
  "Atiende el botón X de la ventana de EVENTO."
  (interactive "e")
  (let ((marco (posn-window (event-start evento))))
    (cond ((equal (frame-parameter marco 'name) "Conexión remota")
           (sudo-remoto-dialogo-cancelar))
          ((seq-some (lambda (m) (not (or (eq m marco)
                                          (equal (frame-parameter m 'name) "Conexión remota"))))
                     (visible-frame-list))
           (delete-frame marco))
          (t (select-frame-set-input-focus marco)
             (portable-salir)))))

(defun portable-barra ()
  "Pone una barra de botones corta y en español."
  (let ((barra (make-sparse-keymap)))
    (dolist (b '(("open" sudo-remoto-conectar "Conectar con un servidor (Ctrl+O)")
                 ("save" save-buffer "Guardar (Ctrl+S)")
                 ("undo" undo "Deshacer (Ctrl+Z)")
                 ("cut" kill-region "Cortar (Ctrl+X)")
                 ("copy" kill-ring-save "Copiar (Ctrl+C)")
                 ("paste" yank "Pegar (Ctrl+V)")
                 ("search" portable-buscar "Buscar (Ctrl+F)")))
      (tool-bar-local-item (nth 0 b) (nth 1 b) (nth 1 b) barra :help (nth 2 b)))
    (setq-default tool-bar-map barra)))

;; Carpetas: solo los nombres, un clic para abrir y Retroceso para subir.

(defun portable-clic-carpeta (evento)
  "Abre el archivo o la carpeta en que se ha hecho clic (EVENTO)."
  (interactive "e")
  (mouse-set-point evento)
  (when (get-text-property (point) 'mouse-face)
    (dired-find-file)))

(defun portable-carpeta ()
  "Simplifica la vista de carpetas."
  (dired-hide-details-mode 1))

(with-eval-after-load 'dired
  (setq dired-kill-when-opening-new-dired-buffer t)
  (add-hook 'dired-mode-hook #'portable-carpeta)
  (define-key dired-mode-map [down-mouse-1] #'ignore)
  ;; Sobre un nombre, Emacs convierte el clic izquierdo en el central.
  (define-key dired-mode-map [mouse-1] #'portable-clic-carpeta)
  (define-key dired-mode-map [mouse-2] #'portable-clic-carpeta)
  (define-key dired-mode-map (kbd "DEL") #'dired-up-directory)
  (dolist (menu '(operate mark regexp immediate subdir))
    (define-key dired-mode-map (vector 'menu-bar menu) #'undefined)))

(when (require 'sudo-remoto nil t)
  ;; Ctrl+C copiar, Ctrl+X cortar, Ctrl+V pegar, Ctrl+Z deshacer.
  (cua-mode 1)
  (dolist (tecla '(("C-s" . save-buffer)
                   ("C-f" . portable-buscar)
                   ("C-a" . mark-whole-buffer)
                   ("C-o" . sudo-remoto-conectar)
                   ("C-w" . portable-cerrar-archivo)
                   ("C-y" . undo-redo)))
    (global-set-key (kbd (car tecla)) (cdr tecla)))
  (global-set-key [remap save-buffers-kill-terminal] #'portable-salir)
  (define-key special-event-map [delete-frame] #'portable-cerrar-ventana)
  (define-key isearch-mode-map (kbd "C-f") #'isearch-repeat-forward)
  (define-key isearch-mode-map (kbd "<f3>") #'isearch-repeat-forward)
  (define-key isearch-mode-map (kbd "<escape>") #'isearch-exit)

  ;; Menús cortos y en español.  Los originales siguen a mano con
  ;; Ctrl + botón derecho del ratón.
  (dolist (menu '(file edit options buffer tools))
    (define-key global-map (vector 'menu-bar menu) nil))
  (easy-menu-define nil global-map "Menú Edición."
    '("Edición"
      ["Deshacer" undo :keys "Ctrl+Z" :active (not buffer-read-only)]
      ["Rehacer" undo-redo :keys "Ctrl+Y" :active (not buffer-read-only)]
      "---"
      ["Cortar" kill-region :keys "Ctrl+X" :active (and mark-active (not buffer-read-only))]
      ["Copiar" kill-ring-save :keys "Ctrl+C" :active mark-active]
      ["Pegar" yank :keys "Ctrl+V" :active (not buffer-read-only)]
      ["Seleccionar todo" mark-whole-buffer :keys "Ctrl+A"]
      "---"
      ["Buscar..." portable-buscar :keys "Ctrl+F"]
      ["Reemplazar..." query-replace :active (not buffer-read-only)]
      ["Ir a la línea..." goto-line]))
  (easy-menu-define nil global-map "Menú Archivo."
    '("Archivo"
      ["Conectar con un servidor..." sudo-remoto-conectar :keys "Ctrl+O"]
      ["Abrir un archivo de este equipo..." menu-find-file-existing]
      ["Guardar" save-buffer :keys "Ctrl+S" :active (and buffer-file-name (buffer-modified-p))]
      ["Cerrar" portable-cerrar-archivo :keys "Ctrl+W"
       :active (not (derived-mode-p 'sudo-remoto-inicio-mode))]
      "---"
      ["Salir" portable-salir :keys "Alt+F4"]))
  (define-key global-map [menu-bar help-menu] (cons "Ayuda" menu-bar-help-menu))
  (setq menu-bar-final-items '(help-menu))

  ;; Barra de botones con lo mismo.  Se pone al final del arranque porque
  ;; Emacs añade los suyos al crear la ventana.
  (add-hook 'emacs-startup-hook #'portable-barra)


  ;; El título de la ventana dice qué se está editando y dónde.
  (setq frame-title-format
        '(:eval (let ((c (sudo-remoto--conexion-de (sudo-remoto--nombre-actual))))
                  (cond (c (format "%s%s - %s%s" (if (and buffer-file-name (buffer-modified-p)) "*" "")
                                   (plist-get c :archivo) (plist-get c :servidor)
                                   (if (sudo-remoto--como-root-p (sudo-remoto--nombre-actual)) " (root)" "")))
                        (buffer-file-name (abbreviate-file-name buffer-file-name))
                        (t "Emacs (Sudo remoto)")))))

  ;; Letra habitual de Windows y ventana algo más ancha.
  (when (and (display-graphic-p) (find-font (font-spec :family "Consolas")))
    (set-face-attribute 'default nil :family "Consolas" :height 110))
  (add-to-list 'default-frame-alist '(width . 100))

;;;; 5. Extensión «Sudo remoto»: diálogo de conexión, menú y atajos

  (sudo-remoto-mode 1)
  (setq sudo-remoto-consejos
        "Ctrl+O conectar     Ctrl+S guardar     Ctrl+F buscar     Ctrl+Z deshacer"
        initial-buffer-choice #'sudo-remoto-inicio)
  ;; Emacs ignora este ajuste si se hace directamente en site-start.el.
  (add-hook 'after-init-hook (lambda () (setq inhibit-startup-screen t)))
  (advice-add 'display-startup-echo-area-message :override #'ignore))

;;; site-start.el ends here
